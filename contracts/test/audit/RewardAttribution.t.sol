// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarTestBase } from "../LootJarTestBase.sol";

contract RewardAttributionTest is LootJarTestBase {
    function test_UnverifiedRecipientSkipsRewardsWithoutBlockingTaxedSwaps() public {
        uint256 firstId = hook.nextCommitmentId();
        uint256 jarBefore = usdcToken.balanceOf(address(jar));

        _swapWethForUsdc(trader, QUALIFYING_SWAP, "");
        _swapWethForUsdc(trader, QUALIFYING_SWAP, hex"ff");
        _swapWethForUsdc(trader, QUALIFYING_SWAP, abi.encode(type(uint256).max));
        _swapWethForUsdc(trader, QUALIFYING_SWAP, abi.encode(address(0)));
        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(attacker));

        assertEq(hook.nextCommitmentId(), firstId, "unverified beneficiary received a roll");
        assertGt(usdcToken.balanceOf(address(jar)), jarBefore, "swaps must still pay the surcharge");
        (, uint32 traderStreak,,) = hook.userStreaks(trader);
        (, uint32 attackerStreak,,) = hook.userStreaks(attacker);
        assertEq(traderStreak, 0);
        assertEq(attackerStreak, 0);

        _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        assertEq(hook.nextCommitmentId(), firstId + 1, "verified beneficiary must retain rewards");
    }
}
