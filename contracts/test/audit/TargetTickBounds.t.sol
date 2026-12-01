// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarTestBase } from "../LootJarTestBase.sol";
import { ILootJarHook } from "../../src/interfaces/ILootJarHook.sol";
import { TickMath } from "@uniswap/v4-core/src/libraries/TickMath.sol";

contract TargetTickBoundsTest is LootJarTestBase {
    function test_AuthorizeRejectsOutOfRangeAndAcceptsBounds() public {
        vm.expectRevert(ILootJarHook.InvalidTick.selector);
        hook.authorizePool(key, curator, TickMath.MIN_TICK - 1, 1);
        vm.expectRevert(ILootJarHook.InvalidTick.selector);
        hook.authorizePool(key, curator, TickMath.MAX_TICK + 1, 1);
        hook.authorizePool(key, curator, TickMath.MIN_TICK, 1);
        hook.authorizePool(key, curator, TickMath.MAX_TICK, 1);
    }

    function test_TargetBoundsAndWideSlew() public {
        hook.authorizePool(key, curator, TickMath.MIN_TICK, 1);
        vm.warp(vm.getBlockTimestamp() + 1800);
        vm.startPrank(curator);
        vm.expectRevert(ILootJarHook.InvalidTick.selector);
        hook.setTargetTick(poolId, TickMath.MIN_TICK - 1);
        vm.expectRevert(ILootJarHook.InvalidTick.selector);
        hook.setTargetTick(poolId, TickMath.MAX_TICK + 1);
        vm.expectRevert(ILootJarHook.SlewBoundExceeded.selector);
        hook.setTargetTick(poolId, TickMath.MAX_TICK);
        hook.setTargetTick(poolId, TickMath.MIN_TICK + 500);
        vm.stopPrank();
    }
}
