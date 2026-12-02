// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { ERC20 } from "solmate/src/tokens/ERC20.sol";
import { SafeTransferLib } from "solmate/src/utils/SafeTransferLib.sol";

interface IProbeCustody {
    /// @notice Opens a caller-funded position through the production custody path.
    function openPosition(PoolKey calldata, int24, int24, uint128, uint128, uint128, uint256) external returns (uint256);
    /// @notice Closes a position through the production custody path.
    function close(uint256, uint128, uint128, uint256) external;
    /// @notice Returns the hook used by custody.
    function hook() external view returns (address);
}

/// @notice Judge-only-purpose atomic add/remove attempt through the real custody path.
/// @dev A working hook reverts the whole attempt. If removal unexpectedly succeeds, all unused
///      tokens and withdrawn principal are returned to the caller; no position is left behind.
contract JudgeJitProbe {
    using SafeTransferLib for ERC20;
    IProbeCustody public immutable custody;
    address public immutable hook;
    uint256 private entered;
    error InvalidProbe();

    /// @notice Binds this probe to the custody contract and its hook.
    constructor(IProbeCustody custody_) {
        /*
         * Snapshot the hook address from custody at deployment so every later probe enforces that
         * the tested PoolKey targets the exact hook protecting that custody contract.
         */
        custody = custody_;
        hook = custody_.hook();
    }

    /// @notice Attempts add and full removal in the same transaction using caller-funded maximums.
    /// @custom:economic-defense The anti-JIT revert rolls back principal transfers and both operations.
    /// @custom:gas-asymmetry The hook's block lock applies regardless of transaction gas price.
    function run(PoolKey calldata key, int24 lower, int24 upper, uint128 liquidity, uint128 max0, uint128 max1)
        external
    {
        /*
         * Reject reentrant invocations, keys targeting another hook, zero liquidity, or native
         * zero-address currencies before touching caller funds or custody state.
         */
        if (entered != 0 || address(key.hooks) != hook || liquidity == 0
            || Currency.unwrap(key.currency0) == address(0) || Currency.unwrap(key.currency1) == address(0)) revert InvalidProbe();
        entered = 1;
        ERC20 t0 = ERC20(Currency.unwrap(key.currency0));
        ERC20 t1 = ERC20(Currency.unwrap(key.currency1));
        uint256 before0 = t0.balanceOf(address(this));
        uint256 before1 = t1.balanceOf(address(this));
        /*
         * Pull the caller's maximum collateral and grant exact allowance to custody so the probe
         * uses the identical production ERC20 and Permit2 path as a real liquidity provider.
         */
        if (max0 != 0) t0.safeTransferFrom(msg.sender, address(this), max0);
        if (max1 != 0) t1.safeTransferFrom(msg.sender, address(this), max1);
        t0.safeApprove(address(custody), max0);
        t1.safeApprove(address(custody), max1);
        /*
         * Open and immediately close the position within the same block; a working anti-JIT lock
         * reverts the entire call with `AntiJIT_HardRevertSameBlock`, rolling back prior pulls.
         */
        uint256 id = custody.openPosition(key, lower, upper, liquidity, max0, max1, block.timestamp + 300);
        custody.close(id, 0, 0, block.timestamp + 300);
        /*
         * If the lock ever allowed same-block removal, revoke residual approvals and refund all
         * recovered or unused collateral above the pre-call balance back to `msg.sender`.
         */
        t0.safeApprove(address(custody), 0);
        t1.safeApprove(address(custody), 0);
        uint256 after0 = t0.balanceOf(address(this));
        uint256 after1 = t1.balanceOf(address(this));
        if (after0 > before0) t0.safeTransfer(msg.sender, after0 - before0);
        if (after1 > before1) t1.safeTransfer(msg.sender, after1 - before1);
        entered = 0;
    }
}
