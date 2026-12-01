// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { ITokenJar } from "./ITokenJar.sol";

/// @title IExchangeReleaser
/// @notice Posted-price clearance interface for the LootJar TokenJar.
interface IExchangeReleaser {
    /// @notice Returns the jar being swept.
    function TOKEN_JAR() external view returns (ITokenJar);
    /// @notice Returns the USDC (or other resource) posted by the searcher.
    function resource() external view returns (Currency);
    /// @notice Returns the address that receives the posted resource.
    function resourceRecipient() external view returns (address);
    /// @notice Returns the fixed posted price per release.
    function threshold() external view returns (uint256);
    /// @notice Returns the next required release nonce.
    function nonce() external view returns (uint256);
    /// @notice Forwards jar resource and the posted price to `resourceRecipient`, syncing atomically, then sweeps selected assets.
    /// @param _nonce Must equal the current nonce; prevents replay and races.
    /// @param assets Jar assets to sweep; the resource is always excluded from the buyer sweep.
    /// @param recipient Receiver of the swept jar assets.
    /// @param maxFee Maximum acceptable fee (reserved for forward compatibility).
    function release(uint256 _nonce, Currency[] calldata assets, address recipient, uint256 maxFee) external;
}
