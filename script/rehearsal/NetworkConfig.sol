// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Bootstrap} from "../../src/Bootstrap.sol";
import {DeployLib} from "../DeployLib.sol";

/// @title RehearsalNetwork
/// @notice Testnet (chain 97) address pins and validation for deployment rehearsal only.
/// @dev This file is outside the frozen audit scope (`src/`, `script/Deploy.s.sol`, `script/DeployLib.sol`).
///      It reuses `DeployLib` prediction, range, strike, `validateShape`, `requirePoolAbsent`,
///      `verifyDeployment` and record JSON. It does not change the audited mainnet script, which
///      still refuses every chain other than 56 and still pins mainnet WBNB / NPM addresses.
///
///      Official sources checked 1 January 2027:
///      - PancakeSwap v3: https://developer.pancakeswap.finance/contracts/v3/addresses
///        Factory and SwapRouter match mainnet; NPM and SmartRouter differ on BSC testnet.
///      - WBNB testnet: BNB Chain blog "What is wBNB?" wrapping example
///        https://www.bnbchain.org/en/blog/what-is-wbnb
library RehearsalNetwork {
    uint256 internal constant BSC_MAINNET_CHAIN_ID = 56;
    uint256 internal constant BSC_TESTNET_CHAIN_ID = 97;

    address internal constant TESTNET_WBNB = 0xae13d989daC2f0dEbFf460aC112a837C89BAa7cd;
    address internal constant TESTNET_PANCAKE_V3_FACTORY = 0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865;
    address internal constant TESTNET_NPM = 0x427bF5b37357632377eCbEC9de3626C71A5396c1;
    address internal constant TESTNET_SWAP_ROUTER = 0x1b81D678ffb9C0263b24A97847620C99d213eB14;
    /// @notice PancakeSwap SmartRouter on BSC testnet; incompatible with BurnEngine, must never be used.
    address internal constant TESTNET_SMART_ROUTER = 0x9a489505a00cE272eAa5e07Dba6491314CaE3796;

    error WrongWbnb();
    error WrongNpm();
    error WrongSwapRouter();
    error SmartRouterNotAllowed();
    error WrongRange();
    error WrongStrike();
    error WrongEngineParams();

    /// @notice Builds a testnet `DeployConfig` with the same frozen range, strike and engine params as mainnet.
    function buildTestnetConfig(
        bool tokenIsToken0_,
        address burnEngineDeployer,
        address opsVault,
        address bountyVault,
        address communityVault,
        address founder
    ) internal pure returns (Bootstrap.DeployConfig memory) {
        return DeployLib.buildConfigWith(
            TESTNET_WBNB,
            TESTNET_NPM,
            TESTNET_SWAP_ROUTER,
            tokenIsToken0_,
            burnEngineDeployer,
            opsVault,
            bountyVault,
            communityVault,
            founder
        );
    }

    /// @notice Testnet policy check: shape plus pinned testnet externals and the same frozen params as mainnet.
    function validateTestnetConfig(Bootstrap.DeployConfig memory cfg, bool tokenIsToken0_) internal pure {
        DeployLib.validateShape(cfg, tokenIsToken0_);

        if (cfg.wbnb != TESTNET_WBNB) revert WrongWbnb();
        if (cfg.npm != TESTNET_NPM) revert WrongNpm();
        if (cfg.swapRouter == TESTNET_SMART_ROUTER || cfg.swapRouter == DeployLib.SMART_ROUTER) {
            revert SmartRouterNotAllowed();
        }
        if (cfg.swapRouter != TESTNET_SWAP_ROUTER) revert WrongSwapRouter();

        (int24 tickLower, int24 tickUpper, int24 expectedTick) = DeployLib.rangeFor(tokenIsToken0_);
        if (cfg.tickLower != tickLower || cfg.tickUpper != tickUpper || cfg.expectedTick != expectedTick) {
            revert WrongRange();
        }
        if (cfg.strikePerTokenWei != DeployLib.STRIKE_PER_TOKEN_WEI) revert WrongStrike();
        if (
            cfg.epochDuration != DeployLib.EPOCH_DURATION || cfg.twapWindow != DeployLib.TWAP_WINDOW
                || cfg.maxSettleDelay != DeployLib.MAX_SETTLE_DELAY || cfg.minSpend != DeployLib.MIN_SPEND
                || cfg.spendBps != DeployLib.SPEND_BPS || cfg.maxSpendPerEpoch != DeployLib.MAX_SPEND_PER_EPOCH
                || cfg.maxBuyPerEpoch != DeployLib.MAX_BUY_PER_EPOCH || cfg.maxSlippageBps != DeployLib.MAX_SLIPPAGE_BPS
                || cfg.maxTwapRiseTicks != DeployLib.MAX_TWAP_RISE_TICKS
                || cfg.deadlineWindow != DeployLib.DEADLINE_WINDOW
        ) revert WrongEngineParams();
    }
}
