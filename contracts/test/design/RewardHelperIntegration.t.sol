// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {LootJarTestBase} from "../LootJarTestBase.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {LootVaultLib} from "../../src/libraries/LootVaultLib.sol";

/// @notice Checks an actual Epic claim through the immutable payout helper.
contract RewardHelperIntegrationTest is LootJarTestBase {
    function test_EpicClaimUsesCanonicalPayout() public {
        _mintUsdc(address(hook), 1_000e6);
        hook.syncUsdc();
        uint256 id = hook.nextCommitmentId();
        _swapUsdcForWeth(trader, 31e6, _userData(trader));
        (, uint96 surcharge, uint48 commitBlock, uint16 threshold, uint64 nonce,,,,) = hook.rollCommitments(id);
        assertGt(surcharge, 0);
        bytes32 chosen;
        for (uint256 candidate = 1;; ++candidate) {
            chosen = bytes32(candidate);
            uint256 roll = uint256(keccak256(abi.encodePacked(chosen, trader, id, nonce, PoolId.unwrap(poolId)))) % 10_000;
            if (roll >= threshold && roll < 9_990) break;
        }
        vm.roll(uint256(commitBlock) + 1);
        vm.setBlockhash(commitBlock, chosen);
        hook.claimRoll(id);
        assertEq(hook.claimableUsdc(trader), LootVaultLib.epicPayout(surcharge, threshold));
    }
}
