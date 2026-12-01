// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {LootJarTestBase} from "../LootJarTestBase.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @notice Tests real PoolManager fee accounting around native LP donations.
contract DonationTimingTest is LootJarTestBase {
    function test_PositionAddedAfterDonationReceivesOnlyLaterDonation() public {
        _mintUsdc(address(hook), 1_000e6);
        hook.syncUsdc();

        // Only the original in-range position exists for the first donation.
        hook.donateLpReserve(key, 100e6);

        ModifyLiquidityParams memory newcomer = ModifyLiquidityParams({
            tickLower: -600, tickUpper: 600, liquidityDelta: BASE_LIQUIDITY, salt: bytes32(uint256(1))
        });
        vm.prank(trader);
        modifyLiquidityRouter.modifyLiquidity(key, newcomer, "");

        // A zero-liquidity update collects fees; the new position has no earlier donation.
        newcomer.liquidityDelta = 0;
        uint256 newBefore = usdcToken.balanceOf(trader);
        vm.prank(trader);
        modifyLiquidityRouter.modifyLiquidity(key, newcomer, "");
        assertEq(usdcToken.balanceOf(trader), newBefore, "new LP received earlier donation");

        // Both equal-size positions are now active for the next donation.
        hook.donateLpReserve(key, 100e6);
        vm.prank(trader);
        modifyLiquidityRouter.modifyLiquidity(key, newcomer, "");
        assertApproxEqAbs(usdcToken.balanceOf(trader) - newBefore, 50e6, 2, "new LP future share");

        ModifyLiquidityParams memory original = ModifyLiquidityParams({
            tickLower: -600, tickUpper: 600, liquidityDelta: 0, salt: bytes32(0)
        });
        uint256 oldBefore = usdcToken.balanceOf(address(this));
        modifyLiquidityRouter.modifyLiquidity(key, original, "");
        assertApproxEqAbs(usdcToken.balanceOf(address(this)) - oldBefore, 150e6, 2, "original LP share");
    }
}
