// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { ScenarioBase } from "./ScenarioBase.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId } from "@uniswap/v4-core/src/types/PoolId.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { LPFeeLibrary } from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import { ModifyLiquidityParams, SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { BalanceDelta } from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import { ILootJarHook } from "../../src/interfaces/ILootJarHook.sol";

/// @title Module00CoreScenarios
/// @notice Exhaustive scenarios for hook identity, callbacks, access control and admin surfaces.
contract Module00CoreScenarios is ScenarioBase {
    uint256 internal constant CALLBACKS = 10;
    uint256 internal constant CALLERS = 10;
    uint256 internal constant ADMINS = 10;

    function test_ScenarioCoverageMinimums() public pure {
        assertGe(140, POSITIVE_TARGET);
        assertGe(200, NEGATIVE_TARGET);
        assertGe(120, EDGE_TARGET);
    }

    // --------------------------------------------------------------------------------------
    // Positive
    // --------------------------------------------------------------------------------------

    function test_PositiveScenarioMatrix() public {
        uint256[9] memory spacings = [uint256(10), 20, 30, 40, 50, 70, 80, 90, 100];
        PoolKey[10] memory pools;
        pools[0] = key;
        _mark(0);
        hook.authorizePool(key, curator, 0, 1); // re-authorization of the base pool
        for (uint256 i = 1; i < 10; ++i) {
            _mark(i);
            pools[i] = _authorizeExtra(uint24(spacings[i - 1]), curator);
            _requireCase(i, _poolAuthorized(pools[i].toId()));
            _requireCase(i, _poolCurator(pools[i].toId()) == curator);
        }

        // 100 valid curator updates: 10 pools x 10 targets, each after the 30-minute cooldown.
        uint256 id = 10;
        for (uint256 j = 1; j <= 10; ++j) {
            vm.warp(vm.getBlockTimestamp() + 31 minutes);
            for (uint256 i = 0; i < 10; ++i) {
                _mark(id);
                // forge-lint: disable-next-line(unsafe-typecast)
                int24 target = int24(uint24(j * 50));
                vm.prank(curator);
                hook.setTargetTick(pools[i].toId(), target);
                // forge-lint: disable-next-line(unsafe-typecast)
                _requireEq(id, uint256(int256(_poolTargetTick(pools[i].toId()))), uint256(int256(target)));
                ++id;
            }
        }

        // 30 valid configuration calls.
        for (uint256 i = 0; i < 10; ++i) {
            _mark(id);
            hook.setPoolPricing(pools[i], 1, 0, _emptyPoolKey(), Currency.wrap(address(0)));
            _requireEq(id, _poolPricingTier(pools[i].toId()), 1);
            ++id;

            _mark(id);
            // forge-lint: disable-next-line(unsafe-typecast)
            hook.setPoolLockBlocks(pools[i].toId(), uint32(i + 1));
            _requireEq(id, _poolLockBlocks(pools[i].toId()), i + 1);
            ++id;

            _mark(id);
            // forge-lint: disable-next-line(unsafe-typecast)
            hook.setPoolMinQualifyingSwap(pools[i].toId(), uint128(THIRTY_USDC + i));
            _requireEq(id, _poolMinQualifyingSwap(pools[i].toId()), THIRTY_USDC + i);
            ++id;
        }

        _requireGe(0, id - 1, POSITIVE_TARGET);
    }

    // --------------------------------------------------------------------------------------
    // Negative: 10 callbacks x 10 callers + 10 admin actions x 10 callers
    // --------------------------------------------------------------------------------------

    function test_NegativeScenarioMatrix() public {
        uint256 id = 1;
        for (uint256 cb = 0; cb < CALLBACKS; ++cb) {
            for (uint256 c = 0; c < CALLERS; ++c) {
                // forge-lint: disable-next-line(unsafe-typecast)
                _callCallback(id, uint8(cb), address(uint160(0x1000 + c)));
                ++id;
            }
        }

        for (uint256 action = 0; action < ADMINS; ++action) {
            for (uint256 c = 0; c < CALLERS; ++c) {
                // forge-lint: disable-next-line(unsafe-typecast)
                _callAdmin(id, uint8(action), address(uint160(0x2000 + c)));
                ++id;
            }
        }

        _requireGe(0, id - 1, NEGATIVE_TARGET);
    }

    function _callCallback(uint256 id, uint8 cb, address caller) internal {
        _expectRevert(id, ILootJarHook.CallerNotPoolManager.selector);
        vm.prank(caller);

        if (cb == 0) hook.beforeInitialize(caller, key, SQRT_PRICE_1_1);
        else if (cb == 1) hook.afterInitialize(caller, key, SQRT_PRICE_1_1, 0);
        else if (cb == 2) hook.beforeAddLiquidity(caller, key, _modify(), "");
        else if (cb == 3) hook.afterAddLiquidity(caller, key, _modify(), _zeroDelta(), _zeroDelta(), "");
        else if (cb == 4) hook.beforeRemoveLiquidity(caller, key, _modify(), "");
        else if (cb == 5) hook.afterRemoveLiquidity(caller, key, _modify(), _zeroDelta(), _zeroDelta(), "");
        else if (cb == 6) hook.beforeSwap(caller, key, _swap(), "");
        else if (cb == 7) hook.afterSwap(caller, key, _swap(), _zeroDelta(), "");
        else if (cb == 8) hook.beforeDonate(caller, key, 1, 1, "");
        else hook.afterDonate(caller, key, 1, 1, "");
    }

    function _callAdmin(uint256 id, uint8 action, address caller) internal {
        bytes4 expected = action < 7
            ? ILootJarHook.Unauthorized.selector
            : (action < 9 ? ILootJarHook.NothingToClaim.selector : ILootJarHook.InvalidCommitment.selector);
        _expectRevert(id, expected);
        vm.prank(caller);

        if (action == 0) hook.authorizePool(key, curator, 0, 1);
        else if (action == 1) hook.setPoolPricing(key, 1, 0, _emptyPoolKey(), Currency.wrap(address(0)));
        else if (action == 2) hook.setPoolLockBlocks(poolId, 1);
        // forge-lint: disable-next-line(unsafe-typecast)
        else if (action == 3) hook.setPoolMinQualifyingSwap(poolId, THIRTY_USDC);
        else if (action == 4) hook.setWethUsdcPool(key);
        else if (action == 5) hook.setTargetTick(poolId, 100);
        else if (action == 6) hook.donateLpReserve(key, 1);
        else if (action == 7) hook.claimUsdc();
        else if (action == 8) hook.claimRewards();
        else hook.claimRoll(999_999);
    }

    // --------------------------------------------------------------------------------------
    // Edge: 100 cooldown/slew boundaries + 10 commitment windows + 10 zero/boundary inputs
    // --------------------------------------------------------------------------------------

    function test_EdgeScenarioMatrix() public {
        uint256[10] memory offsets = [uint256(0), 1, 900, 1799, 1800, 1801, 3600, 7200, 86400, 172800];
        int24[10] memory deltas = [int24(0), 1, 250, 499, 500, 501, 600, 1000, 5000, 10000];

        uint256 id = 1;
        for (uint256 i = 0; i < 10; ++i) {
            for (uint256 j = 0; j < 10; ++j) {
                uint256 snap = _snap();
                vm.warp(block.timestamp + offsets[i]);

                bool cooldownPass = offsets[i] >= 1800;
                bool slewPass = deltas[j] <= 500;

                if (!cooldownPass) {
                    _expectRevert(id, ILootJarHook.CooldownActive.selector);
                } else if (!slewPass) {
                    _expectRevert(id, ILootJarHook.SlewBoundExceeded.selector);
                }

                vm.prank(curator);
                hook.setTargetTick(poolId, deltas[j]);
                if (cooldownPass && slewPass) {
                    // forge-lint: disable-next-line(unsafe-typecast)
                    _requireEq(id, uint256(int256(_poolTargetTick(poolId))), uint256(int256(deltas[j])));
                }
                _restore(snap);
                ++id;
            }
        }

        // Commitment window: 0 = too soon, 1..256 = valid, 257+ = expired.
        vm.roll(block.number + 1);
        uint256 commitmentId = hook.nextCommitmentId();
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        uint48 commitBlock = _commitmentBlock(commitmentId);

        uint256[10] memory windows = [uint256(0), 1, 2, 10, 100, 255, 256, 257, 500, 1000];
        for (uint256 i = 0; i < 10; ++i) {
            uint256 snap = _snap();
            vm.roll(uint256(commitBlock) + windows[i]);
            if (windows[i] == 0) {
                _expectRevert(id, ILootJarHook.ClaimTooSoon.selector);
                hook.claimRoll(commitmentId);
            } else if (windows[i] > 256) {
                _expectRevert(id, ILootJarHook.CommitmentExpired.selector);
                hook.claimRoll(commitmentId);
            } else {
                _mark(id);
                hook.claimRoll(commitmentId);
                _requireCase(id, _commitmentClaimed(commitmentId));
            }
            _restore(snap);
            ++id;
        }

        // Ten zero/boundary admin inputs.
        _expectAnyRevert(id);
        hook.donateLpReserve(key, 0);
        ++id;
        _expectAnyRevert(id);
        hook.donateLpReserve(key, 1);
        ++id;
        _expectRevert(id, ILootJarHook.InvalidLockBlocks.selector);
        hook.setPoolLockBlocks(poolId, 0);
        ++id;
        _expectRevert(id, ILootJarHook.ZeroNotional.selector);
        // forge-lint: disable-next-line(unsafe-typecast)
        hook.setPoolMinQualifyingSwap(poolId, 0);
        ++id;
        _expectRevert(id, ILootJarHook.ZeroAddress.selector);
        hook.authorizePool(key, address(0), 0, 1);
        ++id;
        PoolKey memory staticKey = key;
        staticKey.fee = 3_000;
        _expectRevert(id, ILootJarHook.DynamicFeeRequired.selector);
        hook.authorizePool(staticKey, curator, 0, 1);
        ++id;
        PoolKey memory wrongHooks = key;
        wrongHooks.hooks = IHooks(address(0));
        _expectRevert(id, ILootJarHook.InvalidPoolKey.selector);
        hook.authorizePool(wrongHooks, curator, 0, 1);
        ++id;
        _expectAnyRevert(id);
        hook.donateLpReserve(wrongHooks, 1);
        ++id;
        _expectRevert(id, ILootJarHook.NothingToClaim.selector);
        vm.prank(address(0xDEAD));
        hook.claimUsdc();
        ++id;
        _expectRevert(id, ILootJarHook.InvalidCommitment.selector);
        hook.claimRoll(type(uint256).max);
        ++id;

        _requireGe(0, id - 1, EDGE_TARGET);
    }

    function _modify() internal pure returns (ModifyLiquidityParams memory) {
        return ModifyLiquidityParams({ tickLower: -60, tickUpper: 60, liquidityDelta: 1, salt: bytes32(0) });
    }

    function _swap() internal pure returns (SwapParams memory) {
        return SwapParams({ zeroForOne: true, amountSpecified: -1, sqrtPriceLimitX96: MIN_PRICE_LIMIT });
    }

    function _zeroDelta() internal pure returns (BalanceDelta) {
        return BalanceDelta.wrap(0);
    }
}
