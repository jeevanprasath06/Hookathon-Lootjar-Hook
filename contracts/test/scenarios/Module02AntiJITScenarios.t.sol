// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { ScenarioBase } from "./ScenarioBase.sol";

/// @title Module02AntiJITScenarios
/// @notice Exhaustive scenarios for the per-position anti-JIT block lock.
contract Module02AntiJITScenarios is ScenarioBase {
    int256 internal constant POSITION_LIQUIDITY = 1_000_000_000;

    function test_ScenarioCoverageMinimums() public pure {
        assertGe(120, POSITIVE_TARGET);
        assertGe(200, NEGATIVE_TARGET);
        assertGe(150, EDGE_TARGET);
    }

    function test_PositiveScenarioMatrix() public {
        uint256 id = 1;
        for (uint256 lock = 2; lock <= 11; ++lock) {
            for (uint256 k = 0; k < 12; ++k) {
                uint256 offset = lock + k;
                bytes32 salt = keccak256(abi.encode("positive", lock, k));
                // forge-lint: disable-next-line(unsafe-typecast)
                hook.setPoolLockBlocks(poolId, uint32(lock));
                _addLiquidity(key, POSITION_LIQUIDITY, salt);
                vm.roll(block.number + offset);
                _mark(id);
                _addLiquidity(key, -POSITION_LIQUIDITY, salt);
                ++id;
            }
        }
        _requireGe(0, id - 1, POSITIVE_TARGET);
    }

    function test_NegativeScenarioMatrix() public {
        uint256 id = 1;
        for (uint256 saltIndex = 0; saltIndex < 10; ++saltIndex) {
            for (uint256 lock = 2; lock <= 11; ++lock) {
                for (uint256 k = 0; k < 2; ++k) {
                    uint256 offset = k == 0 ? 0 : lock - 1;
                    bytes32 salt = keccak256(abi.encode("negative", saltIndex, lock, k));
                    // forge-lint: disable-next-line(unsafe-typecast)
                    hook.setPoolLockBlocks(poolId, uint32(lock));
                    _addLiquidity(key, POSITION_LIQUIDITY, salt);
                    vm.roll(block.number + offset);
                    _expectAnyRevert(id);
                    _addLiquidity(key, -POSITION_LIQUIDITY, salt);
                    ++id;
                }
            }
        }
        _requireGe(0, id - 1, NEGATIVE_TARGET);
    }

    function test_EdgeScenarioMatrix() public {
        uint256[15] memory offsets = [uint256(0), 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 50, 100, 500, 1000];
        uint256 id = 1;
        hook.setPoolLockBlocks(poolId, 5);

        for (uint256 saltIndex = 0; saltIndex < 10; ++saltIndex) {
            for (uint256 k = 0; k < 15; ++k) {
                bytes32 salt = keccak256(abi.encode("edge", saltIndex, k));
                _addLiquidity(key, POSITION_LIQUIDITY, salt);
                vm.roll(block.number + offsets[k]);

                bool allowed = offsets[k] >= 5;
                if (!allowed) _expectAnyRevert(id);
                _mark(id);
                _addLiquidity(key, -POSITION_LIQUIDITY, salt);
                ++id;
            }
        }
        _requireGe(0, id - 1, EDGE_TARGET);
    }
}
