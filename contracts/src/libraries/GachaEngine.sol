// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarConstants } from "../interfaces/ILootJarHook.sol";

/// @title GachaEngine
/// @notice Pure probability, pity, streak and PRNG helpers for LootJar's consumer engine.
/// @author LootJar
/// @dev The engine deliberately exposes only pure functions so that the hook's storage writes and
///      external effects remain auditable in one place. All threshold arithmetic is bounded.
///
///      Canonical tier table (base, inclusive outcome counts):
///      Common    [0000, 7499]  75.00%
///      Rare      [7500, 9489]  19.90% (nominal 20.00%)
///      Epic      [9490, 9989]   5.00% (nominal 4.90%)
///      Legendary [9990, 9999]   0.10%
///
///      The Epic threshold is shifted down by pity, streak and quest bonuses, but is hard-clamped
///      at 7990. This preserves a minimum 4.90% Rare window ([7500, 7989]) and caps Epic at 20.00%.
library GachaEngine {
    /// @notice Resolves the effective Epic threshold.
    /// @param pityPoints Current pity points (0..20).
    /// @param currentStreak Current consecutive-day streak.
    /// @param questActive Whether the swap qualifies as an active-rebalance quest.
    /// @return threshold Effective Epic threshold in [7990, 9490].
    /// @custom:security-invariant `threshold >= PITY_FLOOR_EPIC_CLAMP (7990)` always holds.
    /// @custom:economic-defense Clamping at 7990 prevents Epic from swallowing Rare. Because Epic
    ///         odds then reach 20.00%, the hook also applies the pity-adjusted multiplier in
    ///         `LootVaultLib.epicPayout`, keeping the expected payout at 0.6245x the surcharge
    ///         (7.55% cushion below the 70% vault share) at every threshold.
    function effectiveEpicThreshold(uint16 pityPoints, uint32 currentStreak, bool questActive)
        internal
        pure
        returns (uint16 threshold)
    {
        /*
         * Sum pity, streak, and quest reductions, then cap the total reduction before subtracting
         * from `PITY_THRESHOLD_EPIC_BASE` so subtraction never underflows and Rare stays open.
         */
        uint256 shift = uint256(pityPoints) * LootJarConstants.PITY_SHIFT_PER_POINT;
        shift += streakShift(currentStreak);
        if (questActive) shift += LootJarConstants.QUEST_SHIFT;

        if (shift > LootJarConstants.MAX_PITY_THRESHOLD_REDUCTION) {
            shift = LootJarConstants.MAX_PITY_THRESHOLD_REDUCTION;
        }

        // shift is capped at 1,500 above, so this downcast is exact.
        // forge-lint: disable-next-line(unsafe-typecast)
        threshold = LootJarConstants.PITY_THRESHOLD_EPIC_BASE - uint16(shift);
        /*
         * Enforce the 7,990 floor independently so Epic odds never exceed 20% or swallow Rare.
         */
        if (threshold < LootJarConstants.PITY_FLOOR_EPIC_CLAMP) {
            threshold = LootJarConstants.PITY_FLOOR_EPIC_CLAMP;
        }
    }

    /// @notice Returns the Epic-threshold reduction granted by a streak.
    /// @dev Week-1 (7d), month-1 (30d) and God-tier (60d) breakpoints follow the loyalty ladder.
    function streakShift(uint32 currentStreak) internal pure returns (uint16) {
        /*
         * Step through the 60d, 30d, and 7d loyalty tiers in descending order so only the
         * highest achieved milestone grants an Epic-threshold shift.
         */
        if (currentStreak >= 60) return 1_200;
        if (currentStreak >= 30) return 1_000;
        if (currentStreak >= 7) return 300;
        return 0;
    }

    /// @notice Returns the pity-accrual multiplier for a streak, in basis points.
    function pityMultiplierBps(uint32 currentStreak) internal pure returns (uint256) {
        /*
         * Map streak milestones onto pity-accrual multipliers (2.5x at 60d, 2.0x at 30d, 1.25x at
         * 7d, 1.0x baseline) so consistent daily users recover Epic odds faster after Common runs.
         */
        if (currentStreak >= 60) return 25_000;
        if (currentStreak >= 30) return 20_000;
        if (currentStreak >= 7) return 12_500;
        return 10_000;
    }

    /// @notice Computes the pity increment for one qualifying swap.
    /// @param notionalUsdc Swap notional in raw 6-decimal USDC units.
    /// @param baseVolumeUnit Raw USDC volume required for one pity point (30e6).
    /// @param currentStreak Current streak (drives the pity multiplier).
    /// @param questActive Whether the quest doubles the accrual.
    /// @return increment Pity points to add (0 if below one base unit).
    /// @custom:security-invariant Dust swaps cannot farm pity: `increment` is proportional to
    ///         `notionalUsdc / baseVolumeUnit`, so a sub-unit trade contributes zero.
    function pityIncrement(uint256 notionalUsdc, uint128 baseVolumeUnit, uint32 currentStreak, bool questActive)
        internal
        pure
        returns (uint16 increment)
    {
        /*
         * Require at least one full `baseVolumeUnit` of executed notional so repeated sub-unit
         * trades earn zero points, then apply the 2x quest boost and streak multiplier with a
         * 1-point minimum floor once a full unit was traded.
         */
        if (baseVolumeUnit == 0) return 0;
        uint256 units = notionalUsdc / uint256(baseVolumeUnit);
        if (units == 0) return 0;
        if (questActive) units *= 2;
        units = (units * pityMultiplierBps(currentStreak)) / LootJarConstants.BPS;
        if (units == 0) units = 1;
        /*
         * Saturate at `type(uint16).max` before narrowing; the hook enforces `PITY_CAP` afterwards.
         */
        if (units > type(uint16).max) units = type(uint16).max;
        // units is explicitly capped at the uint16 maximum above.
        // forge-lint: disable-next-line(unsafe-typecast)
        increment = uint16(units);
    }

    /// @notice Resolves a roll into a tier using the effective Epic threshold.
    /// @param outcome Uniform outcome in [0, 9999].
    /// @param epicThreshold Effective Epic threshold in [7990, 9490].
    function resolveTier(uint16 outcome, uint16 epicThreshold) internal pure returns (uint8 tier) {
        /*
         * Resolve the highest outcome bands first so Legendary cannot be swallowed by a shifted
         * Epic boundary. Rare remains reachable below the clamped Epic threshold.
         */
        if (outcome >= LootJarConstants.LEGENDARY_START) return LootJarConstants.TIER_LEGENDARY;
        if (outcome >= epicThreshold) return LootJarConstants.TIER_EPIC;
        if (outcome >= LootJarConstants.RARE_START) return LootJarConstants.TIER_RARE;
        return LootJarConstants.TIER_COMMON;
    }

    /// @notice Reduces a 256-bit entropy seed to a uniform-looking roll in [0, 9999].
    /// @dev The hook supplies entropy derived from a fixed commit-block hash for every roll.
    ///      This is not a VRF: block producers can influence block hashes. Payouts are bounded;
    ///      the economics of manipulation depend on chain conditions and reward value.
    function roll(uint256 seed) internal pure returns (uint16) {
        // The modulus is 10,000, so the result always fits uint16.
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint16(seed % LootJarConstants.ROLL_MODULUS);
    }
}
