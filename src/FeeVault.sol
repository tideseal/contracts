// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {INonfungiblePositionManager} from "./interfaces/IPancakeV3.sol";
import {IFeeRouter} from "./interfaces/ITideseal.sol";

/// @title FeeVault
/// @notice Immutable custodian of the single TSEA/WBNB PancakeSwap v3 LP NFT.
/// @dev The vault can only forward trading fees to FeeRouter. It has no owner, no way to transfer
///      or approve the NFT, no decreaseLiquidity/increaseLiquidity, and no arbitrary calls.
///      The LP position is minted to this contract's predicted address, then the vault is deployed
///      with the tokenId fixed forever in its constructor.
contract FeeVault {
    uint24 public constant POOL_FEE = 2500;

    INonfungiblePositionManager public immutable NPM;
    IFeeRouter public immutable feeRouter;
    address public immutable token0;
    address public immutable token1;
    uint256 public immutable tokenId;

    uint256 private _lock = 1;

    event FeesCollected(uint256 amount0, uint256 amount1);

    error ZeroAddress();
    error Reentrancy();
    error NotPositionOwner();
    error WrongPosition();
    error TargetHasNoCode(address target);

    constructor(address npm_, address feeRouter_, address tsea_, address wbnb_, uint256 tokenId_) {
        if (npm_ == address(0) || feeRouter_ == address(0) || tsea_ == address(0) || wbnb_ == address(0)) {
            revert ZeroAddress();
        }
        NPM = INonfungiblePositionManager(npm_);
        feeRouter = IFeeRouter(feeRouter_);
        tokenId = tokenId_;

        if (NPM.ownerOf(tokenId_) != address(this)) revert NotPositionOwner();

        address t0;
        address t1;
        uint24 fee;
        (,, t0, t1, fee,,,,,,,) = NPM.positions(tokenId_);
        bool pairOk = (t0 == tsea_ && t1 == wbnb_) || (t0 == wbnb_ && t1 == tsea_);
        if (fee != POOL_FEE || !pairOk) revert WrongPosition();

        token0 = t0;
        token1 = t1;
    }

    /// @notice Permissionless. Collects all fees from the LP position straight to FeeRouter
    ///         and triggers FeeRouter.route() atomically.
    function collect() external {
        if (_lock != 1) revert Reentrancy();
        _lock = 2;

        address router = address(feeRouter);
        if (router.code.length == 0) revert TargetHasNoCode(router);

        (uint256 amount0, uint256 amount1) = NPM.collect(
            INonfungiblePositionManager.CollectParams({
                tokenId: tokenId, recipient: router, amount0Max: type(uint128).max, amount1Max: type(uint128).max
            })
        );
        emit FeesCollected(amount0, amount1);
        feeRouter.route();

        _lock = 1;
    }
}
