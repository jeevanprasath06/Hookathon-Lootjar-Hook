// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarTestBase } from "./LootJarTestBase.sol";
import { DecayMath } from "../src/libraries/DecayMath.sol";

/// @title TopOfBlockDecayTest
/// @notice Verifies the continuous integral decay and the no-split-discount invariant.
contract TopOfBlockDecayTest is LootJarTestBase {
    uint128 internal constant V0 = 1_500_000_000;

    /// @notice One aggregate trade must never be cheaper than the same volume split into pieces.
    function test_SplitTradesPayAtLeastAggregate() public pure {
        uint128 total = 10_000_000_000; // 10,000 USDC
        uint256 aggregate = DecayMath.integralSurcharge(0, total, V0);

        uint256 split10;
        uint128 cursor;
        for (uint128 i = 0; i < 10; ++i) {
            uint128 next = cursor + total / 10;
            split10 += DecayMath.integralSurcharge(cursor, next, V0);
            cursor = next;
        }

        uint256 split100;
        cursor = 0;
        for (uint128 i = 0; i < 100; ++i) {
            uint128 next = cursor + total / 100;
            split100 += DecayMath.integralSurcharge(cursor, next, V0);
            cursor = next;
        }

        assertGe(split10, aggregate, "10-way split received a discount");
        assertGe(split100, aggregate, "100-way split received a discount");
    }

    /// @notice The average rate at the top of the block approaches the peak; at V0 it is half.
    function test_DecayCurveRates() public pure {
        assertApproxEqAbs(DecayMath.averagePips(0, 1_000_000, V0), 30_000, 10);
        assertApproxEqAbs(DecayMath.averagePips(V0, V0 + 1_000_000, V0), 15_000, 100);
        assertEq(DecayMath.averagePips(V0, V0, V0), 0);
    }

    /// @notice The persistent accumulator resets on a new block and accumulates within a block.
    function test_BlockVolumeAccumulatesAndResets() public {
        bytes memory data = _userData(trader);

        uint256 jarBeforeFirst = usdcToken.balanceOf(address(jar));
        _swapWethForUsdc(trader, THIRTY_USDC, data);
        uint256 firstSurcharge = usdcToken.balanceOf(address(jar)) - jarBeforeFirst;

        (uint64 lastBlock, uint128 volumeAfterFirst,) = hook.poolDecayState(poolId);
        assertEq(lastBlock, uint64(block.number), "block not recorded");
        assertGt(volumeAfterFirst, 0, "volume not accumulated");
        assertGt(firstSurcharge, 0, "no surcharge taken to jar");

        // Second swap in the same block: marginal surcharge must be lower.
        uint256 jarBeforeSecond = usdcToken.balanceOf(address(jar));
        _swapWethForUsdc(trader, THIRTY_USDC, data);
        uint256 secondSurcharge = usdcToken.balanceOf(address(jar)) - jarBeforeSecond;
        assertLe(secondSurcharge, firstSurcharge, "same-block S2 exceeded S1");

        (, uint128 volumeAfterSecond,) = hook.poolDecayState(poolId);
        assertGt(volumeAfterSecond, volumeAfterFirst, "volume did not accumulate");

        // New block: volume resets and the peak rate is available again.
        vm.roll(block.number + 1);
        uint256 jarBeforeThird = usdcToken.balanceOf(address(jar));
        _swapWethForUsdc(trader, THIRTY_USDC, data);
        uint256 thirdSurcharge = usdcToken.balanceOf(address(jar)) - jarBeforeThird;

        (, uint128 volumeAfterReset,) = hook.poolDecayState(poolId);
        assertLt(volumeAfterReset, volumeAfterSecond, "block volume did not reset");
        assertGe(thirdSurcharge, secondSurcharge, "reset did not restore peak rate");
    }

    /// @notice A dust swap still settles and accrues volume but cannot qualify for a roll.
    function test_DustSwapDoesNotRoll() public {
        uint256 commitmentsBefore = hook.nextCommitmentId();
        _swapWethForUsdc(trader, 1_000_000, _userData(trader)); // 1 USDC notional

        assertEq(hook.nextCommitmentId(), commitmentsBefore, "dust swap committed a roll");
        (uint16 pity, uint32 streak,,, uint128 xp) = hook.userProfiles(trader);
        assertEq(pity, 0);
        assertEq(streak, 0);
        assertEq(xp, 0);
    }
}
