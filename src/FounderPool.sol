// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IBurnable, IFeeRouter, IFounderLock} from "./interfaces/ITideseal.sol";
import {IWETH9} from "./interfaces/IPancakeV3.sol";

/// @title FounderPool
/// @notice Holds the 5% founder alignment pool: Redeem 30,000,000 (3%) + Commitment 20,000,000 (2%).
/// @dev - Redeem: founder-only allowlist, paid at the launch price in BNB, 120-month window,
///          monthly quota = remaining Redeem / remaining months; exercised tokens go to FounderLock.
///      - Commitment: vests linearly over months 1..120 via permissionless sync(); vested tranches move to
///          FounderLock. No payment. Transferable only from month 24 (enforced in FounderLock).
///      - BP1: BurnEngine calls onProtocolBurn(B, S) after burning B. FounderPool syncs first, then
///          burns x = P * B / (S - P) from its own balance (P = T + K = unvested/unexercised), split
///          pro-rata across current T and K. Tokens already moved to FounderLock are never touched.
///      Invariant: TSEA.balanceOf(this) == redeemRemaining + commitmentUnvested (+ any accidental donations).
contract FounderPool {
    using SafeERC20 for IERC20;

    uint256 public constant MONTH = 30 days;
    uint256 public constant MAX_MONTHS = 120;
    uint256 public constant INITIAL_REDEEM = 30_000_000e18;
    uint256 public constant INITIAL_COMMITMENT = 20_000_000e18;

    IERC20 public immutable TSEA;
    IWETH9 public immutable WBNB;
    IFeeRouter public immutable feeRouter;
    IFounderLock public immutable founderLock;
    address public immutable founder;
    address public immutable burnEngine;
    uint256 public immutable launchTime;
    uint256 public immutable strikePerTokenWei;

    uint256 public redeemRemaining;
    uint256 public commitmentUnvested;
    uint256 public lastVestMonth;

    uint256 public monthCap;
    uint256 public monthCapMonth;
    uint256 public exercisedInMonth;

    uint256 private _lock = 1;

    event CommitmentVested(uint256 indexed monthIndex, uint256 tranche);
    event RedeemExercised(
        address indexed founder, uint256 tokens, uint256 bnbPaid, uint256 monthIndex, uint256 redeemRemaining
    );
    event FounderPoolBurn(
        uint256 engineBurned,
        uint256 supplyBefore,
        uint256 totalBurned,
        uint256 redeemBurned,
        uint256 commitmentBurned,
        uint256 redeemRemaining,
        uint256 commitmentUnvested
    );
    event ExpiredRedeemBurned(uint256 amount);

    error ZeroAddress();
    error OnlyFounder();
    error OnlyBurnEngine();
    error Reentrancy();
    error WindowClosed();
    error ZeroAmount();
    error OverQuota();
    error BadValue();
    error BadSupply();
    error NotExpired();

    modifier nonReentrant() {
        if (_lock != 1) revert Reentrancy();
        _lock = 2;
        _;
        _lock = 1;
    }

    constructor(
        address tsea_,
        address wbnb_,
        address feeRouter_,
        address founderLock_,
        address founder_,
        address burnEngine_,
        uint256 launchTime_,
        uint256 strikePerTokenWei_
    ) {
        if (
            tsea_ == address(0) || wbnb_ == address(0) || feeRouter_ == address(0) || founderLock_ == address(0)
                || founder_ == address(0) || burnEngine_ == address(0)
        ) revert ZeroAddress();
        if (strikePerTokenWei_ == 0) revert ZeroAmount();

        TSEA = IERC20(tsea_);
        WBNB = IWETH9(wbnb_);
        feeRouter = IFeeRouter(feeRouter_);
        founderLock = IFounderLock(founderLock_);
        founder = founder_;
        burnEngine = burnEngine_;
        launchTime = launchTime_;
        strikePerTokenWei = strikePerTokenWei_;

        redeemRemaining = INITIAL_REDEEM;
        commitmentUnvested = INITIAL_COMMITMENT;
        monthCapMonth = type(uint256).max; // sentinel: no month snapshotted yet (month 0 must snapshot)
    }

    /// @notice Full 30-day months since launchTime, capped at 120.
    function month() public view returns (uint256) {
        if (block.timestamp <= launchTime) return 0;
        uint256 m = (block.timestamp - launchTime) / MONTH;
        return m > MAX_MONTHS ? MAX_MONTHS : m;
    }

    /// @notice Permissionless. Vests matured Commitment tranches into FounderLock and updates K / lastVestMonth.
    function sync() external nonReentrant {
        _sync();
    }

    function _sync() internal {
        uint256 m = month();
        uint256 last = lastVestMonth;
        if (m <= last) return;
        if (m > MAX_MONTHS) m = MAX_MONTHS;

        uint256 k = commitmentUnvested;
        uint256 total;
        while (last < m) {
            last += 1;
            uint256 remainingMonths = MAX_MONTHS - last + 1;
            uint256 tranche = k / remainingMonths;
            if (tranche > 0) {
                k -= tranche;
                total += tranche;
            }
            emit CommitmentVested(last, tranche);
        }
        commitmentUnvested = k;
        lastVestMonth = m;

        if (total > 0) {
            TSEA.safeTransfer(address(founderLock), total);
            founderLock.notifyCommitment(total);
        }
    }

    /// @notice Called by BurnEngine right after it burned `engineBurned` TSEA (bought via buyback).
    /// @param engineBurned TSEA amount BurnEngine just burned.
    /// @param supplyBefore TSEA.totalSupply() before BurnEngine's burn.
    function onProtocolBurn(uint256 engineBurned, uint256 supplyBefore) external nonReentrant {
        if (msg.sender != burnEngine) revert OnlyBurnEngine();
        _sync();

        uint256 p = redeemRemaining + commitmentUnvested;
        if (p == 0 || engineBurned == 0) return;
        if (supplyBefore <= p || engineBurned >= supplyBefore) revert BadSupply();
        if (TSEA.totalSupply() != supplyBefore - engineBurned) revert BadSupply();

        uint256 x = (p * engineBurned) / (supplyBefore - p);
        if (x > p) x = p;

        uint256 xT = (x * redeemRemaining) / p;
        if (xT > redeemRemaining) xT = redeemRemaining;
        uint256 xK = x - xT;
        if (xK > commitmentUnvested) {
            xK = commitmentUnvested;
            xT = x - xK;
        }

        if (TSEA.balanceOf(address(this)) < p) revert BadSupply();

        redeemRemaining -= xT;
        commitmentUnvested -= xK;

        IBurnable(address(TSEA)).burn(x);

        emit FounderPoolBurn(engineBurned, supplyBefore, x, xT, xK, redeemRemaining, commitmentUnvested);
    }

    /// @notice Founder-only. Exercises (buys) Redeem tokens at the fixed launch price, capped by the
    ///         dynamic monthly quota: redeemRemaining / (120 - month()).
    ///         The first exercise of a month snapshots that month's cap; cumulative exercises in the
    ///         same month cannot exceed it. A new month recomputes the cap from the remaining Redeem.
    function exerciseRedeem(uint256 amount) external payable nonReentrant {
        if (msg.sender != founder) revert OnlyFounder();
        _sync();

        uint256 m = month();
        if (m >= MAX_MONTHS) revert WindowClosed();
        if (amount == 0) revert ZeroAmount();

        if (monthCapMonth != m) {
            monthCap = redeemRemaining / (MAX_MONTHS - m);
            monthCapMonth = m;
            exercisedInMonth = 0;
        }
        if (amount > redeemRemaining || exercisedInMonth + amount > monthCap) revert OverQuota();

        uint256 cost = (amount * strikePerTokenWei) / 1e18;
        if (msg.value != cost) revert BadValue();

        exercisedInMonth += amount;
        redeemRemaining -= amount;

        if (cost > 0) {
            WBNB.deposit{value: cost}();
            IERC20(address(WBNB)).safeTransfer(address(feeRouter), cost);
            feeRouter.route();
        }

        TSEA.safeTransfer(address(founderLock), amount);
        founderLock.notifyRedeem(amount);

        emit RedeemExercised(msg.sender, amount, cost, m, redeemRemaining);
    }

    /// @notice Permissionless. At month >= 120, vests everything and burns any Redeem tokens that were never exercised.
    function burnExpiredRedeem() external nonReentrant {
        _sync();
        if (month() < MAX_MONTHS) revert NotExpired();

        uint256 amount = redeemRemaining;
        if (amount == 0) return;
        redeemRemaining = 0;
        IBurnable(address(TSEA)).burn(amount);

        emit ExpiredRedeemBurned(amount);
    }
}
