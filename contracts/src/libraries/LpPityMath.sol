// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { FullMath } from "@uniswap/v4-core/src/libraries/FullMath.sol";

/// @title LpPityMath
/// @notice Fixed-point arithmetic for liquidity-backed pity credits.
/// @dev Credits use 18 decimals; USD values use the six decimal USDC representation.
library LpPityMath {
    uint256 internal constant WAD = 1e18;
    uint256 internal constant USDC_UNIT = 1e6;

    /// @notice Computes credits for an addition, rounding in favour of the protocol.
    /// @param valueUsdc Value of the actual liquidity principal in raw USDC units.
    /// @param rateWad Points per USD, with 18 decimals.
    /// @return creditWad Fractional pity points in 18-decimal units.
    /// @custom:economic-defense Rounding down prevents splitting deposits to create extra credit.
    /// @custom:gas-asymmetry The rounding invariant applies on both L1 and low-cost L2s.
    function credit(uint128 valueUsdc, uint128 rateWad) internal pure returns (uint256 creditWad) {
        /*
         * Convert USD-valued eligible liquidity into fixed-point credit at the configured rate.
         * The ledger stores fractional points so small additions are not lost to early rounding.
         */
        return FullMath.mulDiv(valueUsdc, rateWad, USDC_UNIT);
    }

    /// @notice Calculates the credit removed alongside part of a position's liquidity.
    /// @dev The caller must validate `removedLiquidity <= liquidityBefore` and nonzero denominator.
    /// @custom:economic-defense Rounding up prevents split withdrawals retaining excess credit.
    /// @custom:gas-asymmetry The rounding invariant applies independently of transaction cost.
    function debit(uint256 creditWad, uint128 removedLiquidity, uint128 liquidityBefore)
        internal
        pure
        returns (uint256)
    {
        /*
         * Remove credit in proportion to principal withdrawn, rounding conservatively. Splitting a
         * withdrawal must not leave more points than one equivalent removal.
         */
        if (removedLiquidity == 0 || creditWad == 0) return 0;
        assert(liquidityBefore != 0 && removedLiquidity <= liquidityBefore);
        if (removedLiquidity == liquidityBefore) return creditWad;
        return FullMath.mulDivRoundingUp(creditWad, removedLiquidity, liquidityBefore);
    }

    /// @notice Combines persistent LP points and swap-earned pity under the existing cap.
    function effective(uint16 swapPity, uint256 lpCreditWad, uint16 cap) internal pure returns (uint16) {
        /*
         * Combine whole swap pity with whole LP-backed points under the shared cap. Fractional LP
         * credit remains in the ledger until it reaches a full point.
         */
        uint256 lpPoints = lpCreditWad / WAD;
        if (swapPity >= cap || lpPoints >= uint256(cap) - swapPity) return cap;
        return uint16(uint256(swapPity) + lpPoints);
    }
}
