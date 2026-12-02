// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ITokenJar} from "../interfaces/ITokenJar.sol";

interface IAccountingHookOwner {
    /// @notice Returns the hook owner authorized to manage tracked allocations.
    function owner() external view returns (address);
    /// @notice Returns the hook's current USDC reserve for LP rewards.
    function curatedLpReserveUsdc() external view returns (uint256);
}

/// @title SurchargeAccounting
/// @notice Generation-based accounting for pool contributions and release-funded donations.
/// @dev The hook must record only amounts successfully taken, the jar's releaser must seal only
///      assets successfully swept, and the hook must consume atomically with donation.
///      The contract holds no tokens; it is not an independent claim against the hook's reserve.
contract SurchargeAccounting {
    address public immutable hook;
    ITokenJar public immutable jar;
    uint256 public nextSaleId = 1;

    mapping(address token => uint256) public generation;
    mapping(address token => mapping(uint256 epoch => mapping(bytes32 poolId => uint256 amount))) public contribution;
    mapping(uint256 saleId => mapping(address token => uint256 epochPlusOne)) public saleEpoch;
    mapping(uint256 saleId => uint256 amount) public saleBudget;
    mapping(uint256 saleId => bool) public saleClosed;
    mapping(address token => mapping(uint256 epoch => uint256 count)) public generationRecords;
    mapping(uint256 saleId => uint256 count) public remainingRecords;
    uint256 public outstandingBudget;

    error Unauthorized();
    error InvalidAddress();
    error InvalidSale();
    error InvalidContribution();
    error InsufficientBudget();

    event ContributionRecorded(bytes32 indexed poolId, address indexed token, uint256 indexed epoch, uint256 amount);
    event TokenSealed(uint256 indexed saleId, address indexed token, uint256 indexed epoch);
    event SaleFunded(uint256 indexed saleId, uint256 amount);
    event ContributionConsumed(uint256 indexed saleId, bytes32 indexed poolId, address indexed token, uint256 amount);
    event AllocationConsumed(uint256 indexed saleId, bytes32 indexed poolId, uint256 amount);
    event UnallocatedBudgetReleased(uint256 indexed saleId, uint256 amount);
    event ContributionsForfeited(uint256 indexed saleId, bytes32 indexed poolId);

    /// @param _hook Hook that records receipts and consumes allocations during donation.
    /// @param _jar Jar whose permanently configured releaser closes release generations.
    constructor(address _hook, ITokenJar _jar) {
        /*
         * Permanently anchor this ledger to one hook and one TokenJar so no other contract can
         * forge contribution records or seal epochs out of sequence.
         */
        if (_hook == address(0) || address(_jar) == address(0)) revert InvalidAddress();
        hook = _hook;
        jar = _jar;
    }

    /// @notice Records a surcharge after the hook successfully transfers it into the jar.
    /// @custom:economic-defense Only the bound hook can record collected amounts; no gas-price
    ///         assumption is used to authorize or value a contribution.
    /// @custom:gas-asymmetry Work is constant per surcharge on L1 and L2; an additional storage
    ///         update increases swap cost and does not itself prevent capital-backed attacks.
    function record(bytes32 poolId, address token, uint256 amount) external {
        /*
         * Only the bound hook may log collected amounts into the token's current epoch. Counting
         * each distinct pool once per epoch lets future sales detect when all records are settled.
         */
        if (msg.sender != hook) revert Unauthorized();
        if (token == address(0) || amount == 0) revert InvalidContribution();
        uint256 epoch = generation[token];
        if (contribution[token][epoch][poolId] == 0) ++generationRecords[token][epoch];
        contribution[token][epoch][poolId] += amount;
        emit ContributionRecorded(poolId, token, epoch, amount);
    }

    /// @notice Starts a release. Only one release may be open at a time.
    function beginSale() external returns (uint256 saleId) {
        /*
         * Require the jar's active releaser and verify the previous sale was closed before issuing
         * the next monotonic `saleId`, isolating concurrent-era contributions across sales.
         */
        if (msg.sender != jar.releaser()) revert Unauthorized();
        saleId = nextSaleId;
        if (saleId > 1 && !saleClosed[saleId - 1]) revert InvalidSale();
        nextSaleId = saleId + 1;
    }

    /// @notice Closes a token generation immediately before its sweep in the open release.
    /// @dev The releaser must revert the complete transaction if the subsequent sweep fails.
    function sealToken(uint256 saleId, address token) external {
        /*
         * Ensure the open sale matches the latest unclosed ID and this token has not already been
         * sealed in it, preventing duplicate epoch binding within the same release.
         */
        if (msg.sender != jar.releaser()) revert Unauthorized();
        if (saleId == 0 || saleId + 1 != nextSaleId || saleClosed[saleId]) revert InvalidSale();
        if (token == address(0) || saleEpoch[saleId][token] != 0) revert InvalidContribution();
        /*
         * Record `epoch + 1` so zero stays unambiguous for "not sealed in this sale", add the
         * epoch's pool count to `remainingRecords`, and advance `generation` before the transfer.
         */
        uint256 epoch = generation[token];
        saleEpoch[saleId][token] = epoch + 1;
        remainingRecords[saleId] += generationRecords[token][epoch];
        generation[token] = epoch + 1;
        emit TokenSealed(saleId, token, epoch);
    }

    /// @notice Closes a release and records only the LP reserve actually funded by it.
    function fundSale(uint256 saleId, uint256 amount) external {
        /*
         * Close the active sale first, then reserve `amount` only if tracked contribution records
         * exist for this sale and total outstanding budgets stay within `curatedLpReserveUsdc`.
         */
        if (msg.sender != jar.releaser()) revert Unauthorized();
        if (saleId == 0 || saleId + 1 != nextSaleId || saleClosed[saleId]) revert InvalidSale();
        saleClosed[saleId] = true;
        if (remainingRecords[saleId] != 0) {
            uint256 reserve = IAccountingHookOwner(hook).curatedLpReserveUsdc();
            if (outstandingBudget > reserve || amount > reserve - outstandingBudget) revert InsufficientBudget();
            saleBudget[saleId] = amount;
            outstandingBudget += amount;
        }
        emit SaleFunded(saleId, saleBudget[saleId]);
    }

    /// @notice Consumes selected contributions and release budget for a donation to their pool.
    /// @dev The hook must call this atomically with the corresponding USDC donation. Each token
    ///      can occur once; duplicates revert and roll back all updates. Caller-controlled work is
    ///      bounded by `tokens.length`, so contributions can be consumed across transactions.
    /// @param saleId Release whose sealed contributions are being allocated.
    /// @param poolId Pool that contributed the selected tokens and receives the donation.
    /// @param tokens Selected pool currencies whose recorded contributions are consumed.
    /// @param amount USDC amount donated from the release's remaining LP budget.
    function consume(uint256 saleId, bytes32 poolId, address[] calldata tokens, uint256 amount) external {
        /*
         * Deduct the allocated USDC from both the sale budget and global `outstandingBudget` before
         * retiring the pool's records, then release any leftover rounding dust if none remain.
         */
        if (msg.sender != hook) revert Unauthorized();
        if (!saleClosed[saleId]) revert InvalidSale();
        if (amount == 0 || tokens.length == 0) revert InvalidContribution();
        uint256 budget = saleBudget[saleId];
        if (amount > budget) revert InsufficientBudget();
        saleBudget[saleId] = budget - amount;
        outstandingBudget -= amount;
        _consumeRecords(saleId, poolId, tokens);
        emit AllocationConsumed(saleId, poolId, amount);
        _releaseRemainder(saleId);
    }

    /// @notice Retires records that the hook owner elects not to allocate, without making a donation.
    /// @dev This permits recovery if a pool has no liquidity. It is discretionary and emits events.
    function forfeit(uint256 saleId, bytes32 poolId, address[] calldata tokens) external {
        /*
         * Only the hook owner can retire unusable pool records without a donation. Retiring the
         * last record releases any unallocated budget back to the general LP reserve.
         */
        if (msg.sender != IAccountingHookOwner(hook).owner()) revert Unauthorized();
        if (!saleClosed[saleId]) revert InvalidSale();
        if (tokens.length == 0) revert InvalidContribution();
        _consumeRecords(saleId, poolId, tokens);
        emit ContributionsForfeited(saleId, poolId);
        _releaseRemainder(saleId);
    }

    /// @dev Deletes each `(token, epoch, poolId)` contribution record for `saleId` and decrements
    ///      `remainingRecords[saleId]`. Reverts if any token has no recorded contribution for that sale/pool.
    function _consumeRecords(uint256 saleId, bytes32 poolId, address[] calldata tokens) private {
        /*
         * Decode each `epoch + 1` entry, verify a non-zero contribution exists for `(poolId, token)`
         * so duplicate tokens in calldata revert immediately, and delete each record atomically.
         */
        for (uint256 i; i < tokens.length; ++i) {
            address token = tokens[i];
            uint256 epochPlusOne = saleEpoch[saleId][token];
            if (epochPlusOne == 0) revert InvalidContribution();
            uint256 epoch = epochPlusOne - 1;
            uint256 value = contribution[token][epoch][poolId];
            if (value == 0) revert InvalidContribution();
            delete contribution[token][epoch][poolId];
            --remainingRecords[saleId];
            emit ContributionConsumed(saleId, poolId, token, value);
        }
    }

    /// @dev Releases any unallocated rounding/forfeited budget back from `outstandingBudget` once
    ///      every contribution record in `saleId` has been consumed or forfeited.
    function _releaseRemainder(uint256 saleId) private {
        /*
         * A sale holds its unused budget only while at least one contribution record remains. Once
         * all records are consumed or forfeited, the remainder stops encumbering later LP
         * donations.
         */
        if (remainingRecords[saleId] == 0) {
            uint256 remainder = saleBudget[saleId];
            if (remainder != 0) {
                saleBudget[saleId] = 0;
                outstandingBudget -= remainder;
                emit UnallocatedBudgetReleased(saleId, remainder);
            }
        }
    }
}
