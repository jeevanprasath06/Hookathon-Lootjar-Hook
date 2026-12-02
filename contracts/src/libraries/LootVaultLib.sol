// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { FullMath } from "@uniswap/v4-core/src/libraries/FullMath.sol";
import { LootJarConstants } from "../interfaces/ILootJarHook.sol";

/// @title LootVaultLib
/// @notice 70/30 split accounting, per-tier payout caps and vault-solvency helpers.
/// @author LootJar
/// @dev All amounts are raw 6-decimal USDC units. Every payout helper is a pure function so that
///      the hook can enforce the final `payout <= lootVaultUsdc` check in one place.
library LootVaultLib {
    /// @notice Splits incoming USDC into the LootVault and Curated LP Reserve.
    /// @param incoming Raw USDC amount received.
    /// @return toLootVault 70% share (rounded down).
    /// @return toLpReserve Remainder (30% share), so the two outputs always sum to `incoming`.
    function split(uint256 incoming) internal pure returns (uint256 toLootVault, uint256 toLpReserve) {
        /*
         * Allocate the rounded-down vault share first and give the remainder to the LP reserve.
         * The two values must sum exactly to incoming USDC.
         */
        toLootVault = FullMath.mulDiv(incoming, LootJarConstants.SPLIT_VAULT_BPS, LootJarConstants.BPS);
        toLpReserve = incoming - toLootVault;
    }

    /// @notice Rare payout: 50% of the surcharge actually collected on the qualifying swap.
    function rarePayout(uint256 surchargeUsdc) internal pure returns (uint256) {
        /*
         * Refund half of the swap's marked surcharge in USDC; integer division rounds down so
         * fractional dust stays inside the vault rather than over-crediting claims.
         */
        return surchargeUsdc / 2;
    }

    /// @notice Epic payout: 8.5x the surcharge actually collected, hard-capped at $500.
    /// @dev Option B canonical parameter: 8.5x base refund creates a ~7.55% safety cushion below
    ///      the 70% vault share, absorbing Token Jar liquidation discounts and DEX swap slippage.
    /// @custom:solvency-proof The multiplier applies to `surchargeUsdc`, never to the LP fee and never
    ///         to a notional that produced zero surcharge. A zero-surcharge swap therefore pays zero.
    function epicPayout(uint256 surchargeUsdc) internal pure returns (uint256) {
        /*
         * Scale the marked surcharge by 8.5x and cap at `MAX_EPIC_PAYOUT_USDC` ($500) so large
         * top-of-block trades cannot drain the vault from a single Epic hit.
         */
        uint256 payout = FullMath.mulDiv(surchargeUsdc, 85, 10);
        return payout > LootJarConstants.MAX_EPIC_PAYOUT_USDC ? LootJarConstants.MAX_EPIC_PAYOUT_USDC : payout;
    }

    /// @notice Pity-adjusted Epic payout that preserves the base house edge at every threshold.
    /// @dev A flat 8.5x multiplier is +EV once pity compresses the Epic band: at the 7990 floor,
    ///      Epic odds reach 20%. This function scales the 8.5x ceiling by
    ///      `(17990 - threshold) / (17 * (9990 - threshold))`,
    ///      which is exactly 1.0 at the 9490 base (8.5x) and 0.2941 at the 7990 floor (2.5x).
    ///      The resulting expected payout is exactly 0.6245x the surcharge at every threshold,
    ///      leaving a permanent 7.55% safety cushion below the 70% vault share.
    /// @param surchargeUsdc Surcharge actually collected on the qualifying swap.
    /// @param epicThreshold Effective Epic threshold in [7990, 9490].
    /// @custom:economic-defense Mathematical fix for the "clamped floor" EV trap: the 7990 clamp
    ///         preserves the Rare band, and this scaling formula preserves treasury solvency.
    function epicPayout(uint256 surchargeUsdc, uint16 epicThreshold) internal pure returns (uint256) {
        /*
         * Start from the 8.5x / $500-capped ceiling, then return immediately when no pity/quest
         * compression occurred (`epicThreshold >= 9490`) so baseline trades incur zero scaling loss.
         */
        uint256 ceiling = epicPayout(surchargeUsdc);
        if (epicThreshold >= LootJarConstants.PITY_THRESHOLD_EPIC_BASE) return ceiling;

        /*
         * Clamp below 7,990 and scale `ceiling` by `M(t) / 8.5 = (17990 - t) / (17 * (9990 - t))`
         * so expected Epic + Rare + Legendary value stays constant at 0.6245x surcharge.
         */
        uint256 threshold = epicThreshold < LootJarConstants.PITY_FLOOR_EPIC_CLAMP
            ? LootJarConstants.PITY_FLOOR_EPIC_CLAMP
            : epicThreshold;

        uint256 numerator = 17_990 - uint256(threshold);
        uint256 denominator = 17 * (9_990 - uint256(threshold));
        return FullMath.mulDiv(ceiling, numerator, denominator);
    }

    /// @notice Effective Epic multiplier in WAD (1e18 == 1x the collected surcharge).
    /// @dev 8.5e18 at the base, 2.5e18 at the 7990 floor. Used by tests and observability tooling.
    function epicMultiplierWad(uint16 epicThreshold) internal pure returns (uint256) {
        /*
         * Return the exact WAD-scaled multiplier `M(t) = (17990 - t) / (2 * (9990 - t))`, clamped
         * between 2.5x at the 7,990 floor and 8.5x at the 9,490 base threshold.
         */
        if (epicThreshold >= LootJarConstants.PITY_THRESHOLD_EPIC_BASE) return 85e17;
        uint256 threshold = epicThreshold < LootJarConstants.PITY_FLOOR_EPIC_CLAMP
            ? LootJarConstants.PITY_FLOOR_EPIC_CLAMP
            : epicThreshold;
        return FullMath.mulDiv(1e18, 17_990 - threshold, 2 * (9_990 - threshold));
    }

    /// @notice Legendary payout: 25% of the LootVault, capped at 100x the collected surcharge.
    /// @param vaultBalance Current unallocated LootVault balance.
    /// @param surchargeUsdc Surcharge actually collected on the qualifying swap.
    /// @return payout Uncapped-by-vault amount; the caller must additionally cap by `vaultBalance`.
    function legendaryPayout(uint256 vaultBalance, uint256 surchargeUsdc) internal pure returns (uint256) {
        /*
         * Bound the jackpot by the smaller of 25% of unallocated vault funds and 100x the swap's
         * marked surcharge so small wash trades cannot drain an accumulated treasury.
         */
        uint256 vaultShare = FullMath.mulDiv(vaultBalance, LootJarConstants.JACKPOT_VAULT_BPS, LootJarConstants.BPS);
        uint256 feeCap = surchargeUsdc * LootJarConstants.JACKPOT_FEE_MULTIPLIER;
        return vaultShare < feeCap ? vaultShare : feeCap;
    }

    /// @notice Caps a payout by the currently unallocated vault balance.
    /// @custom:solvency-proof After `min(payout, vault)`, the sum of all credited claims can never
    ///         exceed the USDC actually received and not yet donated.
    function capToVault(uint256 payout, uint256 vaultBalance) internal pure returns (uint256) {
        /*
         * Clamp every credit to available unallocated `lootVaultUsdc` so the sum of outstanding
         * claims can never exceed backing USDC even under concurrent or out-of-order claims.
         */
        return payout < vaultBalance ? payout : vaultBalance;
    }
}
