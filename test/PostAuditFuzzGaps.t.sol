// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {TSEA} from "../src/TSEA.sol";
import {FounderPool} from "../src/FounderPool.sol";
import {FounderLock} from "../src/FounderLock.sol";
import {BurnEngine} from "../src/BurnEngine.sol";
import {TickMath} from "../src/libraries/TickMath.sol";
import {MockWETH} from "./mocks/MockWETH.sol";
import {MockFeeRouter} from "./mocks/MockFeeRouter.sol";
import {MockPool} from "./mocks/MockPool.sol";
import {MockSwapRouter} from "./mocks/MockSwapRouter.sol";
import {MockFounderPool} from "./mocks/MockFounderPool.sol";

/// @dev Later-audit-scope tests only. Does not modify frozen `src/` or existing tests.
///      Covers cheap property gaps recorded in docs/quality (eligibility, vesting numerator,
///      Redeem dust rounding, TickMath/quote monotonicity).

contract TickMathHarness {
    function sqrtRatioAtTick(int24 tick) external pure returns (uint160) {
        return TickMath.getSqrtRatioAtTick(tick);
    }
}

contract QuoteHarnessPostAudit is BurnEngine {
    constructor(address tsea_, address wbnb_, address pool_, address router_, address founderPool_)
        BurnEngine(
            tsea_,
            wbnb_,
            pool_,
            router_,
            founderPool_,
            1,
            7 days,
            3600,
            1800,
            0.05 ether,
            2500,
            2 ether,
            5_000_000e18,
            150,
            487,
            300,
            int24(-887272),
            int24(887272)
        )
    {}

    function quote(int24 tick, uint256 baseAmount, address baseToken, address quoteToken)
        external
        pure
        returns (uint256)
    {
        return _quoteAtTick(tick, baseAmount, baseToken, quoteToken);
    }
}

contract PostAuditFuzzGapsTest is Test {
    uint256 internal constant LAUNCH_STRIKE = 108_751_725_172;
    uint256 internal constant MONTH = 30 days;

    TSEA internal token;
    MockWETH internal wbnb;
    MockFeeRouter internal router;
    FounderPool internal pool;
    FounderLock internal lock;
    TickMathHarness internal ticks;
    QuoteHarnessPostAudit internal quotes;

    address internal founder;
    address internal engine;
    uint256 internal launch;

    function setUp() public {
        founder = makeAddr("founder");
        engine = makeAddr("engine");
        launch = 1_000_000;
        vm.warp(launch);

        token = new TSEA();
        wbnb = new MockWETH();
        router = new MockFeeRouter();

        uint256 n = vm.getNonce(address(this));
        address predictedPool = vm.computeCreateAddress(address(this), n);
        address predictedLock = vm.computeCreateAddress(address(this), n + 1);
        pool = new FounderPool(
            address(token), address(wbnb), address(router), predictedLock, founder, engine, launch, LAUNCH_STRIKE
        );
        lock = new FounderLock(address(token), founder, predictedPool, launch);
        token.transfer(address(pool), pool.INITIAL_REDEEM() + pool.INITIAL_COMMITMENT());

        ticks = new TickMathHarness();

        MockPool mockPool = new MockPool();
        MockSwapRouter swapRouter = new MockSwapRouter(address(wbnb), address(token));
        MockFounderPool founderPool = new MockFounderPool();
        quotes = new QuoteHarnessPostAudit(
            address(token), address(wbnb), address(mockPool), address(swapRouter), address(founderPool)
        );
    }

    function testFuzz_RedeemEligibilityMonotonicAndCapped(uint256 m) public view {
        m = bound(m, 0, 200);
        uint256 a = pool.redeemEligibility(m);
        uint256 b = pool.redeemEligibility(m + 1);
        assertLe(a, pool.INITIAL_REDEEM(), "eligibility above cap");
        assertLe(b, pool.INITIAL_REDEEM(), "next eligibility above cap");
        assertGe(b, a, "eligibility decreased");
        if (m <= pool.REDEEM_CLIFF_MONTHS()) {
            assertEq(a, 0, "eligibility before cliff");
        }
        if (m >= pool.REDEEM_EXERCISE_END()) {
            assertEq(a, pool.INITIAL_REDEEM(), "full eligibility from month 60");
        }
    }

    function testFuzz_RedeemUnlockNumeratorMonotonic(uint256 k) public view {
        k = bound(k, 0, 200);
        uint256 a = lock.redeemUnlockNumerator(k);
        uint256 b = lock.redeemUnlockNumerator(k + 1);
        assertLe(a, lock.VEST_MONTHS(), "numerator above 48");
        assertLe(b, lock.VEST_MONTHS(), "next numerator above 48");
        assertGe(b, a, "unlock numerator decreased");
        if (k <= lock.CLIFF_MONTHS()) {
            assertEq(a, 0, "numerator during cliff");
        }
        if (k >= lock.CLIFF_MONTHS() + lock.VEST_MONTHS()) {
            assertEq(a, lock.VEST_MONTHS(), "fully unlocked");
        }
    }

    function test_RedeemDustAmountHasZeroCostAtLaunchStrike() public {
        uint256 zeroCostAmount = 9_195_256;
        uint256 oneWeiCostAmount = 9_195_257;
        assertEq((zeroCostAmount * LAUNCH_STRIKE) / 1e18, 0, "dust cost");
        assertEq((oneWeiCostAmount * LAUNCH_STRIKE) / 1e18, 1, "first paid amount");

        vm.warp(launch + 13 * MONTH);
        vm.prank(founder);
        pool.exerciseRedeem{value: 0}(zeroCostAmount);

        assertEq(pool.redeemExercised(), zeroCostAmount);
        assertEq(pool.redeemRemaining(), pool.INITIAL_REDEEM() - zeroCostAmount);
        assertEq(token.balanceOf(address(lock)), zeroCostAmount);

        vm.prank(founder);
        vm.expectRevert(FounderPool.BadValue.selector);
        pool.exerciseRedeem{value: 0}(oneWeiCostAmount);
    }

    function testFuzz_TickMathSqrtRatioMonotonic(int24 tick) public view {
        tick = int24(bound(int256(tick), -887272, 887271));
        uint160 a = ticks.sqrtRatioAtTick(tick);
        uint160 b = ticks.sqrtRatioAtTick(tick + 1);
        assertLt(a, b, "sqrt ratio not strictly increasing");
    }

    function testFuzz_QuoteAtTickMonotonicInTick(int24 tick, uint96 amountSeed) public view {
        tick = int24(bound(int256(tick), -200_000, 200_000));
        uint256 amount = bound(uint256(amountSeed), 1e18, 1_000_000e18);
        address low = address(0x100);
        address high = address(0x200);

        uint256 q0 = quotes.quote(tick, amount, low, high);
        uint256 q1 = quotes.quote(tick + 1, amount, low, high);
        assertGe(q1, q0, "token1-per-token0 quote should not fall as tick rises");

        uint256 i0 = quotes.quote(tick, amount, high, low);
        uint256 i1 = quotes.quote(tick + 1, amount, high, low);
        assertLe(i1, i0, "token0-per-token1 quote should not rise as tick rises");
    }
}
