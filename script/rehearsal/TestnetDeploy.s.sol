// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {Bootstrap} from "../../src/Bootstrap.sol";
import {BurnEngineDeployer} from "../../src/BurnEngineDeployer.sol";
import {FounderPool} from "../../src/FounderPool.sol";
import {DeployLib} from "../DeployLib.sol";
import {RehearsalNetwork} from "./NetworkConfig.sol";

interface IPancakeV3FactoryView {
    function getPool(address tokenA, address tokenB, uint24 fee) external view returns (address);
    function feeAmountTickSpacing(uint24 fee) external view returns (int24);
}

interface IPeripheryImmutableStateView {
    function factory() external view returns (address);
    function WETH9() external view returns (address);
}

/// @title TestnetDeploy
/// @notice Chain-97 rehearsal wrapper around the same 3-transaction Bootstrap sequence.
/// @dev OUTSIDE the frozen audit scope. The audited `script/Deploy.s.sol` reverts `WrongChain` on any
///      chain other than 56 and pins mainnet WBNB/NPM, so it cannot be used on BSC testnet without
///      editing audited files. This wrapper reuses `DeployLib` prediction, range, strike, pool guard,
///      verification and record JSON, and substitutes the official testnet WBNB / NPM / SmartRouter pins.
///
///      Do not use this wrapper for mainnet. Mainnet remains `script/Deploy.s.sol`.
///
///      Required env (public addresses only):
///        TIDESEAL_OPS_VAULT, TIDESEAL_BOUNTY_VAULT, TIDESEAL_COMMUNITY_VAULT, TIDESEAL_FOUNDER
///
///      Simulation (no broadcast):
///        forge script script/rehearsal/TestnetDeploy.s.sol:TestnetDeploy --rpc-url $BSC_TESTNET_RPC --sender $DEPLOYER
contract TestnetDeploy is Script {
    error WrongChain(uint256 chainId);
    error PrecheckFailed(string reason);
    error UnexpectedAddress(string what, address actual, address expected);
    error VaultIsDeployer();

    function run() external returns (Bootstrap bootstrap, BurnEngineDeployer engineDeployer) {
        address deployer = msg.sender;
        if (block.chainid != RehearsalNetwork.BSC_TESTNET_CHAIN_ID) revert WrongChain(block.chainid);

        address opsVault = vm.envAddress("TIDESEAL_OPS_VAULT");
        address bountyVault = vm.envAddress("TIDESEAL_BOUNTY_VAULT");
        address communityVault = vm.envAddress("TIDESEAL_COMMUNITY_VAULT");
        address founder = vm.envAddress("TIDESEAL_FOUNDER");
        if (opsVault == deployer || bountyVault == deployer || communityVault == deployer) revert VaultIsDeployer();

        _requireCanonicalContracts();

        uint256 nonce = vm.getNonce(deployer);
        DeployLib.Predicted memory p = DeployLib.predict(deployer, nonce);

        if (p.bootstrap.code.length != 0) revert PrecheckFailed("predicted bootstrap has code");
        if (p.burnEngineDeployer.code.length != 0) revert PrecheckFailed("predicted engineDeployer has code");
        if (p.tsea.code.length != 0) revert PrecheckFailed("predicted TSEA has code");
        if (p.feeVault.code.length != 0) revert PrecheckFailed("predicted FeeVault has code");

        DeployLib.requirePoolAbsent(
            RehearsalNetwork.TESTNET_PANCAKE_V3_FACTORY, p.tsea, RehearsalNetwork.TESTNET_WBNB, DeployLib.POOL_FEE
        );

        bool tokenIsToken0 = DeployLib.tokenIsToken0(p.tsea, RehearsalNetwork.TESTNET_WBNB);
        Bootstrap.DeployConfig memory cfg = RehearsalNetwork.buildTestnetConfig(
            tokenIsToken0, p.burnEngineDeployer, opsVault, bountyVault, communityVault, founder
        );
        RehearsalNetwork.validateTestnetConfig(cfg, tokenIsToken0);

        console2.log("TIDESEAL testnet preflight: chainId 97, deployer nonce", nonce);
        console2.log("TIDESEAL testnet preflight: TSEA is token0", tokenIsToken0);
        console2.log("TIDESEAL testnet preflight: bootstrap", p.bootstrap);
        console2.log("TIDESEAL testnet preflight: tsea", p.tsea);
        console2.log("TIDESEAL testnet warning: wrapper is rehearsal-only; audited mainnet script refuses chain 97");

        vm.startBroadcast();
        bootstrap = new Bootstrap();
        if (address(bootstrap) != p.bootstrap) {
            revert UnexpectedAddress("bootstrap", address(bootstrap), p.bootstrap);
        }
        engineDeployer = new BurnEngineDeployer(address(bootstrap));
        if (address(engineDeployer) != p.burnEngineDeployer) {
            revert UnexpectedAddress("burnEngineDeployer", address(engineDeployer), p.burnEngineDeployer);
        }
        bootstrap.deploy(cfg);
        vm.stopBroadcast();

        _verify(bootstrap, cfg, msg.sender);
        _logRecord(bootstrap, cfg, tokenIsToken0);
    }

    function verify(
        address bootstrapAddr,
        address engineDeployerAddr,
        address opsVault,
        address bountyVault,
        address communityVault,
        address founder
    ) external view {
        if (block.chainid != RehearsalNetwork.BSC_TESTNET_CHAIN_ID) {
            revert WrongChain(block.chainid);
        }
        _requireCanonicalContracts();

        Bootstrap bootstrap = Bootstrap(bootstrapAddr);
        if (!bootstrap.done()) revert DeployLib.VerifyFailed("bootstrap.done");
        address tseaAddr = bootstrap.tsea();
        if (tseaAddr == address(0)) revert DeployLib.VerifyFailed("tsea address");
        bool tokenIsToken0 = DeployLib.tokenIsToken0(tseaAddr, RehearsalNetwork.TESTNET_WBNB);
        Bootstrap.DeployConfig memory cfg = RehearsalNetwork.buildTestnetConfig(
            tokenIsToken0, engineDeployerAddr, opsVault, bountyVault, communityVault, founder
        );
        RehearsalNetwork.validateTestnetConfig(cfg, tokenIsToken0);
        _verify(bootstrap, cfg, bootstrap.deployer());
    }

    function _requireCanonicalContracts() internal view {
        if (RehearsalNetwork.TESTNET_WBNB.code.length == 0) revert PrecheckFailed("WBNB has no code");
        if (RehearsalNetwork.TESTNET_NPM.code.length == 0) revert PrecheckFailed("NPM has no code");
        if (RehearsalNetwork.TESTNET_PANCAKE_V3_FACTORY.code.length == 0) revert PrecheckFailed("Factory has no code");
        if (RehearsalNetwork.TESTNET_SWAP_ROUTER.code.length == 0) revert PrecheckFailed("SwapRouter has no code");
        if (
            IPeripheryImmutableStateView(RehearsalNetwork.TESTNET_SWAP_ROUTER).factory()
                != RehearsalNetwork.TESTNET_PANCAKE_V3_FACTORY
        ) revert PrecheckFailed("SwapRouter.factory mismatch");
        if (IPeripheryImmutableStateView(RehearsalNetwork.TESTNET_SWAP_ROUTER).WETH9() != RehearsalNetwork.TESTNET_WBNB)
        {
            revert PrecheckFailed("SwapRouter.WETH9 mismatch");
        }
        if (
            IPeripheryImmutableStateView(RehearsalNetwork.TESTNET_NPM).factory()
                != RehearsalNetwork.TESTNET_PANCAKE_V3_FACTORY
        ) revert PrecheckFailed("NPM.factory mismatch");
        if (IPeripheryImmutableStateView(RehearsalNetwork.TESTNET_NPM).WETH9() != RehearsalNetwork.TESTNET_WBNB) {
            revert PrecheckFailed("NPM.WETH9 mismatch");
        }
        if (
            IPancakeV3FactoryView(RehearsalNetwork.TESTNET_PANCAKE_V3_FACTORY).feeAmountTickSpacing(DeployLib.POOL_FEE)
                != DeployLib.TICK_SPACING
        ) revert PrecheckFailed("Factory fee tier mismatch");
    }

    function _verify(Bootstrap bootstrap, Bootstrap.DeployConfig memory cfg, address expectedDeployer) internal view {
        _requireCanonicalContracts();
        DeployLib.verifyDeployment(bootstrap, cfg, expectedDeployer);
        address factoryPool = IPancakeV3FactoryView(RehearsalNetwork.TESTNET_PANCAKE_V3_FACTORY)
            .getPool(bootstrap.tsea(), RehearsalNetwork.TESTNET_WBNB, DeployLib.POOL_FEE);
        if (factoryPool != bootstrap.pool()) revert DeployLib.VerifyFailed("factory pool");
    }

    function _logRecord(Bootstrap bootstrap, Bootstrap.DeployConfig memory cfg, bool tokenIsToken0) internal view {
        console2.log("=== TIDESEAL testnet rehearsal deployment record ===");
        console2.log("chainId", block.chainid);
        console2.log("launchTime", FounderPool(bootstrap.founderPool()).launchTime());
        console2.log("deployer", bootstrap.deployer());
        console2.log("bootstrap", address(bootstrap));
        console2.log("burnEngineDeployer", cfg.burnEngineDeployer);
        console2.log("tsea", bootstrap.tsea());
        console2.log("feeVault", bootstrap.feeVault());
        console2.log("pool", bootstrap.pool());
        console2.log("tokenId", bootstrap.tokenId());
        console2.log("tokenIsToken0", tokenIsToken0);
        string memory json = DeployLib.buildRecordJson(bootstrap, cfg, tokenIsToken0);
        console2.log("TIDESEAL_DEPLOY_RECORD_JSON", json);
    }
}
