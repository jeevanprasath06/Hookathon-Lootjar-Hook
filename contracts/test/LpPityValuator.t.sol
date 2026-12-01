// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarTestBase } from "./LootJarTestBase.sol";
import { LpPityValuator, ILpPricingHook } from "../src/LpPityValuator.sol";

contract LpPityValuatorTest is LootJarTestBase {
    LpPityValuator internal valuator;

    function setUp() public override {
        super.setUp();
        valuator = new LpPityValuator(manager, ILpPricingHook(address(hook)));
    }

    function test_TwapWarmupAndCurrentRange() public {
        assertEq(valuator.quote(key, -600, 600, 1e10), 0);
        vm.warp(vm.getBlockTimestamp() + 1800);
        assertGt(valuator.quote(key, -600, 600, 1e10), 0);
        assertEq(valuator.quote(key, 60, 600, 1e10), 0);
        assertEq(valuator.quote(key, -600, 600, 0), 0);
    }
}
