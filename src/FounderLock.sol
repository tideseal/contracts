// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IFounderPool} from "./interfaces/ITideseal.sol";

/// @title FounderLock
/// @notice Vesting ledger for the founder's TIDESEAL allocations.
/// @dev S5-flex schedule (founder-approved):
///      - Redeem (paid): each exercise notified by FounderPool creates a tranche anchored to its exercise
///          month `e`. For elapsed full months `k = clamp(m - e, 0, MAX_MONTHS)`, the unlock numerator is
///          `V(k) = 0` for k <= 12, `k - 12` for k = 13..59, and 48 (100%) for k >= 60; the tranche entitlement
///          is `floor(amount * V(k) / 48)`. An exercise in month 13 first unlocks in month 26 and is fully
///          vested in month 73; an exercise in month 60 first unlocks in month 73 and is fully vested in
///          month 120. Exercises in the same month merge into one tranche; at most MAX_REDEEM_TRANCHES
///          (48, the exercise window) distinct tranches can ever exist.
///      - Commitment (free): vested tranches are pushed here by FounderPool.sync() at months 37..96;
///          claimable only from month 37 onward (after the 36-month cliff).
///      Only FounderPool can notify new tokens; only founder can claim. No owner, no admin, no upgrade.
contract FounderLock {
    using SafeERC20 for IERC20;

    uint256 public constant MONTH = 30 days;
    uint256 public constant MAX_MONTHS = 120;
    /// @notice Redeem cliff after each exercise: nothing unlocks for elapsed months 0..12.
    uint256 public constant CLIFF_MONTHS = 12;
    /// @notice Redeem vesting length after each exercise: linear over 48 months once the cliff passes.
    uint256 public constant VEST_MONTHS = 48;
    /// @notice Commitment cliff: nothing is claimable through month 36; first claimable month is 37.
    uint256 public constant COMMITMENT_CLIFF_MONTHS = 36;
    /// @notice Upper bound on Redeem exercise tranches (one per exercise month, 13..60 inclusive).
    uint256 public constant MAX_REDEEM_TRANCHES = 48;

    /// @notice One Redeem exercise tranche: tokens notified in a single exercise month.
    struct RedeemTranche {
        uint256 amount;
        uint256 month;
    }

    IERC20 public immutable TSEA;
    address public immutable founder;
    address public immutable pool;
    uint256 public immutable launchTime;

    /// @notice Cumulative Redeem tokens notified by FounderPool.
    uint256 public redeemTotal;
    /// @notice Cumulative Redeem tokens claimed by the founder.
    uint256 public redeemReleased;
    uint256 public commitmentVested;
    uint256 public commitmentClaimed;

    /// @notice Redeem exercise tranches (unique exercise months, ascending); same-month exercises merge.
    RedeemTranche[] public redeemTranches;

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
    error TooManyTranches();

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

    /// @notice Full 30-day months since launchTime, capped at MAX_MONTHS (120).
    function month() public view returns (uint256) {
        if (block.timestamp <= launchTime) return 0;
        uint256 m = (block.timestamp - launchTime) / MONTH;
        return m > MAX_MONTHS ? MAX_MONTHS : m;
    }

    /// @notice Number of recorded Redeem exercise tranches.
    function redeemTrancheCount() external view returns (uint256) {
        return redeemTranches.length;
    }

    /// @notice Redeem unlock numerator over VEST_MONTHS (48) after `k` full months since an exercise:
    ///         0 for k <= 12, k - 12 for k = 13..59, and 48 (100%) for k >= 60.
    function redeemUnlockNumerator(uint256 k) public pure returns (uint256) {
        if (k <= CLIFF_MONTHS) return 0;
        if (k >= CLIFF_MONTHS + VEST_MONTHS) return VEST_MONTHS;
        return k - CLIFF_MONTHS;
    }

    /// @notice Redeem tokens vested so far, summed over every exercise tranche (floored per tranche).
    function redeemEntitlement() public view returns (uint256) {
        uint256 m = month();
        uint256 tranches = redeemTranches.length;
        uint256 entitled;
        for (uint256 i = 0; i < tranches; ++i) {
            RedeemTranche storage tranche = redeemTranches[i];
            uint256 elapsed = m > tranche.month ? m - tranche.month : 0;
            uint256 numerator = redeemUnlockNumerator(elapsed);
            if (numerator > 0) {
                entitled += (tranche.amount * numerator) / VEST_MONTHS;
            }
        }
        return entitled;
    }

    /// @notice Redeem tokens currently claimable: vested entitlement minus what was already released.
    function claimableRedeem() public view returns (uint256) {
        uint256 entitled = redeemEntitlement();
        return entitled > redeemReleased ? entitled - redeemReleased : 0;
    }

    /// @notice Commitment tokens currently claimable. Zero through month 36 (36-month cliff).
    function claimableCommitment() public view returns (uint256) {
        if (month() <= COMMITMENT_CLIFF_MONTHS) return 0;
        return commitmentVested - commitmentClaimed;
    }

    /// @notice Called by FounderPool after transferring Redeem tokens to this contract.
    /// @dev Records the exercise at the current month(). Multiple exercises in the same month merge into
    ///      one tranche; a new exercise month appends an entry, bounded by MAX_REDEEM_TRANCHES (48).
    function notifyRedeem(uint256 amount) external onlyPool {
        uint256 m = month();
        uint256 tranches = redeemTranches.length;
        for (uint256 i = 0; i < tranches; ++i) {
            if (redeemTranches[i].month == m) {
                redeemTranches[i].amount += amount;
                redeemTotal += amount;
                emit RedeemNotified(amount, redeemTotal);
                return;
            }
        }
        if (tranches >= MAX_REDEEM_TRANCHES) revert TooManyTranches();
        redeemTranches.push(RedeemTranche({amount: amount, month: m}));
        redeemTotal += amount;
        emit RedeemNotified(amount, redeemTotal);
    }

    /// @notice Called by FounderPool after transferring vested Commitment tokens to this contract.
    function notifyCommitment(uint256 amount) external onlyPool {
        commitmentVested += amount;
        emit CommitmentNotified(amount, commitmentVested);
    }

    /// @notice Claims unlocked Redeem tokens. Vesting is anchored to each exercise month, not to launch.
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
    ///         Claimable only from month 37 onward (36-month cliff).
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
