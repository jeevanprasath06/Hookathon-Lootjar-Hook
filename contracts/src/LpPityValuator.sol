// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId, PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { StateLibrary } from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import { FullMath } from "@uniswap/v4-core/src/libraries/FullMath.sol";
import { TickMath } from "@uniswap/v4-core/src/libraries/TickMath.sol";
import { SqrtPriceMath } from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import { LootJarConstants } from "./interfaces/ILootJarHook.sol";
import { PricingLib } from "./libraries/PricingLib.sol";

interface ILpPricingHook {
    /// @notice Returns the quote currency used for LP principal valuation.
    function usdc() external view returns (Currency);
    /// @notice Returns the configured base currency for a pool.
    function poolBaseToken(PoolId poolId) external view returns (Currency);
    /// @notice Returns the pool's pricing and admission configuration.
    function poolConfigs(PoolId poolId)
        external
        view
        returns (bool, address, int24, uint48, uint8, uint8, uint128, uint48, uint32, PoolId);
    /// @notice Returns the configured WETH/USDC benchmark key.
    function wethUsdcKey() external view returns (Currency, Currency, uint24, int24, IHooks);
    /// @notice Reports whether a full TWAP observation window is available.
    function hasTwapWindow(PoolId poolId) external view returns (bool);
    /// @notice Returns the current TWAP tick for a pool.
    function twapTick(PoolId poolId) external view returns (int24);
}

/// @title LpPityValuator
/// @notice Calculates the USDC value of in-range liquidity principal at the current pool price.
/// @dev Spot pricing remains dependent on reviewed pool and benchmark depth. The target TWAP guard
///      reduces immediate price distortion but does not protect against sustained manipulation.
contract LpPityValuator {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    IPoolManager public immutable manager;
    ILpPricingHook public immutable hook;

    /// @notice Binds the quote to one PoolManager and hook.
    constructor(IPoolManager manager_, ILpPricingHook hook_) {
        /*
         * Permanently bind the valuator to one PoolManager and hook so position quotes cannot
         * read state from an arbitrary pool registry.
         */
        require(address(manager_) != address(0) && address(hook_) != address(0));
        manager = manager_;
        hook = hook_;
    }

    /// @notice Values newly added principal, or zero when eligibility checks fail.
    /// @custom:economic-defense A full target TWAP and a 100-tick deviation limit constrain
    ///      short-lived target-price manipulation; reviewed benchmark depth remains mandatory.
    /// @custom:gas-asymmetry The TWAP deviation check applies on both L1 and low-cost L2s.
    function quote(PoolKey calldata key, int24 lower, int24 upper, uint128 liquidity)
        external
        view
        returns (uint128 valueUsdc)
    {
        /*
         * Gate on matching hook, nonzero liquidity, pool authorization, and a valid pricing tier
         * before querying pool state so disqualified pools incur minimal gas and return zero.
         */
        if (address(key.hooks) != address(hook) || liquidity == 0) return 0;
        PoolId id = key.toId();
        (bool authorized,,,, uint8 tier, uint8 baseIndex,,,, PoolId benchmark) = hook.poolConfigs(id);
        if (!authorized || tier == LootJarConstants.TIER_DISQUALIFIED || tier > LootJarConstants.TIER_ANCHOR_WETH) {
            return 0;
        }

        /*
         * Require an initialized, in-range position (`lower <= tick < upper`), a full 30-minute
         * TWAP window, and spot price within ±100 ticks (~1%) of TWAP to block same-block spot skew.
         */
        (uint160 sqrtPrice, int24 tick,,) = manager.getSlot0(id);
        if (sqrtPrice == 0 || tick < lower || tick >= upper || !hook.hasTwapWindow(id)) return 0;
        int256 difference = int256(tick) - int256(hook.twapTick(id));
        if (difference < -100 || difference > 100) return 0;

        /*
         * Derive exact token0 and token1 principal amounts (rounded down) for the in-range
         * liquidity slice using Uniswap v4 `SqrtPriceMath`.
         */
        uint256 amount0 = SqrtPriceMath.getAmount0Delta(sqrtPrice, TickMath.getSqrtPriceAtTick(upper), liquidity, false);
        uint256 amount1 = SqrtPriceMath.getAmount1Delta(TickMath.getSqrtPriceAtTick(lower), sqrtPrice, liquidity, false);
        Currency usdc = hook.usdc();
        uint256 value;
        if (tier == LootJarConstants.TIER_DIRECT_USD) {
            /*
             * For Tier 1 USDC pairs, verify the USDC side of active pool liquidity clears
             * `MIN_POOL_USD_DEPTH` before summing both principal legs in USDC at spot.
             */
            if (!(key.currency0 == usdc) && !(key.currency1 == usdc)) return 0;
            uint128 poolLiquidity = manager.getLiquidity(id);
            uint256 depth = key.currency0 == usdc
                ? FullMath.mulDiv(poolLiquidity, 1 << 96, sqrtPrice)
                : FullMath.mulDiv(poolLiquidity, sqrtPrice, 1 << 96);
            if (depth < LootJarConstants.MIN_POOL_USD_DEPTH) return 0;
            value = PricingLib.valueInUsdcAtPrice(key, key.currency0, amount0, usdc, sqrtPrice)
                + PricingLib.valueInUsdcAtPrice(key, key.currency1, amount1, usdc, sqrtPrice);
        } else {
            /*
             * For Tier 2/3, convert the non-base leg into the pool's configured base token at the
             * guarded spot price, then price the combined base amount through the benchmark route.
             */
            Currency base = hook.poolBaseToken(id);
            uint256 baseAmount;
            if (base == key.currency0) {
                baseAmount = amount0 + _oneToZero(amount1, sqrtPrice);
            } else if (base == key.currency1) {
                baseAmount = amount1 + _zeroToOne(amount0, sqrtPrice);
            } else {
                return 0;
            }
            (Currency c0, Currency c1, uint24 fee, int24 spacing, IHooks hooks) = hook.wethUsdcKey();
            PoolKey memory wethKey = PoolKey(c0, c1, fee, spacing, hooks);
            Currency weth = c0 == usdc ? c1 : c0;
            PricingLib.PricingContext memory ctx = PricingLib.PricingContext({
                manager: manager,
                usdc: usdc,
                weth: weth,
                wethUsdcKey: wethKey,
                minBenchmarkLiquidity: LootJarConstants.MIN_BENCHMARK_LIQUIDITY
            });
            value = PricingLib.baseAmountNotionalUsdc(ctx, baseAmount, tier, baseIndex, benchmark, true);
        }

        /*
         * Saturate overflow into zero rather than reverting custody deposits on extreme valuations.
         */
        if (value > type(uint128).max) return 0;
        return uint128(value);
    }

    /// @dev Converts `amount` of token0 into token1 units using `sqrtPrice` (`amount * P`, where `P = (sqrtPrice / 2^96)^2`).
    function _zeroToOne(uint256 amount, uint160 sqrtPrice) private pure returns (uint256) {
        /*
         * Apply `sqrtPrice / 2^96` twice via `FullMath.mulDiv` to avoid squaring overflow.
         */
        return FullMath.mulDiv(FullMath.mulDiv(amount, sqrtPrice, 1 << 96), sqrtPrice, 1 << 96);
    }

    /// @dev Converts `amount` of token1 into token0 units using `sqrtPrice` (`amount / P`, where `P = (sqrtPrice / 2^96)^2`).
    function _oneToZero(uint256 amount, uint160 sqrtPrice) private pure returns (uint256) {
        /*
         * Divide by `sqrtPrice / 2^96` twice via `FullMath.mulDiv` for overflow-safe inverse pricing.
         */
        return FullMath.mulDiv(FullMath.mulDiv(amount, 1 << 96, sqrtPrice), 1 << 96, sqrtPrice);
    }
}
