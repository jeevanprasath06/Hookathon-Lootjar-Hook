// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { BaseScript } from "./BaseScript.sol";
import { console2 } from "forge-std/console2.sol";
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { PoolSwapTest } from "@uniswap/v4-core/src/test/PoolSwapTest.sol";

contract DeployPoolSwapTestScript is BaseScript {
    function run() external returns (address swapRouterAddr) {
        uint256 deployerPrivateKey = getPrivateKey();
        address poolManagerAddr = vm.envAddress("POOL_MANAGER");

        vm.startBroadcast(deployerPrivateKey);
        PoolSwapTest router = new PoolSwapTest(IPoolManager(poolManagerAddr));
        swapRouterAddr = address(router);
        console2.log("Deployed PoolSwapTest:", swapRouterAddr);
        vm.stopBroadcast();
    }
}
