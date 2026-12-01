// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { BaseScript } from "./BaseScript.sol";
import { console2 } from "forge-std/console2.sol";
import { LootPositionCustody } from "../src/LootPositionCustody.sol";
import { LpPityLedger } from "../src/LpPityLedger.sol";

contract RecoverAccountingScript is BaseScript {
    uint256 private constant SEPOLIA_CHAIN_ID = 11155111;

    bytes32 private constant WETH_USDC_POOL_ID = 0x24d8fc7d814c81289f57cff65d37618ce9f4f045a4a37bafb1e0ffcb766acae0;
    bytes32 private constant WETH_PEPE_POOL_ID = 0x9451d447e0e8356c88bba9e7cc0e82a19900e583f88664ee4954f4e79a827863;
    bytes32 private constant PEPE_DOGE_POOL_ID = 0x8479fb97c11f80e55ef04fb925df4ed570b0228f9faba04f1268ff7f4df2c1e0;

    function run() external returns (address newLedgerAddress) {
        require(block.chainid == SEPOLIA_CHAIN_ID, "Sepolia only");
        uint256 key = getPrivateKey();
        address deployer = vm.addr(key);

        address custodyAddr = vm.envOr("CUSTODY_ADDRESS", 0x1d95e85f0b755a7AA25f697c38a120F133E5CcBd);
        LootPositionCustody custody = LootPositionCustody(custodyAddr);

        console2.log("Deployer:", deployer);
        console2.log("Custody:", custodyAddr);
        console2.log("Current accountingDisabled:", custody.accountingDisabled());
        console2.log("Current ledger:", address(custody.ledger()));

        require(custody.accountingDisabled(), "Accounting is not disabled; no recovery needed.");

        vm.startBroadcast(key);

        // 1. Deploy fresh LpPityLedger
        LpPityLedger newLedger = new LpPityLedger(deployer, custodyAddr);
        console2.log("Deployed new LpPityLedger at:", address(newLedger));

        // 2. Recover custody accounting
        custody.recoverAccounting(newLedger);
        console2.log("Recovered accounting on custody. accountingDisabled is now:", custody.accountingDisabled());
        require(!custody.accountingDisabled(), "Accounting recovery failed!");

        // 3. Set LP pity rate to 1e18 (1 pity point per USD) for all three pools
        newLedger.setRate(WETH_USDC_POOL_ID, 1e18);
        console2.log("Set WETH/USDC LP pity rate to 1e18");

        newLedger.setRate(WETH_PEPE_POOL_ID, 1e18);
        console2.log("Set WETH/PEPE LP pity rate to 1e18");

        newLedger.setRate(PEPE_DOGE_POOL_ID, 1e18);
        console2.log("Set PEPE/DOGE LP pity rate to 1e18");

        vm.stopBroadcast();

        newLedgerAddress = address(newLedger);
        console2.log("\n=== RECOVERY COMPLETE ===");
        console2.log("New LP Pity Ledger:", newLedgerAddress);
    }
}
