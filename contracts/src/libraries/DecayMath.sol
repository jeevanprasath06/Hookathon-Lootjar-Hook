// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { FullMath } from "@uniswap/v4-core/src/libraries/FullMath.sol";

/// @title DecayMath
/// @notice Continuous closed-form exponential decay surcharge math for the LootJar Swap Shield.
/// @author LootJar
/// @dev Implements
///      `S(v) = S_max * 2^(-v / V0)` and its exact integral
///      `∫[v1,v2] S(v) dv = S_max * V0 / ln(2) * (2^(-v1/V0) - 2^(-v2/V0))`.
///
///      The integral is additive by construction:
///      `Fee(a,c) == Fee(a,b) + Fee(b,c)`. This is the mathematical anti-splitting guarantee:
///      an arbitrageur cannot obtain a discount by splitting one trade into N micro-swaps.
///
///      All volumes are native 6-decimal USDC units. The returned integral is in raw USDC units.
///      The 2^x implementation uses a WAD (1e18) fixed-point Taylor series for the fractional part
///      and an exact right-shift for the integer power of two.
library DecayMath {
    /// @notice 1e18 fixed-point scale.
    uint256 internal constant WAD = 1e18;
    /// @notice ln(2) scaled by 1e18.
    uint256 internal constant LN2_WAD = 693_147_180_559_945_309;
    /// @notice Peak surcharge in Uniswap pips (3.00% = 30,000 pips).
    uint256 internal constant S_MAX_PIPS = 30_000;
    /// @notice Pips per unit fraction (1e-6).
    uint256 internal constant PIPS = 1e6;
    /// @notice Beyond 2^-60 the decay term is numerically irrelevant (< 1e-18).
    uint256 internal constant MAX_EXPONENT = 60;

    /// @notice Computes the exact continuous-integral surcharge for a volume interval.
    /// @param v1 Cumulative intra-block volume before the trade (raw USDC units).
    /// @param v2 Cumulative intra-block volume after the trade (raw USDC units).
    /// @param v0 Decay half-life volume constant (raw USDC units).
    /// @return surchargeUsdc Integral surcharge in raw USDC units, rounded up.
    /// @custom:security-invariant The integral is strictly additive over adjacent intervals.
    /// @custom:economic-defense Rounding is always up, so split trades can never pay less than the
    ///         mathematically equivalent aggregate trade.
    function integralSurcharge(uint128 v1, uint128 v2, uint128 v0) internal pure returns (uint256 surchargeUsdc) {
        /*
         * Short-circuit zero-width intervals or unconfigured half-life scales before computing
         * exponentials, then evaluate start and end decay factors over the executed interval.
         */
        if (v2 <= v1 || v0 == 0) return 0;

        uint256 startDecay = exp2Neg(v1, v0);
        uint256 endDecay = exp2Neg(v2, v0);
        if (startDecay <= endDecay) return 0;

        /*
         * Compute `S_max * V0 * (2^(-v1/V0) - 2^(-v2/V0)) / (ln(2) * 1e6)` with ceiling rounding
         * so splitting one swap into N sub-swaps never pays less than the aggregate trade.
         */
        uint256 numerator = S_MAX_PIPS * uint256(v0) * (startDecay - endDecay);
        uint256 denominator = LN2_WAD * PIPS;
        surchargeUsdc = (numerator + denominator - 1) / denominator;
    }

    /// @notice Computes the volume-weighted average surcharge rate for an interval, in pips.
    /// @dev `averagePips = integralSurcharge / (v2 - v1)`, rounded up and capped at S_max.
    ///      The hook applies this rate to the unspecified swap leg. For USDC-denominated legs this
    ///      is exactly the integral; for the volatile leg it is the equivalent percentage rate.
    /// @param v1 Cumulative intra-block volume before the trade.
    /// @param v2 Cumulative intra-block volume after the trade.
    /// @param v0 Decay half-life volume constant.
    /// @return pips Average surcharge in Uniswap pips (1e-6), capped at 30,000.
    function averagePips(uint128 v1, uint128 v2, uint128 v0) internal pure returns (uint24 pips) {
        /*
         * Convert the USDC integral surcharge into a volume-weighted fee rate in pips, rounding
         * up and clamping at `S_MAX_PIPS` so ceiling rounding on tiny intervals stays bounded.
         */
        if (v2 <= v1) return 0;
        uint256 integral = integralSurcharge(v1, v2, v0);
        uint256 delta = uint256(v2) - uint256(v1);
        uint256 average = (integral * PIPS + delta - 1) / delta;
        if (average > S_MAX_PIPS) average = S_MAX_PIPS;
        // average is capped at 30,000 pips, far below the uint24 maximum.
        // forge-lint: disable-next-line(unsafe-typecast)
        pips = uint24(average);
    }

    /// @notice Computes `2^(-v / v0)` in WAD fixed-point.
    /// @param v Volume (raw units).
    /// @param v0 Half-life constant (raw units).
    /// @return decay WAD-scaled decay factor in [0, 1e18].
    function exp2Neg(uint256 v, uint256 v0) internal pure returns (uint256 decay) {
        /*
         * Clamp exponents beyond `MAX_EXPONENT` (2^-60 < 1e-18) to zero, then split `v / v0` into
         * integer and fractional parts so `2^(-x) = e^(-frac * ln(2)) >> int` stays exact.
         */
        if (v == 0 || v0 == 0) return WAD;
        uint256 exponentWad = FullMath.mulDiv(v, WAD, v0);
        if (exponentWad >= MAX_EXPONENT * WAD) return 0;

        uint256 integerPart = exponentWad / WAD;
        uint256 fractionalPart = exponentWad % WAD;
        uint256 fractionalExp = expNegWad(FullMath.mulDiv(fractionalPart, LN2_WAD, WAD));

        /*
         * Divide by `2^integerPart` via bit-shift; `integerPart < 60` guarantees no shift overflow.
         */
        decay = fractionalExp >> integerPart;
    }

    /// @notice Approximates `e^(-y)` in WAD for `0 <= y <= ln(2)`.
    /// @dev 12-term alternating Taylor series. Maximum truncation error is < 2e-12.
    function expNegWad(uint256 y) internal pure returns (uint256 sum) {
        /*
         * Accumulate the 12-term alternating Taylor series `sum((-y)^i / i!)` for `0 <= y <= ln(2)`.
         * Alternating signs keep truncation error below 2e-12 without lookup tables.
         */
        uint256 term = WAD;
        sum = WAD;
        for (uint256 i = 1; i <= 12; ++i) {
            term = FullMath.mulDiv(term, y, WAD) / i;
            if ((i & 1) == 1) {
                sum -= term;
            } else {
                sum += term;
            }
        }
    }
}
