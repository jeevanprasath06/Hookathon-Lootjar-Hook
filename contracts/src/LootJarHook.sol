// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { IUnlockCallback } from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId } from "@uniswap/v4-core/src/types/PoolId.sol";
import { Currency, CurrencyLibrary } from "@uniswap/v4-core/src/types/Currency.sol";
import { BalanceDelta } from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import { BeforeSwapDelta, BeforeSwapDeltaLibrary } from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import { ModifyLiquidityParams, SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { Hooks } from "@uniswap/v4-core/src/libraries/Hooks.sol";
import { LPFeeLibrary } from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import { StateLibrary } from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import { TickMath } from "@uniswap/v4-core/src/libraries/TickMath.sol";
import { FullMath } from "@uniswap/v4-core/src/libraries/FullMath.sol";
import { ImmutableState } from "@uniswap/v4-periphery/src/base/ImmutableState.sol";

import {
    ILootJarHook,
    LootJarConstants,
    PoolConfig,
    PoolDecayState,
    RollCommitment,
    UserMeta,
    UserStreak
} from "./interfaces/ILootJarHook.sol";
import { ITokenJar } from "./interfaces/ITokenJar.sol";
import { DecayMathHelper } from "./DecayMathHelper.sol";
import { SurchargeAccounting } from "./tjar/SurchargeAccounting.sol";
import { AntiJITLib } from "./libraries/AntiJITLib.sol";
import { GachaEngine } from "./libraries/GachaEngine.sol";
import { LootVaultLib } from "./libraries/LootVaultLib.sol";
import { PricingLib } from "./libraries/PricingLib.sol";
import { SwapTaxLib } from "./libraries/SwapTaxLib.sol";
import { TwapOracle } from "./libraries/TwapOracle.sol";

/// @notice Minimal metadata interface used only to enforce the 6-decimal USDC invariant.
interface IERC20Metadata {
    /// @notice Returns token decimal precision for the USDC deployment check.
    function decimals() external view returns (uint8);
}

interface ILpBonusCustody {
    /// @notice Returns the hook to which custody is bound.
    function hook() external view returns (address);
    /// @notice Returns the authenticated LP bonus for a user in a pool.
    function bonusOf(bytes32 poolId, address user) external view returns (uint256);
}

/// @title LootJarHook
/// @author LootJar
/// @notice Autonomous Uniswap v4 hook that internalises top-of-block LVR and JIT extraction and
///         redirects it into a USDC-denominated retail loyalty and liquidity-curation flywheel.
///
/// @dev Architecture:
///      1. Swap Shield     — continuous integral intra-block decay surcharge (DecayMath).
///      2. LP Shield       — strict per-position block lock (AntiJITLib).
///      3. Currency Engine — direct `poolManager.take` to TokenJar, permissionless `syncUsdc` 70/30.
///      4. Curator Engine  — 30-minute cooldown, 500-tick slew, quest flag in `beforeSwap`.
///      5. Consumer Engine — post-swap entropy gacha, clamped pity, calendar-day streaks, commit-claim.
///      6. Pricing Engine  — liquidity-gated 3-tier USDC notional (PricingLib).
///
///      Uniswap v4 lock discipline:
///      * Every callback is callable only by the PoolManager.
///      * `afterSwap` NEVER calls `poolManager.unlock()`. The surcharge is settled with
///        `poolManager.take()` inside the swap's existing unlock and returned as a native hook delta.
///      * `donateLpReserve` is an external owner action, not a callback, and therefore may open its
///        own unlock session. Its callback is one-shot and hash-bound.
contract LootJarHook is ILootJarHook, ImmutableState, IUnlockCallback {
    using CurrencyLibrary for Currency;
    using StateLibrary for IPoolManager;

    // --------------------------------------------------------------------------------------
    // Hook identity
    // --------------------------------------------------------------------------------------

    /// @notice Exact six-callback permission mask (0x2AC4).
    uint160 internal constant LOOTJAR_FLAGS = Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG
        | Hooks.AFTER_SWAP_FLAG | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG
        | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG;

    // --------------------------------------------------------------------------------------
    // Canonical parameters (public aliases of LootJarConstants)
    // --------------------------------------------------------------------------------------

    uint24 public constant BASE_LP_FEE = LootJarConstants.BASE_LP_FEE;
    uint24 internal constant MAX_SURCHARGE_PIPS = LootJarConstants.MAX_SURCHARGE_PIPS;
    uint16 public constant MAX_SURCHARGE_BPS = LootJarConstants.MAX_SURCHARGE_BPS;
    uint128 internal constant V0_DECAY = LootJarConstants.V0_DECAY;
    uint128 internal constant BASE_VOLUME_UNIT = LootJarConstants.BASE_VOLUME_UNIT;
    uint128 internal constant MIN_QUALIFYING_SWAP_L1 = LootJarConstants.MIN_QUALIFYING_SWAP_L1;
    uint256 internal constant SPLIT_VAULT_BPS = LootJarConstants.SPLIT_VAULT_BPS;
    uint256 internal constant SPLIT_CURATED_BPS = LootJarConstants.SPLIT_CURATED_BPS;
    uint256 internal constant MAX_EPIC_PAYOUT_USDC = LootJarConstants.MAX_EPIC_PAYOUT_USDC;
    uint256 internal constant JACKPOT_VAULT_BPS = LootJarConstants.JACKPOT_VAULT_BPS;
    uint256 internal constant JACKPOT_FEE_MULTIPLIER = LootJarConstants.JACKPOT_FEE_MULTIPLIER;
    uint64 internal constant STREAK_WINDOW_MIN = LootJarConstants.STREAK_WINDOW_MIN;
    uint64 internal constant STREAK_WINDOW_MAX = LootJarConstants.STREAK_WINDOW_MAX;
    uint32 internal constant TWAP_PERIOD = LootJarConstants.TWAP_PERIOD;
    uint32 internal constant TWAP_WRITE_INTERVAL = TwapOracle.WRITE_INTERVAL;
    uint16 internal constant TWAP_CARDINALITY = TwapOracle.CARDINALITY;
    uint32 internal constant MAX_LOCK_BLOCKS = LootJarConstants.MAX_LOCK_BLOCKS;
    uint128 internal constant MIN_BENCHMARK_LIQUIDITY = LootJarConstants.MIN_BENCHMARK_LIQUIDITY;
    uint16 internal constant PITY_THRESHOLD_EPIC_BASE = LootJarConstants.PITY_THRESHOLD_EPIC_BASE;
    uint16 internal constant PITY_FLOOR_EPIC_CLAMP = LootJarConstants.PITY_FLOOR_EPIC_CLAMP;
    uint16 internal constant MAX_PITY_THRESHOLD_REDUCTION = LootJarConstants.MAX_PITY_THRESHOLD_REDUCTION;
    uint16 internal constant PITY_POINTS_PER_QUALIFYING_SWAP = LootJarConstants.PITY_POINTS_PER_QUALIFYING_SWAP;
    uint16 internal constant PITY_CAP = LootJarConstants.PITY_CAP;
    int24 internal constant MAX_TICK_SLEW = 500;

    // --------------------------------------------------------------------------------------
    // Immutable configuration
    // --------------------------------------------------------------------------------------

    /// @notice Mixed-asset surcharge sink.
    ITokenJar public immutable tokenJar;
    /// @notice Protocol administrator (curator authorization, pricing, LP reserve donations).
    address public immutable owner;
    /// @notice Canonical 6-decimal USDC.
    Currency public immutable usdc;
    /// @notice Deployment-configurable gacha gate (30e6 on L1, 10e6 on L2).
    uint128 public immutable defaultMinSwapUsd;
    DecayMathHelper internal immutable decayMathHelper;
    SurchargeAccounting public immutable surchargeAccounting;

    // --------------------------------------------------------------------------------------
    // Pricing route configuration
    // --------------------------------------------------------------------------------------

    /// @notice Canonical WETH/USDC pool used by the Tier 3 route.
    PoolKey public wethUsdcKey;
    /// @notice Canonical WETH currency (derived from `wethUsdcKey`).
    Currency internal weth;

    // --------------------------------------------------------------------------------------
    // Persistent state
    // --------------------------------------------------------------------------------------

    mapping(PoolId => PoolConfig) public poolConfigs;
    mapping(PoolId => PoolDecayState) public poolDecayState;
    mapping(bytes32 => uint48) internal positionDepositBlock;
    mapping(address => UserStreak) public userStreaks;
    mapping(address => UserMeta) internal userMetas;
    mapping(address => uint256) public claimableUsdc;
    mapping(uint256 => RollCommitment) public rollCommitments;
    // The pity multiplier belongs to the swap that created the commitment, not the claim time.
    mapping(uint256 => uint32) private _commitmentStreak;
    mapping(PoolId => TwapOracle.State) internal _twapStates;

    uint256 public nextCommitmentId;

    /// @notice Unallocated 70% LootVault balance.
    uint256 public lootVaultUsdc;
    /// @notice Unallocated 30% Curated LP Reserve balance.
    uint256 public curatedLpReserveUsdc;
    /// @notice Cumulative USDC received via TJAR clearance and direct sync.
    uint256 public totalUsdcReceived;
    /// @notice Cumulative USDC paid to users.
    uint256 public totalUsdcPaidOut;
    /// @notice Cumulative USDC donated to LPs.
    uint256 public totalUsdcDonated;
    /// @notice USDC credited to users but not yet claimed.
    uint256 public reservedForClaims;

    bytes32 private _pendingDonationHash;
    uint256 private _reentrancyStatus = 1;

    /// @notice Base token configured for a Tier 2/3 route (zero for Tier 0/1).
    mapping(PoolId => Currency) public poolBaseToken;
    /// @notice One-time configured custody providing liquidity-backed pity bonuses.
    address public pityCustody;

    bytes32 private constant SWAP_DATA_TAG = keccak256("lootjar.swap.data");
    bytes32 private constant SWAP_PRICE_TAG = keccak256("lootjar.swap.price");

    /// @dev Transient swap handoff: pre-swap block volume, quest flag and reward-eligibility flag.
    struct SwapTransientData {
        uint128 startVolume;
        bool quest;
        bool rewardEligible;
    }

    /// @dev Settlement inputs kept in one memory pointer to avoid stack pressure in the hook.
    struct SettleData {
        uint24 pips;
        uint128 notional;
        uint160 preSqrtPriceX96;
        bool cashEligible;
    }

    /// @dev Settlement frame kept in one memory pointer to stay below the non-viaIR stack limit.
    struct SettleFrame {
        PoolId poolId;
        uint128 taxNotional;
        uint24 pips;
        uint160 preSqrtPriceX96;
        uint128 rewardNotional;
    }

    /// @dev Tax/reward/decay basis returned in one memory pointer.
    struct VolumeBasis {
        uint128 taxNotional;
        uint128 rewardNotional;
        uint24 pips;
    }

    /// @dev Post-settlement outcome returned in one memory pointer.
    struct SwapOutcome {
        uint256 collected;
        uint256 surchargeUsdc;
        uint128 rewardNotional;
    }

    /// @dev Consumer-engine context, kept in memory to avoid stack pressure in the non-viaIR build.
    struct LootContext {
        address user;
        PoolId poolId;
        uint128 notional;
        uint256 surchargeUsdc;
        bool quest;
        uint16 threshold;
        uint32 rewardStreak;
    }

    // --------------------------------------------------------------------------------------
    // Modifiers
    // --------------------------------------------------------------------------------------

    /// @dev Restricts access to the protocol owner.
    modifier onlyOwner() {
        if (msg.sender != owner) revert Unauthorized();
        _;
    }

    /// @dev Explicit callback guard. The inherited `ImmutableState.onlyPoolManager` is not used
    ///      because LootJar exposes the canonical `CallerNotPoolManager` error selector.
    modifier onlyPoolManagerCallback() {
        if (msg.sender != address(poolManager)) revert CallerNotPoolManager();
        _;
    }

    /// @dev Simple storage-based reentrancy lock (`1` = unlocked, `2` = locked).
    modifier nonReentrant() {
        if (_reentrancyStatus != 1) revert Reentrancy();
        _reentrancyStatus = 2;
        _;
        _reentrancyStatus = 1;
    }

    // --------------------------------------------------------------------------------------
    // Construction
    // --------------------------------------------------------------------------------------

    /// @notice Deploys the hook at a CREATE2-mined address carrying the 0x2AC4 permission mask.
    /// @param _poolManager Uniswap v4 PoolManager.
    /// @param _tokenJar Mixed-asset surcharge sink.
    /// @param _owner Protocol administrator.
    /// @param _usdc Canonical 6-decimal USDC.
    /// @param _defaultMinSwapUSD Default gacha gate in raw USDC units.
    constructor(
        IPoolManager _poolManager,
        ITokenJar _tokenJar,
        address _owner,
        Currency _usdc,
        uint128 _defaultMinSwapUSD
    ) ImmutableState(_poolManager) {
        /*
         * Reject zero addresses, zero min-swap thresholds, non-6-decimal USDC tokens, and
         * deployment addresses whose lowest 14 bits do not match the exact 0x2AC4 hook mask.
         */
        if (address(_tokenJar) == address(0) || _owner == address(0) || Currency.unwrap(_usdc) == address(0)) revert ZeroAddress();
        if (_defaultMinSwapUSD == 0) revert ZeroNotional();
        if (IERC20Metadata(Currency.unwrap(_usdc)).decimals() != 6) revert InvalidUsdcDecimals();
        if ((uint160(address(this)) & uint160((1 << 14) - 1)) != LOOTJAR_FLAGS) {
            revert InvalidHookAddress();
        }

        /*
         * Bind immutable protocol actors and deploy paired stateless math and generation-based
         * surcharge accounting helpers bound exclusively to this hook and TokenJar.
         */
        tokenJar = _tokenJar;
        owner = _owner;
        usdc = _usdc;
        defaultMinSwapUsd = _defaultMinSwapUSD;
        decayMathHelper = new DecayMathHelper();
        surchargeAccounting = new SurchargeAccounting(address(this), _tokenJar);
    }

    // --------------------------------------------------------------------------------------
    // Administration
    // --------------------------------------------------------------------------------------

    /// @dev Rejects zero and values above `MAX_LOCK_BLOCKS` with one underflow comparison.
    function _validateLockBlocks(uint32 lockBlocks) private pure {
        /*
         * Use unsigned underflow on `lockBlocks - 1` so both `0` (wraps to `uint32.max`) and any
         * value above `MAX_LOCK_BLOCKS` revert in a single comparison.
         */
        unchecked {
            if (lockBlocks - 1 >= MAX_LOCK_BLOCKS) revert InvalidLockBlocks();
        }
    }

    /// @inheritdoc ILootJarHook
    /// @custom:security-invariant Only the owner can attach the hook to a pool, and only with a
    ///         dynamic-fee key whose `hooks` field is this contract. Native-currency pools are refused
    ///         because TokenJar has no native receive hook. The anti-JIT lock must be supplied
    ///         explicitly and lie in `[MIN_LOCK_BLOCKS, MAX_LOCK_BLOCKS]`; there is no silent
    ///         one-block default that could under-protect a correlated stable pair.
    /// @custom:economic-defense One block already makes atomic flash-loan JIT mathematically
    ///         impossible because the loan cannot be repaid in the same transaction. Stable pairs are
    ///         admitted with a longer lock (100 blocks) so a capital-backed JIT position must carry
    ///         peg risk across many blocks; the 1,000-block cap prevents a privileged indefinite LP
    ///         freeze.
    /// @custom:gas-asymmetry The lock is a block-number check, not a gas-price check; it remains
    ///         effective on sub-cent L2s where gas friction is not a barrier.
    /// @dev Accepted FA-01: admission depends on owner review of external value and deep initial
    ///      liquidity; the depth backstop does not make this pool's spot price manipulation-proof.
    ///      Accepted stable-pool lock risk: governance must choose and maintain 100 blocks for
    ///      correlated stable pairs, because this function cannot identify them automatically.
    function authorizePool(PoolKey calldata key, address curator, int24 initialTargetTick, uint32 lockBlocks)
        external
        onlyOwner
    {
        /*
         * Enforce hook identity, dynamic-fee flag, non-zero curator, valid tick bounds, non-native
         * ERC20 legs (TokenJar has no native receive path), and explicit bounded anti-JIT lock.
         */
        if (address(key.hooks) != address(this)) revert InvalidPoolKey();
        if (!LPFeeLibrary.isDynamicFee(key.fee)) revert DynamicFeeRequired();
        if (curator == address(0)) revert ZeroAddress();
        if (initialTargetTick < TickMath.MIN_TICK || initialTargetTick > TickMath.MAX_TICK) revert InvalidTick();
        if (Currency.unwrap(key.currency0) == address(0) || Currency.unwrap(key.currency1) == address(0)) {
            revert InvalidPoolKey();
        }
        _validateLockBlocks(lockBlocks);

        PoolId poolId = key.toId();
        PoolConfig storage cfg = poolConfigs[poolId];
        bool fresh = !cfg.authorized;

        (uint8 tier,) = PricingLib.classify(key, usdc);

        /*
         * Apply default swap threshold and explicit `lockBlocks` only on first authorization so
         * re-authorizing a pool preserves its existing lock. Direct-USDC pairs enter Tier 1;
         * non-USDC pairs stay `TIER_DISQUALIFIED` until `setPoolPricing` binds a benchmark.
         */
        cfg.authorized = true;
        cfg.curator = curator;
        cfg.targetTick = initialTargetTick;
        cfg.lastRebalanceTime = uint48(block.timestamp);
        cfg.lastVerifiedBlock = uint48(block.number);
        if (fresh) {
            cfg.minQualifyingSwap = defaultMinSwapUsd;
            cfg.lockBlocks = lockBlocks;
        }
        if (tier == LootJarConstants.TIER_DIRECT_USD) {
            cfg.pricingTier = LootJarConstants.TIER_DIRECT_USD;
            cfg.baseTokenIndex = 0;
            cfg.benchmarkPoolId = PoolId.wrap(bytes32(0));
        }

        emit PoolAuthorized(poolId, curator, initialTargetTick);
    }

    /// @inheritdoc ILootJarHook
    function setTargetTick(PoolId poolId, int24 newTargetTick) external {
        /*
         * Enforce pool authorization, curator identity, and the 30-minute rebalance cooldown so
         * curators cannot flip the quest direction within one TWAP window.
         */
        PoolConfig storage cfg = poolConfigs[poolId];
        if (!cfg.authorized) revert PoolNotAuthorized();
        if (msg.sender != cfg.curator) revert Unauthorized();
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp < uint256(cfg.lastRebalanceTime) + uint256(TWAP_PERIOD)) {
            revert CooldownActive();
        }

        /*
         * Clamp `newTargetTick` to Uniswap v4 tick limits and enforce the ±500-tick per-update
         * slew cap before persisting the new target and advancing `lastRebalanceTime`.
         */
        if (newTargetTick < TickMath.MIN_TICK || newTargetTick > TickMath.MAX_TICK) revert InvalidTick();
        int24 oldTick = cfg.targetTick;
        int256 delta = int256(newTargetTick) - int256(oldTick);
        if (delta < 0) delta = -delta;
        if (delta > MAX_TICK_SLEW) revert SlewBoundExceeded();

        cfg.targetTick = newTargetTick;
        cfg.lastRebalanceTime = uint48(block.timestamp);
        emit TargetTickUpdated(poolId, oldTick, newTargetTick);
    }

    /// @inheritdoc ILootJarHook
    /// @dev The key-based overload validates the target-pool composition and the benchmark side at
    ///      configuration time, so a misconfigured route can never silently zero the tax basis or
    ///      invert the valuation.
    ///      Accepted FA-04/RT-P1: the owner must separately review benchmark depth and price impact;
    ///      this configuration check cannot make a thin benchmark spot manipulation-resistant.
    function setPoolPricing(
        PoolKey calldata key,
        uint8 pricingTier,
        uint8 baseTokenIndex,
        PoolKey calldata benchmarkKey,
        Currency baseToken
    ) external onlyOwner {
        /*
         * Validate that `baseToken` belongs to the target pool without being the quote anchor
         * itself, and verify `benchmarkKey` pairs `baseToken` at `baseTokenIndex` with USDC
         * (Tier 2) or canonical WETH (Tier 3) so a route cannot invert or zero tax metering.
         */
        PoolId poolId = key.toId();

        if (pricingTier == LootJarConstants.TIER_ANCHOR_USD || pricingTier == LootJarConstants.TIER_ANCHOR_WETH) {
            address base = Currency.unwrap(baseToken);
            address bench0 = Currency.unwrap(benchmarkKey.currency0);
            address bench1 = Currency.unwrap(benchmarkKey.currency1);
            if (base == address(0)) revert BaseTokenRequired();
            if (bench0 == address(0) || bench1 == address(0)) revert InvalidPoolKey();
            if (base != Currency.unwrap(key.currency0) && base != Currency.unwrap(key.currency1)) {
                revert InvalidBaseToken();
            }
            if (base == Currency.unwrap(usdc)) revert InvalidBaseToken();
            if (pricingTier == LootJarConstants.TIER_ANCHOR_WETH && base == Currency.unwrap(weth)) {
                revert InvalidBaseToken();
            }

            address benchmarkBase = baseTokenIndex == 0 ? bench0 : bench1;
            address benchmarkOther = baseTokenIndex == 0 ? bench1 : bench0;
            if (benchmarkBase != base) revert InvalidBaseToken();
            if (pricingTier == LootJarConstants.TIER_ANCHOR_USD) {
                if (benchmarkOther != Currency.unwrap(usdc)) revert InvalidPoolKey();
            } else if (benchmarkOther != Currency.unwrap(weth)) {
                revert InvalidPoolKey();
            }
        }

        _setPoolPricing(poolId, pricingTier, baseTokenIndex, benchmarkKey.toId(), baseToken);
    }

    /// @dev Shared configuration path. Tier 2/3 binds the exact base token used for valuation;
    ///      the other leg is deliberately not priced (it returns zero notional at swap time).
    function _setPoolPricing(
        PoolId poolId,
        uint8 pricingTier,
        uint8 baseTokenIndex,
        PoolId benchmarkPoolId,
        Currency baseToken
    ) private {
        /*
         * Validate authorized pool, tier bounds, and side index, clearing `baseToken` on
         * non-anchored tiers before stamping `lastVerifiedBlock` and storing the route.
         */
        PoolConfig storage cfg = poolConfigs[poolId];
        if (!cfg.authorized) revert PoolNotAuthorized();
        if (pricingTier > LootJarConstants.TIER_ANCHOR_WETH) revert InvalidPricingTier();
        if (baseTokenIndex > 1) revert InvalidPoolKey();

        bool anchored =
            pricingTier == LootJarConstants.TIER_ANCHOR_USD || pricingTier == LootJarConstants.TIER_ANCHOR_WETH;
        if (anchored) {
            if (baseToken == usdc) revert InvalidBaseToken();
            if (pricingTier == LootJarConstants.TIER_ANCHOR_WETH && baseToken == weth) revert InvalidBaseToken();
        } else {
            baseToken = Currency.wrap(address(0));
        }

        cfg.pricingTier = pricingTier;
        cfg.baseTokenIndex = baseTokenIndex;
        cfg.benchmarkPoolId = benchmarkPoolId;
        cfg.lastVerifiedBlock = uint48(block.number);
        poolBaseToken[poolId] = baseToken;
        emit PoolPricingUpdated(poolId, pricingTier, baseTokenIndex, benchmarkPoolId);
    }

    /// @inheritdoc ILootJarHook
    /// @custom:security-invariant The owner cannot freeze LPs indefinitely: every configured lock is
    ///         in `[MIN_LOCK_BLOCKS, MAX_LOCK_BLOCKS]`. A change applies to existing positions when
    ///         they are removed, so the cap also bounds retroactive withdrawal delays.
    /// @custom:economic-defense The stable-pair path is safe only when the lock materially exceeds one
    ///         block; the cap prevents both accidental and malicious unbounded extension while leaving
    ///         enough room for slow L2 block times.
    /// @custom:gas-asymmetry Enforcement is a single block-number comparison, so the guard does not
    ///         depend on L1 gas costs and remains effective on low-fee L2 deployments.
    /// @dev Accepted stable-pool dependency: this bounded setter does not classify correlated
    ///      assets. Governance must preserve the reviewed 100-block setting for stable pairs.
    function setPoolLockBlocks(PoolId poolId, uint32 lockBlocks) external onlyOwner {
        /*
         * Enforce `[1, MAX_LOCK_BLOCKS]` bounds on lock updates for authorized pools so
         * governance can maintain stable-pair protection without indefinitely locking LP exits.
         */
        _validateLockBlocks(lockBlocks);
        PoolConfig storage cfg = poolConfigs[poolId];
        if (!cfg.authorized) revert PoolNotAuthorized();
        cfg.lockBlocks = lockBlocks;
        emit PoolLockBlocksUpdated(poolId, lockBlocks);
    }

    /// @inheritdoc ILootJarHook
    function setPoolMinQualifyingSwap(PoolId poolId, uint128 minQualifyingSwap) external onlyOwner {
        /*
         * Require a nonzero threshold on an authorized pool so dust trades cannot be enabled to
         * farm rolls or grief commitment storage.
         */
        if (minQualifyingSwap == 0) revert ZeroNotional();
        PoolConfig storage cfg = poolConfigs[poolId];
        if (!cfg.authorized) revert PoolNotAuthorized();
        cfg.minQualifyingSwap = minQualifyingSwap;
        emit PoolMinQualifyingSwapUpdated(poolId, minQualifyingSwap);
    }

    /// @notice Binds a custody contract once; unrelated liquidity routers remain permissionless.
    function setPityCustody(address custody) external onlyOwner {
        /*
         * Enforce one-shot custody binding to a contract that points back to this hook, keeping
         * LP pity bonuses anchored to the immutable custody deployment.
         */
        if (pityCustody != address(0) || custody == address(0) || ILpBonusCustody(custody).hook() != address(this)) {
            revert InvalidPoolKey();
        }
        pityCustody = custody;
    }

    /// @inheritdoc ILootJarHook
    function setWethUsdcPool(PoolKey calldata key) external onlyOwner {
        /*
         * Verify the pool pairs canonical USDC with a non-zero WETH token and preserve the
         * already-bound WETH address if re-registered, preventing Tier 3 anchor drift.
         */
        address currency0 = Currency.unwrap(key.currency0);
        address currency1 = Currency.unwrap(key.currency1);
        address canonicalUsdc = Currency.unwrap(usdc);
        if (currency0 != canonicalUsdc && currency1 != canonicalUsdc) revert InvalidPoolKey();

        address other = currency0 == canonicalUsdc ? currency1 : currency0;
        if (other == address(0)) revert InvalidPoolKey();
        address canonicalWeth = Currency.unwrap(weth);
        if (canonicalWeth != address(0) && other != canonicalWeth) revert InvalidPoolKey();

        weth = Currency.wrap(other);
        wethUsdcKey = key;
        emit WethUsdcPoolSet(key.toId(), Currency.wrap(other));
    }

    // --------------------------------------------------------------------------------------
    // Uniswap v4 callbacks
    // --------------------------------------------------------------------------------------

    /// @inheritdoc IHooks
    /// @custom:security-invariant Only the owner can initialize an authorized pool. Authorizing a
    ///         pool and initializing it at the reviewed price must be one owner-controlled
    ///         sequence (an owner EOA transaction bundle or a multisig batch), so a third party
    ///         cannot front-run the initialization and permanently choose the opening price.
    /// @custom:economic-defense Binding initialization to the owner closes the FA-01 race without
    ///         adding an oracle: the reviewed price is still supplied by the owner, and the
    ///         post-initialization TWAP remains the only manipulation-resistant source.
    function beforeInitialize(address sender, PoolKey calldata key, uint160 sqrtPriceX96)
        external
        onlyPoolManagerCallback
        returns (bytes4)
    {
        /*
         * Restrict pool initialization to the hook owner on an authorized dynamic-fee key so a
         * third party cannot front-run the opening `sqrtPriceX96` or seed TWAP at a skewed tick.
         */
        if (sender != owner) revert Unauthorized();
        PoolId poolId = key.toId();
        if (!poolConfigs[poolId].authorized) revert PoolNotAuthorized();
        if (!LPFeeLibrary.isDynamicFee(key.fee)) revert DynamicFeeRequired();
        if (address(key.hooks) != address(this)) revert InvalidPoolKey();

        /*
         * Convert the opening Q64.96 price externally and seed the 30-minute TWAP window from
         * the actual initialization tick rather than the curator's target tick.
         */
        int24 initialTick = decayMathHelper.initialTick(sqrtPriceX96);
        TwapOracle.seed(_twapStates[poolId], initialTick, uint48(block.timestamp));

        return IHooks.beforeInitialize.selector;
    }

    /// @inheritdoc IHooks
    /// @dev Not part of the 0x2AC4 mask; kept explicit to satisfy the interface.
    function afterInitialize(address, PoolKey calldata, uint160, int24)
        external
        view
        onlyPoolManagerCallback
        returns (bytes4)
    {
        revert NotImplemented();
    }

    /// @inheritdoc IHooks
    /// @custom:security-invariant Every add/top-up writes `depositBlock[positionId] = block.number`,
    ///         where `positionId` hashes the callback `sender`, pool id, tick range and salt.
    /// @custom:gas-asymmetry The lock costs one cold SSTORE on add and one SLOAD on remove. It is
    ///         independent of gas price, so it remains effective on sub-cent L2s.
    function beforeAddLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        bytes calldata
    ) external onlyPoolManagerCallback returns (bytes4) {
        /*
         * Require an authorized pool, and return early on zero-delta calls (such as fee collection)
         * so non-capital operations never refresh the anti-JIT withdrawal timer.
         */
        PoolId poolId = key.toId();
        PoolConfig storage cfg = poolConfigs[poolId];
        if (!cfg.authorized) revert PoolNotAuthorized();
        if (params.liquidityDelta <= 0) return IHooks.beforeAddLiquidity.selector;

        /*
         * Hash the callback sender, pool ID, tick range, and salt into the canonical position key
         * and stamp the current block so fresh top-ups also wait out the full lock.
         */
        bytes32 positionId_ = AntiJITLib.positionId(sender, poolId, params.tickLower, params.tickUpper, params.salt);
        AntiJITLib.recordDeposit(positionDepositBlock, positionId_, uint48(block.number));
        emit PositionLocked(positionId_, sender, uint48(block.number), cfg.lockBlocks);
        return IHooks.beforeAddLiquidity.selector;
    }

    /// @inheritdoc IHooks
    /// @dev Not part of the 0x2AC4 mask; kept explicit to satisfy the interface.
    function afterAddLiquidity(
        address,
        PoolKey calldata,
        ModifyLiquidityParams calldata,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) external view onlyPoolManagerCallback returns (bytes4, BalanceDelta) {
        revert NotImplemented();
    }

    /// @inheritdoc IHooks
    /// @dev Not part of the 0x2AC4 mask; kept explicit to satisfy the interface.
    function afterRemoveLiquidity(
        address,
        PoolKey calldata,
        ModifyLiquidityParams calldata,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) external view onlyPoolManagerCallback returns (bytes4, BalanceDelta) {
        revert NotImplemented();
    }

    /// @inheritdoc IHooks
    /// @custom:economic-defense A same-block add/remove reverts with `AntiJIT_HardRevertSameBlock`.
    ///         Flash-loan JIT liquidity must be repaid in the same block, so atomic extraction is
    ///         mathematically impossible rather than merely unprofitable.
    /// @custom:gas-asymmetry The hard revert is the architectural guard that replaces gas friction
    ///         on L2s. No priority-fee payment can bypass it.
    function beforeRemoveLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        bytes calldata
    ) external view onlyPoolManagerCallback returns (bytes4) {
        /*
         * Verify pool authorization and enforce the per-pool block lock only when `liquidityDelta`
         * is negative, letting fee-only `decreaseLiquidity(0)` calls succeed inside the lock.
         */
        PoolId poolId = key.toId();
        PoolConfig storage cfg = poolConfigs[poolId];
        if (!cfg.authorized) revert PoolNotAuthorized();

        if (params.liquidityDelta < 0) {
            bytes32 positionId_ = AntiJITLib.positionId(sender, poolId, params.tickLower, params.tickUpper, params.salt);
            AntiJITLib.enforceLock(positionDepositBlock, positionId_, block.number, cfg.lockBlocks);
        }
        return IHooks.beforeRemoveLiquidity.selector;
    }

    /// @inheritdoc IHooks
    /// @notice Computes the continuous-integral surcharge and the curation quest flag.
    /// @dev The transient `rewardEligible` flag is a **reward/cash** decision only. Tax settlement,
    ///      block-volume advancement and Tier 2/3 base-leg metering are decided in `afterSwap` from
    ///      the actual executed delta, so a failed depth gate cannot create a tax-free swap.
    /// @custom:security-invariant A swap is taxed when it is authorized and pricing is not
    ///         `TIER_DISQUALIFIED`; reward depth is a separate flag carried in transient storage.
    /// @custom:economic-defense The first notional in each block pays the maximum surcharge; later
    ///         notional pays the exact integral of the decaying curve. Splitting a trade cannot
    ///         reduce the total: `Fee(a,c) <= Fee(a,b) + Fee(b,c)`.
    /// @custom:gas-asymmetry On L1 the surcharge is dominant and gas is a secondary barrier. On L2
    ///         the surcharge still applies because it is a function of sequencing position and volume,
    ///         not gas price or priority fee.
    function beforeSwap(address, PoolKey calldata key, SwapParams calldata params, bytes calldata)
        external
        onlyPoolManagerCallback
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        /*
         * Enforce pool authorization and dynamic-fee mode, then reset the intra-block decay
         * accumulator whenever execution enters a new block number.
         */
        PoolId poolId = key.toId();
        PoolConfig storage cfg = poolConfigs[poolId];
        if (!cfg.authorized) revert PoolNotAuthorized();
        if (!LPFeeLibrary.isDynamicFee(key.fee)) revert DynamicFeeRequired();

        PoolDecayState storage decay = poolDecayState[poolId];
        if (decay.lastBlockNumber != uint64(block.number)) {
            decay.lastBlockNumber = uint64(block.number);
            decay.blockVolume = 0;
            decay.lastTimestamp = uint64(block.timestamp);
        }

        /*
         * Snapshot pre-swap `sqrtPriceX96` into transient storage so `afterSwap` values both the
         * executed tax notional and cash refund basis without post-swap price manipulation.
         */
        (uint160 sqrtPriceX96, int24 spotTick,,) = poolManager.getSlot0(poolId);
        _tstore(_swapPriceSlot(poolId), uint256(sqrtPriceX96));

        /*
         * Evaluate quest alignment against the 30-minute TWAP and compute the Tier 1 USDC-depth
         * reward gate independently of surcharge collection, then pack into EIP-1153 storage.
         */
        bool quest = _questFor(poolId, params.zeroForOne, cfg.targetTick, spotTick);
        bool rewardEligible = cfg.pricingTier != LootJarConstants.TIER_DISQUALIFIED;
        if (rewardEligible && cfg.pricingTier == LootJarConstants.TIER_DIRECT_USD) {
            rewardEligible = _usdcDepth(key, sqrtPriceX96) >= LootJarConstants.MIN_POOL_USD_DEPTH;
        }

        uint256 packed =
            uint256(decay.blockVolume) | (uint256(quest ? 1 : 0) << 128) | (uint256(rewardEligible ? 1 : 0) << 129);
        _tstore(_swapDataSlot(poolId), packed);

        return
            (
                IHooks.beforeSwap.selector,
                BeforeSwapDeltaLibrary.ZERO_DELTA,
                BASE_LP_FEE | LPFeeLibrary.OVERRIDE_FEE_FLAG
            );
    }

    /// @inheritdoc IHooks
    /// @notice Settles the surcharge directly to TokenJar and commits eligible consumer rewards.
    /// @custom:security-invariant The surcharge is taken with `poolManager.take()` inside the
    ///         existing unlock. No nested `unlock()` is ever attempted, so `AlreadyUnlocked()` cannot
    ///         brick swaps. The positive return delta is the native hook balance delta. Tax is
    ///         settled before the reward branch, so a shallow pool or quote-specified Tier 2/3 swap
    ///         cannot skip it (F-02/F-03).
    /// @custom:economic-defense Gacha cash payouts are strictly capped by the surcharge actually
    ///         collected on this swap and by the unallocated vault. A zero-surcharge swap pays zero.
    /// @custom:gas-asymmetry The commit-claim path for all senders blocks same-transaction
    ///         revert grinding even when L2 gas is negligible.
    function afterSwap(
        address sender,
        PoolKey calldata key,
        SwapParams calldata params,
        BalanceDelta delta,
        bytes calldata hookData
    ) external onlyPoolManagerCallback nonReentrant returns (bytes4, int128) {
        /*
         * Settle the fee and potential reward using the actual pool delta while the PoolManager
         * unlock is active. The oracle is updated only afterward so the just-executed spot cannot
         * define its own prior quest signal.
         */
        int128 hookDelta = _afterSwap(sender, key, params, delta, hookData);
        _updateTwap(key.toId());
        return (IHooks.afterSwap.selector, hookDelta);
    }

    /// @dev Records the post-swap tick for the 30-minute TWAP. Called for every authorized swap,
    ///      including disqualified-pricing pools, so a pool can later be promoted to a Tier 2/3
    ///      route with a warm oracle.
    function _updateTwap(PoolId poolId) private {
        /*
         * Read the post-swap tick and advance the pool's TWAP accumulator on every authorized swap,
         * including Tier 0 pools, so a pool starts building oracle history prior to Tier 2/3 promotion.
         */
        (, int24 postTick,,) = poolManager.getSlot0(poolId);
        TwapOracle.write(_twapStates[poolId], postTick, uint48(block.timestamp));
    }

    /// @dev Returns true when the swap direction moves the 30-minute TWAP toward the target.
    ///      Quests are strictly disabled until the pool has accumulated a full 30-minute TWAP window.
    function _questFor(PoolId poolId, bool zeroForOne, int24 target, int24 spotTick) private view returns (bool) {
        /*
         * Require a full 30-minute elapsed TWAP window before activating quest boosts, then check
         * whether `zeroForOne` pushes the average tick toward the curator's `target`.
         */
        if (!TwapOracle.hasFullWindow(_twapStates[poolId], uint48(block.timestamp), TWAP_PERIOD)) {
            return false;
        }
        int24 averageTick = TwapOracle.consult(_twapStates[poolId], uint48(block.timestamp), TWAP_PERIOD, spotTick);
        return zeroForOne ? averageTick > target : averageTick < target;
    }

    /// @dev Isolates post-swap logic to keep the callback stack shallow under the non-viaIR profile.
    function _afterSwap(
        address sender,
        PoolKey calldata key,
        SwapParams calldata params,
        BalanceDelta delta,
        bytes calldata hookData
    ) private returns (int128 hookDelta) {
        /*
         * Load the transient `beforeSwap` snapshot (`startVolume`, quest, rewardEligible) and
         * settle the executed-volume surcharge before running any reward-eligibility branches.
         */
        PoolId poolId = key.toId();
        PoolConfig storage cfg = poolConfigs[poolId];
        if (!cfg.authorized) revert PoolNotAuthorized();

        SwapTransientData memory data = _readSwapData(poolId);

        uint160 preSqrtPriceX96 = uint160(_tload(_swapPriceSlot(poolId)));
        SwapOutcome memory out = _settleAndAdvance(
            key, poolId, params, delta, cfg, data.startVolume, preSqrtPriceX96, data.rewardEligible
        );

        /*
         * Trigger gacha commitment only once the liquidity-gated `rewardNotional` clears
         * `minQualifyingSwap`; zero-surcharge eligible trades still accrue XP, streak, and pity.
         */
        if (out.rewardNotional >= cfg.minQualifyingSwap) {
            _processLoot(sender, poolId, out.rewardNotional, out.surchargeUsdc, data.quest, delta, hookData);
        }

        // _settleSurcharge guarantees collected <= type(int128).max.
        // forge-lint: disable-next-line(unsafe-typecast)
        return out.collected == 0 ? int128(0) : int128(uint128(out.collected));
    }

    /// @dev Advances the executed-volume curve, then settles the surcharge if the interval is taxed.
    ///      Tax basis and volume advancement live in their own frame so the non-viaIR build does
    ///      not exceed the stack limit; reward gating remains separate in `_settleAndAdvance`.
    /// @custom:security-invariant Every authorized non-disqualified swap that has an executable
    ///         price advances `blockVolume` and settles the surcharge, even when the reward depth
    ///         gate fails (F-02) or the quote token was specified on a Tier 2/3 pool (F-03).
    /// @custom:economic-defense Depth and price-impact checks zero only the reward/cash basis. They
    ///         can no longer reset the decay curve or create a tax-free swap path.
    function _settleAndAdvance(
        PoolKey calldata key,
        PoolId poolId,
        SwapParams calldata params,
        BalanceDelta delta,
        PoolConfig storage cfg,
        uint128 startVolume,
        uint160 preSqrtPriceX96,
        bool rewardEligible
    ) private returns (SwapOutcome memory out) {
        /*
         * The executed notional advances the decay curve even when the average surcharge reaches
         * zero. Reward eligibility survives that zero-pip interval, while cash value still depends
         * on actual collection.
         */
        // Advance block volume and compute the integral surcharge rate from the executed delta.
        VolumeBasis memory basis = _advanceVolume(
            key, poolId, params, delta, cfg, startVolume, preSqrtPriceX96, rewardEligible
        );
        if (basis.taxNotional == 0) return out;

        // Preserve reward eligibility even if the decaying surcharge rate has reached 0 pips.
        out.rewardNotional = basis.rewardNotional;
        if (basis.pips == 0) return out;

        SettleFrame memory frame = SettleFrame({
            poolId: poolId,
            taxNotional: basis.taxNotional,
            pips: basis.pips,
            preSqrtPriceX96: preSqrtPriceX96,
            rewardNotional: basis.rewardNotional
        });
        (out.collected, out.surchargeUsdc) = _settleFrame(key, params, delta, frame);
    }

    /// @dev Final cash/impact gate and surcharge settlement in one memory frame.
    function _settleFrame(
        PoolKey calldata key,
        SwapParams calldata params,
        BalanceDelta delta,
        SettleFrame memory frame
    ) private returns (uint256 collected, uint256 surchargeUsdc) {
        /*
         * Cash eligibility combines the already-computed reward basis with the pre-to-post price
         * impact check. Tax settlement remains active when either cash condition fails.
         */
        SettleData memory settle = SettleData({
            pips: frame.pips,
            notional: frame.taxNotional,
            preSqrtPriceX96: frame.preSqrtPriceX96,
            cashEligible: frame.rewardNotional != 0
                && SwapTaxLib.impactOk(frame.preSqrtPriceX96, _postSqrtPrice(frame.poolId))
        });
        return _settleSurcharge(key, frame.poolId, params, delta, settle);
    }

    /// @dev Computes the executed tax notional and advances the per-block decay accumulator.
    ///      Splitting this frame keeps the settlement frame below the non-viaIR stack limit.
    function _advanceVolume(
        PoolKey calldata key,
        PoolId poolId,
        SwapParams calldata params,
        BalanceDelta delta,
        PoolConfig storage cfg,
        uint128 startVolume,
        uint160 preSqrtPriceX96,
        bool rewardEligible
    ) private returns (VolumeBasis memory basis) {
        /*
         * Select the minimal direct context for Tier 1 (avoiding WETH/USDC SLOADs) or the full
         * context for Tier 2/3, then meter the executed delta independently of reward depth gates.
         */
        PricingLib.PricingContext memory ctx =
            cfg.pricingTier == LootJarConstants.TIER_DIRECT_USD ? _pricingContextDirect() : _pricingContext();
        SwapTaxLib.Route memory route = _route(cfg, poolId);
        uint256 notional = SwapTaxLib.taxNotionalUsdc(ctx, key, params, delta, route, preSqrtPriceX96);
        if (notional == 0) return basis;

        /*
         * Saturate both `taxNotional` and `blockVolume` at `uint128.max`, integrate the continuous
         * decay rate over `[startVolume, v2_]`, persist `blockVolume`, and derive reward notional.
         */
        // forge-lint: disable-next-line(unsafe-typecast)
        basis.taxNotional = notional > type(uint128).max ? type(uint128).max : uint128(notional);
        uint256 v2 = uint256(startVolume) + uint256(basis.taxNotional);
        if (v2 > type(uint128).max) v2 = type(uint128).max;
        // v2 is explicitly capped to the uint128 maximum above.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint128 v2_ = uint128(v2);
        basis.pips = decayMathHelper.averagePips(startVolume, v2_, V0_DECAY);
        poolDecayState[poolId].blockVolume = v2_;
        basis.rewardNotional = SwapTaxLib.rewardNotional(ctx, poolId, route, basis.taxNotional, rewardEligible);
    }

    /// @dev Packs the immutable pricing route into one memory pointer for the stack-limited hook.
    function _route(PoolConfig storage cfg, PoolId poolId) private view returns (SwapTaxLib.Route memory route) {
        /*
         * Materialize the stored route once for the tax library. A direct or disqualified pool
         * carries no external base token, while anchor tiers use the owner-bound token.
         */
        route = SwapTaxLib.Route({
            pricingTier: cfg.pricingTier,
            baseTokenIndex: cfg.baseTokenIndex,
            benchmarkPoolId: cfg.benchmarkPoolId,
            baseToken: cfg.pricingTier >= LootJarConstants.TIER_ANCHOR_USD
                ? poolBaseToken[poolId]
                : Currency.wrap(address(0))
        });
    }

    /// @dev Reads the post-swap price in its own frame to keep the settlement frame shallow.
    function _postSqrtPrice(PoolId poolId) private view returns (uint160 sqrtPriceX96) {
        (sqrtPriceX96,,,) = poolManager.getSlot0(poolId);
    }

    /// @dev Takes the surcharge directly from the PoolManager to TokenJar and values it in USDC.
    ///      The balance check prevents a partial `take` from draining shared PoolManager reserves.
    ///      Tax is always taken on the actual unspecified delta. The cash basis is the value of the
    ///      exact collected token at the pre-swap price (Tier 1) or through its configured benchmark
    ///      route (Tier 2/3); `cashEligible` is false when the reward route is not liquid, so a
    ///      shallow benchmark can be taxed without creating a cash entitlement.
    /// @custom:economic-defense Only the actual taxed amount is recorded; pool admission, tax and
    ///         reward eligibility retain their separate existing controls.
    /// @custom:gas-asymmetry Recording requires bounded extra work per taxed USDC-pair swap on L1
    ///         and L2; it does not rely on transaction fees as an anti-JIT defense.
    function _settleSurcharge(
        PoolKey calldata key,
        PoolId poolId,
        SwapParams calldata params,
        BalanceDelta delta,
        SettleData memory settle
    ) private returns (uint256 collected, uint256 surchargeUsdc) {
        /*
         * Compute the surcharge in the swap's unspecified currency (`int128` hook return delta
         * always settles the unspecified token) and bound it to the positive `int128` domain.
         */
        bool unspecifiedIsCurrency0 = (params.amountSpecified < 0) != params.zeroForOne;
        Currency unspecified = unspecifiedIsCurrency0 ? key.currency0 : key.currency1;
        int128 unspecifiedDelta = unspecifiedIsCurrency0 ? delta.amount0() : delta.amount1();
        uint256 magnitude = _absInt128(unspecifiedDelta);

        uint256 requested = FullMath.mulDivRoundingUp(magnitude, settle.pips, 1e6);
        if (requested > uint256(uint128(type(int128).max))) revert SurchargeTooLarge();
        if (requested == 0) return (0, 0);

        /*
         * Guard against draining shared PoolManager reserves on nonstandard settlement flows by
         * skipping the `take` (emitting `SurchargeSkipped`) if PoolManager holds less than `requested`.
         */
        if (unspecified.balanceOf(address(poolManager)) < requested) {
            emit SurchargeSkipped(poolId, Currency.unwrap(unspecified), requested);
            return (0, 0);
        }

        /*
         * Pull the surcharge directly into TokenJar inside the active unlock, log USDC-paired pool
         * contributions in `SurchargeAccounting`, and compute the gated USDC cash basis.
         */
        poolManager.take(unspecified, address(tokenJar), requested);
        collected = requested;
        if (key.currency0 == usdc || key.currency1 == usdc) {
            surchargeAccounting.record(PoolId.unwrap(poolId), Currency.unwrap(unspecified), collected);
        }
        surchargeUsdc = _valueSurcharge(key, poolId, unspecified, collected, settle);

        emit SurchargeTaken(
            poolId, Currency.unwrap(unspecified), collected, settle.pips, settle.notional, surchargeUsdc
        );
    }

    /// @dev Isolates the valuation branch so the `take` frame stays stack-light. A false
    ///      `cashEligible` zeroes only the reward basis; the tax has already been taken.
    function _valueSurcharge(
        PoolKey calldata key,
        PoolId poolId,
        Currency unspecified,
        uint256 collected,
        SettleData memory settle
    ) private view returns (uint256) {
        /*
         * Value only the token actually collected, and only when reward and impact gates permit
         * cash. The pre-swap price prevents a trade from pricing its own surcharge at its moved
         * spot.
         */
        if (!settle.cashEligible) return 0;
        PoolConfig storage cfg = poolConfigs[poolId];
        /*
         * Route direct-USDC pools to the single-hop spot valuator to avoid benchmark SLOADs;
         * delegate Tier 2/3 pools to the configured anchor path.
         */
        if (cfg.pricingTier == LootJarConstants.TIER_DIRECT_USD) {
            return PricingLib.valueInUsdcAtPrice(key, unspecified, collected, usdc, settle.preSqrtPriceX96);
        }
        return _valueAnchoredSurcharge(key, poolId, unspecified, collected, settle);
    }

    /// @dev Tier 2/3 valuation frame; loads the benchmark context once.
    function _valueAnchoredSurcharge(
        PoolKey calldata key,
        PoolId poolId,
        Currency unspecified,
        uint256 collected,
        SettleData memory settle
    ) private view returns (uint256) {
        /*
         * Use the configured benchmark path for the collected token rather than the target pool
         * spot. Unsupported or illiquid routes must not manufacture a USDC cash basis.
         */
        PoolConfig storage cfg = poolConfigs[poolId];
        return PricingLib.valueCollectedInUsdc(
            _pricingContext(),
            key,
            unspecified,
            collected,
            cfg.pricingTier,
            poolBaseToken[poolId],
            cfg.baseTokenIndex,
            cfg.benchmarkPoolId,
            settle.preSqrtPriceX96
        );
    }

    /// @inheritdoc IHooks
    /// @dev Not part of the 0x2AC4 mask; kept explicit to satisfy the interface.
    function beforeDonate(address, PoolKey calldata, uint256, uint256, bytes calldata)
        external
        view
        onlyPoolManagerCallback
        returns (bytes4)
    {
        revert NotImplemented();
    }

    /// @inheritdoc IHooks
    /// @dev Not part of the 0x2AC4 mask; kept explicit to satisfy the interface.
    function afterDonate(address, PoolKey calldata, uint256, uint256, bytes calldata)
        external
        view
        onlyPoolManagerCallback
        returns (bytes4)
    {
        revert NotImplemented();
    }

    // --------------------------------------------------------------------------------------
    // Vault & TJAR accounting
    // --------------------------------------------------------------------------------------

    /// @inheritdoc ILootJarHook
    /// @notice Permissionlessly accounts newly arrived USDC and applies the 70/30 split.
    /// @dev Cumulative accounting is based on actual outflows. Claiming or donating reduces the
    ///      balance and increases the corresponding outflow counter by the same amount, so a second
    ///      `syncUsdc()` cannot double-count already-accounted funds.
    /// @custom:solvency-proof `lootVaultUsdc + curatedLpReserveUsdc + reservedForClaims` is invariant
    ///         equal to `totalUsdcReceived - totalUsdcPaidOut - totalUsdcDonated`.
    function syncUsdc() external nonReentrant {
        /*
         * Cumulative receipts add current balance to amounts already paid or donated. This
         * reconstructs total inflow after outflows and prevents repeated sync calls from crediting
         * the same USDC twice.
         */
        uint256 currentBalance = usdc.balanceOf(address(this));
        uint256 cumulativeReceived = currentBalance + totalUsdcPaidOut + totalUsdcDonated;
        if (cumulativeReceived <= totalUsdcReceived) return;

        uint256 incoming = cumulativeReceived - totalUsdcReceived;
        totalUsdcReceived = cumulativeReceived;

        (uint256 toLootVault, uint256 toLpReserve) = LootVaultLib.split(incoming);
        lootVaultUsdc += toLootVault;
        curatedLpReserveUsdc += toLpReserve;

        emit UsdcSynced(incoming, toLootVault, toLpReserve, cumulativeReceived);
    }

    /// @inheritdoc ILootJarHook
    function claimUsdc() external nonReentrant {
        _claim(msg.sender);
    }

    /// @inheritdoc ILootJarHook
    function claimRewards() external nonReentrant {
        _claim(msg.sender);
    }

    /// @inheritdoc ILootJarHook
    /// @notice Donates accrued LP-reserve USDC to active in-range LPs.
    /// @dev This is an external owner action, not a hook callback, so opening an unlock session is
    ///      safe. The callback is hash-bound to the exact encoded data and clears the pending hash
    ///      before touching the PoolManager.
    function donateLpReserve(PoolKey calldata key, uint256 amount) external onlyOwner nonReentrant {
        _donateLpReserve(key, amount);
    }

    /// @notice Donates a release budget while consuming selected pool contributions atomically.
    /// @param key Authorized USDC-paired pool receiving the donation.
    /// @param amount Amount of USDC to donate.
    /// @param saleId Release whose recorded LP budget is used.
    /// @param tokens Pool currencies whose contributions are consumed for this allocation.
    /// @custom:economic-defense The owner chooses allocation timing and amount; native donation
    ///         rewards in-range liquidity, subject to the pool's existing anti-JIT lock.
    /// @custom:gas-asymmetry Budget and one-use checks hold independently of gas costs; capital-backed
    ///         liquidity can still participate on L1 or L2 if it satisfies the configured lock.
    function donateTrackedLpReserve(PoolKey calldata key, uint256 amount, uint256 saleId, address[] calldata tokens)
        external onlyOwner nonReentrant
    {
        /*
         * Consume the selected release records before donating so the allocation cannot be reused.
         * Both operations share one transaction; a failed pool donation reverts the record
         * consumption.
         */
        surchargeAccounting.consume(saleId, PoolId.unwrap(key.toId()), tokens, amount);
        _donateLpReserve(key, amount);
    }

    /// @dev Donates `amount` of USDC from `curatedLpReserveUsdc` to in-range LPs via `PoolManager.unlock`.
    ///      Ensures the donation never encroaches on USDC earmarked for active TokenJar sale budgets.
    function _donateLpReserve(PoolKey calldata key, uint256 amount) private {
        /*
         * Verify no callback is pending, reserve funds exclude outstanding TokenJar release
         * budgets, and the target pool is an authorized USDC-paired pool attached to this hook.
         */
        if (_pendingDonationHash != bytes32(0)) revert Reentrancy();
        if (amount == 0) revert ZeroNotional();
        uint256 heldForSales = surchargeAccounting.outstandingBudget();
        if (heldForSales > curatedLpReserveUsdc || amount > curatedLpReserveUsdc - heldForSales) {
            revert TreasuryInsolvent();
        }
        if (address(key.hooks) != address(this)) revert InvalidPoolKey();
        if (!poolConfigs[key.toId()].authorized) revert PoolNotAuthorized();
        if (
            Currency.unwrap(key.currency0) != Currency.unwrap(usdc)
                && Currency.unwrap(key.currency1) != Currency.unwrap(usdc)
        ) revert InvalidPoolKey();

        /*
         * Debit reserve and record outflow before opening the PoolManager unlock, binding
         * `unlockCallback` via `_pendingDonationHash` and confirming the hash was consumed.
         */
        curatedLpReserveUsdc -= amount;
        totalUsdcDonated += amount;

        bytes memory data = abi.encode(key, amount);
        _pendingDonationHash = keccak256(data);
        poolManager.unlock(data);
        if (_pendingDonationHash != bytes32(0)) revert DonationFailed();

        emit LpReserveDonated(key.toId(), amount);
    }

    /// @inheritdoc IUnlockCallback
    /// @dev Accepted RT-G3 defense in depth: this callback has no separate reentrancy modifier.
    ///      The outer donation entrypoint holds the reentrancy guard, and only PoolManager may
    ///      call back with the exact pending donation payload hash.
    function unlockCallback(bytes calldata data) external onlyPoolManagerCallback returns (bytes memory) {
        /*
         * Authenticate the exact encoded donation payload against `_pendingDonationHash` and clear
         * the hash immediately so the callback cannot be re-entered or replayed.
         */
        bytes32 expected = _pendingDonationHash;
        if (expected == bytes32(0) || keccak256(data) != expected) revert Unauthorized();
        _pendingDonationHash = bytes32(0);

        /*
         * Decode the target pool and USDC amount, verify USDC membership, then donate exclusively
         * on the USDC side and settle the exact PoolManager delta.
         */
        (PoolKey memory key, uint256 amount) = abi.decode(data, (PoolKey, uint256));
        if (
            Currency.unwrap(key.currency0) != Currency.unwrap(usdc)
                && Currency.unwrap(key.currency1) != Currency.unwrap(usdc)
        ) revert InvalidPoolKey();

        bool usdcIsCurrency0 = key.currency0 == usdc;
        uint256 amount0 = usdcIsCurrency0 ? amount : 0;
        uint256 amount1 = usdcIsCurrency0 ? 0 : amount;

        poolManager.donate(key, amount0, amount1, "");
        poolManager.sync(usdc);
        usdc.transfer(address(poolManager), amount);
        uint256 paid = poolManager.settle();
        if (paid != amount) revert SettlementMismatch();

        return "";
    }

    /// @dev Transfers all accrued `claimableUsdc` for `user` and updates treasury accounting
    ///      before the external ERC20 transfer (checks-effects-interactions).
    function _claim(address user) private {
        /*
         * Zero the claim and decrement reserved funds before the external token transfer.
         * Cumulative paid-out accounting keeps future sync operations from counting this
         * withdrawal as new inflow.
         */
        uint256 amount = claimableUsdc[user];
        if (amount == 0) revert NothingToClaim();
        if (amount > reservedForClaims) revert TreasuryInsolvent();
        if (usdc.balanceOf(address(this)) < amount) revert TreasuryInsolvent();

        claimableUsdc[user] = 0;
        reservedForClaims -= amount;
        totalUsdcPaidOut += amount;
        usdc.transfer(user, amount);

        emit RewardsClaimed(user, amount);
    }

    // --------------------------------------------------------------------------------------
    // Commit-claim
    // --------------------------------------------------------------------------------------

    /// @inheritdoc ILootJarHook
    /// @notice Resolve a previously committed roll in a later block.
    /// @dev All eligible swaps commit in block N. Because smart contracts could otherwise revert losing
    ///      rolls to undo their trade, committing in
    ///      block N finalizes the swap and fee first. Calling `claimRoll()` resolves the roll using `blockhash(N)`.
    ///      This call is 100% permissionless: users, frontends, or automated keepers may call it, and rewards
    ///      are always credited directly to `commitment.user`.
    /// @custom:gas-asymmetry All senders commit in block N and resolve in
    ///         [N+1, N+256]. The roll is derived from the **fixed** blockhash(N), not from claim-block
    ///         entropy. A contract wrapper therefore cannot wait for a favorable `prevrandao` or
    ///         timestamp and cherry-pick a winning claim. The 256-block window guarantees the hash is
    ///         still available. The fixed hash does not eliminate block-producer influence or
    ///         selective non-claiming; permissionless claiming helps with the latter.
    /// @dev Accepted RT-G1: settlement is permissionless and can occur out of commitment order;
    ///      an older high-tier claim can reset pity accumulated by a newer claim. The saved streak
    ///      fixes the roll context but does not impose chronological pity settlement.
    ///      Accepted expiry/entropy limits: after 256 blocks the commitment cannot be resolved,
    ///      and the committing block producer can influence the hash used for the roll.
    function claimRoll(uint256 commitmentId) external nonReentrant {
        /*
         * Verify the commitment exists, has not yet been settled, and falls strictly inside the
         * `[commitBlock + 1, commitBlock + 256]` EVM `blockhash` window, then mark claimed first.
         */
        RollCommitment storage commitment = rollCommitments[commitmentId];
        if (commitment.user == address(0) || commitment.claimed) revert InvalidCommitment();
        if (block.number <= commitment.commitBlock) revert ClaimTooSoon();
        if (block.number > uint256(commitment.commitBlock) + 256) revert CommitmentExpired();

        commitment.claimed = true;

        /*
         * Hash the fixed `blockhash(commitBlock)` with the user, commitment ID, user nonce, and
         * pool ID so waiting for a favorable claim block cannot alter the roll outcome.
         */
        uint16 roll = GachaEngine.roll(
            uint256(
                keccak256(
                    abi.encodePacked(
                        blockhash(uint256(commitment.commitBlock)),
                        commitment.user,
                        commitmentId,
                        commitment.nonce,
                        PoolId.unwrap(commitment.poolId)
                    )
                )
            )
        );

        /*
         * Rehydrate the committed streak and threshold snapshot into memory, delete auxiliary
         * streak storage, and settle the tier transition and vault-capped USDC credit.
         */
        UserStreak storage streak = userStreaks[commitment.user];
        LootContext memory ctx = LootContext({
            user: commitment.user,
            poolId: commitment.poolId,
            notional: commitment.notionalUsdc,
            surchargeUsdc: commitment.surchargeUsdc,
            quest: commitment.questActive,
            threshold: commitment.epicThreshold,
            rewardStreak: _commitmentStreak[commitmentId]
        });
        delete _commitmentStreak[commitmentId];
        (uint8 tier, uint256 paid) = _settleRoll(ctx, roll, streak);

        emit GachaClaimed(commitmentId, commitment.user, roll, tier, paid);
    }

    // --------------------------------------------------------------------------------------
    // Consumer engine internals
    // --------------------------------------------------------------------------------------

    /// @notice Attributes a swap to a user and commits its roll.
    /// @dev All eligible swaps use the same two-step claim flow. A beneficiary must be the
    ///      transaction origin or the pool caller; only `user == tx.origin` may reset a streak
    ///      or receive the authenticated LP bonus.
    /// @custom:economic-defense Cash payouts are bounded by `surchargeUsdc` and the vault.
    ///         Outcomes become public after commitment; permissionless claims reduce selective
    ///         non-claiming, but do not guarantee that someone claims before expiry.
    /// @custom:gas-asymmetry All callers commit, preventing atomic revert grinding on both L1
    ///         and low-gas chains, including those supporting EIP-7702 delegated accounts.
    function _processLoot(
        address sender,
        PoolId poolId,
        uint128 notional,
        uint256 surchargeUsdc,
        bool quest,
        BalanceDelta,
        bytes calldata hookData
    ) private {
        /*
         * Resolve the beneficiary without reverting malformed `hookData` (since tax is settled),
         * and authenticate via `tx.origin` so third-party calls cannot wipe streaks or claim LP boost.
         */
        (address user, bool explicitUser) = _attributedUser(sender, hookData);
        if (user == address(0)) return;
        bool authenticated = explicitUser ? (user == tx.origin) : (sender == tx.origin);

        UserStreak storage streak = userStreaks[user];
        UserMeta storage meta = userMetas[user];

        _updateStreak(streak, authenticated);
        unchecked {
            meta.accumulatedXP += 1;
        }

        /*
         * Zero expired streak/pity for this roll when an unauthenticated caller skipped reset,
         * and add authenticated custody LP bonus points up to `PITY_CAP` in a gas-bounded try/catch.
         */
        bool expired = streak.lastActiveTimestamp != 0
            && block.timestamp / 86400 > uint256(streak.lastActiveTimestamp) / 86400 + 1;
        uint32 rewardStreak = expired ? 0 : streak.currentStreak;
        uint16 effectivePity = expired ? 0 : streak.pityPoints;
        if (authenticated && effectivePity < PITY_CAP && pityCustody != address(0)) {
            try ILpBonusCustody(pityCustody).bonusOf{gas: 50_000}(PoolId.unwrap(poolId), user) returns (uint256 wad) {
                uint256 points = wad / 1e18;
                uint256 remaining = uint256(PITY_CAP - effectivePity);
                effectivePity = points >= remaining ? PITY_CAP : effectivePity + uint16(points);
            } catch {}
        }

        /*
         * Snapshot the effective Epic threshold and commit the roll to block N so it resolves
         * deterministically from `blockhash(N)` in `[N+1, N+256]`.
         */
        LootContext memory ctx = LootContext({
            user: user,
            poolId: poolId,
            notional: notional,
            surchargeUsdc: surchargeUsdc,
            quest: quest,
            threshold: decayMathHelper.effectiveEpicThreshold(effectivePity, rewardStreak, quest),
            rewardStreak: rewardStreak
        });
        _incrementRolls(streak);

        _commitRoll(ctx);
    }

    /// @dev Commit path for smart-contract senders. The roll uses the fixed commit-block hash and is
    ///      claimable in [N+1, N+256], so waiting for favorable entropy cannot change the outcome.
    function _commitRoll(LootContext memory ctx) private {
        /*
         * Allocate a sequential commitment ID and snapshot threshold, surcharge basis, block
         * number, and streak before bumping the user's nonce so later swaps cannot alter odds.
         */
        UserMeta storage meta = userMetas[ctx.user];
        uint256 commitmentId = nextCommitmentId;
        unchecked {
            nextCommitmentId = commitmentId + 1;
        }

        rollCommitments[commitmentId] = RollCommitment({
            user: ctx.user,
            surchargeUsdc: uint96(ctx.surchargeUsdc > type(uint96).max ? type(uint96).max : ctx.surchargeUsdc),
            commitBlock: uint48(block.number),
            epicThreshold: ctx.threshold,
            nonce: meta.nonce,
            claimed: false,
            questActive: ctx.quest,
            notionalUsdc: ctx.notional,
            poolId: ctx.poolId
        });
        _commitmentStreak[commitmentId] = ctx.rewardStreak;
        unchecked {
            meta.nonce += 1;
        }

        emit GachaCommitted(commitmentId, ctx.user, ctx.poolId, ctx.threshold, ctx.surchargeUsdc);
    }

    /// @dev Applies the tier's state transition and credits the capped payout.
    function _settleRoll(LootContext memory ctx, uint16 roll, UserStreak storage streak)
        private
        returns (uint8 tier, uint256 paid)
    {
        /*
         * Map the roll against the snapshotted Epic threshold: Common accrues pity without cash,
         * Rare refunds 50% of surcharge, and Epic/Legendary compute bounded payouts and reset pity.
         */
        tier = GachaEngine.resolveTier(roll, ctx.threshold);
        uint256 payout;

        if (tier == LootJarConstants.TIER_COMMON) {
            _addPity(streak, ctx.notional, ctx.quest, ctx.rewardStreak);
        } else if (tier == LootJarConstants.TIER_RARE) {
            payout = LootVaultLib.rarePayout(ctx.surchargeUsdc);
        } else if (tier == LootJarConstants.TIER_EPIC) {
            payout = decayMathHelper.epicPayout(ctx.surchargeUsdc, ctx.threshold);
            streak.pityPoints = 0;
        } else {
            payout = LootVaultLib.legendaryPayout(lootVaultUsdc, ctx.surchargeUsdc);
            streak.pityPoints = 0;
        }

        /*
         * Cap the payout by available `lootVaultUsdc` and move it into `claimableUsdc`.
         */
        paid = _creditPayout(ctx.user, payout);
        emit GachaRolled(
            ctx.user, ctx.poolId, tier, roll, paid, ctx.surchargeUsdc, streak.currentStreak, streak.pityPoints
        );
    }

    /// @notice Credits a payout against the unallocated LootVault.
    /// @custom:solvency-proof `paid = min(payout, lootVaultUsdc)`. The vault decreases by exactly the
    ///         amount added to `claimableUsdc` and `reservedForClaims`, so no claim can exceed the
    ///         USDC actually received and not yet donated.
    function _creditPayout(address user, uint256 payout) private returns (uint256 paid) {
        /*
         * Move only the vault-capped amount into the user claim and matching reserve. This is an
         * accounting transfer inside the hook, not an immediate USDC payment.
         */
        if (payout == 0 || user == address(0)) return 0;
        uint256 vault = lootVaultUsdc;
        paid = LootVaultLib.capToVault(payout, vault);
        if (paid == 0) return 0;

        unchecked {
            lootVaultUsdc = vault - paid;
        }
        claimableUsdc[user] += paid;
        reservedForClaims += paid;

        emit PayoutCredited(user, paid);
    }

    /// @dev Adds trade-weighted pity points to `streak.pityPoints`, capped at `PITY_CAP`.
    function _addPity(UserStreak storage streak, uint128 notional, bool quest, uint32 rewardStreak) private {
        /*
         * Compute notional-weighted pity accrual via the external helper and clamp the total to
         * `PITY_CAP` so swap pity remains bounded.
         */
        uint16 increment = decayMathHelper.pityIncrement(notional, BASE_VOLUME_UNIT, rewardStreak, quest);
        uint256 next = uint256(streak.pityPoints) + uint256(increment);
        streak.pityPoints = uint16(next > PITY_CAP ? PITY_CAP : next);
    }

    /// @dev Calendar-day streak update. Only an authenticated (`user == tx.origin`) swap may wipe an
    ///      expired streak. A third-party swap can advance an active streak but never revive or wipe
    ///      an expired one.
    function _updateStreak(UserStreak storage streak, bool authenticated) private {
        /*
         * Initialize first-time traders at streak 1; otherwise compare UTC day numbers to refresh
         * same-day swaps, increment consecutive-day swaps, or reset missed days only if authenticated.
         */
        uint64 nowTimestamp = uint64(block.timestamp);
        if (streak.lastActiveTimestamp == 0) {
            streak.lastActiveTimestamp = nowTimestamp;
            streak.currentStreak = 1;
            return;
        }

        uint32 lastDay = uint32(streak.lastActiveTimestamp / 86400);
        uint32 currentDay = uint32(block.timestamp / 86400);

        if (currentDay == lastDay) {
            streak.lastActiveTimestamp = nowTimestamp;
        } else if (currentDay == lastDay + 1) {
            streak.lastActiveTimestamp = nowTimestamp;
            if (streak.currentStreak < type(uint32).max) {
                unchecked {
                    streak.currentStreak += 1;
                }
            }
        } else if (currentDay > lastDay + 1 && authenticated) {
            streak.currentStreak = 1;
            streak.pityPoints = 0;
            streak.lastActiveTimestamp = nowTimestamp;
        }
    }

    /// @dev Increments the user's lifetime roll counter, saturating at `type(uint16).max`.
    function _incrementRolls(UserStreak storage streak) private {
        /*
         * Saturate lifetime rolls at `uint16.max` so high-frequency traders never overflow the
         * packed `UserStreak` slot.
         */
        if (streak.totalRolls < type(uint16).max) {
            unchecked {
                streak.totalRolls += 1;
            }
        }
    }

    // --------------------------------------------------------------------------------------
    // Views
    // --------------------------------------------------------------------------------------

    /// @inheritdoc ILootJarHook
    function userProfiles(address user)
        external
        view
        returns (
            uint16 pityPoints,
            uint32 currentStreak,
            uint64 lastActiveTimestamp,
            uint64 nonce,
            uint128 accumulatedXP
        )
    {
        UserStreak memory streak = userStreaks[user];
        UserMeta memory meta = userMetas[user];
        return (streak.pityPoints, streak.currentStreak, streak.lastActiveTimestamp, meta.nonce, meta.accumulatedXP);
    }

    /// @inheritdoc ILootJarHook
    function twapTick(PoolId poolId) external view returns (int24) {
        /*
         * Supply the live spot tick as fallback so freshly initialized pools without stored
         * checkpoints still return an actionable current tick.
         */
        (, int24 spotTick,,) = poolManager.getSlot0(poolId);
        return TwapOracle.consult(_twapStates[poolId], uint48(block.timestamp), TWAP_PERIOD, spotTick);
    }

    /// @inheritdoc ILootJarHook
    function hasTwapWindow(PoolId poolId) external view returns (bool) {
        /*
         * Verify elapsed history since the oldest checkpoint covers the full 30-minute window.
         */
        return TwapOracle.hasFullWindow(_twapStates[poolId], uint48(block.timestamp), TWAP_PERIOD);
    }

    // --------------------------------------------------------------------------------------
    // Internal helpers
    // --------------------------------------------------------------------------------------

    /// @dev Resolves the swapper address for gacha attribution.
    ///      If `hookData` carries an ABI-encoded address, it must match either `tx.origin` or the
    ///      PoolManager callback `sender` (preventing spoofed attribution). Empty `hookData` falls
    ///      back to `sender` only when called directly by an EOA (`sender == tx.origin`).
    function _attributedUser(address sender, bytes calldata hookData)
        private
        view
        returns (address user, bool explicitUser)
    {
        /*
         * Without ABI-encoded `hookData`, attribute only direct EOA swaps (`sender == tx.origin`)
         * so a router address is never credited as the loyalty beneficiary.
         */
        if (hookData.length < 32) {
            if (hookData.length == 0 && sender == tx.origin) return (sender, false);
            return (address(0), false);
        }

        /*
         * Read the first 32-byte word via calldata assembly, reject dirty upper bits above
         * `uint160.max`, and require the decoded user to match either `tx.origin` or `sender`.
         */
        uint256 encoded;
        assembly ("memory-safe") {
            encoded := calldataload(hookData.offset)
        }
        if (encoded > type(uint160).max) return (address(0), false);
        user = address(uint160(encoded));
        if (user == address(0) || user == address(this) || (user != tx.origin && user != sender)) {
            return (address(0), false);
        }
        explicitUser = true;
    }

    /// @dev Absolute value of an int128 without overflowing at `type(int128).min`.
    function _absInt128(int128 value) private pure returns (uint256) {
        /*
         * Negate `value + 1` in `unchecked` and add 1 outside so `type(int128).min` produces its
         * exact unsigned magnitude without signed overflow.
         */
        // forge-lint: disable-next-line(unsafe-typecast)
        if (value >= 0) return uint256(uint128(value));
        unchecked {
            // forge-lint: disable-next-line(unsafe-typecast)
            return uint256(uint128(-(value + 1))) + 1;
        }
    }

    /// @dev Builds the full `PricingLib.PricingContext` including the WETH/USDC benchmark route.
    function _pricingContext() private view returns (PricingLib.PricingContext memory) {
        /*
         * Pass the same PoolManager, currencies, anchor key, and liquidity floor to every pricing
         * path. Centralizing this context avoids inconsistent benchmark selection.
         */
        return PricingLib.PricingContext({
            manager: poolManager,
            usdc: usdc,
            weth: weth,
            wethUsdcKey: wethUsdcKey,
            minBenchmarkLiquidity: MIN_BENCHMARK_LIQUIDITY
        });
    }

    /// @dev Minimal Tier 1 context: Tier 1 valuation/liquidity never reads the WETH route.
    function _pricingContextDirect() private view returns (PricingLib.PricingContext memory ctx) {
        ctx.manager = poolManager;
        ctx.usdc = usdc;
        ctx.minBenchmarkLiquidity = MIN_BENCHMARK_LIQUIDITY;
    }

    /// @dev USDC-side active depth for a direct-USDC pool. This is a conservative lower bound on
    ///      the position's total value: the other side is ignored, so concentrated positions cannot
    ///      overstate their depth. Non-USDC pools return `max` and rely on the benchmark route guard.
    function _usdcDepth(PoolKey calldata key, uint160 sqrtPriceX96) private view returns (uint256) {
        /*
         * Measure only the USDC-side virtual reserve (`L / sqrtP` if USDC is currency0, `L * sqrtP`
         * if currency1) as a conservative lower bound; non-USDC pools delegate depth gating to
         * their configured benchmark route.
         */
        if (sqrtPriceX96 == 0) return 0;
        uint128 liquidity = poolManager.getLiquidity(key.toId());
        if (key.currency0 == usdc) {
            return FullMath.mulDiv(liquidity, 1 << 96, sqrtPriceX96);
        }
        if (key.currency1 == usdc) {
            return FullMath.mulDiv(liquidity, sqrtPriceX96, 1 << 96);
        }
        return type(uint256).max;
    }

    /// @dev Computes the EIP-1153 transient storage slot for per-swap volume/flag state.
    function _swapDataSlot(PoolId poolId) private pure returns (bytes32) {
        return keccak256(abi.encodePacked(PoolId.unwrap(poolId), SWAP_DATA_TAG));
    }

    /// @dev Computes the EIP-1153 transient storage slot for the pre-swap `sqrtPriceX96` snapshot.
    function _swapPriceSlot(PoolId poolId) private pure returns (bytes32) {
        return keccak256(abi.encodePacked(PoolId.unwrap(poolId), SWAP_PRICE_TAG));
    }

    /// @dev Unpacks `SwapTransientData` from transient storage (bits 0..127: `startVolume`,
    ///      bit 128: `quest`, bit 129: `rewardEligible`).
    function _readSwapData(PoolId poolId) private view returns (SwapTransientData memory data) {
        /*
         * Unpack `startVolume` (low 128 bits), `quest` (bit 128), and `rewardEligible` (bit 129)
         * from the single EIP-1153 word written during `beforeSwap`.
         */
        uint256 packed = _tload(_swapDataSlot(poolId));
        // The 128-bit mask guarantees the cast is exact.
        // forge-lint: disable-next-line(unsafe-typecast)
        data.startVolume = uint128(packed & ((uint256(1) << 128) - 1));
        data.quest = ((packed >> 128) & 1) == 1;
        data.rewardEligible = ((packed >> 129) & 1) == 1;
    }

    /// @dev Writes `value` to EIP-1153 transient storage at `slot`.
    function _tstore(bytes32 slot, uint256 value) private {
        /*
         * Persist per-transaction swap context in EIP-1153 transient storage to avoid SSTORE gas
         * while surviving across the `beforeSwap -> afterSwap` callback boundary.
         */
        assembly ("memory-safe") {
            tstore(slot, value)
        }
    }

    /// @dev Reads a word from EIP-1153 transient storage at `slot`.
    function _tload(bytes32 slot) private view returns (uint256 value) {
        /*
         * Retrieve the transient snapshot written earlier in the same PoolManager unlock; reads
         * zero if no `beforeSwap` populated the slot in this transaction.
         */
        assembly ("memory-safe") {
            value := tload(slot)
        }
    }
}
