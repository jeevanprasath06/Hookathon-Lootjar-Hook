// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId } from "@uniswap/v4-core/src/types/PoolId.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";

/// @title LootJarConstants
/// @notice Single source of truth for every canonical LootJar parameter.
/// @dev Values are expressed in Uniswap pips (1e-6) unless a name explicitly says BPS, USDC, or WAD.
///      USDC is normalised to its native 6-decimal representation (`1 USDC == 1_000_000`).
///      The base Epic threshold is 9490 (5.0% inclusive; nominal 4.9%). The pity/streak/quest shift is capped at
///      1500 pips, which clamps the Epic threshold to 7990 and preserves the Rare band [7500, 7989].
///      Using 8990 as the base (10.0% Epic) with an 8.5x refund produces E[Payout] > 1.0 * surcharge,
///      which is a strictly positive-EV treasury drain and is deliberately rejected by this contract.
library LootJarConstants {
    /// @notice Base LP fee returned via the dynamic-fee override (30 bps).
    uint24 internal constant BASE_LP_FEE = 3_000;
    /// @notice Peak top-of-block surcharge (3.00% = 30,000 pips).
    uint24 internal constant MAX_SURCHARGE_PIPS = 30_000;
    /// @notice Human-readable peak surcharge (3.00% = 300 bps).
    uint16 internal constant MAX_SURCHARGE_BPS = 300;
    /// @notice Exponential half-life volume constant (1,500 USDC, 6 decimals).
    uint128 internal constant V0_DECAY = 1_500_000_000;
    /// @notice Volume required for one pity unit (30 USDC, 6 decimals).
    uint128 internal constant BASE_VOLUME_UNIT = 30_000_000;
    /// @notice Canonical L1 gacha gate (30 USDC, 6 decimals).
    uint128 internal constant MIN_QUALIFYING_SWAP_L1 = 30_000_000;
    /// @notice Basis-point denominator.
    uint256 internal constant BPS = 10_000;
    /// @notice LootVault share of cleared USDC (70%).
    uint256 internal constant SPLIT_VAULT_BPS = 7_000;
    /// @notice Curated LP Reserve share of cleared USDC (30%).
    uint256 internal constant SPLIT_CURATED_BPS = 3_000;
    /// @notice Hard cap on an Epic 8.5x refund ceiling ($500 USDC, 6 decimals).
    uint256 internal constant MAX_EPIC_PAYOUT_USDC = 500_000_000;
    /// @notice Legendary jackpot share of the LootVault (25%).
    uint256 internal constant JACKPOT_VAULT_BPS = 2_500;
    /// @notice Legendary payout cap as a multiple of the surcharge actually collected (100x).
    uint256 internal constant JACKPOT_FEE_MULTIPLIER = 100;
    /// @notice Minimum streak window (24 hours).
    uint64 internal constant STREAK_WINDOW_MIN = 86_400;
    /// @notice Maximum streak window (48 hours).
    uint64 internal constant STREAK_WINDOW_MAX = 172_800;
    /// @notice Nominal curation TWAP period (30 minutes).
    uint32 internal constant TWAP_PERIOD = 1_800;
    /// @notice Minimum anti-JIT lock length in blocks (volatile-pair floor).
    uint32 internal constant MIN_LOCK_BLOCKS = 1;
    /// @notice Maximum anti-JIT lock length the owner may configure (1,000 blocks, ~3.3 hours on L1).
    /// @dev Bounds privileged retroactive LP freezes; the lock is chosen explicitly at pool admission.
    uint32 internal constant MAX_LOCK_BLOCKS = 1_000;
    /// @notice Minimum active liquidity for a benchmark route ($100,000 USDC, 6 decimals).
    uint128 internal constant MIN_BENCHMARK_LIQUIDITY = 100_000_000_000;
    /// @notice Minimum USD-equivalent active depth for a direct-USDC pool ($50,000, 6 decimals).
    uint128 internal constant MIN_POOL_USD_DEPTH = 50_000_000_000;
    /// @notice Maximum allowed intra-swap sqrt-price impact for a cash-eligible reward.
    /// @dev 250 bps on sqrt price is approximately a 5.06% price impact.
    uint16 internal constant MAX_PRICE_IMPACT_BPS = 250;
    /// @notice Canonical base Epic threshold (4.9% base Epic odds).
    uint16 internal constant PITY_THRESHOLD_EPIC_BASE = 9_490;
    /// @notice Absolute Epic floor; preserves a >= 4.90% Rare window.
    uint16 internal constant PITY_FLOOR_EPIC_CLAMP = 7_990;
    /// @notice Maximum total threshold reduction (1,500 pips).
    uint16 internal constant MAX_PITY_THRESHOLD_REDUCTION = 1_500;
    /// @notice Epic-threshold reduction per pity point (25 pips).
    uint16 internal constant PITY_SHIFT_PER_POINT = 25;
    /// @notice Epic-threshold reduction for an active rebalance quest (500 pips).
    uint16 internal constant QUEST_SHIFT = 500;
    /// @notice Pity cap (20 points).
    uint16 internal constant PITY_CAP = 20;
    /// @notice Pity points awarded per qualifying volume unit.
    uint16 internal constant PITY_POINTS_PER_QUALIFYING_SWAP = 1;
    /// @notice PRNG modulus (10,000 outcomes).
    uint16 internal constant ROLL_MODULUS = 10_000;
    /// @notice First Rare roll (7,500).
    uint16 internal constant RARE_START = 7_500;
    /// @notice First Legendary roll (9,990).
    uint16 internal constant LEGENDARY_START = 9_990;

    /// @notice Gacha tier identifiers.
    uint8 internal constant TIER_COMMON = 0;
    uint8 internal constant TIER_RARE = 1;
    uint8 internal constant TIER_EPIC = 2;
    uint8 internal constant TIER_LEGENDARY = 3;

    /// @notice Pricing tier identifiers (Module 06).
    uint8 internal constant TIER_DISQUALIFIED = 0;
    uint8 internal constant TIER_DIRECT_USD = 1;
    uint8 internal constant TIER_ANCHOR_USD = 2;
    uint8 internal constant TIER_ANCHOR_WETH = 3;
}

/// @notice Packed per-pool intra-block decay accumulator.
/// @dev Exactly one storage slot. `blockVolume` MUST be persistent (not EIP-1153) because
///      transient storage is cleared at transaction end, while the decay window is one block.
struct PoolDecayState {
    uint64 lastBlockNumber;
    uint128 blockVolume;
    uint64 lastTimestamp;
}

/// @notice Packed per-pool authorization, curation and pricing configuration.
/// @dev Slot 0 packs authorization, curator, target, timestamp and pricing metadata (30 bytes).
///      Slot 1 packs the qualifying gate, verification block and anti-JIT lock length (24 bytes).
struct PoolConfig {
    bool authorized;
    address curator;
    int24 targetTick;
    uint48 lastRebalanceTime;
    uint8 pricingTier;
    uint8 baseTokenIndex;
    uint128 minQualifyingSwap;
    uint48 lastVerifiedBlock;
    uint32 lockBlocks;
    PoolId benchmarkPoolId;
}

/// @notice Packed consumer-retention state for one wallet.
/// @dev Exactly one slot (16 bytes). Calendar-day semantics are derived from `lastActiveTimestamp`.
struct UserStreak {
    uint64 lastActiveTimestamp;
    uint32 currentStreak;
    uint16 pityPoints;
    uint16 totalRolls;
}

/// @notice Auxiliary per-user state (nonce and lifetime XP), packed into one slot.
struct UserMeta {
    uint64 nonce;
    uint128 accumulatedXP;
}

/// @notice Two-step commit-claim record used for every eligible swap.
/// @dev Slot 0: user (20 bytes) + surcharge (12 bytes). Slot 1: commit block, threshold, nonce,
///      flags and notional gate. Slot 2: pool id. The roll is resolved from the fixed commit-block
///      hash within a 256-block window, so a contract wrapper cannot wait for favorable entropy.
struct RollCommitment {
    address user;
    uint96 surchargeUsdc;
    uint48 commitBlock;
    uint16 epicThreshold;
    uint64 nonce;
    bool claimed;
    bool questActive;
    uint128 notionalUsdc;
    PoolId poolId;
}

/// @title ILootJarHook
/// @notice External surface, custom errors, events and shared structs for the LootJar v4 hook.
/// @dev All Uniswap v4 callbacks are callable only by the PoolManager. The hook never calls
///      `poolManager.unlock()` from a callback; surcharges are settled with `poolManager.take()`.
interface ILootJarHook is IHooks {
    // --------------------------------------------------------------------------------------
    // Events
    // --------------------------------------------------------------------------------------

    /// @notice Emitted when the owner authorizes a pool and binds its curator.
    event PoolAuthorized(PoolId indexed poolId, address indexed curator, int24 initialTargetTick);
    /// @notice Emitted when a curator updates the rebalance target.
    event TargetTickUpdated(PoolId indexed poolId, int24 oldTick, int24 newTick);
    /// @notice Emitted when the owner installs a Tier 2/3 benchmark route.
    event PoolPricingUpdated(PoolId indexed poolId, uint8 pricingTier, uint8 baseTokenIndex, PoolId benchmarkPoolId);
    /// @notice Emitted when the owner changes the anti-JIT lock length.
    event PoolLockBlocksUpdated(PoolId indexed poolId, uint32 lockBlocks);
    /// @notice Emitted when the owner changes the per-pool gacha gate.
    event PoolMinQualifyingSwapUpdated(PoolId indexed poolId, uint128 minQualifyingSwap);
    /// @notice Emitted when the canonical WETH/USDC Tier 3 pool is registered.
    event WethUsdcPoolSet(PoolId indexed poolId, Currency indexed weth);

    /// @notice Emitted when a surcharge is taken directly to the TokenJar.
    event SurchargeTaken(
        PoolId indexed poolId,
        address indexed currency,
        uint256 amount,
        uint24 pips,
        uint256 notionalUsdc,
        uint256 surchargeUsdc
    );
    /// @notice Emitted when the PoolManager lacks the balance to settle a surcharge safely.
    event SurchargeSkipped(PoolId indexed poolId, address indexed currency, uint256 requestedAmount);

    /// @notice Emitted when a position's anti-JIT lock is refreshed.
    event PositionLocked(bytes32 indexed positionId, address indexed sender, uint48 depositBlock, uint32 lockBlocks);

    /// @notice Emitted when a roll is resolved and its capped payout is credited.
    event GachaRolled(
        address indexed user,
        PoolId indexed poolId,
        uint8 indexed tier,
        uint16 roll,
        uint256 payoutUsdc,
        uint256 surchargeUsdc,
        uint32 streak,
        uint16 pity
    );
    /// @notice Emitted when an eligible swap commits a roll for later resolution.
    event GachaCommitted(
        uint256 indexed commitmentId,
        address indexed user,
        PoolId indexed poolId,
        uint16 epicThreshold,
        uint256 surchargeUsdc
    );
    /// @notice Emitted when a committed roll is resolved by anyone.
    event GachaClaimed(uint256 indexed commitmentId, address indexed user, uint16 roll, uint8 tier, uint256 payoutUsdc);

    /// @notice Emitted when newly received USDC is split 70/30.
    event UsdcSynced(uint256 incoming, uint256 toLootVault, uint256 toLpReserve, uint256 totalReceived);
    /// @notice Emitted when a payout is moved from the LootVault into a user's claimable balance.
    event PayoutCredited(address indexed user, uint256 amount);
    /// @notice Emitted when a user withdraws accrued USDC.
    event RewardsClaimed(address indexed user, uint256 amount);
    /// @notice Emitted when LP-reserve USDC is donated to active in-range LPs.
    event LpReserveDonated(PoolId indexed poolId, uint256 amount);

    // --------------------------------------------------------------------------------------
    // Errors
    // --------------------------------------------------------------------------------------

    error CallerNotPoolManager();
    error Unauthorized();
    error PoolNotAuthorized();
    error InvalidPoolKey();
    error DynamicFeeRequired();
    error InvalidHookAddress();
    error ZeroAddress();
    error ZeroNotional();
    error InvalidUsdcDecimals();
    error InvalidPricingTier();
    error BaseTokenRequired();
    error InvalidBaseToken();
    error InvalidLockBlocks();
    error CooldownActive();
    error SlewBoundExceeded();
    error InvalidTick();
    error SurchargeTooLarge();
    error Reentrancy();
    error NothingToClaim();
    error TreasuryInsolvent();
    error InvalidCommitment();
    error ClaimTooSoon();
    error CommitmentExpired();
    error DonationFailed();
    error SettlementMismatch();
    error NotImplemented();

    // --------------------------------------------------------------------------------------
    // Administration
    // --------------------------------------------------------------------------------------

    /// @notice Authorizes a pool, binds a curator, classifies its pricing tier and fixes its anti-JIT lock.
    /// @param key Pool key; `key.hooks` must be this hook and `key.fee` must be dynamic.
    /// @param curator Curator allowed to call `setTargetTick` for this pool.
    /// @param initialTargetTick Initial curation target tick.
    /// @param lockBlocks Anti-JIT lock length in blocks: `1` for volatile pairs, `100` for correlated
    ///        stable pairs. Must be within `[MIN_LOCK_BLOCKS, MAX_LOCK_BLOCKS]`.
    /// @dev The value is applied on first authorization. Re-authorizing an existing pool preserves the
    ///      stored lock; use `setPoolLockBlocks` to change it.
    function authorizePool(PoolKey calldata key, address curator, int24 initialTargetTick, uint32 lockBlocks) external;

    /// @notice Updates the curation target with a 30-minute cooldown and a 500-tick slew bound.
    function setTargetTick(PoolId poolId, int24 newTargetTick) external;

    /// @notice Configures the pricing tier and, for Tier 2/3, the benchmark route and base token.
    /// @dev Tier 0/1 callers pass an empty benchmark key and a zero base token; Tier 2/3 callers
    ///      pass the target key, benchmark key, and base token so the route can be validated.
    /// @dev The target and benchmark keys are supplied so the hook can verify that the base token
    ///      belongs to the target pool and that `baseTokenIndex` points at the base-token side of
    ///      the benchmark. Tier 2 benchmarks must pair the base token with USDC; Tier 3 benchmarks
    ///      must pair it with WETH.
    function setPoolPricing(
        PoolKey calldata key,
        uint8 pricingTier,
        uint8 baseTokenIndex,
        PoolKey calldata benchmarkKey,
        Currency baseToken
    ) external;

    /// @notice Configures the anti-JIT lock length for a pool (1 block volatile, 100 blocks stable).
    /// @dev Bounded by `MAX_LOCK_BLOCKS`; changes apply to existing positions at removal time.
    function setPoolLockBlocks(PoolId poolId, uint32 lockBlocks) external;

    /// @notice Overrides the per-pool gacha qualification gate.
    function setPoolMinQualifyingSwap(PoolId poolId, uint128 minQualifyingSwap) external;

    /// @notice Registers the canonical WETH/USDC pool used by the Tier 3 valuation route.
    function setWethUsdcPool(PoolKey calldata key) external;

    // --------------------------------------------------------------------------------------
    // Vault & TJAR accounting
    // --------------------------------------------------------------------------------------

    /// @notice Permissionlessly accounts newly received USDC and applies the 70/30 split.
    function syncUsdc() external;

    /// @notice Withdraws the caller's accrued USDC rewards.
    function claimUsdc() external;

    /// @notice Backwards-compatible alias for `claimUsdc`.
    function claimRewards() external;

    /// @notice Donates accrued LP-reserve USDC to active in-range LPs via `poolManager.donate`.
    function donateLpReserve(PoolKey calldata key, uint256 amount) external;

    /// @notice Donates release-funded USDC and atomically consumes the specified pool contributions.
    /// @param key Authorized USDC-paired pool receiving the donation.
    /// @param amount USDC amount to donate.
    /// @param saleId Release whose remaining LP budget funds the donation.
    /// @param tokens Pool currencies whose contributions are consumed.
    function donateTrackedLpReserve(PoolKey calldata key, uint256 amount, uint256 saleId, address[] calldata tokens) external;

    // --------------------------------------------------------------------------------------
    // Commit-claim
    // --------------------------------------------------------------------------------------

    /// @notice Resolves a roll committed in an earlier block.
    /// @dev Permissionless: anyone may resolve a commitment; the payout always credits the committed user.
    function claimRoll(uint256 commitmentId) external;

    // --------------------------------------------------------------------------------------
    // Views
    // --------------------------------------------------------------------------------------

    /// @notice Convenience view returning the packed user state.
    function userProfiles(address user)
        external
        view
        returns (
            uint16 pityPoints,
            uint32 currentStreak,
            uint64 lastActiveTimestamp,
            uint64 nonce,
            uint128 accumulatedXP
        );

    /// @notice Returns the 30-minute time-weighted average tick for a pool.
    function twapTick(PoolId poolId) external view returns (int24);

    /// @notice Returns true when a pool has accumulated at least a full 30-minute TWAP window.
    function hasTwapWindow(PoolId poolId) external view returns (bool);
}
