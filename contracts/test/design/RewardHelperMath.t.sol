// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {DecayMathHelper} from "../../src/DecayMathHelper.sol";
import {GachaEngine} from "../../src/libraries/GachaEngine.sol";
import {LootVaultLib} from "../../src/libraries/LootVaultLib.sol";

/// @notice Exercises external helper ABI and checks its outputs against the existing canonical math.
contract RewardHelperMathTest is Test {
    DecayMathHelper internal helper;
    function setUp() public { helper = new DecayMathHelper(); }

    function testFuzz_ThresholdMatchesCanonical(uint16 pity, uint32 streak, bool quest) public view {
        assertEq(helper.effectiveEpicThreshold(pity, streak, quest), GachaEngine.effectiveEpicThreshold(pity, streak, quest));
    }

    function testFuzz_PityMatchesCanonical(uint128 notional, uint128 unit, uint32 streak, bool quest) public view {
        assertEq(helper.pityIncrement(notional, unit, streak, quest), GachaEngine.pityIncrement(notional, unit, streak, quest));
    }

    function testFuzz_EpicMatchesCanonical(uint96 surcharge, uint16 threshold) public view {
        assertEq(helper.epicPayout(surcharge, threshold), LootVaultLib.epicPayout(surcharge, threshold));
    }
}
