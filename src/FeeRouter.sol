// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IBurnable} from "./interfaces/ITideseal.sol";

/// @title FeeRouter
/// @notice Immutable splitter for TSEA/WBNB fees collected by FeeVault (and WBNB from Redeem payments).
/// @dev TSEA side: 100% burned. WBNB side (bps of 10,000): 9,000 BurnEngine / 500 OpsVault /
///      300 BountyVault / 200 CommunityVault. Rounding dust goes to BurnEngine.
///      No owner, no upgrade, no LP top-up, no arbitrary calls.
contract FeeRouter {
    using SafeERC20 for IERC20;

    uint256 public constant BPS = 10_000;
    uint256 public constant OPS_BPS = 500;
    uint256 public constant BOUNTY_BPS = 300;
    uint256 public constant COMMUNITY_BPS = 200;

    IERC20 public immutable TSEA;
    IERC20 public immutable WBNB;
    address public immutable burnEngine;
    address public immutable opsVault;
    address public immutable bountyVault;
    address public immutable communityVault;

    uint256 private _lock = 1;

    event Routed(uint256 tseaBurned, uint256 toBurnEngine, uint256 toOps, uint256 toBounty, uint256 toCommunity);

    error ZeroAddress();
    error Reentrancy();
    error TargetHasNoCode(address target);

    constructor(
        address tsea_,
        address wbnb_,
        address burnEngine_,
        address opsVault_,
        address bountyVault_,
        address communityVault_
    ) {
        if (
            tsea_ == address(0) || wbnb_ == address(0) || burnEngine_ == address(0) || opsVault_ == address(0)
                || bountyVault_ == address(0) || communityVault_ == address(0)
        ) revert ZeroAddress();

        TSEA = IERC20(tsea_);
        WBNB = IERC20(wbnb_);
        burnEngine = burnEngine_;
        opsVault = opsVault_;
        bountyVault = bountyVault_;
        communityVault = communityVault_;
    }

    /// @notice Permissionless. Burns all TSEA held, then splits all WBNB held.
    function route() external {
        if (_lock != 1) revert Reentrancy();
        _lock = 2;

        uint256 tseaBal = TSEA.balanceOf(address(this));
        if (tseaBal > 0) {
            IBurnable(address(TSEA)).burn(tseaBal);
        }

        uint256 wbnbBal = WBNB.balanceOf(address(this));
        uint256 toOps;
        uint256 toBounty;
        uint256 toCommunity;
        uint256 toEngine;

        if (wbnbBal > 0) {
            if (burnEngine.code.length == 0) revert TargetHasNoCode(burnEngine);

            toOps = (wbnbBal * OPS_BPS) / BPS;
            toBounty = (wbnbBal * BOUNTY_BPS) / BPS;
            toCommunity = (wbnbBal * COMMUNITY_BPS) / BPS;
            toEngine = wbnbBal - toOps - toBounty - toCommunity;

            if (toEngine > 0) WBNB.safeTransfer(burnEngine, toEngine);
            if (toOps > 0) WBNB.safeTransfer(opsVault, toOps);
            if (toBounty > 0) WBNB.safeTransfer(bountyVault, toBounty);
            if (toCommunity > 0) WBNB.safeTransfer(communityVault, toCommunity);
        }

        emit Routed(tseaBal, toEngine, toOps, toBounty, toCommunity);
        _lock = 1;
    }
}
