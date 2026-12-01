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
import { LpPityValuator } from "../src/LpPityValuator.sol";
import { ExchangeReleaser } from "../src/tjar/ExchangeReleaser.sol";
import { SurchargeAccounting } from "../src/tjar/SurchargeAccounting.sol";
import { IPositionManager } from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import { LootJarConstants } from "../src/interfaces/ILootJarHook.sol";

contract OnchainTestAdditionalFlowsScript is BaseScript {
    using PoolIdLibrary for PoolKey;

    uint160 internal constant SQRT_PRICE_1_1 = 79228162514264337593543950336;

    function run() external {
        uint256 deployerPrivateKey = getPrivateKey();
        address deployer = vm.addr(deployerPrivateKey);

        address poolManagerAddr = vm.envAddress("POOL_MANAGER");
        address hookAddr = vm.envAddress("HOOK_ADDRESS");
        address tokenJarAddr = vm.envAddress("TOKEN_JAR_ADDRESS");
        address releaserAddr = vm.envAddress("EXCHANGE_RELEASER_ADDRESS");
        address custodyAddr = vm.envAddress("CUSTODY_ADDRESS");
        address ledgerAddr = vm.envAddress("LP_PITY_LEDGER_ADDRESS");
        address valuatorAddr = vm.envAddress("LP_PITY_VALUATOR_ADDRESS");
        address posmAddr = vm.envAddress("POSITION_MANAGER");
        address usdcAddr = vm.envAddress("USDC_ADDRESS");
        address wethAddr = vm.envAddress("WETH_ADDRESS");
        address pepeAddr = vm.envAddress("PEPE_ADDRESS");
        address swapRouterAddr = vm.envAddress("SWAP_ROUTER_ADDRESS");

        IPoolManager manager = IPoolManager(poolManagerAddr);
        LootJarHook hook = LootJarHook(hookAddr);
        ExchangeReleaser releaser = ExchangeReleaser(releaserAddr);
        LootPositionCustody custody = LootPositionCustody(custodyAddr);
        LpPityLedger ledger = LpPityLedger(ledgerAddr);
        LpPityValuator valuator = LpPityValuator(valuatorAddr);
        IPositionManager posm = IPositionManager(posmAddr);
        PoolSwapTest swapRouter = PoolSwapTest(payable(swapRouterAddr));

        IERC20 usdc = IERC20(usdcAddr);
        IERC20 weth = IERC20(wethAddr);
        IERC20 pepe = IERC20(pepeAddr);

        // Canonical WETH/USDC Pool Key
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
        PoolId canonicalPoolId = canonicalKey.toId();

        console2.log("=================================================================");
        console2.log("=== ON-CHAIN TEST: ADDITIONAL & REMAINING SIMULATION FLOWS ===");
        console2.log("=================================================================");

        // --- PRE-FLIGHT VERIFICATION OF CLAIM REVERT (NEGATIVE ASSERTION OUTSIDE BROADCAST) ---
        uint256 claimableDeployer = hook.claimableUsdc(deployer);
        console2.log("Current claimable USDC for deployer:", claimableDeployer);
        if (claimableDeployer == 0) {
            vm.prank(deployer);
            try hook.claimUsdc() {
                revert("claimUsdc should have reverted with NothingToClaim!");
            } catch {
                console2.log("[PASS] hook.claimUsdc() correctly reverted with NothingToClaim when claimable is 0");
            }
        }

        vm.startBroadcast(deployerPrivateKey);

        // === FLOW 1: RECOVER ACCOUNTING & ACCRUE LP PITY POINTS WITH WARM TWAP WINDOW ===
        console2.log("\n=== FLOW 1: RECOVER ACCOUNTING & ACCRUE LP PITY POINTS ===");
        bool twapReady = hook.hasTwapWindow(canonicalPoolId);
        if (!twapReady) {
            console2.log("[DEFERRED] Canonical TWAP window is not warm yet; pity accrual requires 30 minutes of live observations.");
        } else {
            console2.log("TWAP window is active. Current TWAP tick:", int256(hook.twapTick(canonicalPoolId)));

            // If accounting was disabled, test and execute recoverAccounting
            if (custody.accountingDisabled()) {
                console2.log("Accounting currently disabled on custody. Recovering with fresh LpPityLedger...");
                LpPityLedger newLedger = new LpPityLedger(deployer, custodyAddr);
                custody.recoverAccounting(newLedger);
                newLedger.setRate(PoolId.unwrap(canonicalPoolId), 1e18);
                ledger = newLedger;
                console2.log("[PASS] Successfully recovered custody accounting with new ledger at:", address(newLedger));
                console2.log("Custody accountingDisabled status:", custody.accountingDisabled());
                require(!custody.accountingDisabled(), "Accounting recovery failed!");
            }

            uint256 bonusBefore = custody.bonusOf(PoolId.unwrap(canonicalPoolId), deployer);
            console2.log("LP pity bonus before addition:", bonusBefore);

            uint256 custodyTokenId = vm.envOr("CUSTODY_TOKEN_ID", uint256(0));
            require(custodyTokenId != 0, "CUSTODY_TOKEN_ID required when TWAP is warm");
            console2.log("Increasing liquidity on custody position:", custodyTokenId);
            weth.approve(custodyAddr, type(uint256).max);
            usdc.approve(custodyAddr, type(uint256).max);

            // Add 1e16 liquidity (~$17.3 depth) to the supplied canonical position.
            uint128 addLiquidity = 10_000_000_000_000_000;
            custody.increase(custodyTokenId, addLiquidity, 50 ether, 300 * 1e6, block.timestamp + 600);

            uint256 bonusAfter = custody.bonusOf(PoolId.unwrap(canonicalPoolId), deployer);
            console2.log("LP pity bonus after addition:", bonusAfter);
            require(bonusAfter > bonusBefore, "LP pity bonus did not accrue!");
            console2.log("[PASS] LP pity points successfully accrued on-chain! Added bonus:", bonusAfter - bonusBefore);
        }

        // === FLOW 2: TOKENJAR CLEARANCE VIA EXCHANGERELEASER ===
        console2.log("\n=== FLOW 2: TOKENJAR RELEASE VIA EXCHANGERELEASER (500 USDC THRESHOLD) ===");
        uint256 jarWethBefore = weth.balanceOf(tokenJarAddr);
        uint256 jarUsdcBefore = usdc.balanceOf(tokenJarAddr);
        uint256 hookUsdcBefore = usdc.balanceOf(hookAddr);
        uint256 deployerWethBefore = weth.balanceOf(deployer);
        uint256 vaultBefore = hook.lootVaultUsdc();
        uint256 lpReserveBefore = hook.curatedLpReserveUsdc();
        uint256 totalReceivedBefore = hook.totalUsdcReceived();
        uint256 cumulativeBefore = hookUsdcBefore + hook.totalUsdcPaidOut() + hook.totalUsdcDonated();
        require(cumulativeBefore >= totalReceivedBefore, "Hook accounting is underfunded!");
        uint256 pendingBefore = cumulativeBefore - totalReceivedBefore;
        bool atomicRelease;
        try releaser.atomicSyncEnabled() returns (bool enabled) {
            atomicRelease = enabled;
        } catch { }
        console2.log("TokenJar WETH balance:", jarWethBefore);
        console2.log("TokenJar USDC balance:", jarUsdcBefore);
        console2.log("Hook USDC balance before release:", hookUsdcBefore);

        // Approve 500 USDC threshold to releaser
        uint256 threshold = releaser.threshold();
        console2.log("ExchangeReleaser threshold:", threshold);
        usdc.approve(releaserAddr, threshold);

        Currency[] memory assetsToSweep = new Currency[](1);
        assetsToSweep[0] = Currency.wrap(wethAddr);

        uint256 releaserNonce = releaser.nonce();
        releaser.release(releaserNonce, assetsToSweep, deployer, 0);

        uint256 jarWethAfter = weth.balanceOf(tokenJarAddr);
        uint256 hookUsdcAfter = usdc.balanceOf(hookAddr);
        uint256 deployerWethAfter = weth.balanceOf(deployer);

        console2.log("TokenJar WETH balance after release:", jarWethAfter);
        console2.log("Hook USDC balance after release:", hookUsdcAfter);
        console2.log("Deployer WETH balance after release:", deployerWethAfter);

        require(jarWethAfter == 0, "TokenJar WETH was not swept!");
        require(hookUsdcAfter == hookUsdcBefore + threshold + (atomicRelease ? jarUsdcBefore : 0), "Hook receipt mismatch!");
        require(deployerWethAfter == deployerWethBefore + jarWethBefore, "Deployer did not receive swept WETH!");
        console2.log("[PASS] ExchangeReleaser successfully cleared TokenJar and funded LootJarHook with 500 USDC!");

        // === FLOW 3: USDC ACCOUNTING & 70/30 SPLIT (syncUsdc) ===
        console2.log("\n=== FLOW 3: HOOK.SYNCUSDC() 70/30 ACCOUNTING SPLIT ===");
        hook.syncUsdc();

        uint256 vaultAfter = hook.lootVaultUsdc();
        uint256 lpReserveAfter = hook.curatedLpReserveUsdc();
        uint256 totalReceivedAfter = hook.totalUsdcReceived();

        console2.log("LootVault USDC before:", vaultBefore, "after:", vaultAfter);
        console2.log("Curated LP Reserve USDC before:", lpReserveBefore, "after:", lpReserveAfter);
        console2.log("Total USDC Received before:", totalReceivedBefore, "after:", totalReceivedAfter);

        uint256 incoming = pendingBefore + threshold + (atomicRelease ? jarUsdcBefore : 0);
        uint256 expectedVault = atomicRelease
            ? (pendingBefore * 70) / 100 + (jarUsdcBefore * 70) / 100 + (threshold * 70) / 100
            : (incoming * 70) / 100;
        require(vaultAfter - vaultBefore == expectedVault, "70% vault split mismatch!");
        require(lpReserveAfter - lpReserveBefore == incoming - expectedVault, "30% LP reserve split mismatch!");
        require(totalReceivedAfter - totalReceivedBefore == incoming, "Total received mismatch!");
        console2.log("[PASS] Release receipts and earlier pending USDC were accounted for correctly!");

        // === FLOW 4: DONATE LP RESERVE TO ACTIVE LPS (donateLpReserve) ===
        console2.log("\n=== FLOW 4: HOOK.DONATELPRESERVE() TO ACTIVE LPS ===");
        uint256 donateAmount = 50 * 1e6; // 50 USDC
        uint256 totalDonatedBefore = hook.totalUsdcDonated();

        _donateReleasedReserve(hook, canonicalKey, donateAmount);

        uint256 lpReservePostDonate = hook.curatedLpReserveUsdc();
        uint256 totalDonatedAfter = hook.totalUsdcDonated();

        console2.log("Curated LP Reserve post-donation:", lpReservePostDonate);
        console2.log("Total USDC Donated post-donation:", totalDonatedAfter);

        require(lpReserveAfter - lpReservePostDonate == donateAmount, "LP reserve not decremented by donation!");
        require(totalDonatedAfter - totalDonatedBefore == donateAmount, "Total donated not incremented!");
        console2.log("[PASS] donateLpReserve() successfully donated 50 USDC to active pool LPs via poolManager.donate!");

        // === FLOW 5: TIER 2 EXOTIC PRICING (WETH/PEPE POOL WITH BENCHMARK ROUTING) ===
        console2.log("\n=== FLOW 5: TIER 2 EXOTIC PRICING (WETH/PEPE POOL) ===");

        (Currency pepeC0, Currency pepeC1) = wethAddr < pepeAddr
            ? (Currency.wrap(wethAddr), Currency.wrap(pepeAddr))
            : (Currency.wrap(pepeAddr), Currency.wrap(wethAddr));

        PoolKey memory pepeKey = PoolKey({
            currency0: pepeC0,
            currency1: pepeC1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(hookAddr)
        });
        PoolId pepePoolId = pepeKey.toId();
        console2.log("WETH/PEPE PoolId:", vm.toString(PoolId.unwrap(pepePoolId)));

        // 1. Authorize WETH/PEPE pool on hook with 1-block lock
        hook.authorizePool(pepeKey, deployer, 0, 1);
        console2.log("Authorized WETH/PEPE pool on LootJarHook");

        // 2. Initialize pool on PoolManager at 1:1 price
        manager.initialize(pepeKey, SQRT_PRICE_1_1);
        console2.log("Initialized WETH/PEPE pool on PoolManager at 1:1 sqrtPrice");

        // 3. Configure Tier 2 pricing (anchored to USDC via canonical WETH/USDC benchmark pool)
        // baseToken = WETH (currency0 in benchmarkKey, baseTokenIndex = 0)
        hook.setPoolPricing(
            pepeKey,
            LootJarConstants.TIER_ANCHOR_USD,
            0,
            canonicalKey,
            Currency.wrap(wethAddr)
        );
        console2.log("Configured Tier 2 pricing on WETH/PEPE hook pointing to WETH/USDC benchmark");

        // Verify pricing configuration
        (,,,, uint8 tier, uint8 baseIdx,,, uint32 lockBlocks, PoolId benchmarkPoolId) = hook.poolConfigs(pepePoolId);
        require(tier == LootJarConstants.TIER_ANCHOR_USD, "Pricing tier mismatch!");
        require(baseIdx == 0, "Base token index mismatch!");
        require(PoolId.unwrap(benchmarkPoolId) == PoolId.unwrap(canonicalPoolId), "Benchmark pool ID mismatch!");
        require(lockBlocks == 1, "Lock blocks mismatch!");
        console2.log("[PASS] Tier 2 pricing verified on hook: Tier =", tier, "BaseIndex =", baseIdx);

        // 4. Add liquidity to WETH/PEPE pool via custody
        pepe.approve(custodyAddr, type(uint256).max);
        weth.approve(custodyAddr, type(uint256).max);

        // 300e18 liquidity in [-600, 600] requires ~8.86 WETH and ~8.86 PEPE, providing ~9.1 WETH swap depth
        uint128 pepeLiquidity = 300_000_000_000_000_000_000;
        uint256 pepeTokenId = custody.openPosition(
            pepeKey,
            -600,
            600,
            pepeLiquidity,
            15 ether,
            15 ether,
            block.timestamp + 600
        );
        console2.log("Opened custody position for WETH/PEPE tokenId:", pepeTokenId);
        require(IERC721(posmAddr).ownerOf(pepeTokenId) == custodyAddr, "PEPE position not held by custody!");

        // 5. Swap on WETH/PEPE pool: swap 6 WETH -> PEPE (~$18 notional at pool price > $10 minQualifyingSwap)
        pepe.approve(swapRouterAddr, type(uint256).max);
        weth.approve(swapRouterAddr, type(uint256).max);

        uint256 pepeJarPepeBefore = pepe.balanceOf(tokenJarAddr);
        uint256 pepeCommitmentBefore = hook.nextCommitmentId();

        // zeroForOne = true: swap 6 WETH for PEPE. Surcharge is taken in PEPE (unspecified currency).
        SwapParams memory pepeSwapParams = SwapParams({
            zeroForOne: true,
            amountSpecified: -6 ether,
            sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1
        });
        PoolSwapTest.TestSettings memory settings = PoolSwapTest.TestSettings({
            takeClaims: false,
            settleUsingBurn: false
        });

        bytes memory hookData = abi.encode(deployer);
        swapRouter.swap(pepeKey, pepeSwapParams, settings, hookData);
        console2.log("Executed swap on WETH/PEPE pool: 6 WETH -> PEPE");

        uint256 pepeJarPepeAfter = pepe.balanceOf(tokenJarAddr);
        uint256 pepeCommitmentAfter = hook.nextCommitmentId();
        (, uint128 pepeVolume,) = hook.poolDecayState(pepePoolId);

        console2.log("TokenJar PEPE before Tier 2 swap:", pepeJarPepeBefore);
        console2.log("TokenJar PEPE after Tier 2 swap:", pepeJarPepeAfter);
        console2.log("Next commitment ID after Tier 2 swap:", pepeCommitmentAfter);
        console2.log("WETH/PEPE pool decay volume (USDC notional):", pepeVolume);

        require(pepeJarPepeAfter > pepeJarPepeBefore, "Tier 2 PEPE surcharge not deposited to TokenJar!");
        require(pepeVolume >= 10 * 1e6, "Tier 2 benchmark volume not tracked!");
        require(pepeCommitmentAfter == pepeCommitmentBefore + 1, "Tier 2 roll commitment not created!");
        console2.log("[PASS] Tier 2 benchmark-routed swap captured surcharge, tracked volume, and created roll commitment!");

        // === FLOW 6: SWAPPER CLAIM FLOW (IF CLAIMABLE ACCRUED) ===
        console2.log("\n=== FLOW 6: SWAPPER CLAIM FLOW ===");
        uint256 currentClaimable = hook.claimableUsdc(deployer);
        console2.log("Deployer claimable USDC:", currentClaimable);
        if (currentClaimable > 0) {
            uint256 usdcBalBefore = usdc.balanceOf(deployer);
            hook.claimUsdc();
            uint256 usdcBalAfter = usdc.balanceOf(deployer);
            require(usdcBalAfter == usdcBalBefore + currentClaimable, "USDC claim amount mismatch!");
            console2.log("[PASS] hook.claimUsdc() successfully claimed", currentClaimable, "USDC to deployer!");
        } else {
            console2.log("[NOTE] No winning rolls yet credited to deployer claimableUsdc. Negative test already passed above.");
        }

        vm.stopBroadcast();

        console2.log("\n=================================================================");
        console2.log("=== ALL ADDITIONAL ON-CHAIN FLOWS COMPLETED & VERIFIED ===");
        console2.log("=================================================================");
    }

    /// @dev Uses the current release's records if available, or the legacy/unreserved path.
    function _donateReleasedReserve(LootJarHook hook, PoolKey memory key, uint256 amount) private {
        SurchargeAccounting accounting;
        try hook.surchargeAccounting() returns (SurchargeAccounting found) {
            accounting = found;
        } catch { }
        if (address(accounting) != address(0)) {
            uint256 saleId = accounting.nextSaleId() - 1;
            bytes32 pool = PoolId.unwrap(key.toId());
            address[] memory tokens = new address[](2);
            uint256 count;
            address token0 = Currency.unwrap(key.currency0);
            address token1 = Currency.unwrap(key.currency1);
            uint256 epoch0 = accounting.saleEpoch(saleId, token0);
            uint256 epoch1 = accounting.saleEpoch(saleId, token1);
            if (epoch0 != 0 && accounting.contribution(token0, epoch0 - 1, pool) != 0) tokens[count++] = token0;
            if (epoch1 != 0 && accounting.contribution(token1, epoch1 - 1, pool) != 0) tokens[count++] = token1;
            if (count != 0 && accounting.saleBudget(saleId) >= amount) {
                assembly ("memory-safe") { mstore(tokens, count) }
                hook.donateTrackedLpReserve(key, amount, saleId, tokens);
                return;
            }
        }
        hook.donateLpReserve(key, amount);
    }
}
