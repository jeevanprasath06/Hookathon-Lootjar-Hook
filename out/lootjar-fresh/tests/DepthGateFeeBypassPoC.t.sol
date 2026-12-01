// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarTestBase } from "../LootJarTestBase.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { LPFeeLibrary } from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import { ModifyLiquidityParams, SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { PoolSwapTest } from "@uniswap/v4-core/src/test/PoolSwapTest.sol";

/// @notice Fresh-audit PoC: the direct-USDC depth gate disables surcharge settlement entirely,
/// not just cash rewards. A below-floor pool can execute a first-in-block swap with no hook tax.
contract DepthGateFeeBypassPoC is LootJarTestBase {
    function test_belowFloorPoolPaysNoSurcharge() public {
        bool usdcIsCurrency0 = Currency.unwrap(usdc) == Currency.unwrap(key.currency0);
        require(usdcIsCurrency0, "expected USDC as currency0");

        PoolKey memory shallow = PoolKey({
            currency0: key.currency0,
            currency1: key.currency1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 10,
            hooks: IHooks(address(hook))
        });
        hook.authorizePool(shallow, curator, 0);
        manager.initialize(shallow, SQRT_PRICE_1_1);
        modifyLiquidityRouter.modifyLiquidity(
            shallow,
            ModifyLiquidityParams({tickLower: -600, tickUpper: 600, liquidityDelta: 10_000_000_000, salt: bytes32(0)}),
            ""
        );

        uint256 jarBefore = wethToken.balanceOf(address(jar));
        vm.prank(trader, trader);
        swapRouter.swap(
            shallow,
            SwapParams({zeroForOne: true, amountSpecified: -31_000_000, sqrtPriceLimitX96: MIN_PRICE_LIMIT}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            _userData(trader)
        );

        assertEq(wethToken.balanceOf(address(jar)), jarBefore, "below-floor pool paid a surcharge");
        (, uint128 volume,) = hook.poolDecayState(shallow.toId());
        assertEq(volume, 0, "below-floor pool advanced block volume");
    }
}
