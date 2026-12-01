// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { Test } from "forge-std/Test.sol";
import { LpPityLedger } from "../src/LpPityLedger.sol";

contract LpPityLedgerTest is Test {
    LpPityLedger internal ledger;
    address internal custody = address(11);
    address internal user = address(12);
    bytes32 internal pool = keccak256("pool");

    function setUp() public {
        ledger = new LpPityLedger(address(this), custody);
    }

    function test_DepositAndProportionalRemoval() public {
        ledger.setRate(pool, 1e16);
        vm.prank(custody);
        ledger.recordAdd(1, pool, user, 100, 1_000e6);
        assertEq(ledger.bonusOf(pool, user), 10e18);
        vm.prank(custody);
        ledger.recordRemove(1, 25);
        assertEq(ledger.bonusOf(pool, user), 75e17);
        vm.prank(custody);
        ledger.recordRemove(1, 75);
        assertEq(ledger.bonusOf(pool, user), 0);
    }

    function test_UncreditedLiquidityDilutesProportionally() public {
        ledger.setRate(pool, 1e16);
        vm.startPrank(custody);
        ledger.recordAdd(1, pool, user, 100, 1_000e6);
        ledger.recordAdd(1, pool, user, 100, 0);
        ledger.recordRemove(1, 100);
        vm.stopPrank();
        assertEq(ledger.bonusOf(pool, user), 5e18);
    }

    function test_ResetDoesNotReviveOldCredit() public {
        ledger.setRate(pool, 1e16);
        vm.prank(custody);
        ledger.recordAdd(1, pool, user, 100, 1_000e6);
        ledger.resetEpoch(pool);
        assertEq(ledger.bonusOf(pool, user), 0);
        vm.startPrank(custody);
        ledger.recordAdd(1, pool, user, 100, 1_000e6);
        ledger.recordRemove(1, 100);
        vm.stopPrank();
        assertEq(ledger.bonusOf(pool, user), 5e18);
    }

    function test_OnlyCustodyAndOwnerCanMutate() public {
        vm.expectRevert(LpPityLedger.Unauthorized.selector);
        ledger.recordAdd(1, pool, user, 100, 1_000e6);
        vm.prank(user);
        vm.expectRevert(LpPityLedger.Unauthorized.selector);
        ledger.setRate(pool, 1);
    }

    function test_PauseAndRateChangesPreserveExistingCredits() public {
        ledger.setRate(pool, 1e16);
        vm.prank(custody);
        ledger.recordAdd(1, pool, user, 100, 1_000e6);
        ledger.setRate(pool, 0);
        assertEq(ledger.bonusOf(pool, user), 10e18);
        ledger.setPaused(pool, true);
        assertEq(ledger.bonusOf(pool, user), 0);
        ledger.setPaused(pool, false);
        assertEq(ledger.bonusOf(pool, user), 10e18);
    }
}
