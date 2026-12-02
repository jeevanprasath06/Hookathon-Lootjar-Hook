// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { Currency, CurrencyLibrary } from "@uniswap/v4-core/src/types/Currency.sol";
import { ITokenJar } from "../interfaces/ITokenJar.sol";

/// @title TokenJar — Official Uniswap Multi-Asset Surcharge & Confiscation Sink
/// @notice Receives fee surcharges and allows an authorized Releaser to sweep assets.
/// @dev The owner can rotate the releaser but can never move jar assets directly. For production,
///      transfer ownership to a 7-day timelock or renounce it after the releaser is configured.
contract TokenJar is ITokenJar {
    using CurrencyLibrary for Currency;

    address public override owner;
    address public override releaser;
    /// @notice True once the releaser has been configured; the owner can never change it afterwards.
    bool public releaserLocked;

    error OnlyOwner();
    error OnlyReleaser();
    error ZeroOwner();
    error ZeroReleaser();
    error ReleaserLocked();
    error OwnerCannotBeReleaser();
    error ReleaserNotConfigured();

    /// @notice Emitted when the owner rotates the releaser.
    event ReleaserSet(address indexed newReleaser);
    /// @notice Emitted when owner authority is transferred or renounced.
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    /// @notice Emitted when a releaser sweeps assets to a recipient.
    event JarReleased(Currency[] assets, address indexed recipient);

    /// @notice Deploys the jar with a configuration owner.
    /// @param _owner Initial owner; production deployments should use a timelock/multisig.
    constructor(address _owner) {
        /*
         * Enforce a non-zero initial governance owner so `setReleaser` remains reachable until
         * ownership is intentionally transferred or renounced after releaser binding.
         */
        if (_owner == address(0)) revert ZeroOwner();
        owner = _owner;
        emit OwnershipTransferred(address(0), _owner);
    }

    /// @dev Restricts access to the jar owner.
    modifier onlyOwner() {
        if (msg.sender != owner) revert OnlyOwner();
        _;
    }

    /// @inheritdoc ITokenJar
    /// @dev One-time configuration. The owner can never become the releaser and can never rotate
    ///      the releaser after this call, so a compromised owner key cannot rug the jar.
    function setReleaser(address _releaser) external override onlyOwner {
        /*
         * The releaser binding is one-shot and permanently blocks the owner from assigning itself,
         * preventing governance from draining accumulated surcharge tokens outside ExchangeReleaser.
         */
        if (releaserLocked) revert ReleaserLocked();
        if (_releaser == address(0)) revert ZeroReleaser();
        if (_releaser == owner) revert OwnerCannotBeReleaser();

        releaser = _releaser;
        releaserLocked = true;
        emit ReleaserSet(_releaser);
    }

    /// @inheritdoc ITokenJar
    function transferOwnership(address newOwner) external override onlyOwner {
        /*
         * Require a non-zero replacement so ownership cannot be accidentally burned before the
         * one-shot releaser is configured; deliberate renunciation must pass `renounceOwnership`.
         */
        if (newOwner == address(0)) revert ZeroOwner();
        address previous = owner;
        owner = newOwner;
        emit OwnershipTransferred(previous, newOwner);
    }

    /// @inheritdoc ITokenJar
    /// @dev Renouncing before the one-shot releaser is configured would leave the jar with no
    ///      owner and no releaser, permanently stranding every asset. Require the release path to
    ///      be operational first.
    function renounceOwnership() external override onlyOwner {
        /*
         * Ownership can be discarded only after the intended releaser is locked in. Otherwise the
         * jar would have neither an owner nor a releaser and would permanently trap funds.
         */
        if (!releaserLocked) revert ReleaserNotConfigured();
        address previous = owner;
        owner = address(0);
        emit OwnershipTransferred(previous, address(0));
    }

    /// @inheritdoc ITokenJar
    /// @dev Accepted RT-G5/PF-02: a selected token with a reverting transfer reverts the whole
    ///      release. Searchers can omit that token and retry, but its assets may remain stuck.
    ///      Arbitrary direct transfers are not enumerated or guaranteed to be sellable.
    function release(Currency[] calldata assets, address recipient) external override {
        /*
         * Restrict asset sweeps exclusively to the permanently bound releaser, skipping zero
         * balances so non-empty baskets avoid redundant transfers while remaining atomic.
         */
        if (msg.sender != releaser) revert OnlyReleaser();
        for (uint256 i = 0; i < assets.length; i++) {
            uint256 bal = assets[i].balanceOfSelf();
            if (bal > 0) {
                assets[i].transfer(recipient, bal);
            }
        }
        emit JarReleased(assets, recipient);
    }
}
