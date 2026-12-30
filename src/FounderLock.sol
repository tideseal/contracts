// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IFounderPool} from "./interfaces/ITideseal.sol";

/// @title FounderLock
/// @notice Vesting ledger for the founder's TIDESEAL allocations.
/// @dev Two buckets:
///      - Tebus (paid): launch-anchored vesting, V(m) = clamp((m - 12) / 48, 0, 1) where m = full 30-day months since launch.
///      - Komitmen (free): vested tranches are pushed here by FounderPool.sync(); claimable only from m >= 24.
///      Only FounderPool can notify new tokens; only founder can claim. No owner, no admin, no upgrade.
contract FounderLock {
    using SafeERC20 for IERC20;

    uint256 public constant MONTH = 30 days;
    uint256 public constant MAX_MONTHS = 120;
    uint256 public constant CLIFF_MONTHS = 12;
    uint256 public constant VEST_MONTHS = 48;
    uint256 public constant KOMITMEN_LOCK_MONTHS = 24;

    IERC20 public immutable TSEA;
    address public immutable founder;
    address public immutable pool;
    uint256 public immutable launchTime;

    uint256 public tebusTotal;
    uint256 public tebusReleased;
    uint256 public komitmenVested;
    uint256 public komitmenClaimed;

    uint256 private _lock = 1;

    event TebusNotified(uint256 amount, uint256 total);
    event KomitmenNotified(uint256 amount, uint256 total);
    event TebusClaimed(uint256 amount, uint256 monthIndex);
    event KomitmenClaimed(uint256 amount, uint256 monthIndex);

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

    /// @notice Tebus unlock numerator over 48: 0 until month 12 inclusive, linear months 13..60, 48 from month 60+.
    function tebusUnlockNumerator(uint256 m) public pure returns (uint256) {
        if (m <= CLIFF_MONTHS) return 0;
        if (m >= CLIFF_MONTHS + VEST_MONTHS) return VEST_MONTHS;
        return m - CLIFF_MONTHS;
    }

    function tebusEntitlement() public view returns (uint256) {
        return (tebusTotal * tebusUnlockNumerator(month())) / VEST_MONTHS;
    }

    function claimableTebus() public view returns (uint256) {
        uint256 entitled = tebusEntitlement();
        return entitled > tebusReleased ? entitled - tebusReleased : 0;
    }

    function claimableKomitmen() public view returns (uint256) {
        if (month() < KOMITMEN_LOCK_MONTHS) return 0;
        return komitmenVested - komitmenClaimed;
    }

    /// @notice Called by FounderPool after transferring Tebus tokens to this contract.
    function notifyTebus(uint256 amount) external onlyPool {
        tebusTotal += amount;
        emit TebusNotified(amount, tebusTotal);
    }

    /// @notice Called by FounderPool after transferring vested Komitmen tokens to this contract.
    function notifyKomitmen(uint256 amount) external onlyPool {
        komitmenVested += amount;
        emit KomitmenNotified(amount, komitmenVested);
    }

    /// @notice Claims unlocked Tebus tokens. Schedule is anchored to launch, not to exercise date.
    function claimTebus() external {
        if (msg.sender != founder) revert OnlyFounder();
        if (_lock != 1) revert Reentrancy();
        _lock = 2;

        uint256 amount = claimableTebus();
        if (amount == 0) revert NothingToClaim();
        tebusReleased += amount;
        TSEA.safeTransfer(founder, amount);
        emit TebusClaimed(amount, month());

        _lock = 1;
    }

    /// @notice Claims Komitmen tokens. Syncs FounderPool first so vested tranches are up to date.
    ///         Claimable only from month 24 onward.
    function claimKomitmen() external {
        if (msg.sender != founder) revert OnlyFounder();
        if (_lock != 1) revert Reentrancy();
        _lock = 2;

        IFounderPool(pool).sync();
        uint256 amount = claimableKomitmen();
        if (amount == 0) revert NothingToClaim();
        komitmenClaimed += amount;
        TSEA.safeTransfer(founder, amount);
        emit KomitmenClaimed(amount, month());

        _lock = 1;
    }
}
