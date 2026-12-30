// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

interface IBurnable {
    function burn(uint256 amount) external;
}

interface IFeeRouter {
    function route() external;
}

interface IFounderPool {
    function sync() external;
    function onProtocolBurn(uint256 engineBurned, uint256 supplyBefore) external;
}

interface IFounderLock {
    function notifyTebus(uint256 amount) external;
    function notifyKomitmen(uint256 amount) external;
}
