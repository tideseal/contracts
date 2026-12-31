// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {TSEA} from "../src/TSEA.sol";
import {FounderPool} from "../src/FounderPool.sol";
import {FounderLock} from "../src/FounderLock.sol";
import {MockWETH} from "./mocks/MockWETH.sol";
import {MockFeeRouter} from "./mocks/MockFeeRouter.sol";
import {ReentrantCallee} from "./mocks/ReentrantCallee.sol";

/// @notice S5-flex FounderPool + FounderLock tests: Redeem cumulative eligibility (months 13..60, carry-forward),
///         expiry burn from month 61, per-exercise Redeem vesting (cliff 12 + linear 48), Commitment 36-month
///         cliff + 60 monthly tranches (months 37..96), and BP1 with the new schedule.
contract FounderPoolTest is Test {
    TSEA internal token;
    MockWETH internal wbnb;
    MockFeeRouter internal router;
    FounderPool internal pool;
    FounderLock internal lock;

    address internal founder;
    address internal engine;
    address internal alice;

    uint256 internal constant T0 = 5_000_000e18;
    uint256 internal constant K0 = 35_000_000e18;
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

    function _cost(uint256 amount) internal pure returns (uint256) {
        return (amount * STRIKE) / 1e18;
    }

    function _exercise(uint256 amount) internal {
        uint256 cost = _cost(amount);
        vm.deal(founder, cost);
        vm.prank(founder);
        pool.exerciseRedeem{value: cost}(amount);
    }

    /// @dev Expected Commitment vested/unvested after syncing through `m` (cliff 36, tranches 37..96).
    function _commitmentAt(uint256 m) internal pure returns (uint256 vested, uint256 unvested) {
        uint256 k = K0;
        uint256 last = 36;
        uint256 target = m > 96 ? 96 : m;
        while (last < target) {
            last += 1;
            uint256 tranche = k / (96 - last + 1);
            k -= tranche;
            vested += tranche;
        }
        return (vested, k);
    }

    /// @dev Expected vested amount for one Redeem tranche of `amount` after `elapsed` months:
    ///      V(k) = 0 for k <= 12, (k - 12) / 48 linear for 13..59, 100% for k >= 60.
    function _vested(uint256 amount, uint256 elapsed) internal pure returns (uint256) {
        if (elapsed <= 12) return 0;
        if (elapsed >= 60) return amount;
        return (amount * (elapsed - 12)) / 48;
    }

    function _simulateEngineBurn(uint256 b) internal returns (uint256 s) {
        s = token.totalSupply();
        token.transfer(engine, b);
        vm.prank(engine);
        token.burn(b);
    }

    // ---------------------------------------------------------------------------------------------
    // Initial state and constants
    // ---------------------------------------------------------------------------------------------

    function test_InitialState() public view {
        assertEq(pool.redeemRemaining(), T0);
        assertEq(pool.redeemExercised(), 0);
        assertEq(pool.commitmentUnvested(), K0);
        assertEq(pool.lastVestMonth(), 36, "lastVestMonth starts at the 36-month cliff");
        assertEq(pool.month(), 0);
        assertEq(token.balanceOf(address(pool)), T0 + K0);
        assertEq(lock.redeemTotal(), 0);
        assertEq(lock.redeemTrancheCount(), 0);
        assertEq(lock.commitmentVested(), 0);
    }

    function test_ConstantsAndEligibilitySchedule() public view {
        assertEq(pool.MONTH(), 30 days);
        assertEq(pool.MAX_MONTHS(), 120);
        assertEq(pool.INITIAL_REDEEM(), T0);
        assertEq(pool.INITIAL_COMMITMENT(), K0);
        assertEq(pool.REDEEM_CLIFF_MONTHS(), 12);
        assertEq(pool.REDEEM_EXERCISE_MONTHS(), 48);
        assertEq(pool.REDEEM_EXERCISE_END(), 60);
        assertEq(pool.COMMITMENT_CLIFF_MONTHS(), 36);
        assertEq(pool.COMMITMENT_VEST_END(), 96);

        // No eligibility through month 12.
        for (uint256 m = 0; m <= 12; m++) {
            assertEq(pool.redeemEligibility(m), 0, "eligibility before cliff");
        }
        // Linear 1/48 per month during months 13..59.
        assertEq(pool.redeemEligibility(13), T0 / 48);
        assertEq(pool.redeemEligibility(24), T0 / 4);
        assertEq(pool.redeemEligibility(36), T0 / 2);
        assertEq(pool.redeemEligibility(47), (T0 * 35) / 48);
        assertEq(pool.redeemEligibility(59), (T0 * 47) / 48);
        // Full allocation from month 60 onward.
        assertEq(pool.redeemEligibility(60), T0);
        assertEq(pool.redeemEligibility(61), T0);
        assertEq(pool.redeemEligibility(120), T0);
        assertEq(pool.redeemEligibility(type(uint256).max), T0);

        // Monotonic and never above the 5M Redeem allocation.
        uint256 prev = 0;
        for (uint256 m = 0; m <= 70; m++) {
            uint256 e = pool.redeemEligibility(m);
            assertGe(e, prev, "eligibility decreased");
            assertLe(e, T0, "eligibility above 5M");
            prev = e;
        }
    }

    function test_MonthCapsAt120() public {
        _warpMonth(120);
        assertEq(pool.month(), 120);
        assertEq(lock.month(), 120);
        _warpMonth(150);
        assertEq(pool.month(), 120, "pool month capped at 120");
        assertEq(lock.month(), 120, "lock month capped at 120");
    }

    // ---------------------------------------------------------------------------------------------
    // Redeem exercise window and cumulative eligibility
    // ---------------------------------------------------------------------------------------------

    function test_ExerciseBeforeMonth13RevertsOverQuota() public {
        vm.deal(founder, 2 ether);
        for (uint256 m = 0; m <= 12; m++) {
            _warpMonth(m);
            vm.prank(founder);
            vm.expectRevert(FounderPool.OverQuota.selector);
            pool.exerciseRedeem{value: 1 ether}(1e18);
        }
        assertEq(pool.redeemExercised(), 0);
        assertEq(pool.redeemRemaining(), T0);
        assertEq(lock.redeemTotal(), 0);
    }

    function test_ExerciseRedeemPaymentAndLockAtMonth13() public {
        _warpMonth(13);
        uint256 quota = pool.redeemEligibility(13); // T0 / 48
        uint256 cost = _cost(quota);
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
        pool.exerciseRedeem{value: _cost(quota + 1)}(quota + 1);

        vm.prank(founder);
        vm.expectRevert(FounderPool.BadValue.selector);
        pool.exerciseRedeem{value: cost - 1}(quota);

        vm.prank(founder);
        pool.exerciseRedeem{value: cost}(quota);

        assertEq(pool.redeemRemaining(), T0 - quota);
        assertEq(pool.redeemExercised(), quota);
        assertEq(lock.redeemTotal(), quota);
        assertEq(lock.redeemTrancheCount(), 1);
        (uint256 trancheAmount, uint256 trancheMonth) = lock.redeemTranches(0);
        assertEq(trancheAmount, quota);
        assertEq(trancheMonth, 13);
        assertEq(token.balanceOf(address(lock)), quota);
        assertEq(wbnb.balanceOf(address(router)), cost);
        assertEq(router.routeCalls(), 1);
        assertEq(token.balanceOf(address(pool)), pool.redeemRemaining() + pool.commitmentUnvested());

        // Same month: cumulative eligibility is fully used, so no further exercise is allowed.
        vm.prank(founder);
        vm.expectRevert(FounderPool.OverQuota.selector);
        pool.exerciseRedeem{value: _cost(1e18)}(1e18);
    }

    function test_CumulativeEligibilityCarryForwardAtMonth24() public {
        // Skip months 13..23: the full 12/48 allowance carries forward to month 24.
        _warpMonth(24);
        uint256 elig24 = pool.redeemEligibility(24);
        assertEq(elig24, T0 / 4);

        _exercise(elig24);
        assertEq(pool.redeemExercised(), elig24);
        assertEq(pool.redeemRemaining(), T0 - elig24);

        // One wei over cumulative eligibility reverts even inside the window.
        vm.deal(founder, _cost(elig24 + 1));
        vm.prank(founder);
        vm.expectRevert(FounderPool.OverQuota.selector);
        pool.exerciseRedeem{value: _cost(elig24 + 1)}(elig24 + 1);

        // Month 25 adds exactly one more 1/48 step.
        _warpMonth(25);
        uint256 elig25 = pool.redeemEligibility(25);
        uint256 delta = elig25 - elig24;
        assertEq(delta, T0 / 48);
        vm.deal(founder, _cost(delta + 1));
        vm.prank(founder);
        vm.expectRevert(FounderPool.OverQuota.selector);
        pool.exerciseRedeem{value: _cost(delta + 1)}(delta + 1);
        _exercise(delta);
        assertEq(pool.redeemExercised(), elig25);

        // Two distinct exercise months -> two tranches.
        assertEq(lock.redeemTrancheCount(), 2);
        (uint256 a0, uint256 m0) = lock.redeemTranches(0);
        (uint256 a1, uint256 m1) = lock.redeemTranches(1);
        assertEq(a0, elig24);
        assertEq(m0, 24);
        assertEq(a1, delta);
        assertEq(m1, 25);
    }

    function test_CarryForwardAtMonth36AndMonth37() public {
        _warpMonth(36);
        uint256 elig36 = pool.redeemEligibility(36);
        assertEq(elig36, T0 / 2);
        _exercise(elig36);
        assertEq(pool.redeemExercised(), T0 / 2);

        vm.deal(founder, _cost(1));
        vm.prank(founder);
        vm.expectRevert(FounderPool.OverQuota.selector);
        pool.exerciseRedeem{value: _cost(1)}(1);

        _warpMonth(37);
        uint256 elig37 = pool.redeemEligibility(37);
        _exercise(elig37 - elig36);
        assertEq(pool.redeemExercised(), elig37);
        assertEq(lock.redeemTotal(), elig37);
    }

    function test_PartialExerciseThenOverEligibilityReverts() public {
        _warpMonth(20);
        uint256 elig = pool.redeemEligibility(20);
        assertEq(elig, (T0 * 8) / 48);

        uint256 half = elig / 2;
        _exercise(half);
        assertEq(pool.redeemExercised(), half);

        // Attempt to exercise up to full eligibility in one more call is allowed.
        _exercise(elig - half);
        assertEq(pool.redeemExercised(), elig);

        vm.deal(founder, _cost(1));
        vm.prank(founder);
        vm.expectRevert(FounderPool.OverQuota.selector);
        pool.exerciseRedeem{value: _cost(1)}(1);

        // Same-month exercises merge into one FounderLock tranche.
        assertEq(lock.redeemTrancheCount(), 1);
        (uint256 amount, uint256 m) = lock.redeemTranches(0);
        assertEq(amount, elig);
        assertEq(m, 20);
    }

    function test_ExerciseAtMonth60FullAllowedAndMonth61Closed() public {
        // Month 59: full eligibility is 47/48 of the allocation; one more wei is rejected.
        _warpMonth(59);
        uint256 elig59 = pool.redeemEligibility(59);
        _exercise(elig59);
        vm.deal(founder, _cost(1));
        vm.prank(founder);
        vm.expectRevert(FounderPool.OverQuota.selector);
        pool.exerciseRedeem{value: _cost(1)}(1);

        // Month 60 is still inside the window: the remaining 1/48 can be exercised.
        _warpMonth(60);
        uint256 rest = T0 - elig59;
        _exercise(rest);
        assertEq(pool.redeemExercised(), T0);
        assertEq(pool.redeemRemaining(), 0);
        assertEq(lock.redeemTotal(), T0);
        assertEq(lock.redeemTrancheCount(), 2);
        (uint256 a1, uint256 m1) = lock.redeemTranches(1);
        assertEq(a1, rest);
        assertEq(m1, 60);
        assertEq(wbnb.balanceOf(address(router)), _cost(elig59) + _cost(rest));
        assertEq(token.balanceOf(address(pool)), pool.commitmentUnvested());

        // Month 61: window closed.
        _warpMonth(61);
        vm.prank(founder);
        vm.expectRevert(FounderPool.WindowClosed.selector);
        pool.exerciseRedeem(1);
    }

    function test_ExerciseAtMonth61RevertsWindowClosed() public {
        _warpMonth(61);
        vm.prank(founder);
        vm.expectRevert(FounderPool.WindowClosed.selector);
        pool.exerciseRedeem{value: 0}(1);
        vm.prank(founder);
        vm.expectRevert(FounderPool.WindowClosed.selector);
        pool.exerciseRedeem{value: 0}(0);
    }

    // ---------------------------------------------------------------------------------------------
    // Redeem expiry
    // ---------------------------------------------------------------------------------------------

    function test_ExpiryNotAllowedAtMonth60() public {
        _warpMonth(60);
        vm.prank(alice);
        vm.expectRevert(FounderPool.NotExpired.selector);
        pool.burnExpiredRedeem();

        // Founder can still exercise in month 60 after the failed expiry call.
        _exercise(T0 / 2);
        assertEq(pool.redeemExercised(), T0 / 2);
        assertEq(pool.redeemRemaining(), T0 / 2);
    }

    function test_ExpiryAtMonth61BurnsUnexercisedRedeemAndKeepsCommitment() public {
        _warpMonth(20);
        uint256 exercised = T0 / 48;
        _exercise(exercised);

        _warpMonth(61);
        uint256 supplyBefore = token.totalSupply();
        uint256 unexercised = pool.redeemRemaining();
        assertEq(unexercised, T0 - exercised);
        (uint256 vestedAt61,) = _commitmentAt(61);
        uint256 lockRedeemBefore = lock.redeemTotal();

        vm.prank(alice);
        pool.burnExpiredRedeem();

        assertEq(pool.redeemRemaining(), 0, "unexercised redeem burned");
        assertEq(pool.redeemExercised(), exercised, "redeemExercised unchanged");
        assertEq(token.totalSupply(), supplyBefore - unexercised, "only unexercised redeem burned");
        assertEq(pool.commitmentUnvested(), K0 - vestedAt61, "commitment not burned by expiry");
        assertEq(lock.commitmentVested(), vestedAt61, "commitment synced at month 61");
        assertEq(lock.redeemTotal(), lockRedeemBefore, "already exercised redeem untouched");
        assertEq(token.balanceOf(address(pool)), pool.commitmentUnvested(), "pool holds only unvested K");
        assertEq(token.balanceOf(address(lock)), vestedAt61 + exercised, "lock balance intact");

        // Permissionless second call is a no-op.
        uint256 supplyAfter = token.totalSupply();
        vm.prank(alice);
        pool.burnExpiredRedeem();
        assertEq(token.totalSupply(), supplyAfter);
        assertEq(pool.redeemRemaining(), 0);

        // Commitment continues on its own schedule and reaches 100% at month 96.
        _warpMonth(96);
        pool.sync();
        assertEq(pool.commitmentUnvested(), 0);
        assertEq(lock.commitmentVested(), K0, "all 35M Commitment survived expiry");
        assertEq(pool.lastVestMonth(), 96);

        // Founder can claim all committed tokens (none were burned).
        vm.prank(founder);
        lock.claimCommitment();
        assertEq(token.balanceOf(founder), K0);
    }

    function test_ExpiryWithNoExerciseBurnsAllRedeem() public {
        _warpMonth(61);
        uint256 supplyBefore = token.totalSupply();
        (uint256 vestedAt61,) = _commitmentAt(61);

        vm.prank(alice);
        pool.burnExpiredRedeem();

        assertEq(pool.redeemRemaining(), 0);
        assertEq(pool.redeemExercised(), 0);
        assertEq(token.totalSupply(), supplyBefore - T0);
        assertEq(lock.commitmentVested(), vestedAt61);
        assertEq(pool.commitmentUnvested(), K0 - vestedAt61);

        _warpMonth(96);
        pool.sync();
        assertEq(lock.commitmentVested(), K0);
        assertEq(pool.commitmentUnvested(), 0);
        assertEq(token.balanceOf(address(pool)), 0);
    }

    function test_ExpiryAfterFullExerciseBurnsNothing() public {
        _warpMonth(60);
        _exercise(T0 / 2);
        _exercise(T0 / 2);
        assertEq(pool.redeemRemaining(), 0);

        _warpMonth(61);
        uint256 supplyBefore = token.totalSupply();
        vm.prank(alice);
        pool.burnExpiredRedeem();
        assertEq(token.totalSupply(), supplyBefore, "nothing left to burn");
        assertEq(pool.redeemRemaining(), 0);
    }

    function test_ExpiryAtMonth120AfterMonthCap() public {
        _warpMonth(130); // month() is capped at 120
        uint256 supplyBefore = token.totalSupply();
        vm.prank(alice);
        pool.burnExpiredRedeem();
        assertEq(pool.month(), 120);
        assertEq(pool.redeemRemaining(), 0);
        assertEq(pool.commitmentUnvested(), 0, "sync vesting completed at month 96");
        assertEq(lock.commitmentVested(), K0);
        assertEq(token.totalSupply(), supplyBefore - T0);
    }

    // ---------------------------------------------------------------------------------------------
    // Commitment S5-flex schedule: cliff 36, tranches 37..96
    // ---------------------------------------------------------------------------------------------

    function test_SyncBeforeCommitmentCliffVestsNothing() public {
        _warpMonth(12);
        vm.prank(alice);
        pool.sync();
        assertEq(pool.lastVestMonth(), 36, "cliff month is the sync floor");
        assertEq(pool.commitmentUnvested(), K0);
        assertEq(lock.commitmentVested(), 0);

        _warpMonth(35);
        pool.sync();
        assertEq(pool.lastVestMonth(), 36);
        assertEq(pool.commitmentUnvested(), K0);
        assertEq(lock.commitmentVested(), 0);

        _warpMonth(36);
        pool.sync();
        assertEq(pool.lastVestMonth(), 36);
        assertEq(pool.commitmentUnvested(), K0, "nothing vests through month 36");
        assertEq(lock.commitmentVested(), 0);
        assertEq(token.balanceOf(address(lock)), 0);
        assertEq(token.balanceOf(address(pool)), T0 + K0);
    }

    function test_CommitmentScheduleS5FlexMonthByMonth() public {
        // Month 37: first of 60 tranches, K / 60.
        _warpMonth(37);
        pool.sync();
        uint256 first = K0 / 60;
        assertEq(pool.lastVestMonth(), 37);
        assertEq(lock.commitmentVested(), first, "first tranche at month 37");
        assertEq(pool.commitmentUnvested(), K0 - first);
        assertEq(token.balanceOf(address(lock)), first);

        // Every month matches K / (97 - m) and the helper simulation; idempotent within each month.
        for (uint256 m = 38; m <= 120; m++) {
            _warpMonth(m);
            pool.sync();
            pool.sync();
            (uint256 vested, uint256 unvested) = _commitmentAt(m);
            assertEq(lock.commitmentVested(), vested, "vested mismatch");
            assertEq(pool.commitmentUnvested(), unvested, "unvested mismatch");
            assertEq(pool.lastVestMonth(), m > 96 ? 96 : m, "lastVestMonth mismatch");
            assertEq(token.balanceOf(address(pool)), pool.redeemRemaining() + unvested, "pool solvency");
            assertEq(token.balanceOf(address(lock)), vested, "lock balance");
        }

        // At month 96 and beyond K is zero and the full 35M has vested.
        assertEq(pool.commitmentUnvested(), 0);
        assertEq(lock.commitmentVested(), K0);
        assertEq(pool.lastVestMonth(), 96);
    }

    function test_CommitmentFirstTrancheAtMonth37AndClaim() public {
        _warpMonth(36);
        vm.prank(founder);
        vm.expectRevert(FounderLock.NothingToClaim.selector);
        lock.claimCommitment();
        assertEq(lock.claimableCommitment(), 0, "nothing claimable at month 36");

        _warpMonth(37);
        assertEq(lock.claimableCommitment(), 0, "pool not synced yet");
        vm.prank(alice);
        vm.expectRevert(FounderLock.OnlyFounder.selector);
        lock.claimCommitment();

        uint256 first = K0 / 60;
        vm.prank(founder);
        lock.claimCommitment(); // syncs pool first
        assertEq(pool.lastVestMonth(), 37);
        assertEq(lock.commitmentVested(), first);
        assertEq(lock.commitmentClaimed(), first);
        assertEq(token.balanceOf(founder), first);
        assertEq(lock.claimableCommitment(), 0);

        vm.prank(founder);
        vm.expectRevert(FounderLock.NothingToClaim.selector);
        lock.claimCommitment();

        // Month 38: second tranche, claim again.
        _warpMonth(38);
        (uint256 vested38,) = _commitmentAt(38);
        vm.prank(founder);
        lock.claimCommitment();
        assertEq(lock.commitmentClaimed(), vested38);
        assertEq(token.balanceOf(founder), vested38);

        // Month 96: everything is claimable and claimed; no double claim afterwards.
        _warpMonth(96);
        vm.prank(founder);
        lock.claimCommitment();
        assertEq(lock.commitmentClaimed(), K0);
        assertEq(token.balanceOf(founder), K0);
        assertEq(lock.claimableCommitment(), 0);
        vm.prank(founder);
        vm.expectRevert(FounderLock.NothingToClaim.selector);
        lock.claimCommitment();
        assertEq(token.balanceOf(address(lock)), 0);
    }

    function test_CommitmentSyncIdempotentAndLargeJump() public {
        _warpMonth(50);
        pool.sync();
        (uint256 vested50, uint256 unvested50) = _commitmentAt(50);
        assertEq(lock.commitmentVested(), vested50);
        assertEq(pool.commitmentUnvested(), unvested50);
        assertEq(pool.lastVestMonth(), 50);

        pool.sync();
        pool.sync();
        assertEq(lock.commitmentVested(), vested50, "sync not idempotent");
        assertEq(pool.commitmentUnvested(), unvested50);
        assertEq(pool.lastVestMonth(), 50);

        // Single jump from month 50 to month 120 vests everything; lastVestMonth stops at 96.
        _warpMonth(120);
        pool.sync();
        assertEq(pool.lastVestMonth(), 96);
        assertEq(pool.commitmentUnvested(), 0);
        assertEq(lock.commitmentVested(), K0);

        pool.sync();
        assertEq(pool.lastVestMonth(), 96);
        assertEq(lock.commitmentVested(), K0);
    }

    function test_CommitmentClaimableZeroThroughMonth36EvenIfNotified() public {
        // Direct-notify isolation (mock pool): claimableCommitment is 0 at m <= 36 even with tokens vested.
        ReentrantCallee poolMock = new ReentrantCallee();
        FounderLock directLock = new FounderLock(address(token), founder, address(poolMock), launch);
        token.transfer(address(directLock), 1_000e18);
        poolMock.forwardNotifyCommitment(address(directLock), 1_000e18);

        _warpMonth(36);
        assertEq(directLock.claimableCommitment(), 0);
        vm.prank(founder);
        vm.expectRevert(FounderLock.NothingToClaim.selector);
        directLock.claimCommitment();

        _warpMonth(37);
        assertEq(directLock.claimableCommitment(), 1_000e18);
        vm.prank(founder);
        directLock.claimCommitment();
        assertEq(token.balanceOf(founder), 1_000e18);
        assertEq(directLock.commitmentClaimed(), 1_000e18);
    }

    // ---------------------------------------------------------------------------------------------
    // Per-exercise Redeem vesting tranches
    // ---------------------------------------------------------------------------------------------

    function test_RedeemVestingExerciseAtMonth13Boundaries() public {
        _warpMonth(13);
        uint256 amount = T0 / 48;
        _exercise(amount);
        assertEq(lock.redeemTrancheCount(), 1);
        (uint256 ta, uint256 tm) = lock.redeemTranches(0);
        assertEq(ta, amount);
        assertEq(tm, 13);

        // Elapsed months 0..12 (m 13..25): zero entitlement, claim reverts.
        for (uint256 m = 13; m <= 25; m++) {
            _warpMonth(m);
            assertEq(lock.redeemEntitlement(), 0, "vested inside cliff");
            assertEq(lock.claimableRedeem(), 0);
            vm.prank(founder);
            vm.expectRevert(FounderLock.NothingToClaim.selector);
            lock.claimRedeem();
        }

        // Elapsed 13 (m 26): first non-zero step, 1/48 of the tranche.
        _warpMonth(26);
        uint256 c26 = amount / 48;
        assertEq(lock.redeemEntitlement(), c26);
        assertEq(lock.claimableRedeem(), c26);
        vm.prank(founder);
        lock.claimRedeem();
        assertEq(lock.redeemReleased(), c26);

        vm.prank(founder);
        vm.expectRevert(FounderLock.NothingToClaim.selector);
        lock.claimRedeem();

        // Elapsed 60 (m 73): fully vested.
        _warpMonth(72);
        assertEq(lock.redeemEntitlement(), (amount * 47) / 48);
        _warpMonth(73);
        assertEq(lock.redeemEntitlement(), amount, "full at exercise month + 60");
        vm.prank(founder);
        lock.claimRedeem();
        assertEq(lock.redeemReleased(), amount);
        assertEq(token.balanceOf(founder), amount);

        // Month 74 and beyond: nothing more is claimable.
        _warpMonth(74);
        assertEq(lock.redeemEntitlement(), amount);
        assertEq(lock.claimableRedeem(), 0);
        vm.prank(founder);
        vm.expectRevert(FounderLock.NothingToClaim.selector);
        lock.claimRedeem();
    }

    function test_RedeemVestingExerciseAtMonth24CliffFromExercise() public {
        _warpMonth(24);
        uint256 amount = T0 / 4;
        _exercise(amount);

        // No launch-anchored vesting: the tranche is still inside its own cliff at months 24..36.
        _warpMonth(36);
        assertEq(lock.claimableRedeem(), 0, "cliff runs from exercise month, not launch");
        vm.prank(founder);
        vm.expectRevert(FounderLock.NothingToClaim.selector);
        lock.claimRedeem();

        // Elapsed 13 (m 37): 1/48.
        _warpMonth(37);
        assertEq(lock.redeemEntitlement(), amount / 48);
        // Elapsed 59 (m 83): 47/48.
        _warpMonth(83);
        assertEq(lock.redeemEntitlement(), (amount * 47) / 48);
        // Elapsed 60 (m 84): full.
        _warpMonth(84);
        assertEq(lock.redeemEntitlement(), amount);
        vm.prank(founder);
        lock.claimRedeem();
        assertEq(lock.redeemReleased(), amount);
    }

    function test_RedeemVestingExerciseAtMonth60Boundaries() public {
        // Exercise the full 10,000,000 in month 60 (last exercise month), split across two calls.
        _warpMonth(60);
        uint256 half = T0 / 2;
        vm.deal(founder, 10 ether);
        vm.prank(founder);
        pool.exerciseRedeem{value: _cost(half)}(half);
        vm.prank(founder);
        pool.exerciseRedeem{value: _cost(half)}(half);

        // Same-month exercises merge into one tranche at month 60.
        assertEq(lock.redeemTrancheCount(), 1);
        (uint256 ta, uint256 tm) = lock.redeemTranches(0);
        assertEq(ta, T0);
        assertEq(tm, 60);

        // Elapsed 0..12 (m 60..72): zero; claim reverts.
        for (uint256 m = 60; m <= 72; m++) {
            _warpMonth(m);
            assertEq(lock.redeemEntitlement(), 0, "vested inside cliff");
            vm.prank(founder);
            vm.expectRevert(FounderLock.NothingToClaim.selector);
            lock.claimRedeem();
        }

        // Elapsed 13 (m 73): first non-zero step.
        _warpMonth(73);
        assertEq(lock.redeemEntitlement(), T0 / 48);
        _warpMonth(74);
        assertEq(lock.redeemEntitlement(), T0 / 24);

        // Elapsed 59 (m 119): 47/48; elapsed 60 (m 120): full.
        _warpMonth(119);
        assertEq(lock.redeemEntitlement(), (T0 * 47) / 48);
        _warpMonth(120);
        assertEq(lock.redeemEntitlement(), T0, "full at month 120");

        vm.prank(founder);
        lock.claimRedeem();
        assertEq(lock.redeemReleased(), T0);
        assertEq(token.balanceOf(founder), T0);
        // Only the Commitment vested by the month-60 sync remains in FounderLock; no Redeem is left.
        assertEq(token.balanceOf(address(lock)), lock.commitmentVested());
        assertEq(pool.commitmentUnvested() + lock.commitmentVested(), K0, "Commitment intact in pool + lock");

        // month() stays capped at 120, so nothing further accrues.
        _warpMonth(130);
        assertEq(lock.month(), 120);
        assertEq(lock.redeemEntitlement(), T0);
        assertEq(lock.claimableRedeem(), 0);
        vm.prank(founder);
        vm.expectRevert(FounderLock.NothingToClaim.selector);
        lock.claimRedeem();
    }

    function test_RedeemMultipleExercisesSameMonthMerge() public {
        // Small-amount proof: two 30-wei exercises in month 14 merge to 60 wei, so at elapsed 13 the
        // merged tranche unlocks floor(60 * 1 / 48) = 1 wei (separate tranches would each floor to 0).
        _warpMonth(14);
        _exercise(30);
        _exercise(30);
        assertEq(lock.redeemTrancheCount(), 1);
        (uint256 smallAmount, uint256 smallMonth) = lock.redeemTranches(0);
        assertEq(smallAmount, 60);
        assertEq(smallMonth, 14);

        _warpMonth(27); // elapsed 13
        assertEq(lock.redeemEntitlement(), 1, "same-month exercises must merge into one tranche");

        // Larger merge in month 30 (eligibility is 18/48 of 5M = 1,875,000).
        _warpMonth(30);
        uint256 part = 500_000e18;
        _exercise(part);
        _exercise(part);
        assertEq(lock.redeemTrancheCount(), 2);
        (uint256 merged, uint256 mergedMonth) = lock.redeemTranches(1);
        assertEq(merged, 2 * part);
        assertEq(mergedMonth, 30);

        // At month 43: the month-14 tranche has elapsed 29 (60 * 17 / 48 = 21 wei) and the merged
        // month-30 tranche has elapsed 13 (floor(2M / 48)).
        _warpMonth(43);
        assertEq(lock.redeemEntitlement(), _vested(60, 29) + (2 * part) / 48);
        assertEq(_vested(60, 29), 21);

        // At month 90 both tranches are fully vested (elapsed 76 and 60).
        _warpMonth(90);
        assertEq(lock.redeemEntitlement(), 60 + 2 * part);
        vm.prank(founder);
        lock.claimRedeem();
        assertEq(lock.redeemReleased(), 60 + 2 * part);
    }

    function test_RedeemMultipleMonthTranchesSum() public {
        uint256 a1 = T0 / 48;
        uint256 a2 = T0 / 48;
        uint256 a3 = T0 / 48;

        _warpMonth(13);
        _exercise(a1); // full at m73
        _warpMonth(20);
        _exercise(a2); // full at m80
        _warpMonth(45);
        _exercise(a3); // full at m105

        assertEq(lock.redeemTrancheCount(), 3);
        (uint256 t0a, uint256 t0m) = lock.redeemTranches(0);
        (uint256 t1a, uint256 t1m) = lock.redeemTranches(1);
        (uint256 t2a, uint256 t2m) = lock.redeemTranches(2);
        assertEq(t0a, a1);
        assertEq(t0m, 13);
        assertEq(t1a, a2);
        assertEq(t1m, 20);
        assertEq(t2a, a3);
        assertEq(t2m, 45);

        // Month 50: elapsed 37, 30, 5.
        _warpMonth(50);
        uint256 e50 = _vested(a1, 37) + _vested(a2, 30) + _vested(a3, 5);
        assertEq(lock.redeemEntitlement(), e50);
        assertEq(e50, (a1 * 25) / 48 + (a2 * 18) / 48);
        vm.prank(founder);
        lock.claimRedeem();
        assertEq(lock.redeemReleased(), e50);
        vm.prank(founder);
        vm.expectRevert(FounderLock.NothingToClaim.selector);
        lock.claimRedeem();

        // Month 73: tranche 1 full, tranche 2 elapsed 53, tranche 3 elapsed 28.
        _warpMonth(73);
        uint256 e73 = a1 + _vested(a2, 53) + _vested(a3, 28);
        assertEq(lock.redeemEntitlement(), e73);
        assertEq(lock.claimableRedeem(), e73 - e50);
        vm.prank(founder);
        lock.claimRedeem();
        assertEq(lock.redeemReleased(), e73);

        // Month 80: tranches 1 and 2 full, tranche 3 elapsed 35.
        _warpMonth(80);
        uint256 e80 = a1 + a2 + _vested(a3, 35);
        assertEq(lock.redeemEntitlement(), e80);
        vm.prank(founder);
        lock.claimRedeem();
        assertEq(lock.redeemReleased(), e80);

        // Month 104: tranche 3 elapsed 59 -> not yet full.
        _warpMonth(104);
        assertEq(lock.redeemEntitlement(), a1 + a2 + (a3 * 47) / 48);
        // Month 105: elapsed 60 -> all three fully vested; total released = a1 + a2 + a3.
        _warpMonth(105);
        assertEq(lock.redeemEntitlement(), a1 + a2 + a3);
        vm.prank(founder);
        lock.claimRedeem();
        assertEq(lock.redeemReleased(), a1 + a2 + a3);
        assertEq(lock.claimableRedeem(), 0);

        _warpMonth(120);
        assertEq(lock.redeemEntitlement(), a1 + a2 + a3);
        vm.prank(founder);
        vm.expectRevert(FounderLock.NothingToClaim.selector);
        lock.claimRedeem();
    }

    function test_RedeemFullAllocationVestsByMonth120() public {
        // Exercise the full 10,000,000 across the window: month 13 (1/48), month 36 (23/48), month 60 (24/48).
        uint256 a1 = T0 / 48;
        uint256 a2 = (T0 * 23) / 48;
        uint256 a3 = T0 - a1 - a2;

        _warpMonth(13);
        _exercise(a1);
        _warpMonth(36);
        _exercise(a2);
        _warpMonth(60);
        _exercise(a3);

        assertEq(pool.redeemExercised(), T0);
        assertEq(pool.redeemRemaining(), 0);
        assertEq(lock.redeemTotal(), T0);
        assertEq(lock.redeemTrancheCount(), 3);

        // Month 119: tranche 3 (exercised at m60) is at 47/48; tranches 1 and 2 are full.
        _warpMonth(119);
        assertEq(lock.redeemEntitlement(), a1 + a2 + (a3 * 47) / 48);
        vm.prank(founder);
        lock.claimRedeem();
        uint256 releasedAt119 = a1 + a2 + (a3 * 47) / 48;
        assertEq(lock.redeemReleased(), releasedAt119);

        // Month 120: full 10,000,000.
        _warpMonth(120);
        assertEq(lock.redeemEntitlement(), T0);
        assertEq(lock.claimableRedeem(), T0 - releasedAt119);
        vm.prank(founder);
        lock.claimRedeem();
        assertEq(lock.redeemReleased(), T0);
        assertEq(token.balanceOf(founder), T0);
        // The exercise at month 60 synced Commitment tranches 37..60 into the lock; only those remain.
        // 24 of the 60 tranches move 14,000,000 e18 minus 8 wei of per-tranche floor dust.
        assertEq(lock.commitmentVested(), 13_999_999_999_999_999_999_999_992, "committed tranches 37..60");
        assertEq(pool.commitmentUnvested(), 21_000_000_000_000_000_000_000_008, "unvested after month 60");
        assertEq(token.balanceOf(address(lock)), lock.commitmentVested());
        assertEq(pool.commitmentUnvested() + lock.commitmentVested(), K0);

        vm.prank(founder);
        vm.expectRevert(FounderLock.NothingToClaim.selector);
        lock.claimRedeem();
    }

    function test_RedeemClaimNeverExceedsEntitlement() public {
        _warpMonth(13);
        _exercise(T0 / 48);
        _warpMonth(36);
        _exercise(pool.redeemEligibility(36) - pool.redeemExercised());

        uint256 released;
        for (uint256 m = 36; m <= 120; m += 3) {
            _warpMonth(m);
            uint256 entitled = lock.redeemEntitlement();
            assertLe(released, entitled, "released above entitlement");
            uint256 claimable = lock.claimableRedeem();
            assertEq(claimable, entitled - released);
            if (claimable > 0) {
                vm.prank(founder);
                lock.claimRedeem();
                released += claimable;
                assertEq(lock.redeemReleased(), released);
                assertEq(lock.claimableRedeem(), 0);
                vm.prank(founder);
                vm.expectRevert(FounderLock.NothingToClaim.selector);
                lock.claimRedeem();
            }
        }
        assertEq(released, lock.redeemTotal());
        assertLe(lock.redeemTotal(), T0);
    }

    function test_RedeemTrancheCapEnforced() public {
        // Isolated lock with a mock pool so 48 distinct months can be notified directly.
        ReentrantCallee poolMock = new ReentrantCallee();
        FounderLock directLock = new FounderLock(address(token), founder, address(poolMock), launch);
        token.transfer(address(directLock), 100_000e18);

        poolMock.forwardNotifyRedeem(address(directLock), 100e18);
        poolMock.forwardNotifyRedeem(address(directLock), 50e18);
        assertEq(directLock.redeemTrancheCount(), 1, "same month must merge");
        (uint256 merged, uint256 mergedMonth) = directLock.redeemTranches(0);
        assertEq(merged, 150e18);
        assertEq(mergedMonth, 0);

        for (uint256 m = 1; m < 48; m++) {
            _warpMonth(m);
            poolMock.forwardNotifyRedeem(address(directLock), 1e18);
        }
        assertEq(directLock.redeemTrancheCount(), 48, "48 tranches allowed");

        // Same-month notification at capacity still merges instead of appending.
        poolMock.forwardNotifyRedeem(address(directLock), 1e18);
        assertEq(directLock.redeemTrancheCount(), 48);
        (uint256 lastAmount, uint256 lastMonth) = directLock.redeemTranches(47);
        assertEq(lastMonth, 47);
        assertEq(lastAmount, 2e18);

        // A 49th distinct exercise month reverts.
        _warpMonth(48);
        vm.expectRevert(FounderLock.TooManyTranches.selector);
        poolMock.forwardNotifyRedeem(address(directLock), 1e18);
        assertEq(directLock.redeemTrancheCount(), 48);

        // Even at capacity the ledger stays consistent; notifyCommitment remains independent.
        assertEq(directLock.redeemTotal(), 150e18 + 47e18 + 1e18);
        poolMock.forwardNotifyCommitment(address(directLock), 10e18);
        assertEq(directLock.commitmentVested(), 10e18);
    }

    // ---------------------------------------------------------------------------------------------
    // BP1 with the S5-flex schedule
    // ---------------------------------------------------------------------------------------------

    function test_OnProtocolBurnHaircutMatchesFormula() public {
        _warpMonth(37);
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

    function test_OnProtocolBurnS5FlexExampleExactly() public {
        // Month 37, no exercise: sync moves the first Commitment tranche 35,000,000 / 60 into FounderLock.
        _warpMonth(37);
        uint256 t = T0;
        assertEq(pool.redeemRemaining(), T0, "no exercise yet");
        uint256 s = token.totalSupply();
        uint256 b = 5_000_000e18;
        token.transfer(engine, b);
        vm.prank(engine);
        token.burn(b);
        vm.prank(engine);
        pool.onProtocolBurn(b, s);

        assertEq(pool.lastVestMonth(), 37);
        assertEq(lock.commitmentVested(), 583_333_333_333_333_333_333_333, "first tranche t1 synced before BP1");
        assertEq(token.balanceOf(address(lock)), lock.commitmentVested());

        uint256 xT = t - pool.redeemRemaining();
        uint256 xK = 34_416_666_666_666_666_666_666_667 - pool.commitmentUnvested();
        assertEq(xT, 26_025_852_346_664_353_257_569, "x_T");
        assertEq(xK, 179_144_616_986_206_298_256_268, "x_K");
        assertEq(xT + xK, 205_170_469_332_870_651_513_837, "x");
        assertEq(pool.redeemRemaining(), 4_973_974_147_653_335_646_742_431, "T'");
        assertEq(pool.commitmentUnvested(), 34_237_522_049_680_460_368_410_399, "K'");
        assertEq(pool.redeemRemaining() + pool.commitmentUnvested(), 39_211_496_197_333_796_015_152_830, "P'");
        assertEq(token.totalSupply(), 994_794_829_530_667_129_348_486_163, "S'");
        assertEq(token.balanceOf(address(pool)), pool.redeemRemaining() + pool.commitmentUnvested());
        assertEq(token.balanceOf(address(lock)), lock.commitmentVested(), "FounderLock tokens untouched");
    }

    function test_OnProtocolBurnRevertsForNonEngine() public {
        _warpMonth(40);
        uint256 s = token.totalSupply() + 1e18;
        vm.prank(alice);
        vm.expectRevert(FounderPool.OnlyBurnEngine.selector);
        pool.onProtocolBurn(1e18, s);
    }

    function test_OnProtocolBurnSyncsVestingBeforeHaircut() public {
        _warpMonth(40);
        (uint256 vestedAt40,) = _commitmentAt(40);
        uint256 s = token.totalSupply();
        uint256 b = 1_000_000e18;

        token.transfer(engine, b);
        vm.prank(engine);
        token.burn(b);

        vm.prank(engine);
        pool.onProtocolBurn(b, s);

        assertEq(pool.lastVestMonth(), 40);
        assertEq(lock.commitmentVested(), vestedAt40, "months 37..40 vested before the haircut");
        assertEq(token.balanceOf(address(pool)), pool.redeemRemaining() + pool.commitmentUnvested());
        assertEq(token.balanceOf(address(lock)), lock.commitmentVested());
    }

    function test_OnProtocolBurnAtMonth60SyncsThenHaircuts() public {
        _warpMonth(60);
        (uint256 vestedAt60, uint256 unvestedAt60) = _commitmentAt(60);
        uint256 s = token.totalSupply();
        uint256 b = 2_000_000e18;
        assertEq(pool.redeemRemaining(), T0, "no exercise yet");
        token.transfer(engine, b);
        vm.prank(engine);
        token.burn(b);

        vm.prank(engine);
        pool.onProtocolBurn(b, s);

        assertEq(pool.lastVestMonth(), 60);
        assertEq(lock.commitmentVested(), vestedAt60, "24 tranches vested before the haircut");

        uint256 kAfterSync = unvestedAt60;
        uint256 p = T0 + kAfterSync;
        uint256 x = (p * b) / (s - p);
        uint256 xT = (x * T0) / p;
        uint256 xK = x - xT;
        assertEq(pool.redeemRemaining(), T0 - xT);
        assertEq(pool.commitmentUnvested(), kAfterSync - xK);
        assertEq(token.balanceOf(address(lock)), vestedAt60, "FounderLock untouched by BP1");
        assertEq(token.balanceOf(address(pool)), pool.redeemRemaining() + pool.commitmentUnvested());
    }

    function test_OnProtocolBurnAfterM96WithRedeemOnly() public {
        _warpMonth(100);
        uint256 s = token.totalSupply();
        uint256 b = 3_000_000e18;
        assertEq(pool.redeemRemaining(), T0, "no exercise yet");
        token.transfer(engine, b);
        vm.prank(engine);
        token.burn(b);

        vm.prank(engine);
        pool.onProtocolBurn(b, s);

        assertEq(pool.lastVestMonth(), 96);
        assertEq(pool.commitmentUnvested(), 0, "K fully vested at month 96");
        assertEq(lock.commitmentVested(), K0, "sync at month 100 moved the rest");

        // BP1 applies only to the remaining Redeem bucket.
        uint256 p = T0;
        uint256 x = (p * b) / (s - p);
        assertEq(pool.redeemRemaining(), T0 - x);
        assertEq(token.balanceOf(address(pool)), T0 - x);
        assertEq(token.totalSupply(), s - b - x);
        assertEq(token.balanceOf(address(lock)), K0, "vested Commitment untouched");
    }

    function test_OnProtocolBurnAfterExpiryWithCommitmentOnly() public {
        _warpMonth(61);
        vm.prank(alice);
        pool.burnExpiredRedeem();
        assertEq(pool.redeemRemaining(), 0);

        (uint256 vestedAt61, uint256 unvestedAt61) = _commitmentAt(61);
        uint256 s = token.totalSupply();
        uint256 b = 1_000_000e18;
        token.transfer(engine, b);
        vm.prank(engine);
        token.burn(b);
        vm.prank(engine);
        pool.onProtocolBurn(b, s);

        uint256 p = unvestedAt61;
        uint256 x = (p * b) / (s - p);
        assertEq(pool.redeemRemaining(), 0, "no redeem left");
        assertEq(pool.commitmentUnvested(), p - x, "BP1 falls only on unvested K");
        assertEq(lock.commitmentVested(), vestedAt61, "vested K untouched");
        assertEq(token.balanceOf(address(pool)), p - x);
        assertEq(token.totalSupply(), s - b - x);
    }

    function test_OnProtocolBurnNoopWhenPoolEmptyAtM97() public {
        _warpMonth(60);
        _exercise(T0 / 2);
        _exercise(T0 / 2);
        _warpMonth(97);
        pool.sync(); // settles months 61..96 into FounderLock
        assertEq(pool.lastVestMonth(), 96, "sync settled at month 96");
        assertEq(pool.commitmentUnvested(), 0);
        assertEq(pool.redeemRemaining(), 0);
        assertEq(lock.commitmentVested(), K0, "all Commitment vested");

        uint256 s = token.totalSupply();
        uint256 b = 1_000_000e18;
        token.transfer(engine, b);
        vm.prank(engine);
        token.burn(b);

        vm.recordLogs();
        vm.prank(engine);
        pool.onProtocolBurn(b, s);
        assertEq(token.totalSupply(), s - b, "no pool burn when P == 0");
        assertEq(vm.getRecordedLogs().length, 0, "no events when P == 0");
    }

    function test_OnProtocolBurnZeroBurnedIsNoop() public {
        _warpMonth(45);
        _exercise(T0 / 48);
        uint256 supplyBefore = token.totalSupply();
        uint256 tBefore = pool.redeemRemaining();
        uint256 kBefore = pool.commitmentUnvested();

        vm.prank(engine);
        pool.onProtocolBurn(0, supplyBefore);
        assertEq(token.totalSupply(), supplyBefore);
        assertEq(pool.redeemRemaining(), tBefore);
        assertEq(pool.commitmentUnvested(), kBefore);
        assertEq(lock.commitmentVested() + pool.commitmentUnvested(), K0, "no commitment burned");
    }

    function test_OnProtocolBurnRevertsOnInconsistentSupply() public {
        _warpMonth(40);
        uint256 s = token.totalSupply();

        // Engine claims a burn that did not happen; the whole call (including sync) rolls back.
        vm.prank(engine);
        vm.expectRevert(FounderPool.BadSupply.selector);
        pool.onProtocolBurn(1e18, s);
        assertEq(pool.lastVestMonth(), 36, "sync leaked on BadSupply");
        assertEq(pool.commitmentUnvested(), K0);

        // Engine burns 1e18 but reports supplyBefore <= P.
        token.transfer(engine, 1e18);
        vm.prank(engine);
        token.burn(1e18);
        vm.prank(engine);
        vm.expectRevert(FounderPool.BadSupply.selector);
        pool.onProtocolBurn(1e18, 1e18);
        assertEq(pool.lastVestMonth(), 36, "sync leaked on BadSupply");

        // engineBurned >= supplyBefore.
        vm.prank(engine);
        vm.expectRevert(FounderPool.BadSupply.selector);
        pool.onProtocolBurn(s, s);
        assertEq(pool.redeemRemaining(), T0);
        assertEq(pool.commitmentUnvested(), K0);
    }

    // ---------------------------------------------------------------------------------------------
    // Misc
    // ---------------------------------------------------------------------------------------------

    function test_VoluntaryBurnDoesNotChangePool() public {
        token.transfer(alice, 1_000e18);
        vm.prank(alice);
        token.burn(1_000e18);

        assertEq(pool.redeemRemaining(), T0);
        assertEq(pool.commitmentUnvested(), K0);
        assertEq(pool.lastVestMonth(), 36);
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
}

/// @notice Isolated FounderLock tests with a mock pool: tranche cap, per-tranche boundaries and direct
///         Commitment cliff checks that do not depend on FounderPool's own sync.
contract FounderLockTrancheTest is Test {
    TSEA internal token;
    ReentrantCallee internal poolMock;
    FounderLock internal lock;

    address internal founder;
    uint256 internal constant MONTH = 30 days;
    uint256 internal launch;

    function setUp() public {
        founder = makeAddr("founder");
        launch = 1_000_000;
        vm.warp(launch);
        token = new TSEA();
        poolMock = new ReentrantCallee();
        lock = new FounderLock(address(token), founder, address(poolMock), launch);
        token.transfer(address(lock), 10_000_000e18);
    }

    function _warpMonth(uint256 m) internal {
        vm.warp(launch + m * MONTH);
    }

    function test_DirectRedeemTrancheVestingBoundariesFromMonth0() public {
        // Tranche notified at month 0 (direct mock): cliff 12, linear 48, full at month 60.
        uint256 amount = 4_800e18;
        poolMock.forwardNotifyRedeem(address(lock), amount);
        assertEq(lock.redeemTrancheCount(), 1);

        _warpMonth(12);
        assertEq(lock.redeemEntitlement(), 0);
        _warpMonth(13);
        assertEq(lock.redeemEntitlement(), 100e18);
        _warpMonth(59);
        assertEq(lock.redeemEntitlement(), 4_700e18);
        _warpMonth(60);
        assertEq(lock.redeemEntitlement(), amount);

        vm.prank(founder);
        lock.claimRedeem();
        assertEq(lock.redeemReleased(), amount);

        _warpMonth(61);
        assertEq(lock.redeemEntitlement(), amount, "no accrual past full vest");
        vm.prank(founder);
        vm.expectRevert(FounderLock.NothingToClaim.selector);
        lock.claimRedeem();
    }

    function test_DirectTrancheNotifiedAtMonth60VestsAtMonth120() public {
        _warpMonth(60);
        uint256 amount = 480e18;
        poolMock.forwardNotifyRedeem(address(lock), amount);
        (uint256 ta, uint256 tm) = lock.redeemTranches(0);
        assertEq(ta, amount);
        assertEq(tm, 60);

        _warpMonth(72);
        assertEq(lock.redeemEntitlement(), 0, "elapsed 12");
        _warpMonth(73);
        assertEq(lock.redeemEntitlement(), 10e18, "elapsed 13");
        _warpMonth(119);
        assertEq(lock.redeemEntitlement(), 470e18, "elapsed 59");
        _warpMonth(120);
        assertEq(lock.redeemEntitlement(), amount, "elapsed 60");
        _warpMonth(200);
        assertEq(lock.redeemEntitlement(), amount, "capped at 120");
    }

    function test_DirectCommitmentCliffAndNoDoubleClaim() public {
        uint256 amount = 1_000e18;
        poolMock.forwardNotifyCommitment(address(lock), amount);

        _warpMonth(35);
        assertEq(lock.claimableCommitment(), 0);
        _warpMonth(36);
        assertEq(lock.claimableCommitment(), 0, "zero through month 36");
        vm.prank(founder);
        vm.expectRevert(FounderLock.NothingToClaim.selector);
        lock.claimCommitment();

        _warpMonth(37);
        assertEq(lock.claimableCommitment(), amount);
        vm.prank(founder);
        lock.claimCommitment();
        assertEq(lock.commitmentClaimed(), amount);
        assertEq(token.balanceOf(founder), amount);
        assertEq(lock.claimableCommitment(), 0);

        vm.prank(founder);
        vm.expectRevert(FounderLock.NothingToClaim.selector);
        lock.claimCommitment();
    }

    function test_UnlockNumeratorBoundaries() public view {
        assertEq(lock.CLIFF_MONTHS(), 12);
        assertEq(lock.VEST_MONTHS(), 48);
        assertEq(lock.COMMITMENT_CLIFF_MONTHS(), 36);
        assertEq(lock.MAX_MONTHS(), 120);
        assertEq(lock.MAX_REDEEM_TRANCHES(), 48);

        assertEq(lock.redeemUnlockNumerator(0), 0);
        assertEq(lock.redeemUnlockNumerator(12), 0);
        assertEq(lock.redeemUnlockNumerator(13), 1);
        assertEq(lock.redeemUnlockNumerator(25), 13);
        assertEq(lock.redeemUnlockNumerator(59), 47);
        assertEq(lock.redeemUnlockNumerator(60), 48);
        assertEq(lock.redeemUnlockNumerator(100), 48);
    }
}
