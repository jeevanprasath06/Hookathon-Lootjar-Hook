// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { PoolId } from "@uniswap/v4-core/src/types/PoolId.sol";
import { AntiJITLib } from "../../src/libraries/AntiJITLib.sol";
import { DecayMath } from "../../src/libraries/DecayMath.sol";
import { GachaEngine } from "../../src/libraries/GachaEngine.sol";
import { LootVaultLib } from "../../src/libraries/LootVaultLib.sol";

/// @title MythrilMathHarness
/// @notice Thin public surface for symbolic analysis of the pure LootJar math libraries.
/// @dev Test-only. No state, no external calls, no deployment.
contract MythrilMathHarness {
    function decayIntegral(uint128 v1, uint128 v2, uint128 v0) external pure returns (uint256) {
        return DecayMath.integralSurcharge(v1, v2, v0);
    }

    function decayAveragePips(uint128 v1, uint128 v2, uint128 v0) external pure returns (uint24) {
        return DecayMath.averagePips(v1, v2, v0);
    }

    function decayExp2Neg(uint256 v, uint256 v0) external pure returns (uint256) {
        return DecayMath.exp2Neg(v, v0);
    }

    function decayExpNegWad(uint256 y) external pure returns (uint256) {
        return DecayMath.expNegWad(y);
    }

    function gachaThreshold(uint16 pity, uint32 streak, bool quest) external pure returns (uint16) {
        return GachaEngine.effectiveEpicThreshold(pity, streak, quest);
    }

    function gachaStreakShift(uint32 streak) external pure returns (uint16) {
        return GachaEngine.streakShift(streak);
    }

    function gachaPityMultiplier(uint32 streak) external pure returns (uint256) {
        return GachaEngine.pityMultiplierBps(streak);
    }

    function gachaPityIncrement(uint256 notional, uint128 base, uint32 streak, bool quest)
        external
        pure
        returns (uint16)
    {
        return GachaEngine.pityIncrement(notional, base, streak, quest);
    }

    function gachaTier(uint16 outcome, uint16 threshold) external pure returns (uint8) {
        return GachaEngine.resolveTier(outcome, threshold);
    }

    function gachaRoll(uint256 seed) external pure returns (uint16) {
        return GachaEngine.roll(seed);
    }

    function vaultSplit(uint256 incoming) external pure returns (uint256, uint256) {
        return LootVaultLib.split(incoming);
    }

    function vaultRare(uint256 surcharge) external pure returns (uint256) {
        return LootVaultLib.rarePayout(surcharge);
    }

    function vaultEpic(uint256 surcharge, uint16 threshold) external pure returns (uint256) {
        return LootVaultLib.epicPayout(surcharge, threshold);
    }

    function vaultEpicMultiplier(uint16 threshold) external pure returns (uint256) {
        return LootVaultLib.epicMultiplierWad(threshold);
    }

    function vaultLegendary(uint256 vaultBalance, uint256 surcharge) external pure returns (uint256) {
        return LootVaultLib.legendaryPayout(vaultBalance, surcharge);
    }

    function vaultCap(uint256 payout, uint256 vaultBalance) external pure returns (uint256) {
        return LootVaultLib.capToVault(payout, vaultBalance);
    }

    function jitPosition(address sender, PoolId poolId, int24 tickLower, int24 tickUpper, bytes32 salt)
        external
        pure
        returns (bytes32)
    {
        return AntiJITLib.positionId(sender, poolId, tickLower, tickUpper, salt);
    }
}
