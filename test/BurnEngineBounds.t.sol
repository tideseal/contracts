// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {TSEA} from "../src/TSEA.sol";
import {BurnEngine} from "../src/BurnEngine.sol";
import {MockWETH} from "./mocks/MockWETH.sol";
import {MockPool} from "./mocks/MockPool.sol";
import {MockSwapRouter} from "./mocks/MockSwapRouter.sol";
import {MockFounderPool} from "./mocks/MockFounderPool.sol";

/// @notice Constructor bounds added in the deep-audit hardening (ce9973a): twapWindow/maxSettleDelay
///         uint32 domain, maxSlippageBps < BPS, and LP tick bounds.
contract BurnEngineBoundsTest is Test {
    TSEA internal token;
    MockWETH internal wbnb;
    MockPool internal pool;
    MockSwapRouter internal router;
    MockFounderPool internal founderPool;

    uint256 internal constant START = 1_000_000;

    function setUp() public {
        token = new TSEA();
        wbnb = new MockWETH();
        pool = new MockPool();
        router = new MockSwapRouter(address(wbnb), address(token));
        founderPool = new MockFounderPool();
    }

    function _deploy(
        uint256 twapWindow,
        uint256 maxSettleDelay,
        uint256 maxSlippageBps,
        int24 tickLower,
        int24 tickUpper
    ) internal returns (BurnEngine) {
        return new BurnEngine(
            address(token),
            address(wbnb),
            address(pool),
            address(router),
            address(founderPool),
            START,
            7 days,
            twapWindow,
            maxSettleDelay,
            0.05 ether,
            2500,
            2 ether,
            5_000_000e18,
            maxSlippageBps,
            487,
            300,
            tickLower,
            tickUpper
        );
    }

    function test_ValidBoundsDeploy() public {
        BurnEngine e = _deploy(3600, 1800, 150, int24(-160350), int24(-38250));
        assertEq(e.tickLower(), int24(-160350));
        assertEq(e.tickUpper(), int24(-38250));
        assertEq(e.maxSlippageBps(), 150);
    }

    function test_ConstructorRejectsSlippageAtOrAboveBps() public {
        vm.expectRevert(BurnEngine.BadParams.selector);
        _deploy(3600, 1800, 10_000, int24(-160350), int24(-38250));
    }

    function test_ConstructorRejectsTwapWindowAboveUint32() public {
        vm.expectRevert(BurnEngine.BadParams.selector);
        _deploy(uint256(type(uint32).max) + 1, 1800, 150, int24(-160350), int24(-38250));
    }

    function test_ConstructorRejectsWindowPlusDelayAboveUint32() public {
        uint256 window = uint256(type(uint32).max) - 100;
        vm.expectRevert(BurnEngine.BadParams.selector);
        _deploy(window, 1800, 150, int24(-160350), int24(-38250));
    }

    function test_ConstructorRejectsBadTickRange() public {
        vm.expectRevert(BurnEngine.BadParams.selector);
        _deploy(3600, 1800, 150, int24(-38250), int24(-38250));

        vm.expectRevert(BurnEngine.BadParams.selector);
        _deploy(3600, 1800, 150, int24(-887273), int24(-38250));

        vm.expectRevert(BurnEngine.BadParams.selector);
        _deploy(3600, 1800, 150, int24(-160350), int24(887273));
    }
}
