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
            DEADLINE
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
        uint160 s = TickMath.getSqrtRatioAtTick(tick);
        uint256 sq = uint256(s) * uint256(s);
        if (tokenIsToken0) {
            return Math.mulDiv(sq, 1e18, uint256(1) << 192);
        }
        return Math.mulDiv(1e18, uint256(1) << 192, sq);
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
            DEADLINE
        );
    }
}
