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

    function test_CollectReentrancyFromNpmCallbackBlocked() public {
        npm.setOwed(TOKEN_ID, 1e18, 0.1 ether);
        npm.setCollectCallback(address(vault), abi.encodeCall(FeeVault.collect, ()));

        vault.collect();

        assertTrue(npm.callbackAttempted(), "callback not attempted");
        assertFalse(npm.callbackSucceeded(), "reentrant collect succeeded");
        assertEq(bytes32(npm.callbackRevertSelector()), bytes32(FeeVault.Reentrancy.selector));
        assertEq(npm.collectCalls(), 1, "reentrant call reached NPM.collect");
        assertEq(router.routeCalls(), 1, "outer route must run once");
        assertEq(token.balanceOf(address(router)), 1e18);
        assertEq(wbnb.balanceOf(address(router)), 0.1 ether);
        assertEq(vault.tokenId(), TOKEN_ID);

        // Lock is released after the outer call: a later collect works normally.
        npm.setOwed(TOKEN_ID, 2e18, 0.2 ether);
        vault.collect();
        assertEq(router.routeCalls(), 2);
        assertEq(token.balanceOf(address(router)), 3e18);
        assertEq(wbnb.balanceOf(address(router)), 0.3 ether);
    }

    function test_JunkNftDirectlySentToVaultIsIgnored() public {
        uint256 junkId = 8;
        // Same pair and fee tier as the real position, with fees owed: tempting but not the bound tokenId.
        npm.setPosition(junkId, address(vault), address(token), address(wbnb), 2500);
        npm.setOwed(junkId, 50e18, 0.5 ether);
        npm.setOwed(TOKEN_ID, 7e18, 0.07 ether);

        vm.prank(alice);
        vault.collect();

        assertEq(npm.lastTokenId(), TOKEN_ID, "vault collected a different tokenId");
        assertEq(npm.lastRecipient(), address(router), "collect recipient must be FeeRouter");
        assertEq(npm.collectCalls(), 1);
        assertEq(vault.tokenId(), TOKEN_ID, "immutable tokenId changed");
        assertEq(npm.ownerOf(junkId), address(vault), "junk NFT must remain stuck in the vault");
        assertEq(npm.owed0(junkId), 50e18, "junk position fees must be untouched");
        assertEq(npm.owed1(junkId), 0.5 ether, "junk position fees must be untouched");
        assertEq(npm.owed0(TOKEN_ID), 0);
        assertEq(npm.owed1(TOKEN_ID), 0);
        assertEq(token.balanceOf(address(router)), 7e18);
        assertEq(wbnb.balanceOf(address(router)), 0.07 ether);
    }

    function test_JunkNftAtPredictedVaultAddressDoesNotSquatBinding() public {
        // Fresh fixture so the FeeVault CREATE address can be predicted before deployment.
        TSEA t2 = new TSEA();
        MockWETH w2 = new MockWETH();
        MockNPM n2 = new MockNPM();
        MockFeeRouter r2 = new MockFeeRouter();

        FeeVaultDeployer vd = new FeeVaultDeployer();
        address predictedVault = vm.computeCreateAddress(address(vd), 1);
        uint256 junkId = 99;
        uint256 realId = 42;

        // An attacker sends a junk position (same pair + fee, with fees owed) to the predicted FeeVault
        // address before FeeVault exists. The real LP position is owned by the future vault.
        n2.setPosition(junkId, predictedVault, address(t2), address(w2), 2500);
        n2.setOwed(junkId, 12e18, 0.12 ether);
        n2.setPosition(realId, n2.AUTO_OWNER(), address(t2), address(w2), 2500);
        n2.setOwed(realId, 3e18, 0.03 ether);
        t2.transfer(address(n2), 15e18);
        w2.deposit{value: 0.15 ether}();
        w2.transfer(address(n2), 0.15 ether);

        FeeVault v2 = vd.deploy(address(n2), address(r2), address(t2), address(w2), realId);
        assertEq(address(v2), predictedVault, "predicted vault address mismatch");
        r2.setVault(v2);
        assertEq(v2.tokenId(), realId, "squatted junk must not become tokenId");
        assertEq(n2.ownerOf(junkId), predictedVault, "junk NFT remains at the vault");

        v2.collect();

        assertEq(n2.lastTokenId(), realId, "vault must collect only its bound tokenId");
        assertEq(n2.lastRecipient(), address(r2), "collect recipient must be FeeRouter");
        assertEq(n2.owed0(junkId), 12e18, "squatted junk fees must be untouched");
        assertEq(n2.owed1(junkId), 0.12 ether, "squatted junk fees must be untouched");
        assertEq(n2.owed0(realId), 0);
        assertEq(n2.owed1(realId), 0);
        assertEq(t2.balanceOf(address(r2)), 3e18);
        assertEq(w2.balanceOf(address(r2)), 0.03 ether);
    }

    function test_JunkNftCannotBeApprovedTransferredOrSwept() public {
        uint256 junkId = 8;
        npm.setPosition(junkId, address(vault), address(token), address(wbnb), 2500);

        string[9] memory forbidden = [
            "approve(address,uint256)",
            "setApprovalForAll(address,bool)",
            "transferFrom(address,address,uint256)",
            "safeTransferFrom(address,address,uint256)",
            "safeTransferFrom(address,address,uint256,bytes)",
            "decreaseLiquidity(uint256)",
            "increaseLiquidity(uint256)",
            "sweep(address)",
            "rescue(address)"
        ];
        for (uint256 i = 0; i < forbidden.length; i++) {
            (bool ok,) = address(vault).call(abi.encodeWithSignature(forbidden[i], alice, alice, junkId));
            assertFalse(ok, forbidden[i]);
        }

        // No selector, no fallback, no admin: the junk NFT cannot leave the vault and binding is unchanged.
        assertEq(npm.ownerOf(junkId), address(vault));
        assertEq(vault.tokenId(), TOKEN_ID);
        assertEq(address(vault.NPM()), address(npm));
    }
}

/// @dev Helper so the vault CREATE address is deterministic (nonce 1 of this contract).
contract FeeVaultDeployer {
    function deploy(address npm_, address router_, address tsea_, address wbnb_, uint256 tokenId_)
        external
        returns (FeeVault v)
    {
        v = new FeeVault(npm_, router_, tsea_, wbnb_, tokenId_);
    }
}
