// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IBurnable, IFounderPool} from "./interfaces/ITideseal.sol";
import {IPancakeV3Pool, ISwapRouter} from "./interfaces/IPancakeV3.sol";
import {TickMath} from "./libraries/TickMath.sol";

/// @title BurnEngine (Tide Engine v1)
/// @notice Deterministic, ownerless buyback-and-burn:
///         - Accumulates WBNB (reservoir) sent by FeeRouter.
///         - Once per 7-day epoch, within [boundary, boundary + 30 minutes], anyone may call settleEpoch().
///         - TWAP = 60-minute single-venue TWAP ending exactly at the epoch boundary (observe([delta+3600, delta])).
///         - Circuit breaker skips an epoch if TSEA's TWAP price rose more than maxTwapRiseTicks vs the last
///           finalized (buy or skip) TSEA tick.
///         - Swaps via exactOutputSingle (hard output cap = maxBuyPerEpoch), spending at most
///           min(reservoir*25%, maxSpendPerEpoch) and never more than TWAP + maxSlippageBps.
///         - Burns the TSEA bought, then calls FounderPool.onProtocolBurn(B, supplyBefore).
///         No owner, no upgrade, no VRF, no Brevis, no admin.
contract BurnEngine {
    using SafeERC20 for IERC20;

    uint256 public constant BPS = 10_000;
    uint24 public constant POOL_FEE = 2500;
    uint256 public constant POOL_FEE_BPS = 25; // 0.25% of input, in bps

    IERC20 public immutable TSEA;
    IERC20 public immutable WBNB;
    IPancakeV3Pool public immutable pool;
    ISwapRouter public immutable swapRouter;
    IFounderPool public immutable founderPool;
    uint256 public immutable startTime;

    uint256 public immutable epochDuration;
    uint256 public immutable twapWindow;
    uint256 public immutable maxSettleDelay;
    uint256 public immutable minSpend;
    uint256 public immutable spendBps;
    uint256 public immutable maxSpendPerEpoch;
    uint256 public immutable maxBuyPerEpoch;
    uint256 public immutable maxSlippageBps;
    int256 public immutable maxTwapRiseTicks;
    uint256 public immutable deadlineWindow;
    int24 public immutable tickLower;
    int24 public immutable tickUpper;
    bool public immutable tokenIsToken0;

    uint256 public lastFinalizedEpoch;
    bool public lastTwapSet;
    int256 public lastTseaTick;

    uint256 private _lock = 1;

    event EpochSettled(
        uint256 indexed epoch, int24 meanTick, uint256 spentWbnb, uint256 tseaBurned, uint256 supplyBefore
    );
    event EpochSkipped(uint256 indexed epoch, int24 meanTick);
    event EpochExpired(uint256 indexed epoch);

    error ZeroAddress();
    error BadParams();
    error Reentrancy();
    error TooEarly();
    error NothingToSettle();
    error OutputMismatch();
    error SpentTooMuch();

    constructor(
        address tsea_,
        address wbnb_,
        address pool_,
        address swapRouter_,
        address founderPool_,
        uint256 startTime_,
        uint256 epochDuration_,
        uint256 twapWindow_,
        uint256 maxSettleDelay_,
        uint256 minSpend_,
        uint256 spendBps_,
        uint256 maxSpendPerEpoch_,
        uint256 maxBuyPerEpoch_,
        uint256 maxSlippageBps_,
        int256 maxTwapRiseTicks_,
        uint256 deadlineWindow_,
        int24 tickLower_,
        int24 tickUpper_
    ) {
        if (
            tsea_ == address(0) || wbnb_ == address(0) || pool_ == address(0) || swapRouter_ == address(0)
                || founderPool_ == address(0)
        ) revert ZeroAddress();
        if (
            startTime_ == 0 || epochDuration_ == 0 || twapWindow_ == 0 || maxSettleDelay_ == 0
                || maxSettleDelay_ >= epochDuration_ || minSpend_ == 0 || maxSpendPerEpoch_ < minSpend_
                || spendBps_ == 0 || spendBps_ > BPS || maxBuyPerEpoch_ == 0 || maxSlippageBps_ == 0
                || maxSlippageBps_ >= BPS || maxTwapRiseTicks_ <= 0 || deadlineWindow_ == 0
                || twapWindow_ > type(uint32).max || maxSettleDelay_ > type(uint32).max - twapWindow_
                || tickLower_ >= tickUpper_ || tickLower_ < -887272 || tickUpper_ > 887272
                || swapRouter_.code.length == 0 || founderPool_.code.length == 0 || pool_.code.length == 0
        ) revert BadParams();

        TSEA = IERC20(tsea_);
        WBNB = IERC20(wbnb_);
        pool = IPancakeV3Pool(pool_);
        swapRouter = ISwapRouter(swapRouter_);
        founderPool = IFounderPool(founderPool_);
        startTime = startTime_;

        epochDuration = epochDuration_;
        twapWindow = twapWindow_;
        maxSettleDelay = maxSettleDelay_;
        minSpend = minSpend_;
        spendBps = spendBps_;
        maxSpendPerEpoch = maxSpendPerEpoch_;
        maxBuyPerEpoch = maxBuyPerEpoch_;
        maxSlippageBps = maxSlippageBps_;
        maxTwapRiseTicks = maxTwapRiseTicks_;
        deadlineWindow = deadlineWindow_;
        tickLower = tickLower_;
        tickUpper = tickUpper_;
        tokenIsToken0 = tsea_ < wbnb_;
    }

    /// @notice Permissionless settlement for the most recent completed epoch.
    ///         Only valid within maxSettleDelay after its boundary. Expired epochs are finalized without buying.
    function settleEpoch() external {
        if (_lock != 1) revert Reentrancy();
        _lock = 2;

        if (block.timestamp < startTime + epochDuration) revert TooEarly();

        uint256 k = (block.timestamp - startTime) / epochDuration;
        if (k <= lastFinalizedEpoch) revert NothingToSettle();

        uint256 boundary = startTime + k * epochDuration;
        uint256 delta = block.timestamp - boundary;

        // Too late: epoch expires permanently (reservoir kept, TWAP baseline unchanged).
        if (delta > maxSettleDelay) {
            lastFinalizedEpoch = k;
            emit EpochExpired(k);
            _lock = 1;
            return;
        }

        // TWAP over [boundary - twapWindow, boundary].
        uint32[] memory secondsAgos = new uint32[](2);
        secondsAgos[0] = uint32(delta + twapWindow);
        secondsAgos[1] = uint32(delta);
        (int56[] memory tickCums,) = pool.observe(secondsAgos);
        int56 deltaCum = tickCums[1] - tickCums[0];
        // Clamp the boundary TWAP to the LP range before pricing. A zero-input pool swap can walk
        // empty ticks at the single-sided boundary; clamping makes such an extreme read settle at
        // the range edge and restores executable liquidity instead of bricking settlement.
        int24 meanTick = _clampTick(_meanTick(deltaCum, twapWindow));

        // Normalize to "TSEA price in WBNB" tick: increases as TSEA becomes more expensive.
        int256 tseaTick = tokenIsToken0 ? int256(meanTick) : -int256(meanTick);

        // Circuit breaker: skip (terminal) if TSEA TWAP rose more than allowed vs last finalized TSEA tick.
        if (lastTwapSet && tseaTick - lastTseaTick > maxTwapRiseTicks) {
            lastFinalizedEpoch = k;
            lastTseaTick = tseaTick;
            emit EpochSkipped(k, meanTick);
            _lock = 1;
            return;
        }

        uint256 reservoir = WBNB.balanceOf(address(this));
        uint256 spend = (reservoir * spendBps) / BPS;
        if (spend > maxSpendPerEpoch) spend = maxSpendPerEpoch;
        if (spend < minSpend) {
            _lock = 1;
            return; // retry allowed later in the same grace window
        }

        // Quote TSEA out at TWAP, deducting the 0.25% pool fee from the WBNB input. Hold back
        // maxSlippageBps of the input as headroom for price impact, so the WBNB the router pulls
        // stays within amountInMax (and within spend) on a real pool.
        uint256 spendAfterFee = (spend * (BPS - POOL_FEE_BPS)) / BPS;
        uint256 effectiveIn = (spendAfterFee * (BPS - maxSlippageBps)) / BPS;
        uint256 quoteOut = _quoteAtTick(meanTick, effectiveIn, address(WBNB), address(TSEA));
        uint256 desiredOut = quoteOut > maxBuyPerEpoch ? maxBuyPerEpoch : quoteOut;
        if (desiredOut == 0) {
            _lock = 1;
            return;
        }

        // Max WBNB in: TWAP cost of desiredOut plus slippage, capped by spend.
        uint256 twapIn = _quoteAtTick(meanTick, desiredOut, address(TSEA), address(WBNB));
        uint256 amountInMax = twapIn + (twapIn * maxSlippageBps + BPS - 1) / BPS;
        if (amountInMax > spend) amountInMax = spend;

        IERC20(address(WBNB)).forceApprove(address(swapRouter), amountInMax);
        uint256 wbnbBefore = WBNB.balanceOf(address(this));
        uint256 tseaBefore = TSEA.balanceOf(address(this));

        swapRouter.exactOutputSingle(
            ISwapRouter.ExactOutputSingleParams({
                tokenIn: address(WBNB),
                tokenOut: address(TSEA),
                fee: POOL_FEE,
                recipient: address(this),
                deadline: block.timestamp + deadlineWindow,
                amountOut: desiredOut,
                amountInMaximum: amountInMax,
                sqrtPriceLimitX96: 0
            })
        );
        IERC20(address(WBNB)).forceApprove(address(swapRouter), 0);

        uint256 received = TSEA.balanceOf(address(this)) - tseaBefore;
        if (received != desiredOut) revert OutputMismatch();
        uint256 spent = wbnbBefore - WBNB.balanceOf(address(this));
        if (spent > amountInMax || spent > spend) revert SpentTooMuch();

        uint256 supplyBefore = TSEA.totalSupply();
        IBurnable(address(TSEA)).burn(received);
        founderPool.onProtocolBurn(received, supplyBefore);

        lastFinalizedEpoch = k;
        lastTseaTick = tseaTick;
        lastTwapSet = true;

        emit EpochSettled(k, meanTick, spent, received, supplyBefore);
        _lock = 1;
    }

    /// @dev Arithmetic-mean tick of a cumulative tick delta over `window` seconds, rounded toward -infinity.
    function _meanTick(int56 deltaCum, uint256 window) internal pure returns (int24) {
        int256 d = int256(deltaCum);
        int256 w = int256(window);
        int256 t = d / w;
        if (d < 0 && d % w != 0) t -= 1;
        require(t >= type(int24).min && t <= type(int24).max, "TICK_RANGE");
        return int24(t);
    }

    /// @dev Clamp a TWAP tick to the single-sided LP range used for pricing and breaker baselines.
    function _clampTick(int24 tick) internal view returns (int24) {
        if (tick < tickLower) return tickLower;
        if (tick > tickUpper) return tickUpper;
        return tick;
    }

    /// @dev Quote amount of quoteToken for baseAmount of baseToken at tick (mirrors Uniswap OracleLibrary).
    function _quoteAtTick(int24 tick, uint256 baseAmount, address baseToken, address quoteToken)
        internal
        pure
        returns (uint256)
    {
        uint160 sqrtRatioX96 = TickMath.getSqrtRatioAtTick(tick);
        uint256 s = uint256(sqrtRatioX96);
        if (baseToken < quoteToken) {
            if (s <= type(uint128).max) {
                return Math.mulDiv(s * s, baseAmount, uint256(1) << 192);
            }
            uint256 ratioX128Out = Math.mulDiv(s, s, uint256(1) << 64);
            return Math.mulDiv(ratioX128Out, baseAmount, uint256(1) << 128);
        }
        if (s <= type(uint128).max) {
            return Math.mulDiv(baseAmount, uint256(1) << 192, s * s);
        }
        uint256 ratioX128In = Math.mulDiv(s, s, uint256(1) << 64);
        return Math.mulDiv(baseAmount, uint256(1) << 128, ratioX128In);
    }
}
