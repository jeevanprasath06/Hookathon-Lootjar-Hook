// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarTestBase } from "../LootJarTestBase.sol";
import { PricingLib } from "../../src/libraries/PricingLib.sol";
import { LootJarConstants } from "../../src/interfaces/ILootJarHook.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { TickMath } from "@uniswap/v4-core/src/libraries/TickMath.sol";
import { MockERC20 } from "../../src/mocks/MockERC20.sol";

/// @notice Regression for H-02: Tier 2/3 must only value the configured base-token leg.
/// The quote-token direction returns zero notional, and the collected-token valuation returns zero
/// for the quote token instead of using a notional-derived estimate.
contract Tier23PricingPoC is LootJarTestBase {
    function test_wrongSideReturnsZero() public {
        MockERC20 dai = new MockERC20("Dai", "DAI", 18);

        (Currency c0, Currency c1) = address(wethToken) < address(dai)
            ? (weth, Currency.wrap(address(dai)))
            : (Currency.wrap(address(dai)), weth);
        bool wethIsC0 = Currency.unwrap(c0) == Currency.unwrap(weth);

        // Target WETH/DAI pool at ~3000 DAI per WETH.
        int24 targetTick = wethIsC0 ? int24(80_000) : int24(-80_000);
        PoolKey memory targetKey =
            PoolKey({ currency0: c0, currency1: c1, fee: 3000, tickSpacing: 60, hooks: IHooks(address(0)) });
        manager.initialize(targetKey, TickMath.getSqrtPriceAtTick(targetTick));

        // The existing local USDC/WETH pool is the benchmark; the base token is WETH.
        bool wethIsBenchmark0 = Currency.unwrap(weth) == Currency.unwrap(key.currency0);
        uint8 baseTokenIndex = wethIsBenchmark0 ? 0 : 1;

        PricingLib.PricingContext memory ctx = PricingLib.PricingContext({
            manager: manager, usdc: usdc, weth: weth, wethUsdcKey: key, minBenchmarkLiquidity: 100_000_000_000
        });

        // 3,000 DAI is the quote leg; it must not be priced as 3,000 WETH.
        bool zeroForOne = !wethIsC0;
        uint256 wrong = PricingLib.tradeNotionalUsdc(
            ctx,
            targetKey,
            -int256(3_000e18),
            zeroForOne,
            LootJarConstants.TIER_ANCHOR_USD,
            baseTokenIndex,
            poolId,
            weth
        );
        assertEq(wrong, 0, "quote leg was priced as the base token");

        // 1 WETH is the configured base leg and must still price correctly.
        uint256 correct = PricingLib.tradeNotionalUsdc(
            ctx, targetKey, -int256(1e18), !zeroForOne, LootJarConstants.TIER_ANCHOR_USD, baseTokenIndex, poolId, weth
        );
        assertGt(correct, 0, "base leg did not price");

        // Collected-token valuation: quote token => zero; base token => non-zero.
        uint256 valueQuote = PricingLib.valueCollectedInUsdc(
            ctx,
            targetKey,
            Currency.wrap(address(dai)),
            3_000e18,
            LootJarConstants.TIER_ANCHOR_USD,
            weth,
            baseTokenIndex,
            poolId,
            0
        );
        assertEq(valueQuote, 0, "quote token was valued for cash rewards");

        uint256 valueBase = PricingLib.valueCollectedInUsdc(
            ctx, targetKey, weth, 1e18, LootJarConstants.TIER_ANCHOR_USD, weth, baseTokenIndex, poolId, 0
        );
        assertGt(valueBase, 0, "base token was not valued");

        emit log_named_uint("base notional", correct);
        emit log_named_uint("base collected value", valueBase);
    }
}
