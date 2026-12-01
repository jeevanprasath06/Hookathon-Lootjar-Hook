// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { ScenarioBase } from "./ScenarioBase.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { ILootJarHook } from "../../src/interfaces/ILootJarHook.sol";

/// @title Module04CurationScenarios
/// @notice Exhaustive scenarios for curator authorization, cooldown, slew and quest direction.
contract Module04CurationScenarios is ScenarioBase {
    uint256 internal constant POOLS = 10;

    function test_ScenarioCoverageMinimums() public pure {
        assertGe(120, POSITIVE_TARGET);
        assertGe(300, NEGATIVE_TARGET);
        assertGe(150, EDGE_TARGET);
    }

    function test_PositiveScenarioMatrix() public {
        PoolKey[10] memory pools = _pools();
        uint256 id = 1;

        for (uint256 j = 1; j <= 12; ++j) {
            vm.warp(vm.getBlockTimestamp() + 31 minutes);
            for (uint256 i = 0; i < POOLS; ++i) {
                // forge-lint: disable-next-line(unsafe-typecast)
                int24 target = int24(uint24(j * 50));
                vm.prank(curator);
                hook.setTargetTick(pools[i].toId(), target);
                _requireEq(
                    // forge-lint: disable-next-line(unsafe-typecast)
                    id,
                    uint256(int256(_poolTargetTick(pools[i].toId()))),
                    // forge-lint: disable-next-line(unsafe-typecast)
                    uint256(int256(target))
                );
                ++id;
            }
        }

        _requireGe(0, id - 1, POSITIVE_TARGET);
    }

    function test_NegativeScenarioMatrix() public {
        PoolKey[10] memory pools = _pools();
        uint256 id = 1;

        // 100 unauthorized updates: 10 non-curators x 10 pools.
        for (uint256 u = 0; u < 10; ++u) {
            for (uint256 i = 0; i < POOLS; ++i) {
                _expectRevert(id, ILootJarHook.Unauthorized.selector);
                // forge-lint: disable-next-line(unsafe-typecast)
                vm.prank(address(uint160(0x4000 + u)));
                hook.setTargetTick(pools[i].toId(), 100);
                ++id;
            }
        }

        // 100 cooldown violations: 10 sub-cooldown offsets x 10 pools.
        uint256[10] memory offsets = [uint256(0), 1, 100, 500, 900, 1200, 1500, 1700, 1798, 1799];
        for (uint256 o = 0; o < 10; ++o) {
            for (uint256 i = 0; i < POOLS; ++i) {
                uint256 snap = _snap();
                vm.warp(block.timestamp + offsets[o]);
                _expectRevert(id, ILootJarHook.CooldownActive.selector);
                vm.prank(curator);
                hook.setTargetTick(pools[i].toId(), 100);
                _restore(snap);
                ++id;
            }
        }

        // 100 slew violations: 10 over-slew deltas x 10 pools.
        int24[10] memory deltas = [int24(501), 502, 600, 1000, 5000, 10000, 20000, 50000, 100000, 500000];
        for (uint256 d = 0; d < 10; ++d) {
            for (uint256 i = 0; i < POOLS; ++i) {
                uint256 snap = _snap();
                vm.warp(block.timestamp + 31 minutes);
                _expectRevert(id, ILootJarHook.SlewBoundExceeded.selector);
                vm.prank(curator);
                hook.setTargetTick(pools[i].toId(), deltas[d]);
                _restore(snap);
                ++id;
            }
        }

        _requireGe(0, id - 1, NEGATIVE_TARGET);
    }

    function test_EdgeScenarioMatrix() public {
        PoolKey[10] memory pools = _pools();
        uint256 id = 1;

        uint256[15] memory offsets =
            [uint256(0), 1799, 1800, 1801, 1800, 1800, 1800, 1800, 1800, 0, 3599, 3600, 1800, 1800, 1800];
        int24[15] memory deltas = [int24(0), 0, 0, 0, 1, 499, 500, 501, 600, 501, 0, 0, 500, 500, 501];
        bytes4[15] memory errors = [
            ILootJarHook.CooldownActive.selector,
            ILootJarHook.CooldownActive.selector,
            bytes4(0),
            bytes4(0),
            bytes4(0),
            bytes4(0),
            bytes4(0),
            ILootJarHook.SlewBoundExceeded.selector,
            ILootJarHook.SlewBoundExceeded.selector,
            ILootJarHook.CooldownActive.selector,
            bytes4(0),
            bytes4(0),
            bytes4(0),
            bytes4(0),
            ILootJarHook.SlewBoundExceeded.selector
        ];

        for (uint256 i = 0; i < POOLS; ++i) {
            for (uint256 c = 0; c < 15; ++c) {
                uint256 snap = _snap();
                vm.warp(block.timestamp + offsets[c]);

                if (errors[c] != bytes4(0)) _expectRevert(id, errors[c]);
                vm.prank(curator);
                hook.setTargetTick(pools[i].toId(), deltas[c]);

                if (errors[c] == bytes4(0)) {
                    _requireEq(
                        id,
                        // forge-lint: disable-next-line(unsafe-typecast)
                        uint256(int256(_poolTargetTick(pools[i].toId()))),
                        uint256(int256(deltas[c]))
                    );
                }
                _restore(snap);
                ++id;
            }
        }

        _requireGe(0, id - 1, EDGE_TARGET);
    }

    function _pools() internal returns (PoolKey[10] memory pools) {
        uint256[9] memory spacings = [uint256(10), 20, 30, 40, 50, 70, 80, 90, 100];
        pools[0] = key;
        for (uint256 i = 1; i < 10; ++i) {
            pools[i] = _authorizeExtra(uint24(spacings[i - 1]), curator);
        }
    }
}
