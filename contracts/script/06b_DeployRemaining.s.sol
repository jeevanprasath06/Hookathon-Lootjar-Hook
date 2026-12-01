// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { console2 } from "forge-std/console2.sol";
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { IPositionManager } from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import { IAllowanceTransfer } from "@uniswap/v4-periphery/src/interfaces/IPermit2Forwarder.sol";

import { BaseScript } from "./BaseScript.sol";
import { LootJarHook } from "../src/LootJarHook.sol";
import { LootPositionCustody } from "../src/LootPositionCustody.sol";
import { LpPityLedger } from "../src/LpPityLedger.sol";
import { LpPityValuator, ILpPricingHook } from "../src/LpPityValuator.sol";
import { DecayMathHelper } from "../src/DecayMathHelper.sol";
import { JudgeJitProbe, IProbeCustody } from "../src/JudgeJitProbe.sol";

contract DeployRemainingScript is BaseScript {
    uint256 private constant SEPOLIA_CHAIN_ID = 11155111;

    function run() external {
        require(block.chainid == SEPOLIA_CHAIN_ID, "Sepolia only");
        uint256 key = getPrivateKey();
        address deployer = vm.addr(key);

        address manager = vm.envAddress("POOL_MANAGER");
        address positionManager = vm.envAddress("POSITION_MANAGER");
        address permit2 = vm.envAddress("PERMIT2_ADDRESS");
        address hookAddr = 0xEF6DC7A942D87681aE68C81EDA297b79B720aAC4;

        LootJarHook hook = LootJarHook(hookAddr);
        require(hook.owner() == deployer, "deployer must be hook owner");
        require(hook.pityCustody() == address(0), "custody already set");

        vm.startBroadcast(key);

        LootPositionCustody custody = new LootPositionCustody(
            IPoolManager(manager), IPositionManager(positionManager), IAllowanceTransfer(permit2), address(hook)
        );
        LpPityLedger ledger = new LpPityLedger(deployer, address(custody));
        LpPityValuator valuator = new LpPityValuator(IPoolManager(manager), ILpPricingHook(address(hook)));
        custody.configure(ledger, valuator);
        hook.setPityCustody(address(custody));
        JudgeJitProbe probe = new JudgeJitProbe(IProbeCustody(address(custody)));
        DecayMathHelper helper = new DecayMathHelper();

        vm.stopBroadcast();

        console2.log("LootPositionCustody", address(custody));
        console2.log("LpPityLedger", address(ledger));
        console2.log("LpPityValuator", address(valuator));
        console2.log("JudgeJitProbe", address(probe));
        console2.log("DecayMathHelper", address(helper));
    }
}
