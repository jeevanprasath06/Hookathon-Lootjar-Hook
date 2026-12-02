// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId } from "@uniswap/v4-core/src/types/PoolId.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { BalanceDelta } from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import { SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { LootJarConstants } from "../interfaces/ILootJarHook.sol";
import { PricingLib } from "./PricingLib.sol";

/// @title SwapTaxLib
/// @notice Separates the executed-swap tax basis from the liquidity-gated reward basis.
/// @author LootJar
/// @dev F-02/F-03 fix:
///      - The tax/decay notional is derived from the **actual executed** token amount, without the
///        reward depth gates. A shallow Tier 1 pool or a quote-specified Tier 2/3 swap therefore
///        cannot disable the surcharge or stop `blockVolume` from advancing.
///      - The reward notional reuses that value only after the separate liquidity gate passes, so
///        shallow/unanchored pools still earn zero rewards.
///      - Tier 2/3 always meters the configured base-token leg. If the quote token was specified,
///        the base token is the unspecified output/input; using it closes the one-directional tax
///        bypass and lets the collected base token be valued for the cash basis.
library SwapTaxLib {
    /// @notice Per-pool pricing route packed into one memory pointer to keep the hook frame shallow.
    struct Route {
        uint8 pricingTier;
        uint8 baseTokenIndex;
        PoolId benchmarkPoolId;
        Currency baseToken;
    }

    /// @notice Computes the executed USDC notional used for surcharge and block-volume accrual.
    /// @param ctx Immutable pricing context (manager, USDC, WETH, WETH/USDC key, benchmark floor).
    /// @param key Pool key of the target pool.
    /// @param params Swap parameters (specified amount and direction).
    /// @param delta Actual executed balance delta for the swap.
    /// @param route Configured tier, base-token side/id and base token for the target pool.
    /// @param preSqrtPriceX96 Pre-swap pool price, used for Tier 1 conversion.
    /// @return notionalUsdc Executed USDC notional, or 0 for a disqualified/unpriceable swap.
    /// @custom:security-invariant The tax basis never returns zero solely because a reward depth
    ///         gate failed. It uses the actual executed delta, not the requested amount.
    /// @custom:economic-defense `blockVolume` and the decay interval always advance on taxable
    ///         swaps, so a shallow pool cannot reset the top-of-block surcharge for free.
    /// @custom:gas-asymmetry One conversion plus the existing `getSlot0`/`getLiquidity` calls; the
    ///         guard is a block-state/tax basis separation, not a gas-price assumption, so it is
    ///         equally effective on low-fee L2s.
    function taxNotionalUsdc(
        PricingLib.PricingContext memory ctx,
        PoolKey calldata key,
        SwapParams calldata params,
        BalanceDelta delta,
        Route memory route,
        uint160 preSqrtPriceX96
    ) internal view returns (uint256) {
        /*
         * Skip only disqualified pools or zero-size swaps, then locate the specified leg from the
         * sign of `amountSpecified` and `zeroForOne` and take its executed magnitude from `delta`.
         */
        uint8 pricingTier = route.pricingTier;
        if (pricingTier == LootJarConstants.TIER_DISQUALIFIED || params.amountSpecified == 0) {
            return 0;
        }

        bool specifiedIsCurrency0 = (params.amountSpecified < 0) == params.zeroForOne;
        int128 specifiedDelta = specifiedIsCurrency0 ? delta.amount0() : delta.amount1();
        uint256 specifiedAmount = _absInt128(specifiedDelta);
        if (specifiedAmount == 0) return 0;

        Currency specified = specifiedIsCurrency0 ? key.currency0 : key.currency1;

        /*
         * Tier 1 converts the executed specified leg at the pre-swap pool price without checking
         * depth floors, ensuring shallow USDC pools still settle surcharges and advance `blockVolume`.
         */
        if (pricingTier == LootJarConstants.TIER_DIRECT_USD) {
            return PricingLib.valueInUsdcAtPrice(key, specified, specifiedAmount, ctx.usdc, preSqrtPriceX96);
        }

        if (pricingTier != LootJarConstants.TIER_ANCHOR_USD && pricingTier != LootJarConstants.TIER_ANCHOR_WETH) {
            return 0;
        }

        /*
         * Tier 2/3 always meters the configured base-token leg regardless of whether the user
         * specified the base or quote side, closing the quote-specified one-directional tax bypass.
         */
        Currency unspecified = specifiedIsCurrency0 ? key.currency1 : key.currency0;
        Currency baseToken = route.baseToken;
        uint256 baseAmount;
        if (specified == baseToken) {
            baseAmount = specifiedAmount;
        } else if (unspecified == baseToken) {
            int128 unspecifiedDelta = specifiedIsCurrency0 ? delta.amount1() : delta.amount0();
            baseAmount = _absInt128(unspecifiedDelta);
        } else {
            return 0;
        }

        /*
         * Value the executed base amount with `requireLiquidity = false` so even a temporarily
         * thin benchmark still collects surcharge and advances the decay curve.
         */
        return PricingLib.baseAmountNotionalUsdc(
            ctx, baseAmount, pricingTier, route.baseTokenIndex, route.benchmarkPoolId, false
        );
    }

    /// @notice Returns the reward notional: the tax notional only when the reward route is liquid.
    /// @dev This keeps `<minQualifyingSwap` and shallow-benchmark pools at zero rewards without
    ///      touching tax settlement. `rewardEligible` carries the Tier 1 USD-depth decision from
    ///      `beforeSwap`; the raw-liquidity/benchmark gate is re-checked here.
    /// @custom:security-invariant Rewards require both the pre-swap eligibility flag and the current
    ///         route liquidity gate. A thin benchmark can be taxed but cannot mint reward entitlements.
    /// @custom:economic-defense Reusing the tax notional avoids a second price conversion and keeps
    ///         the tax and reward bases identical for an eligible swap.
    function rewardNotional(
        PricingLib.PricingContext memory ctx,
        PoolId poolId,
        Route memory route,
        uint128 taxNotional,
        bool rewardEligible
    ) internal view returns (uint128) {
        /*
         * Apply pricing-route liquidity checks only to rewards. The tax notional and decay
         * accumulator are already independent of this gate.
         */
        if (!rewardEligible || taxNotional == 0) return 0;
        if (!PricingLib.liquidityOk(ctx, route.pricingTier, poolId, route.benchmarkPoolId)) return 0;
        return taxNotional;
    }

    /// @notice Returns true when the swap's own price move is within the cash-impact bound.
    /// @dev Impact gates the cash/reward basis only; tax has already been metered.
    /// @custom:security-invariant The bound is applied to the pre/post sqrt prices of this swap,
    ///         not to an external spot, so it cannot be satisfied by moving a benchmark.
    function impactOk(uint160 preSqrtPriceX96, uint160 postSqrtPriceX96) internal pure returns (bool) {
        /*
         * Compare pre- and post-swap square-root prices before allowing cash value. A swap that
         * moves its own pool excessively cannot use the same move to enlarge a payout basis.
         */
        if (preSqrtPriceX96 == 0) return false;
        uint256 diff = preSqrtPriceX96 > postSqrtPriceX96
            ? uint256(preSqrtPriceX96 - postSqrtPriceX96)
            : uint256(postSqrtPriceX96 - preSqrtPriceX96);
        return diff * 10_000 <= uint256(preSqrtPriceX96) * LootJarConstants.MAX_PRICE_IMPACT_BPS;
    }

    /// @dev Absolute value of an int128 without overflowing at `type(int128).min`.
    function _absInt128(int128 value) private pure returns (uint256) {
        // forge-lint: disable-next-line(unsafe-typecast)
        if (value >= 0) return uint256(uint128(value));
        unchecked {
            // forge-lint: disable-next-line(unsafe-typecast)
            return uint256(uint128(-(value + 1))) + 1;
        }
    }
}
