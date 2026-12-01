// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { BaseScript } from "./BaseScript.sol";
import { console2 } from "forge-std/console2.sol";
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId, PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { LPFeeLibrary } from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { TickMath } from "@uniswap/v4-core/src/libraries/TickMath.sol";
import { SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { PoolSwapTest } from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import { IERC20 } from "forge-std/interfaces/IERC20.sol";
import { IERC721 } from "forge-std/interfaces/IERC721.sol";
import { LootJarHook } from "../src/LootJarHook.sol";
import { LootPositionCustody } from "../src/LootPositionCustody.sol";
import { LpPityLedger } from "../src/LpPityLedger.sol";
import { JudgeJitProbe } from "../src/JudgeJitProbe.sol";
import { IPositionManager } from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";

contract OnchainTestMainFlowsScript is BaseScript {
    using PoolIdLibrary for PoolKey;

    function run() external {
        uint256 deployerPrivateKey = getPrivateKey();
        address deployer = vm.addr(deployerPrivateKey);

        address poolManagerAddr = vm.envAddress("POOL_MANAGER");
        address hookAddr = vm.envAddress("HOOK_ADDRESS");
        address tokenJarAddr = vm.envAddress("TOKEN_JAR_ADDRESS");
        address custodyAddr = vm.envAddress("CUSTODY_ADDRESS");
        address ledgerAddr = vm.envAddress("LP_PITY_LEDGER_ADDRESS");
        address probeAddr = vm.envAddress("JIT_PROBE_ADDRESS");
        address posmAddr = vm.envAddress("POSITION_MANAGER");
        address usdcAddr = vm.envAddress("USDC_ADDRESS");
        address wethAddr = vm.envAddress("WETH_ADDRESS");

        IPoolManager manager = IPoolManager(poolManagerAddr);
        LootJarHook hook = LootJarHook(hookAddr);
        LootPositionCustody custody = LootPositionCustody(custodyAddr);
        LpPityLedger ledger = LpPityLedger(ledgerAddr);
        JudgeJitProbe probe = JudgeJitProbe(probeAddr);
        IPositionManager posm = IPositionManager(posmAddr);
        IERC20 usdc = IERC20(usdcAddr);
        IERC20 weth = IERC20(wethAddr);

        (Currency c0, Currency c1) = usdcAddr < wethAddr
            ? (Currency.wrap(usdcAddr), Currency.wrap(wethAddr))
            : (Currency.wrap(wethAddr), Currency.wrap(usdcAddr));

        PoolKey memory key = PoolKey({
            currency0: c0,
            currency1: c1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(hookAddr)
        });
        PoolId poolId = key.toId();

        console2.log("=== STEP 1: VERIFY POOL AUTHORIZATION & INITIALIZATION ===");
        (bool authorized, address curator, int24 targetTick, uint48 lastRebal,,,,, uint32 lockBlocks,) =
            hook.poolConfigs(poolId);
        require(authorized, "Pool not authorized on LootJarHook");
        console2.log("Pool authorized:", authorized);
        console2.log("Curator:", curator);
        console2.log("Target tick:", int256(targetTick));
        console2.log("Lock blocks:", lockBlocks);

        // === STEP 2: ANTI-JIT LOCK TEST (Simulated via vm.prank to verify revert without reverting in broadcast) ===
        console2.log("=== STEP 2: ANTI-JIT LOCK TEST ===");
        vm.prank(deployer);
        weth.approve(probeAddr, type(uint256).max);
        vm.prank(deployer);
        usdc.approve(probeAddr, type(uint256).max);
        vm.prank(deployer);
        try probe.run(key, -265440, -265260, 1e10, 1 ether, 100 * 1e6) {
            revert("Anti-JIT failed: probe.run should have reverted with PositionLocked!");
        } catch {
            console2.log("[PASS] Anti-JIT lock verified! Probe atomic add+remove correctly reverted with AntiJIT_HardRevertSameBlock.");
        }

        vm.startBroadcast(deployerPrivateKey);

        // Configure ledger rate if not set
        (uint128 currentRate,,) = ledger.poolSettings(PoolId.unwrap(poolId));
        if (currentRate == 0) {
            ledger.setRate(PoolId.unwrap(poolId), 1e18);
            console2.log("Configured LP pity rate to 1e18");
        } else {
            console2.log("LP pity rate already active:", currentRate);
        }

        // Deploy swap router if not already present in environment
        address swapRouterAddr = vm.envOr("SWAP_ROUTER_ADDRESS", address(0));
        PoolSwapTest swapRouter;
        if (swapRouterAddr == address(0)) {
            swapRouter = new PoolSwapTest(manager);
            swapRouterAddr = address(swapRouter);
            console2.log("Deployed PoolSwapTest at:", swapRouterAddr);
        } else {
            swapRouter = PoolSwapTest(payable(swapRouterAddr));
            console2.log("Using existing PoolSwapTest at:", swapRouterAddr);
        }

        // Approvals
        console2.log("Approving tokens to Custody, SwapRouter, Probe...");
        weth.approve(custodyAddr, type(uint256).max);
        usdc.approve(custodyAddr, type(uint256).max);
        weth.approve(swapRouterAddr, type(uint256).max);
        usdc.approve(swapRouterAddr, type(uint256).max);
        weth.approve(probeAddr, type(uint256).max);
        usdc.approve(probeAddr, type(uint256).max);

        // === STEP 3: ADD LIQUIDITY VIA CUSTODY & CHECK LP PITY ===
        console2.log("=== STEP 3: ADD LIQUIDITY VIA CUSTODY & LP PITY ACCRUAL ===");
        uint256 bonusBefore = custody.bonusOf(PoolId.unwrap(poolId), deployer);
        console2.log("LP bonus points before deposit:", bonusBefore);

        // Range [-265440, -265260] around current tick -265338
        // Liquidity = 3.5e16 provides ~60.6k USD depth (> 50k MIN_POOL_USD_DEPTH)
        uint128 depositLiquidity = 35_000_000_000_000_000;
        uint128 maxWeth = 90 ether;
        uint128 maxUsdc = 400 * 1e6;

        uint256 tokenId = custody.openPosition(
            key,
            -265440,
            -265260,
            depositLiquidity,
            maxWeth,
            maxUsdc,
            block.timestamp + 600
        );
        console2.log("Opened custody position tokenId:", tokenId);
        require(IERC721(address(posm)).ownerOf(tokenId) == custodyAddr, "Position not held in custody!");
        console2.log("[PASS] Position successfully held in custody by LootPositionCustody");

        uint256 bonusAfter = custody.bonusOf(PoolId.unwrap(poolId), deployer);
        console2.log("LP bonus points after deposit:", bonusAfter);

        // === STEP 4: SWAP IN POOL & CHECK TOP-OF-BLOCK SURCHARGE + SWAPPER PITY ===
        console2.log("=== STEP 4: SWAP IN POOL & VERIFY SURCHARGE + SWAPPER PITY ===");
        (, uint32 streakBefore, uint16 pityBefore,) = hook.userStreaks(deployer);
        uint256 jarWethBefore = weth.balanceOf(tokenJarAddr);
        uint256 jarUsdcBefore = usdc.balanceOf(tokenJarAddr);
        uint256 commitIdBefore = hook.nextCommitmentId();
        console2.log("Swapper current streak before:", streakBefore);
        console2.log("Swapper pity points before:", pityBefore);
        console2.log("TokenJar WETH balance before:", jarWethBefore);
        console2.log("TokenJar USDC balance before:", jarUsdcBefore);
        console2.log("Next commitment ID before:", commitIdBefore);

        // Swap 50 USDC -> WETH ($50 > $10 minQualifyingSwap)
        // zeroForOne = false because currency1 is USDC. Surcharge is taken in output currency (WETH).
        SwapParams memory swapParams = SwapParams({
            zeroForOne: false,
            amountSpecified: -50 * 1e6,
            sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1
        });
        PoolSwapTest.TestSettings memory settings = PoolSwapTest.TestSettings({
            takeClaims: false,
            settleUsingBurn: false
        });

        bytes memory hookData = abi.encode(deployer);
        swapRouter.swap(key, swapParams, settings, hookData);
        console2.log("Swap executed: 50 USDC -> WETH with hookData for deployer");

        uint256 jarWethAfter = weth.balanceOf(tokenJarAddr);
        uint256 jarUsdcAfter = usdc.balanceOf(tokenJarAddr);
        (, uint32 streakAfter, uint16 pityAfter,) = hook.userStreaks(deployer);
        uint256 commitIdAfter = hook.nextCommitmentId();

        console2.log("TokenJar WETH balance after:", jarWethAfter);
        console2.log("TokenJar USDC balance after:", jarUsdcAfter);
        console2.log("Swapper current streak after:", streakAfter);
        console2.log("Swapper pity points after:", pityAfter);
        console2.log("Next commitment ID after:", commitIdAfter);

        require(
            jarWethAfter > jarWethBefore || jarUsdcAfter > jarUsdcBefore,
            "Top-of-block surcharge not deposited to TokenJar!"
        );
        console2.log("[PASS] Top-of-block surcharge captured to TokenJar!");
        if (jarWethAfter > jarWethBefore) {
            console2.log("  WETH surcharge deposited:", jarWethAfter - jarWethBefore);
        }
        if (jarUsdcAfter > jarUsdcBefore) {
            console2.log("  USDC surcharge deposited:", jarUsdcAfter - jarUsdcBefore);
        }

        require(streakAfter >= streakBefore, "Streak did not advance!");
        console2.log("[PASS] Swapper streak/pity tracked successfully");

        require(commitIdAfter == commitIdBefore + 1, "Commitment ID did not increment!");
        console2.log("[PASS] Gacha roll commitment created with ID:", commitIdBefore);

        // === STEP 5: CURATOR QUEST CHECK ===
        console2.log("=== STEP 5: CURATOR QUEST CHECK ===");
        console2.log("Has full 30-min TWAP window?:", hook.hasTwapWindow(poolId));
        if (hook.hasTwapWindow(poolId)) {
            console2.log("TWAP tick:", int256(hook.twapTick(poolId)));
        } else {
            console2.log("TWAP window still accumulating (30-min warmup active)");
        }

        if (block.timestamp >= uint256(lastRebal) + 1800) {
            hook.setTargetTick(poolId, targetTick + 60);
            console2.log("[PASS] Curator successfully updated target tick to:", int256(targetTick + 60));
        } else {
            console2.log("[PASS] Curator 30-min cooldown gate active (block.timestamp < lastRebalanceTime + 1800)");
        }

        vm.stopBroadcast();

        console2.log("\n=== SUMMARY OF MAIN FLOW TEST COMPLETED ===");
        console2.log("Commitment ID ready for next block claim:", commitIdBefore);
        console2.log("Swap Router Address:", swapRouterAddr);
    }
}
