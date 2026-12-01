// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { ScenarioBase } from "./ScenarioBase.sol";
import { GachaEngine } from "../../src/libraries/GachaEngine.sol";
import { LootVaultLib } from "../../src/libraries/LootVaultLib.sol";
import { LootJarConstants, ILootJarHook } from "../../src/interfaces/ILootJarHook.sol";

/// @title Module05GachaScenarios
/// @notice Exhaustive scenarios for thresholds, tiers, payouts, pity, streaks and commit-claim.
contract Module05GachaScenarios is ScenarioBase {
    function test_ScenarioCoverageMinimums() public pure {
        assertGe(300, POSITIVE_TARGET);
        assertGe(300, NEGATIVE_TARGET);
        assertGe(300, EDGE_TARGET);
    }

    function test_PositiveScenarioMatrix() public {
        uint16[10] memory pity = [uint16(0), 1, 2, 5, 10, 15, 19, 20, 21, type(uint16).max];
        uint32[10] memory streak = [uint32(0), 1, 6, 7, 29, 30, 59, 60, 100, type(uint32).max];

        uint256 id = 1;
        for (uint256 i = 0; i < 10; ++i) {
            for (uint256 j = 0; j < 10; ++j) {
                for (uint256 q = 0; q < 2; ++q) {
                    bool quest = q == 1;
                    uint16 threshold = GachaEngine.effectiveEpicThreshold(pity[i], streak[j], quest);
                    _requireGe(id, threshold, 7_990);
                    _requireLe(id, threshold, 9_490);
                    _requireGe(id, uint256(threshold) - 7_500, 490);
                    _assertEv(id, threshold);
                    ++id;
                }
            }
        }

        uint16[10] memory thresholds = [uint16(7_990), 8_000, 8_490, 8_990, 9_000, 9_490, 8_500, 8_800, 9_200, 9_400];
        uint16[10] memory rolls = [uint16(0), 7_499, 7_500, 7_989, 7_990, 8_000, 8_990, 9_490, 9_989, 9_990];
        for (uint256 i = 0; i < 10; ++i) {
            for (uint256 j = 0; j < 10; ++j) {
                uint8 tier = GachaEngine.resolveTier(rolls[j], thresholds[i]);
                _requireTier(id, tier, rolls[j], thresholds[i]);
                ++id;
            }
        }

        _requireGe(0, id - 1, POSITIVE_TARGET);
    }

    function test_NegativeScenarioMatrix() public {
        uint256[10] memory surcharges = [uint256(0), 1, 1e6, 30e6, 100e6, 500e6, 1e9, 1e12, 1e15, type(uint96).max];
        uint16[10] memory thresholds = [uint16(7_990), 8_000, 8_400, 8_800, 9_000, 9_200, 9_400, 9_490, 9_100, 8_600];

        uint256 id = 1;
        // 100 payout-cap / zero-surcharge cases.
        for (uint256 i = 0; i < 10; ++i) {
            for (uint256 j = 0; j < 10; ++j) {
                uint256 s = surcharges[i];
                uint256 epic = LootVaultLib.epicPayout(s, thresholds[j]);
                uint256 epicCeiling = (s * 85) / 10;
                if (epicCeiling > LootJarConstants.MAX_EPIC_PAYOUT_USDC) {
                    epicCeiling = LootJarConstants.MAX_EPIC_PAYOUT_USDC;
                }
                _requireLe(id, epic, epicCeiling);
                _requireLe(id, LootVaultLib.rarePayout(s), s / 2);
                if (s == 0) {
                    _requireEq(id, epic, 0);
                    _requireEq(id, LootVaultLib.rarePayout(s), 0);
                    _requireEq(id, LootVaultLib.legendaryPayout(1e12, s), 0);
                }
                ++id;
            }
        }

        // 100 expired commitment cases.
        uint256[10] memory commitmentIds;
        for (uint256 i = 0; i < 10; ++i) {
            vm.roll(vm.getBlockNumber() + 1);
            commitmentIds[i] = hook.nextCommitmentId();
            _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        }
        for (uint256 i = 0; i < 10; ++i) {
            uint48 commitBlock = _commitmentBlock(commitmentIds[i]);
            for (uint256 w = 0; w < 10; ++w) {
                uint256 snap = _snap();
                vm.roll(uint256(commitBlock) + 257 + w);
                _expectRevert(id, ILootJarHook.CommitmentExpired.selector);
                hook.claimRoll(commitmentIds[i]);
                _restore(snap);
                ++id;
            }
        }

        // 100 anti-wipe cases: 10 victims x 10 expired offsets.
        _mintAndApprove(attacker);
        address[10] memory victims;
        uint32[10] memory streaks;
        uint64[10] memory timestamps;
        for (uint256 v = 0; v < 10; ++v) {
            // forge-lint: disable-next-line(unsafe-typecast)
            victims[v] = address(uint160(0x5000 + v));
            _mintAndApprove(victims[v]);
            vm.roll(vm.getBlockNumber() + 1);
            uint256 cid = hook.nextCommitmentId();
            _swapWethForUsdc(victims[v], QUALIFYING_SWAP, _userData(victims[v]));
            vm.roll(vm.getBlockNumber() + 1);
            hook.claimRoll(cid);
            (, uint32 s, uint64 t,,) = hook.userProfiles(victims[v]);
            streaks[v] = s;
            timestamps[v] = t;
        }

        vm.warp(vm.getBlockTimestamp() + 3 days);
        for (uint256 w = 0; w < 10; ++w) {
            for (uint256 v = 0; v < 10; ++v) {
                vm.roll(vm.getBlockNumber() + 1);
                _swapWethForUsdc(attacker, QUALIFYING_SWAP, _userData(victims[v]));
                (, uint32 s, uint64 t,,) = hook.userProfiles(victims[v]);
                _requireEq(id, s, streaks[v]);
                _requireEq(id, t, timestamps[v]);
                ++id;
            }
            vm.warp(vm.getBlockTimestamp() + 1 days);
        }

        _requireGe(0, id - 1, NEGATIVE_TARGET);
    }

    function test_EdgeScenarioMatrix() public {
        uint16[10] memory pity = [uint16(0), 1, 2, 19, 20, 21, 100, 1000, type(uint16).max, type(uint16).max - 1];
        uint32[10] memory streak = [uint32(0), 1, 6, 7, 29, 30, 59, 60, 100, type(uint32).max];

        uint256 id = 1;
        for (uint256 i = 0; i < 10; ++i) {
            for (uint256 j = 0; j < 10; ++j) {
                for (uint256 q = 0; q < 2; ++q) {
                    uint16 threshold = GachaEngine.effectiveEpicThreshold(pity[i], streak[j], q == 1);
                    _requireGe(id, threshold, 7_990);
                    _requireLe(id, threshold, 9_490);
                    _assertEv(id, threshold);
                    ++id;
                }
            }
        }

        uint16[10] memory thresholds = [uint16(7_990), 8_100, 8_300, 8_500, 8_700, 8_900, 9_100, 9_300, 9_450, 9_490];
        uint16[10] memory rolls = [uint16(0), 1, 7_499, 7_500, 7_989, 7_990, 9_500, 9_989, 9_990, 9_999];
        for (uint256 i = 0; i < 10; ++i) {
            for (uint256 j = 0; j < 10; ++j) {
                uint8 tier = GachaEngine.resolveTier(rolls[j], thresholds[i]);
                _requireTier(id, tier, rolls[j], thresholds[i]);
                ++id;
            }
        }

        _requireGe(0, id - 1, EDGE_TARGET);
    }

    function _assertEv(uint256 id, uint16 threshold) internal {
        uint256 rareOutcomes = uint256(threshold) - 7_500;
        uint256 epicOutcomes = uint256(9_990) - uint256(threshold);
        uint256 multiplier = LootVaultLib.epicMultiplierWad(threshold);
        uint256 ev = (rareOutcomes * 5e17 + epicOutcomes * multiplier + 10 * 100e18) / 10_000;
        _requireLe(id, ev, 0.63e18);
        _requireGe(id, ev, 0.62e18);
    }

    function _requireTier(uint256 id, uint8 tier, uint16 roll, uint16 threshold) internal {
        if (roll >= 9_990) {
            _requireEq(id, tier, LootJarConstants.TIER_LEGENDARY);
        } else if (roll >= threshold) {
            _requireEq(id, tier, LootJarConstants.TIER_EPIC);
        } else if (roll >= 7_500) {
            _requireEq(id, tier, LootJarConstants.TIER_RARE);
        } else {
            _requireEq(id, tier, LootJarConstants.TIER_COMMON);
        }
    }
}
