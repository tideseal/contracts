// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IFounderPool} from "./interfaces/ITideseal.sol";

/// @title FounderLock
/// @notice Vesting ledger for the founder's TIDESEAL allocations.
/// @dev Two buckets:
///      - Redeem (paid): launch-anchored vesting, V(m) = clamp((m - 12) / 48, 0, 1) where m = full 30-day months since launch.
///      - Commitment (free): vested tranches are pushed here by FounderPool.sync(); claimable only from m >= 24.
///      Only FounderPool can notify new tokens; only founder can claim. No owner, no admin, no upgrade.
contract FounderLock {
    using SafeERC20 for IERC20;

    uint256 public constant MONTH = 30 days;
    uint256 public constant MAX_MONTHS = 120;
    uint256 public constant CLIFF_MONTHS = 12;
    uint256 public constant VEST_MONTHS = 48;
    uint256 public constant COMMITMENT_LOCK_MONTHS = 24;

    IERC20 public immutable TSEA;
    address public immutable founder;
    address public immutable pool;
    uint256 public immutable launchTime;

    uint256 public redeemTotal;
    uint256 public redeemReleased;
    uint256 public commitmentVested;
    uint256 public commitmentClaimed;

    uint256 private _lock = 1;

    event RedeemNotified(uint256 amount, uint256 total);
    event CommitmentNotified(uint256 amount, uint256 total);
    event RedeemClaimed(uint256 amount, uint256 monthIndex);
    event CommitmentClaimed(uint256 amount, uint256 monthIndex);

    error ZeroAddress();
    error OnlyPool();
    error OnlyFounder();
    error NothingToClaim();
    error Reentrancy();

    modifier onlyPool() {
        if (msg.sender != pool) revert OnlyPool();
        _;
    }

    constructor(address tsea_, address founder_, address pool_, uint256 launchTime_) {
        if (tsea_ == address(0) || founder_ == address(0) || pool_ == address(0)) revert ZeroAddress();
        TSEA = IERC20(tsea_);
        founder = founder_;
        pool = pool_;
        launchTime = launchTime_;
    }

    /// @notice Full 30-day months since launchTime, capped at 120.
    function month() public view returns (uint256) {
        if (block.timestamp <= launchTime) return 0;
        uint256 m = (block.timestamp - launchTime) / MONTH;
        return m > MAX_MONTHS ? MAX_MONTHS : m;
    }

    /// @notice Redeem unlock numerator over 48: 0 until month 12 inclusive, linear months 13..60, 48 from month 60+.
    function redeemUnlockNumerator(uint256 m) public pure returns (uint256) {
        if (m <= CLIFF_MONTHS) return 0;
        if (m >= CLIFF_MONTHS + VEST_MONTHS) return VEST_MONTHS;
        return m - CLIFF_MONTHS;
    }

    function redeemEntitlement() public view returns (uint256) {
        return (redeemTotal * redeemUnlockNumerator(month())) / VEST_MONTHS;
    }

    function claimableRedeem() public view returns (uint256) {
        uint256 entitled = redeemEntitlement();
        return entitled > redeemReleased ? entitled - redeemReleased : 0;
    }

    function claimableCommitment() public view returns (uint256) {
        if (month() < COMMITMENT_LOCK_MONTHS) return 0;
        return commitmentVested - commitmentClaimed;
    }

    /// @notice Called by FounderPool after transferring Redeem tokens to this contract.
    function notifyRedeem(uint256 amount) external onlyPool {
        redeemTotal += amount;
        emit RedeemNotified(amount, redeemTotal);
    }

    /// @notice Called by FounderPool after transferring vested Commitment tokens to this contract.
    function notifyCommitment(uint256 amount) external onlyPool {
        commitmentVested += amount;
        emit CommitmentNotified(amount, commitmentVested);
    }

    /// @notice Claims unlocked Redeem tokens. Schedule is anchored to launch, not to exercise date.
    function claimRedeem() external {
        if (msg.sender != founder) revert OnlyFounder();
        if (_lock != 1) revert Reentrancy();
        _lock = 2;

        uint256 amount = claimableRedeem();
        if (amount == 0) revert NothingToClaim();
        redeemReleased += amount;
        TSEA.safeTransfer(founder, amount);
        emit RedeemClaimed(amount, month());

        _lock = 1;
    }

    /// @notice Claims Commitment tokens. Syncs FounderPool first so vested tranches are up to date.
    ///         Claimable only from month 24 onward.
    function claimCommitment() external {
        if (msg.sender != founder) revert OnlyFounder();
        if (_lock != 1) revert Reentrancy();
        _lock = 2;

        IFounderPool(pool).sync();
        uint256 amount = claimableCommitment();
        if (amount == 0) revert NothingToClaim();
        commitmentClaimed += amount;
        TSEA.safeTransfer(founder, amount);
        emit CommitmentClaimed(amount, month());

        _lock = 1;
    }
}
