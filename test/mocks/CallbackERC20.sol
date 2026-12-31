// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Vm} from "forge-std/Vm.sol";

/// @dev Test-only ERC20/WETH-style token whose transfer/transferFrom/burn performs one armed
///      low-level callback. Used to model a malicious or hook-bearing token calling back into
///      FeeRouter, FounderPool, or FounderLock while they hold their reentrancy lock. The callback
///      result is recorded rather than bubbled, so the outer call completes and the test can assert
///      that the reentrant call reverted with `Reentrancy()` and left state consistent.
///      `prankAs` optionally sets msg.sender for the callback (e.g. the founder for FounderLock).
contract CallbackERC20 is ERC20 {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address public callbackTarget;
    bytes public callbackData;
    address public prankAs;
    bool public armed;

    bool public callbackAttempted;
    bool public callbackSucceeded;
    bytes4 public callbackRevertSelector;

    constructor(string memory name_, string memory symbol_) ERC20(name_, symbol_) {
        prankAs = address(0);
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function deposit() external payable {
        _mint(msg.sender, msg.value);
    }

    function withdraw(uint256 amount) external {
        _burn(msg.sender, amount);
        (bool ok,) = payable(msg.sender).call{value: amount}("");
        require(ok, "BNB_SEND_FAIL");
    }

    function burn(uint256 amount) external {
        _burn(msg.sender, amount);
        _runCallback();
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

    function transfer(address to, uint256 amount) public override returns (bool) {
        bool ok = super.transfer(to, amount);
        _runCallback();
        return ok;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        bool ok = super.transferFrom(from, to, amount);
        _runCallback();
        return ok;
    }

    receive() external payable {
        _mint(msg.sender, msg.value);
    }
}
