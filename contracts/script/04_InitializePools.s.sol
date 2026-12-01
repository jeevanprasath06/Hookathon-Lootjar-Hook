// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { BaseScript } from "./BaseScript.sol";
import { console2 } from "forge-std/console2.sol";
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { LPFeeLibrary } from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { LootJarHook } from "../src/LootJarHook.sol";
import { ScriptPricing } from "./ScriptPricing.sol";

interface IERC20Metadata {
    function decimals() external view returns (uint8);
}

contract InitializePoolsScript is BaseScript {
    function run() external {
        uint256 deployerPrivateKey = getPrivateKey();
        address poolManagerAddr = vm.envAddress("POOL_MANAGER");
        address hookAddr = vm.envAddress("HOOK_ADDRESS");
        address usdcAddr = vm.envAddress("USDC_ADDRESS");
        address wethAddr = vm.envAddress("WETH_ADDRESS");
        address curator = vm.addr(deployerPrivateKey);

        IPoolManager manager = IPoolManager(poolManagerAddr);
        LootJarHook hook = LootJarHook(hookAddr);

        // Sort currencies so currency0 < currency1
        (Currency c0, Currency c1) = usdcAddr < wethAddr
            ? (Currency.wrap(usdcAddr), Currency.wrap(wethAddr))
            : (Currency.wrap(wethAddr), Currency.wrap(usdcAddr));

        PoolKey memory key = PoolKey({
            currency0: c0, currency1: c1, fee: LPFeeLibrary.DYNAMIC_FEE_FLAG, tickSpacing: 60, hooks: IHooks(hookAddr)
        });

        vm.startBroadcast(deployerPrivateKey);

        // 1. Authorize pool on hook. WETH/USDC is a volatile pair, so the default lock is one block.
        // Stable pairs must be authorized with a longer explicit lock (e.g. 100 blocks).
        uint256 lockBlocksRaw = vm.envOr("POOL_LOCK_BLOCKS", uint256(1));
        require(lockBlocksRaw >= 1 && lockBlocksRaw <= 1_000, "POOL_LOCK_BLOCKS out of range");
        // Safe: bounded by the require immediately above.
        // forge-lint: disable-next-line(unsafe-typecast)
        hook.authorizePool(key, curator, 0, uint32(lockBlocksRaw));
        console2.log("Authorized WETH/USDC pool on LootJarHook with lockBlocks:", lockBlocksRaw);

        // 2. Initialize pool on PoolManager at a decimals-aware price.
        uint256 wethPriceUsd = vm.envOr("WETH_PRICE_USD", uint256(3_000 * 1e6));
        uint8 usdcDecimals = IERC20Metadata(usdcAddr).decimals();
        uint8 wethDecimals = IERC20Metadata(wethAddr).decimals();
        require(usdcDecimals <= 18, "USDC decimals too large");

        uint8 dec0 = Currency.unwrap(c0) == usdcAddr ? usdcDecimals : wethDecimals;
        uint8 dec1 = Currency.unwrap(c1) == usdcAddr ? usdcDecimals : wethDecimals;
        uint256 price1Per0 = Currency.unwrap(c0) == usdcAddr
            ? (1e18 * (uint256(10) ** uint256(usdcDecimals))) / wethPriceUsd
            : wethPriceUsd * (uint256(10) ** uint256(18 - usdcDecimals));

        uint160 sqrtPriceX96 = ScriptPricing.sqrtPriceX96(price1Per0, dec0, dec1);
        manager.initialize(key, sqrtPriceX96);
        console2.log("Initialized WETH/USDC pool on PoolManager");
        console2.log("WETH price (USDC raw):", wethPriceUsd);
        console2.log("sqrtPriceX96:", uint256(sqrtPriceX96));

        vm.stopBroadcast();
    }
}
