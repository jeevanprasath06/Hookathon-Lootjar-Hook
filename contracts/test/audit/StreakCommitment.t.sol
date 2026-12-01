// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LootJarTestBase } from "../LootJarTestBase.sol";
import { PoolId } from "@uniswap/v4-core/src/types/PoolId.sol";

contract StreakCommitmentTest is LootJarTestBase {
    function test_SeventhDayUsesUpdatedStreakForCommitment() public {
        uint256 id;
        for (uint256 day = 0; day < 7; ++day) {
            vm.warp((100 + day) * 1 days + 1000);
            id = hook.nextCommitmentId();
            _swapWethForUsdc(trader, QUALIFYING_SWAP, _userData(trader));
        }
        (, uint32 streak,,) = hook.userStreaks(trader);
        (,,, uint16 threshold,,, bool quest,,) = hook.rollCommitments(id);
        assertEq(streak, 7);
        assertEq(threshold, quest ? 8690 : 9190);
    }

    function test_DelayedClaimUsesStreakAtCommitment() public {
        uint256 id;
        for (uint256 day = 0; day < 7; ++day) {
            vm.warp((100 + day) * 1 days + 1000);
            id = hook.nextCommitmentId();
            _swapUsdcForWeth(trader, 120_000_000, _userData(trader));
        }
        (,, uint48 commitBlock,, uint64 nonce,, bool quest,,) = hook.rollCommitments(id);
        vm.roll(uint256(commitBlock) + 1);
        vm.warp(vm.getBlockTimestamp() + 5 days);

        // Choose a hash producing a Common roll, so the pity increment is deterministic.
        bytes32 hash;
        for (uint256 candidate = 1;; ++candidate) {
            hash = bytes32(candidate);
            uint256 seed = uint256(keccak256(abi.encodePacked(hash, trader, id, nonce, PoolId.unwrap(poolId))));
            if (seed % 10_000 < 7_500) break;
        }
        vm.setBlockhash(commitBlock, hash);
        hook.claimRoll(id);
        (,, uint16 pity,) = hook.userStreaks(trader);
        assertEq(pity, quest ? 10 : 5, "claim should use the seven-day multiplier");
    }
}
