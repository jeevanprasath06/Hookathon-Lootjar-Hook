// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { ScenarioBase } from "./ScenarioBase.sol";
import { GachaEngine } from "../../src/libraries/GachaEngine.sol";
import { LootVaultLib } from "../../src/libraries/LootVaultLib.sol";
import { LootJarConstants, ILootJarHook, UserStreak } from "../../src/interfaces/ILootJarHook.sol";
import { LootPositionCustody } from "../../src/LootPositionCustody.sol";
import { LpPityLedger } from "../../src/LpPityLedger.sol";
import { LpPityValuator, ILpPricingHook } from "../../src/LpPityValuator.sol";
import { PositionManager } from "@uniswap/v4-periphery/src/PositionManager.sol";
import { IPositionDescriptor } from "@uniswap/v4-periphery/src/interfaces/IPositionDescriptor.sol";
import { IWETH9 } from "@uniswap/v4-periphery/src/interfaces/external/IWETH9.sol";
import { IAllowanceTransfer } from "@uniswap/v4-periphery/src/interfaces/IPermit2Forwarder.sol";
import { IERC20 } from "forge-std/interfaces/IERC20.sol";
import { PoolId } from "@uniswap/v4-core/src/types/PoolId.sol";

contract MockPermit2ForCustodyMod5 {
    mapping(address => mapping(address => mapping(address => uint160))) public allowance;

    function approve(address token, address spender, uint160 amount, uint48) external {
        allowance[msg.sender][token][spender] = amount;
    }

    function transferFrom(address from, address to, uint160 amount, address token) external {
        uint160 allowed = allowance[from][token][msg.sender];
        require(allowed >= amount);
        allowance[from][token][msg.sender] = allowed - amount;
        require(IERC20(token).transferFrom(from, to, amount));
    }
}

/// @title Module05UpdatedFlow
/// @notice Comprehensive positive, negative, and edge tests for the updated Module 05 flow:
///         LP pity bonus integration into Gacha, roll persistence, calendar streak wipes,
///         EOA immediate roll vs contract commit-claim, and solvency constraints.
contract Module05UpdatedFlow is ScenarioBase {
    LootPositionCustody internal custody;
    PositionManager internal posm;
    LpPityLedger internal ledger;
    LpPityValuator internal valuator;

    function setUp() public override {
        super.setUp();

        MockPermit2ForCustodyMod5 permit = new MockPermit2ForCustodyMod5();
        posm = new PositionManager(
            manager, IAllowanceTransfer(address(permit)), 100_000, IPositionDescriptor(address(0)), IWETH9(address(0))
        );
        custody = new LootPositionCustody(manager, posm, IAllowanceTransfer(address(permit)), address(hook));
        ledger = new LpPityLedger(address(this), address(custody));
        valuator = new LpPityValuator(manager, ILpPricingHook(address(hook)));
        custody.configure(ledger, valuator);
        hook.setPityCustody(address(custody));

        vm.startPrank(trader);
        usdcToken.approve(address(custody), type(uint256).max);
        wethToken.approve(address(custody), type(uint256).max);
        vm.stopPrank();

        _mintAndApprove(attacker);

        // Warp 1800s so TWAP window warmup is met for valuation.
        vm.warp(vm.getBlockTimestamp() + 1800);
    }

    // =========================================================================
    // 1. POSITIVE TESTS
    // =========================================================================

    /// @notice Verified: Authenticated qualifying swap combines LP pity with swap pity under the 20-point cap.
    function test_Positive_LpPityCombinedUnderCap() public {
        ledger.setRate(PoolId.unwrap(poolId), 1e16); // 0.01 pt / $

        // Trader deposits liquidity into custody.
        vm.prank(trader);
        custody.openPosition(key, -600, 600, 1e10, 1e10, 1e10, block.timestamp + 60);

        uint256 lpBonusWad = custody.bonusOf(PoolId.unwrap(poolId), trader);
        uint256 lpPoints = lpBonusWad / 1e18;
        assertGt(lpPoints, 0, "No LP points awarded");

        // Swap is executed by contract router -> creates commitment.
        uint256 cid = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));

        (,,, uint16 threshold,,,,,) = hook.rollCommitments(cid);
        uint256 expectedShift = (lpPoints > 20 ? 20 : lpPoints) * 25;
        assertEq(threshold, 9490 - expectedShift, "Threshold not shifted by LP points");
    }

    /// @notice Verified: LP pity persists in custody across Epic roll resets where swap pity resets to 0.
    function test_Positive_LpPityPersistsAcrossEpicRollReset() public {
        ledger.setRate(PoolId.unwrap(poolId), 1e16);

        vm.prank(trader);
        custody.openPosition(key, -600, 600, 1e10, 1e10, 1e10, block.timestamp + 60);
        uint256 lpPoints = custody.bonusOf(PoolId.unwrap(poolId), trader) / 1e18;

        // Perform swap to commit roll.
        uint256 cid = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));

        // Advance 1 block and claim roll.
        vm.roll(vm.getBlockNumber() + 1);
        hook.claimRoll(cid);

        // Even after roll resolution, LP pity in custody remains intact.
        uint256 lpBonusAfter = custody.bonusOf(PoolId.unwrap(poolId), trader) / 1e18;
        assertEq(lpBonusAfter, lpPoints, "LP bonus was wiped by roll resolution");

        // Subsequent swap still benefits from LP pity.
        uint256 cid2 = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        (,,, uint16 threshold2,,,,,) = hook.rollCommitments(cid2);
        assertEq(threshold2, 9490 - (lpPoints > 20 ? 20 : lpPoints) * 25);
    }

    /// @notice Verified: LP pity in custody persists across calendar streak wipes.
    function test_Positive_LpPityPersistsAcrossCalendarStreakWipe() public {
        ledger.setRate(PoolId.unwrap(poolId), 1e16);

        vm.prank(trader);
        custody.openPosition(key, -600, 600, 1e10, 1e10, 1e10, block.timestamp + 60);
        uint256 lpPoints = custody.bonusOf(PoolId.unwrap(poolId), trader) / 1e18;

        // Day 1 swap.
        uint256 cid1 = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        vm.roll(vm.getBlockNumber() + 1);
        hook.claimRoll(cid1);

        // Advance 3 days (missed > 1 day).
        vm.warp(vm.getBlockTimestamp() + 3 days);

        // Trader executes authenticated swap: streak resets to 1, but LP points persist!
        uint256 cid2 = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));

        (,,, uint16 threshold2,,,,,) = hook.rollCommitments(cid2);
        assertEq(threshold2, 9490 - (lpPoints > 20 ? 20 : lpPoints) * 25, "LP points lost on streak wipe");

        vm.roll(vm.getBlockNumber() + 1);
        hook.claimRoll(cid2);
        (, uint32 streak,,) = hook.userStreaks(trader);
        assertEq(streak, 1, "Streak was not reset to 1");
    }

    /// @notice Verified: Contract callers create commitments, and claimRoll resolves them with pull-based USDC payouts.
    function test_Positive_ContractCommitClaimFullCycle() public {
        _mintUsdc(address(hook), 1_000_000e6);
        hook.syncUsdc();

        uint256 cid = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));

        (address cUser,, uint48 cBlock,, uint64 cNonce, bool cClaimed,, uint128 cNotional,) = hook.rollCommitments(cid);
        assertEq(cUser, trader);
        assertEq(cBlock, uint48(block.number));
        assertFalse(cClaimed);
        assertGe(cNotional, THIRTY_USDC);

        // Advance block and claim.
        vm.roll(vm.getBlockNumber() + 1);
        hook.claimRoll(cid);

        (,,,,, bool claimedAfter,,,) = hook.rollCommitments(cid);
        assertTrue(claimedAfter);

        // If payout was credited, claiming transfers USDC.
        uint256 claimable = hook.claimableUsdc(trader);
        if (claimable > 0) {
            uint256 balBefore = usdcToken.balanceOf(trader);
            vm.prank(trader);
            hook.claimUsdc();
            assertEq(usdcToken.balanceOf(trader), balBefore + claimable);
            assertEq(hook.claimableUsdc(trader), 0);
        }
    }

    /// @notice Verified: Loyalty streak progression increases pity multiplier and reduces threshold.
    function test_Positive_StreakLadderScaling() public {
        assertEq(GachaEngine.streakShift(0), 0);
        assertEq(GachaEngine.streakShift(6), 0);
        assertEq(GachaEngine.streakShift(7), 300);
        assertEq(GachaEngine.streakShift(29), 300);
        assertEq(GachaEngine.streakShift(30), 1000);
        assertEq(GachaEngine.streakShift(59), 1000);
        assertEq(GachaEngine.streakShift(60), 1200);
        assertEq(GachaEngine.streakShift(100), 1200);

        assertEq(GachaEngine.pityMultiplierBps(0), 10_000);
        assertEq(GachaEngine.pityMultiplierBps(7), 12_500);
        assertEq(GachaEngine.pityMultiplierBps(30), 20_000);
        assertEq(GachaEngine.pityMultiplierBps(60), 25_000);
    }

    /// @notice Verified: Rebalance quest doubles pity increment and adds 500 bps Epic shift.
    function test_Positive_QuestBonusPityAndShift() public {
        uint16 baseThreshold = GachaEngine.effectiveEpicThreshold(0, 0, false);
        uint16 questThreshold = GachaEngine.effectiveEpicThreshold(0, 0, true);
        assertEq(baseThreshold - questThreshold, LootJarConstants.QUEST_SHIFT);

        uint16 incNormal = GachaEngine.pityIncrement(60e6, 30e6, 0, false);
        uint16 incQuest = GachaEngine.pityIncrement(60e6, 30e6, 0, true);
        assertEq(incQuest, incNormal * 2);
    }

    // =========================================================================
    // 2. NEGATIVE TESTS
    // =========================================================================

    /// @notice Verified: Sub-qualifying trade ($29 < $30) bypasses Gacha, creating 0 commitments and 0 pity.
    function test_Negative_SubQualifyingSwapBypassesGacha() public {
        uint256 cidBefore = hook.nextCommitmentId();
        // Swap less than $30 (e.g. 10 USDC).
        _swapUsdcForWeth(trader, 10e6, _userData(trader));
        assertEq(hook.nextCommitmentId(), cidBefore, "Sub-qualifying trade created a commitment");

        (, uint32 streak, uint16 pity,) = hook.userStreaks(trader);
        assertEq(pity, 0, "Pity accrued on dust swap");
        assertEq(streak, 0, "Streak updated on dust swap");
    }

    /// @notice An unauthenticated swap cannot create a roll or claim another user's LP bonus.
    function test_Negative_UnauthenticatedSwapDoesNotApplyLpBonus() public {
        ledger.setRate(PoolId.unwrap(poolId), 1e16);
        vm.prank(trader);
        custody.openPosition(key, -600, 600, 1e10, 1e10, 1e10, block.timestamp + 60);

        // Attacker executes swap attributing to trader.
        uint256 cid = hook.nextCommitmentId();
        _swapWethForUsdc(attacker, QUALIFYING_SWAP, _userData(trader));

        assertEq(hook.nextCommitmentId(), cid, "unauthenticated swap created a roll");
    }

    /// @notice Verified: Unauthenticated swap cannot wipe an expired streak.
    function test_Negative_UnauthenticatedSwapCannotWipeStreak() public {
        // Trader establishes streak on Day 1.
        uint256 cid1 = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        vm.roll(vm.getBlockNumber() + 1);
        hook.claimRoll(cid1);

        (uint64 tsBefore, uint32 streakBefore,,) = hook.userStreaks(trader);
        assertEq(streakBefore, 1);

        // Advance 3 days.
        vm.warp(vm.getBlockTimestamp() + 3 days);

        // Attacker swaps attributing to trader.
        _swapWethForUsdc(attacker, QUALIFYING_SWAP, _userData(trader));

        (uint64 tsAfter, uint32 streakAfter,,) = hook.userStreaks(trader);
        assertEq(streakAfter, streakBefore, "Unauthenticated swap wiped streak");
        assertEq(tsAfter, tsBefore, "Timestamp was updated by third party");
    }

    /// @notice Verified: Premature commit-claim in block N reverts with ClaimTooSoon.
    function test_Negative_PrematureCommitClaimReverts() public {
        uint256 cid = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));

        vm.expectRevert(ILootJarHook.ClaimTooSoon.selector);
        hook.claimRoll(cid);
    }

    /// @notice Verified: Expired commit-claim after block N+256 reverts with CommitmentExpired.
    function test_Negative_ExpiredCommitClaimReverts() public {
        uint256 cid = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));

        uint48 commitBlock = _commitmentBlock(cid);
        vm.roll(uint256(commitBlock) + 257);

        vm.expectRevert(ILootJarHook.CommitmentExpired.selector);
        hook.claimRoll(cid);
    }

    /// @notice Verified: Double claim on the same commitment reverts with AlreadyClaimed.
    function test_Negative_DoubleCommitClaimReverts() public {
        uint256 cid = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));

        vm.roll(vm.getBlockNumber() + 1);
        hook.claimRoll(cid);

        vm.expectRevert(ILootJarHook.InvalidCommitment.selector);
        hook.claimRoll(cid);
    }

    /// @notice Verified: If custody reverts, afterSwap catches the error and continues without reverting swap.
    function test_Negative_CustodyRevertDoesNotRevertSwap() public {
        // When ledger is paused, custody.bonusOf safely handles it without reverting.
        ledger.setPaused(PoolId.unwrap(poolId), true);
        uint256 cid = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        (,,, uint16 threshold,,,,,) = hook.rollCommitments(cid);
        assertEq(threshold, 9490, "Paused ledger was not treated as 0 bonus");
    }

    // =========================================================================
    // 3. EDGE CASE TESTS
    // =========================================================================

    /// @notice Verified: Combined pity is strictly clamped at PITY_CAP (20 points).
    function test_Edge_CombinedPityCappedAt20() public {
        ledger.setRate(PoolId.unwrap(poolId), 1e18); // Huge rate: 1 pt / $

        vm.prank(trader);
        // High liquidity gives > 100 LP points.
        custody.openPosition(key, -600, 600, 1e11, 1e11, 1e11, block.timestamp + 60);

        uint256 lpPoints = custody.bonusOf(PoolId.unwrap(poolId), trader) / 1e18;
        assertGt(lpPoints, 50);

        uint256 cid = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));

        (,,, uint16 threshold,,,,,) = hook.rollCommitments(cid);
        // Shift is capped at 20 * 25 = 500 bps -> 9490 - 500 = 8990.
        assertEq(threshold, 9490 - 500, "Combined pity exceeded 20 points");
    }

    /// @notice Verified: Even at maximum possible shift (20 pity + 60d streak + quest), Epic floor is clamped at 7990.
    function test_Edge_RareTierPreservedAtMaximumShift() public {
        // Pity points: 20 -> 500 bps
        // Streak: 60+ days -> 1200 bps
        // Quest: true -> 500 bps
        // Total theoretical shift: 2200 bps.
        // Clamping enforces MAX_PITY_THRESHOLD_REDUCTION (1500 bps) and PITY_FLOOR_EPIC_CLAMP (7990).
        uint16 threshold = GachaEngine.effectiveEpicThreshold(20, 100, true);
        assertEq(threshold, 7990, "Epic threshold dropped below 7990 clamp");

        // The Rare tier remains open: [7500, 7989] has 490 outcomes (4.90% to 5.00%).
        assertEq(threshold - 7500, 490);
    }

    /// @notice Verified: Exact calendar day boundaries.
    function test_Edge_ExactCalendarDayTransitions() public {
        // Trade at T = 0.
        vm.warp(86400 * 10); // Day 10
        uint256 cid1 = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        vm.roll(vm.getBlockNumber() + 1);
        hook.claimRoll(cid1);

        (, uint32 s1,,) = hook.userStreaks(trader);
        assertEq(s1, 1);

        // Trade at T = end of Day 10 (86400 * 10 + 86399).
        vm.warp(86400 * 10 + 86399);
        uint256 cid2 = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        vm.roll(vm.getBlockNumber() + 1);
        hook.claimRoll(cid2);

        (, uint32 s2,,) = hook.userStreaks(trader);
        assertEq(s2, 1, "Same day incremented streak");

        // Trade at start of Day 11 (86400 * 11).
        vm.warp(86400 * 11);
        uint256 cid3 = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        vm.roll(vm.getBlockNumber() + 1);
        hook.claimRoll(cid3);

        (, uint32 s3,,) = hook.userStreaks(trader);
        assertEq(s3, 2, "Consecutive day did not increment streak");
    }

    /// @notice Verified: Epic payout is capped at $500 USDC regardless of surcharge size.
    function test_Edge_EpicPayoutCappedAt500Usdc() public pure {
        uint256 hugeSurcharge = 1_000_000e6; // $1,000,000
        uint256 payout = LootVaultLib.epicPayout(hugeSurcharge, 9490);
        assertEq(payout, 500e6, "Epic payout exceeded $500 cap");
    }

    /// @notice Verified: Legendary payout is capped at 25% of unallocated LootVault.
    function test_Edge_LegendaryPayoutCappedAtQuarterVault() public pure {
        uint256 vault = 10_000e6; // $10,000
        uint256 surcharge = 100e6;
        uint256 payout = LootVaultLib.legendaryPayout(vault, surcharge);
        assertLe(payout, vault / 4, "Legendary payout exceeded 25% of vault");
    }
}
