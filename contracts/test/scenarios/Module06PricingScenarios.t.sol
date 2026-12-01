// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { ScenarioBase } from "./ScenarioBase.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { LPFeeLibrary } from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import { MockERC20 } from "../../src/mocks/MockERC20.sol";
import { PricingLib } from "../../src/libraries/PricingLib.sol";
import { Vm } from "forge-std/Vm.sol";

/// @title Module06PricingScenarios
/// @notice Exhaustive scenarios for the liquidity-gated three-tier USDC notional engine.
contract Module06PricingScenarios is ScenarioBase {
    uint128 internal constant BASE_POOL_LIQUIDITY = 1_000_000_000_000;
    uint128 internal constant SHALLOW_LIQUIDITY = 10_000_000_000;

    MockERC20 internal pepe;
    MockERC20 internal doge;
    PoolKey[10] internal exoticKeys;
    PoolKey internal shallowKey;
    PoolKey internal pepeUsdcKey;
    PoolKey internal pepeWethKey;

    function setUp() public override {
        super.setUp();

        pepe = new MockERC20("Pepe", "PEPE", 18);
        doge = new MockERC20("Doge", "DOGE", 18);
        pepe.mint(address(this), 1_000_000_000e18);
        doge.mint(address(this), 1_000_000_000e18);
        pepe.approve(address(modifyLiquidityRouter), type(uint256).max);
        doge.approve(address(modifyLiquidityRouter), type(uint256).max);

        (Currency c0, Currency c1) = address(pepe) < address(doge)
            ? (Currency.wrap(address(pepe)), Currency.wrap(address(doge)))
            : (Currency.wrap(address(doge)), Currency.wrap(address(pepe)));

        for (uint256 i = 0; i < 10; ++i) {
            uint24[10] memory spacings = [uint24(10), 20, 30, 40, 50, 60, 100, 120, 150, 200];
            exoticKeys[i] = PoolKey({
                currency0: c0,
                currency1: c1,
                fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
                // forge-lint: disable-next-line(unsafe-typecast)
                tickSpacing: int24(uint24(spacings[i])),
                hooks: IHooks(address(hook))
            });
            hook.authorizePool(exoticKeys[i], curator, 0, 1);
            manager.initialize(exoticKeys[i], SQRT_PRICE_1_1);
            // forge-lint: disable-next-line(unsafe-typecast)
            _addLiquidity(exoticKeys[i], int256(uint256(SHALLOW_LIQUIDITY)), bytes32(uint256(i)));
        }

        shallowKey = _extraKey(10);
        hook.authorizePool(shallowKey, curator, 0, 1);
        manager.initialize(shallowKey, SQRT_PRICE_1_1);
        // forge-lint: disable-next-line(unsafe-typecast)
        _addLiquidity(shallowKey, int256(uint256(SHALLOW_LIQUIDITY)), bytes32(uint256(0xAAA)));

        (Currency pu0, Currency pu1) = address(pepe) < Currency.unwrap(usdc)
            ? (Currency.wrap(address(pepe)), usdc)
            : (usdc, Currency.wrap(address(pepe)));
        pepeUsdcKey = PoolKey({
            currency0: pu0,
            currency1: pu1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(address(hook))
        });
        hook.authorizePool(pepeUsdcKey, curator, 0, 1);
        manager.initialize(pepeUsdcKey, SQRT_PRICE_1_1);
        // forge-lint: disable-next-line(unsafe-typecast)
        _addLiquidity(pepeUsdcKey, int256(uint256(SHALLOW_LIQUIDITY)), bytes32(uint256(0xBBB)));

        (Currency pw0, Currency pw1) = address(pepe) < Currency.unwrap(weth)
            ? (Currency.wrap(address(pepe)), weth)
            : (weth, Currency.wrap(address(pepe)));
        pepeWethKey = PoolKey({
            currency0: pw0,
            currency1: pw1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(address(hook))
        });
        hook.authorizePool(pepeWethKey, curator, 0, 1);
        manager.initialize(pepeWethKey, SQRT_PRICE_1_1);
        // forge-lint: disable-next-line(unsafe-typecast)
        _addLiquidity(pepeWethKey, int256(uint256(SHALLOW_LIQUIDITY)), bytes32(uint256(0xCCC)));
    }

    /// @notice Exercise the Tier 2 (one-hop USDC) and Tier 3 (PEPE→WETH→USDC) routes.
    function test_Tier2AndTier3Routes() public {
        PoolKey memory exotic = exoticKeys[0];
        bool pepeIsCurrency0 = address(pepe) < address(doge);

        // Tier 2: PEPE/DOGE notional via the PEPE/USDC benchmark.
        uint8 baseUsdc = address(pepe) < Currency.unwrap(usdc) ? 0 : 1;
        hook.setPoolPricing(exotic, 2, baseUsdc, pepeUsdcKey, Currency.wrap(address(pepe)));
        uint256 tier2 = PricingLib.tradeNotionalUsdc(
            _ctx(),
            exotic,
            -int256(1e12),
            pepeIsCurrency0,
            2,
            baseUsdc,
            pepeUsdcKey.toId(),
            Currency.wrap(address(pepe))
        );
        assertGt(tier2, 0);

        // Tier 3: PEPE/DOGE notional via PEPE/WETH then WETH/USDC.
        uint8 baseWeth = address(pepe) < Currency.unwrap(weth) ? 0 : 1;
        hook.setWethUsdcPool(key);
        hook.setPoolPricing(exotic, 3, baseWeth, pepeWethKey, Currency.wrap(address(pepe)));
        uint256 tier3 = PricingLib.tradeNotionalUsdc(
            _ctx(),
            exotic,
            -int256(1e12),
            pepeIsCurrency0,
            3,
            baseWeth,
            pepeWethKey.toId(),
            Currency.wrap(address(pepe))
        );
        assertGt(tier3, 0);
    }

    /// @notice Regression for fresh-audit F-03: quote-specified Tier 2/3 swaps meter the actual
    /// base-token leg, so they pay the surcharge and advance block volume.
    function test_QuoteSpecifiedTier2PaysSurchargeInBaseToken() public {
        PoolKey memory exotic = exoticKeys[0];
        bool pepeIsCurrency0 = address(pepe) < address(doge);
        uint8 baseUsdc = address(pepe) < Currency.unwrap(usdc) ? 0 : 1;
        hook.setPoolPricing(exotic, 2, baseUsdc, pepeUsdcKey, Currency.wrap(address(pepe)));

        pepe.approve(address(swapRouter), type(uint256).max);
        doge.approve(address(swapRouter), type(uint256).max);

        uint256 jarPepeBefore = pepe.balanceOf(address(jar));
        uint256 jarDogeBefore = doge.balanceOf(address(jar));
        uint256 commitmentsBefore = hook.nextCommitmentId();
        bool quoteIsCurrency0 = !pepeIsCurrency0;
        _swapOn(exotic, address(this), quoteIsCurrency0, -int256(1e12), abi.encode(address(this)));

        // The quote token was specified; the unspecified base token (PEPE) is the tax token.
        assertGt(pepe.balanceOf(address(jar)), jarPepeBefore, "quote-side swap paid no PEPE surcharge");
        assertEq(doge.balanceOf(address(jar)), jarDogeBefore, "quote-side swap paid DOGE surcharge");
        (, uint128 volume,) = hook.poolDecayState(exotic.toId());
        assertGt(volume, 0, "quote-side swap did not advance block volume");
        // The test benchmark is below the hook's reward floor, so tax is collected without rewards.
        assertEq(hook.nextCommitmentId(), commitmentsBefore, "shallow benchmark committed a reward");
    }

    /// @notice F-03 valuation half: with a deep benchmark, the collected base token is valued and
    /// the cash basis is non-zero for a quote-specified Tier 2 swap.
    function test_QuoteSpecifiedTier2DeepBenchmarkValuesCollectedBase() public {
        PoolKey memory exotic = exoticKeys[2];
        bool pepeIsCurrency0 = address(pepe) < address(doge);
        uint8 baseUsdc = address(pepe) < Currency.unwrap(usdc) ? 0 : 1;
        hook.setPoolPricing(exotic, 2, baseUsdc, pepeUsdcKey, Currency.wrap(address(pepe)));

        pepe.approve(address(swapRouter), type(uint256).max);
        doge.approve(address(swapRouter), type(uint256).max);
        _mintUsdc(address(this), 10_000_000e6);
        _addLiquidity(pepeUsdcKey, 1_000_000_000_000, bytes32(uint256(0xDEE9)));

        vm.recordLogs();
        bool quoteIsCurrency0 = !pepeIsCurrency0;
        _swapOn(exotic, address(this), quoteIsCurrency0, -int256(1e8), abi.encode(address(this)));

        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 sig = keccak256("SurchargeTaken(bytes32,address,uint256,uint24,uint256,uint256)");
        bool found;
        for (uint256 i = 0; i < logs.length; ++i) {
            if (logs[i].topics[0] != sig) continue;
            (, uint24 pips, uint256 notional, uint256 surchargeUsdc) =
                abi.decode(logs[i].data, (uint256, uint24, uint256, uint256));
            assertGt(pips, 0, "zero pips");
            assertGt(notional, 0, "zero tax notional");
            assertGt(surchargeUsdc, 0, "collected base token was not valued");
            found = true;
        }
        assertTrue(found, "no SurchargeTaken event");
    }

    /// @notice F-03 covers Tier 3 as well: quote-specified swaps meter the base leg through the
    /// two-hop route and pay the surcharge in the base token.
    function test_QuoteSpecifiedTier3PaysSurchargeInBaseToken() public {
        PoolKey memory exotic = exoticKeys[3];
        bool pepeIsCurrency0 = address(pepe) < address(doge);
        uint8 baseWeth = address(pepe) < Currency.unwrap(weth) ? 0 : 1;
        hook.setWethUsdcPool(key);
        hook.setPoolPricing(exotic, 3, baseWeth, pepeWethKey, Currency.wrap(address(pepe)));

        pepe.approve(address(swapRouter), type(uint256).max);
        doge.approve(address(swapRouter), type(uint256).max);
        uint256 jarPepeBefore = pepe.balanceOf(address(jar));
        bool quoteIsCurrency0 = !pepeIsCurrency0;
        _swapOn(exotic, address(this), quoteIsCurrency0, -int256(1e12), abi.encode(address(this)));

        assertGt(pepe.balanceOf(address(jar)), jarPepeBefore, "quote-side Tier 3 paid no PEPE surcharge");
        (, uint128 volume,) = hook.poolDecayState(exotic.toId());
        assertGt(volume, 0, "quote-side Tier 3 did not advance block volume");
    }

    function _ctx() internal view returns (PricingLib.PricingContext memory) {
        return PricingLib.PricingContext({
            manager: manager, usdc: usdc, weth: weth, wethUsdcKey: key, minBenchmarkLiquidity: 1e9
        });
    }

    function test_ScenarioCoverageMinimums() public pure {
        assertGe(200, POSITIVE_TARGET);
        assertGe(200, NEGATIVE_TARGET);
        assertGe(200, EDGE_TARGET);
    }

    function test_PositiveScenarioMatrix() public {
        uint256[10] memory amounts = [uint256(1), 1e6, 30e6, 100e6, 500e6, 1e9, 1e10, 1e11, 1e12, 1e13];
        uint128[10] memory mins = [uint128(1), 1e3, 1e6, 1e7, 1e8, 1e9, 1e10, 2e10, 5e10, 1e11];

        uint256 id = 1;
        bool usdcIsCurrency0 = Currency.unwrap(usdc) == Currency.unwrap(key.currency0);

        // 100 USDC-specified exact-input cases: notional is exact for every passing liquidity gate.
        for (uint256 a = 0; a < 10; ++a) {
            for (uint256 m = 0; m < 10; ++m) {
                uint256 notional =
                    PricingLib.directUsdNotional(manager, key, -int256(amounts[a]), usdcIsCurrency0, usdc, mins[m]);
                _requireEq(id, notional, amounts[a]);
                ++id;
            }
        }

        // 100 direction/mode cases: USDC-specified is exact; WETH-specified is positive.
        for (uint256 a = 0; a < 10; ++a) {
            for (uint256 mode = 0; mode < 10; ++mode) {
                (bool zeroForOne, int256 signedAmount, bool specifiedUsdc) = _mode(mode, amounts[a], usdcIsCurrency0);
                uint256 notional = PricingLib.directUsdNotional(manager, key, signedAmount, zeroForOne, usdc, 1);
                if (specifiedUsdc) _requireEq(id, notional, amounts[a]);
                else _requireGe(id, notional, 1);
                ++id;
            }
        }

        _requireGe(0, id - 1, POSITIVE_TARGET);
    }

    function test_NegativeScenarioMatrix() public {
        uint256[10] memory amounts = [uint256(1), 1e6, 30e6, 100e6, 500e6, 1e9, 1e10, 1e11, 1e12, 1e13];
        uint128[10] memory shallowMins = [
            // forge-lint: disable-next-line(unsafe-typecast)
            uint128(SHALLOW_LIQUIDITY + 1), SHALLOW_LIQUIDITY + 2, 2e10, 5e10, 1e11, 1e11 + 1, 1e12, 1e13, 1e14, 1e15
        ];

        uint256 id = 1;
        // 100 disqualified exotic-pool cases.
        for (uint256 k = 0; k < 10; ++k) {
            for (uint256 a = 0; a < 10; ++a) {
                uint256 notional =
                    PricingLib.directUsdNotional(manager, exoticKeys[k], -int256(amounts[a]), true, usdc, 1);
                _requireEq(id, notional, 0);
                ++id;
            }
        }

        // 100 shallow-pool liquidity-gate cases.
        bool usdcIsCurrency0 = Currency.unwrap(usdc) == Currency.unwrap(shallowKey.currency0);
        for (uint256 m = 0; m < 10; ++m) {
            for (uint256 a = 0; a < 10; ++a) {
                uint256 notional = PricingLib.directUsdNotional(
                    manager, shallowKey, -int256(amounts[a]), usdcIsCurrency0, usdc, shallowMins[m]
                );
                _requireEq(id, notional, 0);
                ++id;
            }
        }

        _requireGe(0, id - 1, NEGATIVE_TARGET);
    }

    function test_EdgeScenarioMatrix() public {
        uint256[10] memory amounts = [uint256(0), 1, 2, 1e6 - 1, 1e6, 30e6 - 1, 30e6, 500e6, 1e12, 1e13];
        uint128[10] memory boundaryMins = [
            uint128(1),
            BASE_POOL_LIQUIDITY - 1,
            BASE_POOL_LIQUIDITY,
            BASE_POOL_LIQUIDITY + 1,
            1e11 - 1,
            1e11,
            1e11 + 1,
            1e12 - 1,
            1e12 + 1,
            type(uint128).max
        ];

        uint256 id = 1;
        bool usdcIsCurrency0 = Currency.unwrap(usdc) == Currency.unwrap(key.currency0);

        // 100 base-pool gate boundaries.
        for (uint256 a = 0; a < 10; ++a) {
            for (uint256 m = 0; m < 10; ++m) {
                uint256 notional = PricingLib.directUsdNotional(
                    manager, key, -int256(amounts[a]), usdcIsCurrency0, usdc, boundaryMins[m]
                );
                if (amounts[a] == 0 || boundaryMins[m] > BASE_POOL_LIQUIDITY) {
                    _requireEq(id, notional, 0);
                } else {
                    _requireEq(id, notional, amounts[a]);
                }
                ++id;
            }
        }

        // 100 shallow-pool passing-boundary mode cases.
        bool shallowUsdc0 = Currency.unwrap(usdc) == Currency.unwrap(shallowKey.currency0);
        for (uint256 a = 0; a < 10; ++a) {
            for (uint256 mode = 0; mode < 10; ++mode) {
                (bool zeroForOne, int256 signedAmount, bool specifiedUsdc) = _mode(mode, amounts[a], shallowUsdc0);
                uint256 notional = PricingLib.directUsdNotional(
                    manager, shallowKey, signedAmount, zeroForOne, usdc, SHALLOW_LIQUIDITY
                );
                if (amounts[a] == 0) _requireEq(id, notional, 0);
                else if (specifiedUsdc) _requireEq(id, notional, amounts[a]);
                else _requireGe(id, notional, 1);
                ++id;
            }
        }

        _requireGe(0, id - 1, EDGE_TARGET);
    }

    /// @dev Returns a direction/sign/specification triple for one of ten mode cells.
    function _mode(uint256 mode, uint256 amount, bool usdcIsCurrency0)
        internal
        pure
        returns (bool zeroForOne, int256 signedAmount, bool specifiedUsdc)
    {
        specifiedUsdc = mode % 2 == 0;
        bool exactInput = (mode / 2) % 2 == 0;

        if (specifiedUsdc) {
            zeroForOne = exactInput ? usdcIsCurrency0 : !usdcIsCurrency0;
        } else {
            bool wethIsCurrency0 = !usdcIsCurrency0;
            zeroForOne = exactInput ? wethIsCurrency0 : !wethIsCurrency0;
        }

        // forge-lint: disable-next-line(unsafe-typecast)
        signedAmount = exactInput ? -int256(amount) : int256(amount);
    }
}
