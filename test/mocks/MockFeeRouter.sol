// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {FeeVault} from "../../src/FeeVault.sol";

contract MockFeeRouter {
    uint256 public routeCalls;
    FeeVault public vault;
    bool public reenter;

    function setVault(FeeVault v) external {
        vault = v;
    }

    function setReenter(bool b) external {
        reenter = b;
    }

    function route() external {
        routeCalls += 1;
        if (reenter) {
            reenter = false;
            vault.collect();
        }
    }
}
