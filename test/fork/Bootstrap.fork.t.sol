// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {TSEA} from "../../src/TSEA.sol";
import {Bootstrap} from "../../src/Bootstrap.sol";
import {BurnEngineDeployer} from "../../src/BurnEngineDeployer.sol";
import {FeeVault} from "../../src/FeeVault.sol";
import {FounderPool} from "../../src/FounderPool.sol";
import {TickMath} from "../../src/libraries/TickMath.sol";
import {IPancakeV3Pool, INonfungiblePositionManager} from "../../src/interfaces/IPancakeV3.sol";

/// @notice Fork test of the full one-shot Bootstrap against real PancakeSwap v3 contracts on BNB Chain.
/// @dev Run with any archive-capable BSC RPC (bsc-rpc.publicnode.com returned Cloudflare 403 on 31 Dec 2026;
///      the last recorded fork pass used https://bsc-dataseed.binance.org):
///      RUN_FORK_TESTS=1 BSC_RPC_URL=https://bsc-dataseed.binance.org \
///        forge test --match-path "test/fork/*" -vv
contract BootstrapForkTest is Test {
    address internal constant WBNB = 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c;
    address internal constant NPM = 0x46A15B0b27311cedF172AB29E4f4766fbE7F4364;
    // PancakeSwap v3 SwapRouter (8-field exact*Single structs with deadline). The SmartRouter
    // at 0x13f4EA83D0bd40E75C8222255bc855a974568Dd4 omits deadline and has different selectors.
    address internal constant SWAP_ROUTER = 0x1b81D678ffb9C0263b24A97847620C99d213eB14;

    function test_ForkBootstrapEndToEnd() public {
        if (!vm.envOr("RUN_FORK_TESTS", false)) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(vm.envString("BSC_RPC_URL"));
        vm.deal(address(this), 100 ether);

        address founder = makeAddr("founder");
        address ops = makeAddr("ops");
        address bounty = makeAddr("bounty");
        address community = makeAddr("community");

        Bootstrap bootstrap = new Bootstrap();
        BurnEngineDeployer deployer = new BurnEngineDeployer(address(bootstrap));

        address tseaAddr = vm.computeCreateAddress(address(bootstrap), 1);
        bool tokenIsToken0 = tseaAddr < WBNB;

        // Spec v1.5: BNB snapshot $458. Initial FDV $50k -> $0.00005/TSEA; active upper FDV target
        // $10B (effective $9,994,754,659.87; founder-approved 1 Jan 2027). Both orientations round FDV
        // down: token0 floors WBNB/TSEA (-160350..-38250), token1 ceils the inverted price
        // (38250..160350). Effective launch FDV $49,808.29, strike 108,751,725,172 wei per TSEA
        // (effective tick -160350 / 160350).
        int24 tickLower = tokenIsToken0 ? int24(-160350) : int24(38250);
        int24 tickUpper = tokenIsToken0 ? int24(-38250) : int24(160350);
        int24 expectedTick = tokenIsToken0 ? tickLower : tickUpper;
        uint160 sqrtPriceX96 = TickMath.getSqrtRatioAtTick(expectedTick);
        uint256 strike = 108_751_725_172;

        Bootstrap.DeployConfig memory cfg = Bootstrap.DeployConfig({
            wbnb: WBNB,
            npm: NPM,
            swapRouter: SWAP_ROUTER,
            burnEngineDeployer: address(deployer),
            opsVault: ops,
            bountyVault: bounty,
            communityVault: community,
            founder: founder,
            strikePerTokenWei: strike,
            sqrtPriceX96: sqrtPriceX96,
            expectedTick: expectedTick,
            tickLower: tickLower,
            tickUpper: tickUpper,
            epochDuration: 7 days,
            twapWindow: 3600,
            maxSettleDelay: 1800,
            minSpend: 0.05 ether,
            spendBps: 2500,
            maxSpendPerEpoch: 2 ether,
            maxBuyPerEpoch: 5_000_000e18,
            maxSlippageBps: 150,
            maxTwapRiseTicks: 487,
            deadlineWindow: 300
        });

        uint256 gasBefore = gasleft();
        bootstrap.deploy(cfg);
        emit log_named_uint("bootstrap.deploy gas used", gasBefore - gasleft());

        // token & supply
        TSEA t = TSEA(bootstrap.tsea());
        assertEq(address(t), tseaAddr);
        assertEq(t.name(), "TIDESEAL");
        assertEq(t.symbol(), "TSEA");
        // single-sided mint leaves a tiny rounding dust (wei) that Bootstrap burns
        uint256 supplyAfterDeploy = t.totalSupply();
        assertLe(1_000_000_000e18 - supplyAfterDeploy, 1e6);
        assertGe(supplyAfterDeploy, 1_000_000_000e18 - 1e6);
        assertEq(t.balanceOf(address(bootstrap)), 0);
        assertEq(t.balanceOf(bootstrap.founderPool()), 40_000_000e18);

        // contracts wired at the predicted CREATE addresses
        assertEq(bootstrap.feeRouter(), vm.computeCreateAddress(address(bootstrap), 2));
        assertEq(bootstrap.founderPool(), vm.computeCreateAddress(address(bootstrap), 3));
        assertEq(bootstrap.founderLock(), vm.computeCreateAddress(address(bootstrap), 4));
        assertEq(bootstrap.feeVault(), vm.computeCreateAddress(address(bootstrap), 5));
        assertEq(bootstrap.burnEngine(), vm.computeCreateAddress(address(deployer), 1));

        // FeeVault / LP NFT
        FeeVault fv = FeeVault(bootstrap.feeVault());
        uint256 tid = bootstrap.tokenId();
        assertEq(fv.tokenId(), tid);
        assertEq(INonfungiblePositionManager(NPM).ownerOf(tid), address(fv));

        // pool state
        address pool = bootstrap.pool();
        (uint160 sqrtP, int24 curTick, uint16 obsIdx, uint16 card, uint16 cardNext, uint32 feeProtocol, bool unlocked) =
            IPancakeV3Pool(pool).slot0();
        obsIdx;
        card;
        feeProtocol;
        unlocked;
        assertEq(curTick, expectedTick);
        assertEq(uint256(sqrtP), uint256(sqrtPriceX96));
        // Cardinality is grown separately in multiple transactions; here it must simply be initialized.
        assertGe(cardNext, 1);
        // A small cardinality bump is permissionless and works on the real pool.
        IPancakeV3Pool(pool).increaseObservationCardinalityNext(2);
        (,,,, uint16 cardNextAfter,,) = IPancakeV3Pool(pool).slot0();
        assertEq(cardNextAfter, 2);
        assertGt(IPancakeV3Pool(pool).liquidity(), 0);

        // FounderPool initial state
        FounderPool fp = FounderPool(bootstrap.founderPool());
        assertEq(fp.redeemRemaining(), 5_000_000e18);
        assertEq(fp.commitmentUnvested(), 35_000_000e18);
        assertEq(fp.lastVestMonth(), 36, "commitment cliff month");
        assertEq(fp.month(), 0);

        // permissionless collect with zero fees must not revert and must call FeeRouter.route()
        fv.collect();
        assertEq(t.totalSupply(), supplyAfterDeploy);

        // one-shot + only-deployer guards hold after a real deployment
        vm.prank(makeAddr("not-deployer"));
        vm.expectRevert(Bootstrap.NotDeployer.selector);
        bootstrap.deploy(cfg);
        vm.expectRevert(Bootstrap.AlreadyDone.selector);
        bootstrap.deploy(cfg);
    }
}
