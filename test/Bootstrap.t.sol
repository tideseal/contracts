// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {BootstrapFixture} from "./helpers/BootstrapFixture.sol";
import {MockBootstrapNPM} from "./mocks/MockBootstrapNPM.sol";
import {Bootstrap} from "../src/Bootstrap.sol";
import {BurnEngineDeployer} from "../src/BurnEngineDeployer.sol";
import {TSEA} from "../src/TSEA.sol";
import {FeeVault} from "../src/FeeVault.sol";
import {FeeRouter} from "../src/FeeRouter.sol";
import {FounderPool} from "../src/FounderPool.sol";
import {FounderLock} from "../src/FounderLock.sol";
import {BurnEngine} from "../src/BurnEngine.sol";
import {TickMath} from "../src/libraries/TickMath.sol";

contract BootstrapTest is BootstrapFixture {
    function setUp() public {
        _setUpBootstrapFixture();
    }

    function _emptyCfg() internal pure returns (Bootstrap.DeployConfig memory cfg) {}

    function test_DeployerRecordedAndNotDone() public view {
        assertEq(bootstrap.deployer(), address(this));
        assertFalse(bootstrap.done());
        assertEq(bootstrap.tsea(), address(0));
    }

    function test_OnlyDeployerCanCallDeploy() public {
        vm.prank(makeAddr("not-deployer"));
        vm.expectRevert(Bootstrap.NotDeployer.selector);
        bootstrap.deploy(_emptyCfg());
        assertFalse(bootstrap.done());
    }

    function test_BadConfigRevertsBeforeSettingDone() public {
        vm.expectRevert(Bootstrap.BadConfig.selector);
        bootstrap.deploy(_emptyCfg());
        assertFalse(bootstrap.done());
        assertEq(bootstrap.tsea(), address(0));
    }

    function test_DeployWiresPredictedAddressesAndBurnsDust() public {
        uint256 dust = 921;
        bootstrap.deploy(_specCfg());

        assertTrue(bootstrap.done());
        assertEq(bootstrap.deployer(), address(this));

        address tseaAddr = vm.computeCreateAddress(address(bootstrap), 1);
        address routerAddr = vm.computeCreateAddress(address(bootstrap), 2);
        address poolAddr = vm.computeCreateAddress(address(bootstrap), 3);
        address lockAddr = vm.computeCreateAddress(address(bootstrap), 4);
        address vaultAddr = vm.computeCreateAddress(address(bootstrap), 5);
        address engineAddr = vm.computeCreateAddress(address(engineDeployer), 1);

        assertEq(bootstrap.tsea(), tseaAddr);
        assertEq(bootstrap.feeRouter(), routerAddr);
        assertEq(bootstrap.founderPool(), poolAddr);
        assertEq(bootstrap.founderLock(), lockAddr);
        assertEq(bootstrap.feeVault(), vaultAddr);
        assertEq(bootstrap.burnEngine(), engineAddr);
        assertEq(bootstrap.pool(), address(npm.pool()));
        assertGt(tseaAddr.code.length, 0);
        assertGt(routerAddr.code.length, 0);
        assertGt(poolAddr.code.length, 0);
        assertGt(lockAddr.code.length, 0);
        assertGt(vaultAddr.code.length, 0);
        assertGt(engineAddr.code.length, 0);
        assertTrue(engineDeployer.used());

        // Supply: 1B minted, 960M - dust moved into the LP position, 40M seeded to FounderPool, dust burned.
        assertEq(bootstrap.LP_AMOUNT(), 960_000_000e18);
        assertEq(bootstrap.FOUNDER_POOL_AMOUNT(), 40_000_000e18);
        TSEA t = TSEA(tseaAddr);
        assertEq(t.totalSupply(), 1_000_000_000e18 - dust);
        assertEq(t.balanceOf(address(bootstrap)), 0, "Bootstrap holds TSEA dust");
        assertEq(t.balanceOf(poolAddr), 40_000_000e18);
        assertEq(t.balanceOf(vaultAddr), 0);
        assertEq(t.balanceOf(lockAddr), 0);
        assertEq(t.balanceOf(address(npm.pool())), 960_000_000e18 - dust);

        // FeeVault binds the exact tokenId minted to its predicted address by Bootstrap.
        uint256 tid = bootstrap.tokenId();
        assertEq(tid, 1);
        assertEq(npm.ownerOf(tid), vaultAddr);
        FeeVault fv = FeeVault(vaultAddr);
        assertEq(fv.tokenId(), tid);
        assertEq(address(fv.NPM()), address(npm));
        assertEq(address(fv.feeRouter()), routerAddr);
        assertEq(fv.token0(), npm.token0());
        assertEq(fv.token1(), npm.token1());
        assertEq(fv.POOL_FEE(), 2500);
        assertTrue(
            (fv.token0() == tseaAddr && fv.token1() == address(wbnb))
                || (fv.token0() == address(wbnb) && fv.token1() == tseaAddr)
        );

        // FeeRouter immutables.
        FeeRouter fr = FeeRouter(routerAddr);
        assertEq(address(fr.TSEA()), tseaAddr);
        assertEq(address(fr.WBNB()), address(wbnb));
        assertEq(fr.burnEngine(), engineAddr);
        assertEq(fr.opsVault(), ops);
        assertEq(fr.bountyVault(), bounty);
        assertEq(fr.communityVault(), community);

        // FounderPool / FounderLock immutables and initial balances.
        FounderPool fp = FounderPool(poolAddr);
        assertEq(address(fp.TSEA()), tseaAddr);
        assertEq(address(fp.WBNB()), address(wbnb));
        assertEq(address(fp.feeRouter()), routerAddr);
        assertEq(address(fp.founderLock()), lockAddr);
        assertEq(fp.founder(), founder);
        assertEq(fp.burnEngine(), engineAddr);
        assertEq(fp.launchTime(), START);
        assertEq(fp.strikePerTokenWei(), STRIKE);
        assertEq(fp.redeemRemaining(), 5_000_000e18);
        assertEq(fp.commitmentUnvested(), 35_000_000e18);
        assertEq(fp.lastVestMonth(), 36, "commitment cliff month");
        assertEq(fp.redeemExercised(), 0);

        FounderLock fl = FounderLock(lockAddr);
        assertEq(address(fl.TSEA()), tseaAddr);
        assertEq(fl.founder(), founder);
        assertEq(fl.pool(), poolAddr);
        assertEq(fl.launchTime(), START);
        assertEq(fl.redeemTotal(), 0);
        assertEq(fl.commitmentVested(), 0);

        // BurnEngine immutables mirror the config and the predicted address ordering.
        BurnEngine engine = BurnEngine(engineAddr);
        assertEq(address(engine.TSEA()), tseaAddr);
        assertEq(address(engine.WBNB()), address(wbnb));
        assertEq(address(engine.pool()), address(npm.pool()));
        assertEq(address(engine.swapRouter()), address(swapRouter));
        assertEq(address(engine.founderPool()), poolAddr);
        assertEq(engine.startTime(), START);
        assertEq(engine.epochDuration(), EPOCH);
        assertEq(engine.twapWindow(), TWAP_WINDOW);
        assertEq(engine.maxSettleDelay(), MAX_DELAY);
        assertEq(engine.minSpend(), MIN_SPEND);
        assertEq(engine.spendBps(), SPEND_BPS);
        assertEq(engine.maxSpendPerEpoch(), MAX_SPEND);
        assertEq(engine.maxBuyPerEpoch(), MAX_BUY);
        assertEq(engine.maxSlippageBps(), SLIPPAGE_BPS);
        assertEq(engine.maxTwapRiseTicks(), RISE_TICKS);
        assertEq(engine.deadlineWindow(), DEADLINE);
        assertEq(engine.tokenIsToken0(), tseaAddr < address(wbnb));
        assertEq(engine.lastFinalizedEpoch(), 0);
        assertFalse(engine.lastTwapSet());

        // Pool initialized at the exact sqrt price / expected tick and LP range recorded by NPM.
        (uint160 sqrtP, int24 curTick,,,,,) = npm.pool().slot0();
        assertEq(uint256(sqrtP), uint256(_specCfg().sqrtPriceX96));
        assertEq(curTick, _specCfg().expectedTick);
        MockBootstrapNPM.Pos memory pos;
        pos = npm.position(tid);
        assertEq(pos.owner, vaultAddr);
        assertEq(pos.tickLower, _specCfg().tickLower);
        assertEq(pos.tickUpper, _specCfg().tickUpper);
        assertEq(pos.fee, 2500);
        assertGt(pos.liquidity, 0);

        // Permissionless zero-fee collect after deployment is a no-op and does not revert.
        fv.collect();
        assertEq(t.totalSupply(), 1_000_000_000e18 - dust);
        assertEq(npm.collectCalls(), 1);
    }

    function test_DeploySecondCallRevertsAlreadyDone() public {
        Bootstrap.DeployConfig memory cfg = _specCfg();
        bootstrap.deploy(cfg);
        address tseaAddr = bootstrap.tsea();
        uint256 tid = bootstrap.tokenId();
        uint256 supply = TSEA(tseaAddr).totalSupply();

        vm.expectRevert(Bootstrap.AlreadyDone.selector);
        bootstrap.deploy(cfg);
        assertEq(bootstrap.tsea(), tseaAddr);
        assertEq(bootstrap.tokenId(), tid);
        assertEq(TSEA(tseaAddr).totalSupply(), supply);
        assertEq(npm.mintCalls(), 1);

        vm.prank(makeAddr("not-deployer"));
        vm.expectRevert(Bootstrap.NotDeployer.selector);
        bootstrap.deploy(cfg);
        assertEq(bootstrap.tsea(), tseaAddr);
    }

    function test_InvalidConfigsRevertBeforeSettingDone() public {
        for (uint8 k; k < 15; k++) {
            Bootstrap.DeployConfig memory cfg = _specCfg();
            if (k == 0) cfg.wbnb = address(0);
            else if (k == 1) cfg.npm = address(0);
            else if (k == 2) cfg.swapRouter = address(0);
            else if (k == 3) cfg.burnEngineDeployer = address(0);
            else if (k == 4) cfg.opsVault = address(0);
            else if (k == 5) cfg.bountyVault = address(0);
            else if (k == 6) cfg.communityVault = address(0);
            else if (k == 7) cfg.founder = address(0);
            else if (k == 8) cfg.tickLower = cfg.tickUpper; // lower >= upper
            else if (k == 9) cfg.tickLower = cfg.tickLower + 1; // not a multiple of 50
            else if (k == 10) cfg.tickUpper = cfg.tickUpper - 1; // not a multiple of 50
            else if (k == 11) cfg.sqrtPriceX96 = 0;
            else if (k == 12) cfg.expectedTick = cfg.expectedTick + 50; // expectedTick not at range boundary
            else if (k == 13) cfg.tickLower = -887300; // below TickMath MIN_TICK
            else cfg.tickUpper = 887300; // above TickMath MAX_TICK

            vm.expectRevert(Bootstrap.BadConfig.selector);
            bootstrap.deploy(cfg);
            assertFalse(bootstrap.done());
            assertEq(bootstrap.tsea(), address(0));
            assertEq(bootstrap.tokenId(), 0);
        }
        assertFalse(npm.initialized());
        assertFalse(engineDeployer.used());
    }

    function test_DeployRevertsOnWrongExpectedTickAtomically() public {
        Bootstrap.DeployConfig memory bad = _specCfg();
        // Keep expectedTick at the range boundary; make sqrtPriceX96 map one tick spacing away.
        bad.sqrtPriceX96 = TickMath.getSqrtRatioAtTick(bad.expectedTick + 50);

        vm.expectRevert(Bootstrap.PoolTickMismatch.selector);
        bootstrap.deploy(bad);

        // Nothing was deployed; Creating the pool reverted with the transaction.
        assertFalse(bootstrap.done());
        assertFalse(npm.initialized());
        assertFalse(npm.pool().initialized());
        assertFalse(engineDeployer.used());
        assertEq(bootstrap.tsea(), address(0));
        assertEq(bootstrap.pool(), address(0));
        assertEq(bootstrap.tokenId(), 0);
        assertEq(vm.computeCreateAddress(address(bootstrap), 1).code.length, 0);

        // The same Bootstrap can still be used once with a consistent config.
        bootstrap.deploy(_specCfg());
        assertTrue(bootstrap.done());
    }

    function test_DeployRevertsOnSameTickWrongSqrtPriceAtomically() public {
        npm.setMispricedPool(true);
        vm.expectRevert(Bootstrap.PoolPriceMismatch.selector);
        bootstrap.deploy(_specCfg());
        assertFalse(bootstrap.done());
        assertFalse(npm.initialized());
        assertEq(bootstrap.tsea(), address(0));
        assertFalse(engineDeployer.used());

        npm.setMispricedPool(false);
        bootstrap.deploy(_specCfg());
        assertTrue(bootstrap.done());
    }

    function test_DeployRevertsWhenEngineDeployerNotControllerAtomically() public {
        BurnEngineDeployer rogue = new BurnEngineDeployer(makeAddr("not-bootstrap"));
        Bootstrap.DeployConfig memory cfg = _specCfg();
        cfg.burnEngineDeployer = address(rogue);

        vm.expectRevert(BurnEngineDeployer.OnlyController.selector);
        bootstrap.deploy(cfg);

        assertFalse(bootstrap.done());
        assertFalse(rogue.used());
        assertFalse(engineDeployer.used());
        assertFalse(npm.initialized());
        assertEq(bootstrap.tsea(), address(0));
        assertEq(bootstrap.burnEngine(), address(0));
        assertEq(bootstrap.tokenId(), 0);
        assertEq(vm.computeCreateAddress(address(bootstrap), 1).code.length, 0);

        bootstrap.deploy(_specCfg());
        assertTrue(bootstrap.done());
    }

    function test_DeployIsAtomicOnMintRevertAndZeroLiquidityThenRetryWorks() public {
        Bootstrap.DeployConfig memory cfg = _specCfg();

        npm.setRevertMint(true);
        vm.expectRevert(bytes("MINT_REVERT"));
        bootstrap.deploy(cfg);
        assertFalse(bootstrap.done());
        assertFalse(npm.initialized());
        assertFalse(npm.pool().initialized());
        assertFalse(engineDeployer.used());
        assertEq(bootstrap.tsea(), address(0));
        assertEq(bootstrap.feeRouter(), address(0));
        assertEq(bootstrap.founderPool(), address(0));
        assertEq(bootstrap.founderLock(), address(0));
        assertEq(bootstrap.burnEngine(), address(0));
        assertEq(bootstrap.tokenId(), 0);

        npm.setRevertMint(false);
        npm.setZeroLiquidity(true);
        vm.expectRevert(Bootstrap.LiquidityZero.selector);
        bootstrap.deploy(cfg);
        assertFalse(bootstrap.done());
        assertFalse(npm.initialized());
        assertFalse(engineDeployer.used());
        assertEq(bootstrap.tsea(), address(0));
        assertEq(bootstrap.feeVault(), address(0));
        assertEq(bootstrap.tokenId(), 0);
        assertEq(npm.mintCalls(), 0);

        npm.setZeroLiquidity(false);
        bootstrap.deploy(cfg);
        assertTrue(bootstrap.done());
        assertEq(bootstrap.tokenId(), 1);
        assertEq(npm.mintCalls(), 1);
        assertEq(TSEA(bootstrap.tsea()).balanceOf(address(bootstrap)), 0);
    }

    function test_DeployedContractsExposeNoAdminSelectors() public {
        bootstrap.deploy(_specCfg());
        address[8] memory targets = [
            address(bootstrap),
            bootstrap.tsea(),
            bootstrap.feeVault(),
            bootstrap.feeRouter(),
            bootstrap.burnEngine(),
            bootstrap.founderPool(),
            bootstrap.founderLock(),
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
            for (uint256 j; j < forbidden.length; j++) {
                (bool ok,) = targets[i].staticcall(abi.encodeWithSignature(forbidden[j], address(this)));
                assertFalse(ok, forbidden[j]);
            }
        }
    }
}
