// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { Test } from "forge-std/Test.sol";
import { LpPityMath } from "../src/libraries/LpPityMath.sol";

contract LpPityMathTest is Test {
    function test_UnitsAndPartialRemoval() public pure {
        uint256 points = LpPityMath.credit(1_000e6, 1e16);
        assertEq(points, 10e18);
        assertEq(LpPityMath.debit(points, 25, 100), 25e17);
        assertEq(LpPityMath.effective(0, points - 25e17, 20), 7);
    }

    function testFuzz_WithdrawalNeverRetainsExtra(uint256 points, uint128 total, uint128 amount) public pure {
        total = uint128(bound(total, 1, type(uint128).max));
        amount = uint128(bound(amount, 0, total));
        uint256 removed = LpPityMath.debit(points, amount, total);
        assertLe(removed, points);
        if (amount == total) assertEq(removed, points);
        if (amount != 0 && points != 0) assertGt(removed, 0);
    }

    function testFuzz_SplittingDoesNotIncreaseCredit(uint128 value, uint128 rate, uint128 first) public pure {
        first = uint128(bound(first, 0, value));
        uint256 whole = LpPityMath.credit(value, rate);
        uint256 parts = LpPityMath.credit(first, rate) + LpPityMath.credit(value - first, rate);
        assertLe(parts, whole);
    }

    function test_CapAppliesAfterSumming() public pure {
        assertEq(LpPityMath.effective(12, 20e18, 20), 20);
        assertEq(LpPityMath.effective(12, 7e18 + 9e17, 20), 19);
        assertEq(LpPityMath.effective(100, type(uint256).max, 20), 20);
    }
}
