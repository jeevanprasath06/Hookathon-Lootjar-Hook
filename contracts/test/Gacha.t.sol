// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarTestBase } from "./LootJarTestBase.sol";
import { GachaEngine } from "../src/libraries/GachaEngine.sol";
import { LootVaultLib } from "../src/libraries/LootVaultLib.sol";
import { LootJarConstants } from "../src/interfaces/ILootJarHook.sol";
import { ILootJarHook } from "../src/interfaces/ILootJarHook.sol";
import { PoolSwapTest } from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import { SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";

/// @title GachaTest
/// @notice Verifies pity clamping, Rare-tier preservation, solvency caps and streak semantics.
contract GachaTest is LootJarTestBase {
    /// @dev Simulates a code-bearing origin; an actual 7702 transaction needs a Prague EVM test.
    function test_CodeBearingOriginCommitsRoll() public {
        vm.etch(trader, address(swapRouter).code);
        vm.startPrank(trader, trader);
        usdcToken.approve(trader, type(uint256).max);
        wethToken.approve(trader, type(uint256).max);
        uint256 beforeId = hook.nextCommitmentId();
        bool wethIsCurrency0 = Currency.unwrap(weth) == Currency.unwrap(key.currency0);
        PoolSwapTest(trader).swap(
            key,
            SwapParams({
                zeroForOne: wethIsCurrency0,
                amountSpecified: -int256(uint256(QUALIFYING_SWAP)),
                sqrtPriceLimitX96: wethIsCurrency0 ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT
            }),
            PoolSwapTest.TestSettings({ takeClaims: false, settleUsingBurn: false }),
            _userData(trader)
        );
        vm.stopPrank();
        assertEq(hook.nextCommitmentId(), beforeId + 1, "code-bearing origin must commit");
    }

    function test_EpicThresholdClampedAt7990() public pure {
        assertEq(GachaEngine.effectiveEpicThreshold(0, 0, false), 9_490, "base threshold");
        assertEq(GachaEngine.effectiveEpicThreshold(20, 0, false), 8_990, "20-pity threshold");
        assertEq(GachaEngine.effectiveEpicThreshold(100, 0, false), 7_990, "100-pity clamp");
        assertEq(GachaEngine.effectiveEpicThreshold(100, 60, true), 7_990, "max-shift clamp");
    }

    function test_RareTierNeverSwallowed() public pure {
        uint16 threshold = GachaEngine.effectiveEpicThreshold(type(uint16).max, 100, true);
        assertEq(threshold, 7_990);

        assertEq(GachaEngine.resolveTier(7_499, threshold), LootJarConstants.TIER_COMMON);
        assertEq(GachaEngine.resolveTier(7_500, threshold), LootJarConstants.TIER_RARE);
        assertEq(GachaEngine.resolveTier(7_989, threshold), LootJarConstants.TIER_RARE);
        assertEq(GachaEngine.resolveTier(7_990, threshold), LootJarConstants.TIER_EPIC);
        assertEq(GachaEngine.resolveTier(9_990, threshold), LootJarConstants.TIER_LEGENDARY);
    }

    function testFuzz_ThresholdBounds(uint16 pity, uint32 streak, bool quest) public pure {
        uint16 threshold = GachaEngine.effectiveEpicThreshold(pity, streak, quest);
        assertGe(threshold, 7_990, "Epic floor breached");
        assertLe(threshold, 9_490, "Epic base exceeded");
        assertGe(uint256(threshold) - 7_500, 490, "Rare window below 4.90%");
    }

    function test_PityIsVolumeWeightedAndGateResistant() public pure {
        assertEq(GachaEngine.pityIncrement(29_999_999, 30_000_000, 0, false), 0);
        assertEq(GachaEngine.pityIncrement(30_000_000, 30_000_000, 0, false), 1);
        assertEq(GachaEngine.pityIncrement(30_000_000, 30_000_000, 0, true), 2);
        assertEq(GachaEngine.pityIncrement(60_000_000, 30_000_000, 60, false), 5);
    }

    function test_PayoutCapsAndZeroSurcharge() public pure {
        assertEq(LootVaultLib.rarePayout(0), 0);
        assertEq(LootVaultLib.epicPayout(0, 9_490), 0);
        assertEq(LootVaultLib.legendaryPayout(1_000_000_000, 0), 0);

        assertEq(LootVaultLib.rarePayout(1_000_000), 500_000);
        assertEq(LootVaultLib.epicPayout(10_000_000, 9_490), 85_000_000);
        assertEq(LootVaultLib.epicPayout(100_000_000, 9_490), LootJarConstants.MAX_EPIC_PAYOUT_USDC);
        assertEq(LootVaultLib.legendaryPayout(1_000_000_000, 1_000_000), 100_000_000);
    }

    /// @notice Option B: The pity-adjusted multiplier keeps E[Payout] at 0.6245x surcharge, leaving a 7.55% cushion.
    function test_PityAdjustedEpicMultiplierPreservesHouseEdge() public pure {
        for (uint16 threshold = 7_990; threshold <= 9_490; threshold += 10) {
            uint256 rareOutcomes = uint256(threshold) - 7_500;
            uint256 epicOutcomes = uint256(9_990) - uint256(threshold);
            uint256 multiplier = LootVaultLib.epicMultiplierWad(threshold);

            // Expected payout, in WAD surcharge units, across 10,000 outcomes:
            // Rare: 0.5x, Epic: multiplier, Legendary: 100x * 0.1%.
            uint256 expectedWad = (rareOutcomes * 0.5e18 + epicOutcomes * multiplier + 10 * 100e18) / 10_000;

            assertLe(expectedWad, 0.63e18, "expected payout exceeded target 62.45%");
            assertGe(expectedWad, 0.62e18, "expected payout fell below target 62.45%");
        }
    }

    function test_SplitIsExactly70_30() public pure {
        (uint256 toVault, uint256 toLp) = LootVaultLib.split(1_234_567_891);
        assertEq(toVault + toLp, 1_234_567_891);
        assertEq(toVault, 864_197_523);
    }

    /// @notice Qualifying swaps commit a roll and advance XP/streak without an external signature.
    function test_QualifyingSwapCommitsRoll() public {
        vm.roll(vm.getBlockNumber() + 1);
        uint256 commitmentId = hook.nextCommitmentId();

        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));

        assertEq(hook.nextCommitmentId(), commitmentId + 1, "roll not committed");
        (uint16 pity, uint32 streak, uint64 lastActive, uint64 nonce, uint128 xp) = hook.userProfiles(trader);
        assertEq(streak, 1, "streak not initialized");
        assertEq(xp, 1, "XP not awarded");
        assertEq(nonce, 1, "nonce not advanced");
        assertGt(lastActive, 0, "activity timestamp missing");
        assertEq(pity, 0, "pity should not accrue before claim");

        vm.roll(vm.getBlockNumber() + 1);
        hook.claimRoll(commitmentId);

        (,,,, uint128 xpAfter) = hook.userProfiles(trader);
        assertEq(xpAfter, 1);
    }

    /// @notice An authenticated user who misses a day is wiped to streak 1 on their next swap.
    function test_AuthenticatedExpiredStreakWipes() public {
        vm.roll(vm.getBlockNumber() + 1);
        uint256 first = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        vm.roll(vm.getBlockNumber() + 1);
        hook.claimRoll(first);

        vm.warp(vm.getBlockTimestamp() + 1 days);
        vm.roll(vm.getBlockNumber() + 1);
        uint256 second = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        vm.roll(vm.getBlockNumber() + 1);
        hook.claimRoll(second);

        (, uint32 streakAfterTwoDays,,,) = hook.userProfiles(trader);
        assertEq(streakAfterTwoDays, 2, "consecutive day did not increment");

        vm.warp(vm.getBlockTimestamp() + 3 days);
        vm.roll(vm.getBlockNumber() + 1);
        uint256 third = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));

        (uint16 pityBeforeClaim, uint32 streakAfterMiss,,,) = hook.userProfiles(trader);
        assertEq(streakAfterMiss, 1, "expired authenticated streak was not reset");
        assertEq(pityBeforeClaim, 0, "farmed pity was not wiped before the new roll");

        vm.roll(vm.getBlockNumber() + 1);
        hook.claimRoll(third);

        (uint16 pityAfterClaim,,,,) = hook.userProfiles(trader);
        assertLe(pityAfterClaim, 1, "wiped pity was not rebuilt from zero");
    }

    /// @notice A third-party swap can grant XP but can never reset an expired victim streak.
    function test_UnauthenticatedSwapCannotWipeStreak() public {
        vm.roll(vm.getBlockNumber() + 1);
        uint256 first = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        vm.roll(vm.getBlockNumber() + 1);
        hook.claimRoll(first);

        (, uint32 streakBefore, uint64 timestampBefore,,) = hook.userProfiles(trader);

        _mintAndApprove(attacker);
        vm.warp(vm.getBlockTimestamp() + 3 days);
        vm.roll(vm.getBlockNumber() + 1);
        _swapWethForUsdc(attacker, QUALIFYING_SWAP, _userData(trader));

        (, uint32 streakAfter, uint64 timestampAfter,,) = hook.userProfiles(trader);
        assertEq(streakAfter, streakBefore, "third-party swap wiped the streak");
        assertEq(timestampAfter, timestampBefore, "third-party swap revived the streak clock");
    }

    /// @notice A commitment expires after the commit-block hash leaves the EVM lookup window.
    function test_CommitmentExpiresAfter256Blocks() public {
        vm.roll(block.number + 1);
        uint256 commitmentId = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));

        vm.roll(block.number + 257);
        vm.expectRevert(ILootJarHook.CommitmentExpired.selector);
        hook.claimRoll(commitmentId);
    }

    /// @notice Only the committed user can be credited; anyone may resolve the commitment.
    function test_CommitClaimIsPermissionlessAndCreditsUser() public {
        _mintUsdc(address(hook), 10_000_000_000);
        hook.syncUsdc();

        vm.roll(vm.getBlockNumber() + 1);
        uint256 commitmentId = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));

        vm.roll(vm.getBlockNumber() + 1);
        vm.prank(attacker);
        hook.claimRoll(commitmentId);

        // The attacker never receives the payout; any credit belongs to the trader.
        assertEq(hook.claimableUsdc(attacker), 0);
        assertLe(hook.claimableUsdc(trader), LootJarConstants.MAX_EPIC_PAYOUT_USDC);
    }
}
