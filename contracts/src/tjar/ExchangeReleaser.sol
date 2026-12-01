// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { Currency, CurrencyLibrary } from "@uniswap/v4-core/src/types/Currency.sol";
import { ITokenJar } from "../interfaces/ITokenJar.sol";
import { IExchangeReleaser } from "../interfaces/IExchangeReleaser.sol";
import { SurchargeAccounting } from "./SurchargeAccounting.sol";

interface IUsdcSync {
    /// @notice Accounts for USDC already received by the hook.
    function syncUsdc() external;
}

interface ITrackedReserve {
    /// @notice Returns the per-pool surcharge accounting ledger.
    function surchargeAccounting() external view returns (SurchargeAccounting);
    /// @notice Returns the current USDC reserve allocated to LP rewards.
    function curatedLpReserveUsdc() external view returns (uint256);
    /// @notice Returns the hook's USDC currency.
    function usdc() external view returns (Currency);
}

interface IERC20Minimal {
    /// @notice Transfers the posted-price token from the searcher.
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

/// @title ExchangeReleaser — Posted-Price Clearance Engine for TokenJar
/// @notice Searchers deposit threshold USDC to sweep mixed assets to themselves
contract ExchangeReleaser is IExchangeReleaser {
    using CurrencyLibrary for Currency;

    ITokenJar public immutable override TOKEN_JAR;
    Currency public immutable override resource;
    address public immutable override resourceRecipient;
    uint256 public immutable override threshold;
    SurchargeAccounting public immutable accounting;
    uint256 public override nonce;
    uint256 private _unlocked = 1;

    error Reentrancy();
    error OnlySelf();
    error InvalidNonce();
    error TransferFailed();
    error ZeroAddress();
    error ZeroThreshold();
    error InvalidAccounting();

    /// @notice Emitted when a searcher clears the jar and pays the posted price.
    event Released(uint256 indexed nonce, address indexed searcher, uint256 feePaid);

    /// @notice Deploys the posted-price releaser.
    /// @param _tokenJar Jar to sweep.
    /// @param _resource Posted-price resource (USDC).
    /// @param _recipient Receiver of the posted resource (the hook).
    /// @param _threshold Fixed posted price per release.
    constructor(ITokenJar _tokenJar, Currency _resource, address _recipient, uint256 _threshold) {
        if (address(_tokenJar) == address(0) || Currency.unwrap(_resource) == address(0) || _recipient == address(0)) {
            revert ZeroAddress();
        }
        if (_threshold == 0) revert ZeroThreshold();
        TOKEN_JAR = _tokenJar;
        resource = _resource;
        resourceRecipient = _recipient;
        threshold = _threshold;
        SurchargeAccounting found;
        try ITrackedReserve(_recipient).surchargeAccounting() returns (SurchargeAccounting configured) {
            found = configured;
        } catch { }
        if (address(found) != address(0)) {
            if (
                found.hook() != _recipient || address(found.jar()) != address(_tokenJar)
                    || Currency.unwrap(ITrackedReserve(_recipient).usdc()) != Currency.unwrap(_resource)
            ) revert InvalidAccounting();
        }
        accounting = found;
    }

    /// @notice Reports that successful releases synchronize the hook atomically.
    function atomicSyncEnabled() external pure returns (bool) {
        return true;
    }

    /// @inheritdoc IExchangeReleaser
    /// @custom:economic-defense The fixed price is paid before the buyer receives assets; realized value is market-dependent.
    /// @custom:gas-asymmetry Atomic settlement and the reentrancy guard apply equally on L1 and L2.
    /// @dev Accepted PF-08: the posted threshold is immutable but market value of selected assets
    ///      can be lower; callers choose the basket and `maxFee` does not constrain this price.
    ///      Accepted RT-G5/PF-02: a reverting selected token reverts this entire atomic sale.
    function release(
        uint256 _nonce,
        Currency[] calldata assets,
        address recipient,
        uint256 /* maxFee */
    )
        external
        override
    {
        if (_unlocked != 1) revert Reentrancy();
        if (_nonce != nonce) revert InvalidNonce();
        _unlocked = 2;
        nonce++;

        // Earlier direct receipts are synced before measuring this release's LP funding.
        IUsdcSync(resourceRecipient).syncUsdc();
        SurchargeAccounting ledger = accounting;
        uint256 saleId;
        uint256 reserveBefore;
        if (address(ledger) != address(0)) {
            saleId = ledger.beginSale();
            reserveBefore = ITrackedReserve(resourceRecipient).curatedLpReserveUsdc();
        }

        // Step 1: Flush any accumulated USDC in TokenJar to `resourceRecipient` and seal its accounting epoch.
        Currency[] memory oneAsset = new Currency[](1);
        oneAsset[0] = resource;
        if (saleId != 0 && resource.balanceOf(address(TOKEN_JAR)) != 0) {
            ledger.sealToken(saleId, Currency.unwrap(resource));
        }
        TOKEN_JAR.release(oneAsset, resourceRecipient);
        IUsdcSync(resourceRecipient).syncUsdc();

        // Step 2: Pull the buyer's fixed USDC `threshold` payment into `resourceRecipient` and measure net LP funding.
        bool transferred =
            IERC20Minimal(Currency.unwrap(resource)).transferFrom(msg.sender, resourceRecipient, threshold);
        if (!transferred) revert TransferFailed();
        IUsdcSync(resourceRecipient).syncUsdc();
        uint256 funded;
        if (saleId != 0) {
            funded = ITrackedReserve(resourceRecipient).curatedLpReserveUsdc() - reserveBefore;
        }

        // Step 3: Sweep the buyer's selected non-USDC tokens from TokenJar and bind the funded USDC budget to this sale.
        this.sweepSelected(assets, recipient, ledger, saleId);
        if (saleId != 0) ledger.fundSale(saleId, funded);

        _unlocked = 1;
        emit Released(_nonce, msg.sender, threshold);
    }

    /// @notice Sweeps non-resource assets during this contract's active release.
    /// @dev Callable only by this contract. Seal before token transfer so a token callback records
    ///      into the next generation; a failure rolls the seal and the whole release back.
    function sweepSelected(Currency[] calldata assets, address recipient, SurchargeAccounting ledger, uint256 saleId)
        external
    {
        if (msg.sender != address(this)) revert OnlySelf();
        Currency[] memory oneAsset = new Currency[](1);
        for (uint256 i; i < assets.length; ++i) {
            Currency asset = assets[i];
            if (Currency.unwrap(asset) == Currency.unwrap(resource)) continue;
            if (asset.balanceOf(address(TOKEN_JAR)) == 0) continue;
            if (saleId != 0) ledger.sealToken(saleId, Currency.unwrap(asset));
            oneAsset[0] = asset;
            TOKEN_JAR.release(oneAsset, recipient);
        }
    }
}
