// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId } from "@uniswap/v4-core/src/types/PoolId.sol";
import { Currency, CurrencyLibrary } from "@uniswap/v4-core/src/types/Currency.sol";
import { StateLibrary } from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import { FullMath } from "@uniswap/v4-core/src/libraries/FullMath.sol";
import { LootJarConstants } from "../interfaces/ILootJarHook.sol";

/// @title PricingLib
/// @notice Liquidity-gated USDC notional valuation for LootJar's reward engine.
/// @author LootJar
/// @dev Valuation is a strict three-tier cascade:
///      Tier 1 `DIRECT_USD`  : the pool itself contains canonical USDC. No external lookup.
///      Tier 2 `ANCHOR_USD`  : the base token is paired with USDC in a pre-registered benchmark pool.
///      Tier 3 `ANCHOR_WETH` : the base token is paired with WETH, then WETH is priced in USDC.
///      Tier 0 `DISQUALIFIED`: no verified route -> notional 0, zero pity, zero rolls, zero streak.
///
///      The tier is resolved once at `authorizePool` / `setPoolPricing`, so routine swaps perform
///      at most two `extsload` calls and never run an unbounded route search.
///
///      The notional is expressed in raw 6-decimal USDC units. When the specified swap leg is the
///      non-USDC token, its amount is converted at the pre-swap price. This is a volume-metering
///      approximation, not an oracle: it is used for reward gating and for the decay-tax basis,
///      never for custody or user settlement. `SwapTaxLib` keeps the ungated tax basis separate
///      from the liquidity-gated reward basis.
library PricingLib {
    using StateLibrary for IPoolManager;

    /// @notice Immutable valuation context shared by every pool.
    struct PricingContext {
        IPoolManager manager;
        Currency usdc;
        Currency weth;
        PoolKey wethUsdcKey;
        uint128 minBenchmarkLiquidity;
    }

    /// @notice One swap's pricing inputs, grouped to keep the internal call frame shallow.
    struct TradeContext {
        PoolKey key;
        int256 amountSpecified;
        bool zeroForOne;
        uint8 pricingTier;
        uint8 baseTokenIndex;
        PoolId benchmarkPoolId;
        Currency baseToken;
    }

    /// @notice Classifies a pool as Tier 1 when USDC is one of its currencies; otherwise Tier 0.
    /// @dev Tier 2/3 must be configured explicitly by the owner because they require a benchmark
    ///      route that cannot be inferred safely from the pool key alone.
    function classify(PoolKey memory key, Currency usdc)
        internal
        pure
        returns (uint8 pricingTier, uint8 baseTokenIndex)
    {
        /*
         * Auto-admit pools paired directly with canonical USDC into Tier 1; non-USDC pools start
         * as disqualified until governance explicitly binds a reviewed Tier 2 or Tier 3 benchmark.
         */
        if (key.currency0 == usdc || key.currency1 == usdc) {
            return (LootJarConstants.TIER_DIRECT_USD, 0);
        }
        return (LootJarConstants.TIER_DISQUALIFIED, 0);
    }

    /// @notice Tier 1-only valuation entry point that avoids loading the Tier 3 context.
    /// @dev Used by the hook for the common direct-USDC path, saving the WETH/USDC key SLOADs.
    function directUsdNotional(
        IPoolManager manager,
        PoolKey memory key,
        int256 amountSpecified,
        bool zeroForOne,
        Currency usdc,
        uint128 minLiquidity
    ) internal view returns (uint256) {
        /*
         * Enforce active liquidity and guard against `int256.min` negation overflow before deriving
         * the specified side from `(amountSpecified < 0) == zeroForOne` and valuing against USDC.
         */
        if (amountSpecified == 0) return 0;
        if (!_hasLiquidity(manager, key.toId(), minLiquidity)) return 0;

        if (amountSpecified == type(int256).min) return 0;
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 amount = amountSpecified < 0 ? uint256(-amountSpecified) : uint256(amountSpecified);
        if (amount == 0) return 0;

        bool specifiedIsCurrency0 = (amountSpecified < 0) == zeroForOne;
        Currency specified = specifiedIsCurrency0 ? key.currency0 : key.currency1;
        return _directUsdNotional(manager, key, specified, amount, usdc);
    }

    /// @notice Tier 1 valuation using a caller-supplied pre-swap price.
    /// @dev The hook snapshots `sqrtPriceX96` before the swap so the executed notional is not
    ///      valued at a price the swap itself moved.
    function directUsdNotional(
        IPoolManager manager,
        PoolKey memory key,
        int256 amountSpecified,
        bool zeroForOne,
        Currency usdc,
        uint160 sqrtPriceX96,
        uint128 minLiquidity
    ) internal view returns (uint256) {
        /*
         * Guard liquidity, zero price, and `int256.min` before converting the specified leg at
         * the caller-supplied pre-swap `sqrtPriceX96` so the swap cannot inflate its own basis.
         */
        if (amountSpecified == 0 || sqrtPriceX96 == 0) return 0;
        if (!_hasLiquidity(manager, key.toId(), minLiquidity)) return 0;

        if (amountSpecified == type(int256).min) return 0;
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 amount = amountSpecified < 0 ? uint256(-amountSpecified) : uint256(amountSpecified);
        if (amount == 0) return 0;

        bool specifiedIsCurrency0 = (amountSpecified < 0) == zeroForOne;
        Currency specified = specifiedIsCurrency0 ? key.currency0 : key.currency1;
        return _directUsdNotionalAtPrice(key, specified, amount, usdc, sqrtPriceX96);
    }

    /// @notice Returns the raw-liquidity gate for a pool's reward route.
    /// @dev Tier 1 checks its own pool; Tier 2 checks the token/USDC benchmark; Tier 3 checks both
    ///      the token/WETH benchmark and the registered WETH/USDC pool. This gate is deliberately
    ///      separate from tax settlement: a failed gate zeroes rewards/cash, not the surcharge.
    /// @custom:security-invariant Callers MUST NOT use this gate to skip the tax or block-volume
    ///         advancement; it answers only whether the reward route is liquid enough to mint.
    /// @custom:economic-defense Separating liquidity from tax prevents a shallow pool from getting a
    ///         free decay reset while still keeping wash-trading rewards at zero.
    function liquidityOk(PricingContext memory ctx, uint8 pricingTier, PoolId poolId, PoolId benchmarkPoolId)
        internal
        view
        returns (bool)
    {
        /*
         * Check the liquidity of every benchmark hop required by the reward route. This function
         * is deliberately excluded from tax metering so a thin benchmark cannot exempt surcharge
         * collection.
         */
        if (pricingTier == LootJarConstants.TIER_DIRECT_USD) {
            return _hasLiquidity(ctx.manager, poolId, ctx.minBenchmarkLiquidity);
        }
        if (pricingTier == LootJarConstants.TIER_ANCHOR_USD) {
            return _hasLiquidity(ctx.manager, benchmarkPoolId, ctx.minBenchmarkLiquidity);
        }
        if (pricingTier == LootJarConstants.TIER_ANCHOR_WETH) {
            return _hasLiquidity(ctx.manager, benchmarkPoolId, ctx.minBenchmarkLiquidity)
                && _hasLiquidity(ctx.manager, ctx.wethUsdcKey.toId(), ctx.minBenchmarkLiquidity);
        }
        return false;
    }

    /// @notice Values an actual executed base-token amount through the configured Tier 2/3 route.
    /// @param ctx Immutable valuation context.
    /// @param baseAmount Actual base-token amount in raw token units.
    /// @param pricingTier Tier 2 or Tier 3.
    /// @param baseTokenIndex Benchmark side holding the base token.
    /// @param benchmarkPoolId Tier 2: token/USDC; Tier 3: token/WETH.
    /// @param requireLiquidity When true, returns 0 unless the route passes `liquidityOk`.
    /// @return notionalUsdc USDC notional in raw 6-decimal units.
    /// @custom:security-invariant The tax path passes `requireLiquidity = false` so an executed swap
    ///         is always metered, while reward/cash paths pass `true` so shallow benchmarks cannot
    ///         create reward entitlements.
    /// @custom:economic-defense Base-token valuation is one conversion shared by both swap
    ///         directions; this is what closes the quote-specified Tier 2/3 tax bypass.
    function baseAmountNotionalUsdc(
        PricingContext memory ctx,
        uint256 baseAmount,
        uint8 pricingTier,
        uint8 baseTokenIndex,
        PoolId benchmarkPoolId,
        bool requireLiquidity
    ) internal view returns (uint256) {
        /*
         * Short-circuit zero base amounts before choosing the benchmark hop; callers pass
         * `requireLiquidity = false` for tax metering and `true` for reward/LP valuation.
         */
        if (baseAmount == 0) return 0;

        /*
         * Tier 2 converts `baseToken` directly to USDC through the token/USDC benchmark pool,
         * optionally gating on `minBenchmarkLiquidity` when pricing rewards or LP positions.
         */
        if (pricingTier == LootJarConstants.TIER_ANCHOR_USD) {
            if (requireLiquidity && !_hasLiquidity(ctx.manager, benchmarkPoolId, ctx.minBenchmarkLiquidity)) {
                return 0;
            }
            return baseTokenIndex == 0
                ? _convert0To1(ctx.manager, benchmarkPoolId, baseAmount)
                : _convert1To0(ctx.manager, benchmarkPoolId, baseAmount);
        }

        /*
         * Tier 3 performs a two-hop valuation (baseToken -> WETH via benchmark, then WETH -> USDC
         * via the registered canonical WETH/USDC pool), gating both hops when `requireLiquidity` holds.
         */
        if (pricingTier == LootJarConstants.TIER_ANCHOR_WETH) {
            if (
                requireLiquidity
                    && (!_hasLiquidity(ctx.manager, benchmarkPoolId, ctx.minBenchmarkLiquidity)
                        || !_hasLiquidity(ctx.manager, ctx.wethUsdcKey.toId(), ctx.minBenchmarkLiquidity))
            ) return 0;

            uint256 wethAmount = baseTokenIndex == 0
                ? _convert0To1(ctx.manager, benchmarkPoolId, baseAmount)
                : _convert1To0(ctx.manager, benchmarkPoolId, baseAmount);
            return _wethToUsdc(ctx.manager, ctx.wethUsdcKey, ctx.weth, wethAmount);
        }

        return 0;
    }

    /// @notice Resolves the USDC notional of a swap for reward gating.
    /// @param ctx Immutable valuation context.
    /// @param key Pool key of the swapping pool.
    /// @param amountSpecified Signed swap amount (negative = exact input, positive = exact output).
    /// @param zeroForOne Swap direction.
    /// @param pricingTier Configured tier for this pool.
    /// @param baseTokenIndex Benchmark side that holds the priced base token (Tier 2/3).
    /// @param benchmarkPoolId Registered benchmark pool (Tier 2: token/USDC, Tier 3: token/WETH).
    /// @param baseToken The configured base token of the target pool (Tier 2/3).
    /// @return notionalUsdc USDC notional in raw 6-decimal units, or 0 when disqualified.
    /// @custom:economic-defense Unanchored exotic pools are assigned notional 0. An attacker can
    ///         wash-trade worthless tokens indefinitely and still receive zero pity, zero streak and
    ///         zero rolls, so the USDC vault cannot be syphoned through synthetic volume.
    /// @custom:security-invariant Tier 2/3 only values the leg that actually is the configured base
    ///         token. The other leg returns zero rather than being priced at the wrong token's rate.
    function tradeNotionalUsdc(
        PricingContext memory ctx,
        PoolKey memory key,
        int256 amountSpecified,
        bool zeroForOne,
        uint8 pricingTier,
        uint8 baseTokenIndex,
        PoolId benchmarkPoolId,
        Currency baseToken
    ) internal view returns (uint256) {
        /*
         * Select the pool tier before applying any benchmark conversion. A missing route or failed
         * liquidity gate yields zero reward notional.
         */
        return _tradeNotional(
            ctx,
            TradeContext({
                key: key,
                amountSpecified: amountSpecified,
                zeroForOne: zeroForOne,
                pricingTier: pricingTier,
                baseTokenIndex: baseTokenIndex,
                benchmarkPoolId: benchmarkPoolId,
                baseToken: baseToken
            })
        );
    }

    /// @dev Computes the raw 6-decimal USDC notional of a swap from its specified side and pricing tier.
    ///      Tier 1 uses the pool's own spot price (guarded by `minBenchmarkLiquidity`); Tier 2/3 require
    ///      the specified token to match `swap.baseToken` and price it through the benchmark route.
    function _tradeNotional(PricingContext memory ctx, TradeContext memory swap) private view returns (uint256) {
        /*
         * Reject disqualified tiers, zero amounts, and `int256.min` before extracting the
         * specified currency from `(amountSpecified < 0) == zeroForOne`.
         */
        if (swap.pricingTier == LootJarConstants.TIER_DISQUALIFIED || swap.amountSpecified == 0) return 0;

        if (swap.amountSpecified == type(int256).min) return 0;
        // amount is a pool-bounded swap delta; the min-int guard makes the negation exact.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 amount = swap.amountSpecified < 0 ? uint256(-swap.amountSpecified) : uint256(swap.amountSpecified);
        if (amount == 0) return 0;

        bool specifiedIsCurrency0 = (swap.amountSpecified < 0) == swap.zeroForOne;
        Currency specified = specifiedIsCurrency0 ? swap.key.currency0 : swap.key.currency1;

        /*
         * Tier 1 prices directly against USDC once active pool liquidity clears `minBenchmarkLiquidity`.
         * Tier 2/3 values only swaps whose specified token matches the configured `baseToken`.
         */
        if (swap.pricingTier == LootJarConstants.TIER_DIRECT_USD) {
            if (!_hasLiquidity(ctx.manager, swap.key.toId(), ctx.minBenchmarkLiquidity)) return 0;
            return _directUsdNotional(ctx.manager, swap.key, specified, amount, ctx.usdc);
        }
        if (!(specified == swap.baseToken)) return 0;
        if (swap.pricingTier == LootJarConstants.TIER_ANCHOR_USD) {
            return _anchorUsdNotional(ctx, amount, swap.baseTokenIndex, swap.benchmarkPoolId);
        }
        if (swap.pricingTier == LootJarConstants.TIER_ANCHOR_WETH) {
            return _anchorWethNotional(ctx, amount, swap.baseTokenIndex, swap.benchmarkPoolId);
        }
        return 0;
    }

    /// @notice Converts an amount of `token` collected by the hook into raw USDC units.
    /// @dev Used to cap gacha refunds by the surcharge actually collected. For non-direct pools
    ///      this returns 0; callers must use `valueCollectedInUsdc` for configured routes.
    function valueInUsdc(IPoolManager manager, PoolKey memory key, Currency token, uint256 amount, Currency usdc)
        internal
        view
        returns (uint256)
    {
        /*
         * Return raw USDC unchanged, reject tokens not in the pool, and otherwise read the pool's
         * current `sqrtPriceX96` to value the direct pair against USDC.
         */
        if (amount == 0) return 0;
        if (token == usdc) return amount;
        if (!(key.currency0 == token) && !(key.currency1 == token)) return 0;

        (uint160 sqrtPriceX96,,,) = manager.getSlot0(key.toId());
        return valueInUsdcAtPrice(key, token, amount, usdc, sqrtPriceX96);
    }

    /// @notice Converts an amount of `token` into USDC at a caller-supplied price.
    /// @dev The hook passes the pre-swap price so a swap cannot inflate its own reward basis.
    function valueInUsdcAtPrice(PoolKey memory key, Currency token, uint256 amount, Currency usdc, uint160 sqrtPriceX96)
        internal
        pure
        returns (uint256)
    {
        /*
         * Convert a known token amount using the supplied square-root price rather than reading a
         * post-trade spot. This keeps fee value tied to the pre-swap state.
         */
        if (amount == 0) return 0;
        if (token == usdc) return amount;
        if (sqrtPriceX96 == 0) return 0;

        if (key.currency0 == token && key.currency1 == usdc) {
            return _convert0To1AtPrice(amount, sqrtPriceX96);
        }
        if (key.currency1 == token && key.currency0 == usdc) {
            return _convert1To0AtPrice(amount, sqrtPriceX96);
        }
        return 0;
    }

    /// @notice Values the exact token amount taken as a surcharge for a configured pricing tier.
    /// @dev Tier 1 values at the pre-swap pool price. Tier 2/3 only values the configured base token
    ///      through the registered benchmark; any other token returns zero instead of a notional-based
    ///      estimate. This is the revenue-backed payout basis used by the hook.
    function valueCollectedInUsdc(
        PricingContext memory ctx,
        PoolKey memory key,
        Currency token,
        uint256 amount,
        uint8 pricingTier,
        Currency baseToken,
        uint8 baseTokenIndex,
        PoolId benchmarkPoolId,
        uint160 targetSqrtPriceX96
    ) internal view returns (uint256) {
        /*
         * Tier 1 values the collected surcharge token at the snapshotted pre-swap pool price;
         * disqualified or unknown tiers produce a zero cash basis even when taxed.
         */
        if (amount == 0) return 0;

        if (pricingTier == LootJarConstants.TIER_DIRECT_USD) {
            return valueInUsdcAtPrice(key, token, amount, ctx.usdc, targetSqrtPriceX96);
        }
        if (pricingTier != LootJarConstants.TIER_ANCHOR_USD && pricingTier != LootJarConstants.TIER_ANCHOR_WETH) {
            return 0;
        }
        /*
         * For Tier 2/3, value only when the collected token is the configured `baseToken` and the
         * benchmark pool clears `minBenchmarkLiquidity`, preventing quote-token cash inflation.
         */
        if (!(token == baseToken)) return 0;
        if (!_hasLiquidity(ctx.manager, benchmarkPoolId, ctx.minBenchmarkLiquidity)) return 0;

        if (pricingTier == LootJarConstants.TIER_ANCHOR_USD) {
            return baseTokenIndex == 0
                ? _convert0To1(ctx.manager, benchmarkPoolId, amount)
                : _convert1To0(ctx.manager, benchmarkPoolId, amount);
        }

        /*
         * Tier 3 converts collected base token into WETH on the benchmark pool, then into USDC
         * through the canonical WETH/USDC pool.
         */
        uint256 wethAmount = baseTokenIndex == 0
            ? _convert0To1(ctx.manager, benchmarkPoolId, amount)
            : _convert1To0(ctx.manager, benchmarkPoolId, amount);
        return _wethToUsdc(ctx.manager, ctx.wethUsdcKey, ctx.weth, wethAmount);
    }

    /// @dev Tier 1 valuation: USDC is one side of the pool.
    function _directUsdNotional(
        IPoolManager manager,
        PoolKey memory key,
        Currency specified,
        uint256 amount,
        Currency usdc
    ) private view returns (uint256) {
        (uint160 sqrtPriceX96,,,) = manager.getSlot0(key.toId());
        return _directUsdNotionalAtPrice(key, specified, amount, usdc, sqrtPriceX96);
    }

    /// @dev Tier 1 valuation at a caller-supplied price.
    function _directUsdNotionalAtPrice(
        PoolKey memory key,
        Currency specified,
        uint256 amount,
        Currency usdc,
        uint160 sqrtPriceX96
    ) private pure returns (uint256) {
        /*
         * For direct pairs, return raw USDC unchanged or convert the other currency at the
         * supplied price. Token ordering determines the conversion direction.
         */
        if (specified == usdc) return amount;
        if (sqrtPriceX96 == 0) return 0;

        if (key.currency0 == specified && key.currency1 == usdc) {
            return _convert0To1AtPrice(amount, sqrtPriceX96);
        }
        if (key.currency1 == specified && key.currency0 == usdc) {
            return _convert1To0AtPrice(amount, sqrtPriceX96);
        }
        return 0;
    }

    /// @dev Tier 2 valuation: one hop to a token/USDC benchmark.
    function _anchorUsdNotional(PricingContext memory ctx, uint256 amount, uint8 baseTokenIndex, PoolId benchmarkPoolId)
        private
        view
        returns (uint256)
    {
        return
            baseAmountNotionalUsdc(ctx, amount, LootJarConstants.TIER_ANCHOR_USD, baseTokenIndex, benchmarkPoolId, true);
    }

    /// @dev Tier 3 valuation: token -> WETH -> USDC.
    function _anchorWethNotional(
        PricingContext memory ctx,
        uint256 amount,
        uint8 baseTokenIndex,
        PoolId benchmarkPoolId
    ) private view returns (uint256) {
        return baseAmountNotionalUsdc(
            ctx, amount, LootJarConstants.TIER_ANCHOR_WETH, baseTokenIndex, benchmarkPoolId, true
        );
    }

    /// @dev Converts token0 raw units into token1 raw units at the pool's current sqrt price.
    function _convert0To1(IPoolManager manager, PoolId poolId, uint256 amount) private view returns (uint256) {
        (uint160 sqrtPriceX96,,,) = manager.getSlot0(poolId);
        return _convert0To1AtPrice(amount, sqrtPriceX96);
    }

    /// @dev Converts token1 raw units into token0 raw units at the pool's current sqrt price.
    function _convert1To0(IPoolManager manager, PoolId poolId, uint256 amount) private view returns (uint256) {
        (uint160 sqrtPriceX96,,,) = manager.getSlot0(poolId);
        return _convert1To0AtPrice(amount, sqrtPriceX96);
    }

    /// @dev Token0 -> token1 at a supplied sqrt price.
    function _convert0To1AtPrice(uint256 amount, uint160 sqrtPriceX96) private pure returns (uint256) {
        /*
         * Multiply by `sqrtPriceX96 / 2^96` in two sequential `FullMath.mulDiv` steps rather than
         * squaring `sqrtPriceX96` first, preventing uint256 intermediate overflow on high prices.
         */
        if (sqrtPriceX96 == 0) return 0;
        uint256 step = FullMath.mulDiv(amount, sqrtPriceX96, 1 << 96);
        return FullMath.mulDiv(step, sqrtPriceX96, 1 << 96);
    }

    /// @dev Token1 -> token0 at a supplied sqrt price.
    function _convert1To0AtPrice(uint256 amount, uint160 sqrtPriceX96) private pure returns (uint256) {
        /*
         * Divide by `(sqrtPriceX96 / 2^96)^2` in two sequential `FullMath.mulDiv` steps so small
         * `sqrtPriceX96` values scale cleanly without squaring overflow.
         */
        if (sqrtPriceX96 == 0) return 0;
        uint256 step = FullMath.mulDiv(amount, 1 << 96, sqrtPriceX96);
        return FullMath.mulDiv(step, 1 << 96, sqrtPriceX96);
    }

    /// @dev Converts a WETH amount to USDC through the registered canonical pool.
    function _wethToUsdc(IPoolManager manager, PoolKey memory wethUsdcKey, Currency weth, uint256 wethAmount)
        private
        view
        returns (uint256)
    {
        /*
         * Complete Tier 3 valuation through the registered WETH/USDC pool after the base token has
         * been converted to WETH. The anchor must represent the reviewed canonical pool.
         */
        if (wethAmount == 0) return 0;
        if (wethUsdcKey.currency0 == weth) {
            return _convert0To1(manager, wethUsdcKey.toId(), wethAmount);
        }
        if (wethUsdcKey.currency1 == weth) {
            return _convert1To0(manager, wethUsdcKey.toId(), wethAmount);
        }
        return 0;
    }

    /// @dev Active-liquidity gate for benchmark routes.
    function _hasLiquidity(IPoolManager manager, PoolId poolId, uint128 minimum) private view returns (bool) {
        return manager.getLiquidity(poolId) >= minimum;
    }
}
