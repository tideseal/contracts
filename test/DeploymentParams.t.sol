// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {TickMath} from "../src/libraries/TickMath.sol";

/// @notice Spec v1.5 deployment parameters in both token orientations (TSEA = token0 with WBNB = token1,
///         and WBNB = token0 with TSEA = token1), mirroring the Rust generator tests on-chain.
///         BNB snapshot $458, FDV target $50,000 -> effective $49,808.29; active upper target
///         $10,000,000,000 (founder-approved 1 Jan 2027) -> effective $9,994,754,659.87; strike
///         108,751,725,172 wei per whole TSEA in both orientations. The earlier $250,000,000 upper
///         target (effective $249,635,084.13 at token0 tick -75150 / token1 tick 75150) is superseded.
contract DeploymentParamsTest is Test {
    uint256 internal constant STRIKE = 108_751_725_172;
    uint256 internal constant UPPER_STRIKE = 21_822_608_427_667_810;
    uint256 internal constant BNB_USD = 458;
    uint256 internal constant LAUNCH_TARGET_CENTS = 50_000 * 100;
    uint256 internal constant UPPER_TARGET_CENTS = 10_000_000_000 * 100;

    /// @dev WBNB wei per whole TSEA implied by a pool tick, normalized for both orientations.
    ///      This is exactly the strike-per-token quantity used by FounderPool.
    function _wbnbWeiPerTsea(bool tokenIsToken0, int24 poolTick) internal pure returns (uint256) {
        uint160 s = TickMath.getSqrtRatioAtTick(poolTick);
        uint256 sq = uint256(s) * uint256(s);
        if (tokenIsToken0) {
            // token0 = TSEA, token1 = WBNB: pool price (token1/token0) is WBNB wei per TSEA wei.
            return Math.mulDiv(sq, 1e18, uint256(1) << 192);
        }
        // token0 = WBNB, token1 = TSEA: pool price (token1/token0) is TSEA wei per WBNB wei; invert it.
        return Math.mulDiv(1e18, uint256(1) << 192, sq);
    }

    /// @dev FDV in USD cents for a 1,000,000,000 TSEA supply at the given WBNB strike and BNB $458.
    function _fdvUsdCents(uint256 strikeWei) internal pure returns (uint256) {
        return Math.mulDiv(strikeWei * 1_000_000_000, BNB_USD * 100, 1e18);
    }

    function test_Token0Orientation_TicksAndSqrtPrice() public pure {
        // TSEA = token0, WBNB = token1: range -160350..-38250, single-sided TSEA starts at tickLower.
        int24 tickLower = -160350;
        int24 tickUpper = -38250;
        int24 expectedTick = tickLower;

        assertEq(tickLower % 50, 0);
        assertEq(tickUpper % 50, 0);
        assertEq(
            uint256(TickMath.getSqrtRatioAtTick(expectedTick)), 26127488260606905400530315, "token0 launch sqrtPriceX96"
        );
        assertEq(
            uint256(TickMath.getSqrtRatioAtTick(tickUpper)), 11703962287703152863996140672, "token0 upper sqrtPriceX96"
        );
        assertEq(_wbnbWeiPerTsea(true, expectedTick), STRIKE, "token0 effective strike");
        assertEq(_wbnbWeiPerTsea(true, tickUpper), UPPER_STRIKE, "token0 upper strike");
    }

    function test_Token1Orientation_TicksAreCeilAlignedAndSqrtPriceMatches() public pure {
        // TSEA = token1, WBNB = token0: range 38250..160350, single-sided TSEA starts at tickUpper.
        int24 tickLower = 38250;
        int24 tickUpper = 160350;
        int24 expectedTick = tickUpper;

        assertEq(tickLower % 50, 0);
        assertEq(tickUpper % 50, 0);
        assertEq(
            uint256(TickMath.getSqrtRatioAtTick(expectedTick)),
            240248954387660391812425877369667,
            "token1 launch sqrtPriceX96"
        );
        assertEq(
            uint256(TickMath.getSqrtRatioAtTick(tickLower)), 536322792323225456441297406533, "token1 lower sqrtPriceX96"
        );

        // Pool price token1/token0 is TSEA per WBNB, so WBNB per TSEA inverts it.
        assertEq(_wbnbWeiPerTsea(false, expectedTick), STRIKE, "token1 effective strike");
        assertEq(_wbnbWeiPerTsea(false, tickLower), UPPER_STRIKE, "token1 upper strike");

        // Rounding the launch tick down by one spacing (160300) would make TSEA dearer and push FDV up.
        assertGt(_wbnbWeiPerTsea(false, expectedTick - 50), STRIKE, "tick-50 must be dearer");
        assertGt(_fdvUsdCents(_wbnbWeiPerTsea(false, expectedTick - 50)), LAUNCH_TARGET_CENTS, "FDV > $50k");
        // Rounding the range tick down by one spacing (38200) would push the upper FDV above target too.
        assertGt(_wbnbWeiPerTsea(false, tickLower - 50), UPPER_STRIKE, "tickLower-50 must be dearer");
        assertGt(_fdvUsdCents(_wbnbWeiPerTsea(false, tickLower - 50)), UPPER_TARGET_CENTS, "upper FDV > $10B");
    }

    function test_BothOrientations_EffectiveFdvRoundsDownToSameValues() public pure {
        uint256 strike0Launch = _wbnbWeiPerTsea(true, -160350);
        uint256 strike1Launch = _wbnbWeiPerTsea(false, 160350);
        assertEq(strike0Launch, STRIKE, "token0 launch strike");
        assertEq(strike1Launch, STRIKE, "token1 launch strike");
        assertEq(_fdvUsdCents(strike0Launch), _fdvUsdCents(strike1Launch), "launch FDV differs by orientation");
        assertEq(_fdvUsdCents(strike0Launch), 4_980_829, "effective launch FDV should be $49,808.29");
        assertLe(_fdvUsdCents(strike0Launch), LAUNCH_TARGET_CENTS, "launch FDV exceeds $50k target");
        assertGe(
            _fdvUsdCents(strike0Launch) * 1000, LAUNCH_TARGET_CENTS * 995, "launch FDV more than 0.5% below target"
        );

        uint256 strike0Upper = _wbnbWeiPerTsea(true, -38250);
        uint256 strike1Upper = _wbnbWeiPerTsea(false, 38250);
        assertEq(strike0Upper, UPPER_STRIKE, "token0 upper strike");
        assertEq(strike1Upper, UPPER_STRIKE, "token1 upper strike");
        assertEq(_fdvUsdCents(strike0Upper), _fdvUsdCents(strike1Upper), "upper FDV differs by orientation");
        assertEq(_fdvUsdCents(strike0Upper), 999_475_465_987, "effective upper FDV should be $9,994,754,659.87");
        assertLe(_fdvUsdCents(strike0Upper), UPPER_TARGET_CENTS, "upper FDV exceeds $10B target");
        assertGe(_fdvUsdCents(strike0Upper) * 1000, UPPER_TARGET_CENTS * 995, "upper FDV more than 0.5% below target");
    }
}
