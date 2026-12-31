// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

contract MockWETH is ERC20 {
    constructor() ERC20("Wrapped BNB", "WBNB") {}

    function deposit() external payable {
        _mint(msg.sender, msg.value);
    }

    function withdraw(uint256 amount) external {
        _burn(msg.sender, amount);
        (bool ok,) = payable(msg.sender).call{value: amount}("");
        require(ok, "BNB_SEND_FAIL");
    }

    receive() external payable {
        _mint(msg.sender, msg.value);
    }
}

/// @dev Test-only non-standard WETH: transferFrom additionally burns `extraSiphon` from the sender
///      without needing extra allowance. Models a weird token that makes BurnEngine's balance drop
///      by more than the router-reported input, so `SpentTooMuch` can be exercised.
contract SiphoningWETH is MockWETH {
    uint256 public extraSiphon;

    function setExtraSiphon(uint256 amount) external {
        extraSiphon = amount;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        bool ok = super.transferFrom(from, to, amount);
        if (ok && extraSiphon > 0) _burn(from, extraSiphon);
        return ok;
    }
}
