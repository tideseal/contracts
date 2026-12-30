// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {TSEA} from "../src/TSEA.sol";
import {FeeVault} from "../src/FeeVault.sol";
import {MockWETH} from "./mocks/MockWETH.sol";
import {MockFeeRouter} from "./mocks/MockFeeRouter.sol";
import {MockNPM} from "./mocks/MockNPM.sol";

contract FeeVaultTest is Test {
    TSEA internal token;
    MockWETH internal wbnb;
    MockNPM internal npm;
    MockFeeRouter internal router;
    FeeVault internal vault;

    address internal alice;
    uint256 internal constant TOKEN_ID = 7;

    function setUp() public {
        alice = makeAddr("alice");
        token = new TSEA();
        wbnb = new MockWETH();
        npm = new MockNPM();
        router = new MockFeeRouter();

        // AUTO_OWNER makes MockNPM.ownerOf() return msg.sender, so the constructor ownership check passes.
        npm.setPosition(TOKEN_ID, npm.AUTO_OWNER(), address(token), address(wbnb), 2500);
        vault = new FeeVault(address(npm), address(router), address(token), address(wbnb), TOKEN_ID);
        router.setVault(vault);

        token.transfer(address(npm), 10_000e18);
        wbnb.deposit{value: 5 ether}();
        wbnb.transfer(address(npm), 5 ether);
    }

    function test_ConstructorStoresConfig() public view {
        assertEq(address(vault.NPM()), address(npm));
        assertEq(address(vault.feeRouter()), address(router));
        assertEq(vault.tokenId(), TOKEN_ID);
        assertEq(vault.token0(), address(token));
        assertEq(vault.token1(), address(wbnb));
        assertEq(vault.POOL_FEE(), 2500);
    }

    function test_ConstructorRevertsWhenNotPositionOwner() public {
        npm.setPosition(8, alice, address(token), address(wbnb), 2500);
        vm.expectRevert(FeeVault.NotPositionOwner.selector);
        new FeeVault(address(npm), address(router), address(token), address(wbnb), 8);
    }

    function test_ConstructorRevertsOnWrongFeeTier() public {
        npm.setPosition(9, npm.AUTO_OWNER(), address(token), address(wbnb), 500);
        vm.expectRevert(FeeVault.WrongPosition.selector);
        new FeeVault(address(npm), address(router), address(token), address(wbnb), 9);
    }

    function test_ConstructorRevertsOnWrongPair() public {
        npm.setPosition(10, npm.AUTO_OWNER(), address(token), alice, 2500);
        vm.expectRevert(FeeVault.WrongPosition.selector);
        new FeeVault(address(npm), address(router), address(token), address(wbnb), 10);
    }

    function test_ConstructorRevertsOnZeroAddress() public {
        vm.expectRevert(FeeVault.ZeroAddress.selector);
        new FeeVault(address(0), address(router), address(token), address(wbnb), TOKEN_ID);
    }

    function test_CollectRoutesOwedFeesToRouter() public {
        npm.setOwed(TOKEN_ID, 123e18, 1.5 ether);

        vm.prank(alice);
        vault.collect();

        assertEq(npm.collectCalls(), 1);
        assertEq(npm.lastAmount0Max(), type(uint128).max);
        assertEq(npm.lastAmount1Max(), type(uint128).max);
        assertEq(router.routeCalls(), 1);
        assertEq(token.balanceOf(address(router)), 123e18);
        assertEq(wbnb.balanceOf(address(router)), 1.5 ether);
        assertEq(npm.owed0(TOKEN_ID), 0);
        assertEq(npm.owed1(TOKEN_ID), 0);
    }

    function test_CollectTwiceIsSafe() public {
        npm.setOwed(TOKEN_ID, 10e18, 0.25 ether);

        vault.collect();
        vault.collect();

        assertEq(router.routeCalls(), 2);
        assertEq(token.balanceOf(address(router)), 10e18);
    }

    function test_CollectRevertsOnReentrancy() public {
        npm.setOwed(TOKEN_ID, 1e18, 0.1 ether);
        router.setReenter(true);

        vm.expectRevert(FeeVault.Reentrancy.selector);
        vault.collect();
    }

    function test_NoAdminOrLiquiditySelectors() public {
        string[8] memory forbidden = [
            "owner()",
            "transferOwnership(address)",
            "approve(address,uint256)",
            "transferFrom(address,address,uint256)",
            "decreaseLiquidity(uint256)",
            "increaseLiquidity(uint256)",
            "sweep(address)",
            "withdraw(address)"
        ];

        for (uint256 i = 0; i < forbidden.length; i++) {
            (bool ok,) = address(vault).call(abi.encodeWithSignature(forbidden[i], alice, alice, 0));
            assertFalse(ok, forbidden[i]);
        }
    }

    function testFuzz_CollectRoutesExactAmounts(uint128 amount0, uint128 amount1) public {
        amount0 = uint128(bound(amount0, 0, 10_000e18));
        amount1 = uint128(bound(amount1, 0, 5 ether));
        npm.setOwed(TOKEN_ID, amount0, amount1);

        vault.collect();

        assertEq(token.balanceOf(address(router)), amount0);
        assertEq(wbnb.balanceOf(address(router)), amount1);
        assertEq(router.routeCalls(), 1);
    }
}
