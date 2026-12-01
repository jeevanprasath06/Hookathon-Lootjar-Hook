// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";

/// @title ITokenJar
/// @notice Minimal interface for the Uniswap TokenJar multi-asset sink.
interface ITokenJar {
    /// @notice Returns the address authorized to sweep jar assets.
    function releaser() external view returns (address);
    /// @notice Returns the address authorized to configure the releaser once.
    function owner() external view returns (address);
    /// @notice One-time releaser configuration. Callable only by the owner.
    function setReleaser(address _releaser) external;
    /// @notice Transfers owner authority to a timelock or multisig.
    function transferOwnership(address newOwner) external;
    /// @notice Permanently removes owner authority while keeping the current releaser.
    function renounceOwnership() external;
    /// @notice Sweeps the full balance of every listed asset to `recipient`. Callable only by the releaser.
    function release(Currency[] calldata assets, address recipient) external;
}
