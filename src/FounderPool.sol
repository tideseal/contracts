// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IBurnable, IFeeRouter, IFounderLock} from "./interfaces/ITideseal.sol";
import {IWETH9} from "./interfaces/IPancakeV3.sol";

/// @title FounderPool
/// @notice Holds the 4% founder alignment pool: Redeem 5,000,000 (0.5%) + Commitment 35,000,000 (3.5%).
/// @dev S5-flex schedule (founder-approved):
///      - Redeem (T): founder-only exercise at the fixed launch strike in BNB during full months 13..60
///          inclusive. Cumulative eligibility is linear with carry-forward: 0 for m <= 12,
///          `INITIAL_REDEEM * (m - 12) / 48` for months 13..59, and the full `INITIAL_REDEEM` from m >= 60.
///          There is no mandatory monthly batch; unused allowance simply carries forward. Exercised tokens
///          go to FounderLock, which vests each exercise with a 12-month cliff plus 48 months of linear
///          vesting (cliff 12 + linear 48 = full 60 months after the exercise). Any Redeem never exercised
///          can be burned by anyone from month 61 via `burnExpiredRedeem()`.
///      - Commitment (K): 36-month cliff, then 60 monthly tranches at months 37..96 (`K / (97 - m)`).
///          Vested tranches move to FounderLock via permissionless `sync()`; claimable there from month 37.
///      - BP1: BurnEngine calls onProtocolBurn(B, S) after burning B. FounderPool syncs first, then
///          burns x = P * B / (S - P) from its own balance (P = T + K = unexercised Redeem + unvested
///          Commitment), split pro-rata across current T and K. Tokens already moved to FounderLock are
///          never touched.
///      Invariant: TSEA.balanceOf(this) == redeemRemaining + commitmentUnvested (+ any accidental donations).
contract FounderPool {
    using SafeERC20 for IERC20;

    /// @notice Length of a full vesting month and month-cap unit.
    uint256 public constant MONTH = 30 days;
    /// @notice Cap applied to `month()`; exercise at month 60 fully vests at month 120 under the 60-month lock.
    uint256 public constant MAX_MONTHS = 120;
    uint256 public constant INITIAL_REDEEM = 5_000_000e18;
    uint256 public constant INITIAL_COMMITMENT = 35_000_000e18;
    /// @notice No Redeem exercise is possible in months 0..12; the first exercise month is 13.
    uint256 public constant REDEEM_CLIFF_MONTHS = 12;
    /// @notice Redeem exercises are open for 48 full months (13..60 inclusive).
    uint256 public constant REDEEM_EXERCISE_MONTHS = 48;
    /// @notice Final Redeem exercise month (60); from month 61 the window is closed and expiry burns are allowed.
    uint256 public constant REDEEM_EXERCISE_END = REDEEM_CLIFF_MONTHS + REDEEM_EXERCISE_MONTHS;
    /// @notice Commitment cliff: nothing vests in months 0..36; the first tranche vests at month 37.
    uint256 public constant COMMITMENT_CLIFF_MONTHS = 36;
    /// @notice Final Commitment vesting month (96): 60 monthly tranches at months 37..96, K = 0 from month 96.
    uint256 public constant COMMITMENT_VEST_END = 96;

    IERC20 public immutable TSEA;
    IWETH9 public immutable WBNB;
    IFeeRouter public immutable feeRouter;
    IFounderLock public immutable founderLock;
    address public immutable founder;
    address public immutable burnEngine;
    uint256 public immutable launchTime;
    uint256 public immutable strikePerTokenWei;

    /// @notice Unexercised Redeem tokens still held by the pool (T).
    uint256 public redeemRemaining;
    /// @notice Cumulative Redeem tokens exercised by the founder.
    uint256 public redeemExercised;
    /// @notice Unvested Commitment tokens still held by the pool (K).
    uint256 public commitmentUnvested;
    /// @notice Last Commitment month synced; starts at the cliff (36) and never exceeds COMMITMENT_VEST_END (96).
    uint256 public lastVestMonth;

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
        lastVestMonth = COMMITMENT_CLIFF_MONTHS;
    }

    /// @notice Full 30-day months since launchTime, capped at MAX_MONTHS (120).
    function month() public view returns (uint256) {
        if (block.timestamp <= launchTime) return 0;
        uint256 m = (block.timestamp - launchTime) / MONTH;
        return m > MAX_MONTHS ? MAX_MONTHS : m;
    }

    /// @notice Cumulative Redeem tokens the founder may have exercised by full month `m` (S5-flex).
    /// @dev 0 for m <= 12; floor(INITIAL_REDEEM * (m - 12) / 48) for months 13..59; INITIAL_REDEEM for m >= 60.
    function redeemEligibility(uint256 m) public pure returns (uint256) {
        if (m <= REDEEM_CLIFF_MONTHS) return 0;
        if (m >= REDEEM_EXERCISE_END) return INITIAL_REDEEM;
        return (INITIAL_REDEEM * (m - REDEEM_CLIFF_MONTHS)) / REDEEM_EXERCISE_MONTHS;
    }

    /// @notice Permissionless. Vests matured Commitment tranches into FounderLock and updates K / lastVestMonth.
    /// @dev Commitment cliff is 36 months; tranches vest at months 37..96 as `K / (97 - m)` and K reaches 0
    ///      exactly at month 96. Calls after month 96 are no-ops.
    function sync() external nonReentrant {
        _sync();
    }

    function _sync() internal {
        uint256 m = month();
        uint256 last = lastVestMonth;
        uint256 target = m > COMMITMENT_VEST_END ? COMMITMENT_VEST_END : m;
        if (target <= last) return;

        uint256 k = commitmentUnvested;
        uint256 total;
        while (last < target) {
            last += 1;
            uint256 remainingMonths = COMMITMENT_VEST_END - last + 1;
            uint256 tranche = k / remainingMonths;
            if (tranche > 0) {
                k -= tranche;
                total += tranche;
            }
            emit CommitmentVested(last, tranche);
        }
        commitmentUnvested = k;
        lastVestMonth = target;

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

    /// @notice Founder-only. Exercises (buys) Redeem tokens at the fixed launch strike in BNB.
    /// @dev Open in full months 13..60 inclusive: `WindowClosed` for m > 60. Any positive amount before
    ///      month 13 reverts `OverQuota` because cumulative eligibility is 0 through month 12.
    ///      Cumulative exercises may never exceed `redeemEligibility(month())` (unused allowance carries
    ///      forward) or `redeemRemaining` (`OverQuota`). Exercised tokens go to FounderLock, which records
    ///      a separate vesting tranche at the current month.
    function exerciseRedeem(uint256 amount) external payable nonReentrant {
        if (msg.sender != founder) revert OnlyFounder();
        _sync();

        uint256 m = month();
        if (m > REDEEM_EXERCISE_END) revert WindowClosed();
        if (amount == 0) revert ZeroAmount();
        if (amount > redeemRemaining) revert OverQuota();

        uint256 newExercised = redeemExercised + amount;
        if (newExercised > redeemEligibility(m)) revert OverQuota();

        uint256 cost = (amount * strikePerTokenWei) / 1e18;
        if (msg.value != cost) revert BadValue();

        redeemExercised = newExercised;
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

    /// @notice Permissionless. From month 61 onward, burns any Redeem tokens that were never exercised.
    /// @dev Reverts `NotExpired` while month() <= 60, so the founder keeps the full month 60 to exercise.
    ///      Only Redeem is burned; Commitment stays under its own cliff/vesting schedule.
    function burnExpiredRedeem() external nonReentrant {
        _sync();
        if (month() <= REDEEM_EXERCISE_END) revert NotExpired();

        uint256 amount = redeemRemaining;
        if (amount == 0) return;
        redeemRemaining = 0;
        IBurnable(address(TSEA)).burn(amount);

        emit ExpiredRedeemBurned(amount);
    }
}
