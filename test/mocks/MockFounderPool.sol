// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

contract MockFounderPool {
    uint256 public calls;
    uint256 public lastBurned;
    uint256 public lastSupplyBefore;
    bool public revertCall;

    function setRevert(bool b) external {
        revertCall = b;
    }

    function onProtocolBurn(uint256 engineBurned, uint256 supplyBefore) external {
        if (revertCall) revert("POOL_REVERT");
        calls += 1;
        lastBurned = engineBurned;
        lastSupplyBefore = supplyBefore;
    }
}
