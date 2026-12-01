# LootJar (LootJarHook.sol) — Confirmed Project Flow
Session: Hook Architecture & Security Hardening | Model: Antigravity | Mode: /plan
Source docs: PARAMETERS.md + LOOTJAR_SPEC.md + modules/00-06
Status: Current source flow; historical audit and test results do not establish validation of later changes.

**Sepolia deployment:** See [DEPLOYED_SEPOLIA.md](DEPLOYED_SEPOLIA.md) for the user-deployed addresses and verified contract links. Pool readiness and keeper operation have not been established.

## 0. Confirmed Foundation (blocking decisions)
- 0.1 Dependencies: `v4-core` (1.0.2) + `v4-periphery` (1.0.4) + `tjar` (`TokenJar.sol` + `ExchangeReleaser.sol`). Inherit `ImmutableState` and apply `onlyPoolManager` to all callbacks (`beforeSwap`, `afterSwap`, `beforeAddLiquidity`, `beforeRemoveLiquidity`).
- 0.2 Canonical spec: `PARAMETERS.md` is the authoritative parameter authority; `lootjar_confirmed_project_flow.md` is the minute-by-minute execution contract.
- 0.3 Hook flags (6-flag, CREATE2-mined `0x2AC4`): `BEFORE_INITIALIZE | BEFORE_SWAP | AFTER_SWAP | AFTER_SWAP_RETURNS_DELTA | BEFORE_ADD_LIQUIDITY | BEFORE_REMOVE_LIQUIDITY`. No donate flags (owner-triggered donation is a separate outward call).
- 0.4 Access Control: `authorizePool` is `onlyOwner`. `setTargetTick` is `onlyCurator`. `donateLpReserve` and `donateTrackedLpReserve` are `onlyOwner` with strict pool verification (`key.hooks == address(this)`, authorized pool). `syncUsdc` is permissionless.
- 0.5 TJAR Trust Model: For production, the `TokenJar` owner should be a suitable timelock/multisig or renounce only after the one-shot releaser is configured and verified. The local `ExchangeReleaser` has immutable configuration and no owner; its constructor accepts any nonzero threshold, so verify 500 USDC and the jar, recipient, resource and accounting bindings before locking the jar.
- 0.6 Pool Admission & Initialization (CONFIRMED): `authorizePool` is `onlyOwner`; there is no permissionless pool creation. The admin will only initialize a pool after a review. The review covers the asset's real external value, external price/liquidity source, and depth; only vetted, externally priced, deep pools are admitted. The admin initializes the reviewed pool and seeds deep liquidity before rewards are enabled. `beforeInitialize` now requires the callback sender to be the hook owner, so a third party cannot initialize an authorized empty pool; the owner must still execute authorization, initialization, and seeding as one batch or private bundle. The admin must not leave an authorized pool uninitialized or unseeded. The code's `MIN_POOL_USD_DEPTH` ($50k USDC-side) is a backstop, not the admission standard. Junk/illiquid/attacker-controlled pools are not admitted. The admission record (asset, external price/liquidity source, measured depth, pool key, initialization tx, seed-liquidity tx, reviewer/date, monitoring owner) is retained as security evidence.
- 0.7 Current accepted and unresolved issues: [FINDINGS.md](FINDINGS.md).
- 0.8 Anti-JIT Lock Authorization (FA-05, Fresh Audit F-05) (CONFIRMED): `authorizePool(key, curator, initialTargetTick, lockBlocks)` requires an explicit lock. Volatile pairs use `1`; correlated stable pairs use `100`. The value must be in `[MIN_LOCK_BLOCKS = 1, MAX_LOCK_BLOCKS = 1_000]`. A fresh pool stores it; re-authorization preserves the stored value; `setPoolLockBlocks` is the only mutation path and is capped. No silent one-block default is applied to a stable pair. A uniform 50-block value is not used: it over-locks honest volatile LPs and under-protects stable pairs on fast L2s. See `PARAMETERS.md` §4.
- 0.9 Benchmark Admission: Benchmark configuration is owner-only. Review the base-token and benchmark composition, external price, USD-normalized depth over a price band, and price impact for the relevant manipulation size. Tier 3 requires the canonical WETH/USDC pool. Maintain the route, depth, impact, reviewer, and monitoring records and re-review routes when liquidity changes. `MIN_BENCHMARK_LIQUIDITY` is a raw-liquidity backstop, not the admission standard. See [FINDINGS.md](FINDINGS.md).
- 0.10 Tax/Reward Separation (CONFIRMED): `afterSwap` meters the **actual executed delta** and attempts to settle the surcharge for authorized pools with `pricingTier != TIER_DISQUALIFIED`. Tier 1 uses the pre-swap price; Tier 2/3 meters the configured base token in both directions (quote-specified uses the actual unspecified base amounts). `MIN_POOL_USD_DEPTH` / `MIN_BENCHMARK_LIQUIDITY` and the impact bound gate the reward/cash basis only; they cannot skip the tax or `blockVolume` advancement (FA-02/FA-03).
- 0.11 Route Configuration Validation (CONFIRMED): `setPoolPricing` takes the target and benchmark `PoolKey`s. It rejects a base token that is not one of the target pool's currencies and a `baseTokenIndex` that does not point at the base-token side of the benchmark. Tier 2 requires the benchmark's other side to be USDC; Tier 3 requires WETH. This prevents a valid setter call from silently creating a zero-tax or inverted route.
- 0.12 Hook Owner Multisig (CONFIRMED): the hook owner is immutable and controls pool admission, route configuration, lock changes, and reserve donation. Production deployments use `SimpleMultisig` (N-of-M, threshold-gated, batch-capable) as the hook owner; the atomic authorize/initialize/seed sequence is submitted as one multisig batch.

## 1. Engine 1 — Top-of-Block Volume-Decay Surcharge (CONFIRMED)
Minute flow:
1. `beforeSwap(sender, key, params, hookData)` (`onlyPoolManager`):
   a. Load `lastBlockSeen[poolId]`, `blockVol[poolId]` (persistent SSTORE; transient EIP-1153 is per-tx, insufficient for intra-block tracking).
   b. If `block.number > lastBlockSeen[poolId]`: `blockVol = 0; lastBlockSeen = block.number`.
   c. Reward eligibility: set a transient flag from `pricingTier != TIER_DISQUALIFIED` and, for Tier 1, `USDC-side depth >= MIN_POOL_USD_DEPTH`. This flag gates rewards/cash only. The tax basis is metered in `afterSwap` from the actual executed delta, not from `amountSpecified`.
   d. Snapshot the pre-swap `sqrtPriceX96` for the afterSwap tax/reward basis. The tax notional and decay integral are computed in `afterSwap` from the actual executed delta, not from `amountSpecified`.
   e. Quest check (Engine 4): consult the 30-minute TWAP (`TwapOracle.consult`), compare directional intent to `targetTick[poolId]`, set transient `T_REBALANCE_FLAG`.
   f. Store transient `(startVolume, quest, rewardEligible)`. Do not advance `blockVol` or compute the surcharge here.
   g. Clean Fee Separation: Return `baseFee | OVERRIDE_FEE_FLAG` ONLY (pool must have dynamic fee enabled). LPs strictly receive the 30 bps base fee.
2. PoolManager executes swap.
3. `afterSwap(sender, key, params, delta, hookData)` (`onlyPoolManager`):
   a. Surcharge Settlement (Direct Take — No Nested Unlock):
      The tax basis is the actual executed delta. Tier 1 converts the executed specified leg at the pre-swap price; Tier 2/3 meters the configured base token, using the actual unspecified base delta when the quote token was specified. The hook calls `poolManager.take(unspecifiedCurrency, address(tokenJar), surchargeAmount)` directly within the swap unlock. Surcharge tokens move directly to `TokenJar`. No nested `unlock()` is called.
   b. Tax/reward separation (FA-02/FA-03): a failed depth gate or an exhausted `blockVolume` does not skip the take. Depth and impact zero only the cash/reward basis. `blockVolume` advances by the executed tax notional for a non-disqualified pool. A zero requested surcharge needs no transfer; if the PoolManager lacks the unspecified token balance, the hook emits `SurchargeSkipped` and does not collect it (RT-A2 in `FINDINGS.md`).
   c. Surcharge never touches `feeGrowthGlobal` or LPs.
   d. If the **reward notional** is `>= minQualifyingSwap` (`30 * 1e6` USDC on L1; `10 * 1e6` on L2) and the reward route is liquid → trigger Engine 5 gacha; else emit event and exit. Tax still settles.
   e. Record the post-swap tick in the 30-minute TWAP ring (`TwapOracle.write`). The ring stores at most one observation per minute and is read by the next swap's quest check.

## 2. Engine 2 — Anti-JIT Defense (CONFIRMED: Hard Revert)
Minute flow:
1. `beforeAddLiquidity(sender, key, params, hookData)` (`onlyPoolManager`):
   `posId = keccak256(abi.encode(sender, key.toId(), params.tickLower, params.tickUpper, params.salt))`.
   `positions[posId].depositBlock = uint32(block.number)`. Adding liquidity resets timer.
2. `beforeRemoveLiquidity(sender, key, params, hookData)` (`onlyPoolManager`):
   Reconstruct `posId`. If `block.number < depositBlock + lockBlocks` → revert `AntiJIT_HardRevertSameBlock`.
3. Lock Duration (CONFIRMED): `authorizePool` takes an explicit `lockBlocks`; `1` for volatile pools (`ETH/USDC`), `100` for correlated stable pairs (`USDC/USDT`). The value is bounded by `MIN_LOCK_BLOCKS = 1` and `MAX_LOCK_BLOCKS = 1_000`. Re-authorization preserves the stored lock; `setPoolLockBlocks` is the only mutation path and is capped. There is no silent one-block default for stable pairs.
4. Partial remove maintains old `depositBlock`. Full burn deletes position record. Flash-loan JIT is mathematically impossible (repay must occur in same block). A capital-backed JIT position on a volatile pair must carry one block of price risk; on a stable pair it must carry the explicit 100-block lock.

## 3. Engine 3 — TJAR Consolidation (CONFIRMED: 70/30 Split)
Minute flow:
1. All pools direct surcharge tokens via `poolManager.take()` to the single unified `TokenJar`. For USDC-paired pools, the immutable `SurchargeAccounting` contract records the actual taken amount by pool, token and current token generation.
2. Global Vault Accounting: Single `lootVaultUsdc` (70%) + single `curatedLpReserveUsdc` (30%).
3. Clearance: Searcher calls `ExchangeReleaser.release()` using the current nonce and pays the configured posted price (canonical deployment setting: 500 USDC, `500 * 1e6`). Jar USDC is forwarded to the hook; the searcher receives selected non-USDC tokens with nonzero jar balances. The constructor enforces a nonzero price, not specifically 500 USDC.
   - Existing immutable deployments retain their prior releaser behavior. Current accepted and unresolved issues: [FINDINGS.md](FINDINGS.md).
4. The releaser synchronizes earlier hook receipts, forwards and synchronizes jar USDC, then transfers and synchronizes the posted price. It seals each nonempty swept token generation before transfer and registers the LP reserve actually funded by the sale when tracked records exist. The constructor checks the accounting hook, jar and USDC binding when accounting is available. The sale isolates earlier synchronized USDC from the release budget. Any failure reverts the entire release.
5. Permissionless `syncUsdc()`:
   a. Accounts for incoming USDC: 70% to `lootVaultUsdc`, remainder to the global `curatedLpReserveUsdc`.
   b. `totalUsdcPaidOut` increases on claims and `totalUsdcDonated` on reserve donations; both are included in cumulative receipt accounting so spent funds are not counted twice.
6. LP Reserve Donation (`donateLpReserve`):
   a. The owner manually selects an authorized pool and amount from the global `curatedLpReserveUsdc`.
   b. The pool must use this hook and include USDC as one of its two currencies. Separate USDC claims for non-USDC pools are out of scope.
   c. The hook donates USDC on the correct currency side and settles it through the PoolManager. Only liquidity in range at the donation receives that donation.
   d. A tracked donation consumes the owner's selected released contributions and the sale's budget atomically. Later-generation contributions remain untouched. Unrelated donations cannot spend outstanding sale budgets.
   e. The owner can forfeit undonatable records. When all records for a sale are consumed or forfeited, its unused budget becomes available as unreserved LP reserve. Owner allocations remain discretionary and do not establish a token-to-USDC exchange rate.
   f. Other authorized pools retain their existing swap and surcharge behavior; limiting LP donations does not remove those pools. Previously deployed immutable contracts retain their prior behavior.

## 4. Engine 4 — Rebalance Quests (CONFIRMED)
Minute flow:
1. `setTargetTick(poolId, newTarget)`: Callable only by designated curator. Enforces `block.timestamp >= lastRebalanceTime + 30 minutes` and `abs(newTarget - oldTarget) <= 500 ticks`.
2. 30-minute TWAP check: Evaluated in `beforeSwap` using a per-pool observation ring (`TWAP_PERIOD = 1800`, one observation per minute, 32 slots). Quests are strictly gated until a full 30-minute window exists (`hasTwapWindow(poolId)`), preventing quest qualification during bootstrap. The TWAP is a time-weighted average tick, not a guarantee against sustained manipulation or checkpoint approximation.
3. Directional intent: `isRebalancing = zeroForOne ? (twapTick > target) : (twapTick < target)`.
4. In `afterSwap`, if `T_REBALANCE_FLAG == 1` and swap qualifies: 2× pity accrual rate and -500 bps Epic threshold shift for that swap.

## 5. Engine 5 — Gacha / Pity / Streak (CONFIRMED Solvency)
Minute flow (runs in `afterSwap` for qualifying swaps):
1. User Attribution:
   a. A valid address in `hookData` is eligible when it matches `tx.origin` or the callback sender. Empty data falls back to the sender only when the sender is `tx.origin`. Other data or recipients skip rewards. The streak-reset and LP-bonus checks continue to authenticate only `tx.origin`.
   b. Anti-Wipe Protection: Other parties cannot use an unverified beneficiary to update or reset a user's streak.
2. Streak Evaluation & Loyalty Ladder:
   - `day = block.timestamp / 86400` (UTC).
   - If `day == lastActiveDay`: maintain streak.
   - If `day == lastActiveDay + 1`: `streak++`, advance loyalty ladder:
     * D1: 1.0x pity, base odds.
     * D7 (Week 1): −300 Epic shift, 1.25x pity rate.
     * D30 (Month 1): −1000 Epic shift, 2.0x pity rate.
     * D60+ (God Tier): −1200 Epic shift (cap), 2.5x pity rate.
   - Legendary odds remain 0.1%; streaks do not change the Legendary boundary.
   - If `day > lastActiveDay + 1`: User's streak resets to 1 only on user-authenticated swaps. A qualifying contract acting for itself cannot reset an expired streak and receives no expired streak or swap-pity bonus; its streak multiplier is fixed when the roll is committed.
   - A reward recipient must be the transaction origin or the pool caller, with valid beneficiary data when routed through a contract. Missing, malformed or unverified recipient data skips rewards while the swap and surcharge continue. Relayers and smart wallets routed through another contract need verifiable beneficiary authorization to earn rewards; that authorization is not implemented here.
3. Roll & Anti-Revert Execution:
   - All eligible swaps use the **2-step commit-claim architecture**: commit in block $N$, then claim in $N+1$..$N+256$. The user or a keeper calls `claimRoll(commitmentId)` to resolve the roll. The roll uses the fixed blockhash of block N and commitments expire after 256 blocks. This prevents atomic revert grinding, but block producers can still influence block entropy and unclaimed commitments can expire.
4. Pity Progression:
   - Current accepted and unresolved issues: [FINDINGS.md](FINDINGS.md).
   - `pityIncrement = volume / BASE_VOLUME_UNIT` (`BASE_VOLUME_UNIT = 30 * 1e6` USDC).
   - `pity = min(pity + pityIncrement, 20)`.
   - A configured custody position can add a separate, persistent LP bonus on an authenticated swap in the same pool. Whole LP points and swap pity are combined under the same 20-point cap. LP points are not cleared by a roll or streak reset.
   - The custody contract mints the PositionManager NFT to itself and records the position owner. Eligible in-range additions accrue points at the pool's configured points-per-dollar rate, which defaults to zero. Partial removals debit the position's points proportionally; a full removal clears them.
   - LP valuation uses the configured spot route only after a full 30-minute target-pool TWAP window and when spot is within 100 ticks of that TWAP. Pool and benchmark admission and monitoring remain necessary; this guard is not a manipulation-resistant external oracle.
   - The hook owner binds one custody contract. A failed accounting call disables LP bonus use while allowing a valid withdrawal to continue; swap pity remains independent. Governance can recover by binding a previously unused ledger configured for this custody. Recovery discards the old ledger’s LP credits because they may be stale; existing positions are lazily recorded at their actual liquidity with zero credit, and only future eligible additions accrue new credit. The new ledger requires its pool rates to be configured.
5. Tier Threshold Clamping & Solvency:
   - Total shift: `totalShift = (pity * 25) + streakBonus + questBonus`.
   - Effective Epic Threshold: `max(7990, 9490 - totalShift)`:
     - Shift is clamped to a maximum of **1,500 bps**.
     - Clamping at `7990` guarantees that the **Rare tier `[7500, 7989]` (4.9%) is never swallowed**.
     - Epic tier probability reaches **20.0%** at the floor. The Epic refund is therefore scaled by Option B pity-adjusted multiplier $M(t) = (17990 - t) / (2 \cdot (9990 - t))$: 8.5x at the 9490 base, 4.5x at 8990, and 2.5x at 7990. Assuming uniform outcomes, the theoretical expected payout is at most $0.6245$ times marked surcharge at every threshold. The 7.55-percentage-point gap to the 70% vault share assumes actual USDC clearance equals the marked value; see `PARAMETERS.md`.
5. Payout Execution:
   - **Common (0–7499, 75.0%):** XP + streak progression.
   - **Rare (7500–9489, 5.0%–19.9%):** 50% fee rebate (`0.5 * surchargeUsdc`).
   - **Epic (9490–9989, 5.0%–20.0%):** pity-adjusted 8.5x ceiling, capped at 500 USDC; formula above.
   - **Legendary (9990–9999, 0.1%):** `min(0.25 * lootVaultUsdc, 100 * surchargeUsdc)`.
   - Solvency check: Payouts are credited to `claimableUsdc[user]` only if `payout <= lootVaultUsdc`. If vault is empty, cash payout is 0, state advances.
   - Swaps with $0.00 surcharge award XP and streak maintenance; cash prize draws funded by realized surcharge inflows.

## 6. Storage Model (per-pool + global)
- `PoolDecayState`: `uint64 lastBlockNumber`, `uint128 blockVolume`, `uint64 lastTimestamp` (exactly 1 slot).
- `PoolConfig`: `bool authorized`, `address curator`, `int24 targetTick`, `uint32 lastRebalanceTime`, `uint8 pricingTier`, `uint8 baseTokenIndex` (slot 0); `uint128 minQualifyingSwap`, `uint32 lastVerifiedBlock`, `uint32 lockBlocks` (slot 1); `PoolId benchmarkPoolId` (slot 2).
- `UserStreak`: `uint64 lastActiveTimestamp`, `uint32 currentStreak`, `uint16 pityPoints`, `uint16 totalRolls` (16 bytes, 1 slot).
- `UserMeta`: `uint64 nonce`, `uint128 accumulatedXP` (1 slot).
- `RollCommitment`: user + surcharge (slot 0); commit block, Epic threshold, nonce, flags, notional (slot 1); pool id (slot 2). The roll uses `blockhash(commitBlock)` and expires after 256 blocks.
- Transient storage: a single packed word per pool (`pips | notional | quest`) keyed by `keccak256(poolId, "lootjar.swap.data")` to prevent multi-hop collisions.
- Vault balances: `lootVaultUsdc`, `curatedLpReserveUsdc`, `reservedForClaims`.

## 7. Implementation Notes (LootJarHook.sol)
- **Epic base threshold is 9490 (5.0% inclusive band), not 8990 (10.0%).** A 10.0% base Epic band with a 10x refund yields `E[Payout] = 1.17x surcharge`, a strictly positive-EV drain.
- **Option B Epic multiplier is pity-adjusted** via `M(t) = (17990 - t) / (2 * (9990 - t))`: base ceiling 8.5x at 9490, 4.5x at 8990, and 2.5x at 7990. Under uniform outcomes the theoretical expected payout is at most `0.6245x` the marked surcharge. The gap to the 70% vault allocation is conditional on actual clearance proceeds and is not guaranteed profit; see `PARAMETERS.md`.
- **Commit-claim applies to all eligible swaps**: a roll commits in block $N$ and anyone can call `claimRoll` in $N+1$..$N+256$ to resolve it for the committed user. Entropy is the fixed commit-block hash (`blockhash(commitBlock)`), so changing the claim block cannot change the outcome. Commitments expire after 256 blocks.
- **Quest direction uses the 30-minute TWAP** (`TwapOracle.sol`), not the spot tick. The oracle is seeded in `beforeInitialize` using the initial tick. It stores at most one observation per minute in a 32-slot ring and maintains a live cumulative tick on swaps. For a target after the live timestamp it extrapolates the last tick; for an unsampled tail or between stored checkpoints it interpolates cumulative endpoints, so it is an approximation when ticks changed between checkpoints. Both quests and LP valuation require a full retained window. `TWAP_PERIOD` is both the TWAP window and the curator cooldown.
- **TokenJar takes an explicit owner** and supports `transferOwnership`/`renounceOwnership`; `renounceOwnership` requires the releaser to be locked first. Production deployments should use a 7-day timelock, or configure the releaser and then renounce.
- **Disqualified pricing pools** are reward- and surcharge-exempt; the owner should only authorize anchored USDC pools outside tests.

**Multisig owner management:** `SimpleMultisig` owner additions, removals, replacements, and threshold changes require a threshold-approved self-call. Every configuration change invalidates all pending transactions; they must be resubmitted under the new configuration. Recovery is impossible if fewer than the current threshold of signers remain available.
