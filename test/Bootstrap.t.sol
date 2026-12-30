// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Bootstrap} from "../src/Bootstrap.sol";

contract BootstrapTest is Test {
    Bootstrap internal bootstrap;

    function setUp() public {
        bootstrap = new Bootstrap();
    }

    function _emptyCfg() internal pure returns (Bootstrap.DeployConfig memory cfg) {}

    function test_DeployerRecordedAndNotDone() public view {
        assertEq(bootstrap.deployer(), address(this));
        assertFalse(bootstrap.done());
        assertEq(bootstrap.tsea(), address(0));
    }

    function test_OnlyDeployerCanCallDeploy() public {
        vm.prank(makeAddr("not-deployer"));
        vm.expectRevert(Bootstrap.NotDeployer.selector);
        bootstrap.deploy(_emptyCfg());
        assertFalse(bootstrap.done());
    }

    function test_BadConfigRevertsBeforeSettingDone() public {
        vm.expectRevert(Bootstrap.BadConfig.selector);
        bootstrap.deploy(_emptyCfg());
        assertFalse(bootstrap.done());
        assertEq(bootstrap.tsea(), address(0));
    }
}
