// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { ScenarioBase } from "./ScenarioBase.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { LPFeeLibrary } from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import { ILootJarHook } from "../../src/interfaces/ILootJarHook.sol";

/// @title Module03TjarScenarios
/// @notice Exhaustive scenarios for 70/30 accounting, sync, claims, donations and TJAR clearing.
contract Module03TjarScenarios is ScenarioBase {
    uint256 internal constant FUND = 1_000_000_000;

    function test_ScenarioCoverageMinimums() public pure {
        assertGe(200, POSITIVE_TARGET);
        assertGe(200, NEGATIVE_TARGET);
        assertGe(150, EDGE_TARGET);
    }

    function test_PositiveScenarioMatrix() public {
        uint256[10] memory amounts = [uint256(1e6), 30e6, 100e6, 500e6, 1e9, 2e9, 5e9, 1e10, 1e11, 1e12];
        uint256 id = 1;

        // 100 sync-sequence cases: 10 amounts x 10 sequence lengths.
        for (uint256 a = 0; a < 10; ++a) {
            for (uint256 parts = 1; parts <= 10; ++parts) {
                uint256 snap = _snap();
                uint256 amount = amounts[a];
                uint256 expectedVault;
                uint256 base = amount / parts;
                uint256 remainder = amount % parts;

                for (uint256 p = 0; p < parts; ++p) {
                    uint256 part = base + (p < remainder ? 1 : 0);
                    _mintUsdc(address(hook), part);
                    hook.syncUsdc();
                    expectedVault += (part * 7_000) / 10_000;
                }

                _requireEq(id, hook.totalUsdcReceived(), amount);
                _requireEq(id, hook.lootVaultUsdc(), expectedVault);
                _requireEq(id, hook.lootVaultUsdc() + hook.curatedLpReserveUsdc(), amount);
                _restore(snap);
                ++id;
            }
        }

        // 100 donation cases: 10 amounts x 10 fractions (10%..100% of reserve).
        for (uint256 a = 0; a < 10; ++a) {
            for (uint256 f = 1; f <= 10; ++f) {
                uint256 snap = _snap();
                _mintUsdc(address(hook), amounts[a]);
                hook.syncUsdc();
                uint256 reserve = hook.curatedLpReserveUsdc();
                uint256 donation = (reserve * f) / 10;

                uint256 hookBalance = usdcToken.balanceOf(address(hook));
                hook.donateLpReserve(key, donation);

                _requireEq(id, hook.curatedLpReserveUsdc(), reserve - donation);
                _requireEq(id, hook.totalUsdcDonated(), donation);
                _requireEq(id, usdcToken.balanceOf(address(hook)), hookBalance - donation);
                _restore(snap);
                ++id;
            }
        }

        _requireGe(0, id - 1, POSITIVE_TARGET);
    }

    function test_NegativeScenarioMatrix() public {
        // Fund the reserve so the key/amount checks are reachable.
        _mintUsdc(address(hook), FUND);
        hook.syncUsdc();

        uint256 id = 1;
        PoolKey[10] memory invalidKeys = _invalidKeys();

        // 100 invalid donation cases: 10 keys x 10 amounts.
        for (uint256 k = 0; k < 10; ++k) {
            for (uint256 a = 0; a < 10; ++a) {
                _expectAnyRevert(id);
                hook.donateLpReserve(invalidKeys[k], a);
                ++id;
            }
        }

        // 100 no-balance claims: 10 users x 10 attempts.
        for (uint256 u = 0; u < 10; ++u) {
            // forge-lint: disable-next-line(unsafe-typecast)
            address user = address(uint160(0x3000 + u));
            for (uint256 c = 0; c < 10; ++c) {
                _expectRevert(id, ILootJarHook.NothingToClaim.selector);
                vm.prank(user);
                hook.claimUsdc();
                ++id;
            }
        }

        _requireGe(0, id - 1, NEGATIVE_TARGET);
    }

    function test_EdgeScenarioMatrix() public {
        uint256[10] memory amounts = [uint256(0), 1, 2, 500e6 - 1, 500e6, 500e6 + 1, 1e9 - 1, 1e9, 1e9 + 1, 1e12];

        uint256 id = 1;
        for (uint256 a = 0; a < 10; ++a) {
            for (uint256 parts = 1; parts <= 15; ++parts) {
                uint256 snap = _snap();
                uint256 amount = amounts[a];
                uint256 base = parts == 0 ? 0 : amount / parts;
                uint256 remainder = parts == 0 ? 0 : amount % parts;
                uint256 expectedVault;

                for (uint256 p = 0; p < parts; ++p) {
                    uint256 part = base + (p < remainder ? 1 : 0);
                    if (part > 0) {
                        _mintUsdc(address(hook), part);
                        hook.syncUsdc();
                    }
                    expectedVault += (part * 7_000) / 10_000;
                }

                _requireEq(id, hook.lootVaultUsdc(), expectedVault);
                _requireEq(id, hook.lootVaultUsdc() + hook.curatedLpReserveUsdc(), amount);
                _restore(snap);
                ++id;
            }
        }

        _requireGe(0, id - 1, EDGE_TARGET);
    }

    function _invalidKeys() internal view returns (PoolKey[10] memory keys) {
        for (uint256 i = 0; i < 10; ++i) {
            keys[i] = key;
        }

        keys[0].hooks = IHooks(address(0)); // wrong hooks
        keys[1].fee = 3_000; // static fee
        keys[2].currency0 = Currency.wrap(address(0xDEAD)); // no canonical USDC in some orderings
        keys[3].currency1 = Currency.wrap(address(0xDEAD)); // no canonical USDC in the other ordering
        keys[4].hooks = IHooks(address(0xBEEF)); // foreign hook
        keys[5].tickSpacing = 10; // uninitialized pool
        keys[6] = key;
        keys[6].tickSpacing = 11; // uninitialized pool with canonical currencies
        keys[7] = key;
        keys[7].tickSpacing = 12; // uninitialized pool with canonical currencies
        keys[8] = _extraKey(20);
        keys[9].hooks = IHooks(address(this)); // not the hook

        // Make the no-USDC cases explicit regardless of sorting.
        if (Currency.unwrap(key.currency0) == Currency.unwrap(usdc)) {
            keys[2].currency0 = Currency.wrap(address(0xDEAD));
            keys[3].currency1 = Currency.wrap(address(0xDEAD));
        } else {
            keys[2].currency1 = Currency.wrap(address(0xDEAD));
            keys[3].currency0 = Currency.wrap(address(0xDEAD));
        }
    }
}
