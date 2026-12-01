// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarTestBase } from "../LootJarTestBase.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId, PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { LPFeeLibrary } from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import { StateLibrary } from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import { FullMath } from "@uniswap/v4-core/src/libraries/FullMath.sol";
import { ModifyLiquidityParams, SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { BalanceDelta } from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import { PoolSwapTest } from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import { Vm } from "forge-std/Vm.sol";

/// @notice PoC for H-03: a shallow authorized USDC pool passes the raw-liquidity gate,
/// and the post-swap spot price is used to value the surcharge token, inflating the
/// USDC payout basis far above its pre-swap fair value.
contract PostSwapSpotPoC is LootJarTestBase {
    using PoolIdLibrary for PoolKey;

    event SurchargeTaken(
        PoolId indexed poolId,
        address indexed currency,
        uint256 amount,
        uint24 pips,
        uint256 notionalUsdc,
        uint256 surchargeUsdc
    );

    function _convertWethToUsdc(uint256 wethAmount, uint160 sqrtPriceX96) internal pure returns (uint256) {
        // USDC is token0, WETH is token1; price = token1/token0. WETH -> USDC is amount / price.
        uint256 step = FullMath.mulDiv(wethAmount, 1 << 96, sqrtPriceX96);
        return FullMath.mulDiv(step, 1 << 96, sqrtPriceX96);
    }

    function test_postSwapSpotNoLongerInflatesSurchargeValue() public {
        bool usdcIsCurrency0 = Currency.unwrap(usdc) == Currency.unwrap(key.currency0);
        require(usdcIsCurrency0, "expected USDC as currency0");

        // Shallow pool at exactly the raw-liquidity floor.
        PoolKey memory shallow = PoolKey({
            currency0: key.currency0,
            currency1: key.currency1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 10,
            hooks: IHooks(address(hook))
        });
        hook.authorizePool(shallow, curator, 0, 1);
        manager.initialize(shallow, SQRT_PRICE_1_1);
        modifyLiquidityRouter.modifyLiquidity(
            shallow,
            ModifyLiquidityParams({
                tickLower: -887_220, tickUpper: 887_220, liquidityDelta: 100_000_000_000, salt: bytes32(0)
            }),
            ""
        );

        (uint160 preSqrt,,,) = StateLibrary.getSlot0(manager, shallow.toId());
        assertGt(preSqrt, 0, "shallow pool not initialized");

        vm.recordLogs();
        vm.prank(trader, trader);
        swapRouter.swap(
            shallow,
            SwapParams({ zeroForOne: true, amountSpecified: -500_000_000_000, sqrtPriceLimitX96: MIN_PRICE_LIMIT }),
            PoolSwapTest.TestSettings({ takeClaims: false, settleUsingBurn: false }),
            _userData(trader)
        );
        Vm.Log[] memory logs = vm.getRecordedLogs();

        (uint160 postSqrt,,,) = StateLibrary.getSlot0(manager, shallow.toId());
        assertLt(postSqrt, preSqrt, "post-swap price did not move down");

        bytes32 topic = keccak256("SurchargeTaken(bytes32,address,uint256,uint24,uint256,uint256)");
        bool found;
        uint256 collectedWeth;
        uint256 surchargeUsdc;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics.length > 0 && logs[i].topics[0] == topic) {
                (collectedWeth,,, surchargeUsdc) = abi.decode(logs[i].data, (uint256, uint24, uint256, uint256));
                found = true;
                break;
            }
        }
        assertTrue(found, "SurchargeTaken not emitted");
        assertGt(collectedWeth, 0, "no surcharge collected");

        uint256 fairUsdc = _convertWethToUsdc(collectedWeth, preSqrt);
        assertGt(fairUsdc, 0, "fair value is zero");
        emit log_named_uint("pre-swap fair USDC value", fairUsdc);
        emit log_named_uint("post-swap marked USDC value", surchargeUsdc);
        assertLe(surchargeUsdc, fairUsdc + 1, "post-swap mark still exceeds pre-swap fair value");
    }
}
