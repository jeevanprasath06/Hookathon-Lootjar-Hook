// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { console2 } from "forge-std/console2.sol";
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { IPositionManager } from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import { IAllowanceTransfer } from "@uniswap/v4-periphery/src/interfaces/IPermit2Forwarder.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { Hooks } from "@uniswap/v4-core/src/libraries/Hooks.sol";
import { HookMiner } from "@uniswap/v4-periphery/test/shared/HookMiner.sol";

import { BaseScript } from "./BaseScript.sol";
import { LootJarHook } from "../src/LootJarHook.sol";
import { TokenJar } from "../src/tjar/TokenJar.sol";
import { ExchangeReleaser } from "../src/tjar/ExchangeReleaser.sol";
import { LootPositionCustody } from "../src/LootPositionCustody.sol";
import { LpPityLedger } from "../src/LpPityLedger.sol";
import { LpPityValuator, ILpPricingHook } from "../src/LpPityValuator.sol";
import { DecayMathHelper } from "../src/DecayMathHelper.sol";
import { JudgeJitProbe, IProbeCustody } from "../src/JudgeJitProbe.sol";

interface ITokenDecimals {
    function decimals() external view returns (uint8);
}

/// @notice Deploys a complete supported-testnet stack against existing tokens without admitting any pool.
/// @dev Preflight checks run before broadcasting. The configured owner must be the broadcaster
///      because this testnet script binds the jar, custody, and hook in the same deployment run.
contract DeployStackNoTokensScript is BaseScript {
    uint160 private constant FLAGS = uint160(
        Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
            | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG
    );
    address private constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    uint256 private constant SEPOLIA_CHAIN_ID = 11155111;
    uint256 private constant BASE_SEPOLIA_CHAIN_ID = 84532;

    function run() external {
        require(
            block.chainid == SEPOLIA_CHAIN_ID || block.chainid == BASE_SEPOLIA_CHAIN_ID,
            "unsupported testnet"
        );
        uint256 key = getPrivateKey();
        address deployer = vm.addr(key);
        require(vm.envAddress("HOOK_OWNER") == deployer, "HOOK_OWNER must be deployer");
        require(vm.envAddress("TOKEN_JAR_OWNER") == deployer, "TOKEN_JAR_OWNER must be deployer");

        address manager = vm.envAddress("POOL_MANAGER");
        address usdc = vm.envAddress("USDC_ADDRESS");
        address weth = vm.envAddress("WETH_ADDRESS");
        address pepe = vm.envAddress("PEPE_ADDRESS");
        address positionManager = vm.envAddress("POSITION_MANAGER");
        address permit2 = vm.envAddress("PERMIT2_ADDRESS");
        require(manager.code.length != 0 && positionManager.code.length != 0 && permit2.code.length != 0, "missing v4 dependency");
        require(usdc.code.length != 0 && weth.code.length != 0 && pepe.code.length != 0, "missing existing token");
        require(ITokenDecimals(usdc).decimals() == 6, "USDC decimals");
        require(ITokenDecimals(weth).decimals() == 18, "WETH decimals");
        require(ITokenDecimals(pepe).decimals() == 18, "PEPE decimals");
        require(usdc != weth && usdc != pepe && weth != pepe, "duplicate token");

        uint256 minSwapRaw = vm.envUint("MIN_SWAP_USD");
        require(minSwapRaw > 0 && minSwapRaw <= type(uint128).max, "invalid min swap");
        uint256 threshold = vm.envUint("TJAR_THRESHOLD");
        require(threshold > 0, "invalid jar threshold");

        // Predict the CREATE address before mining the hook's required flag bits.
        uint256 nonce = vm.getNonce(deployer);
        address predictedJar = vm.computeCreateAddress(deployer, nonce);
        bytes memory args = abi.encode(
            IPoolManager(manager), TokenJar(predictedJar), deployer, Currency.wrap(usdc), uint128(minSwapRaw)
        );
        (address expectedHook, bytes32 salt) = HookMiner.find(CREATE2_DEPLOYER, FLAGS, type(LootJarHook).creationCode, args);
        require(expectedHook.code.length == 0, "hook address already occupied");

        console2.log("Deployer", deployer);
        console2.log("Expected TokenJar", predictedJar);
        console2.log("Expected Hook", expectedHook);
        vm.startBroadcast(key);
        TokenJar jar = new TokenJar(deployer);
        require(address(jar) == predictedJar, "TokenJar nonce mismatch");
        LootJarHook hook = new LootJarHook{ salt: salt }(
            IPoolManager(manager), jar, deployer, Currency.wrap(usdc), uint128(minSwapRaw)
        );
        require(address(hook) == expectedHook, "hook address mismatch");
        ExchangeReleaser releaser = new ExchangeReleaser(jar, Currency.wrap(usdc), address(hook), threshold);
        jar.setReleaser(address(releaser));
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

        console2.log("TokenJar", address(jar));
        console2.log("LootJarHook", address(hook));
        console2.log("SurchargeAccounting", address(hook.surchargeAccounting()));
        console2.log("ExchangeReleaser", address(releaser));
        console2.log("LootPositionCustody", address(custody));
        console2.log("LpPityLedger", address(ledger));
        console2.log("LpPityValuator", address(valuator));
        console2.log("JudgeJitProbe", address(probe));
        console2.log("DecayMathHelper", address(helper));
    }
}
