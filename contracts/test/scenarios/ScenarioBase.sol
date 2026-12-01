// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarTestBase } from "../LootJarTestBase.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { LPFeeLibrary } from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import { ModifyLiquidityParams, SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { BalanceDelta } from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import { PoolSwapTest } from "@uniswap/v4-core/src/test/PoolSwapTest.sol";

/// @title ScenarioBase
/// @notice Shared helpers for the exhaustive, data-driven scenario suites.
/// @dev Each module suite exposes positive, negative and edge matrices. Every case carries a
///      numeric ID; on failure the ID is emitted before `fail()`, so `forge test -vv` identifies
///      the exact matrix cell. Stateful matrices use EVM state snapshots to isolate cases.
abstract contract ScenarioBase is LootJarTestBase {
    uint256 internal constant POSITIVE_TARGET = 100;
    uint256 internal constant NEGATIVE_TARGET = 100;
    uint256 internal constant EDGE_TARGET = 100;

    struct CaseResult {
        uint256 id;
        bool ok;
    }

    /// @notice Empty benchmark key for Tier 0/1 configuration calls.
    function _emptyPoolKey() internal pure returns (PoolKey memory) {
        return PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(address(0)),
            fee: 0,
            tickSpacing: 0,
            hooks: IHooks(address(0))
        });
    }

    /// @notice Marks the start of a scenario. Useful in `-vv` traces on failure.
    function _mark(uint256 id) internal {
        emit log_named_uint("scenario", id);
    }

    function _requireCase(uint256 id, bool ok) internal {
        if (!ok) {
            emit log_named_uint("FAILED_SCENARIO_ID", id);
            fail();
        }
    }

    function _requireEq(uint256 id, uint256 actual, uint256 expected) internal {
        if (actual != expected) {
            emit log_named_uint("FAILED_SCENARIO_ID", id);
            emit log_named_uint("expected", expected);
            emit log_named_uint("actual", actual);
            fail();
        }
    }

    function _requireLe(uint256 id, uint256 actual, uint256 bound) internal {
        if (actual > bound) {
            emit log_named_uint("FAILED_SCENARIO_ID", id);
            emit log_named_uint("bound", bound);
            emit log_named_uint("actual", actual);
            fail();
        }
    }

    function _requireGe(uint256 id, uint256 actual, uint256 bound) internal {
        if (actual < bound) {
            emit log_named_uint("FAILED_SCENARIO_ID", id);
            emit log_named_uint("bound", bound);
            emit log_named_uint("actual", actual);
            fail();
        }
    }

    function _requireApprox(uint256 id, uint256 actual, uint256 expected, uint256 tolerance) internal {
        uint256 diff = actual > expected ? actual - expected : expected - actual;
        if (diff > tolerance) {
            emit log_named_uint("FAILED_SCENARIO_ID", id);
            emit log_named_uint("expected", expected);
            emit log_named_uint("actual", actual);
            emit log_named_uint("tolerance", tolerance);
            fail();
        }
    }

    function _expectRevert(uint256 id, bytes4 selector) internal {
        _mark(id);
        vm.expectRevert(selector);
    }

    function _expectAnyRevert(uint256 id) internal {
        _mark(id);
        vm.expectRevert();
    }

    function _snap() internal returns (uint256) {
        return vm.snapshotState();
    }

    function _restore(uint256 snapshotId) internal {
        vm.revertToState(snapshotId);
    }

    /// @notice Builds a sibling pool key with a different tick spacing.
    function _extraKey(uint24 tickSpacing) internal view returns (PoolKey memory) {
        return PoolKey({
            currency0: key.currency0,
            currency1: key.currency1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            // forge-lint: disable-next-line(unsafe-typecast)
            tickSpacing: int24(uint24(tickSpacing)),
            hooks: IHooks(address(hook))
        });
    }

    /// @notice Authorizes a sibling pool and returns its key.
    function _authorizeExtra(uint24 tickSpacing, address curator_) internal returns (PoolKey memory k) {
        k = _extraKey(tickSpacing);
        hook.authorizePool(k, curator_, 0, 1);
    }

    /// @notice Adds liquidity to an arbitrary authorized/initialized pool.
    function _addLiquidity(PoolKey memory k, int256 liquidityDelta, bytes32 salt) internal {
        modifyLiquidityRouter.modifyLiquidity(
            k,
            ModifyLiquidityParams({ tickLower: -600, tickUpper: 600, liquidityDelta: liquidityDelta, salt: salt }),
            ""
        );
    }

    /// @notice Executes a swap on an arbitrary pool as `who` (msg.sender and tx.origin).
    function _swapOn(PoolKey memory k, address who, bool zeroForOne, int256 amountSpecified, bytes memory hookData)
        internal
        returns (BalanceDelta delta)
    {
        vm.prank(who, who);
        delta = swapRouter.swap(
            k,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: amountSpecified,
                sqrtPriceLimitX96: zeroForOne ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT
            }),
            PoolSwapTest.TestSettings({ takeClaims: false, settleUsingBurn: false }),
            hookData
        );
    }

    /// @notice Deploys and initializes a sibling pool at 1:1 with liquidity.
    function _initAndFund(PoolKey memory k, int256 liquidityDelta) internal {
        manager.initialize(k, SQRT_PRICE_1_1);
        _addLiquidity(k, liquidityDelta, bytes32(uint256(0xBEEF)));
    }
}
