// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @title TSEA — TIDESEAL token
/// @notice Fixed-supply BEP-20 community token on BNB Chain.
/// @dev Deliberately minimal. No owner, no mint function, no burnFrom, no tax, no blacklist,
///      no pause, no proxy and no external calls. The entire supply is minted once, to the
///      Bootstrap contract that deploys this token, in the constructor. Anyone can burn
///      their own tokens with `burn(amount)`, which reduces totalSupply.
contract TSEA is ERC20 {
    /// @notice Fixed total supply: 1,000,000,000 TSEA (18 decimals).
    uint256 public constant TOTAL_SUPPLY = 1_000_000_000e18;

    /// @notice Mints the one and only supply to the deployer (the one-shot Bootstrap contract).
    constructor() ERC20("TIDESEAL", "TSEA") {
        _mint(msg.sender, TOTAL_SUPPLY);
    }

    /// @notice Burns `amount` tokens from the caller's own balance. No allowance, no burnFrom.
    function burn(uint256 amount) external {
        _burn(msg.sender, amount);
    }
}
