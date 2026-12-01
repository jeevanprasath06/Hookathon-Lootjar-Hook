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
        custody = custody_;
        hook = custody_.hook();
    }

    /// @notice Attempts add and full removal in the same transaction using caller-funded maximums.
    /// @custom:economic-defense The anti-JIT revert rolls back principal transfers and both operations.
    /// @custom:gas-asymmetry The hook's block lock applies regardless of transaction gas price.
    function run(PoolKey calldata key, int24 lower, int24 upper, uint128 liquidity, uint128 max0, uint128 max1)
        external
    {
        if (entered != 0 || address(key.hooks) != hook || liquidity == 0
            || Currency.unwrap(key.currency0) == address(0) || Currency.unwrap(key.currency1) == address(0)) revert InvalidProbe();
        entered = 1;
        ERC20 t0 = ERC20(Currency.unwrap(key.currency0));
        ERC20 t1 = ERC20(Currency.unwrap(key.currency1));
        uint256 before0 = t0.balanceOf(address(this));
        uint256 before1 = t1.balanceOf(address(this));
        // Pull caller collateral and grant custody approval for the same-block open + close probe.
        if (max0 != 0) t0.safeTransferFrom(msg.sender, address(this), max0);
        if (max1 != 0) t1.safeTransferFrom(msg.sender, address(this), max1);
        t0.safeApprove(address(custody), max0);
        t1.safeApprove(address(custody), max1);
        // Open and immediately close in the same block; expected to revert with `AntiJIT_HardRevertSameBlock`.
        uint256 id = custody.openPosition(key, lower, upper, liquidity, max0, max1, block.timestamp + 300);
        custody.close(id, 0, 0, block.timestamp + 300);
        // Clear approvals and refund any tokens back to `msg.sender` if the hook allowed removal.
        t0.safeApprove(address(custody), 0);
        t1.safeApprove(address(custody), 0);
        uint256 after0 = t0.balanceOf(address(this));
        uint256 after1 = t1.balanceOf(address(this));
        if (after0 > before0) t0.safeTransfer(msg.sender, after0 - before0);
        if (after1 > before1) t1.safeTransfer(msg.sender, after1 - before1);
        entered = 0;
    }
}
