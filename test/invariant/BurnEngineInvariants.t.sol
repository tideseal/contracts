// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {TSEA} from "../../src/TSEA.sol";
import {BurnEngine} from "../../src/BurnEngine.sol";
import {TickMath} from "../../src/libraries/TickMath.sol";
import {MockWETH} from "../mocks/MockWETH.sol";
import {MockPool} from "../mocks/MockPool.sol";
import {MockSwapRouter} from "../mocks/MockSwapRouter.sol";
import {MockFounderPool} from "../mocks/MockFounderPool.sol";

/// @dev Stateful handler driving BurnEngine through random funding, TWAP changes, time warps,
///      oracle/FounderPool faults, and settlement attempts. Reverts inside settleEpoch are caught
///      (expected fail-closed paths) and counted as successful no-ops by Foundry.
contract BurnEngineHandler is Test {
    TSEA public immutable token;
    MockWETH public immutable wbnb;
    MockPool public immutable pool;
    MockSwapRouter public immutable router;
    MockFounderPool public immutable founderPool;
    BurnEngine public immutable engine;
    bool public immutable tokenIsToken0;

    uint256 public ghostFunded;
    uint256 public ghostRouterBaseline;
    uint256 public ghostBurned;
    uint256 public ghostMaxFinalized;
    uint256 public ghostSettleOk;

    constructor(
        TSEA token_,
        MockWETH wbnb_,
        MockPool pool_,
        MockSwapRouter router_,
        MockFounderPool founderPool_,
        BurnEngine engine_,
        bool tokenIsToken0_
    ) {
        token = token_;
        wbnb = wbnb_;
        pool = pool_;
        router = router_;
        founderPool = founderPool_;
        engine = engine_;
        tokenIsToken0 = tokenIsToken0_;
        ghostRouterBaseline = wbnb_.balanceOf(address(router_));
    }

    receive() external payable {}

    function fund(uint96 amountSeed) external {
        uint256 amt = bound(uint256(amountSeed), 0, 2 ether);
        if (amt > address(this).balance) amt = address(this).balance;
        if (amt == 0) return;
        wbnb.deposit{value: amt}();
        wbnb.transfer(address(engine), amt);
        ghostFunded += amt;
    }

    function _priceWad(int24 tick) internal view returns (uint256) {
        uint160 s = TickMath.getSqrtRatioAtTick(tick);
        uint256 sq = uint256(s) * uint256(s);
        if (tokenIsToken0) {
            return Math.mulDiv(sq, 1e18, uint256(1) << 192);
        }
        return Math.mulDiv(1e18, uint256(1) << 192, sq);
    }

    function setTwap(int24 tickSeed) external {
        int24 t = int24(bound(int256(tickSeed), -200_000, 200_000));
        pool.setMeanTick(t, 3600);
        router.setPriceWad(_priceWad(t));
    }

    function toggleObserveRevert() external {
        pool.setRevertObserve(!pool.revertObserve());
    }

    function toggleFounderRevert() external {
        founderPool.setRevert(!founderPool.revertCall());
    }

    function warp(uint32 secondsSeed) external {
        vm.warp(block.timestamp + bound(uint256(secondsSeed), 0, 8 days));
    }

    function settle() external {
        uint256 supplyBefore = token.totalSupply();
        try engine.settleEpoch() {
            ghostBurned += supplyBefore - token.totalSupply();
            ghostMaxFinalized = engine.lastFinalizedEpoch();
            ghostSettleOk += 1;
        } catch {}
    }
}

contract BurnEngineInvariantTest is Test {
    TSEA internal token;
    MockWETH internal wbnb;
    MockPool internal pool;
    MockSwapRouter internal router;
    MockFounderPool internal founderPool;
    BurnEngine internal engine;
    BurnEngineHandler internal handler;

    uint256 internal constant START = 1_000_000;
    uint256 internal constant EPOCH = 7 days;
    uint256 internal initialSupply;
    bool internal tokenIsToken0;

    function setUp() public {
        vm.warp(START);
        vm.deal(address(this), 100 ether);

        token = new TSEA();
        wbnb = new MockWETH();
        pool = new MockPool();
        router = new MockSwapRouter(address(wbnb), address(token));
        founderPool = new MockFounderPool();
        tokenIsToken0 = address(token) < address(wbnb);

        engine = new BurnEngine(
            address(token),
            address(wbnb),
            address(pool),
            address(router),
            address(founderPool),
            START,
            EPOCH,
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
        );

        token.transfer(address(router), 50_000_000e18);
        wbnb.deposit{value: 5 ether}();
        wbnb.transfer(address(router), 5 ether);

        handler = new BurnEngineHandler(token, wbnb, pool, router, founderPool, engine, tokenIsToken0);
        vm.deal(address(handler), 1000 ether);
        initialSupply = token.totalSupply();
        targetContract(address(handler));
    }

    function invariant_SupplyOnlyDecreasesAndEngineHoldsNoTsea() public view {
        assertEq(token.totalSupply(), initialSupply - handler.ghostBurned(), "supply mismatch");
        assertEq(token.balanceOf(address(engine)), 0, "engine holds unburned TSEA");
    }

    function invariant_WbnbConservation() public view {
        uint256 routerDelta = wbnb.balanceOf(address(router)) - handler.ghostRouterBaseline();
        assertEq(
            wbnb.balanceOf(address(engine)) + routerDelta,
            handler.ghostFunded(),
            "WBNB not conserved between engine and router"
        );
    }

    function invariant_EpochFinalityMonotonic() public view {
        uint256 last = engine.lastFinalizedEpoch();
        assertGe(last, handler.ghostMaxFinalized(), "lastFinalizedEpoch decreased");
        uint256 k = block.timestamp >= START + EPOCH ? (block.timestamp - START) / EPOCH : 0;
        assertLe(last, k, "finalized future epoch");
    }
}
