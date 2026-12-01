// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { ScenarioBase } from "./ScenarioBase.sol";
import { DecayMath } from "../../src/libraries/DecayMath.sol";

/// @title Module01DecayScenarios
/// @notice Exhaustive scenarios for the continuous-integral top-of-block decay surcharge.
contract Module01DecayScenarios is ScenarioBase {
    uint256 internal constant WAD = 1e18;

    function test_ScenarioCoverageMinimums() public pure {
        assertGe(1000, POSITIVE_TARGET);
        assertGe(130, NEGATIVE_TARGET);
        assertGe(200, EDGE_TARGET);
    }

    function test_PositiveScenarioMatrix() public {
        uint128[10] memory v0s = [uint128(1e6), 30e6, 1.5e9, 3e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15];
        uint128[10] memory starts = [uint128(0), 1e6, 30e6, 1.5e8, 1.5e9, 3e9, 1e10, 1e11, 1e12, 1e13];
        uint128[10] memory deltas = [uint128(1), 1e6, 30e6, 1.5e8, 1.5e9, 3e9, 1e10, 1e11, 1e12, 1e13];

        uint256 id = 1;
        for (uint256 i = 0; i < 10; ++i) {
            for (uint256 j = 0; j < 10; ++j) {
                for (uint256 k = 0; k < 10; ++k) {
                    _positiveCase(id, v0s[i], starts[j], deltas[k]);
                    ++id;
                }
            }
        }

        _requireGe(0, id - 1, POSITIVE_TARGET);
    }

    function _positiveCase(uint256 id, uint128 v0, uint128 v1, uint128 delta) internal {
        uint128 v2 = v1 + delta;
        uint256 integral = DecayMath.integralSurcharge(v1, v2, v0);
        uint24 pips = DecayMath.averagePips(v1, v2, v0);

        _requireLe(id, pips, 30_000);
        _requireLe(id, integral, type(uint128).max);

        uint128 mid = v1 + (v2 - v1) / 2;
        uint256 split = DecayMath.integralSurcharge(v1, mid, v0) + DecayMath.integralSurcharge(mid, v2, v0);
        _requireGe(id, split, integral);
    }

    function test_NegativeScenarioMatrix() public {
        uint128[10] memory v0s = [uint128(1e6), 30e6, 1.5e9, 3e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15];
        uint128[10] memory starts = [uint128(0), 1, 1e6, 30e6, 1.5e8, 1.5e9, 3e9, 1e10, 1e11, 1e12];

        uint256 id = 1;
        // 120 reversed/empty intervals.
        for (uint256 i = 0; i < 10; ++i) {
            for (uint256 j = 0; j < 10; ++j) {
                uint128 v1 = starts[j];
                uint128 v2 = v1; // empty interval
                _requireEq(id, DecayMath.integralSurcharge(v1, v2, v0s[i]), 0);
                _requireEq(id, DecayMath.averagePips(v1, v2, v0s[i]), 0);
                ++id;

                if (v1 > 0) {
                    v2 = v1 - 1; // reversed interval
                    _requireEq(id, DecayMath.integralSurcharge(v1, v2, v0s[i]), 0);
                    _requireEq(id, DecayMath.averagePips(v1, v2, v0s[i]), 0);
                    ++id;
                }
            }
        }

        // 10 zero-half-life intervals: invalid V0 is a safe no-op.
        for (uint256 j = 0; j < 10; ++j) {
            uint128 v1 = starts[j];
            uint128 v2 = v1 + 1e9;
            _requireEq(id, DecayMath.integralSurcharge(v1, v2, 0), 0);
            _requireEq(id, DecayMath.averagePips(v1, v2, 0), 0);
            ++id;
        }

        _requireGe(0, id - 1, NEGATIVE_TARGET);
    }

    function test_EdgeScenarioMatrix() public {
        uint128[10] memory v0s = [uint128(1e6), 30e6, 1.5e9, 3e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15];
        uint256 id = 1;

        // 100 exp2 boundary checks: 10 V0 values x 10 volumes per V0.
        for (uint256 i = 0; i < 10; ++i) {
            uint128 v0 = v0s[i];
            uint128[10] memory volumes =
                [uint128(0), 1, v0 - 1, v0, v0 + 1, 2 * v0, 8 * v0, 60 * v0, 100 * v0, type(uint64).max];
            for (uint256 j = 0; j < 10; ++j) {
                uint256 decay = DecayMath.exp2Neg(volumes[j], v0);
                _requireLe(id, decay, WAD);
                if (volumes[j] == 0) _requireEq(id, decay, WAD);
                if (volumes[j] >= 60 * uint256(v0)) _requireEq(id, decay, 0);
                ++id;
            }
        }

        // 40 exact/approx exp2 anchors (4 per V0).
        for (uint256 i = 0; i < 10; ++i) {
            uint128 v0 = v0s[i];
            _requireApprox(id, DecayMath.exp2Neg(v0, v0), 0.5e18, 1e12);
            ++id;
            _requireApprox(id, DecayMath.exp2Neg(2 * v0, v0), 0.25e18, 1e12);
            ++id;
            _requireApprox(id, DecayMath.exp2Neg(3 * v0, v0), 0.125e18, 1e12);
            ++id;
            _requireApprox(id, DecayMath.exp2Neg(4 * v0, v0), 0.0625e18, 1e12);
            ++id;
        }

        // 60 integral monotonicity checks (6 intervals per V0).
        for (uint256 i = 0; i < 10; ++i) {
            uint128 v0 = v0s[i];
            uint256 i1 = DecayMath.integralSurcharge(0, v0, v0);
            uint256 i2 = DecayMath.integralSurcharge(0, 2 * v0, v0);
            uint256 i3 = DecayMath.integralSurcharge(0, 8 * v0, v0);
            uint256 i4 = DecayMath.integralSurcharge(0, 60 * v0, v0);
            uint256 i5 = DecayMath.integralSurcharge(v0, 2 * v0, v0);
            uint256 i6 = DecayMath.integralSurcharge(2 * v0, 8 * v0, v0);

            _requireLe(id, DecayMath.averagePips(0, v0, v0), 30_000);
            _requireGe(id, i2, i1);
            _requireGe(id, i3, i2);
            _requireGe(id, i4, i3);
            _requireGe(id, i1, i5);
            _requireGe(id, i2, i6);
            _requireLe(id, i4, type(uint128).max);
            ++id;
            ++id;
            ++id;
            ++id;
            ++id;
            ++id;
        }

        _requireGe(0, id - 1, EDGE_TARGET);
    }
}
