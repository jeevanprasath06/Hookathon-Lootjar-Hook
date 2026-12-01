// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { Test } from "forge-std/Test.sol";
import { TwapOracle } from "../src/libraries/TwapOracle.sol";

contract TwapHarness {
    TwapOracle.State internal state;

    function write(int24 tick, uint32 ts) external {
        TwapOracle.write(state, tick, ts);
    }

    function consult(uint32 ts, uint32 period, int24 fallbackTick) external view returns (int24) {
        return TwapOracle.consult(state, ts, period, fallbackTick);
    }

    function seed(int24 tick, uint32 ts) external {
        TwapOracle.seed(state, tick, ts);
    }

    function hasFullWindow(uint32 ts, uint32 period) external view returns (bool) {
        return TwapOracle.hasFullWindow(state, ts, period);
    }

    function count() external view returns (uint16) {
        return state.count;
    }
}

/// @title TwapOracleTest
/// @notice Unit tests for the 30-minute observation ring and geometric TWAP.
contract TwapOracleTest is Test {
    TwapHarness internal oracle;

    function setUp() public {
        oracle = new TwapHarness();
    }

    function test_NoHistoryReturnsFallback() public view {
        assertEq(oracle.consult(1_000, 1_800, 42), 42);
    }

    function test_ConstantTickTwap() public {
        for (uint32 t = 1; t <= 1_801; t += 60) {
            oracle.write(100, t);
        }
        assertEq(oracle.consult(1_801, 1_800, 100), 100);
        assertEq(oracle.count(), 31);
    }

    function test_StepChangeAverage() public {
        for (uint32 t = 1; t <= 841; t += 60) {
            oracle.write(0, t);
        }
        oracle.write(100, 901);
        for (uint32 t = 961; t <= 1_801; t += 60) {
            oracle.write(100, t);
        }
        int24 twap = oracle.consult(1_801, 1_800, 0);
        assertApproxEqAbs(int256(twap), 50, 2);
    }

    function test_ShortHistoryUsesOldest() public {
        oracle.write(10, 1);
        assertEq(oracle.consult(601, 1_800, 10), 10);
    }

    function test_TargetBetweenObservations() public {
        oracle.write(0, 100);
        for (uint32 t = 200; t <= 1_900; t += 100) {
            oracle.write(100, t);
        }
        // 99 seconds at tick 0, then 1,701 seconds at tick 100 => ~94.5.
        assertApproxEqAbs(int256(oracle.consult(1_901, 1_800, 0)), 94, 1);
    }

    function test_RingBufferWrap() public {
        for (uint32 t = 1; t <= 2_401; t += 60) {
            oracle.write(5, t);
        }
        assertEq(oracle.count(), 32);
        assertEq(oracle.consult(2_401, 1_800, 5), 5);
    }

    function test_WriteIntervalCoalescesSameMinute() public {
        oracle.write(7, 1);
        oracle.write(7, 2);
        oracle.write(7, 59);
        assertEq(oracle.count(), 1);
        oracle.write(7, 61);
        assertEq(oracle.count(), 2);
    }

    function testFuzz_AverageWithinTickBounds(int24 a, int24 b, uint16 steps) public {
        vm.assume(a >= -100_000 && a <= 100_000);
        vm.assume(b >= -100_000 && b <= 100_000);
        vm.assume(steps >= 2 && steps <= 60);

        oracle.write(a, 1);
        for (uint16 i = 1; i <= steps; ++i) {
            oracle.write(b, uint32(1 + uint256(i) * 60));
        }
        uint32 nowTs = uint32(1 + uint256(steps) * 60);
        int24 twap = oracle.consult(nowTs, 1_800, a);

        int24 minTick = a < b ? a : b;
        int24 maxTick = a > b ? a : b;
        assertGe(int256(twap), int256(minTick) - 1);
        assertLe(int256(twap), int256(maxTick) + 1);
    }

    function test_SeedAndFullWindowGating() public {
        assertFalse(oracle.hasFullWindow(1_000, 1_800), "empty oracle claims full window");

        oracle.seed(100, 1_000);
        assertEq(oracle.count(), 1);
        assertFalse(oracle.hasFullWindow(1_000, 1_800), "0s elapsed claims full window");
        assertFalse(oracle.hasFullWindow(2_799, 1_800), "1799s elapsed claims full window");
        assertTrue(oracle.hasFullWindow(2_800, 1_800), "1800s elapsed does not have full window");
        assertTrue(oracle.hasFullWindow(3_000, 1_800), "2000s elapsed does not have full window");
    }

    function test_SameBlockSameTickNoop() public {
        oracle.seed(50, 1_000);
        // Writing same tick in same block does not change count or crash
        oracle.write(50, 1_000);
        assertEq(oracle.count(), 1);
    }
}
