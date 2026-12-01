// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { Test } from "forge-std/Test.sol";
import { LootVaultLib } from "../src/libraries/LootVaultLib.sol";

/// @notice Checks the payout upper bound using actual rounded and capped contract functions.
/// @dev This assumes each of the 10,000 outcomes is equally likely. It does not test liquidation
///      proceeds, price correctness, claim selection, operating expenses, or real-world profitability.
contract EconomicMarginTest is Test {
    function test_ActualPayoutBoundAtEveryThresholdAndMultipleSurcharges() public pure {
        uint256[7] memory fees = [uint256(1), 10, 1e4, 1e6, 30e6, 1e9, 1e20];
        for (uint256 i; i < fees.length; ++i) {
            uint256 fee = fees[i];
            uint256 rare = LootVaultLib.rarePayout(fee);
            uint256 legendary = LootVaultLib.legendaryPayout(1e30, fee);
            for (uint16 threshold = 7990; threshold <= 9490; ++threshold) {
                uint256 epic = LootVaultLib.epicPayout(fee, threshold);
                uint256 total = (uint256(threshold) - 7500) * rare + (9990 - uint256(threshold)) * epic + 10 * legendary;
                assertLe(total, 6245 * fee, "expected reward exceeds 62.45% of marked surcharge");
            }
        }
    }

    function test_BreakEvenLiquidationBoundary() public pure {
        uint256 marked = 10_000e6;
        uint256 upperExpected = marked * 6245 / 10_000;
        (uint256 atBoundary,) = LootVaultLib.split(8_921_428_572);
        (uint256 belowBoundary,) = LootVaultLib.split(8_921_428_571);
        assertGe(atBoundary, upperExpected);
        assertLt(belowBoundary, upperExpected);
    }
}
