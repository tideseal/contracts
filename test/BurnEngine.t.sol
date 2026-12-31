// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {TSEA} from "../src/TSEA.sol";
import {BurnEngine} from "../src/BurnEngine.sol";
import {TickMath} from "../src/libraries/TickMath.sol";
import {MockWETH, SiphoningWETH} from "./mocks/MockWETH.sol";
import {MockPool} from "./mocks/MockPool.sol";
import {MockSwapRouter} from "./mocks/MockSwapRouter.sol";
import {MockFounderPool} from "./mocks/MockFounderPool.sol";

contract BurnEngineTest is Test {
    TSEA internal token;
    MockWETH internal wbnb;
    MockPool internal pool;
    MockSwapRouter internal router;
    MockFounderPool internal founderPool;
    BurnEngine internal engine;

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

    bool internal tokenIsToken0;
    int24 internal baseTick;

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
        wbnb.deposit{value: 5 ether}();
        wbnb.transfer(address(router), 5 ether);
    }

    function _fundReservoir(uint256 amount) internal {
        vm.deal(address(this), amount);
        wbnb.deposit{value: amount}();
        wbnb.transfer(address(engine), amount);
    }

    function _priceWad(int24 tick) internal view returns (uint256) {
        return _priceWadFor(tokenIsToken0, tick);
    }

    function _priceWadFor(bool isToken0, int24 tick) internal pure returns (uint256) {
        uint160 s = TickMath.getSqrtRatioAtTick(tick);
        uint256 sq = uint256(s) * uint256(s);
        if (isToken0) {
            return Math.mulDiv(sq, 1e18, uint256(1) << 192);
        }
        return Math.mulDiv(1e18, uint256(1) << 192, sq);
    }

    function _quoteAtTick(int24 tick, uint256 baseAmount, address baseToken, address quoteToken)
        internal
        pure
        returns (uint256)
    {
        uint160 sqrtRatioX96 = TickMath.getSqrtRatioAtTick(tick);
        uint256 s = uint256(sqrtRatioX96);
        if (baseToken < quoteToken) {
            return Math.mulDiv(s * s, baseAmount, uint256(1) << 192);
        }
        return Math.mulDiv(baseAmount, uint256(1) << 192, s * s);
    }

    function _setTwap(int24 meanTick) internal {
        pool.setMeanTick(meanTick, uint32(TWAP_WINDOW));
        router.setPriceWad(_priceWad(meanTick));
    }

    function _warpEpoch(uint256 epochNumber, uint256 delta) internal {
        vm.warp(START + epochNumber * EPOCH + delta);
    }

    function test_SettleEpochBuysBurnsAndNotifies() public {
        _fundReservoir(1 ether);
        _setTwap(baseTick);
        _warpEpoch(1, 600);

        uint256 supplyBefore = token.totalSupply();
        uint256 reservoirBefore = wbnb.balanceOf(address(engine));
        uint256 routerWbnbBefore = wbnb.balanceOf(address(router));

        engine.settleEpoch();

        assertEq(founderPool.calls(), 1);
        uint256 bought = founderPool.lastBurned();
        assertGt(bought, 0);
        assertLe(bought, MAX_BUY);
        assertEq(token.totalSupply(), supplyBefore - bought);
        assertEq(founderPool.lastSupplyBefore(), supplyBefore);
        assertEq(engine.lastFinalizedEpoch(), 1);
        assertTrue(engine.lastTwapSet());
        assertEq(engine.lastTseaTick(), tokenIsToken0 ? int256(baseTick) : -int256(baseTick));

        uint256 spent = wbnb.balanceOf(address(router)) - routerWbnbBefore;
        assertGt(spent, 0);
        assertLe(spent, (reservoirBefore * SPEND_BPS) / 10_000);
        assertEq(wbnb.balanceOf(address(engine)), reservoirBefore - spent);
        // v1.3 headroom: effectiveIn = 0.25 * 0.9975 * 0.985 WBNB at tick 138155.
        assertEq(bought, 245_462_175_214_463_311_682_501);
    }

    function test_SettleEpochRevertsTooEarly() public {
        _setTwap(baseTick);
        vm.warp(START + EPOCH - 1);
        vm.expectRevert(BurnEngine.TooEarly.selector);
        engine.settleEpoch();
    }

    function test_SettleEpochRevertsWhenAlreadyFinalized() public {
        _fundReservoir(1 ether);
        _setTwap(baseTick);
        _warpEpoch(1, 600);
        engine.settleEpoch();

        vm.expectRevert(BurnEngine.NothingToSettle.selector);
        engine.settleEpoch();
    }

    function test_EpochExpiresAfterMaxSettleDelay() public {
        _fundReservoir(1 ether);
        _setTwap(baseTick);
        _warpEpoch(1, MAX_DELAY + 1);

        engine.settleEpoch();

        assertEq(engine.lastFinalizedEpoch(), 1);
        assertFalse(engine.lastTwapSet());
        assertEq(founderPool.calls(), 0);
        assertEq(wbnb.balanceOf(address(engine)), 1 ether);
    }

    function test_ObserveOldRevertsWithoutStateChangeThenRetryWorks() public {
        _fundReservoir(1 ether);
        _setTwap(baseTick);
        pool.setRevertObserve(true);
        _warpEpoch(1, 600);

        vm.expectRevert(bytes("OLD"));
        engine.settleEpoch();
        assertEq(engine.lastFinalizedEpoch(), 0);
        assertFalse(engine.lastTwapSet());

        pool.setRevertObserve(false);
        engine.settleEpoch();
        assertEq(engine.lastFinalizedEpoch(), 1);
        assertEq(founderPool.calls(), 1);
    }

    function test_WaitsWhenReservoirBelowMinSpendThenBuys() public {
        _fundReservoir(0.1 ether); // spend = 0.025 < 0.05
        _setTwap(baseTick);
        _warpEpoch(1, 600);

        engine.settleEpoch();
        assertEq(engine.lastFinalizedEpoch(), 0);
        assertEq(founderPool.calls(), 0);

        _fundReservoir(0.2 ether); // reservoir 0.3 -> spend 0.075
        engine.settleEpoch();
        assertEq(engine.lastFinalizedEpoch(), 1);
        assertEq(founderPool.calls(), 1);
    }

    function test_CircuitBreakerSkipsRiseAndUpdatesBaseline() public {
        _fundReservoir(1 ether);
        _setTwap(baseTick);
        _warpEpoch(1, 600);
        engine.settleEpoch();

        uint256 callsAfter1 = founderPool.calls();
        uint256 reservoirAfter1 = wbnb.balanceOf(address(engine));
        int256 tseaTick1 = engine.lastTseaTick();

        int24 tick2 = tokenIsToken0 ? int24(int256(baseTick) + 488) : int24(int256(baseTick) - 488);
        _setTwap(tick2);
        _warpEpoch(2, 600);
        engine.settleEpoch();

        assertEq(founderPool.calls(), callsAfter1);
        assertEq(wbnb.balanceOf(address(engine)), reservoirAfter1);
        assertEq(engine.lastFinalizedEpoch(), 2);
        assertEq(engine.lastTseaTick(), tseaTick1 + 488);

        // Same price as epoch 2 -> no additional rise; buyback resumes.
        _warpEpoch(3, 600);
        engine.settleEpoch();
        assertEq(founderPool.calls(), callsAfter1 + 1);
        assertEq(engine.lastFinalizedEpoch(), 3);
    }

    function test_MaxBuyPerEpochIsAHardCap() public {
        _fundReservoir(10 ether);
        int24 lowTick = tokenIsToken0 ? int24(-200000) : int24(200000);
        _setTwap(lowTick);
        _warpEpoch(1, 600);

        engine.settleEpoch();

        assertEq(founderPool.calls(), 1);
        assertEq(founderPool.lastBurned(), MAX_BUY);
    }

    function test_SwapRevertLeavesStateUnchangedThenRetryWorks() public {
        _fundReservoir(1 ether);
        _setTwap(baseTick);
        router.setRevert(true);
        _warpEpoch(1, 600);

        vm.expectRevert(bytes("SWAP_REVERT"));
        engine.settleEpoch();
        assertEq(engine.lastFinalizedEpoch(), 0);
        assertFalse(engine.lastTwapSet());

        router.setRevert(false);
        engine.settleEpoch();
        assertEq(engine.lastFinalizedEpoch(), 1);
        assertEq(founderPool.calls(), 1);
    }

    function test_PoolRevertLeavesStateUnchangedThenRetryWorks() public {
        _fundReservoir(1 ether);
        _setTwap(baseTick);
        founderPool.setRevert(true);
        _warpEpoch(1, 600);

        vm.expectRevert(bytes("POOL_REVERT"));
        engine.settleEpoch();
        assertEq(engine.lastFinalizedEpoch(), 0);
        assertFalse(engine.lastTwapSet());

        founderPool.setRevert(false);
        engine.settleEpoch();
        assertEq(engine.lastFinalizedEpoch(), 1);
        assertEq(founderPool.calls(), 1);
    }

    function test_ConstructorRejectsBadParams() public {
        vm.expectRevert(BurnEngine.BadParams.selector);
        new BurnEngine(
            address(token),
            address(wbnb),
            address(pool),
            address(router),
            address(founderPool),
            START,
            EPOCH,
            TWAP_WINDOW,
            EPOCH, // maxSettleDelay >= epochDuration -> bad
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
    }

    function test_ConstructorRejectsZeroStartTimeZeroSlippageAndCodelessTargets() public {
        address eoa = makeAddr("codeless");

        vm.expectRevert(BurnEngine.BadParams.selector);
        new BurnEngine(
            address(token),
            address(wbnb),
            address(pool),
            address(router),
            address(founderPool),
            0,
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

        vm.expectRevert(BurnEngine.BadParams.selector);
        new BurnEngine(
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
            0,
            RISE_TICKS,
            DEADLINE,
            int24(-887272),
            int24(887272)
        );

        vm.expectRevert(BurnEngine.BadParams.selector);
        new BurnEngine(
            address(token),
            address(wbnb),
            eoa,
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

        vm.expectRevert(BurnEngine.BadParams.selector);
        new BurnEngine(
            address(token),
            address(wbnb),
            address(pool),
            eoa,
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

        vm.expectRevert(BurnEngine.BadParams.selector);
        new BurnEngine(
            address(token),
            address(wbnb),
            address(pool),
            address(router),
            eoa,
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

        vm.expectRevert(BurnEngine.BadParams.selector);
        new BurnEngine(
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
            0,
            DEADLINE,
            int24(-887272),
            int24(887272)
        );
    }

    function test_SettleAtDeltaZeroAndExactGraceBoundaryBuys() public {
        _fundReservoir(2 ether);
        _setTwap(baseTick);

        // delta = 0: settle exactly at the epoch boundary.
        vm.warp(START + EPOCH);
        engine.settleEpoch();
        assertEq(engine.lastFinalizedEpoch(), 1);
        assertEq(founderPool.calls(), 1);

        // delta = maxSettleDelay (1800s): last valid second, still settles.
        vm.warp(START + 2 * EPOCH + MAX_DELAY);
        engine.settleEpoch();
        assertEq(engine.lastFinalizedEpoch(), 2);
        assertEq(founderPool.calls(), 2);
        assertTrue(engine.lastTwapSet());
    }

    function test_ExpiredEpochPreservesExistingTwapBaseline() public {
        _fundReservoir(2 ether);
        _setTwap(baseTick);
        vm.warp(START + EPOCH + 600);
        engine.settleEpoch();
        assertEq(engine.lastFinalizedEpoch(), 1);
        int256 baseline = engine.lastTseaTick();
        assertTrue(engine.lastTwapSet());
        uint256 reservoirAfter1 = wbnb.balanceOf(address(engine));
        uint256 callsAfter1 = founderPool.calls();
        uint256 supplyAfter1 = token.totalSupply();

        // Move the TWAP far away; the expired epoch must not touch lastTseaTick / lastTwapSet / reservoir.
        int24 movedTick = tokenIsToken0 ? int24(int256(baseTick) + 1000) : int24(int256(baseTick) - 1000);
        _setTwap(movedTick);
        vm.warp(START + 2 * EPOCH + MAX_DELAY + 1);
        engine.settleEpoch();

        assertEq(engine.lastFinalizedEpoch(), 2, "expired epoch finalized");
        assertTrue(engine.lastTwapSet(), "baseline flag cleared on expiry");
        assertEq(engine.lastTseaTick(), baseline, "baseline moved on expiry");
        assertEq(wbnb.balanceOf(address(engine)), reservoirAfter1, "reservoir moved on expiry");
        assertEq(founderPool.calls(), callsAfter1, "expired epoch bought");
        assertEq(token.totalSupply(), supplyAfter1, "expired epoch burned");
    }

    function test_OnlyLatestEpochSettlesWhenMultipleElapsed() public {
        _fundReservoir(2 ether);
        _setTwap(baseTick);

        // Epoch 1 window is skipped entirely; settle lands in epoch 3's window.
        vm.warp(START + 3 * EPOCH + 600);
        engine.settleEpoch();
        assertEq(engine.lastFinalizedEpoch(), 3, "only the latest boundary may settle");
        assertEq(founderPool.calls(), 1, "exactly one buyback");
        assertGt(founderPool.lastBurned(), 0);

        vm.expectRevert(BurnEngine.NothingToSettle.selector);
        engine.settleEpoch();
    }

    function test_AmountInMaxIsTwapCostPlusSlippageCeil() public {
        _fundReservoir(1 ether);
        _setTwap(baseTick);
        _warpEpoch(1, 600);

        engine.settleEpoch();

        uint256 expectedOut = 245_462_175_214_463_311_682_501;
        uint256 spend = (1 ether * SPEND_BPS) / 10_000;
        assertEq(router.swapCalls(), 1);
        assertEq(router.lastAmountOut(), expectedOut, "desiredOut changed");
        assertEq(router.lastAmountInMaximum(), 249_318_890_624_999_999, "amountInMax changed");
        assertLe(router.lastAmountInMaximum(), spend, "amountInMax above spend");
        assertEq(wbnb.allowance(address(engine), address(router)), 0, "approval not reset");

        uint256 twapIn = _quoteAtTick(baseTick, expectedOut, address(token), address(wbnb));
        uint256 expectedMax = twapIn + (twapIn * SLIPPAGE_BPS + 10_000 - 1) / 10_000;
        if (expectedMax > spend) expectedMax = spend;
        assertEq(router.lastAmountInMaximum(), expectedMax, "amountInMax != TWAP cost + ceil(1.5%)");
    }

    function test_RevertsOutputMismatchOnUnderAndOverDelivery() public {
        _fundReservoir(1 ether);
        _setTwap(baseTick);
        _warpEpoch(1, 600);

        int256[3] memory deltas = [int256(-1), int256(1), int256(-1e18)];
        for (uint256 i; i < deltas.length; i++) {
            router.setOutputDelta(deltas[i]);
            vm.expectRevert(BurnEngine.OutputMismatch.selector);
            engine.settleEpoch();
            assertEq(engine.lastFinalizedEpoch(), 0, "state leaked on OutputMismatch");
            assertFalse(engine.lastTwapSet(), "TWAP baseline leaked on OutputMismatch");
            assertEq(founderPool.calls(), 0, "FounderPool notified on OutputMismatch");
            assertEq(router.swapCalls(), 0, "swap state leaked on OutputMismatch");
            assertEq(wbnb.allowance(address(engine), address(router)), 0, "approval leaked");
        }

        router.setOutputDelta(0);
        engine.settleEpoch();
        assertEq(router.swapCalls(), 1);
        assertEq(engine.lastFinalizedEpoch(), 1);
        assertEq(founderPool.calls(), 1);
    }

    function test_RevertsSpentTooMuchWhenTokenSiphonsExtra() public {
        // Non-standard WBNB that burns an extra 0.05 WBNB from the engine during the router pull.
        SiphoningWETH sip = new SiphoningWETH();
        bool sipIsToken0 = address(token) < address(sip);
        int24 sipBaseTick = sipIsToken0 ? int24(-138155) : int24(138155);
        MockPool sipPool = new MockPool();
        MockSwapRouter sipRouter = new MockSwapRouter(address(sip), address(token));
        MockFounderPool sipFounderPool = new MockFounderPool();
        BurnEngine sipEngine = new BurnEngine(
            address(token),
            address(sip),
            address(sipPool),
            address(sipRouter),
            address(sipFounderPool),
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
        uint256 initialSupply = token.totalSupply();
        token.transfer(address(sipRouter), 50_000_000e18);
        sip.deposit{value: 6 ether}();
        sip.transfer(address(sipRouter), 5 ether);
        sip.transfer(address(sipEngine), 1 ether);
        sipPool.setMeanTick(sipBaseTick, uint32(TWAP_WINDOW));
        sipRouter.setPriceWad(_priceWadFor(sipIsToken0, sipBaseTick));

        // Normal router input is ~0.2456 WBNB; amountInMax is ~0.2493 WBNB. Siphoning 0.05 WBNB makes
        // the engine's balance drop ~0.2956 WBNB, which exceeds both amountInMax and spend (0.25).
        sip.setExtraSiphon(0.05 ether);
        vm.warp(START + EPOCH + 600);

        vm.expectRevert(BurnEngine.SpentTooMuch.selector);
        sipEngine.settleEpoch();
        assertEq(sipEngine.lastFinalizedEpoch(), 0, "state leaked on SpentTooMuch");
        assertFalse(sipEngine.lastTwapSet(), "TWAP baseline leaked on SpentTooMuch");
        assertEq(sipFounderPool.calls(), 0, "FounderPool notified on SpentTooMuch");
        assertEq(token.totalSupply(), initialSupply, "TSEA burned on SpentTooMuch");
        assertEq(sip.balanceOf(address(sipEngine)), 1 ether, "reservoir changed on SpentTooMuch");
        assertEq(sip.balanceOf(address(sipRouter)), 5 ether, "router balance changed on SpentTooMuch");

        // Without the siphon the same epoch settles normally.
        sip.setExtraSiphon(0);
        sipEngine.settleEpoch();
        assertEq(sipEngine.lastFinalizedEpoch(), 1);
        assertTrue(sipEngine.lastTwapSet());
        assertEq(sipFounderPool.calls(), 1);
        assertLt(token.totalSupply(), initialSupply);
    }
}
