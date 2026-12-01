// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {TwapOracle} from "../../src/libraries/TwapOracle.sol";

contract TwapQuietPoolHarness {
    TwapOracle.State private state;
    function seed(int24 tick, uint48 time) external { TwapOracle.seed(state, tick, time); }
    function write(int24 tick, uint48 time) external { TwapOracle.write(state, tick, time); }
    function consult(uint48 time) external view returns (int24) {
        return TwapOracle.consult(state, time, 1800, 0);
    }
}

contract TwapQuietPoolPoCTest is Test {
    function test_QuietPoolUsesLastTickForFullWindow() public {
        TwapQuietPoolHarness oracle = new TwapQuietPoolHarness();
        oracle.seed(0, 1);
        oracle.write(6000, 2);
        assertEq(oracle.consult(3601), 6000, "full window was at tick 6000");
    }
    function test_TargetWithinUnsampledTailUsesBothCumulativeEndpoints() public {
        TwapQuietPoolHarness oracle = new TwapQuietPoolHarness();
        oracle.seed(0, 1);
        oracle.write(6000, 2);
        oracle.write(0, 59);
        assertApproxEqAbs(int256(oracle.consult(1850)), 30, 1, "unsampled tail estimated from both endpoints");
    }
}
