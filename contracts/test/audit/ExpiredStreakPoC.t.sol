// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarTestBase } from "../LootJarTestBase.sol";

contract ExpiredStreakPoC is LootJarTestBase {
    function test_ExpiredStreakRetainsGodModeOddsViaUnauthenticatedSwap() public {
        // 1. Establish a 60-day streak on trader
        vm.warp(86400 * 100);
        
        // Fast-forward 60 consecutive days of trading
        for (uint256 day = 0; day < 60; day++) {
            vm.warp(86400 * (100 + day) + 1000);
            _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        }

        (, uint32 initialStreak,,) = hook.userStreaks(trader);
        assertEq(initialStreak, 60, "Trader should have reached 60-day streak");

        // 2. Now trader stops trading for 180 days (6 months expired!)
        vm.warp(86400 * (100 + 60 + 180));

        // 3. Trader executes an unauthenticated swap via a contract wrapper
        // Sender is swapRouter, but hookData specifies trader, and tx.origin is NOT trader (or contract caller)
        address contractCaller = makeAddr("contractCaller");
        _mintAndApprove(contractCaller);

        vm.prank(contractCaller);
        uint256 cid = hook.nextCommitmentId();
        _swapWethForUsdc(contractCaller, QUALIFYING_SWAP, _userData(trader));

        // An unauthenticated third party cannot create a roll for the trader.
        assertEq(hook.nextCommitmentId(), cid, "third party created a commitment");

        // 5. Check stored streak: it was NEVER wiped!
        (, uint32 streakAfter,,) = hook.userStreaks(trader);
        assertEq(streakAfter, 60, "third party changed stored streak");
    }
}
