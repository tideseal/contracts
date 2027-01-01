// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {Bootstrap} from "../../src/Bootstrap.sol";
import {BurnEngineDeployer} from "../../src/BurnEngineDeployer.sol";
import {DeployLib} from "../DeployLib.sol";

/// @title PartialDeploy
/// @notice Local-fork helper that broadcasts one of the three audited deploy transactions at a time.
/// @dev Rehearsal only. Not part of the frozen audit scope. Uses the audited `DeployLib` config builder
///      and never edits `script/Deploy.s.sol`. Intended for anvil forks, not public networks.
contract PartialDeploy is Script {
    error WrongChain(uint256 chainId);
    error VaultIsDeployer();

    function deployBootstrap() external returns (Bootstrap bootstrap) {
        _requireMainnet();
        vm.startBroadcast();
        bootstrap = new Bootstrap();
        vm.stopBroadcast();
        console2.log("partial tx1 Bootstrap", address(bootstrap));
    }

    function deployHelper(address bootstrap) external returns (BurnEngineDeployer engineDeployer) {
        _requireMainnet();
        vm.startBroadcast();
        engineDeployer = new BurnEngineDeployer(bootstrap);
        vm.stopBroadcast();
        console2.log("partial tx2 BurnEngineDeployer", address(engineDeployer));
    }

    function deployProtocol(address bootstrapAddr, address engineDeployerAddr) external {
        _requireMainnet();
        address opsVault = vm.envAddress("TIDESEAL_OPS_VAULT");
        address bountyVault = vm.envAddress("TIDESEAL_BOUNTY_VAULT");
        address communityVault = vm.envAddress("TIDESEAL_COMMUNITY_VAULT");
        address founder = vm.envAddress("TIDESEAL_FOUNDER");
        if (opsVault == msg.sender || bountyVault == msg.sender || communityVault == msg.sender) {
            revert VaultIsDeployer();
        }

        Bootstrap bootstrap = Bootstrap(bootstrapAddr);
        address predictedTsea = DeployLib.computeCreateAddress(bootstrapAddr, 1);
        bool tokenIsToken0 = DeployLib.tokenIsToken0(predictedTsea, DeployLib.WBNB);
        Bootstrap.DeployConfig memory cfg = DeployLib.buildMainnetConfig(
            tokenIsToken0, engineDeployerAddr, opsVault, bountyVault, communityVault, founder
        );
        DeployLib.validateConfig(cfg, tokenIsToken0);

        vm.startBroadcast();
        bootstrap.deploy(cfg);
        vm.stopBroadcast();
        console2.log("partial tx3 Bootstrap.deploy done", bootstrap.done());
        console2.log("tsea", bootstrap.tsea());
    }

    function _requireMainnet() internal view {
        if (block.chainid != 56) revert WrongChain(block.chainid);
    }
}
