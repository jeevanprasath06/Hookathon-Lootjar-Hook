// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { LpPityMath } from "./libraries/LpPityMath.sol";

/// @title LpPityLedger
/// @notice Tracks fractional LP pity credits separately from swap-earned pity.
/// @dev The immutable custody contract must authenticate positions and value deposits before
///      calling this ledger. This contract does not verify prices or custody by itself.
contract LpPityLedger {
    error Unauthorized();
    error InvalidPosition();
    error InvalidLiquidity();

    struct PoolSettings {
        uint128 rateWad;
        uint64 epoch;
        bool paused;
    }

    struct PositionCredit {
        address owner;
        bytes32 poolId;
        uint128 liquidity;
        uint64 epoch;
        uint256 creditWad;
    }

    address public immutable owner;
    address public immutable custody;
    mapping(bytes32 => PoolSettings) public poolSettings;
    mapping(uint256 => PositionCredit) public positions;
    mapping(bytes32 => mapping(uint64 => mapping(address => uint256))) private _balances;

    event RateSet(bytes32 indexed poolId, uint128 rateWad);
    event PauseSet(bytes32 indexed poolId, bool paused);
    event EpochReset(bytes32 indexed poolId, uint64 epoch);
    event CreditAdded(uint256 indexed positionId, uint256 creditWad, uint128 liquidity);
    event CreditRemoved(uint256 indexed positionId, uint256 creditWad, uint128 liquidity);

    /// @notice Sets the only account that can change credits and the governing owner.
    constructor(address owner_, address custody_) {
        /*
         * Bind governance and the single custody contract at construction so no unauthorized
         * caller can ever mint or debit LP pity points out of sync with held positions.
         */
        if (owner_ == address(0) || custody_ == address(0)) revert Unauthorized();
        owner = owner_;
        custody = custody_;
    }

    /// @dev Restricts access to the ledger administrator.
    modifier onlyOwner() {
        if (msg.sender != owner) revert Unauthorized();
        _;
    }

    /// @dev Restricts access to the bound `LootPositionCustody` contract.
    modifier onlyCustody() {
        if (msg.sender != custody) revert Unauthorized();
        _;
    }

    /// @notice Sets points per dollar in 18-decimal units for future deposits only.
    function setRate(bytes32 poolId, uint128 rateWad) external onlyOwner {
        /*
         * Update the accrual rate for upcoming deposits without altering already-recorded credits,
         * preserving historical point balances across parameter tuning.
         */
        poolSettings[poolId].rateWad = rateWad;
        emit RateSet(poolId, rateWad);
    }

    /// @notice Disables both new accrual and application of existing points in a pool.
    function setPaused(bytes32 poolId, bool paused) external onlyOwner {
        /*
         * Pause flag gates both new credit accrual and `bonusOf` reads while keeping withdrawal
         * debits active so positions removed during a pause cannot retain stale credit.
         */
        poolSettings[poolId].paused = paused;
        emit PauseSet(poolId, paused);
    }

    /// @notice Invalidates prior credits without affecting users' underlying liquidity.
    function resetEpoch(bytes32 poolId) external onlyOwner {
        /*
         * Advance the pool epoch without reviving old credit. Positions credited under a prior
         * rate or configuration remain isolated from the new accounting period.
         */
        uint64 epoch = ++poolSettings[poolId].epoch;
        emit EpochReset(poolId, epoch);
    }

    /// @notice Returns currently applicable fractional points for a user in a pool.
    function bonusOf(bytes32 poolId, address user) external view returns (uint256) {
        /*
         * Return zero whenever the pool is paused; otherwise read only the active epoch bucket
         * so prior-epoch credits become inert immediately after an epoch reset.
         */
        PoolSettings storage cfg = poolSettings[poolId];
        return cfg.paused ? 0 : _balances[poolId][cfg.epoch][user];
    }

    /// @notice Records an actual liquidity addition and its separately verified USDC value.
    /// @dev A zero value tracks liquidity without awarding points. Only custody may call.
    /// @custom:economic-defense Credit rounds down and accrues only from verified principal.
    /// @custom:gas-asymmetry Splitting deposits cannot increase total points on L1 or L2.
    function recordAdd(uint256 id, bytes32 poolId, address user, uint128 addedLiquidity, uint128 valueUsdc)
        external
        onlyCustody
    {
        /*
         * Bind a newly opened NFT tokenId to its owner, pool, and epoch on first deposit, or verify
         * matching ownership and pool on subsequent top-ups; clear stale prior-epoch credits if
         * the pool epoch advanced since the position's last interaction.
         */
        if (user == address(0) || addedLiquidity == 0) revert InvalidLiquidity();
        PoolSettings storage cfg = poolSettings[poolId];
        PositionCredit storage p = positions[id];
        if (p.owner == address(0)) {
            p.owner = user;
            p.poolId = poolId;
            p.epoch = cfg.epoch;
        } else if (p.owner != user || p.poolId != poolId) {
            revert InvalidPosition();
        }
        if (p.epoch != cfg.epoch) {
            p.epoch = cfg.epoch;
            p.creditWad = 0;
        }

        /*
         * Always track `addedLiquidity` for future proportional debits even while paused, compute
         * fixed-point points only when unpaused, and saturate at zero instead of overflowing.
         */
        p.liquidity += addedLiquidity;
        uint256 creditWad = cfg.paused ? 0 : LpPityMath.credit(valueUsdc, cfg.rateWad);
        uint256 balance = _balances[poolId][cfg.epoch][user];
        if (creditWad > type(uint256).max - balance || creditWad > type(uint256).max - p.creditWad) {
            creditWad = 0;
        }
        p.creditWad += creditWad;
        _balances[poolId][cfg.epoch][user] = balance + creditWad;
        emit CreditAdded(id, creditWad, addedLiquidity);
    }

    /// @notice Removes points proportionally to withdrawn liquidity, rounded up.
    /// @custom:economic-defense Rounding prevents partial withdrawals retaining excess credit.
    /// @custom:gas-asymmetry The rounding invariant is independent of gas cost.
    function recordRemove(uint256 id, uint128 removedLiquidity) external onlyCustody {
        /*
         * Validate position existence and bounded withdrawal size, then debit active-epoch credit
         * proportionally (skipping stale-epoch entries that already have zero live balance) and
         * delete storage once remaining liquidity reaches zero.
         */
        PositionCredit storage p = positions[id];
        if (p.owner == address(0)) revert InvalidPosition();
        if (removedLiquidity == 0 || removedLiquidity > p.liquidity) revert InvalidLiquidity();
        PoolSettings storage cfg = poolSettings[p.poolId];
        uint256 debitWad;
        if (p.epoch == cfg.epoch) {
            debitWad = LpPityMath.debit(p.creditWad, removedLiquidity, p.liquidity);
            p.creditWad -= debitWad;
            _balances[p.poolId][p.epoch][p.owner] -= debitWad;
        }
        p.liquidity -= removedLiquidity;
        emit CreditRemoved(id, debitWad, removedLiquidity);
        if (p.liquidity == 0) delete positions[id];
    }
}
