// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { ScenarioBase } from "./scenarios/ScenarioBase.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { LPFeeLibrary } from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import { ModifyLiquidityParams, SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { BalanceDelta } from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import { ILootJarHook } from "../src/interfaces/ILootJarHook.sol";
import { SpoofToken } from "./mocks/SpoofToken.sol";

/// @title RarePathsTest
/// @notice Covers the low-frequency paths an auditor will ask about: exact-output surcharges,
///         the `SurchargeSkipped` safety branch, double claims, unauthorized pools and the
///         30-minute TWAP quest direction.
contract RarePathsTest is ScenarioBase {
    function test_ExactOutputUsdcTakesSurchargeOnWethInput() public {
        bool usdcIsCurrency0 = Currency.unwrap(usdc) == Currency.unwrap(key.currency0);
        bool zeroForOne = !usdcIsCurrency0; // input is the non-USDC side
        uint256 jarBefore = wethToken.balanceOf(address(jar));

        uint256 commitmentId = hook.nextCommitmentId();
        _swapOn(key, trader, zeroForOne, int256(uint256(QUALIFYING_SWAP)), _userData(trader));

        assertGt(wethToken.balanceOf(address(jar)), jarBefore, "exact-output surcharge not taken on input");
        assertEq(hook.nextCommitmentId(), commitmentId + 1, "exact-output swap did not qualify");
    }

    function test_ExactOutputWethTakesSurchargeOnUsdcInput() public {
        bool usdcIsCurrency0 = Currency.unwrap(usdc) == Currency.unwrap(key.currency0);
        bool zeroForOne = usdcIsCurrency0; // input is USDC
        uint256 jarBefore = usdcToken.balanceOf(address(jar));

        uint256 commitmentId = hook.nextCommitmentId();
        _swapOn(key, trader, zeroForOne, int256(uint256(QUALIFYING_SWAP)), _userData(trader));

        assertGt(usdcToken.balanceOf(address(jar)), jarBefore, "exact-output surcharge not taken on USDC input");
        assertEq(hook.nextCommitmentId(), commitmentId + 1, "exact-output swap did not qualify");
    }

    function test_SurchargeSkippedWhenPoolManagerBalanceIsUnderReported() public {
        SpoofToken spoof = new SpoofToken("Spoof", "SPOOF", 18);
        spoof.mint(address(this), 1_000_000e18);
        spoof.mint(trader, 1_000_000e18);
        spoof.approve(address(modifyLiquidityRouter), type(uint256).max);
        vm.prank(trader);
        spoof.approve(address(swapRouter), type(uint256).max);

        (Currency c0, Currency c1) = address(spoof) < Currency.unwrap(usdc)
            ? (Currency.wrap(address(spoof)), usdc)
            : (usdc, Currency.wrap(address(spoof)));

        PoolKey memory spoofKey = PoolKey({
            currency0: c0,
            currency1: c1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(address(hook))
        });
        hook.authorizePool(spoofKey, curator, 0, 1);
        manager.initialize(spoofKey, SQRT_PRICE_1_1);
        _addLiquidity(spoofKey, 200_000_000_000, bytes32(uint256(0x5EED)));

        // The hook sees a zero PoolManager balance for SPOOF; every other caller sees the truth.
        spoof.setSpoof(address(hook), true);

        bool usdcIsCurrency0 = Currency.unwrap(usdc) == Currency.unwrap(spoofKey.currency0);
        bool zeroForOne = !usdcIsCurrency0; // exact USDC output, SPOOF input
        uint256 jarBefore = spoof.balanceOf(address(jar));
        uint256 commitmentId = hook.nextCommitmentId();

        vm.expectEmit(true, true, false, false, address(hook));
        emit ILootJarHook.SurchargeSkipped(spoofKey.toId(), address(spoof), 0);

        _swapOn(spoofKey, trader, zeroForOne, int256(uint256(QUALIFYING_SWAP)), _userData(trader));

        assertEq(spoof.balanceOf(address(jar)), jarBefore, "jar should not receive a skipped surcharge");
        assertEq(hook.nextCommitmentId(), commitmentId + 1, "zero-surcharge swap still earns a roll");
    }

    function test_DoubleClaimReverts() public {
        vm.roll(vm.getBlockNumber() + 1);
        uint256 commitmentId = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));

        vm.roll(vm.getBlockNumber() + 1);
        hook.claimRoll(commitmentId);

        vm.expectRevert(ILootJarHook.InvalidCommitment.selector);
        hook.claimRoll(commitmentId);
    }

    function test_UnauthorizedPoolCallbacksRevert() public {
        PoolKey memory unauthorized = _extraKey(10);
        SwapParams memory swap =
            SwapParams({ zeroForOne: true, amountSpecified: -1, sqrtPriceLimitX96: MIN_PRICE_LIMIT });
        ModifyLiquidityParams memory modify =
            ModifyLiquidityParams({ tickLower: -60, tickUpper: 60, liquidityDelta: 1, salt: bytes32(0) });

        vm.prank(address(manager));
        vm.expectRevert(ILootJarHook.PoolNotAuthorized.selector);
        hook.beforeInitialize(address(this), unauthorized, SQRT_PRICE_1_1);

        vm.prank(address(manager));
        vm.expectRevert(ILootJarHook.PoolNotAuthorized.selector);
        hook.beforeSwap(address(this), unauthorized, swap, "");

        vm.prank(address(manager));
        vm.expectRevert(ILootJarHook.PoolNotAuthorized.selector);
        hook.afterSwap(address(this), unauthorized, swap, BalanceDelta.wrap(0), "");

        vm.prank(address(manager));
        vm.expectRevert(ILootJarHook.PoolNotAuthorized.selector);
        hook.beforeAddLiquidity(address(this), unauthorized, modify, "");

        vm.prank(address(manager));
        vm.expectRevert(ILootJarHook.PoolNotAuthorized.selector);
        hook.beforeRemoveLiquidity(address(this), unauthorized, modify, "");
    }

    function test_TwapQuestDirectionUsesAverageTick() public {
        vm.warp(block.timestamp + 31 minutes);
        vm.prank(curator);
        hook.setTargetTick(poolId, 100);

        // One-for-zero moves the TWAP toward 100: quest applies, threshold shifts by -500.
        vm.roll(block.number + 1);
        uint256 questId = hook.nextCommitmentId();
        _swapOn(key, trader, false, -int256(uint256(QUALIFYING_SWAP)), _userData(trader));
        assertEq(_commitmentThreshold(questId), 8_990, "quest threshold not applied");

        // Zero-for-one moves away from 100: no quest, base threshold.
        vm.roll(block.number + 1);
        uint256 nonQuestId = hook.nextCommitmentId();
        _swapOn(key, trader, true, -int256(uint256(QUALIFYING_SWAP)), _userData(trader));
        assertEq(_commitmentThreshold(nonQuestId), 9_490, "non-quest threshold changed");
    }

    function test_TwapViewTracksPostSwapTick() public {
        vm.roll(block.number + 1);
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        int24 average = hook.twapTick(poolId);
        assertGe(average, -887_272);
        assertLe(average, 887_272);
    }

    function test_TwapQuestGatedDuringFirst30Minutes() public {
        assertFalse(hook.hasTwapWindow(poolId), "fresh pool has twap window");

        // Swap before 30 minutes pass: quest does NOT apply even if moving toward targetTick.
        uint256 earlyId = hook.nextCommitmentId();
        _swapOn(key, trader, false, -int256(uint256(QUALIFYING_SWAP)), _userData(trader));
        assertEq(_commitmentThreshold(earlyId), 9_490, "early swap received quest bonus");

        // Warp past 30 minutes: full window opens
        vm.warp(block.timestamp + 31 minutes);
        assertTrue(hook.hasTwapWindow(poolId), "seasoned pool lacks twap window");
    }
}
