// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {Bootstrap} from "../src/Bootstrap.sol";
import {BurnEngineDeployer} from "../src/BurnEngineDeployer.sol";
import {FounderPool} from "../src/FounderPool.sol";
import {DeployLib} from "./DeployLib.sol";

interface IPancakeV3FactoryView {
    function getPool(address tokenA, address tokenB, uint24 fee) external view returns (address);
    function feeAmountTickSpacing(uint24 fee) external view returns (int24);
}

interface IPeripheryImmutableStateView {
    function factory() external view returns (address);
    function WETH9() external view returns (address);
}

/// @title Deploy
/// @notice Deterministic Foundry deployment script for the one-shot TIDESEAL Bootstrap (BSC mainnet).
///
/// @dev SAFETY / OPERATIONAL NOTES (read before using with --broadcast):
///      - Signing comes ONLY from the Foundry CLI (--ledger / --trezor / --account / --private-key) or
///        the node's unlocked account. This script never reads, stores, logs, or hardcodes a private key.
///        Never commit keys or .env files. `msg.sender` is the simulation sender (--sender, or the address
///        derived from --private-key / the sole wallet). Always pass `--sender <DEPLOYER>` explicitly
///        with hardware wallets and keystores so the script caller, predicted addresses and broadcast
///        sender are the same address.
///      - `forge script --broadcast` sends THREE sequential transactions from the deployer:
///          1. deploy Bootstrap
///          2. deploy BurnEngineDeployer(bootstrap)
///          3. call Bootstrap.deploy(cfg)
///        It is NOT atomic across transactions. Use a private / MEV-protected RPC (or an atomic
///        orchestration such as a deployer-controlled bundle) and never reuse the deployer key
///        concurrently. If the deployer nonce changes between simulation and broadcast, the first
///        transaction lands at a different address; the script's predicted-address checks fail or
///        the stale helper address call reverts (no protocol contract is left usable).
///      - Before ANY broadcast, the script predicts the Bootstrap address from the deployer's current
///        nonce, derives TSEA/FeeRouter/FounderPool/FounderLock/FeeVault/BurnEngine addresses, and checks
///        Factory.getPool(predictedTSEA, WBNB, 2500) == address(0). A pre-existing pool or code at a
///        predicted address aborts the script before the first transaction.
///      - `Bootstrap.deploy` is atomic. If a pool for (TSEA, WBNB, 2500) already exists at another
///        price/tick, `createAndInitializePoolIfNecessary` returns it unchanged and Bootstrap reverts
///        `PoolTickMismatch` / `PoolPriceMismatch`, rolling back every contract created in that tx.
///      - The full 23-field `Bootstrap.DeployConfig` is built by `DeployLib` from pinned constants; no
///        field is hand-encoded. `DeployLib.validateConfig` checks exact sqrtPriceX96, launch boundary
///        tick, TickMath-derived strike, canonical addresses (rejects the SmartRouter) and engine params
///        before broadcast. After broadcast, the script re-verifies the full deployed state and logs a
///        deployment record (JSON + key/value lines, no secrets). `verify(...)` re-runs the
///        verification read-only against the AS-DEPLOYED state; it is valid only before the first
///        pool swap/settle or founder/lock state change (e.g., immediately after deployment and
///        after oracle-cardinality growth), not as a permanent live-state check.
///
///      Required public environment variables (addresses only, no keys):
///        TIDESEAL_OPS_VAULT, TIDESEAL_BOUNTY_VAULT, TIDESEAL_COMMUNITY_VAULT, TIDESEAL_FOUNDER
///
///      Usage (dry run, no key; --sender is the deployer address):
///        forge script script/Deploy.s.sol:Deploy --rpc-url $BSC_RPC_URL --sender $DEPLOYER
///      Usage (hardware wallet or keystore account, private RPC):
///        forge script script/Deploy.s.sol:Deploy --rpc-url $PRIVATE_BSC_RPC --ledger --sender $DEPLOYER --broadcast
///        forge script script/Deploy.s.sol:Deploy --rpc-url $PRIVATE_BSC_RPC --account deployer --sender $DEPLOYER --broadcast
///      Read-only verification of a live deployment:
///        forge script script/Deploy.s.sol:Deploy \
///          --sig "verify(address,address,address,address,address,address)" \
///          <BOOTSTRAP> <ENGINE_DEPLOYER> <OPS> <BOUNTY> <COMMUNITY> <FOUNDER> --rpc-url $BSC_RPC_URL
contract Deploy is Script {
    error WrongChain(uint256 chainId);
    error PrecheckFailed(string reason);
    error UnexpectedAddress(string what, address actual, address expected);
    error VaultIsDeployer();

    uint256 internal constant BSC_MAINNET_CHAIN_ID = 56;

    /// @notice Deploys Bootstrap + BurnEngineDeployer and runs the one-shot Bootstrap.deploy(cfg).
    /// @dev The deployer is `msg.sender` during simulation; the signer is supplied by the Foundry CLI.
    function run() external returns (Bootstrap bootstrap, BurnEngineDeployer engineDeployer) {
        address deployer = msg.sender;
        if (block.chainid != BSC_MAINNET_CHAIN_ID) revert WrongChain(block.chainid);

        address opsVault = vm.envAddress("TIDESEAL_OPS_VAULT");
        address bountyVault = vm.envAddress("TIDESEAL_BOUNTY_VAULT");
        address communityVault = vm.envAddress("TIDESEAL_COMMUNITY_VAULT");
        address founder = vm.envAddress("TIDESEAL_FOUNDER");
        if (opsVault == deployer || bountyVault == deployer || communityVault == deployer) revert VaultIsDeployer();

        // Canonical external contracts must exist and be wired to each other on this chain.
        _requireCanonicalContracts();

        // ---- Pre-broadcast prediction and checks (all executed before vm.startBroadcast) --------
        uint256 nonce = vm.getNonce(deployer);
        DeployLib.Predicted memory p = DeployLib.predict(deployer, nonce);

        if (p.bootstrap.code.length != 0) revert PrecheckFailed("predicted bootstrap has code");
        if (p.burnEngineDeployer.code.length != 0) revert PrecheckFailed("predicted engineDeployer has code");
        if (p.tsea.code.length != 0) revert PrecheckFailed("predicted TSEA has code");
        if (p.feeVault.code.length != 0) revert PrecheckFailed("predicted FeeVault has code");

        // Abort before broadcasting if a pool already exists for the predicted TSEA/WBNB/2500 pair.
        DeployLib.requirePoolAbsent(DeployLib.PANCAKE_V3_FACTORY, p.tsea, DeployLib.WBNB, DeployLib.POOL_FEE);

        bool tokenIsToken0 = DeployLib.tokenIsToken0(p.tsea, DeployLib.WBNB);
        Bootstrap.DeployConfig memory cfg = DeployLib.buildMainnetConfig(
            tokenIsToken0, p.burnEngineDeployer, opsVault, bountyVault, communityVault, founder
        );
        // Exact sqrtPriceX96, launch boundary tick, TickMath-derived strike, canonical addresses, engine params.
        DeployLib.validateConfig(cfg, tokenIsToken0);

        console2.log("TIDESEAL deploy preflight: chainId 56, deployer nonce", nonce);
        console2.log("TIDESEAL preflight: TSEA is token0", tokenIsToken0);
        console2.log("TIDESEAL preflight: bootstrap", p.bootstrap);
        console2.log("TIDESEAL preflight: tsea", p.tsea);
        console2.log("TIDESEAL preflight: pool does not exist yet (getPool == 0)");
        console2.log("TIDESEAL warning: broadcast is 3 sequential txs; use a private/MEV-protected RPC");

        // ---- Broadcast: 3 transactions, deployer key supplied only through the Foundry CLI ----------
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

        // ---- Post-deployment verification and record (simulation state; verify() for as-deployed state) -----
        _verifyMainnet(bootstrap, cfg, msg.sender);
        _logRecord(bootstrap, cfg, tokenIsToken0);
    }

    /// @notice Read-only verification of a live deployment. Needs no key and sends no transaction.
    /// @dev Rebuilds the expected config from the pinned constants and the deployment-specific addresses,
    ///      then re-runs every post-deployment check (including factory pool linkage).
    function verify(
        address bootstrapAddr,
        address engineDeployerAddr,
        address opsVault,
        address bountyVault,
        address communityVault,
        address founder
    ) external view {
        if (block.chainid != BSC_MAINNET_CHAIN_ID) revert WrongChain(block.chainid);
        _requireCanonicalContracts();

        Bootstrap bootstrap = Bootstrap(bootstrapAddr);
        if (!bootstrap.done()) revert DeployLib.VerifyFailed("bootstrap.done");
        address tseaAddr = bootstrap.tsea();
        if (tseaAddr == address(0)) revert DeployLib.VerifyFailed("tsea address");
        bool tokenIsToken0 = DeployLib.tokenIsToken0(tseaAddr, DeployLib.WBNB);
        Bootstrap.DeployConfig memory cfg = DeployLib.buildMainnetConfig(
            tokenIsToken0, engineDeployerAddr, opsVault, bountyVault, communityVault, founder
        );
        DeployLib.validateConfig(cfg, tokenIsToken0);
        // 6-arg verify has no independent expected-deployer input; it uses the immutable value recorded
        // by Bootstrap. For a strict deployer assertion, call the script's run() path or add an overload
        // that accepts an explicit expected deployer.
        _verifyMainnet(bootstrap, cfg, bootstrap.deployer());
    }

    function _requireCanonicalContracts() internal view {
        if (DeployLib.WBNB.code.length == 0) revert PrecheckFailed("WBNB has no code");
        if (DeployLib.NPM.code.length == 0) revert PrecheckFailed("NPM has no code");
        if (DeployLib.PANCAKE_V3_FACTORY.code.length == 0) revert PrecheckFailed("Factory has no code");
        if (DeployLib.SWAP_ROUTER.code.length == 0) revert PrecheckFailed("SwapRouter has no code");
        if (IPeripheryImmutableStateView(DeployLib.SWAP_ROUTER).factory() != DeployLib.PANCAKE_V3_FACTORY) {
            revert PrecheckFailed("SwapRouter.factory mismatch");
        }
        if (IPeripheryImmutableStateView(DeployLib.SWAP_ROUTER).WETH9() != DeployLib.WBNB) {
            revert PrecheckFailed("SwapRouter.WETH9 mismatch");
        }
        if (IPeripheryImmutableStateView(DeployLib.NPM).factory() != DeployLib.PANCAKE_V3_FACTORY) {
            revert PrecheckFailed("NPM.factory mismatch");
        }
        if (IPeripheryImmutableStateView(DeployLib.NPM).WETH9() != DeployLib.WBNB) {
            revert PrecheckFailed("NPM.WETH9 mismatch");
        }
        if (
            IPancakeV3FactoryView(DeployLib.PANCAKE_V3_FACTORY).feeAmountTickSpacing(DeployLib.POOL_FEE)
                != DeployLib.TICK_SPACING
        ) revert PrecheckFailed("Factory fee tier mismatch");
    }

    function _verifyMainnet(Bootstrap bootstrap, Bootstrap.DeployConfig memory cfg, address expectedDeployer)
        internal
        view
    {
        _requireCanonicalContracts();
        DeployLib.verifyDeployment(bootstrap, cfg, expectedDeployer);
        address factoryPool = IPancakeV3FactoryView(DeployLib.PANCAKE_V3_FACTORY)
            .getPool(bootstrap.tsea(), DeployLib.WBNB, DeployLib.POOL_FEE);
        if (factoryPool != bootstrap.pool()) revert DeployLib.VerifyFailed("factory pool");
    }

    /// @dev Logs key/value lines and one single-line JSON record built by `DeployLib.buildRecordJson`.
    ///      Contains only public deployment data (no keys or secrets).
    function _logRecord(Bootstrap bootstrap, Bootstrap.DeployConfig memory cfg, bool tokenIsToken0) internal view {
        console2.log("=== TIDESEAL Bootstrap deployment record ===");
        console2.log("chainId", block.chainid);
        console2.log("launchTime", FounderPool(bootstrap.founderPool()).launchTime());
        console2.log("deployer", bootstrap.deployer());
        console2.log("bootstrap", address(bootstrap));
        console2.log("burnEngineDeployer", cfg.burnEngineDeployer);
        console2.log("tsea", bootstrap.tsea());
        console2.log("feeRouter", bootstrap.feeRouter());
        console2.log("founderPool", bootstrap.founderPool());
        console2.log("founderLock", bootstrap.founderLock());
        console2.log("feeVault", bootstrap.feeVault());
        console2.log("burnEngine", bootstrap.burnEngine());
        console2.log("pool", bootstrap.pool());
        console2.log("tokenId", bootstrap.tokenId());
        console2.log("tokenIsToken0", tokenIsToken0);
        console2.log("tickLower", int256(cfg.tickLower));
        console2.log("tickUpper", int256(cfg.tickUpper));
        console2.log("expectedTick", int256(cfg.expectedTick));
        console2.log("sqrtPriceX96", uint256(cfg.sqrtPriceX96));
        console2.log("strikePerTokenWei", cfg.strikePerTokenWei);

        string memory json = DeployLib.buildRecordJson(bootstrap, cfg, tokenIsToken0);
        console2.log("TIDESEAL_DEPLOY_RECORD_JSON", json);
    }
}
