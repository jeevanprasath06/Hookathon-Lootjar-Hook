// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { PoolId } from "@uniswap/v4-core/src/types/PoolId.sol";

/// @title AntiJITLib
/// @notice Position-key hashing and block-lock enforcement for LootJar's Anti-JIT LP Shield.
/// @author LootJar
/// @dev Uniswap v4's `beforeAddLiquidity` / `beforeRemoveLiquidity` callbacks receive the
///      **callback `sender`**, which is the address that called `PoolManager.modifyLiquidity`
///      (typically the canonical PositionManager or a router). It is never `msg.sender` inside
///      the hook (that is always the PoolManager). Hashing the callback `sender` is mandatory:
///      using `address(this)` or `tx.origin` would let distinct positions collide.
library AntiJITLib {
    /// @notice Reverts when liquidity is removed before the per-position lock expires.
    error AntiJIT_HardRevertSameBlock();

    /// @notice Computes the canonical position identifier used by the anti-JIT lock.
    /// @param sender Callback sender supplied by the PoolManager (the position owner/modifier).
    /// @param poolId Pool identifier.
    /// @param tickLower Lower tick of the position.
    /// @param tickUpper Upper tick of the position.
    /// @param salt Position salt (canonical PositionManager uses `bytes32(tokenId)`).
    /// @return positionId `keccak256(abi.encodePacked(sender, poolId, tickLower, tickUpper, salt))`.
    /// @custom:security-invariant Distinct senders, ranges and salts cannot produce the same key
    ///         under the deployed parameter set (Packed encoding of fixed-width values is injective
    ///         for this tuple because every component has a constant width).
    function positionId(address sender, PoolId poolId, int24 tickLower, int24 tickUpper, bytes32 salt)
        internal
        pure
        returns (bytes32)
    {
        /*
         * Hash the callback sender together with pool, tick range, and salt. Reusing only the NFT
         * or pool identifier would let unrelated positions share a lock.
         */
        return keccak256(abi.encodePacked(sender, PoolId.unwrap(poolId), tickLower, tickUpper, salt));
    }

    /// @notice Records the block in which a position was added or topped up.
    /// @dev A top-up intentionally resets the timer: fresh capital must also survive the lock.
    function recordDeposit(mapping(bytes32 => uint48) storage depositBlocks, bytes32 positionId_, uint48 blockNumber)
        internal
    {
        /*
         * Overwrite the position's deposit block unconditionally so topping up an older position
         * resets the lock timer on all of its liquidity, blocking shielded flash-loan add/remove.
         */
        depositBlocks[positionId_] = blockNumber;
    }

    /// @notice Enforces the per-pool block lock on removal.
    /// @param depositBlocks Mapping of position id to deposit block.
    /// @param positionId_ Position identifier.
    /// @param blockNumber Current block number.
    /// @param lockBlocks Lock length in blocks (1 for volatile pools, 100 for correlated stable pairs; maximum 1,000).
    /// @custom:economic-defense Flash-loan JIT liquidity must be repaid in the same block. A strict
    ///         same-block revert makes atomic JIT extraction mathematically impossible.
    /// @custom:gas-asymmetry On L1 the lock costs one SLOAD and is economically irrelevant to honest
    ///         LPs. On low-gas L2s the hard revert is the architectural guard: it does not rely on
    ///         gas friction and cannot be bypassed by paying a higher priority fee.
    function enforceLock(
        mapping(bytes32 => uint48) storage depositBlocks,
        bytes32 positionId_,
        uint256 blockNumber,
        uint32 lockBlocks
    ) internal view {
        /*
         * Compare the current block with the latest addition block under the pool policy. Same-
         * block exits are rejected even when gas prices are negligible.
         */
        uint48 depositBlock = depositBlocks[positionId_];
        if (depositBlock != 0 && blockNumber < uint256(depositBlock) + uint256(lockBlocks)) {
            revert AntiJIT_HardRevertSameBlock();
        }
    }
}
