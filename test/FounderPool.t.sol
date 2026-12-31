// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {TSEA} from "../src/TSEA.sol";
import {FounderPool} from "../src/FounderPool.sol";
import {FounderLock} from "../src/FounderLock.sol";
import {MockWETH} from "./mocks/MockWETH.sol";
import {MockFeeRouter} from "./mocks/MockFeeRouter.sol";

contract FounderPoolTest is Test {
    TSEA internal token;
    MockWETH internal wbnb;
    MockFeeRouter internal router;
    FounderPool internal pool;
    FounderLock internal lock;

    address internal founder;
    address internal engine;
    address internal alice;

    uint256 internal constant T0 = 10_000_000e18;
    uint256 internal constant K0 = 20_000_000e18;
    uint256 internal constant MONTH = 30 days;
    uint256 internal constant STRIKE = 1e12; // wei BNB per 1 whole TSEA (1e18 token wei)
    uint256 internal launch;

    function setUp() public {
        founder = makeAddr("founder");
        engine = makeAddr("engine");
        alice = makeAddr("alice");

        launch = 1_000_000;
        vm.warp(launch);

        token = new TSEA();
        wbnb = new MockWETH();
        router = new MockFeeRouter();

        uint256 n = vm.getNonce(address(this));
        address predictedPool = vm.computeCreateAddress(address(this), n);
        address predictedLock = vm.computeCreateAddress(address(this), n + 1);

        pool = new FounderPool(
            address(token), address(wbnb), address(router), predictedLock, founder, engine, launch, STRIKE
        );
        lock = new FounderLock(address(token), founder, predictedPool, launch);
        assertEq(address(pool), predictedPool);
        assertEq(address(lock), predictedLock);

        token.transfer(address(pool), T0 + K0);
    }

    function _warpMonth(uint256 m) internal {
        vm.warp(launch + m * MONTH);
    }

    function test_InitialState() public view {
        assertEq(pool.redeemRemaining(), T0);
        assertEq(pool.commitmentUnvested(), K0);
        assertEq(pool.lastVestMonth(), 0);
        assertEq(pool.month(), 0);
        assertEq(token.balanceOf(address(pool)), T0 + K0);
    }

    function test_SyncAtMonth12MovesCommitmentToLock() public {
        _warpMonth(12);

        vm.prank(alice);
        pool.sync();

        assertEq(pool.lastVestMonth(), 12);
        assertApproxEqAbs(pool.commitmentUnvested(), 18_000_000e18, 1e12);
        assertApproxEqAbs(lock.commitmentVested(), 2_000_000e18, 1e12);
        assertEq(pool.redeemRemaining(), T0);
        assertEq(token.balanceOf(address(pool)), pool.redeemRemaining() + pool.commitmentUnvested());
        assertEq(token.balanceOf(address(lock)), lock.commitmentVested());

        uint256 kBefore = pool.commitmentUnvested();
        pool.sync();
        assertEq(pool.commitmentUnvested(), kBefore);
        assertEq(pool.lastVestMonth(), 12);
    }

    function test_CommitmentLockedUntilMonth36() public {
        _warpMonth(35);
        vm.prank(founder);
        vm.expectRevert(FounderLock.NothingToClaim.selector);
        lock.claimCommitment();

        pool.sync();
        assertApproxEqAbs(lock.commitmentVested(), (K0 * 35) / 120, 1e12);
        assertEq(lock.claimableCommitment(), 0);

        _warpMonth(36);
        vm.prank(founder);
        lock.claimCommitment();

        uint256 claimed = token.balanceOf(founder);
        assertApproxEqAbs(claimed, (K0 * 36) / 120, 1e12);
        assertEq(lock.commitmentClaimed(), claimed);
        assertEq(lock.claimableCommitment(), 0);
        assertEq(token.balanceOf(address(pool)), pool.redeemRemaining() + pool.commitmentUnvested());
    }

    function test_ExerciseRedeemQuotaPaymentAndLock() public {
        uint256 quota = T0 / 120;
        uint256 cost = (quota * STRIKE) / 1e18;
        vm.deal(founder, 10 ether);
        vm.deal(alice, 1 ether);

        vm.prank(alice);
        vm.expectRevert(FounderPool.OnlyFounder.selector);
        pool.exerciseRedeem{value: cost}(1e18);

        vm.prank(founder);
        vm.expectRevert(FounderPool.ZeroAmount.selector);
        pool.exerciseRedeem{value: 0}(0);

        vm.prank(founder);
        vm.expectRevert(FounderPool.OverQuota.selector);
        pool.exerciseRedeem{value: cost}(quota + 1);

        vm.prank(founder);
        vm.expectRevert(FounderPool.BadValue.selector);
        pool.exerciseRedeem{value: cost - 1}(quota);

        vm.prank(founder);
        pool.exerciseRedeem{value: cost}(quota);

        assertEq(pool.redeemRemaining(), T0 - quota);
        assertEq(lock.redeemTotal(), quota);
        assertEq(token.balanceOf(address(lock)), quota);
        assertEq(wbnb.balanceOf(address(router)), cost);
        assertEq(router.routeCalls(), 1);
        assertEq(token.balanceOf(address(pool)), pool.redeemRemaining() + pool.commitmentUnvested());

        // same month: the monthly cap was already fully used, so no further exercise is allowed
        vm.prank(founder);
        vm.expectRevert(FounderPool.OverQuota.selector);
        pool.exerciseRedeem{value: cost}(1e18);

        // next month: new cap from remaining Redeem / remaining months
        _warpMonth(1);
        uint256 quotaNext = (T0 - quota) / 119;
        uint256 costNext = (quotaNext * STRIKE) / 1e18;
        vm.prank(founder);
        pool.exerciseRedeem{value: costNext}(quotaNext);
        assertEq(pool.redeemRemaining(), T0 - quota - quotaNext);
        assertEq(lock.redeemTotal(), quota + quotaNext);
    }

    function test_RedeemVestingFollowsLaunchDate() public {
        uint256 quota = T0 / 120;
        uint256 cost = (quota * STRIKE) / 1e18;
        vm.deal(founder, 10 ether);
        vm.prank(founder);
        pool.exerciseRedeem{value: cost}(quota);

        _warpMonth(12);
        assertEq(lock.claimableRedeem(), 0);
        vm.prank(founder);
        vm.expectRevert(FounderLock.NothingToClaim.selector);
        lock.claimRedeem();

        _warpMonth(13);
        uint256 c1 = lock.claimableRedeem();
        assertEq(c1, (quota * 1) / 60);
        vm.prank(founder);
        lock.claimRedeem();
        assertEq(lock.redeemReleased(), c1);

        _warpMonth(24);
        uint256 entitled = (quota * 12) / 60;
        assertEq(lock.redeemEntitlement(), entitled);
        uint256 c2 = lock.claimableRedeem();
        assertEq(c2, entitled - c1);
        vm.prank(founder);
        lock.claimRedeem();
        assertEq(lock.redeemReleased(), entitled);

        // E1: Redeem vesting is cliff 12 + linear 60 months (fully vested at month 72).
        _warpMonth(72);
        vm.prank(founder);
        lock.claimRedeem();
        assertEq(lock.redeemReleased(), quota);

        _warpMonth(73);
        assertEq(lock.claimableRedeem(), 0);
    }

    function test_ExerciseAtMonth24IsImmediately20PercentVested() public {
        _warpMonth(24);
        uint256 quota = T0 / (120 - 24);
        uint256 cost = (quota * STRIKE) / 1e18;
        vm.deal(founder, 10 ether);

        vm.prank(founder);
        pool.exerciseRedeem{value: cost}(quota);

        assertEq(lock.claimableRedeem(), (quota * 12) / 60);
    }

    function test_OnProtocolBurnHaircutMatchesFormula() public {
        _warpMonth(12);
        pool.sync();

        uint256 t = pool.redeemRemaining();
        uint256 k = pool.commitmentUnvested();
        uint256 p = t + k;
        uint256 lockBalBefore = token.balanceOf(address(lock));
        uint256 s = token.totalSupply();
        uint256 b = 5_000_000e18;

        token.transfer(engine, b);
        vm.prank(engine);
        token.burn(b);

        uint256 xExp = (p * b) / (s - p);
        uint256 xTExp = (xExp * t) / p;
        uint256 xKExp = xExp - xTExp;

        vm.prank(engine);
        pool.onProtocolBurn(b, s);

        assertEq(pool.redeemRemaining(), t - xTExp);
        assertEq(pool.commitmentUnvested(), k - xKExp);
        assertEq(token.totalSupply(), s - b - xExp);
        assertEq(token.balanceOf(address(pool)), pool.redeemRemaining() + pool.commitmentUnvested());
        assertEq(token.balanceOf(address(lock)), lockBalBefore);

        uint256 ratioAfter = (token.balanceOf(address(pool)) * 1e18) / token.totalSupply();
        uint256 ratioBefore = (p * 1e18) / s;
        assertApproxEqAbs(ratioAfter, ratioBefore, 10);
    }

    function test_OnProtocolBurnRevertsForNonEngine() public {
        _warpMonth(1);
        uint256 s = token.totalSupply() + 1e18;
        vm.prank(alice);
        vm.expectRevert(FounderPool.OnlyBurnEngine.selector);
        pool.onProtocolBurn(1e18, s);
    }

    function test_OnProtocolBurnSyncsVestingBeforeHaircut() public {
        _warpMonth(13);
        uint256 s = token.totalSupply();
        uint256 b = 1_000_000e18;

        token.transfer(engine, b);
        vm.prank(engine);
        token.burn(b);

        vm.prank(engine);
        pool.onProtocolBurn(b, s);

        assertEq(pool.lastVestMonth(), 13);
        assertApproxEqAbs(lock.commitmentVested(), (K0 * 13) / 120, 1e12);
        assertEq(token.balanceOf(address(pool)), pool.redeemRemaining() + pool.commitmentUnvested());
        assertEq(token.balanceOf(address(lock)), lock.commitmentVested());
    }

    function test_BurnExpiredRedeemAtMonth120() public {
        _warpMonth(119);
        vm.expectRevert(FounderPool.NotExpired.selector);
        pool.burnExpiredRedeem();

        _warpMonth(120);
        uint256 supplyBefore = token.totalSupply();
        uint256 tBefore = pool.redeemRemaining();

        vm.prank(alice);
        pool.burnExpiredRedeem();

        assertEq(pool.redeemRemaining(), 0);
        assertEq(pool.commitmentUnvested(), 0);
        assertApproxEqAbs(lock.commitmentVested(), K0, 1e12);
        assertEq(token.totalSupply(), supplyBefore - tBefore);
        assertEq(token.balanceOf(address(pool)), 0);

        vm.prank(founder);
        vm.expectRevert(FounderPool.WindowClosed.selector);
        pool.exerciseRedeem(1);
    }

    function test_VoluntaryBurnDoesNotChangePool() public {
        token.transfer(alice, 1_000e18);
        vm.prank(alice);
        token.burn(1_000e18);

        assertEq(pool.redeemRemaining(), T0);
        assertEq(pool.commitmentUnvested(), K0);
        assertEq(pool.lastVestMonth(), 0);
    }

    function test_PartialRedeemCumulativeQuotaEnforced() public {
        uint256 cap = T0 / 120;
        uint256 part = cap / 3;
        uint256 cost = (part * STRIKE) / 1e18;
        vm.deal(founder, 10 ether);

        vm.prank(founder);
        pool.exerciseRedeem{value: cost}(part);
        vm.prank(founder);
        pool.exerciseRedeem{value: cost}(part);
        assertEq(pool.exercisedInMonth(), 2 * part);

        uint256 remaining = cap - 2 * part;
        uint256 tooMuch = remaining + 1;
        uint256 tooMuchCost = (tooMuch * STRIKE) / 1e18;
        vm.prank(founder);
        vm.expectRevert(FounderPool.OverQuota.selector);
        pool.exerciseRedeem{value: tooMuchCost}(tooMuch);

        uint256 remainingCost = (remaining * STRIKE) / 1e18;
        vm.prank(founder);
        pool.exerciseRedeem{value: remainingCost}(remaining);
        assertEq(pool.exercisedInMonth(), cap);
        assertEq(lock.redeemTotal(), cap);
    }

    function test_UnauthorizedNotifyAndClaimRevert() public {
        vm.prank(alice);
        vm.expectRevert(FounderLock.OnlyPool.selector);
        lock.notifyRedeem(1e18);

        vm.prank(alice);
        vm.expectRevert(FounderLock.OnlyPool.selector);
        lock.notifyCommitment(1e18);

        vm.prank(alice);
        vm.expectRevert(FounderLock.OnlyFounder.selector);
        lock.claimRedeem();

        vm.prank(alice);
        vm.expectRevert(FounderLock.OnlyFounder.selector);
        lock.claimCommitment();
    }

    function test_OnProtocolBurnMatchesSpecV14ExampleExactly() public {
        _warpMonth(12);
        pool.sync();

        // Twelve monthly floor tranches vest 2,000,000e18 - 8 wei; the 8 wei floor dust stays in K.
        assertEq(pool.redeemRemaining(), 10_000_000e18);
        assertEq(pool.commitmentUnvested(), 18_000_000e18 + 8);
        assertEq(lock.commitmentVested(), 2_000_000e18 - 8);
        assertEq(token.balanceOf(address(lock)), lock.commitmentVested());

        uint256 t = pool.redeemRemaining();
        uint256 k = pool.commitmentUnvested();
        uint256 s = token.totalSupply();
        uint256 b = 5_000_000e18;
        token.transfer(engine, b);
        vm.prank(engine);
        token.burn(b);
        vm.prank(engine);
        pool.onProtocolBurn(b, s);

        uint256 xT = t - pool.redeemRemaining();
        uint256 xK = k - pool.commitmentUnvested();
        assertEq(xT, 51_440_329_218_106_995_884_773, "x_T");
        assertEq(xK, 92_592_592_592_592_592_592_593, "x_K");
        assertEq(xT + xK, 144_032_921_810_699_588_477_366, "x");
        assertEq(pool.redeemRemaining(), 9_948_559_670_781_893_004_115_227, "T'");
        assertEq(pool.commitmentUnvested(), 17_907_407_407_407_407_407_407_415, "K'");
        assertEq(pool.redeemRemaining() + pool.commitmentUnvested(), 27_855_967_078_189_300_411_522_642, "P'");
        // Spec prints P' = 27.855.967,078189300411522634 (8 wei lower because the example ignores sync dust).
        assertApproxEqAbs(pool.redeemRemaining() + pool.commitmentUnvested(), 27_855_967_078_189_300_411_522_634, 8);
        assertEq(token.totalSupply(), 994_855_967_078_189_300_411_522_634, "S'");
        assertEq(token.balanceOf(address(pool)), pool.redeemRemaining() + pool.commitmentUnvested());
        assertEq(token.balanceOf(address(lock)), lock.commitmentVested(), "FounderLock tokens must be untouched");
    }

    function test_MonthlyQuotaResetsFromRemainingRedeemAfterHaircut() public {
        vm.deal(founder, 10 ether);

        // Month 0: founder exercises only 25% of the snapshot cap (under-exercise).
        uint256 cap0 = T0 / 120;
        uint256 first = cap0 / 4;
        uint256 cost0 = (first * STRIKE) / 1e18;
        vm.prank(founder);
        pool.exerciseRedeem{value: cost0}(first);
        assertEq(pool.monthCap(), cap0);
        assertEq(pool.monthCapMonth(), 0);
        assertEq(pool.exercisedInMonth(), first);
        assertEq(pool.redeemRemaining(), T0 - first);

        // Month 1: BP1 haircut reduces T after sync.
        _warpMonth(1);
        uint256 s = token.totalSupply();
        uint256 b = 1_000_000e18;
        token.transfer(engine, b);
        vm.prank(engine);
        token.burn(b);
        vm.prank(engine);
        pool.onProtocolBurn(b, s);
        assertEq(pool.lastVestMonth(), 1);
        uint256 tAfterHaircut = pool.redeemRemaining();
        assertLt(tAfterHaircut, T0 - first, "haircut did not reduce T");
        assertEq(pool.monthCapMonth(), 0, "month-1 cap must not be snapshotted yet");

        // First exercise in month 1 snapshots cap = T_after_haircut / (120 - 1) from the current T.
        uint256 cap1 = tAfterHaircut / 119;
        uint256 cost1 = (cap1 * STRIKE) / 1e18;
        vm.prank(founder);
        pool.exerciseRedeem{value: cost1}(cap1);
        assertEq(pool.monthCapMonth(), 1);
        assertEq(pool.monthCap(), cap1);
        assertEq(pool.exercisedInMonth(), cap1);
        assertEq(pool.redeemRemaining(), tAfterHaircut - cap1);
        assertEq(lock.redeemTotal(), first + cap1);

        // A further exercise in month 1 is rejected; leftover month-0 quota is not carried over.
        vm.prank(founder);
        vm.expectRevert(FounderPool.OverQuota.selector);
        pool.exerciseRedeem{value: 1}(1);
    }

    function test_OnProtocolBurnRevertsOnInconsistentSupply() public {
        _warpMonth(1);
        uint256 s = token.totalSupply();

        // Engine claims a burn that did not happen.
        vm.prank(engine);
        vm.expectRevert(FounderPool.BadSupply.selector);
        pool.onProtocolBurn(1e18, s);
        assertEq(pool.lastVestMonth(), 0, "sync leaked on BadSupply");

        // Engine burns 1e18 but reports supplyBefore <= P.
        token.transfer(engine, 1e18);
        vm.prank(engine);
        token.burn(1e18);
        vm.prank(engine);
        vm.expectRevert(FounderPool.BadSupply.selector);
        pool.onProtocolBurn(1e18, 1e18);
        assertEq(pool.lastVestMonth(), 0, "sync leaked on BadSupply");

        // engineBurned >= supplyBefore.
        vm.prank(engine);
        vm.expectRevert(FounderPool.BadSupply.selector);
        pool.onProtocolBurn(s, s);
        assertEq(pool.redeemRemaining(), T0);
        assertEq(pool.commitmentUnvested(), K0);
    }
}
