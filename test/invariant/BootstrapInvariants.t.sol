// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Bootstrap} from "../../src/Bootstrap.sol";
import {BurnEngineDeployer} from "../../src/BurnEngineDeployer.sol";
import {TSEA} from "../../src/TSEA.sol";
import {FeeVault} from "../../src/FeeVault.sol";
import {FeeRouter} from "../../src/FeeRouter.sol";
import {FounderPool} from "../../src/FounderPool.sol";
import {FounderLock} from "../../src/FounderLock.sol";
import {BurnEngine} from "../../src/BurnEngine.sol";
import {IPancakeV3Pool} from "../../src/interfaces/IPancakeV3.sol";
import {TickMath} from "../../src/libraries/TickMath.sol";
import {MockWETH} from "../mocks/MockWETH.sol";
import {MockSwapRouter} from "../mocks/MockSwapRouter.sol";
import {MockBootstrapNPM} from "../mocks/MockBootstrapNPM.sol";
import {BootstrapFixture} from "../helpers/BootstrapFixture.sol";

/// @dev Stateful handler driving Bootstrap.deploy through valid configs, non-deployer attempts,
///      invalid configs, late failures (wrong tick, rogue engine helper, mint revert, zero liquidity),
///      post-deploy replay attempts, engine-helper replay, and zero-fee FeeVault.collect pokes.
///      Every expected revert is caught and counted so the invariant suite itself has zero reverts.
contract BootstrapHandler is Test {
    MockWETH public immutable wbnb;
    MockBootstrapNPM public immutable npm;
    MockSwapRouter public immutable swapRouter;
    Bootstrap public immutable bootstrap;
    BurnEngineDeployer public immutable engineDeployer;
    address public immutable deployer;
    address public immutable ops;
    address public immutable bounty;
    address public immutable community;
    address public immutable founder;

    uint256 public ghostDeploySuccess;
    uint256 public ghostValidDeployFailures;
    uint256 public ghostUnexpectedSuccess;
    uint256 public ghostAlreadyDone;
    uint256 public ghostNotDeployer;
    uint256 public ghostBadConfig;
    uint256 public ghostAtomicFail;
    uint256 public ghostEngineRedeployBlocked;
    uint256 public ghostPokeSuccess;
    uint256 public ghostPokeFailures;

    // Snapshot of the single successful deployment.
    address public ghostTsea;
    address public ghostFeeRouter;
    address public ghostBurnEngine;
    address public ghostFounderPool;
    address public ghostFounderLock;
    address public ghostFeeVault;
    address public ghostPool;
    uint256 public ghostTokenId;
    uint256 public ghostSupplyAfterDeploy;
    uint256 public ghostDustBurned;
    uint256 public ghostExpectedDust;
    int24 public ghostExpectedTick;
    int24 public ghostTickLower;
    int24 public ghostTickUpper;

    constructor(
        MockWETH wbnb_,
        MockBootstrapNPM npm_,
        MockSwapRouter swapRouter_,
        Bootstrap bootstrap_,
        BurnEngineDeployer engineDeployer_,
        address ops_,
        address bounty_,
        address community_,
        address founder_
    ) {
        wbnb = wbnb_;
        npm = npm_;
        swapRouter = swapRouter_;
        bootstrap = bootstrap_;
        engineDeployer = engineDeployer_;
        deployer = bootstrap_.deployer();
        ops = ops_;
        bounty = bounty_;
        community = community_;
        founder = founder_;
    }

    function _selector(bytes memory data) internal pure returns (bytes4 sel) {
        if (data.length >= 4) {
            assembly {
                sel := mload(add(data, 32))
            }
        }
    }

    function _cfg(int24 expectedTick, int24 tickLower, int24 tickUpper)
        internal
        view
        returns (Bootstrap.DeployConfig memory cfg)
    {
        cfg = Bootstrap.DeployConfig({
            wbnb: address(wbnb),
            npm: address(npm),
            swapRouter: address(swapRouter),
            burnEngineDeployer: address(engineDeployer),
            opsVault: ops,
            bountyVault: bounty,
            communityVault: community,
            founder: founder,
            strikePerTokenWei: 108_751_725_172,
            sqrtPriceX96: TickMath.getSqrtRatioAtTick(expectedTick),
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
    }

    function _recordDeployment(int24 expectedTick, int24 tickLower, int24 tickUpper, uint256 dust) internal {
        ghostTsea = bootstrap.tsea();
        ghostFeeRouter = bootstrap.feeRouter();
        ghostBurnEngine = bootstrap.burnEngine();
        ghostFounderPool = bootstrap.founderPool();
        ghostFounderLock = bootstrap.founderLock();
        ghostFeeVault = bootstrap.feeVault();
        ghostPool = bootstrap.pool();
        ghostTokenId = bootstrap.tokenId();
        ghostExpectedTick = expectedTick;
        ghostTickLower = tickLower;
        ghostTickUpper = tickUpper;
        ghostExpectedDust = dust;
        ghostSupplyAfterDeploy = TSEA(ghostTsea).totalSupply();
        ghostDustBurned = 1_000_000_000e18 - ghostSupplyAfterDeploy;
    }

    function _specTicks() internal view returns (int24 expectedTick, int24 tickLower, int24 tickUpper) {
        bool tokenIsToken0 = vm.computeCreateAddress(address(bootstrap), 1) < address(wbnb);
        // Active spec v1.5 range (founder-approved $10B upper FDV target): token0 -160350..-38250,
        // token1 38250..160350.
        if (tokenIsToken0) return (-160350, -160350, -38250);
        return (160350, 38250, 160350);
    }

    function _expectedAtBoundary(int24 tickLower, int24 tickUpper) internal view returns (int24) {
        bool tokenIsToken0 = vm.computeCreateAddress(address(bootstrap), 1) < address(wbnb);
        return tokenIsToken0 ? tickLower : tickUpper;
    }

    /// @dev Deploy once with one of four valid configs (different ticks/ranges and dust 0..12,345 wei).
    function deploy(uint8 variant) external {
        if (bootstrap.done()) return;
        uint8 v = variant % 4;
        (int24 specExpected, int24 specLower, int24 specUpper) = _specTicks();
        int24 expectedTick;
        int24 tickLower;
        int24 tickUpper;
        uint256 dust;
        if (v == 0) {
            expectedTick = specExpected;
            tickLower = specLower;
            tickUpper = specUpper;
            dust = 0;
        } else if (v == 1) {
            expectedTick = specExpected;
            tickLower = specLower;
            tickUpper = specUpper;
            dust = 1;
        } else if (v == 2) {
            tickLower = -500;
            tickUpper = 500;
            expectedTick = _expectedAtBoundary(tickLower, tickUpper);
            dust = 921;
        } else {
            tickLower = -1500;
            tickUpper = -500;
            expectedTick = _expectedAtBoundary(tickLower, tickUpper);
            dust = 12_345;
        }
        npm.setDust(dust);
        Bootstrap.DeployConfig memory cfg = _cfg(expectedTick, tickLower, tickUpper);
        vm.prank(deployer);
        try bootstrap.deploy(cfg) {
            ghostDeploySuccess += 1;
            _recordDeployment(expectedTick, tickLower, tickUpper, dust);
        } catch {
            ghostValidDeployFailures += 1;
        }
    }

    /// @dev Any non-deployer must always get NotDeployer, before and after a successful deploy.
    function deployAsNonDeployer(uint8 variant, uint96 whoSeed) external {
        address who = address(uint160(uint256(keccak256(abi.encode(variant, whoSeed)))));
        if (who == deployer || who == address(0)) who = address(0xBEEF);
        int24 expectedTick = variant % 2 == 0 ? int24(-160350) : int24(160350);
        int24 tickLower = variant % 2 == 0 ? int24(-160350) : int24(38250);
        int24 tickUpper = variant % 2 == 0 ? int24(-38250) : int24(160350);
        Bootstrap.DeployConfig memory cfg = _cfg(expectedTick, tickLower, tickUpper);
        vm.prank(who);
        try bootstrap.deploy(cfg) {
            ghostUnexpectedSuccess += 1;
        } catch (bytes memory err) {
            if (_selector(err) == Bootstrap.NotDeployer.selector) ghostNotDeployer += 1;
            else ghostUnexpectedSuccess += 1;
        }
    }

    /// @dev Bad configs from the deployer must revert BadConfig without setting done or deploying.
    function deployInvalidConfig(uint8 kind) external {
        if (bootstrap.done()) return;
        Bootstrap.DeployConfig memory cfg = _cfg(-160350, -160350, -38250);
        uint8 k = kind % 12;
        if (k == 0) cfg.wbnb = address(0);
        else if (k == 1) cfg.npm = address(0);
        else if (k == 2) cfg.swapRouter = address(0);
        else if (k == 3) cfg.burnEngineDeployer = address(0);
        else if (k == 4) cfg.opsVault = address(0);
        else if (k == 5) cfg.bountyVault = address(0);
        else if (k == 6) cfg.communityVault = address(0);
        else if (k == 7) cfg.founder = address(0);
        else if (k == 8) cfg.tickLower = cfg.tickUpper;
        else if (k == 9) cfg.tickLower = cfg.tickLower + 1;
        else if (k == 10) cfg.tickUpper = cfg.tickUpper - 1;
        else cfg.sqrtPriceX96 = 0;

        vm.prank(deployer);
        try bootstrap.deploy(cfg) {
            ghostUnexpectedSuccess += 1;
        } catch (bytes memory err) {
            if (_selector(err) == Bootstrap.BadConfig.selector) ghostBadConfig += 1;
            else ghostUnexpectedSuccess += 1;
        }
    }

    /// @dev Late failures must roll back the whole deployment (atomicity) and keep the one-shot usable.
    function deployAtomicFailure(uint8 kind) external {
        if (bootstrap.done()) return;
        uint8 k = kind % 4;
        (int24 expectedTick, int24 tickLower, int24 tickUpper) = _specTicks();
        if (k == 0) {
            // expectedTick stays at the range boundary, sqrtPriceX96 maps one spacing away -> PoolTickMismatch.
            Bootstrap.DeployConfig memory cfg = _cfg(expectedTick, tickLower, tickUpper);
            cfg.sqrtPriceX96 = TickMath.getSqrtRatioAtTick(expectedTick == tickLower ? tickLower + 50 : tickUpper - 50);
            vm.prank(deployer);
            try bootstrap.deploy(cfg) {
                ghostUnexpectedSuccess += 1;
            } catch (bytes memory err) {
                if (_selector(err) == Bootstrap.PoolTickMismatch.selector) ghostAtomicFail += 1;
                else ghostUnexpectedSuccess += 1;
            }
        } else if (k == 1) {
            // Helper tied to another controller -> OnlyController after TSEA/FeeRouter/FounderPool/FounderLock.
            BurnEngineDeployer rogue = new BurnEngineDeployer(address(0xB0B));
            Bootstrap.DeployConfig memory cfg = _cfg(expectedTick, tickLower, tickUpper);
            cfg.burnEngineDeployer = address(rogue);
            vm.prank(deployer);
            try bootstrap.deploy(cfg) {
                ghostUnexpectedSuccess += 1;
            } catch (bytes memory err) {
                if (_selector(err) == BurnEngineDeployer.OnlyController.selector) ghostAtomicFail += 1;
                else ghostUnexpectedSuccess += 1;
            }
        } else if (k == 2) {
            npm.setRevertMint(true);
            vm.prank(deployer);
            try bootstrap.deploy(_cfg(expectedTick, tickLower, tickUpper)) {
                ghostUnexpectedSuccess += 1;
            } catch (bytes memory err) {
                if (_selector(err) == bytes4(keccak256("Error(string)"))) ghostAtomicFail += 1;
                else ghostUnexpectedSuccess += 1;
            }
            npm.setRevertMint(false);
        } else {
            npm.setZeroLiquidity(true);
            vm.prank(deployer);
            try bootstrap.deploy(_cfg(expectedTick, tickLower, tickUpper)) {
                ghostUnexpectedSuccess += 1;
            } catch (bytes memory err) {
                if (_selector(err) == Bootstrap.LiquidityZero.selector) ghostAtomicFail += 1;
                else ghostUnexpectedSuccess += 1;
            }
            npm.setZeroLiquidity(false);
        }
    }

    /// @dev Post-deploy replay: deployer gets AlreadyDone, anyone else gets NotDeployer.
    function attemptRedeploy(uint8 variant) external {
        if (!bootstrap.done()) return;
        int24 expectedTick = variant % 2 == 0 ? int24(-160350) : int24(160350);
        int24 tickLower = variant % 2 == 0 ? int24(-160350) : int24(38250);
        int24 tickUpper = variant % 2 == 0 ? int24(-38250) : int24(160350);
        Bootstrap.DeployConfig memory cfg = _cfg(expectedTick, tickLower, tickUpper);

        vm.prank(deployer);
        try bootstrap.deploy(cfg) {
            ghostUnexpectedSuccess += 1;
        } catch (bytes memory err) {
            if (_selector(err) == Bootstrap.AlreadyDone.selector) ghostAlreadyDone += 1;
            else ghostUnexpectedSuccess += 1;
        }

        vm.prank(address(0xCAFE));
        try bootstrap.deploy(cfg) {
            ghostUnexpectedSuccess += 1;
        } catch (bytes memory err) {
            if (_selector(err) == Bootstrap.NotDeployer.selector) ghostNotDeployer += 1;
            else ghostUnexpectedSuccess += 1;
        }
    }

    /// @dev Even its controller cannot make BurnEngineDeployer deploy a second BurnEngine.
    function tryEngineRedeploy() external {
        if (!engineDeployer.used()) return;
        vm.prank(address(bootstrap));
        try engineDeployer.deployBurnEngine(
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            int24(0),
            int24(0)
        ) {
            ghostUnexpectedSuccess += 1;
        } catch (bytes memory err) {
            if (_selector(err) == BurnEngineDeployer.AlreadyUsed.selector) ghostEngineRedeployBlocked += 1;
            else ghostUnexpectedSuccess += 1;
        }
    }

    /// @dev Permissionless zero-fee FeeVault.collect after deploy must succeed as a no-op.
    function poke() external {
        if (!bootstrap.done()) return;
        try FeeVault(bootstrap.feeVault()).collect() {
            ghostPokeSuccess += 1;
        } catch {
            ghostPokeFailures += 1;
        }
    }
}

contract BootstrapInvariantTest is BootstrapFixture {
    BootstrapHandler internal handler;

    function setUp() public {
        _setUpBootstrapFixture();
        handler =
            new BootstrapHandler(wbnb, npm, swapRouter, bootstrap, engineDeployer, ops, bounty, community, founder);
        targetContract(address(handler));
    }

    /// @notice At most one successful deploy; replay/unauthorized/invalid/atomic-fail paths never succeed.
    function invariant_OneShotOutcomes() public view {
        assertLe(handler.ghostDeploySuccess(), 1, "deployed more than once");
        assertEq(handler.ghostDeploySuccess(), bootstrap.done() ? 1 : 0, "deploy count != done flag");
        assertEq(handler.ghostValidDeployFailures(), 0, "valid config failed to deploy");
        assertEq(handler.ghostUnexpectedSuccess(), 0, "unauthorized/replay/invalid call succeeded");
        assertEq(handler.ghostPokeFailures(), 0, "post-deploy zero-fee collect reverted");
    }

    /// @notice Pre-deploy state is untouched by failed attempts; post-deploy state matches predicted CREATEs.
    function invariant_DeployStateMatchesDone() public view {
        assertEq(bootstrap.deployer(), handler.deployer(), "deployer immutable changed");
        assertEq(bootstrap.deployer(), address(this), "deployer != test");

        if (!bootstrap.done()) {
            assertEq(bootstrap.tsea(), address(0), "tsea set before done");
            assertEq(bootstrap.feeVault(), address(0), "feeVault set before done");
            assertEq(bootstrap.feeRouter(), address(0), "feeRouter set before done");
            assertEq(bootstrap.burnEngine(), address(0), "burnEngine set before done");
            assertEq(bootstrap.founderPool(), address(0), "founderPool set before done");
            assertEq(bootstrap.founderLock(), address(0), "founderLock set before done");
            assertEq(bootstrap.pool(), address(0), "pool set before done");
            assertEq(bootstrap.tokenId(), 0, "tokenId set before done");
            assertFalse(npm.initialized(), "pool initialized before done");
            assertFalse(npm.pool().initialized(), "pool contract initialized before done");
            assertFalse(engineDeployer.used(), "engine helper used before done");
            assertEq(handler.ghostTsea(), address(0), "ghost recorded before done");
            return;
        }

        // Every child sits at the deterministic CREATE address documented in DEPLOYMENT.md.
        assertEq(bootstrap.tsea(), vm.computeCreateAddress(address(bootstrap), 1), "tsea address");
        assertEq(bootstrap.feeRouter(), vm.computeCreateAddress(address(bootstrap), 2), "feeRouter address");
        assertEq(bootstrap.founderPool(), vm.computeCreateAddress(address(bootstrap), 3), "founderPool address");
        assertEq(bootstrap.founderLock(), vm.computeCreateAddress(address(bootstrap), 4), "founderLock address");
        assertEq(bootstrap.feeVault(), vm.computeCreateAddress(address(bootstrap), 5), "feeVault address");
        assertEq(bootstrap.burnEngine(), vm.computeCreateAddress(address(engineDeployer), 1), "burnEngine address");
        assertEq(bootstrap.pool(), address(npm.pool()), "pool address");

        // Deployed state never drifts from the snapshot recorded at deploy time.
        assertEq(bootstrap.tsea(), handler.ghostTsea(), "tsea drifted");
        assertEq(bootstrap.feeRouter(), handler.ghostFeeRouter(), "feeRouter drifted");
        assertEq(bootstrap.burnEngine(), handler.ghostBurnEngine(), "burnEngine drifted");
        assertEq(bootstrap.founderPool(), handler.ghostFounderPool(), "founderPool drifted");
        assertEq(bootstrap.founderLock(), handler.ghostFounderLock(), "founderLock drifted");
        assertEq(bootstrap.feeVault(), handler.ghostFeeVault(), "feeVault drifted");
        assertEq(bootstrap.pool(), handler.ghostPool(), "pool drifted");
        assertEq(bootstrap.tokenId(), handler.ghostTokenId(), "tokenId drifted");
        assertGt(bootstrap.tokenId(), 0, "tokenId zero");

        assertTrue(npm.initialized(), "pool not initialized");
        assertTrue(npm.pool().initialized(), "pool contract not initialized");
        assertTrue(engineDeployer.used(), "engine helper not used");
        assertEq(engineDeployer.controller(), address(bootstrap), "engine helper controller");

        assertGt(bootstrap.tsea().code.length, 0, "no tsea code");
        assertGt(bootstrap.feeVault().code.length, 0, "no feeVault code");
        assertGt(bootstrap.feeRouter().code.length, 0, "no feeRouter code");
        assertGt(bootstrap.burnEngine().code.length, 0, "no burnEngine code");
        assertGt(bootstrap.founderPool().code.length, 0, "no founderPool code");
        assertGt(bootstrap.founderLock().code.length, 0, "no founderLock code");
        assertGt(bootstrap.pool().code.length, 0, "no pool code");
    }

    /// @notice Post-deploy wiring, params, supply, balances, and NFT ownership stay consistent.
    function invariant_PostDeployParamsAndBalances() public view {
        if (!bootstrap.done()) return;

        TSEA t = TSEA(handler.ghostTsea());
        assertEq(t.totalSupply(), handler.ghostSupplyAfterDeploy(), "supply changed after deploy");
        assertEq(t.totalSupply(), 1_000_000_000e18 - handler.ghostDustBurned(), "supply != 1B - dust");
        assertEq(handler.ghostDustBurned(), handler.ghostExpectedDust(), "burned dust != mint dust");
        assertLe(handler.ghostDustBurned(), 12_345, "dust above fixture bound");
        assertEq(t.balanceOf(address(bootstrap)), 0, "Bootstrap holds TSEA dust");
        assertEq(t.balanceOf(handler.ghostFounderPool()), 40_000_000e18, "FounderPool seed");
        assertEq(t.balanceOf(handler.ghostFeeVault()), 0, "FeeVault holds TSEA");
        assertEq(t.balanceOf(handler.ghostFounderLock()), 0, "FounderLock holds TSEA");
        assertEq(t.balanceOf(handler.ghostPool()), 960_000_000e18 - handler.ghostDustBurned(), "LP funding");

        // LP NFT is owned by FeeVault; the vault bound the immutable tokenId, NPM, router, and pair.
        uint256 tid = handler.ghostTokenId();
        assertEq(npm.ownerOf(tid), handler.ghostFeeVault(), "FeeVault does not own LP NFT");
        FeeVault fv = FeeVault(handler.ghostFeeVault());
        assertEq(fv.tokenId(), tid, "vault tokenId");
        assertEq(address(fv.NPM()), address(npm), "vault NPM");
        assertEq(address(fv.feeRouter()), handler.ghostFeeRouter(), "vault router");
        assertEq(fv.token0(), npm.token0(), "vault token0");
        assertEq(fv.token1(), npm.token1(), "vault token1");
        assertEq(uint256(fv.POOL_FEE()), 2500, "vault pool fee");
        assertEq(fv.token0(), handler.ghostTsea() < address(wbnb) ? handler.ghostTsea() : address(wbnb), "token0 order");
        assertEq(fv.token1(), handler.ghostTsea() < address(wbnb) ? address(wbnb) : handler.ghostTsea(), "token1 order");

        // Pool tick and recorded position range match the config chosen in deploy().
        (uint160 sqrtP, int24 curTick,,,,,) = IPancakeV3Pool(handler.ghostPool()).slot0();
        assertEq(curTick, handler.ghostExpectedTick(), "pool tick != expectedTick");
        assertEq(uint256(sqrtP), uint256(TickMath.getSqrtRatioAtTick(handler.ghostExpectedTick())), "sqrt price");
        MockBootstrapNPM.Pos memory pos = npm.position(tid);
        assertEq(pos.owner, handler.ghostFeeVault(), "position owner");
        assertEq(pos.tickLower, handler.ghostTickLower(), "position tickLower");
        assertEq(pos.tickUpper, handler.ghostTickUpper(), "position tickUpper");
        assertEq(uint256(pos.fee), 2500, "position fee");
        assertGt(uint256(pos.liquidity), 0, "position liquidity");

        // FeeRouter wiring.
        FeeRouter fr = FeeRouter(handler.ghostFeeRouter());
        assertEq(address(fr.TSEA()), handler.ghostTsea(), "router TSEA");
        assertEq(address(fr.WBNB()), address(wbnb), "router WBNB");
        assertEq(fr.burnEngine(), handler.ghostBurnEngine(), "router engine");
        assertEq(fr.opsVault(), ops, "router ops");
        assertEq(fr.bountyVault(), bounty, "router bounty");
        assertEq(fr.communityVault(), community, "router community");

        // BurnEngine wiring and immutable parameters.
        BurnEngine engine = BurnEngine(handler.ghostBurnEngine());
        assertEq(address(engine.TSEA()), handler.ghostTsea(), "engine TSEA");
        assertEq(address(engine.WBNB()), address(wbnb), "engine WBNB");
        assertEq(address(engine.pool()), handler.ghostPool(), "engine pool");
        assertEq(address(engine.swapRouter()), address(swapRouter), "engine router");
        assertEq(address(engine.founderPool()), handler.ghostFounderPool(), "engine founderPool");
        assertEq(engine.startTime(), START, "engine startTime");
        assertEq(engine.epochDuration(), EPOCH, "engine epochDuration");
        assertEq(engine.twapWindow(), TWAP_WINDOW, "engine twapWindow");
        assertEq(engine.maxSettleDelay(), MAX_DELAY, "engine maxSettleDelay");
        assertEq(engine.minSpend(), MIN_SPEND, "engine minSpend");
        assertEq(engine.spendBps(), SPEND_BPS, "engine spendBps");
        assertEq(engine.maxSpendPerEpoch(), MAX_SPEND, "engine maxSpendPerEpoch");
        assertEq(engine.maxBuyPerEpoch(), MAX_BUY, "engine maxBuyPerEpoch");
        assertEq(engine.maxSlippageBps(), SLIPPAGE_BPS, "engine maxSlippageBps");
        assertEq(engine.maxTwapRiseTicks(), RISE_TICKS, "engine maxTwapRiseTicks");
        assertEq(engine.deadlineWindow(), DEADLINE, "engine deadlineWindow");
        assertEq(engine.tokenIsToken0(), handler.ghostTsea() < address(wbnb), "engine tokenIsToken0");
        assertEq(engine.lastFinalizedEpoch(), 0, "engine finalized epoch");
        assertFalse(engine.lastTwapSet(), "engine twap baseline");

        // FounderPool / FounderLock wiring and untouched launch state.
        FounderPool fp = FounderPool(handler.ghostFounderPool());
        assertEq(address(fp.TSEA()), handler.ghostTsea(), "pool TSEA");
        assertEq(address(fp.WBNB()), address(wbnb), "pool WBNB");
        assertEq(address(fp.feeRouter()), handler.ghostFeeRouter(), "pool router");
        assertEq(address(fp.founderLock()), handler.ghostFounderLock(), "pool lock");
        assertEq(fp.founder(), founder, "pool founder");
        assertEq(fp.burnEngine(), handler.ghostBurnEngine(), "pool engine");
        assertEq(fp.launchTime(), START, "pool launchTime");
        assertEq(fp.strikePerTokenWei(), STRIKE, "pool strike");
        assertEq(fp.redeemRemaining(), 5_000_000e18, "pool redeemRemaining");
        assertEq(fp.commitmentUnvested(), 35_000_000e18, "pool commitmentUnvested");
        assertEq(fp.lastVestMonth(), 36, "pool lastVestMonth (36-month Commitment cliff)");
        assertEq(fp.redeemExercised(), 0, "pool redeemExercised");
        assertEq(fp.month(), 0, "pool month");

        FounderLock fl = FounderLock(handler.ghostFounderLock());
        assertEq(address(fl.TSEA()), handler.ghostTsea(), "lock TSEA");
        assertEq(fl.founder(), founder, "lock founder");
        assertEq(fl.pool(), handler.ghostFounderPool(), "lock pool");
        assertEq(fl.launchTime(), START, "lock launchTime");
        assertEq(fl.redeemTotal(), 0, "lock redeemTotal");
        assertEq(fl.redeemTrancheCount(), 0, "lock redeemTrancheCount");
        assertEq(fl.redeemReleased(), 0, "lock redeemReleased");
        assertEq(fl.commitmentVested(), 0, "lock commitmentVested");
        assertEq(fl.commitmentClaimed(), 0, "lock commitmentClaimed");
    }

    /// @notice No deployed contract (or Bootstrap/helper) exposes owner/admin/upgrade/withdraw selectors.
    function invariant_NoAdminSelectors() public view {
        address[8] memory targets = [
            address(bootstrap),
            handler.ghostTsea(),
            handler.ghostFeeVault(),
            handler.ghostFeeRouter(),
            handler.ghostBurnEngine(),
            handler.ghostFounderPool(),
            handler.ghostFounderLock(),
            address(engineDeployer)
        ];
        string[7] memory forbidden = [
            "owner()",
            "transferOwnership(address)",
            "renounceOwnership()",
            "upgradeTo(address)",
            "withdraw(address)",
            "sweep(address)",
            "rescue(address)"
        ];
        for (uint256 i; i < targets.length; i++) {
            if (targets[i] == address(0)) continue;
            for (uint256 j; j < forbidden.length; j++) {
                (bool ok,) = targets[i].staticcall(abi.encodeWithSignature(forbidden[j], address(this)));
                assertFalse(ok, forbidden[j]);
            }
        }
    }
}
