// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Bootstrap} from "../src/Bootstrap.sol";
import {BurnEngineDeployer} from "../src/BurnEngineDeployer.sol";
import {TickMath} from "../src/libraries/TickMath.sol";
import {DeployLib} from "../script/DeployLib.sol";
import {MockWETH} from "./mocks/MockWETH.sol";
import {MockSwapRouter} from "./mocks/MockSwapRouter.sol";
import {MockBootstrapNPM} from "./mocks/MockBootstrapNPM.sol";

/// @dev External wrapper around the pure library helpers so `vm.expectRevert` can observe their reverts
///      (internal library calls are inlined and do not create a call frame the cheatcode can catch).
contract DeployHarness {
    function validateConfig(Bootstrap.DeployConfig calldata cfg, bool tokenIsToken0_) external pure {
        DeployLib.validateConfig(cfg, tokenIsToken0_);
    }

    function validateShape(Bootstrap.DeployConfig calldata cfg, bool tokenIsToken0_) external pure {
        DeployLib.validateShape(cfg, tokenIsToken0_);
    }

    function verifyDeployment(Bootstrap bootstrap, Bootstrap.DeployConfig calldata cfg, address expectedDeployer)
        external
        view
    {
        DeployLib.verifyDeployment(bootstrap, cfg, expectedDeployer);
    }

    function requirePoolAbsent(address factory, address tsea, address wbnb, uint24 fee) external view {
        DeployLib.requirePoolAbsent(factory, tsea, wbnb, fee);
    }
}

/// @notice Tests for the deterministic Bootstrap deployment config/helper (`script/DeployLib.sol`) and a
///         local mock dry-run of the script flow. No fork required.
/// @dev Pinned tick/sqrtPrice/strike expectations below mirror spec v1.5 (BNB $458 snapshot, FDV $50k launch /
///      $10B upper target, founder-approved 1 Jan 2027: token0 -160350..-38250, token1 38250..160350).
///      If `DeployLib.TOKEN0_TICK_UPPER` is edited again, update the upper-range expectations here and in
///      `docs/DEPLOYMENT.md` together with that single constant (and `test/DeploymentParams.t.sol`).
contract DeployScriptTest is Test {
    address internal constant OPS = address(0xA11CE1);
    address internal constant BOUNTY = address(0xA11CE2);
    address internal constant COMMUNITY = address(0xA11CE3);
    address internal constant FOUNDER = address(0xA11CE4);
    address internal constant ENGINE_DEPLOYER = address(0xA11CE5);

    uint256 internal constant STRIKE = 108_751_725_172;
    uint256 internal constant UPPER_STRIKE = 21_822_608_427_667_810;
    uint256 internal constant UPPER_TARGET_FDV_USD = 10_000_000_000;

    DeployHarness internal harness;

    function setUp() public {
        harness = new DeployHarness();
    }

    function _cfg(bool tokenIsToken0_) internal pure returns (Bootstrap.DeployConfig memory) {
        return DeployLib.buildMainnetConfig(tokenIsToken0_, ENGINE_DEPLOYER, OPS, BOUNTY, COMMUNITY, FOUNDER);
    }

    /// @dev FDV in USD cents for the 1,000,000,000 whole-token TSEA supply at the given WBNB strike and
    ///      the DeployLib BNB snapshot (mirrors `test/DeploymentParams.t.sol`).
    function _fdvUsdCents(uint256 strikeWei) internal pure returns (uint256) {
        return Math.mulDiv(strikeWei * 1_000_000_000, DeployLib.BNB_USD_SNAPSHOT * 100, 1e18);
    }

    // --------------------------------------------------------------------------------------------
    // Pinned addresses and constants
    // --------------------------------------------------------------------------------------------

    function test_PinnedMainnetAddresses() public pure {
        assertEq(DeployLib.WBNB, 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c, "WBNB");
        assertEq(DeployLib.PANCAKE_V3_FACTORY, 0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865, "Pancake v3 Factory");
        assertEq(DeployLib.NPM, 0x46A15B0b27311cedF172AB29E4f4766fbE7F4364, "NPM");
        assertEq(DeployLib.SWAP_ROUTER, 0x1b81D678ffb9C0263b24A97847620C99d213eB14, "SwapRouter v3");
        assertEq(DeployLib.SMART_ROUTER, 0x13f4EA83D0bd40E75C8222255bc855a974568Dd4, "SmartRouter (forbidden)");
        assertTrue(DeployLib.SWAP_ROUTER != DeployLib.SMART_ROUTER, "router must not be SmartRouter");
        assertEq(uint256(DeployLib.POOL_FEE), 2500, "pool fee");
        assertEq(DeployLib.TICK_SPACING, 50, "tick spacing");
        assertEq(DeployLib.BNB_USD_SNAPSHOT, 458, "BNB snapshot");
        assertEq(DeployLib.LAUNCH_TARGET_FDV_USD, 50_000, "FDV target");
    }

    function test_PinnedAllocationAndEngineConstants() public pure {
        assertEq(DeployLib.TOTAL_SUPPLY, 1_000_000_000e18);
        assertEq(DeployLib.LP_AMOUNT, 960_000_000e18, "96% LP");
        assertEq(DeployLib.FOUNDER_POOL_AMOUNT, 40_000_000e18, "4% founder pool");
        assertEq(DeployLib.REDEEM_AMOUNT, 5_000_000e18, "0.5% Redeem");
        assertEq(DeployLib.COMMITMENT_AMOUNT, 35_000_000e18, "3.5% Commitment");
        assertEq(DeployLib.LP_AMOUNT + DeployLib.FOUNDER_POOL_AMOUNT, DeployLib.TOTAL_SUPPLY);
        assertEq(DeployLib.REDEEM_AMOUNT + DeployLib.COMMITMENT_AMOUNT, DeployLib.FOUNDER_POOL_AMOUNT);

        assertEq(DeployLib.EPOCH_DURATION, 7 days);
        assertEq(DeployLib.TWAP_WINDOW, 3600);
        assertEq(DeployLib.MAX_SETTLE_DELAY, 1800);
        assertEq(DeployLib.MIN_SPEND, 0.05 ether);
        assertEq(DeployLib.SPEND_BPS, 2500);
        assertEq(DeployLib.MAX_SPEND_PER_EPOCH, 2 ether);
        assertEq(DeployLib.MAX_BUY_PER_EPOCH, 5_000_000e18);
        assertEq(DeployLib.MAX_SLIPPAGE_BPS, 150);
        assertEq(DeployLib.MAX_TWAP_RISE_TICKS, 487);
        assertEq(DeployLib.DEADLINE_WINDOW, 300);
    }

    // --------------------------------------------------------------------------------------------
    // Range, sqrt price and strike
    // --------------------------------------------------------------------------------------------

    function test_Token0Orientation_LaunchRangeAndSqrtPrice() public pure {
        (int24 tickLower, int24 tickUpper, int24 expectedTick) = DeployLib.rangeFor(true);
        assertEq(tickLower, -160350, "token0 tickLower");
        assertEq(tickUpper, -38250, "token0 tickUpper");
        assertEq(expectedTick, -160350, "token0 expectedTick");
        assertEq(tickLower % 50, 0, "tickLower spacing");
        assertEq(tickUpper % 50, 0, "tickUpper spacing");
        assertLt(tickLower, tickUpper);
        assertEq(expectedTick, tickLower, "single-sided TSEA starts at tickLower");
        assertTrue(DeployLib.tokenIsToken0(address(1), address(2)), "lower address is token0");
        assertFalse(DeployLib.tokenIsToken0(address(2), address(1)), "higher address is token1");

        assertEq(
            uint256(DeployLib.sqrtPriceX96For(expectedTick)), 26127488260606905400530315, "token0 launch sqrtPriceX96"
        );
        assertEq(
            uint256(DeployLib.sqrtPriceX96For(tickUpper)), 11703962287703152863996140672, "token0 upper sqrtPriceX96"
        );
        assertEq(
            uint256(DeployLib.sqrtPriceX96For(expectedTick)),
            uint256(TickMath.getSqrtRatioAtTick(expectedTick)),
            "sqrtPriceX96 must equal TickMath"
        );
    }

    function test_Token1Orientation_LaunchRangeAndSqrtPrice() public pure {
        (int24 tickLower, int24 tickUpper, int24 expectedTick) = DeployLib.rangeFor(false);
        assertEq(tickLower, 38250, "token1 tickLower");
        assertEq(tickUpper, 160350, "token1 tickUpper");
        assertEq(expectedTick, 160350, "token1 expectedTick");
        assertEq(tickLower % 50, 0, "tickLower spacing");
        assertEq(tickUpper % 50, 0, "tickUpper spacing");
        assertLt(tickLower, tickUpper);
        assertEq(expectedTick, tickUpper, "single-sided TSEA starts at tickUpper");
        // token1 range is the negation of the token0 range (single edit point TOKEN0_TICK_UPPER).
        (int24 tl0, int24 tu0,) = DeployLib.rangeFor(true);
        assertEq(tickLower, -tu0, "token1 tickLower = -token0 tickUpper");
        assertEq(tickUpper, -tl0, "token1 tickUpper = -token0 tickLower");

        assertEq(
            uint256(DeployLib.sqrtPriceX96For(expectedTick)),
            240248954387660391812425877369667,
            "token1 launch sqrtPriceX96"
        );
        assertEq(
            uint256(DeployLib.sqrtPriceX96For(tickLower)), 536322792323225456441297406533, "token1 lower sqrtPriceX96"
        );
        assertEq(
            uint256(DeployLib.sqrtPriceX96For(expectedTick)),
            uint256(TickMath.getSqrtRatioAtTick(expectedTick)),
            "sqrtPriceX96 must equal TickMath"
        );
    }

    function test_StrikeEqualsTickMathDerivedQuote_BothOrientations() public pure {
        // token0 = TSEA: sqrtPrice^2 * 1e18 / 2^192; token1 = TSEA: 1e18 * 2^192 / sqrtPrice^2.
        uint160 s0 = TickMath.getSqrtRatioAtTick(-160350);
        uint256 sq0 = uint256(s0) * uint256(s0);
        assertEq(Math.mulDiv(sq0, 1e18, uint256(1) << 192), STRIKE, "token0 derivation");
        uint160 s1 = TickMath.getSqrtRatioAtTick(160350);
        uint256 sq1 = uint256(s1) * uint256(s1);
        assertEq(Math.mulDiv(1e18, uint256(1) << 192, sq1), STRIKE, "token1 derivation");

        assertEq(DeployLib.strikeAtTick(true, -160350), STRIKE, "token0 launch strike");
        assertEq(DeployLib.strikeAtTick(false, 160350), STRIKE, "token1 launch strike");
        assertEq(DeployLib.expectedStrike(true), STRIKE, "token0 expected strike");
        assertEq(DeployLib.expectedStrike(false), STRIKE, "token1 expected strike");
        assertEq(DeployLib.STRIKE_PER_TOKEN_WEI, STRIKE, "known strike constant");

        // Effective launch FDV $49,808.29 (rounds down from $50,000 target, within 0.5%).
        assertEq(_fdvUsdCents(STRIKE), 4_980_829, "effective launch FDV");
        assertLt(_fdvUsdCents(STRIKE), DeployLib.LAUNCH_TARGET_FDV_USD * 100);
        assertGe(_fdvUsdCents(STRIKE) * 1000, DeployLib.LAUNCH_TARGET_FDV_USD * 100 * 995);

        // Full S5-flex Redeem (5,000,000 TSEA) at this strike costs 0.54375862586 BNB.
        assertEq(
            Math.mulDiv(DeployLib.REDEEM_AMOUNT, STRIKE, 1e18), 543_758_625_860_000_000, "full Redeem cost in wei BNB"
        );
    }

    function test_UpperRange_MatchesSnapshotAndRoundsDown() public pure {
        (, int24 tu0,) = DeployLib.rangeFor(true);
        (int24 tl1,,) = DeployLib.rangeFor(false);
        uint256 upperTargetCents = UPPER_TARGET_FDV_USD * 100;
        assertEq(DeployLib.strikeAtTick(true, tu0), UPPER_STRIKE, "token0 upper strike");
        assertEq(DeployLib.strikeAtTick(false, tl1), UPPER_STRIKE, "token1 upper strike");
        assertEq(_fdvUsdCents(UPPER_STRIKE), 999_475_465_987, "effective upper FDV $9,994,754,659.87");
        assertLe(_fdvUsdCents(UPPER_STRIKE), upperTargetCents, "upper FDV <= $10B target");
        assertGe(_fdvUsdCents(UPPER_STRIKE) * 1000, upperTargetCents * 995, "upper FDV within 0.5%");

        // Rounding the upper tick the other way (one spacing more expensive) exceeds the $10B target.
        assertGt(DeployLib.strikeAtTick(true, tu0 + 50), UPPER_STRIKE, "token0 upper +50 must be dearer");
        assertGt(_fdvUsdCents(DeployLib.strikeAtTick(true, tu0 + 50)), upperTargetCents, "upper FDV > $10B");
        assertGt(DeployLib.strikeAtTick(false, tl1 - 50), UPPER_STRIKE, "token1 upper -50 must be dearer");
        assertGt(_fdvUsdCents(DeployLib.strikeAtTick(false, tl1 - 50)), upperTargetCents, "upper FDV > $10B");
    }

    function testFuzz_StrikeAtTick_MatchesDirectFormula(bool tokenIsToken0_, int24 tick) public pure {
        tick = int24(bound(int256(tick), -200_000, 200_000));
        uint160 s = TickMath.getSqrtRatioAtTick(tick);
        uint256 sq = uint256(s) * uint256(s);
        uint256 direct =
            tokenIsToken0_ ? Math.mulDiv(sq, 1e18, uint256(1) << 192) : Math.mulDiv(1e18, uint256(1) << 192, sq);
        assertEq(DeployLib.strikeAtTick(tokenIsToken0_, tick), direct);
    }

    // --------------------------------------------------------------------------------------------
    // Address prediction
    // --------------------------------------------------------------------------------------------

    function test_Predict_NonZeroDistinctAndMatchesCreateSequence() public {
        address deployer = address(0xD390);
        uint256[7] memory nonces = [uint256(0), 1, 7, 42, 127, 128, 1000];
        for (uint256 i; i < nonces.length; ++i) {
            uint256 nonce = nonces[i];
            DeployLib.Predicted memory p = DeployLib.predict(deployer, nonce);

            assertEq(p.bootstrap, vm.computeCreateAddress(deployer, nonce), "bootstrap");
            assertEq(p.burnEngineDeployer, vm.computeCreateAddress(deployer, nonce + 1), "burnEngineDeployer");
            assertEq(p.tsea, vm.computeCreateAddress(p.bootstrap, 1), "TSEA");
            assertEq(p.feeRouter, vm.computeCreateAddress(p.bootstrap, 2), "FeeRouter");
            assertEq(p.founderPool, vm.computeCreateAddress(p.bootstrap, 3), "FounderPool");
            assertEq(p.founderLock, vm.computeCreateAddress(p.bootstrap, 4), "FounderLock");
            assertEq(p.feeVault, vm.computeCreateAddress(p.bootstrap, 5), "FeeVault");
            assertEq(p.burnEngine, vm.computeCreateAddress(p.burnEngineDeployer, 1), "BurnEngine");

            address[8] memory all = [
                p.bootstrap,
                p.burnEngineDeployer,
                p.tsea,
                p.feeRouter,
                p.founderPool,
                p.founderLock,
                p.feeVault,
                p.burnEngine
            ];
            for (uint256 a; a < all.length; ++a) {
                assertTrue(all[a] != address(0), "predicted address is zero");
                for (uint256 b = a + 1; b < all.length; ++b) {
                    assertTrue(all[a] != all[b], "predicted addresses collide");
                }
            }

            DeployLib.Predicted memory q = DeployLib.predictFromBootstrap(p.bootstrap, p.burnEngineDeployer);
            assertEq(q.tsea, p.tsea);
            assertEq(q.feeRouter, p.feeRouter);
            assertEq(q.founderPool, p.founderPool);
            assertEq(q.founderLock, p.founderLock);
            assertEq(q.feeVault, p.feeVault);
            assertEq(q.burnEngine, p.burnEngine);
        }
    }

    function test_ComputeCreateAddress_MatchesBootstrapShortRlpForNonces1To127() public pure {
        address origin = address(0xABCDEF);
        for (uint256 n = 1; n <= 127; ++n) {
            // Exact formula used by Bootstrap._createAddress (RLP short list, address, short nonce).
            address expected = address(
                uint160(uint256(keccak256(abi.encodePacked(bytes1(0xd6), bytes1(0x94), origin, bytes1(uint8(n))))))
            );
            assertEq(DeployLib.computeCreateAddress(origin, n), expected, "short RLP mismatch");
        }
    }

    function test_ComputeCreateAddress_MatchesVmForEdgeNonces() public {
        address origin = address(0xABCDEF);
        uint256[6] memory nonces = [uint256(0), 1, 127, 128, 255, 65535];
        for (uint256 i; i < nonces.length; ++i) {
            assertEq(
                DeployLib.computeCreateAddress(origin, nonces[i]),
                vm.computeCreateAddress(origin, nonces[i]),
                "vm.computeCreateAddress mismatch"
            );
        }
    }

    // --------------------------------------------------------------------------------------------
    // Config construction and validation
    // --------------------------------------------------------------------------------------------

    function test_MainnetConfig_Token0Orientation() public {
        Bootstrap.DeployConfig memory cfg = _cfg(true);
        harness.validateConfig(cfg, true);

        assertEq(cfg.wbnb, DeployLib.WBNB);
        assertEq(cfg.npm, DeployLib.NPM);
        assertEq(cfg.swapRouter, DeployLib.SWAP_ROUTER);
        assertEq(cfg.burnEngineDeployer, ENGINE_DEPLOYER);
        assertEq(cfg.opsVault, OPS);
        assertEq(cfg.bountyVault, BOUNTY);
        assertEq(cfg.communityVault, COMMUNITY);
        assertEq(cfg.founder, FOUNDER);
        assertEq(cfg.strikePerTokenWei, STRIKE);
        assertEq(uint256(cfg.sqrtPriceX96), 26127488260606905400530315);
        assertEq(cfg.expectedTick, -160350);
        assertEq(cfg.tickLower, -160350);
        assertEq(cfg.tickUpper, -38250);
        assertEq(cfg.epochDuration, 7 days);
        assertEq(cfg.twapWindow, 3600);
        assertEq(cfg.maxSettleDelay, 1800);
        assertEq(cfg.minSpend, 0.05 ether);
        assertEq(cfg.spendBps, 2500);
        assertEq(cfg.maxSpendPerEpoch, 2 ether);
        assertEq(cfg.maxBuyPerEpoch, 5_000_000e18);
        assertEq(cfg.maxSlippageBps, 150);
        assertEq(cfg.maxTwapRiseTicks, 487);
        assertEq(cfg.deadlineWindow, 300);
    }

    function test_MainnetConfig_Token1Orientation() public {
        Bootstrap.DeployConfig memory cfg = _cfg(false);
        harness.validateConfig(cfg, false);

        assertEq(cfg.wbnb, DeployLib.WBNB);
        assertEq(cfg.npm, DeployLib.NPM);
        assertEq(cfg.swapRouter, DeployLib.SWAP_ROUTER);
        assertEq(cfg.burnEngineDeployer, ENGINE_DEPLOYER);
        assertEq(cfg.opsVault, OPS);
        assertEq(cfg.bountyVault, BOUNTY);
        assertEq(cfg.communityVault, COMMUNITY);
        assertEq(cfg.founder, FOUNDER);
        assertEq(cfg.strikePerTokenWei, STRIKE);
        assertEq(uint256(cfg.sqrtPriceX96), 240248954387660391812425877369667);
        assertEq(cfg.expectedTick, 160350);
        assertEq(cfg.tickLower, 38250);
        assertEq(cfg.tickUpper, 160350);
        assertEq(cfg.epochDuration, 7 days);
        assertEq(cfg.twapWindow, 3600);
        assertEq(cfg.maxSettleDelay, 1800);
        assertEq(cfg.minSpend, 0.05 ether);
        assertEq(cfg.spendBps, 2500);
        assertEq(cfg.maxSpendPerEpoch, 2 ether);
        assertEq(cfg.maxBuyPerEpoch, 5_000_000e18);
        assertEq(cfg.maxSlippageBps, 150);
        assertEq(cfg.maxTwapRiseTicks, 487);
        assertEq(cfg.deadlineWindow, 300);
    }

    function test_ValidateConfig_RejectsZeroAddresses() public {
        for (uint8 k; k < 8; ++k) {
            Bootstrap.DeployConfig memory cfg = _cfg(true);
            if (k == 0) cfg.wbnb = address(0);
            else if (k == 1) cfg.npm = address(0);
            else if (k == 2) cfg.swapRouter = address(0);
            else if (k == 3) cfg.burnEngineDeployer = address(0);
            else if (k == 4) cfg.opsVault = address(0);
            else if (k == 5) cfg.bountyVault = address(0);
            else if (k == 6) cfg.communityVault = address(0);
            else cfg.founder = address(0);
            vm.expectRevert(DeployLib.ZeroAddress.selector);
            harness.validateConfig(cfg, true);
        }
    }

    function test_ValidateConfig_RejectsNonCanonicalAddressesAndSmartRouter() public {
        Bootstrap.DeployConfig memory cfg = _cfg(true);
        cfg.wbnb = address(0xBEEF);
        vm.expectRevert(DeployLib.WrongWbnb.selector);
        harness.validateConfig(cfg, true);

        cfg = _cfg(true);
        cfg.npm = address(0xBEEF);
        vm.expectRevert(DeployLib.WrongNpm.selector);
        harness.validateConfig(cfg, true);

        // SmartRouter is rejected explicitly, even before the generic canonical router check.
        cfg = _cfg(true);
        cfg.swapRouter = DeployLib.SMART_ROUTER;
        vm.expectRevert(DeployLib.SmartRouterNotAllowed.selector);
        harness.validateConfig(cfg, true);

        cfg = _cfg(true);
        cfg.swapRouter = address(0xBEEF);
        vm.expectRevert(DeployLib.WrongSwapRouter.selector);
        harness.validateConfig(cfg, true);
    }

    function test_ValidateConfig_RejectsNonDistinctParticipants() public {
        Bootstrap.DeployConfig memory cfg = _cfg(true);
        cfg.bountyVault = cfg.opsVault;
        vm.expectRevert(DeployLib.VaultsNotDistinct.selector);
        harness.validateConfig(cfg, true);

        cfg = _cfg(true);
        cfg.communityVault = cfg.opsVault;
        vm.expectRevert(DeployLib.VaultsNotDistinct.selector);
        harness.validateConfig(cfg, true);

        cfg = _cfg(true);
        cfg.communityVault = cfg.bountyVault;
        vm.expectRevert(DeployLib.VaultsNotDistinct.selector);
        harness.validateConfig(cfg, true);

        cfg = _cfg(true);
        cfg.founder = cfg.opsVault;
        vm.expectRevert(DeployLib.FounderIsVault.selector);
        harness.validateConfig(cfg, true);

        cfg = _cfg(true);
        cfg.founder = cfg.bountyVault;
        vm.expectRevert(DeployLib.FounderIsVault.selector);
        harness.validateConfig(cfg, true);

        cfg = _cfg(true);
        cfg.founder = cfg.communityVault;
        vm.expectRevert(DeployLib.FounderIsVault.selector);
        harness.validateConfig(cfg, true);
    }

    function test_ValidateConfig_RejectsBadTicks() public {
        for (uint8 k; k < 6; ++k) {
            Bootstrap.DeployConfig memory cfg = _cfg(true);
            if (k == 0) cfg.tickLower = cfg.tickUpper; // lower == upper
            else if (k == 1) cfg.tickLower = cfg.tickUpper + 50; // lower > upper
            else if (k == 2) cfg.tickLower = cfg.tickLower + 1; // not a multiple of 50
            else if (k == 3) cfg.tickUpper = cfg.tickUpper - 1; // not a multiple of 50
            else if (k == 4) cfg.tickLower = -887300; // below TickMath.MIN_TICK
            else cfg.tickUpper = 887300; // above TickMath.MAX_TICK
            vm.expectRevert(DeployLib.BadTicks.selector);
            harness.validateConfig(cfg, true);
        }
    }

    function test_ValidateConfig_RejectsBoundarySqrtPriceAndStrikeMismatches() public {
        // expectedTick must sit exactly on the single-sided LP boundary.
        Bootstrap.DeployConfig memory cfg = _cfg(true);
        cfg.expectedTick = cfg.tickLower + 50;
        vm.expectRevert(DeployLib.ExpectedTickNotBoundary.selector);
        harness.validateConfig(cfg, true);

        // Orientation mismatch: token0 config validated as token1.
        vm.expectRevert(DeployLib.ExpectedTickNotBoundary.selector);
        harness.validateConfig(_cfg(true), false);
        // Token1 config validated as token0.
        vm.expectRevert(DeployLib.ExpectedTickNotBoundary.selector);
        harness.validateConfig(_cfg(false), true);

        // sqrtPriceX96 must be non-zero and equal TickMath.getSqrtRatioAtTick(expectedTick).
        cfg = _cfg(true);
        cfg.sqrtPriceX96 = 0;
        vm.expectRevert(DeployLib.SqrtPriceMismatch.selector);
        harness.validateConfig(cfg, true);

        cfg = _cfg(true);
        cfg.sqrtPriceX96 = TickMath.getSqrtRatioAtTick(cfg.expectedTick + 50);
        vm.expectRevert(DeployLib.SqrtPriceMismatch.selector);
        harness.validateConfig(cfg, true);

        cfg = _cfg(true);
        cfg.sqrtPriceX96 = cfg.sqrtPriceX96 - 1;
        vm.expectRevert(DeployLib.SqrtPriceMismatch.selector);
        harness.validateConfig(cfg, true);

        // Strike must equal the TickMath-derived quote at the launch tick (not the raw target price).
        cfg = _cfg(true);
        cfg.strikePerTokenWei = 0;
        vm.expectRevert(DeployLib.StrikeMismatch.selector);
        harness.validateConfig(cfg, true);

        cfg = _cfg(true);
        cfg.strikePerTokenWei = STRIKE + 1;
        vm.expectRevert(DeployLib.StrikeMismatch.selector);
        harness.validateConfig(cfg, true);

        cfg = _cfg(true);
        cfg.strikePerTokenWei = STRIKE - 1;
        vm.expectRevert(DeployLib.StrikeMismatch.selector);
        harness.validateConfig(cfg, true);

        cfg = _cfg(true);
        cfg.strikePerTokenWei = UPPER_STRIKE;
        vm.expectRevert(DeployLib.StrikeMismatch.selector);
        harness.validateConfig(cfg, true);

        // Same checks in the token1 orientation.
        cfg = _cfg(false);
        cfg.sqrtPriceX96 = cfg.sqrtPriceX96 - 1;
        vm.expectRevert(DeployLib.SqrtPriceMismatch.selector);
        harness.validateConfig(cfg, false);

        cfg = _cfg(false);
        cfg.strikePerTokenWei = STRIKE + 1;
        vm.expectRevert(DeployLib.StrikeMismatch.selector);
        harness.validateConfig(cfg, false);
    }

    function test_ValidateConfig_RejectsInvalidEngineParams() public {
        for (uint8 k; k < 15; ++k) {
            Bootstrap.DeployConfig memory cfg = _cfg(true);
            if (k == 0) cfg.epochDuration = 0;
            else if (k == 1) cfg.twapWindow = 0;
            else if (k == 2) cfg.maxSettleDelay = 0;
            else if (k == 3) cfg.maxSettleDelay = cfg.epochDuration; // must be < epochDuration
            else if (k == 4) cfg.minSpend = 0;
            else if (k == 5) cfg.maxSpendPerEpoch = cfg.minSpend - 1;
            else if (k == 6) cfg.spendBps = 0;
            else if (k == 7) cfg.spendBps = 10_001;
            else if (k == 8) cfg.maxBuyPerEpoch = 0;
            else if (k == 9) cfg.maxSlippageBps = 0;
            else if (k == 10) cfg.maxSlippageBps = 10_000;
            else if (k == 11) cfg.maxTwapRiseTicks = 0;
            else if (k == 12) cfg.deadlineWindow = 0;
            else if (k == 13) cfg.twapWindow = uint256(type(uint32).max) + 1;
            else cfg.maxSettleDelay = type(uint32).max - cfg.twapWindow + 1;
            vm.expectRevert(DeployLib.BadEngineParams.selector);
            harness.validateConfig(cfg, true);
        }
    }

    function test_ValidateConfig_RejectsNonCanonicalEngineParamsAndRange() public {
        // Shape-valid but not the frozen mainnet engine parameters.
        for (uint8 k; k < 10; ++k) {
            Bootstrap.DeployConfig memory c = _cfg(true);
            if (k == 0) c.epochDuration = 6 days;
            else if (k == 1) c.twapWindow = 3599;
            else if (k == 2) c.maxSettleDelay = 1799;
            else if (k == 3) c.minSpend = 0.06 ether;
            else if (k == 4) c.spendBps = 2501;
            else if (k == 5) c.maxSpendPerEpoch = 3 ether;
            else if (k == 6) c.maxBuyPerEpoch = 4_000_000e18;
            else if (k == 7) c.maxSlippageBps = 151;
            else if (k == 8) c.maxTwapRiseTicks = 488;
            else c.deadlineWindow = 301;
            vm.expectRevert(DeployLib.WrongEngineParams.selector);
            harness.validateConfig(c, true);
        }

        // Self-consistent but non-canonical range: shape passes, canonical range check fails.
        Bootstrap.DeployConfig memory cfg = _cfg(true);
        cfg.tickLower = -160400;
        cfg.expectedTick = -160400;
        cfg.sqrtPriceX96 = DeployLib.sqrtPriceX96For(-160400);
        cfg.strikePerTokenWei = DeployLib.strikeAtTick(true, -160400);
        harness.validateShape(cfg, true);
        vm.expectRevert(DeployLib.WrongRange.selector);
        harness.validateConfig(cfg, true);
    }

    function test_ValidateShape_AllowsInjectedMockAddressesButValidateConfigRejectsThem() public {
        // Generic builder + shape validation are usable with mock externals (local dry-run tests).
        Bootstrap.DeployConfig memory cfg = DeployLib.buildConfigWith(
            address(0xB0B1), address(0xB0B2), address(0xB0B3), true, ENGINE_DEPLOYER, OPS, BOUNTY, COMMUNITY, FOUNDER
        );
        harness.validateShape(cfg, true);
        vm.expectRevert(DeployLib.WrongWbnb.selector);
        harness.validateConfig(cfg, true);
    }
}

/// @notice Local (no fork) dry-run of the script flow against the existing test mocks: predict addresses,
///         precheck the factory, run the three CREATE steps, check factory linkage, then verify the full
///         post-deployment state with `DeployLib.verifyDeployment`.
contract DeployDryRunTest is Test {
    MockWETH internal wbnb;
    MockBootstrapNPM internal npm;
    MockSwapRouter internal swapRouter;

    address internal ops;
    address internal bounty;
    address internal community;
    address internal founder;

    DeployHarness internal harness;

    function setUp() public {
        harness = new DeployHarness();
        vm.warp(1_000_000);
        wbnb = new MockWETH();
        npm = new MockBootstrapNPM();
        npm.setDust(921);
        swapRouter = new MockSwapRouter(address(wbnb), address(0));
        ops = makeAddr("ops");
        bounty = makeAddr("bounty");
        community = makeAddr("community");
        founder = makeAddr("founder");
    }

    function _dryRun()
        internal
        returns (
            Bootstrap bootstrap,
            BurnEngineDeployer engineDeployer,
            Bootstrap.DeployConfig memory cfg,
            DeployLib.Predicted memory p,
            bool tokenIsToken0
        )
    {
        uint256 nonce = vm.getNonce(address(this));
        p = DeployLib.predict(address(this), nonce);
        tokenIsToken0 = DeployLib.tokenIsToken0(p.tsea, address(wbnb));
        cfg = DeployLib.buildConfigWith(
            address(wbnb),
            address(npm),
            address(swapRouter),
            tokenIsToken0,
            p.burnEngineDeployer,
            ops,
            bounty,
            community,
            founder
        );
        harness.validateShape(cfg, tokenIsToken0);

        // Pre-broadcast guard: no pool exists for the predicted TSEA/WBNB/2500 pair.
        harness.requirePoolAbsent(address(npm), p.tsea, address(wbnb), DeployLib.POOL_FEE);
        assertEq(npm.getPool(p.tsea, address(wbnb), DeployLib.POOL_FEE), address(0));

        bootstrap = new Bootstrap();
        assertEq(address(bootstrap), p.bootstrap, "bootstrap address");
        engineDeployer = new BurnEngineDeployer(address(bootstrap));
        assertEq(address(engineDeployer), p.burnEngineDeployer, "engineDeployer address");
        bootstrap.deploy(cfg);

        // Factory linkage after deployment.
        assertEq(npm.getPool(p.tsea, address(wbnb), DeployLib.POOL_FEE), bootstrap.pool(), "factory pool");
        assertTrue(bootstrap.done());
    }

    function test_LocalDryRun_FullFlowAndVerify() public {
        (
            Bootstrap bootstrap,
            BurnEngineDeployer engineDeployer,
            Bootstrap.DeployConfig memory cfg,
            DeployLib.Predicted memory p,
            bool tokenIsToken0
        ) = _dryRun();

        assertEq(bootstrap.tsea(), p.tsea);
        assertEq(bootstrap.feeVault(), p.feeVault);
        assertEq(bootstrap.burnEngine(), p.burnEngine);
        assertTrue(engineDeployer.used());
        // Orientation depends on the deterministic mock addresses; both orientations are covered by the
        // pure config tests above.
        assertEq(cfg.expectedTick, tokenIsToken0 ? cfg.tickLower : cfg.tickUpper);

        harness.verifyDeployment(bootstrap, cfg, address(this));

        // Deployment record: one valid JSON object, parsed with vm.parseJson (reverts on malformed JSON).
        string memory json = DeployLib.buildRecordJson(bootstrap, cfg, tokenIsToken0);
        vm.parseJson(json);
        string[] memory keys = vm.parseJsonKeys(json, "$");
        assertEq(keys.length, 36, "record key count");
        assertEq(vm.parseJsonUint(json, ".chainId"), block.chainid, "record chainId");
        assertEq(vm.parseJsonString(json, ".launchTime"), vm.toString(block.timestamp), "record launchTime");
        assertEq(vm.parseJsonAddress(json, ".deployer"), address(this), "record deployer");
        assertEq(vm.parseJsonAddress(json, ".bootstrap"), address(bootstrap), "record bootstrap");
        assertEq(vm.parseJsonAddress(json, ".burnEngineDeployer"), cfg.burnEngineDeployer, "record engineDeployer");
        assertEq(vm.parseJsonAddress(json, ".tsea"), bootstrap.tsea(), "record tsea");
        assertEq(vm.parseJsonAddress(json, ".feeRouter"), bootstrap.feeRouter(), "record feeRouter");
        assertEq(vm.parseJsonAddress(json, ".founderPool"), bootstrap.founderPool(), "record founderPool");
        assertEq(vm.parseJsonAddress(json, ".founderLock"), bootstrap.founderLock(), "record founderLock");
        assertEq(vm.parseJsonAddress(json, ".feeVault"), bootstrap.feeVault(), "record feeVault");
        assertEq(vm.parseJsonAddress(json, ".burnEngine"), bootstrap.burnEngine(), "record burnEngine");
        assertEq(vm.parseJsonAddress(json, ".pool"), bootstrap.pool(), "record pool");
        assertEq(vm.parseJsonString(json, ".tokenId"), vm.toString(bootstrap.tokenId()), "record tokenId");
        assertEq(vm.parseJsonBool(json, ".tokenIsToken0"), tokenIsToken0, "record tokenIsToken0");
        assertEq(vm.parseJsonAddress(json, ".wbnb"), cfg.wbnb, "record wbnb");
        assertEq(vm.parseJsonAddress(json, ".npm"), cfg.npm, "record npm");
        assertEq(vm.parseJsonAddress(json, ".swapRouter"), cfg.swapRouter, "record swapRouter");
        assertEq(vm.parseJsonAddress(json, ".opsVault"), cfg.opsVault, "record opsVault");
        assertEq(vm.parseJsonAddress(json, ".bountyVault"), cfg.bountyVault, "record bountyVault");
        assertEq(vm.parseJsonAddress(json, ".communityVault"), cfg.communityVault, "record communityVault");
        assertEq(vm.parseJsonAddress(json, ".founder"), cfg.founder, "record founder");
        assertEq(vm.parseJsonString(json, ".strikePerTokenWei"), vm.toString(cfg.strikePerTokenWei), "record strike");
        assertEq(vm.parseJsonString(json, ".sqrtPriceX96"), vm.toString(uint256(cfg.sqrtPriceX96)), "record sqrt");
        assertEq(vm.parseJsonString(json, ".expectedTick"), vm.toString(int256(cfg.expectedTick)), "record expTick");
        assertEq(vm.parseJsonString(json, ".tickLower"), vm.toString(int256(cfg.tickLower)), "record tickLower");
        assertEq(vm.parseJsonString(json, ".tickUpper"), vm.toString(int256(cfg.tickUpper)), "record tickUpper");
        assertEq(vm.parseJsonString(json, ".epochDuration"), vm.toString(cfg.epochDuration), "record epoch");
        assertEq(vm.parseJsonString(json, ".twapWindow"), vm.toString(cfg.twapWindow), "record twap");
        assertEq(vm.parseJsonString(json, ".maxSettleDelay"), vm.toString(cfg.maxSettleDelay), "record delay");
        assertEq(vm.parseJsonString(json, ".minSpend"), vm.toString(cfg.minSpend), "record minSpend");
        assertEq(vm.parseJsonString(json, ".spendBps"), vm.toString(cfg.spendBps), "record spendBps");
        assertEq(vm.parseJsonString(json, ".maxSpendPerEpoch"), vm.toString(cfg.maxSpendPerEpoch), "record maxSpend");
        assertEq(vm.parseJsonString(json, ".maxBuyPerEpoch"), vm.toString(cfg.maxBuyPerEpoch), "record maxBuy");
        assertEq(vm.parseJsonString(json, ".maxSlippageBps"), vm.toString(cfg.maxSlippageBps), "record slippage");
        assertEq(vm.parseJsonString(json, ".maxTwapRiseTicks"), vm.toString(cfg.maxTwapRiseTicks), "record rise");
        assertEq(vm.parseJsonString(json, ".deadlineWindow"), vm.toString(cfg.deadlineWindow), "record deadline");

        // Wrong expected deployer is rejected.
        vm.expectRevert(abi.encodeWithSelector(DeployLib.VerifyFailed.selector, "bootstrap.deployer"));
        harness.verifyDeployment(bootstrap, cfg, makeAddr("someone-else"));

        // Wrong config field is rejected. (Memory struct assignment aliases, so deep-copy via abi.encode/decode.)
        Bootstrap.DeployConfig memory bad = abi.decode(abi.encode(cfg), (Bootstrap.DeployConfig));
        bad.opsVault = makeAddr("wrong-ops");
        vm.expectRevert(abi.encodeWithSelector(DeployLib.VerifyFailed.selector, "feeRouter.opsVault"));
        harness.verifyDeployment(bootstrap, bad, address(this));

        bad = abi.decode(abi.encode(cfg), (Bootstrap.DeployConfig));
        bad.founder = makeAddr("wrong-founder");
        vm.expectRevert(abi.encodeWithSelector(DeployLib.VerifyFailed.selector, "founderPool.founder"));
        harness.verifyDeployment(bootstrap, bad, address(this));

        bad = abi.decode(abi.encode(cfg), (Bootstrap.DeployConfig));
        bad.swapRouter = DeployLib.SMART_ROUTER;
        vm.expectRevert(abi.encodeWithSelector(DeployLib.VerifyFailed.selector, "burnEngine.swapRouter"));
        harness.verifyDeployment(bootstrap, bad, address(this));

        // Pool-precheck helper now aborts because the pool exists.
        vm.expectRevert(abi.encodeWithSelector(DeployLib.PoolAlreadyExists.selector, p.tsea, bootstrap.pool()));
        harness.requirePoolAbsent(address(npm), p.tsea, address(wbnb), DeployLib.POOL_FEE);

        // Replay rejected by the one-shot Bootstrap.
        vm.expectRevert(Bootstrap.AlreadyDone.selector);
        bootstrap.deploy(cfg);
    }

    function test_VerifyDeployment_RevertsBeforeDeploy() public {
        Bootstrap fresh = new Bootstrap();
        uint256 nonce = vm.getNonce(address(this));
        DeployLib.Predicted memory p = DeployLib.predict(address(this), nonce);
        bool tokenIsToken0 = DeployLib.tokenIsToken0(p.tsea, address(wbnb));
        Bootstrap.DeployConfig memory cfg = DeployLib.buildConfigWith(
            address(wbnb),
            address(npm),
            address(swapRouter),
            tokenIsToken0,
            p.burnEngineDeployer,
            ops,
            bounty,
            community,
            founder
        );
        vm.expectRevert(abi.encodeWithSelector(DeployLib.VerifyFailed.selector, "bootstrap.done"));
        harness.verifyDeployment(fresh, cfg, address(this));
    }
}
