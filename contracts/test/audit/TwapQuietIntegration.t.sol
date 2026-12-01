// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {LootJarTestBase} from "../LootJarTestBase.sol";
import {LpPityValuator, ILpPricingHook} from "../../src/LpPityValuator.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";

contract TwapQuietIntegrationTest is LootJarTestBase {
    using StateLibrary for IPoolManager;

    function test_QuietPoolAllowsValuationAtStableCurrentPrice() public {
        uint256 start = vm.getBlockTimestamp();
        vm.warp(start + 1);
        _swapUsdcForWeth(trader, 10_000e6, _userData(trader));
        (, int24 spot,,) = manager.getSlot0(poolId);
        assertTrue(spot > 100 || spot < -100, "test needs a meaningful price move");
        vm.warp(start + 3601);
        assertEq(hook.twapTick(poolId), spot, "whole window has the current tick");
        LpPityValuator valuator = new LpPityValuator(manager, ILpPricingHook(address(hook)));
        assertGt(valuator.quote(key, -600, 600, 1e10), 0, "eligible principal should be valued");
    }
}
