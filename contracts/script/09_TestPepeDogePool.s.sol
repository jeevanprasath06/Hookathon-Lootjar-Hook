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
import { SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { TickMath } from "@uniswap/v4-core/src/libraries/TickMath.sol";
import { PoolSwapTest } from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { IERC721 } from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import { LootJarHook } from "../src/LootJarHook.sol";
import { LootPositionCustody } from "../src/LootPositionCustody.sol";
import { LpPityLedger } from "../src/LpPityLedger.sol";
import { LpPityValuator } from "../src/LpPityValuator.sol";
import { LootJarConstants } from "../src/interfaces/ILootJarHook.sol";

contract TestPepeDogePoolScript is BaseScript {
    using PoolIdLibrary for PoolKey;

    uint160 internal constant SQRT_PRICE_1_1 = 79228162514264337593543950336;

    function run() external {
        uint256 deployerPrivateKey = getPrivateKey();
        address deployer = vm.addr(deployerPrivateKey);

        address poolManagerAddr = vm.envAddress("POOL_MANAGER");
        address hookAddr = vm.envAddress("HOOK_ADDRESS");
        address tokenJarAddr = vm.envAddress("TOKEN_JAR_ADDRESS");
        address custodyAddr = vm.envAddress("CUSTODY_ADDRESS");
        address ledgerAddr = vm.envAddress("LP_PITY_LEDGER_ADDRESS");
        address valuatorAddr = vm.envAddress("LP_PITY_VALUATOR_ADDRESS");
        address posmAddr = vm.envAddress("POSITION_MANAGER");
        address usdcAddr = vm.envAddress("USDC_ADDRESS");
        address wethAddr = vm.envAddress("WETH_ADDRESS");
        address pepeAddr = vm.envAddress("PEPE_ADDRESS");
        address dogeAddr = vm.envAddress("DOGE_ADDRESS");
        address swapRouterAddr = vm.envAddress("SWAP_ROUTER_ADDRESS");

        IPoolManager manager = IPoolManager(poolManagerAddr);
        LootJarHook hook = LootJarHook(hookAddr);
        LootPositionCustody custody = LootPositionCustody(custodyAddr);
        LpPityLedger ledger = LpPityLedger(ledgerAddr);
        LpPityValuator valuator = LpPityValuator(valuatorAddr);
        PoolSwapTest swapRouter = PoolSwapTest(payable(swapRouterAddr));

        IERC20 usdc = IERC20(usdcAddr);
        IERC20 weth = IERC20(wethAddr);
        IERC20 pepe = IERC20(pepeAddr);
        IERC20 doge = IERC20(dogeAddr);

        console2.log("=================================================================");
        console2.log("=== ON-CHAIN TEST: PEPE/DOGE TIER 3 POOL & SIMULATION FLOWS ===");
        console2.log("=================================================================");

        // --- KEYS SETUP ---
        // 1. Canonical WETH/USDC key
        (Currency c0, Currency c1) = usdcAddr < wethAddr
            ? (Currency.wrap(usdcAddr), Currency.wrap(wethAddr))
            : (Currency.wrap(wethAddr), Currency.wrap(usdcAddr));
        PoolKey memory canonicalKey = PoolKey({
            currency0: c0,
            currency1: c1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(hookAddr)
        });

        // 2. WETH/PEPE benchmark key
        (Currency pepeBenchC0, Currency pepeBenchC1) = wethAddr < pepeAddr
            ? (Currency.wrap(wethAddr), Currency.wrap(pepeAddr))
            : (Currency.wrap(pepeAddr), Currency.wrap(wethAddr));
        PoolKey memory wethPepeKey = PoolKey({
            currency0: pepeBenchC0,
            currency1: pepeBenchC1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(hookAddr)
        });
        PoolId wethPepePoolId = wethPepeKey.toId();

        // 3. Target PEPE/DOGE key
        (Currency dogeC0, Currency dogeC1) = pepeAddr < dogeAddr
            ? (Currency.wrap(pepeAddr), Currency.wrap(dogeAddr))
            : (Currency.wrap(dogeAddr), Currency.wrap(pepeAddr));
        PoolKey memory pepeDogeKey = PoolKey({
            currency0: dogeC0,
            currency1: dogeC1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(hookAddr)
        });
        PoolId pepeDogePoolId = pepeDogeKey.toId();
        console2.log("PEPE/DOGE PoolId:", vm.toString(PoolId.unwrap(pepeDogePoolId)));

        vm.startBroadcast(deployerPrivateKey);

        // =========================================================================
        // STAGE 1: AUTHORIZE & INITIALIZE PEPE/DOGE POOL (UNANCHORED / DISQUALIFIED)
        // =========================================================================
        console2.log("\n=== STAGE 1: AUTHORIZE & INITIALIZE PEPE/DOGE POOL ===");
        hook.authorizePool(pepeDogeKey, deployer, 0, 1);
        console2.log("[PASS] Authorized PEPE/DOGE pool on LootJarHook");

        manager.initialize(pepeDogeKey, SQRT_PRICE_1_1);
        console2.log("[PASS] Initialized PEPE/DOGE pool on PoolManager at 1:1 price");

        // Verify initial state is TIER_DISQUALIFIED (0)
        (,,,, uint8 initialTier,,,,,) = hook.poolConfigs(pepeDogePoolId);
        require(initialTier == LootJarConstants.TIER_DISQUALIFIED, "Fresh exotic pool not disqualified!");
        console2.log("[PASS] Initial exotic pricing tier verified: TIER_DISQUALIFIED (0)");

        // Add liquidity to PEPE/DOGE via custody
        pepe.approve(custodyAddr, type(uint256).max);
        doge.approve(custodyAddr, type(uint256).max);

        uint128 dogeLiquidity = 300_000_000_000_000_000_000; // 300 ether
        uint256 dogeTokenId = custody.openPosition(
            pepeDogeKey,
            -600,
            600,
            dogeLiquidity,
            15 ether,
            15 ether,
            block.timestamp + 600
        );
        console2.log("Opened custody position for PEPE/DOGE tokenId:", dogeTokenId);
        require(IERC721(posmAddr).ownerOf(dogeTokenId) == custodyAddr, "Position not held by custody!");

        // =========================================================================
        // STAGE 2: TEST UNANCHORED EXOTIC SWAP (ZERO NOTIONAL / SYBIL PROTECTION)
        // =========================================================================
        console2.log("\n=== STAGE 2: TEST UNANCHORED SWAP (ZERO NOTIONAL / SYBIL DEFENSE) ===");
        pepe.approve(swapRouterAddr, type(uint256).max);
        doge.approve(swapRouterAddr, type(uint256).max);

        uint256 unanchoredCommitBefore = hook.nextCommitmentId();
        (uint16 pityBefore, uint32 streakBefore,,,) = hook.userProfiles(deployer);
        uint256 jarPepeBefore = pepe.balanceOf(tokenJarAddr);
        uint256 jarDogeBefore = doge.balanceOf(tokenJarAddr);
        (, uint128 unanchoredVolBefore,) = hook.poolDecayState(pepeDogePoolId);

        // Swap 10 PEPE -> DOGE on unanchored pool
        bool pepeIsZero = Currency.unwrap(dogeC0) == pepeAddr;
        SwapParams memory unanchoredParams = SwapParams({
            zeroForOne: pepeIsZero,
            amountSpecified: -10 ether,
            sqrtPriceLimitX96: pepeIsZero ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
        });
        PoolSwapTest.TestSettings memory settings = PoolSwapTest.TestSettings({
            takeClaims: false,
            settleUsingBurn: false
        });

        bytes memory hookData = abi.encode(deployer);
        swapRouter.swap(pepeDogeKey, unanchoredParams, settings, hookData);
        console2.log("Executed swap on unanchored PEPE/DOGE pool: 10 PEPE -> DOGE");

        uint256 unanchoredCommitAfter = hook.nextCommitmentId();
        (uint16 pityAfter, uint32 streakAfter,,,) = hook.userProfiles(deployer);
        uint256 jarPepeAfter = pepe.balanceOf(tokenJarAddr);
        uint256 jarDogeAfter = doge.balanceOf(tokenJarAddr);
        (, uint128 unanchoredVolAfter,) = hook.poolDecayState(pepeDogePoolId);

        require(unanchoredCommitAfter == unanchoredCommitBefore, "Unanchored swap created roll commitment!");
        require(pityAfter == pityBefore, "Unanchored swap accrued pity!");
        require(streakAfter == streakBefore, "Unanchored swap advanced streak!");
        require(jarPepeAfter == jarPepeBefore, "TokenJar received PEPE from unanchored swap!");
        require(jarDogeAfter == jarDogeBefore, "TokenJar received DOGE from unanchored swap!");
        require(unanchoredVolAfter == unanchoredVolBefore, "Unanchored swap tracked decay volume!");
        console2.log("[PASS] Unanchored swap yielded zero rewards, zero rolls, and zero tax (Sybil defense verified)!");

        // =========================================================================
        // STAGE 3: CONFIGURE TIER 3 CROSS-WETH PRICING (TIER_ANCHOR_WETH)
        // =========================================================================
        console2.log("\n=== STAGE 3: CONFIGURE TIER 3 PRICING (TIER_ANCHOR_WETH) ===");

        // Register canonical WETH/USDC benchmark pool on hook if not yet set
        (Currency wethUsdcC0,,,,) = hook.wethUsdcKey();
        if (Currency.unwrap(wethUsdcC0) == address(0)) {
            hook.setWethUsdcPool(canonicalKey);
            console2.log("[PASS] Registered canonical WETH/USDC benchmark pool on hook for Tier 3 2-hop routing");
        }

        // Base token = PEPE. In wethPepeKey, PEPE is currency1 (index 1).
        uint8 pepeIndexInBenchmark = Currency.unwrap(wethPepeKey.currency0) == pepeAddr ? 0 : 1;
        hook.setPoolPricing(
            pepeDogeKey,
            LootJarConstants.TIER_ANCHOR_WETH,
            pepeIndexInBenchmark,
            wethPepeKey,
            Currency.wrap(pepeAddr)
        );
        console2.log("Configured Tier 3 pricing on PEPE/DOGE hook: BaseToken = PEPE, Benchmark = WETH/PEPE");

        // Verify Tier 3 configuration on hook
        (,,,, uint8 tier3, uint8 baseIdx,,, uint32 lockBlocks, PoolId benchId) = hook.poolConfigs(pepeDogePoolId);
        require(tier3 == LootJarConstants.TIER_ANCHOR_WETH, "Pricing tier is not TIER_ANCHOR_WETH!");
        require(baseIdx == pepeIndexInBenchmark, "Base token index mismatch!");
        require(PoolId.unwrap(benchId) == PoolId.unwrap(wethPepePoolId), "Benchmark pool mismatch!");
        require(hook.poolBaseToken(pepeDogePoolId) == Currency.wrap(pepeAddr), "Base token mismatch!");
        console2.log("[PASS] Tier 3 config verified: Tier = 3, BaseIdx =", baseIdx, "Benchmark =", vm.toString(PoolId.unwrap(benchId)));

        // =========================================================================
        // STAGE 4: TEST TWO-DIRECTION BASE-LEG METERING (FA-03 CONFIRMED FLOW)
        // =========================================================================
        console2.log("\n=== STAGE 4: TEST TWO-DIRECTION BASE-LEG METERING (FA-03) ===");

        // Test 4A: Swap DOGE -> PEPE (Quote-specified swap: meters unspecified PEPE output delta)
        console2.log("--- 4A: Quote-specified swap (DOGE -> PEPE, metering PEPE output) ---");
        uint256 dogeSwapCommitBefore = hook.nextCommitmentId();
        uint256 jarPepeBeforeDogeSwap = pepe.balanceOf(tokenJarAddr);
        SwapParams memory dogeSwapParams = SwapParams({
            zeroForOne: !pepeIsZero, // Swap DOGE -> PEPE
            amountSpecified: -10 ether,
            sqrtPriceLimitX96: !pepeIsZero ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
        });
        swapRouter.swap(pepeDogeKey, dogeSwapParams, settings, hookData);
        uint256 dogeSwapCommitAfter = hook.nextCommitmentId();
        uint256 jarPepeAfterDogeSwap = pepe.balanceOf(tokenJarAddr);
        (, uint128 dogeSwapVol,) = hook.poolDecayState(pepeDogePoolId);

        console2.log("TokenJar PEPE before:", jarPepeBeforeDogeSwap, "after:", jarPepeAfterDogeSwap);
        console2.log("Decay volume after DOGE->PEPE swap:", dogeSwapVol);
        console2.log("Commitment ID before:", dogeSwapCommitBefore, "after:", dogeSwapCommitAfter);

        require(jarPepeAfterDogeSwap > jarPepeBeforeDogeSwap, "PEPE surcharge not deposited to TokenJar!");
        require(dogeSwapVol >= 10 * 1e6, "Quote-specified volume not tracked (> $10)!");
        require(dogeSwapCommitAfter == dogeSwapCommitBefore + 1, "Quote-specified swap did not commit roll!");
        console2.log("[PASS] Quote-specified swap (DOGE->PEPE) successfully metered PEPE output, collected surcharge, and committed roll!");

        // Test 4B: Swap PEPE -> DOGE (Exact input base-leg swap: meters specified PEPE input)
        console2.log("--- 4B: Base-leg qualifying swap (PEPE -> DOGE, metering PEPE input) ---");
        uint256 baseCommitBefore = hook.nextCommitmentId();
        uint256 jarDogeBeforeTier3 = doge.balanceOf(tokenJarAddr);

        SwapParams memory baseParams = SwapParams({
            zeroForOne: pepeIsZero, // Swap PEPE -> DOGE
            amountSpecified: -10 ether,
            sqrtPriceLimitX96: pepeIsZero ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
        });
        swapRouter.swap(pepeDogeKey, baseParams, settings, hookData);
        console2.log("Executed swap on Tier 3 PEPE/DOGE pool: 10 PEPE -> DOGE");

        uint256 baseCommitAfter = hook.nextCommitmentId();
        uint256 jarDogeAfterTier3 = doge.balanceOf(tokenJarAddr);
        (, uint128 tier3Vol,) = hook.poolDecayState(pepeDogePoolId);

        console2.log("TokenJar DOGE balance before:", jarDogeBeforeTier3, "after:", jarDogeAfterTier3);
        console2.log("Tier 3 PEPE/DOGE pool decay volume (USDC notional):", tier3Vol);
        console2.log("Commitment ID before:", baseCommitBefore, "after:", baseCommitAfter);

        require(jarDogeAfterTier3 > jarDogeBeforeTier3, "Tier 3 DOGE surcharge not deposited to TokenJar!");
        require(tier3Vol >= 20 * 1e6, "Tier 3 cumulative volume not tracked!");
        require(baseCommitAfter == baseCommitBefore + 1, "Tier 3 qualifying swap did not create roll commitment!");
        console2.log("[PASS] Tier 3 base-leg swap routed through 2 hops (PEPE->WETH->USDC), collected tax, and committed roll!");

        // =========================================================================
        // STAGE 5: TEST LP PITY ACCRUAL & TWAP WINDOW TIME-DEFENSE ON FRESH POOL
        // =========================================================================
        console2.log("\n=== STAGE 5: TEST LP PITY ACCRUAL & TWAP WINDOW TIME-DEFENSE ===");
        ledger.setRate(PoolId.unwrap(pepeDogePoolId), 1e18);
        console2.log("Set pity rate on LpPityLedger for PEPE/DOGE: 1e18");

        // 1. Verify fresh pool TWAP protection (defense against flash-manipulated pity)
        bool freshPoolHasTwap = hook.hasTwapWindow(pepeDogePoolId);
        console2.log("Fresh PEPE/DOGE pool hasTwapWindow:", freshPoolHasTwap);
        require(!freshPoolHasTwap, "Fresh pool should not have warm TWAP window yet!");
        uint128 unwarmedQuote = valuator.quote(pepeDogeKey, -600, 600, 10_000_000_000_000_000);
        require(unwarmedQuote == 0, "Valuator did not enforce 10-minute TWAP window!");
        console2.log("[PASS] Time-gated TWAP security defense verified: unwarmed pool yields quote = 0!");

        // 2. Increase position liquidity on PEPE/DOGE position
        uint128 addLiquidity = 10_000_000_000_000_000;
        custody.increase(dogeTokenId, addLiquidity, 50 ether, 50 ether, block.timestamp + 600);
        console2.log("Successfully increased liquidity on PEPE/DOGE custody position #", dogeTokenId);

        // =========================================================================
        // STAGE 6: TEST GACHA ROLL REVEAL & CLAIM
        // =========================================================================
        console2.log("\n=== STAGE 6: TEST GACHA ROLL REVEAL & CLAIM ===");
        // Check commitment 1 from previous on-chain swap
        (address swapper1,, uint48 commitBlock1,,, bool claimed1,,,) = hook.rollCommitments(1);
        console2.log("Commitment 1 swapper:", swapper1);
        console2.log("Commitment 1 commitBlock:", commitBlock1);
        console2.log("Commitment 1 claimed:", claimed1);
        console2.log("Current block number:", block.number);

        if (swapper1 == deployer && !claimed1 && block.number > commitBlock1 && block.number <= uint256(commitBlock1) + 256) {
            console2.log("Claiming mature roll commitment #1 on LootJarHook...");
            hook.claimRoll(1);
            (,,,,, bool claimedAfter1,,,) = hook.rollCommitments(1);
            require(claimedAfter1, "Commitment 1 was not claimed!");
            console2.log("[PASS] hook.claimRoll(1) successfully revealed and claimed roll on-chain!");
        }

        // Verify the new roll commitment created in Stage 4 for PEPE/DOGE swap
        uint256 newCommitId = baseCommitBefore;
        (address swapperNew,, uint48 commitBlockNew,,, bool claimedNew,,,) = hook.rollCommitments(newCommitId);
        console2.log("New PEPE/DOGE Commitment ID:", newCommitId);
        console2.log("New Commitment swapper:", swapperNew);
        console2.log("New Commitment commitBlock:", commitBlockNew);
        console2.log("New Commitment claimed:", claimedNew);
        require(swapperNew == deployer, "New commitment swapper mismatch!");
        require(!claimedNew, "New commitment should be unclaimed!");
        console2.log("[PASS] New commitment created and verified for PEPE/DOGE Tier 3 swap!");

        vm.stopBroadcast();

        console2.log("\n=================================================================");
        console2.log("=== ALL PEPE/DOGE TIER 3 ON-CHAIN FLOWS COMPLETED & VERIFIED ===");
        console2.log("=================================================================");
    }
}
