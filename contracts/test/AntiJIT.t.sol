// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarTestBase } from "./LootJarTestBase.sol";
import { ModifyLiquidityParams, SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { BalanceDelta } from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId } from "@uniswap/v4-core/src/types/PoolId.sol";
import { LPFeeLibrary } from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { ILootJarHook } from "../src/interfaces/ILootJarHook.sol";
import { AntiJITLib } from "../src/libraries/AntiJITLib.sol";

/// @title AntiJITTest
/// @notice Verifies the strict per-position block lock and callback access control.
contract AntiJITTest is LootJarTestBase {
    mapping(bytes32 => uint48) internal deposits;

    function _lockBlocks(PoolId poolId_) internal view returns (uint32 lockBlocks) {
        (,,,,,,,, lockBlocks,) = hook.poolConfigs(poolId_);
    }

    function _addLiquidity(bytes32 salt, int256 liquidityDelta) internal {
        modifyLiquidityRouter.modifyLiquidity(
            key,
            ModifyLiquidityParams({ tickLower: -600, tickUpper: 600, liquidityDelta: liquidityDelta, salt: salt }),
            ""
        );
    }

    /// @notice Adding and removing in the same block must hard-revert; N+1 must succeed.
    function test_SameBlockRemoveRevertsNextBlockSucceeds() public {
        bytes32 salt = bytes32(uint256(1));
        _addLiquidity(salt, 100_000_000_000);

        vm.expectRevert();
        _addLiquidity(salt, -100_000_000_000);

        vm.roll(block.number + 1);
        _addLiquidity(salt, -100_000_000_000);
    }

    /// @notice A top-up resets the timer, so a same-block removal after the top-up also reverts.
    function test_TopUpResetsLockTimer() public {
        bytes32 salt = bytes32(uint256(2));
        _addLiquidity(salt, 50_000_000_000);
        vm.roll(block.number + 1);
        _addLiquidity(salt, 50_000_000_000); // top-up in block N

        vm.expectRevert();
        _addLiquidity(salt, -100_000_000_000);
    }

    /// @notice The configurable stable-pair lock (100 blocks) is enforced exactly.
    function test_StablePairLockLength() public {
        hook.setPoolLockBlocks(poolId, 100);
        bytes32 salt = bytes32(uint256(3));
        _addLiquidity(salt, 10_000_000_000);

        vm.roll(block.number + 99);
        vm.expectRevert();
        _addLiquidity(salt, -10_000_000_000);

        vm.roll(block.number + 1);
        _addLiquidity(salt, -10_000_000_000);
    }

    /// @notice A fresh authorization stores the explicit lock instead of silently defaulting to 1.
    function test_AuthorizePoolStoresExplicitStableLock() public {
        PoolKey memory stableKey = PoolKey({
            currency0: key.currency0,
            currency1: key.currency1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 10,
            hooks: IHooks(address(hook))
        });

        hook.authorizePool(stableKey, curator, 0, 100);
        assertEq(_lockBlocks(stableKey.toId()), 100);

        manager.initialize(stableKey, SQRT_PRICE_1_1);
        bytes32 salt = bytes32(uint256(4));
        modifyLiquidityRouter.modifyLiquidity(
            stableKey,
            ModifyLiquidityParams({ tickLower: -60, tickUpper: 60, liquidityDelta: 10_000_000_000, salt: salt }),
            ""
        );

        vm.roll(block.number + 99);
        vm.expectRevert();
        modifyLiquidityRouter.modifyLiquidity(
            stableKey,
            ModifyLiquidityParams({ tickLower: -60, tickUpper: 60, liquidityDelta: -10_000_000_000, salt: salt }),
            ""
        );

        vm.roll(block.number + 1);
        modifyLiquidityRouter.modifyLiquidity(
            stableKey,
            ModifyLiquidityParams({ tickLower: -60, tickUpper: 60, liquidityDelta: -10_000_000_000, salt: salt }),
            ""
        );
    }

    /// @notice Re-authorizing an existing pool preserves its stored lock; the setter is explicit.
    function test_ReauthorizePreservesStoredLock() public {
        assertEq(_lockBlocks(poolId), 1);
        hook.authorizePool(key, curator, 0, 100);
        assertEq(_lockBlocks(poolId), 1);
    }

    /// @notice Authorization rejects zero and values above the 1,000-block cap.
    function test_AuthorizePoolRejectsInvalidLock() public {
        vm.expectRevert(ILootJarHook.InvalidLockBlocks.selector);
        hook.authorizePool(key, curator, 0, 0);

        vm.expectRevert(ILootJarHook.InvalidLockBlocks.selector);
        hook.authorizePool(key, curator, 0, 1_001);
    }

    /// @notice The owner setter is bounded so it cannot freeze LPs indefinitely.
    function test_SetPoolLockBlocksCap() public {
        vm.expectRevert(ILootJarHook.InvalidLockBlocks.selector);
        hook.setPoolLockBlocks(poolId, 0);

        vm.expectRevert(ILootJarHook.InvalidLockBlocks.selector);
        hook.setPoolLockBlocks(poolId, 1_001);

        hook.setPoolLockBlocks(poolId, 1_000);
        assertEq(_lockBlocks(poolId), 1_000);
    }

    /// @notice The hook path reverts; the library path exposes the exact canonical error selector.
    function test_LibraryExposesExactError() public {
        bytes32 positionId_ = AntiJITLib.positionId(address(this), poolId, -60, 60, bytes32(0));
        deposits[positionId_] = uint48(block.number);

        vm.expectRevert(AntiJITLib.AntiJIT_HardRevertSameBlock.selector);
        this.enforceLockExternal(positionId_, block.number, 1);
    }

    function enforceLockExternal(bytes32 positionId_, uint256 blockNumber, uint32 lockBlocks) external view {
        AntiJITLib.enforceLock(deposits, positionId_, blockNumber, lockBlocks);
    }

    /// @notice All callbacks reject arbitrary external callers.
    function test_CallbacksRejectNonPoolManager() public {
        SwapParams memory params =
            SwapParams({ zeroForOne: true, amountSpecified: -1, sqrtPriceLimitX96: MIN_PRICE_LIMIT });
        ModifyLiquidityParams memory modify =
            ModifyLiquidityParams({ tickLower: -60, tickUpper: 60, liquidityDelta: 1, salt: 0 });

        vm.expectRevert(ILootJarHook.CallerNotPoolManager.selector);
        hook.beforeSwap(address(this), key, params, "");

        vm.expectRevert(ILootJarHook.CallerNotPoolManager.selector);
        hook.afterSwap(address(this), key, params, BalanceDelta.wrap(0), "");

        vm.expectRevert(ILootJarHook.CallerNotPoolManager.selector);
        hook.beforeAddLiquidity(address(this), key, modify, "");

        vm.expectRevert(ILootJarHook.CallerNotPoolManager.selector);
        hook.beforeRemoveLiquidity(address(this), key, modify, "");

        vm.expectRevert(ILootJarHook.CallerNotPoolManager.selector);
        hook.beforeInitialize(address(this), key, SQRT_PRICE_1_1);
    }

    /// @notice Only the owner can attach the hook to a pool.
    function test_AuthorizePoolOnlyOwner() public {
        vm.prank(attacker);
        vm.expectRevert(ILootJarHook.Unauthorized.selector);
        hook.authorizePool(key, attacker, 0, 1);
    }

    /// @notice Curator updates are bounded by the 30-minute cooldown and 500-tick slew.
    function test_CuratorCooldownAndSlewBound() public {
        vm.startPrank(curator);
        vm.warp(vm.getBlockTimestamp() + 31 minutes);

        vm.expectRevert(ILootJarHook.SlewBoundExceeded.selector);
        hook.setTargetTick(poolId, 600);

        hook.setTargetTick(poolId, 200);

        vm.expectRevert(ILootJarHook.CooldownActive.selector);
        hook.setTargetTick(poolId, 300);

        vm.warp(vm.getBlockTimestamp() + 31 minutes);
        hook.setTargetTick(poolId, 300);
        vm.stopPrank();
    }
}
