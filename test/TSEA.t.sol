// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {TSEA} from "../src/TSEA.sol";

contract TSEATest is Test {
    TSEA internal token;
    address internal bootstrap;
    address internal alice;
    address internal bob;

    uint256 internal constant SUPPLY = 1_000_000_000e18;

    function setUp() public {
        bootstrap = makeAddr("bootstrap");
        alice = makeAddr("alice");
        bob = makeAddr("bob");
        vm.prank(bootstrap);
        token = new TSEA();
    }

    function test_Metadata() public view {
        assertEq(token.name(), "TIDESEAL");
        assertEq(token.symbol(), "TSEA");
        assertEq(token.decimals(), 18);
    }

    function test_SupplyMintedOnceToDeployer() public view {
        assertEq(token.TOTAL_SUPPLY(), SUPPLY);
        assertEq(token.totalSupply(), SUPPLY);
        assertEq(token.balanceOf(bootstrap), SUPPLY);
    }

    function test_Transfer() public {
        vm.prank(bootstrap);
        bool ok = token.transfer(alice, 1_000e18);
        assertTrue(ok);
        assertEq(token.balanceOf(alice), 1_000e18);
        assertEq(token.balanceOf(bootstrap), SUPPLY - 1_000e18);
    }

    function test_ApproveAndTransferFrom() public {
        vm.prank(bootstrap);
        token.approve(alice, 5_000e18);

        vm.prank(alice);
        token.transferFrom(bootstrap, bob, 2_000e18);

        assertEq(token.balanceOf(bob), 2_000e18);
        assertEq(token.allowance(bootstrap, alice), 3_000e18);
    }

    function test_TransferRevertsWhenBalanceInsufficient() public {
        vm.prank(alice);
        vm.expectRevert();
        token.transfer(bob, 1);
    }

    function test_BurnReducesSupplyAndBalance() public {
        vm.prank(bootstrap);
        token.burn(1_000e18);

        assertEq(token.totalSupply(), SUPPLY - 1_000e18);
        assertEq(token.balanceOf(bootstrap), SUPPLY - 1_000e18);
    }

    function test_BurnRevertsWhenBalanceInsufficient() public {
        vm.prank(alice);
        vm.expectRevert();
        token.burn(1);
    }

    /// @notice No hidden power: the token exposes no owner, mint, burnFrom, pause, blacklist or upgrade selectors.
    function test_NoAdminMintOrBurnFromSelectors() public {
        string[9] memory forbidden = [
            "owner()",
            "transferOwnership(address)",
            "renounceOwnership()",
            "mint(address,uint256)",
            "burnFrom(address,uint256)",
            "pause()",
            "unpause()",
            "blacklist(address)",
            "upgradeTo(address)"
        ];

        for (uint256 i = 0; i < forbidden.length; i++) {
            (bool ok,) = address(token).call(abi.encodeWithSignature(forbidden[i], alice));
            assertFalse(ok, forbidden[i]);
        }
    }

    function testFuzz_BurnNeverExceedsSupply(uint256 amount) public {
        amount = bound(amount, 0, SUPPLY);

        vm.prank(bootstrap);
        token.burn(amount);

        assertEq(token.totalSupply(), SUPPLY - amount);
        assertEq(token.balanceOf(bootstrap), SUPPLY - amount);
    }
}
