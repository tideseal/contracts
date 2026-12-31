// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {TSEA} from "../src/TSEA.sol";
import {BurnEngine} from "../src/BurnEngine.sol";
import {MockWETH} from "./mocks/MockWETH.sol";
import {MockPool} from "./mocks/MockPool.sol";
import {MockSwapRouter} from "./mocks/MockSwapRouter.sol";
import {MockFounderPool} from "./mocks/MockFounderPool.sol";

/// @dev Exposes the internal quote helper so both OracleLibrary ratio branches can be tested directly.
contract QuoteHarness is BurnEngine {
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

contract QuoteMathTest is Test {
    QuoteHarness internal harness;

    function setUp() public {
        TSEA token = new TSEA();
        MockWETH wbnb = new MockWETH();
        MockPool pool = new MockPool();
        MockSwapRouter router = new MockSwapRouter(address(wbnb), address(token));
        MockFounderPool founderPool = new MockFounderPool();
        harness = new QuoteHarness(address(token), address(wbnb), address(pool), address(router), address(founderPool));
    }

    function test_QuoteAtTickHighRatioBranchDoesNotOverflow() public view {
        address low = address(0x100);
        address high = address(0x200);

        uint256 q443636 = harness.quote(443636, 1e18, low, high);
        uint256 q443637 = harness.quote(443637, 1e18, low, high);
        uint256 qMax = harness.quote(887272, 1e18, low, high);
        assertGt(q443637, q443636, "high-ratio branch must stay monotonic");
        assertGt(qMax, q443637, "max tick quote");

        // Inverse direction uses the 1e128 denominator branch.
        uint256 inv443637 = harness.quote(443637, 1e18, high, low);
        uint256 invMax = harness.quote(887272, 1e18, high, low);
        assertLe(inv443637, 1e18, "inverse quote <= 1e18");
        assertLe(invMax, 1e18, "inverse max quote <= 1e18");
    }

    function test_QuoteAtTickBoundaryTicksBothDirections() public view {
        address low = address(0x100);
        address high = address(0x200);
        int24[4] memory ticks = [int24(-887272), int24(0), int24(443636), int24(887272)];
        for (uint256 i; i < ticks.length; i++) {
            harness.quote(ticks[i], 1e18, low, high);
            harness.quote(ticks[i], 1e18, high, low);
        }
    }
}
