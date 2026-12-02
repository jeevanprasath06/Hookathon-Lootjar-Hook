// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { DecayMath } from "./libraries/DecayMath.sol";
import { LootVaultLib } from "./libraries/LootVaultLib.sol";
import { GachaEngine } from "./libraries/GachaEngine.sol";
import { TickMath } from "@uniswap/v4-core/src/libraries/TickMath.sol";

/// @notice Immutable, stateless surcharge and reward calculations for the hook.
contract DecayMathHelper {
    /// @notice Computes the integral-average surcharge rate in pips.
    /// @custom:economic-defense The continuous integral prevents splitting a trade to reduce tax.
    /// @custom:gas-asymmetry The curve applies identically regardless of network gas price.
    function averagePips(uint128 start, uint128 end, uint128 scale) external pure returns (uint24) {
        /*
         * Delegate continuous-integral surcharge averaging to the external helper so LootJarHook
         * stays within deployment bytecode limits while preserving identical anti-splitting math.
         */
        return DecayMath.averagePips(start, end, scale);
    }

    /// @notice Computes the canonical reward threshold for a streak and pity state.
    /// @custom:economic-defense The threshold is clamped by the canonical GachaEngine.
    /// @custom:gas-asymmetry The arithmetic applies identically on L1 and L2.
    function effectiveEpicThreshold(uint16 pityPoints, uint32 streak, bool quest) external pure returns (uint16) {
        /*
         * Offload clamped threshold calculation to keep the hook frame compact while enforcing the
         * canonical pity floor and quest shift limits.
         */
        return GachaEngine.effectiveEpicThreshold(pityPoints, streak, quest);
    }

    /// @notice Computes the canonical pity increment for a qualifying swap.
    /// @custom:economic-defense Pity accrual is proportional to the qualifying notional.
    /// @custom:gas-asymmetry The same notional guard applies on L1 and L2.
    function pityIncrement(uint128 notional, uint128 unit, uint32 streak, bool quest) external pure returns (uint16) {
        /*
         * Forward notional-weighted pity accrual to the canonical engine so dust trades earn zero
         * points and streak/quest multipliers remain consistent across hook and off-chain quotes.
         */
        return GachaEngine.pityIncrement(notional, unit, streak, quest);
    }

    /// @notice Computes the pity-adjusted Epic payout using the canonical vault math.
    /// @dev Stateless helper keeps the same rounding and cap as LootVaultLib.
    /// @custom:economic-defense The canonical pity-scaled multiplier bounds expected payout.
    /// @custom:gas-asymmetry The arithmetic bound applies on both L1 and low-cost L2 chains.
    function epicPayout(uint256 surchargeUsdc, uint16 epicThreshold) external pure returns (uint256) {
        /*
         * Delegate pity-adjusted Epic payout scaling so expected value stays bounded under the
         * 70% vault allocation regardless of how far pity has compressed the Epic threshold.
         */
        return LootVaultLib.epicPayout(surchargeUsdc, epicThreshold);
    }
    /// @notice Computes the same initial tick as the canonical Uniswap v4 TickMath library.
    /// @param sqrtPriceX96 Initial Q64.96 square-root pool price.
    function initialTick(uint160 sqrtPriceX96) external pure returns (int24) {
        /*
         * Convert the Q64.96 initialization price externally so the hook avoids embedding the
         * TickMath lookup tables directly inside its own contract bytecode.
         */
        return TickMath.getTickAtSqrtPrice(sqrtPriceX96);
    }
}
