// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarTestBase } from "../LootJarTestBase.sol";
import { SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { BalanceDelta } from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import { PoolSwapTest } from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { StateLibrary } from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import { IERC20 } from "forge-std/interfaces/IERC20.sol";

/// @notice Regression for H-01: volume and qualification must use the executed amount, never the
/// requested `amountSpecified`. A dust partial fill must not exhaust the block's surcharge budget
/// and must not create a gacha commitment.
contract RequestedNotionalPoC is LootJarTestBase {
    function _abs(int128 x) internal pure returns (uint256) {
        // forge-lint: disable-next-line(unsafe-typecast)
        return x < 0 ? uint256(uint128(-x)) : uint256(uint128(x));
    }

    function test_requestedNotionalNoLongerExhaustsCurve() public {
        bool usdcIsCurrency0 = Currency.unwrap(usdc) == Currency.unwrap(key.currency0);

        // Control: normal 31 USDC swap in a fresh block pays a non-zero surcharge.
        vm.roll(vm.getBlockNumber() + 1);
        uint256 jarBefore = wethToken.balanceOf(address(jar));
        _swapUsdcForWeth(trader, 31_000_000, _userData(trader));
        uint256 controlSurcharge = wethToken.balanceOf(address(jar)) - jarBefore;
        assertGt(controlSurcharge, 0, "control surcharge is zero");

        // Attack block: request 100,000 USDC but stop at the current price.
        vm.roll(vm.getBlockNumber() + 1);
        (uint160 sqrtPriceX96,,,) = StateLibrary.getSlot0(manager, poolId);
        uint160 limit = usdcIsCurrency0 ? sqrtPriceX96 - 1 : sqrtPriceX96 + 1;

        uint256 commitmentsBefore = hook.nextCommitmentId();
        vm.prank(trader, trader);
        BalanceDelta delta = swapRouter.swap(
            key,
            SwapParams({ zeroForOne: usdcIsCurrency0, amountSpecified: -100_000_000_000, sqrtPriceLimitX96: limit }),
            PoolSwapTest.TestSettings({ takeClaims: false, settleUsingBurn: false }),
            _userData(trader)
        );

        uint256 actualIn = _abs(delta.amount0());
        assertLt(actualIn, 1_000_000, "partial fill is not dust");

        (, uint128 volume,) = hook.poolDecayState(poolId);
        assertLt(volume, 30_000_000, "requested amount was recorded instead of executed amount");
        assertEq(hook.nextCommitmentId(), commitmentsBefore, "dust swap incorrectly qualified");

        // The next swap in the same block still pays the surcharge.
        jarBefore = wethToken.balanceOf(address(jar));
        _swapUsdcForWeth(trader, 31_000_000, _userData(trader));
        uint256 nextSurcharge = wethToken.balanceOf(address(jar)) - jarBefore;
        assertGt(nextSurcharge, 0, "second swap paid no surcharge");
        assertGt(nextSurcharge, controlSurcharge / 2, "surcharge was materially bypassed");
    }
}
