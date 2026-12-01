// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { BaseScript } from "./BaseScript.sol";
import { console2 } from "forge-std/console2.sol";
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { Hooks } from "@uniswap/v4-core/src/libraries/Hooks.sol";
import { HookMiner } from "@uniswap/v4-periphery/test/shared/HookMiner.sol";
import { LootJarHook } from "../src/LootJarHook.sol";
import { ITokenJar } from "../src/interfaces/ITokenJar.sol";

contract DeployHookScript is BaseScript {
    // Exact 6-callback flag mask: 0x2AC4 (10948)
    uint160 constant FLAGS = uint160(
        Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
            | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG
    );

    // Standard Foundry CREATE2 Deployer Proxy
    address constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;

    function run() external returns (address hookAddress) {
        uint256 deployerPrivateKey = getPrivateKey();
        address poolManager = vm.envAddress("POOL_MANAGER");
        address usdcAddress = vm.envAddress("USDC_ADDRESS");
        address tokenJarAddress = vm.envAddress("TOKEN_JAR_ADDRESS");
        uint256 defaultMinSwapUSD = vm.envOr("MIN_SWAP_USD", uint256(10 * 1e6)); // $10 on L2 testnet
        require(defaultMinSwapUSD <= type(uint128).max, "MIN_SWAP_USD too large");
        // forge-lint: disable-next-line(unsafe-typecast)
        uint128 minSwapUsd = uint128(defaultMinSwapUSD);

        address deployer = vm.addr(deployerPrivateKey);
        address hookOwner = vm.envOr("HOOK_OWNER", deployer);

        bytes memory constructorArgs = abi.encode(
            IPoolManager(poolManager), ITokenJar(tokenJarAddress), hookOwner, Currency.wrap(usdcAddress), minSwapUsd
        );

        console2.log("Mining salt for CREATE2 address with 0x2AC4 flag mask...");
        (address expectedAddress, bytes32 salt) =
            HookMiner.find(CREATE2_DEPLOYER, FLAGS, type(LootJarHook).creationCode, constructorArgs);

        console2.log("Found salt:", vm.toString(salt));
        console2.log("Expected hook address:", expectedAddress);

        vm.startBroadcast(deployerPrivateKey);
        LootJarHook hook = new LootJarHook{ salt: salt }(
            IPoolManager(poolManager), ITokenJar(tokenJarAddress), hookOwner, Currency.wrap(usdcAddress), minSwapUsd
        );
        require(address(hook) == expectedAddress, "Hook address mismatch");
        vm.stopBroadcast();

        console2.log("LootJarHook successfully deployed to:", address(hook));
        return address(hook);
    }
}
