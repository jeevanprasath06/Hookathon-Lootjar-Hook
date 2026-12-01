// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { Script, console2 } from "forge-std/Script.sol";
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { Hooks } from "@uniswap/v4-core/src/libraries/Hooks.sol";
import { LPFeeLibrary } from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { HookMiner } from "@uniswap/v4-periphery/test/shared/HookMiner.sol";

import { LootJarHook } from "../src/LootJarHook.sol";
import { ITokenJar } from "../src/interfaces/ITokenJar.sol";
import { TokenJar } from "../src/tjar/TokenJar.sol";
import { ExchangeReleaser } from "../src/tjar/ExchangeReleaser.sol";
import { MockERC20 } from "../src/mocks/MockERC20.sol";

import { BaseScript } from "./BaseScript.sol";
import { ScriptPricing } from "./ScriptPricing.sol";

interface IERC20Metadata {
    function decimals() external view returns (uint8);
}

contract DeployAllScript is BaseScript {
    // Exact 6-callback flag mask: 0x2AC4 (10948)
    uint160 constant FLAGS = uint160(
        Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
            | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG
    );

    // Standard Foundry CREATE2 Deployer Proxy
    address constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;

    // Canonical Sepolia Uniswap v4 PoolManager
    address constant DEFAULT_SEPOLIA_POOL_MANAGER = 0xE03A1074c86CFeDd5C142C4F04F1a1536e203543;

    function run()
        external
        returns (address mockUsdc, address mockWeth, address mockPepe, address tokenJar, address hook, address releaser)
    {
        uint256 deployerPrivateKey = getPrivateKey();
        address deployer = vm.addr(deployerPrivateKey);

        address poolManagerAddr = vm.envOr("POOL_MANAGER", DEFAULT_SEPOLIA_POOL_MANAGER);
        address jarOwner = vm.envOr("TOKEN_JAR_OWNER", deployer);
        address hookOwner = vm.envOr("HOOK_OWNER", deployer);
        uint256 minSwapUsdInput = vm.envOr("MIN_SWAP_USD", uint256(10 * 1e6));
        require(minSwapUsdInput <= type(uint128).max, "MIN_SWAP_USD too large");
        // forge-lint: disable-next-line(unsafe-typecast)
        uint128 minSwapUsd = uint128(minSwapUsdInput);
        uint256 threshold = vm.envOr("TJAR_THRESHOLD", uint256(500 * 1e6));

        console2.log("=== Starting DeployAll on Sepolia ===");
        console2.log("Deployer Address:", deployer);
        console2.log("PoolManager Address:", poolManagerAddr);

        vm.startBroadcast(deployerPrivateKey);

        // 1. Deploy Mocks if not supplied
        address usdcAddr = vm.envOr("USDC_ADDRESS", address(0));
        address wethAddr = vm.envOr("WETH_ADDRESS", address(0));
        address pepeAddr = vm.envOr("PEPE_ADDRESS", address(0));

        if (usdcAddr == address(0)) {
            MockERC20 usdcToken = new MockERC20("USD Coin", "USDC", 6);
            usdcToken.mint(deployer, 1_000_000 * 1e6);
            usdcAddr = address(usdcToken);
            console2.log("Deployed MockUSDC:", usdcAddr);
        } else {
            console2.log("Using existing USDC:", usdcAddr);
        }
        mockUsdc = usdcAddr;

        if (wethAddr == address(0)) {
            MockERC20 wethToken = new MockERC20("Wrapped Ether", "WETH", 18);
            wethToken.mint(deployer, 1_000 * 1e18);
            wethAddr = address(wethToken);
            console2.log("Deployed MockWETH:", wethAddr);
        } else {
            console2.log("Using existing WETH:", wethAddr);
        }
        mockWeth = wethAddr;

        if (pepeAddr == address(0)) {
            MockERC20 pepeToken = new MockERC20("Pepe Token", "PEPE", 18);
            pepeToken.mint(deployer, 10_000_000_000 * 1e18);
            pepeAddr = address(pepeToken);
            console2.log("Deployed MockPEPE:", pepeAddr);
        } else {
            console2.log("Using existing PEPE:", pepeAddr);
        }
        mockPepe = pepeAddr;

        // 2. Deploy TokenJar
        TokenJar jarContract = new TokenJar(jarOwner);
        tokenJar = address(jarContract);
        console2.log("Deployed TokenJar:", tokenJar);

        // 3. Mine salt for LootJarHook using CREATE2 deployer
        bytes memory constructorArgs = abi.encode(
            IPoolManager(poolManagerAddr), ITokenJar(tokenJar), hookOwner, Currency.wrap(usdcAddr), minSwapUsd
        );

        console2.log("Mining CREATE2 salt for LootJarHook with flag mask 0x2AC4...");
        (address expectedHookAddr, bytes32 salt) =
            HookMiner.find(CREATE2_DEPLOYER, FLAGS, type(LootJarHook).creationCode, constructorArgs);
        console2.log("Mined Salt:", vm.toString(salt));
        console2.log("Expected Hook Address:", expectedHookAddr);

        // 4. Deploy LootJarHook via CREATE2
        LootJarHook hookContract = new LootJarHook{ salt: salt }(
            IPoolManager(poolManagerAddr), ITokenJar(tokenJar), hookOwner, Currency.wrap(usdcAddr), minSwapUsd
        );
        require(address(hookContract) == expectedHookAddr, "Hook address mismatch!");
        hook = address(hookContract);
        console2.log("Deployed LootJarHook:", hook);

        // 5. Deploy ExchangeReleaser & authorize on TokenJar
        ExchangeReleaser releaserContract = new ExchangeReleaser(jarContract, Currency.wrap(usdcAddr), hook, threshold);
        releaser = address(releaserContract);
        console2.log("Deployed ExchangeReleaser:", releaser);

        jarContract.setReleaser(releaser);
        console2.log("Authorized ExchangeReleaser on TokenJar");

        // 6. Authorize & Initialize WETH/USDC pool
        (Currency c0, Currency c1) = usdcAddr < wethAddr
            ? (Currency.wrap(usdcAddr), Currency.wrap(wethAddr))
            : (Currency.wrap(wethAddr), Currency.wrap(usdcAddr));

        PoolKey memory key = PoolKey({
            currency0: c0, currency1: c1, fee: LPFeeLibrary.DYNAMIC_FEE_FLAG, tickSpacing: 60, hooks: IHooks(hook)
        });

        // WETH/USDC is a volatile pair; stable pairs must pass an explicit longer lock.
        uint256 lockBlocksRaw = vm.envOr("POOL_LOCK_BLOCKS", uint256(1));
        require(lockBlocksRaw >= 1 && lockBlocksRaw <= 1_000, "POOL_LOCK_BLOCKS out of range");
        // Safe: bounded by the require immediately above.
        // forge-lint: disable-next-line(unsafe-typecast)
        hookContract.authorizePool(key, deployer, 0, uint32(lockBlocksRaw));
        console2.log("Authorized WETH/USDC pool on LootJarHook with lockBlocks:", lockBlocksRaw);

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
        IPoolManager(poolManagerAddr).initialize(key, sqrtPriceX96);
        console2.log("Initialized WETH/USDC pool on PoolManager");
        console2.log("WETH price (USDC raw):", wethPriceUsd);
        console2.log("sqrtPriceX96:", uint256(sqrtPriceX96));

        vm.stopBroadcast();

        console2.log("\n=== DEPLOYMENT COMPLETE ===");
        console2.log("MockUSDC:         ", mockUsdc);
        console2.log("MockWETH:         ", mockWeth);
        console2.log("MockPEPE:         ", mockPepe);
        console2.log("TokenJar:         ", tokenJar);
        console2.log("LootJarHook:      ", hook);
        console2.log("ExchangeReleaser: ", releaser);
    }
}
