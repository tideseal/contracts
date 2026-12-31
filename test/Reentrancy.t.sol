// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {TSEA} from "../src/TSEA.sol";
import {BurnEngine} from "../src/BurnEngine.sol";
import {FounderPool} from "../src/FounderPool.sol";
import {FounderLock} from "../src/FounderLock.sol";
import {TickMath} from "../src/libraries/TickMath.sol";
import {MockWETH} from "./mocks/MockWETH.sol";
import {MockPool} from "./mocks/MockPool.sol";
import {MockSwapRouter} from "./mocks/MockSwapRouter.sol";
import {MockFounderPool} from "./mocks/MockFounderPool.sol";
import {MockFeeRouter} from "./mocks/MockFeeRouter.sol";
import {ReentrantCallee} from "./mocks/ReentrantCallee.sol";
import {CallbackERC20} from "./mocks/CallbackERC20.sol";

/// @notice Explicit reentrancy tests for BurnEngine.settleEpoch via its two mutating external callees:
///         the swap router callback and FounderPool.onProtocolBurn. (`pool.observe` is invoked with
///         STATICCALL, so a malicious pool cannot mutate BurnEngine state from inside observe.)
contract BurnEngineCallbackReentrancyTest is Test {
    TSEA internal token;
    MockWETH internal wbnb;
    MockPool internal pool;
    MockSwapRouter internal router;
    MockFounderPool internal founderPool;
    BurnEngine internal engine;
    bool internal tokenIsToken0;
    int24 internal baseTick;

    uint256 internal constant START = 1_000_000;
    uint256 internal constant EPOCH = 7 days;
    uint256 internal constant TWAP_WINDOW = 3600;
    uint256 internal constant MAX_DELAY = 1800;
    uint256 internal constant MIN_SPEND = 0.05 ether;
    uint256 internal constant SPEND_BPS = 2500;
    uint256 internal constant MAX_SPEND = 2 ether;
    uint256 internal constant MAX_BUY = 5_000_000e18;
    uint256 internal constant SLIPPAGE_BPS = 150;
    int256 internal constant RISE_TICKS = 487;
    uint256 internal constant DEADLINE = 300;
    uint256 internal constant EXPECTED_BUY = 245_462_175_214_463_311_682_501;

    function setUp() public {
        vm.warp(START);
        token = new TSEA();
        wbnb = new MockWETH();
        pool = new MockPool();
        router = new MockSwapRouter(address(wbnb), address(token));
        founderPool = new MockFounderPool();

        tokenIsToken0 = address(token) < address(wbnb);
        baseTick = tokenIsToken0 ? int24(-138155) : int24(138155);
        engine = new BurnEngine(
            address(token),
            address(wbnb),
            address(pool),
            address(router),
            address(founderPool),
            START,
            EPOCH,
            TWAP_WINDOW,
            MAX_DELAY,
            MIN_SPEND,
            SPEND_BPS,
            MAX_SPEND,
            MAX_BUY,
            SLIPPAGE_BPS,
            RISE_TICKS,
            DEADLINE,
            int24(-887272),
            int24(887272)
        );

        token.transfer(address(router), 50_000_000e18);
        wbnb.deposit{value: 7 ether}();
        wbnb.transfer(address(router), 5 ether);
        wbnb.transfer(address(engine), 1 ether);
        pool.setMeanTick(baseTick, uint32(TWAP_WINDOW));
        router.setPriceWad(_priceWad(baseTick));
    }

    function _priceWad(int24 tick) internal view returns (uint256) {
        uint160 s = TickMath.getSqrtRatioAtTick(tick);
        uint256 sq = uint256(s) * uint256(s);
        if (tokenIsToken0) return Math.mulDiv(sq, 1e18, uint256(1) << 192);
        return Math.mulDiv(1e18, uint256(1) << 192, sq);
    }

    function test_SettleEpochReentrancyFromSwapRouterBlocked() public {
        router.setCallback(address(engine), abi.encodeCall(BurnEngine.settleEpoch, ()));
        vm.warp(START + EPOCH + 600);
        uint256 supplyBefore = token.totalSupply();
        uint256 reservoirBefore = wbnb.balanceOf(address(engine));

        engine.settleEpoch();

        assertTrue(router.callbackAttempted(), "callback not attempted");
        assertFalse(router.callbackSucceeded(), "reentrant settleEpoch succeeded");
        assertEq(bytes32(router.callbackRevertSelector()), bytes32(BurnEngine.Reentrancy.selector));
        assertEq(router.swapCalls(), 1, "reentrant swap executed");
        assertEq(founderPool.calls(), 1, "FounderPool notified twice");
        uint256 burned = founderPool.lastBurned();
        assertEq(burned, EXPECTED_BUY, "bought amount changed");
        assertEq(token.totalSupply(), supplyBefore - burned, "burn accounting wrong");
        assertEq(engine.lastFinalizedEpoch(), 1);
        assertTrue(engine.lastTwapSet());
        assertLt(wbnb.balanceOf(address(engine)), reservoirBefore);
        assertEq(token.balanceOf(address(engine)), 0);
        assertEq(wbnb.allowance(address(engine), address(router)), 0);
    }

    function test_SettleEpochReentrancyFromFounderPoolBlocked() public {
        ReentrantCallee callee = new ReentrantCallee();
        BurnEngine engine2 = new BurnEngine(
            address(token),
            address(wbnb),
            address(pool),
            address(router),
            address(callee),
            START,
            EPOCH,
            TWAP_WINDOW,
            MAX_DELAY,
            MIN_SPEND,
            SPEND_BPS,
            MAX_SPEND,
            MAX_BUY,
            SLIPPAGE_BPS,
            RISE_TICKS,
            DEADLINE,
            int24(-887272),
            int24(887272)
        );
        wbnb.transfer(address(engine2), 1 ether);
        callee.arm(address(engine2), abi.encodeCall(BurnEngine.settleEpoch, ()), address(0));

        vm.warp(START + EPOCH + 600);
        uint256 supplyBefore = token.totalSupply();
        uint256 reservoirBefore = wbnb.balanceOf(address(engine2));

        engine2.settleEpoch();

        assertTrue(callee.callbackAttempted(), "callback not attempted");
        assertFalse(callee.callbackSucceeded(), "reentrant settleEpoch succeeded");
        assertEq(bytes32(callee.callbackRevertSelector()), bytes32(BurnEngine.Reentrancy.selector));
        assertEq(callee.onProtocolBurnCalls(), 1, "onProtocolBurn called twice");
        uint256 burned = supplyBefore - token.totalSupply();
        assertEq(burned, EXPECTED_BUY, "bought amount changed");
        assertEq(callee.lastEngineBurned(), burned);
        assertEq(callee.lastSupplyBefore(), supplyBefore);
        assertEq(engine2.lastFinalizedEpoch(), 1);
        assertTrue(engine2.lastTwapSet());
        assertEq(engine2.lastTseaTick(), tokenIsToken0 ? int256(baseTick) : -int256(baseTick));
        assertEq(token.balanceOf(address(engine2)), 0);
        assertEq(router.swapCalls(), 1, "reentrant swap executed");
        assertLt(wbnb.balanceOf(address(engine2)), reservoirBefore);
        assertEq(engine.lastFinalizedEpoch(), 0, "primary engine must be untouched");
    }
}

/// @notice Explicit reentrancy tests for FounderPool external-call boundaries: FounderLock notify
///         callbacks during exerciseRedeem (after sync and after token transfer), the FeeRouter.route
///         callback during Redeem payment, and the FounderLock notify callback during onProtocolBurn.
contract FounderPoolCallbackReentrancyTest is Test {
    TSEA internal token;
    MockWETH internal wbnb;
    MockFeeRouter internal router;
    address internal founder;
    address internal engine;

    uint256 internal constant T0 = 5_000_000e18;
    uint256 internal constant K0 = 35_000_000e18;
    uint256 internal constant MONTH = 30 days;
    uint256 internal constant STRIKE = 1e12;
    uint256 internal launch;

    function setUp() public {
        founder = makeAddr("founder");
        engine = makeAddr("engine");
        launch = 1_000_000;
        vm.warp(launch);
        token = new TSEA();
        wbnb = new MockWETH();
        router = new MockFeeRouter();
    }

    function test_ExerciseRedeemReentrancyFromFounderLockNotifyCommitmentBlocked() public {
        ReentrantCallee callee = new ReentrantCallee();
        FounderPool pool = new FounderPool(
            address(token), address(wbnb), address(router), address(callee), founder, engine, launch, STRIKE
        );
        token.transfer(address(pool), T0 + K0);

        // Month 37: _sync() vests the first Commitment tranche (K / 60) and calls notifyCommitment while locked.
        vm.warp(launch + 37 * MONTH);
        uint256 amount = T0 / 120;
        uint256 cost = (amount * STRIKE) / 1e18;
        vm.deal(founder, cost);
        callee.arm(address(pool), abi.encodeCall(FounderPool.exerciseRedeem, (1)), address(0));

        vm.prank(founder);
        pool.exerciseRedeem{value: cost}(amount);

        assertTrue(callee.callbackAttempted(), "callback not attempted");
        assertFalse(callee.callbackSucceeded(), "reentrant exerciseRedeem succeeded");
        assertEq(bytes32(callee.callbackRevertSelector()), bytes32(FounderPool.Reentrancy.selector));
        uint256 tranche = K0 / 60;
        assertEq(callee.notifyCommitmentCalls(), 1);
        assertEq(callee.lastNotifyCommitment(), tranche);
        assertEq(callee.notifyRedeemCalls(), 1);
        assertEq(callee.lastNotifyRedeem(), amount);
        assertEq(pool.lastVestMonth(), 37);
        assertEq(pool.commitmentUnvested(), K0 - tranche);
        assertEq(pool.redeemRemaining(), T0 - amount);
        assertEq(pool.redeemExercised(), amount);
        assertEq(token.balanceOf(address(pool)), pool.redeemRemaining() + pool.commitmentUnvested());
        assertEq(token.balanceOf(address(callee)), tranche + amount);
        assertEq(wbnb.balanceOf(address(router)), cost);
        assertEq(router.routeCalls(), 1);
    }

    function test_ExerciseRedeemReentrancyFromFounderLockNotifyRedeemBlocked() public {
        ReentrantCallee callee = new ReentrantCallee();
        FounderPool pool = new FounderPool(
            address(token), address(wbnb), address(router), address(callee), founder, engine, launch, STRIKE
        );
        token.transfer(address(pool), T0 + K0);

        // Month 13: before the 36-month Commitment cliff, so the first lock callback is notifyRedeem
        // after the token transfer.
        vm.warp(launch + 13 * MONTH);
        uint256 amount = T0 / 120;
        uint256 cost = (amount * STRIKE) / 1e18;
        vm.deal(founder, cost);
        callee.arm(address(pool), abi.encodeCall(FounderPool.exerciseRedeem, (1)), address(0));

        vm.prank(founder);
        pool.exerciseRedeem{value: cost}(amount);

        assertTrue(callee.callbackAttempted(), "callback not attempted");
        assertFalse(callee.callbackSucceeded(), "reentrant exerciseRedeem succeeded");
        assertEq(bytes32(callee.callbackRevertSelector()), bytes32(FounderPool.Reentrancy.selector));
        assertEq(callee.notifyCommitmentCalls(), 0, "month 13 is before the Commitment cliff");
        assertEq(callee.notifyRedeemCalls(), 1);
        assertEq(callee.lastNotifyRedeem(), amount);
        assertEq(pool.lastVestMonth(), 36, "cliff month unchanged");
        assertEq(pool.commitmentUnvested(), K0);
        assertEq(pool.redeemRemaining(), T0 - amount);
        assertEq(pool.redeemExercised(), amount);
        assertEq(token.balanceOf(address(callee)), amount);
        assertEq(token.balanceOf(address(pool)), T0 - amount + K0);
        assertEq(wbnb.balanceOf(address(router)), cost);
        assertEq(router.routeCalls(), 1);
    }

    function test_ExerciseRedeemReentrancyFromFeeRouterBlocked() public {
        ReentrantCallee evilRouter = new ReentrantCallee();
        uint256 n = vm.getNonce(address(this));
        address predictedPool = vm.computeCreateAddress(address(this), n);
        address predictedLock = vm.computeCreateAddress(address(this), n + 1);
        FounderPool pool = new FounderPool(
            address(token), address(wbnb), address(evilRouter), predictedLock, founder, engine, launch, STRIKE
        );
        FounderLock lock = new FounderLock(address(token), founder, predictedPool, launch);
        assertEq(address(pool), predictedPool);
        assertEq(address(lock), predictedLock);
        token.transfer(address(pool), T0 + K0);

        vm.warp(launch + 13 * MONTH);
        uint256 amount = T0 / 120;
        uint256 cost = (amount * STRIKE) / 1e18;
        vm.deal(founder, cost);
        // FeeRouter.route() is invoked while exerciseRedeem is mid-flight (after quota/payment updates).
        evilRouter.arm(address(pool), abi.encodeCall(FounderPool.exerciseRedeem, (1)), address(0));

        vm.prank(founder);
        pool.exerciseRedeem{value: cost}(amount);

        assertTrue(evilRouter.callbackAttempted(), "callback not attempted");
        assertFalse(evilRouter.callbackSucceeded(), "reentrant exerciseRedeem succeeded");
        assertEq(bytes32(evilRouter.callbackRevertSelector()), bytes32(FounderPool.Reentrancy.selector));
        assertEq(evilRouter.routeCalls(), 1, "route called twice");
        assertEq(wbnb.balanceOf(address(evilRouter)), cost);
        assertEq(lock.redeemTotal(), amount);
        assertEq(lock.redeemReleased(), 0);
        assertEq(lock.claimableRedeem(), 0, "month-13 exercise starts its own 12-month cliff");
        assertEq(token.balanceOf(address(lock)), amount);
        assertEq(pool.redeemRemaining(), T0 - amount);
        assertEq(pool.redeemExercised(), amount);
        assertEq(token.balanceOf(address(pool)), pool.redeemRemaining() + pool.commitmentUnvested());
    }

    function test_OnProtocolBurnReentrancyFromFounderLockBlocked() public {
        ReentrantCallee callee = new ReentrantCallee();
        FounderPool pool = new FounderPool(
            address(token), address(wbnb), address(router), address(callee), founder, engine, launch, STRIKE
        );
        token.transfer(address(pool), T0 + K0);

        // Month 37: onProtocolBurn syncs first, calling notifyCommitment on the lock mock while locked.
        vm.warp(launch + 37 * MONTH);
        uint256 s = token.totalSupply();
        uint256 b = 1_000_000e18;
        token.transfer(engine, b);
        vm.prank(engine);
        token.burn(b);
        callee.arm(address(pool), abi.encodeCall(FounderPool.onProtocolBurn, (1, s)), address(0));

        vm.prank(engine);
        pool.onProtocolBurn(b, s);

        assertTrue(callee.callbackAttempted(), "callback not attempted");
        assertFalse(callee.callbackSucceeded(), "reentrant onProtocolBurn succeeded");
        assertEq(bytes32(callee.callbackRevertSelector()), bytes32(FounderPool.Reentrancy.selector));
        assertEq(callee.notifyCommitmentCalls(), 1);
        assertEq(callee.onProtocolBurnCalls(), 0, "lock mock must not receive onProtocolBurn");
        assertEq(pool.lastVestMonth(), 37);

        uint256 tranche = K0 / 60;
        uint256 t = T0;
        uint256 k = K0 - tranche;
        uint256 p = t + k;
        uint256 x = (p * b) / (s - p);
        uint256 xT = (x * t) / p;
        uint256 xK = x - xT;
        assertEq(pool.redeemRemaining(), t - xT);
        assertEq(pool.commitmentUnvested(), k - xK);
        assertEq(token.totalSupply(), s - b - x);
        assertEq(token.balanceOf(address(pool)), pool.redeemRemaining() + pool.commitmentUnvested());
        assertEq(token.balanceOf(address(callee)), tranche);
    }
}

/// @notice Explicit reentrancy tests for FounderLock claim paths. With the production TSEA (no token
///         callbacks) claimRedeem has no external callback surface; claimCommitment calls pool.sync()
///         first. The tests simulate a callback-bearing token and a malicious pool that both try to
///         re-enter claimRedeem/claimCommitment while the lock is held.
contract FounderLockCallbackReentrancyTest is Test {
    CallbackERC20 internal evilTsea;
    TSEA internal token;
    ReentrantCallee internal poolMock;
    address internal founder;
    uint256 internal constant MONTH = 30 days;
    uint256 internal launch;

    function setUp() public {
        founder = makeAddr("founder");
        launch = 1_000_000;
        vm.warp(launch);
        evilTsea = new CallbackERC20("Evil TSEA", "ETSEA");
        token = new TSEA();
        poolMock = new ReentrantCallee();
    }

    function test_ClaimRedeemReentrancyFromTokenCallbackBlocked() public {
        uint256 amount = 600e18;
        FounderLock lock = new FounderLock(address(evilTsea), founder, address(poolMock), launch);
        evilTsea.mint(address(lock), amount);
        poolMock.forwardNotifyRedeem(address(lock), amount);
        vm.warp(launch + 72 * MONTH);
        assertEq(lock.claimableRedeem(), amount);

        // The callback token simulates the founder calling back during the TSEA payout transfer.
        evilTsea.arm(address(lock), abi.encodeCall(FounderLock.claimRedeem, ()), founder);
        vm.prank(founder);
        lock.claimRedeem();

        assertTrue(evilTsea.callbackAttempted(), "callback not attempted");
        assertFalse(evilTsea.callbackSucceeded(), "reentrant claimRedeem succeeded");
        assertEq(bytes32(evilTsea.callbackRevertSelector()), bytes32(FounderLock.Reentrancy.selector));
        assertEq(lock.redeemTotal(), amount);
        assertEq(lock.redeemReleased(), amount);
        assertEq(lock.claimableRedeem(), 0);
        assertEq(evilTsea.balanceOf(founder), amount);
        assertEq(evilTsea.balanceOf(address(lock)), 0);

        // Lock released and no double claim.
        vm.prank(founder);
        vm.expectRevert(FounderLock.NothingToClaim.selector);
        lock.claimRedeem();
    }

    function test_ClaimCommitmentReentrancyFromPoolSyncCallbackBlocked() public {
        uint256 amount = 600e18;
        FounderLock lock = new FounderLock(address(token), founder, address(poolMock), launch);
        token.transfer(address(lock), amount);
        poolMock.forwardNotifyCommitment(address(lock), amount);
        vm.warp(launch + 37 * MONTH);

        // Malicious pool re-enters claimCommitment from sync(), which FounderLock calls while locked.
        poolMock.arm(address(lock), abi.encodeCall(FounderLock.claimCommitment, ()), founder);
        vm.prank(founder);
        lock.claimCommitment();

        assertTrue(poolMock.callbackAttempted(), "callback not attempted");
        assertFalse(poolMock.callbackSucceeded(), "reentrant claimCommitment succeeded");
        assertEq(bytes32(poolMock.callbackRevertSelector()), bytes32(FounderLock.Reentrancy.selector));
        assertEq(poolMock.syncCalls(), 1, "sync called twice");
        assertEq(lock.commitmentVested(), amount);
        assertEq(lock.commitmentClaimed(), amount);
        assertEq(lock.claimableCommitment(), 0);
        assertEq(token.balanceOf(founder), amount);
        assertEq(token.balanceOf(address(lock)), 0);

        vm.prank(founder);
        vm.expectRevert(FounderLock.NothingToClaim.selector);
        lock.claimCommitment();
    }

    function test_ClaimCommitmentReentrancyFromTokenCallbackBlocked() public {
        uint256 amount = 600e18;
        FounderLock lock = new FounderLock(address(evilTsea), founder, address(poolMock), launch);
        evilTsea.mint(address(lock), amount);
        poolMock.forwardNotifyCommitment(address(lock), amount);
        vm.warp(launch + 37 * MONTH);

        // The pool.sync() call in claimCommitment succeeds (unarmed); the payout transfer then triggers
        // the malicious token callback into claimCommitment while the lock is still held.
        evilTsea.arm(address(lock), abi.encodeCall(FounderLock.claimCommitment, ()), founder);
        vm.prank(founder);
        lock.claimCommitment();

        assertTrue(evilTsea.callbackAttempted(), "callback not attempted");
        assertFalse(evilTsea.callbackSucceeded(), "reentrant claimCommitment succeeded");
        assertEq(bytes32(evilTsea.callbackRevertSelector()), bytes32(FounderLock.Reentrancy.selector));
        assertEq(poolMock.syncCalls(), 1);
        assertEq(lock.commitmentVested(), amount);
        assertEq(lock.commitmentClaimed(), amount);
        assertEq(lock.claimableCommitment(), 0);
        assertEq(evilTsea.balanceOf(founder), amount);
        assertEq(evilTsea.balanceOf(address(lock)), 0);
    }
}
