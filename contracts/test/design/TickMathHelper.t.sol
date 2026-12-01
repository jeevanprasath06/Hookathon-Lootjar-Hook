// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {DecayMathHelper} from "../../src/DecayMathHelper.sol";

contract TickMathHelperTest is Test {
    function testFuzz_InitialTickMatchesUniswap(uint160 price) public {
        price = uint160(bound(price, TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE - 1));
        DecayMathHelper helper = new DecayMathHelper();
        assertEq(helper.initialTick(price), TickMath.getTickAtSqrtPrice(price));
    }
}
