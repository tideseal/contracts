// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

contract MockPool {
    int56 public olderCum;
    int56 public newerCum;
    bool public revertObserve;

    function setCumulatives(int56 older_, int56 newer_) external {
        olderCum = older_;
        newerCum = newer_;
    }

    function setMeanTick(int24 meanTick, uint32 window) external {
        olderCum = 0;
        newerCum = int56(int256(meanTick) * int256(uint256(window)));
    }

    function setRevertObserve(bool b) external {
        revertObserve = b;
    }

    function observe(uint32[] calldata secondsAgos)
        external
        view
        returns (int56[] memory tickCumulatives, uint160[] memory secondsPerLiquidityCumulativeX128s)
    {
        require(secondsAgos.length == 2, "LEN");
        require(!revertObserve, "OLD");
        tickCumulatives = new int56[](2);
        tickCumulatives[0] = olderCum;
        tickCumulatives[1] = newerCum;
        secondsPerLiquidityCumulativeX128s = new uint160[](2);
    }
}
