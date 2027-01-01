// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {Bootstrap} from "../../src/Bootstrap.sol";
import {DeployLib} from "../DeployLib.sol";

/// @title EncodeDeploy
/// @notice Prints `Bootstrap.deploy` calldata for a local-fork raw send. Rehearsal only.
contract EncodeDeploy is Script {
    function run(address bootstrapAddr, address engineDeployerAddr) external view returns (bytes memory data) {
        address predictedTsea = DeployLib.computeCreateAddress(bootstrapAddr, 1);
        bool tokenIsToken0 = DeployLib.tokenIsToken0(predictedTsea, DeployLib.WBNB);
        Bootstrap.DeployConfig memory cfg = DeployLib.buildMainnetConfig(
            tokenIsToken0,
            engineDeployerAddr,
            vm.envAddress("TIDESEAL_OPS_VAULT"),
            vm.envAddress("TIDESEAL_BOUNTY_VAULT"),
            vm.envAddress("TIDESEAL_COMMUNITY_VAULT"),
            vm.envAddress("TIDESEAL_FOUNDER")
        );
        data = abi.encodeCall(Bootstrap.deploy, (cfg));
        console2.logBytes(data);
    }
}
