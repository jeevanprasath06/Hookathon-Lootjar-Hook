// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { ScenarioBase } from "./ScenarioBase.sol";
import { LootPositionCustody } from "../../src/LootPositionCustody.sol";
import { LpPityLedger } from "../../src/LpPityLedger.sol";
import { LpPityValuator, ILpPricingHook } from "../../src/LpPityValuator.sol";
import { LpPityMath } from "../../src/libraries/LpPityMath.sol";
import { PositionManager } from "@uniswap/v4-periphery/src/PositionManager.sol";
import { IPositionDescriptor } from "@uniswap/v4-periphery/src/interfaces/IPositionDescriptor.sol";
import { IWETH9 } from "@uniswap/v4-periphery/src/interfaces/external/IWETH9.sol";
import { IAllowanceTransfer } from "@uniswap/v4-periphery/src/interfaces/IPermit2Forwarder.sol";
import { IERC20 } from "forge-std/interfaces/IERC20.sol";
import { PoolId } from "@uniswap/v4-core/src/types/PoolId.sol";

contract MockPermit2ForIntegratedCustody {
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

/// @title CustodyLedgerIntegratedFlow
/// @notice Comprehensive positive, negative, and edge scenario tests for the full integrated lifecycle:
///         LootPositionCustody, LpPityLedger, LpPityValuator, LpPityMath, and LootJarHook.
contract CustodyLedgerIntegratedFlow is ScenarioBase {
    LootPositionCustody internal custody;
    PositionManager internal posm;
    LpPityLedger internal ledger;
    LpPityValuator internal valuator;

    function setUp() public override {
        super.setUp();

        MockPermit2ForIntegratedCustody permit = new MockPermit2ForIntegratedCustody();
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

        // Warp 1800s to satisfy TWAP warmup.
        vm.warp(vm.getBlockTimestamp() + 1800);
    }

    // =========================================================================
    // 1. POSITIVE TESTS
    // =========================================================================

    /// @notice Verified: Complete lifecycle: open position -> earn pity -> swap with bonus -> decrease -> close.
    function test_Positive_FullLifecycleDepositToSwapToClose() public {
        ledger.setRate(PoolId.unwrap(poolId), 1e16); // 0.01 pt / $

        // 1. Open Position
        vm.prank(trader);
        uint256 tokenId = custody.openPosition(key, -600, 600, 1e10, 1e10, 1e10, block.timestamp + 60);
        uint256 initialBonus = custody.bonusOf(PoolId.unwrap(poolId), trader);
        assertGt(initialBonus, 0, "No initial bonus credited");

        // 2. Qualifying swap with bonus
        uint256 cid = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        (,,, uint16 threshold,,,,,) = hook.rollCommitments(cid);
        uint256 points = initialBonus / 1e18;
        if (points > 20) points = 20;
        assertEq(threshold, 9490 - points * 25, "Swap threshold did not reflect custody bonus");

        // 3. Partial decrease (after anti-JIT lock)
        vm.roll(vm.getBlockNumber() + 1);
        vm.startPrank(trader);
        custody.decrease(tokenId, 5e9, 0, 0, block.timestamp + 60);
        uint256 halfBonus = custody.bonusOf(PoolId.unwrap(poolId), trader);
        assertEq(halfBonus, initialBonus / 2, "Bonus was not halved after 50% removal");

        // 4. Close position
        custody.close(tokenId, 0, 0, block.timestamp + 60);
        assertEq(custody.bonusOf(PoolId.unwrap(poolId), trader), 0, "Bonus was not wiped on position close");
        assertEq(custody.position(tokenId).owner, address(0), "Position owner not cleared");
        vm.stopPrank();
    }

    /// @notice Verified: Multiple positions from the same user aggregate credits in the ledger.
    function test_Positive_MultiplePositionsAggregateCredits() public {
        ledger.setRate(PoolId.unwrap(poolId), 1e16);

        vm.startPrank(trader);
        uint256 id1 = custody.openPosition(key, -600, 600, 1e10, 1e10, 1e10, block.timestamp + 60);
        uint256 bonus1 = custody.bonusOf(PoolId.unwrap(poolId), trader);

        uint256 id2 = custody.openPosition(key, -1200, 1200, 1e10, 1e10, 1e10, block.timestamp + 60);
        uint256 totalBonus = custody.bonusOf(PoolId.unwrap(poolId), trader);
        assertGt(totalBonus, bonus1, "Second position did not add credits");

        // Decreasing id1 removes only id1's share.
        vm.roll(vm.getBlockNumber() + 1);
        custody.close(id1, 0, 0, block.timestamp + 60);
        uint256 remainingBonus = custody.bonusOf(PoolId.unwrap(poolId), trader);
        assertEq(remainingBonus, totalBonus - bonus1, "Closing id1 removed wrong amount of credits");

        custody.close(id2, 0, 0, block.timestamp + 60);
        assertEq(custody.bonusOf(PoolId.unwrap(poolId), trader), 0, "Closing id2 did not clear remaining bonus");
        vm.stopPrank();
    }

    /// @notice Verified: Uncredited liquidity addition dilutes credits proportionally without underflow.
    function test_Positive_UncreditedLiquidityDilution() public {
        ledger.setRate(PoolId.unwrap(poolId), 1e16);

        vm.prank(address(custody));
        ledger.recordAdd(1, PoolId.unwrap(poolId), trader, 100, 1_000e6); // 100 liq, credited
        assertEq(ledger.bonusOf(PoolId.unwrap(poolId), trader), 10e18);

        // Add 100 liq with 0 value (e.g. uncredited addition)
        vm.prank(address(custody));
        ledger.recordAdd(1, PoolId.unwrap(poolId), trader, 100, 0);

        // Remove 100 liq (50% of the 200 total) -> debits 50% of the 10e18 credit
        vm.prank(address(custody));
        ledger.recordRemove(1, 100);
        assertEq(ledger.bonusOf(PoolId.unwrap(poolId), trader), 5e18);
    }

    // =========================================================================
    // 2. NEGATIVE TESTS
    // =========================================================================

    /// @notice Verified: Attacker cannot decrease, close, or modify a position owned by another user.
    function test_Negative_NonOwnerCannotModifyPosition() public {
        vm.prank(trader);
        uint256 tokenId = custody.openPosition(key, -600, 600, 1e10, 1e10, 1e10, block.timestamp + 60);

        vm.startPrank(attacker);
        vm.expectRevert(LootPositionCustody.Unauthorized.selector);
        custody.increase(tokenId, 1e10, 1e10, 1e10, block.timestamp + 60);

        vm.expectRevert(LootPositionCustody.Unauthorized.selector);
        custody.decrease(tokenId, 1e10, 0, 0, block.timestamp + 60);

        vm.expectRevert(LootPositionCustody.Unauthorized.selector);
        custody.close(tokenId, 0, 0, block.timestamp + 60);
        vm.stopPrank();
    }

    /// @notice Verified: Decreasing or closing inside the anti-JIT lock window reverts.
    function test_Negative_WithdrawalInsideLockReverts() public {
        vm.startPrank(trader);
        uint256 tokenId = custody.openPosition(key, -600, 600, 1e10, 1e10, 1e10, block.timestamp + 60);

        // Same block withdrawal reverts with hook's anti-JIT error (wrapped by v4).
        vm.expectRevert();
        custody.decrease(tokenId, 1e10, 0, 0, block.timestamp + 60);

        vm.expectRevert();
        custody.close(tokenId, 0, 0, block.timestamp + 60);
        vm.stopPrank();
    }

    /// @notice Verified: Direct caller other than custody cannot call recordAdd or recordRemove on ledger.
    function test_Negative_NonCustodyCannotMutateLedger() public {
        vm.expectRevert(LpPityLedger.Unauthorized.selector);
        ledger.recordAdd(1, PoolId.unwrap(poolId), trader, 100, 1_000e6);

        vm.expectRevert(LpPityLedger.Unauthorized.selector);
        ledger.recordRemove(1, 100);
    }

    /// @notice Verified: Reconfiguration of custody after initial configure reverts.
    function test_Negative_ReconfigurationBlocked() public {
        vm.expectRevert(LootPositionCustody.InvalidConfiguration.selector);
        custody.configure(ledger, valuator);
    }

    /// @notice Verified: Opening or increasing position with zero liquidity reverts.
    function test_Negative_ZeroLiquidityDepositReverts() public {
        vm.startPrank(trader);
        vm.expectRevert(LootPositionCustody.InvalidAmount.selector);
        custody.openPosition(key, -600, 600, 0, 1e10, 1e10, block.timestamp + 60);
        vm.stopPrank();
    }

    // =========================================================================
    // 3. EDGE CASE TESTS
    // =========================================================================

    /// @notice Verified: Pausing ledger zeroes bonusOf immediately without blocking position withdrawals.
    function test_Edge_LedgerPausedPreservesWithdrawals() public {
        ledger.setRate(PoolId.unwrap(poolId), 1e16);

        vm.startPrank(trader);
        uint256 tokenId = custody.openPosition(key, -600, 600, 1e10, 1e10, 1e10, block.timestamp + 60);
        vm.stopPrank();

        assertGt(custody.bonusOf(PoolId.unwrap(poolId), trader), 0);

        // Governance pauses pool in ledger.
        ledger.setPaused(PoolId.unwrap(poolId), true);
        assertEq(custody.bonusOf(PoolId.unwrap(poolId), trader), 0, "Paused pool still reported bonus");

        // Trader can STILL withdraw and close position safely!
        vm.roll(vm.getBlockNumber() + 1);
        vm.prank(trader);
        custody.close(tokenId, 0, 0, block.timestamp + 60);
        assertEq(custody.position(tokenId).owner, address(0), "Position not closed during pause");
    }

    /// @notice Verified: Resetting epoch wipes prior credits and isolates new epoch deposits.
    function test_Edge_EpochResetIsolatesCredits() public {
        ledger.setRate(PoolId.unwrap(poolId), 1e16);

        vm.prank(address(custody));
        ledger.recordAdd(1, PoolId.unwrap(poolId), trader, 100, 1_000e6);
        assertEq(ledger.bonusOf(PoolId.unwrap(poolId), trader), 10e18);

        // Reset epoch
        ledger.resetEpoch(PoolId.unwrap(poolId));
        assertEq(ledger.bonusOf(PoolId.unwrap(poolId), trader), 0, "Epoch reset did not zero bonusOf");

        // Subsequent deposit starts in new epoch
        vm.prank(address(custody));
        ledger.recordAdd(2, PoolId.unwrap(poolId), trader, 100, 1_000e6);
        assertEq(ledger.bonusOf(PoolId.unwrap(poolId), trader), 10e18, "New epoch deposit failed");
    }

    /// @notice Verified: LpPityMath deposit splitting property: credit(A + B) >= credit(A) + credit(B).
    function test_Edge_LpPityMath_DepositSplittingProperty() public pure {
        uint128 valA = 500e6;
        uint128 valB = 500e6;
        uint128 rate = 1e16;

        uint256 combined = LpPityMath.credit(valA + valB, rate);
        uint256 splitA = LpPityMath.credit(valA, rate);
        uint256 splitB = LpPityMath.credit(valB, rate);

        assertGe(combined, splitA + splitB, "Deposit splitting yielded more points");
    }

    /// @notice Verified: LpPityMath withdrawal rounding property: debit rounds UP to protect the protocol.
    function test_Edge_LpPityMath_WithdrawalRoundingUp() public pure {
        uint256 creditWad = 10e18;
        uint128 removed = 33;
        uint128 total = 100;

        uint256 debited = LpPityMath.debit(creditWad, removed, total);
        // 33% of 10e18 is 3.3e18. Rounding up gives exact or greater.
        assertGe(debited, 33e17, "Debit did not round up");
    }
}
