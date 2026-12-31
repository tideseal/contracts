// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {TSEA} from "../src/TSEA.sol";
import {FeeRouter} from "../src/FeeRouter.sol";
import {MockWETH} from "./mocks/MockWETH.sol";
import {CallbackERC20} from "./mocks/CallbackERC20.sol";

contract FeeRouterTest is Test {
    TSEA internal token;
    MockWETH internal wbnb;
    FeeRouter internal router;

    address internal ops;
    address internal bounty;
    address internal community;

    function setUp() public {
        ops = makeAddr("ops");
        bounty = makeAddr("bounty");
        community = makeAddr("community");

        token = new TSEA();
        wbnb = new MockWETH();
        router = new FeeRouter(address(token), address(wbnb), address(this), ops, bounty, community);

        token.transfer(address(router), 1_000e18);
        wbnb.deposit{value: 10 ether}();
        wbnb.transfer(address(router), 10 ether);
    }

    function test_RouteBurnsTseaAndSplitsWbnb() public {
        uint256 supplyBefore = token.totalSupply();
        uint256 wbnbIn = wbnb.balanceOf(address(router));

        vm.prank(makeAddr("anyone"));
        router.route();

        assertEq(token.totalSupply(), supplyBefore - 1_000e18);
        assertEq(token.balanceOf(address(router)), 0);

        uint256 opsExp = (wbnbIn * 500) / 10_000;
        uint256 bountyExp = (wbnbIn * 300) / 10_000;
        uint256 communityExp = (wbnbIn * 200) / 10_000;
        uint256 engineExp = wbnbIn - opsExp - bountyExp - communityExp;

        assertEq(wbnb.balanceOf(ops), opsExp);
        assertEq(wbnb.balanceOf(bounty), bountyExp);
        assertEq(wbnb.balanceOf(community), communityExp);
        assertEq(wbnb.balanceOf(address(this)), engineExp);
        assertEq(wbnb.balanceOf(address(router)), 0);
    }

    function test_RouteZeroBalancesIsNoOp() public {
        FeeRouter fresh = new FeeRouter(address(token), address(wbnb), address(this), ops, bounty, community);
        fresh.route();
        assertEq(wbnb.balanceOf(address(fresh)), 0);
    }

    function test_RouteSecondCallIsIdempotentNoOp() public {
        router.route();
        uint256 supplyAfterFirst = token.totalSupply();
        uint256 opsAfterFirst = wbnb.balanceOf(ops);
        uint256 bountyAfterFirst = wbnb.balanceOf(bounty);
        uint256 communityAfterFirst = wbnb.balanceOf(community);
        uint256 engineAfterFirst = wbnb.balanceOf(address(this));

        vm.prank(makeAddr("anyone"));
        router.route();

        assertEq(token.totalSupply(), supplyAfterFirst, "second route burned TSEA");
        assertEq(token.balanceOf(address(router)), 0);
        assertEq(wbnb.balanceOf(ops), opsAfterFirst);
        assertEq(wbnb.balanceOf(bounty), bountyAfterFirst);
        assertEq(wbnb.balanceOf(community), communityAfterFirst);
        assertEq(wbnb.balanceOf(address(this)), engineAfterFirst);
        assertEq(wbnb.balanceOf(address(router)), 0);
    }

    function test_RouteRevertsWhenBurnEngineHasNoCode() public {
        address eoaEngine = makeAddr("eoaEngine");
        FeeRouter bad = new FeeRouter(address(token), address(wbnb), eoaEngine, ops, bounty, community);
        wbnb.deposit{value: 1 ether}();
        wbnb.transfer(address(bad), 1 ether);

        vm.expectRevert(abi.encodeWithSelector(FeeRouter.TargetHasNoCode.selector, eoaEngine));
        bad.route();
    }

    function test_ConstructorRevertsOnZeroAddress() public {
        vm.expectRevert(FeeRouter.ZeroAddress.selector);
        new FeeRouter(address(0), address(wbnb), address(this), ops, bounty, community);
    }

    function test_NoAdminSelectors() public {
        string[4] memory forbidden =
            ["owner()", "transferOwnership(address)", "setSplit(uint256,uint256)", "upgradeTo(address)"];
        for (uint256 i = 0; i < forbidden.length; i++) {
            (bool ok,) = address(router).call(abi.encodeWithSignature(forbidden[i], ops, 0));
            assertFalse(ok, forbidden[i]);
        }
    }

    function testFuzz_RouteSplit(uint256 tseaAmt, uint256 wbnbAmt) public {
        tseaAmt = bound(tseaAmt, 0, 100_000e18);
        wbnbAmt = bound(wbnbAmt, 0, 500 ether);

        // fresh router so fuzz iterations are independent
        FeeRouter r = new FeeRouter(address(token), address(wbnb), address(this), ops, bounty, community);
        if (tseaAmt > 0) token.transfer(address(r), tseaAmt);
        if (wbnbAmt > 0) {
            vm.deal(address(this), wbnbAmt);
            wbnb.deposit{value: wbnbAmt}();
            wbnb.transfer(address(r), wbnbAmt);
        }

        uint256 supplyBefore = token.totalSupply();
        uint256 opsBefore = wbnb.balanceOf(ops);
        uint256 bountyBefore = wbnb.balanceOf(bounty);
        uint256 communityBefore = wbnb.balanceOf(community);
        uint256 selfBefore = wbnb.balanceOf(address(this));

        r.route();

        assertEq(token.totalSupply(), supplyBefore - tseaAmt);
        uint256 opsDelta = wbnb.balanceOf(ops) - opsBefore;
        uint256 bountyDelta = wbnb.balanceOf(bounty) - bountyBefore;
        uint256 communityDelta = wbnb.balanceOf(community) - communityBefore;
        uint256 selfDelta = wbnb.balanceOf(address(this)) - selfBefore;

        assertEq(opsDelta, (wbnbAmt * 500) / 10_000);
        assertEq(bountyDelta, (wbnbAmt * 300) / 10_000);
        assertEq(communityDelta, (wbnbAmt * 200) / 10_000);
        assertEq(selfDelta, wbnbAmt - opsDelta - bountyDelta - communityDelta);
        assertEq(wbnb.balanceOf(address(r)), 0);
    }

    function test_RouteReentrancyFromMaliciousTseaBurnBlocked() public {
        CallbackERC20 evilTsea = new CallbackERC20("Evil TSEA", "ETSEA");
        CallbackERC20 evilWbnb = new CallbackERC20("Evil WBNB", "EWBNB");
        address eOps = makeAddr("eOps");
        address eBounty = makeAddr("eBounty");
        address eCommunity = makeAddr("eCommunity");
        FeeRouter r = new FeeRouter(address(evilTsea), address(evilWbnb), address(this), eOps, eBounty, eCommunity);

        evilTsea.mint(address(r), 1_000e18);
        evilWbnb.deposit{value: 10 ether}();
        evilWbnb.transfer(address(r), 10 ether);
        evilTsea.arm(address(r), abi.encodeCall(FeeRouter.route, ()), address(0));

        r.route();

        assertTrue(evilTsea.callbackAttempted(), "burn callback not attempted");
        assertFalse(evilTsea.callbackSucceeded(), "reentrant route succeeded");
        assertEq(bytes32(evilTsea.callbackRevertSelector()), bytes32(FeeRouter.Reentrancy.selector));
        assertEq(evilTsea.totalSupply(), 0, "TSEA should be burned exactly once");
        assertEq(evilTsea.balanceOf(address(r)), 0);

        uint256 opsExp = (10 ether * 500) / 10_000;
        uint256 bountyExp = (10 ether * 300) / 10_000;
        uint256 communityExp = (10 ether * 200) / 10_000;
        assertEq(evilWbnb.balanceOf(eOps), opsExp);
        assertEq(evilWbnb.balanceOf(eBounty), bountyExp);
        assertEq(evilWbnb.balanceOf(eCommunity), communityExp);
        assertEq(evilWbnb.balanceOf(address(this)), 10 ether - opsExp - bountyExp - communityExp);
        assertEq(evilWbnb.balanceOf(address(r)), 0);
    }

    function test_RouteReentrancyFromMaliciousWbnbTransferBlocked() public {
        CallbackERC20 evilWbnb = new CallbackERC20("Evil WBNB", "EWBNB");
        FeeRouter r = new FeeRouter(address(token), address(evilWbnb), address(this), ops, bounty, community);
        token.transfer(address(r), 1_000e18);
        evilWbnb.deposit{value: 10 ether}();
        evilWbnb.transfer(address(r), 10 ether);
        evilWbnb.arm(address(r), abi.encodeCall(FeeRouter.route, ()), address(0));
        uint256 supplyBefore = token.totalSupply();

        r.route();

        assertTrue(evilWbnb.callbackAttempted(), "transfer callback not attempted");
        assertFalse(evilWbnb.callbackSucceeded(), "reentrant route succeeded");
        assertEq(bytes32(evilWbnb.callbackRevertSelector()), bytes32(FeeRouter.Reentrancy.selector));

        uint256 opsExp = (10 ether * 500) / 10_000;
        uint256 bountyExp = (10 ether * 300) / 10_000;
        uint256 communityExp = (10 ether * 200) / 10_000;
        assertEq(evilWbnb.balanceOf(ops), opsExp);
        assertEq(evilWbnb.balanceOf(bounty), bountyExp);
        assertEq(evilWbnb.balanceOf(community), communityExp);
        assertEq(evilWbnb.balanceOf(address(this)), 10 ether - opsExp - bountyExp - communityExp);
        assertEq(evilWbnb.balanceOf(address(r)), 0);
        assertEq(token.totalSupply(), supplyBefore - 1_000e18);
        assertEq(token.balanceOf(address(r)), 0);
    }
}
