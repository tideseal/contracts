// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {BurnEngine} from "./BurnEngine.sol";

/// @title BurnEngineDeployer
/// @notice Tiny one-shot helper that deploys BurnEngine via CREATE from a predictable address.
/// @dev Exists only to keep the Bootstrap contract under the EVM 24,576-byte code-size limit.
///      The controller (the Bootstrap contract, fixed at construction) may call deployBurnEngine once.
///      Its first CREATE (nonce 1) is the BurnEngine address predicted by Bootstrap.
contract BurnEngineDeployer {
    address public immutable controller;
    bool public used;

    error ZeroAddress();
    error OnlyController();
    error AlreadyUsed();

    constructor(address controller_) {
        if (controller_ == address(0)) revert ZeroAddress();
        controller = controller_;
    }

    function deployBurnEngine(
        address tsea,
        address wbnb,
        address pool,
        address swapRouter,
        address founderPool,
        uint256 startTime,
        uint256 epochDuration,
        uint256 twapWindow,
        uint256 maxSettleDelay,
        uint256 minSpend,
        uint256 spendBps,
        uint256 maxSpendPerEpoch,
        uint256 maxBuyPerEpoch,
        uint256 maxSlippageBps,
        int256 maxTwapRiseTicks,
        uint256 deadlineWindow,
        int24 tickLower,
        int24 tickUpper
    ) external returns (address engine) {
        if (msg.sender != controller) revert OnlyController();
        if (used) revert AlreadyUsed();
        used = true;

        engine = address(
            new BurnEngine(
                tsea,
                wbnb,
                pool,
                swapRouter,
                founderPool,
                startTime,
                epochDuration,
                twapWindow,
                maxSettleDelay,
                minSpend,
                spendBps,
                maxSpendPerEpoch,
                maxBuyPerEpoch,
                maxSlippageBps,
                maxTwapRiseTicks,
                deadlineWindow,
                tickLower,
                tickUpper
            )
        );
    }
}
