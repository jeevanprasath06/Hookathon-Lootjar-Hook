// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { BaseScript } from "./BaseScript.sol";
import { console2 } from "forge-std/console2.sol";
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { IPositionManager } from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import { IAllowanceTransfer } from "@uniswap/v4-periphery/src/interfaces/IPermit2Forwarder.sol";
import { LootJarHook } from "../src/LootJarHook.sol";
import { LootPositionCustody } from "../src/LootPositionCustody.sol";
import { LpPityLedger } from "../src/LpPityLedger.sol";
import { LpPityValuator, ILpPricingHook } from "../src/LpPityValuator.sol";

/// @notice Deploys custody components and prints owner calls when governance is a multisig.
contract DeployPityCustodyScript is BaseScript {
    error HookCustodyUnsupported();
    error HookCustodyAlreadySet();

    function run() external returns (LootPositionCustody custody, LpPityLedger ledger, LpPityValuator valuator) {
        uint256 deployerKey = getPrivateKey();
        address deployer = vm.addr(deployerKey);
        LootJarHook hook = LootJarHook(vm.envAddress("HOOK_ADDRESS"));
        IPoolManager manager = IPoolManager(vm.envAddress("POOL_MANAGER"));
        IPositionManager positionManager = IPositionManager(vm.envAddress("POSITION_MANAGER"));
        IAllowanceTransfer permit2 = IAllowanceTransfer(vm.envAddress("PERMIT2_ADDRESS"));
        require(address(hook.poolManager()) == address(manager), "hook manager mismatch");
        address governance = hook.owner();

        // Fail before broadcast: older hooks cannot bind custody, and the binding is one-time.
        try hook.pityCustody() returns (address existing) {
            if (existing != address(0)) revert HookCustodyAlreadySet();
        } catch {
            revert HookCustodyUnsupported();
        }

        vm.startBroadcast(deployerKey);
        custody = new LootPositionCustody(manager, positionManager, permit2, address(hook));
        ledger = new LpPityLedger(governance, address(custody));
        valuator = new LpPityValuator(manager, ILpPricingHook(address(hook)));
        if (deployer == governance) {
            custody.configure(ledger, valuator);
            hook.setPityCustody(address(custody));
        }
        vm.stopBroadcast();

        console2.log("Custody:", address(custody));
        console2.log("Ledger:", address(ledger));
        console2.log("Valuator:", address(valuator));
        if (deployer != governance) {
            console2.log("Governance must call custody.configure and hook.setPityCustody:");
            console2.logBytes(abi.encodeCall(LootPositionCustody.configure, (ledger, valuator)));
            console2.logBytes(abi.encodeCall(LootJarHook.setPityCustody, (address(custody))));
        }
    }
}
