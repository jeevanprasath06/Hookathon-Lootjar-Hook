// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarTestBase } from "./LootJarTestBase.sol";
import { LootPositionCustody } from "../src/LootPositionCustody.sol";
import { LpPityLedger } from "../src/LpPityLedger.sol";
import { LpPityValuator, ILpPricingHook } from "../src/LpPityValuator.sol";
import { PositionManager } from "@uniswap/v4-periphery/src/PositionManager.sol";
import { IPositionDescriptor } from "@uniswap/v4-periphery/src/interfaces/IPositionDescriptor.sol";
import { IWETH9 } from "@uniswap/v4-periphery/src/interfaces/external/IWETH9.sol";
import { IAllowanceTransfer } from "@uniswap/v4-periphery/src/interfaces/IPermit2Forwarder.sol";
import { IERC20 } from "forge-std/interfaces/IERC20.sol";
import { PoolId } from "@uniswap/v4-core/src/types/PoolId.sol";

contract MockPermit2ForCustody {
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

contract LootPositionCustodyTest is LootJarTestBase {
    LootPositionCustody internal custody;
    PositionManager internal posm;
    LpPityLedger internal ledger;

    function setUp() public override {
        super.setUp();
        MockPermit2ForCustody permit = new MockPermit2ForCustody();
        posm = new PositionManager(
            manager, IAllowanceTransfer(address(permit)), 100_000, IPositionDescriptor(address(0)), IWETH9(address(0))
        );
        custody = new LootPositionCustody(manager, posm, IAllowanceTransfer(address(permit)), address(hook));
        ledger = new LpPityLedger(address(this), address(custody));
        LpPityValuator valuator = new LpPityValuator(manager, ILpPricingHook(address(hook)));
        custody.configure(ledger, valuator);
        hook.setPityCustody(address(custody));
        vm.startPrank(trader);
        usdcToken.approve(address(custody), type(uint256).max);
        wethToken.approve(address(custody), type(uint256).max);
        vm.stopPrank();
    }

    function test_OpenAndClosePosition() public {
        vm.prank(trader);
        uint256 id = custody.openPosition(key, -600, 600, 1e10, 1e12, 1e12, block.timestamp + 60);
        assertEq(posm.ownerOf(id), address(custody));
        assertEq(custody.position(id).owner, trader);
        assertEq(posm.getPositionLiquidity(id), 1e10);
        vm.prank(attacker);
        vm.expectRevert(LootPositionCustody.Unauthorized.selector);
        custody.close(id, 0, 0, block.timestamp + 60);
        vm.roll(vm.getBlockNumber() + 1);
        vm.prank(trader);
        custody.close(id, 0, 0, block.timestamp + 60);
        assertEq(custody.position(id).owner, address(0));
    }

    function test_IncreaseAndPartialRemoval() public {
        vm.startPrank(trader);
        uint256 id = custody.openPosition(key, -600, 600, 1e10, 1e10, 1e10, block.timestamp + 60);
        custody.increase(id, 1e10, 1e10, 1e10, block.timestamp + 60);
        assertEq(posm.getPositionLiquidity(id), 2e10);
        // The hook enforces the lock inside the PoolManager callback; errors are wrapped by v4.
        vm.expectRevert();
        custody.decrease(id, 1e10, 0, 0, block.timestamp + 60);
        vm.roll(vm.getBlockNumber() + 1);
        custody.decrease(id, 1e10, 0, 0, block.timestamp + 60);
        assertEq(posm.getPositionLiquidity(id), 1e10);
        custody.decrease(id, 0, 0, 0, block.timestamp + 60);
        custody.close(id, 0, 0, block.timestamp + 60);
        vm.stopPrank();
    }

    function test_CustodyRecordsAndRemovesPity() public {
        ledger.setRate(PoolId.unwrap(poolId), 1e16);
        vm.warp(vm.getBlockTimestamp() + 1800);
        vm.startPrank(trader);
        uint256 id = custody.openPosition(key, -600, 600, 1e10, 1e10, 1e10, block.timestamp + 60);
        uint256 beforeBonus = custody.bonusOf(PoolId.unwrap(poolId), trader);
        assertGt(beforeBonus, 0);
        vm.roll(vm.getBlockNumber() + 1);
        custody.decrease(id, 5e9, 0, 0, block.timestamp + 60);
        assertEq(custody.bonusOf(PoolId.unwrap(poolId), trader), beforeBonus / 2);
        custody.close(id, 0, 0, block.timestamp + 60);
        assertEq(custody.bonusOf(PoolId.unwrap(poolId), trader), 0);
        vm.stopPrank();
    }

    function test_LiquidityBonusAppliedToCommitment() public {
        ledger.setRate(PoolId.unwrap(poolId), 1e16);
        vm.warp(vm.getBlockTimestamp() + 1800);
        vm.prank(trader);
        custody.openPosition(key, -600, 600, 1e10, 1e10, 1e10, block.timestamp + 60);
        uint256 bonus = custody.bonusOf(PoolId.unwrap(poolId), trader) / 1e18;
        assertGt(bonus, 0);
        uint256 commitmentId = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        (,,, uint16 threshold,,,,,) = hook.rollCommitments(commitmentId);
        uint256 points = bonus > 20 ? 20 : bonus;
        assertEq(threshold, 9490 - 25 * points);
    }

    function test_RecoveryTracksExistingLiquidityWithoutCredit() public {
        bytes32 pool = PoolId.unwrap(poolId);
        ledger.setRate(pool, 1e16);
        vm.warp(vm.getBlockTimestamp() + 1800);
        vm.prank(trader);
        uint256 id = custody.openPosition(key, -600, 600, 1e10, 1e10, 1e10, block.timestamp + 60);
        assertGt(custody.bonusOf(pool, trader), 0);
        vm.mockCallRevert(address(ledger), abi.encodeWithSelector(ledger.recordRemove.selector), "");
        vm.roll(vm.getBlockNumber() + 1);
        vm.prank(trader);
        custody.decrease(id, 2e9, 0, 0, block.timestamp + 60);
        assertTrue(custody.accountingDisabled());
        vm.clearMockedCalls();
        LpPityLedger fresh = new LpPityLedger(address(this), address(custody));
        vm.prank(attacker);
        vm.expectRevert(LootPositionCustody.Unauthorized.selector);
        custody.recoverAccounting(fresh);
        vm.expectRevert(LootPositionCustody.InvalidConfiguration.selector);
        custody.recoverAccounting(ledger);
        custody.recoverAccounting(fresh);
        assertEq(custody.bonusOf(pool, trader), 0);
        fresh.setRate(pool, 1e16);
        vm.prank(trader);
        custody.decrease(id, 3e9, 0, 0, block.timestamp + 60);
        (,, uint128 tracked,, uint256 credit) = fresh.positions(id);
        assertEq(tracked, 5e9);
        assertEq(credit, 0);
        vm.prank(trader);
        custody.increase(id, 1e9, 1e10, 1e10, block.timestamp + 60);
        (,, tracked,,) = fresh.positions(id);
        assertEq(tracked, 6e9);
        assertFalse(custody.accountingDisabled());
        assertGt(custody.bonusOf(pool, trader), 0);
    }

    function test_RecoveryFirstTouchIsIncrease() public {
        vm.prank(trader);
        uint256 id = custody.openPosition(key, -600, 600, 1e10, 1e10, 1e10, block.timestamp + 60);
        vm.mockCallRevert(address(ledger), abi.encodeWithSelector(ledger.recordAdd.selector), "");
        vm.prank(trader);
        custody.increase(id, 1e9, 1e10, 1e10, block.timestamp + 60);
        vm.clearMockedCalls();
        LpPityLedger wrong = new LpPityLedger(address(this), address(123));
        vm.expectRevert(LootPositionCustody.InvalidConfiguration.selector);
        custody.recoverAccounting(wrong);
        LpPityLedger fresh = new LpPityLedger(address(this), address(custody));
        custody.recoverAccounting(fresh);
        vm.prank(trader);
        custody.increase(id, 2e9, 1e10, 1e10, block.timestamp + 60);
        (,, uint128 tracked,, uint256 credit) = fresh.positions(id);
        assertEq(tracked, 13e9);
        assertEq(credit, 0);
        vm.roll(vm.getBlockNumber() + 1);
        vm.prank(trader);
        custody.close(id, 0, 0, block.timestamp + 60);
        assertFalse(custody.accountingDisabled());
    }
}
