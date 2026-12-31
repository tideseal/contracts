// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {TSEA} from "../src/TSEA.sol";
import {BurnEngine} from "../src/BurnEngine.sol";
import {TickMath} from "../src/libraries/TickMath.sol";
import {MockWETH} from "./mocks/MockWETH.sol";
import {MockPool} from "./mocks/MockPool.sol";
import {MockSwapRouter} from "./mocks/MockSwapRouter.sol";
import {MockFounderPool} from "./mocks/MockFounderPool.sol";

/// @notice BurnEngine in both PancakeSwap token orientations: TSEA = token0 (WBNB = token1) and
///         WBNB = token0 (TSEA = token1). The fixtures deploy real TSEA/MockWETH pairs until each
///         address ordering is found, so the engine's `tokenIsToken0` flag is exercised both ways.
contract BurnEngineOrientationTest is Test {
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
    int24 internal constant PRICE_TICK = 138155; // 1 TSEA = 1e-6 WBNB-ish (strike 1,000,701,532,875 wei)

    struct Fixture {
        TSEA token;
        MockWETH wbnb;
        MockPool pool;
        MockSwapRouter router;
        MockFounderPool founderPool;
        BurnEngine engine;
        bool isToken0;
        int24 baseTick;
    }

    function setUp() public {
        vm.deal(address(this), 100 ether);
    }

    function _deployPair(bool wantToken0) internal returns (TSEA token, MockWETH wbnb) {
        for (uint256 i; i < 64; i++) {
            TSEA t = new TSEA();
            MockWETH w = new MockWETH();
            if ((address(t) < address(w)) == wantToken0) return (t, w);
        }
        revert("ORDER_NOT_FOUND");
    }

    function _priceWadFor(bool tokenIsToken0, int24 tick) internal pure returns (uint256) {
        uint160 s = TickMath.getSqrtRatioAtTick(tick);
        uint256 sq = uint256(s) * uint256(s);
        if (tokenIsToken0) return Math.mulDiv(sq, 1e18, uint256(1) << 192);
        return Math.mulDiv(1e18, uint256(1) << 192, sq);
    }

    function _build(bool wantToken0) internal returns (Fixture memory f) {
        vm.warp(START);
        (TSEA token, MockWETH wbnb) = _deployPair(wantToken0);
        MockPool pool = new MockPool();
        MockSwapRouter router = new MockSwapRouter(address(wbnb), address(token));
        MockFounderPool founderPool = new MockFounderPool();
        // Active spec v1.5 range: token0 -160350..-38250, token1 38250..160350.
        int24 tickLower = wantToken0 ? int24(-160350) : int24(38250);
        int24 tickUpper = wantToken0 ? int24(-38250) : int24(160350);
        BurnEngine engine = new BurnEngine(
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
            tickLower,
            tickUpper
        );

        int24 baseTick = wantToken0 ? -PRICE_TICK : PRICE_TICK;
        f = Fixture({
            token: token,
            wbnb: wbnb,
            pool: pool,
            router: router,
            founderPool: founderPool,
            engine: engine,
            isToken0: wantToken0,
            baseTick: baseTick
        });

        token.transfer(address(router), 50_000_000e18);
        wbnb.deposit{value: 6 ether}();
        wbnb.transfer(address(engine), 1 ether);
        wbnb.transfer(address(router), 5 ether);
        pool.setMeanTick(baseTick, uint32(TWAP_WINDOW));
        router.setPriceWad(_priceWadFor(wantToken0, baseTick));
    }

    /// @notice Same TWAP price yields the exact same effectiveIn quote, amountInMax, bought TSEA,
    ///         burn, and normalized TSEA tick in both token orientations.
    function test_BothOrientations_ExactBuyAndNormalizedBaseline() public {
        Fixture memory f0 = _build(true);
        Fixture memory f1 = _build(false);
        assertTrue(f0.engine.tokenIsToken0(), "fixture0 must have TSEA = token0");
        assertFalse(f1.engine.tokenIsToken0(), "fixture1 must have TSEA = token1");

        uint256 expectedOut = 245_462_175_214_463_311_682_501;
        uint256 expectedMaxIn = 249_318_890_624_999_999;
        vm.warp(START + EPOCH + 600);

        uint256 s0 = f0.token.totalSupply();
        f0.engine.settleEpoch();
        assertEq(f0.founderPool.lastBurned(), expectedOut, "token0 bought");
        assertEq(s0 - f0.token.totalSupply(), expectedOut, "token0 burned");
        assertEq(f0.engine.lastTseaTick(), int256(int24(-PRICE_TICK)), "token0 normalized tseaTick");
        assertEq(f0.router.lastAmountOut(), expectedOut, "token0 amountOut");
        assertEq(f0.router.lastAmountInMaximum(), expectedMaxIn, "token0 amountInMax");
        assertEq(f0.engine.lastFinalizedEpoch(), 1);

        uint256 s1 = f1.token.totalSupply();
        f1.engine.settleEpoch();
        assertEq(f1.founderPool.lastBurned(), expectedOut, "token1 bought");
        assertEq(s1 - f1.token.totalSupply(), expectedOut, "token1 burned");
        assertEq(f1.engine.lastTseaTick(), int256(int24(-PRICE_TICK)), "token1 normalized tseaTick");
        assertEq(f1.router.lastAmountOut(), expectedOut, "token1 amountOut");
        assertEq(f1.router.lastAmountInMaximum(), expectedMaxIn, "token1 amountInMax");
        assertEq(f1.engine.lastFinalizedEpoch(), 1);
    }

    /// @notice Zero-input boundary walk pushes the raw TWAP to MIN/MAX; settlement must clamp to the
    ///         LP range, buy at the boundary price, and restore a healthy normalized baseline.
    function test_BothOrientations_ExtremeTwapClampedToRangeAndSettles() public {
        for (uint256 i; i < 2; i++) {
            bool wantToken0 = i == 0;
            Fixture memory f = _build(wantToken0);
            int24 boundary = wantToken0 ? int24(-160350) : int24(160350);
            int24 extreme = wantToken0 ? int24(-887272) : int24(887272);

            f.pool.setMeanTick(extreme, uint32(TWAP_WINDOW));
            f.router.setPriceWad(_priceWadFor(wantToken0, boundary));

            vm.warp(START + EPOCH + 600);
            f.engine.settleEpoch();

            assertGt(f.founderPool.lastBurned(), 0, "clamped settlement bought TSEA");
            assertEq(f.engine.lastFinalizedEpoch(), 1, "epoch settled");
            assertEq(f.engine.lastTseaTick(), int256(int24(-160350)), "baseline uses clamped launch boundary tick");
        }
    }

    /// @notice Opposite-edge clamp: raw TWAP above tickUpper (token0) or below tickLower (token1)
    ///         clamps to the far LP boundary (not the launch boundary) and settles at that price.
    function test_BothOrientations_ClampOppositeEdges() public {
        for (uint256 i; i < 2; i++) {
            bool wantToken0 = i == 0;
            Fixture memory f = _build(wantToken0);
            int24 farEdge = wantToken0 ? int24(-38250) : int24(38250);
            int24 raw = wantToken0 ? int24(887272) : int24(-887272);

            f.pool.setMeanTick(raw, uint32(TWAP_WINDOW));
            f.router.setPriceWad(_priceWadFor(wantToken0, farEdge));

            vm.warp(START + EPOCH + 600);
            f.engine.settleEpoch();

            assertGt(f.founderPool.lastBurned(), 0, "opposite-edge clamp settles");
            assertEq(f.engine.lastTseaTick(), int256(int24(-38250)), "baseline uses far clamped edge");
        }
    }

    function _assertBreakerAndFall(bool tokenIsToken0) internal {
        Fixture memory f = _build(tokenIsToken0);

        // Epoch 1: first buy establishes the normalized baseline.
        vm.warp(START + EPOCH + 600);
        f.engine.settleEpoch();
        assertEq(f.engine.lastFinalizedEpoch(), 1, "epoch1 buy");
        int256 baseline1 = f.engine.lastTseaTick();
        assertEq(baseline1, int256(int24(-PRICE_TICK)), "baseline1 normalized");
        uint256 reservoir1 = f.wbnb.balanceOf(address(f.engine));
        uint256 calls1 = f.founderPool.calls();
        uint256 supply1 = f.token.totalSupply();

        // Epoch 2: TSEA TWAP rises 488 ticks (> 487 breaker). The pool tick moves up when TSEA is
        // token0 and down when TSEA is token1; both normalize to tseaTick +488.
        int24 riseTick = tokenIsToken0 ? int24(int256(f.baseTick) + 488) : int24(int256(f.baseTick) - 488);
        f.pool.setMeanTick(riseTick, uint32(TWAP_WINDOW));
        f.router.setPriceWad(_priceWadFor(tokenIsToken0, riseTick));
        vm.warp(START + 2 * EPOCH + 600);
        f.engine.settleEpoch();
        assertEq(f.engine.lastFinalizedEpoch(), 2, "epoch2 skipped");
        assertEq(f.engine.lastTseaTick(), baseline1 + 488, "baseline moved up 488");
        assertEq(f.wbnb.balanceOf(address(f.engine)), reservoir1, "reservoir untouched on skip");
        assertEq(f.founderPool.calls(), calls1, "no buy on skip");
        assertEq(f.token.totalSupply(), supply1, "no burn on skip");

        // Epoch 3: same TWAP -> rise is zero, buyback resumes.
        vm.warp(START + 3 * EPOCH + 600);
        f.engine.settleEpoch();
        assertEq(f.engine.lastFinalizedEpoch(), 3, "epoch3 buy");
        assertEq(f.founderPool.calls(), calls1 + 1, "buy after skip");
        assertEq(f.engine.lastTseaTick(), baseline1 + 488, "baseline unchanged on equal price");
        uint256 calls3 = f.founderPool.calls();
        int256 baseline3 = f.engine.lastTseaTick();

        // Epoch 4: TSEA TWAP falls 488 ticks -> breaker is rise-only, so the buyback still executes.
        int24 fallTick = tokenIsToken0 ? int24(int256(f.baseTick) - 488) : int24(int256(f.baseTick) + 488);
        f.pool.setMeanTick(fallTick, uint32(TWAP_WINDOW));
        f.router.setPriceWad(_priceWadFor(tokenIsToken0, fallTick));
        vm.warp(START + 4 * EPOCH + 600);
        f.engine.settleEpoch();
        assertEq(f.engine.lastFinalizedEpoch(), 4, "epoch4 buys on price fall");
        assertEq(f.founderPool.calls(), calls3 + 1, "price fall does not skip");
        assertEq(f.engine.lastTseaTick(), int256(int24(-138643)), "baseline drops to new lower tseaTick");
        assertLt(f.engine.lastTseaTick(), baseline3, "tseaTick fell");
    }

    function test_BothOrientations_CircuitBreakerSkipsRiseButBuysFall() public {
        _assertBreakerAndFall(true);
        _assertBreakerAndFall(false);
    }
}
