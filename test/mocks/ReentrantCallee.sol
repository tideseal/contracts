// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Vm} from "forge-std/Vm.sol";
import {IFounderLock} from "../../src/interfaces/ITideseal.sol";

/// @dev Test-only mock that implements the small consumer interfaces (`IFeeRouter`, `IFounderLock`,
///      `IFounderPool`) and, when armed, performs one low-level callback while handling the call.
///      The callback outcome is recorded instead of bubbled, so the outer call can finish and the
///      test can assert that the reentrant attempt reverted with `Reentrancy()` and corrupted nothing.
///      `prankAs` optionally sets msg.sender for the callback (e.g. the founder for FounderLock claims).
contract ReentrantCallee {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address public callbackTarget;
    bytes public callbackData;
    address public prankAs;
    bool public armed;

    bool public callbackAttempted;
    bool public callbackSucceeded;
    bytes4 public callbackRevertSelector;

    uint256 public routeCalls;
    uint256 public notifyRedeemCalls;
    uint256 public notifyCommitmentCalls;
    uint256 public lastNotifyRedeem;
    uint256 public lastNotifyCommitment;
    uint256 public syncCalls;
    uint256 public onProtocolBurnCalls;
    uint256 public lastEngineBurned;
    uint256 public lastSupplyBefore;

    constructor() {
        prankAs = address(0);
    }

    function arm(address target, bytes calldata data, address prankAs_) external {
        callbackTarget = target;
        callbackData = data;
        prankAs = prankAs_;
        armed = true;
        callbackAttempted = false;
        callbackSucceeded = false;
        callbackRevertSelector = bytes4(0);
    }

    function _runCallback() internal {
        if (!armed) return;
        armed = false;
        callbackAttempted = true;
        if (prankAs != address(0)) vm.prank(prankAs);
        (bool ok, bytes memory ret) = callbackTarget.call(callbackData);
        callbackSucceeded = ok;
        if (!ok && ret.length >= 4) {
            bytes4 sel;
            assembly {
                sel := mload(add(ret, 32))
            }
            callbackRevertSelector = sel;
        }
    }

    /// @dev When this contract is the `pool` in FounderLock, lets a test deliver a legitimate
    ///      onlyPool notification (msg.sender at the lock is this contract).
    function forwardNotifyRedeem(address lock, uint256 amount) external {
        IFounderLock(lock).notifyRedeem(amount);
    }

    function forwardNotifyCommitment(address lock, uint256 amount) external {
        IFounderLock(lock).notifyCommitment(amount);
    }

    // IFeeRouter
    function route() external {
        routeCalls += 1;
        _runCallback();
    }

    // IFounderLock
    function notifyRedeem(uint256 amount) external {
        notifyRedeemCalls += 1;
        lastNotifyRedeem = amount;
        _runCallback();
    }

    function notifyCommitment(uint256 amount) external {
        notifyCommitmentCalls += 1;
        lastNotifyCommitment = amount;
        _runCallback();
    }

    // IFounderPool
    function sync() external {
        syncCalls += 1;
        _runCallback();
    }

    function onProtocolBurn(uint256 engineBurned, uint256 supplyBefore) external {
        onProtocolBurnCalls += 1;
        lastEngineBurned = engineBurned;
        lastSupplyBefore = supplyBefore;
        _runCallback();
    }
}
