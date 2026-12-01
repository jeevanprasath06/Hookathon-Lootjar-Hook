// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { Test } from "forge-std/Test.sol";
import { console2 } from "forge-std/console2.sol";
import { LpPityLedger } from "../src/LpPityLedger.sol";

contract TraceRecordAddTest is Test {
    function testTraceRecordAdd() public {
        vm.createSelectFork("https://ethereum-sepolia-rpc.publicnode.com", 12236151);
        address custody = 0x1d95e85f0b755a7AA25f697c38a120F133E5CcBd;
        address ledgerAddr = 0x4A9610581629A9FB7849A3891C3c2D94FFd3357B;
        LpPityLedger ledger = LpPityLedger(ledgerAddr);

        bytes32 pid = 0x24d8fc7d814c81289f57cff65d37618ce9f4f045a4a37bafb1e0ffcb766acae0;
        address user = 0x7858A367123752C6a87ad8c67315277C651aDcFC;

        vm.prank(custody);
        uint256 gBefore = gasleft();
        ledger.recordAdd(42692, pid, user, 35000000000000000, 1091694320);
        uint256 gUsed = gBefore - gasleft();
        console2.log("Gas used inside recordAdd:", gUsed);
    }
}
