# LootJar Protocol Canonical Parameters (PARAMETERS.md)

> Current Sepolia contract addresses and evidence: [DEPLOYED_SEPOLIA.md](DEPLOYED_SEPOLIA.md). Deployment-specific pool and keeper status must be checked separately.

> **Status:** Authoritative Single Source of Truth for LootJar Protocol.  
> **Precedence:** Overrules all earlier iterations, drafts, and conflicting notes in other documents.  
> **Last Updated:** November 21, 2026

---

## 1. Protocol Value Split

| Parameter | Value | Description |
|---|---|---|
| **LootVault Share** | **70%** | Dedicated to consumer gacha mystery boxes, fee rebates, and USDC jackpots. |
| **Curated LP Reserve Share** | **30%** | Global reserve; owner-directed donations credit active in-range liquidity in authorized USDC-paired pools. |
| **Searcher Clearance Threshold** | **500 USDC** (`500 * 1e6`) | Canonical posted price for `ExchangeReleaser`; its immutable constructor value must be configured and verified at deployment. |

*(Note: Permanently supersedes any historical 80/20 references).*

Current accepted and unresolved issues: [FINDINGS.md](FINDINGS.md).

---

## 2. Core Currency & Numerical Units

- **Primary Numéraire (MVP):** **USDC** (6 decimals).
- **Flagship MVP Pool Pairs:** USDC-paired pools (`X/USDC`, e.g., `WETH/USDC`, `USDT/USDC`).
- **Gate Storage Type:** `uint128` (prevents `uint24` truncation).

| Parameter | Unit / Value | Raw Value (`uint128`) | Description |
|---|---|---|---|
| `MIN_QUALIFYING_SWAP` (L1) | 30 USDC | `30_000_000` (`30 * 1e6`) | Minimum swap notional required for gacha eligibility on Ethereum Mainnet. |
| `MIN_QUALIFYING_SWAP` (L2) | 10 USDC | `10_000_000` (`10 * 1e6`) | Minimum swap notional required on low-gas L2s (Base, Arbitrum, Unichain). |
| `BASE_VOLUME_UNIT` | 30 USDC | `30_000_000` (`30 * 1e6`) | Notional unit for calculating pity progression: `pityIncrement = volume / BASE_VOLUME_UNIT`. |
| `V0_DECAY` | 1,500 USDC | `1_500_000_000` (`1500 * 1e6`) | Half-life intra-block volume constant for exponential decay. |

---

## 3. Dynamic Fees & Surcharge (Engine 1)

| Parameter | Value | Basis Points / Pips | Description |
|---|---|---|---|
| `BASE_LP_FEE` | 0.30% | 3,000 pips | Standard static fee returned to Liquidity Providers via `OVERRIDE_FEE_FLAG`. |
| `MAX_SURCHARGE` | 3.00% | 30,000 pips | Peak top-of-block surcharge applied to initial intra-block volume. |
| `SURCHARGE_DECAY_HALF_LIFE` | `V0_DECAY` | 1,500 USDC | At cumulative intra-block volume $v = V_0$, surcharge decays to 1.50%. |

### Surcharge Continuous Integration Formula (Anti-Splitting)
$$\Delta \text{Fee} = \frac{s_{\max} \cdot V_0}{\ln 2} \left(2^{-v_{\text{start}} / V_0} - 2^{-v_{\text{end}} / V_0}\right)$$
- Calculation is rounded **UP** (`Math.Rounding.Ceil`) in favor of protocol solvency.
- Mathematically guarantees that splitting a single trade into $N$ micro-swaps incurs identical or higher cumulative fees ($\text{Fee}(a, c) \le \text{Fee}(a, b) + \text{Fee}(b, c)$).

### Tax Settlement vs Reward Eligibility (FA-02/FA-03)

Tax settlement and reward eligibility are separate decisions:

| Rule | Behavior |
|---|---|
| **Taxable pools** | Every authorized pool with `pricingTier != TIER_DISQUALIFIED`. Tier 0 remains fully exempt by design. |
| **Tax/decay basis** | The actual executed delta, converted to USDC at the pre-swap price (Tier 1) or through the configured base-token route (Tier 2/3). It does not depend on `MIN_POOL_USD_DEPTH` or `MIN_BENCHMARK_LIQUIDITY`. |
| **Volume advancement** | `blockVolume` advances by the tax notional even when the pool is below a reward depth floor. A shallow pool cannot reset the top-of-block surcharge for free. |
| **Tier 1 depth gate** | Zeroes the **reward/cash** basis only. A below-floor direct-USDC pool still pays the surcharge and advances volume. |
| **Tier 2/3 direction** | Both directions meter the configured **base token**. If the quote token was specified, the actual unspecified base-token delta is used, so the direction is taxed and the collected base token can be valued. |
| **Cash basis** | The value of the exact collected token, and only when the reward route is liquid and the swap impact is within `MAX_PRICE_IMPACT_BPS`. A thin benchmark can be taxed without creating a cash entitlement. |

**Invariant:** there is no authorized, non-disqualified swap path that pays zero tax solely because a reward depth gate failed. There is also no Tier 2/3 direction that bypasses the surcharge by specifying the quote token.

---

## 4. Anti-JIT Liquidity Freeze (Engine 2)

The lock length is an **explicit pool-admission parameter**, not a silent default. `authorizePool` requires `lockBlocks`; a fresh pool stores that value. Re-authorizing an existing pool preserves the stored lock, and the only way to change it is the owner-only, capped `setPoolLockBlocks`.

| Parameter | Value | Description |
|---|---|---|
| **Volatile Pairs Lock** | `1 block` | Authorize volatile pairs with `lockBlocks = 1`. Removal reverts (`AntiJIT_HardRevertSameBlock`) while `block.number < depositBlock + lockBlocks`. |
| **Stable Pairs Lock** | `100 blocks` | Authorize correlated peg assets (e.g. `USDC/USDT`) with `lockBlocks = 100`; one block is not enough because 12 seconds of peg risk is negligible. |
| **Minimum Lock** | `MIN_LOCK_BLOCKS = 1` | `authorizePool` and `setPoolLockBlocks` reject `0`; a pool can never be authorized with the lock disabled. |
| **Maximum Lock** | `MAX_LOCK_BLOCKS = 1_000` | Caps later owner changes at ~3.3 hours on L1 (~12s blocks). Bounds retroactive withdrawal delays for existing positions. |
| **Change Policy** | Owner-only, capped | Re-authorization preserves the stored lock. `setPoolLockBlocks` is the only mutation path; changes apply to existing positions when removed. |
| **Position Key** | `keccak256(sender, poolId, tickLower, tickUpper, salt)` | Uses callback `sender` and `salt = bytes32(tokenId)` from canonical `PositionManager`. |

**Why not a uniform 50-block lock?** One block already stops atomic flash-loan JIT because the loan must be repaid in the same transaction. A capital-backed JIT bot needs no loan: it adds in block $N$, captures a predictable swap in $N+1$, and removes in $N+1$. On a volatile pair the 12-second price risk is the defense; on a stable pair it is negligible, so stable pairs need the 100-block lock. A uniform 50 would over-lock honest volatile LPs and still be too short for stable pairs on fast L2s. Block time varies by chain, so the lock is specified per pool at admission.

**Stable pool lock policy:** Governance must retain the documented 100-block stable-pool lock and review any change. See [FINDINGS.md](FINDINGS.md) for the associated disposition.

---

## 5. Curation Quests & Rebalancing (Engine 4)

| Parameter | Value | Description |
|---|---|---|
| **Curator Target Cooldown** | `30 minutes` | Minimum elapsed time before a curator can update `targetTick[poolId]`. |
| **Max Slew Rate** | `500 ticks` | Maximum tick delta allowed per target adjustment. |
| **Quest TWAP Period** | `1800 seconds` | 30-minute time-weighted average tick used for directional intent. |
| **TWAP Write Interval** | `60 seconds` | At most one observation stored per pool per minute. |
| **TWAP Ring Size** | `32 observations` | Stored at most once per minute; full-window eligibility depends on the oldest retained observation, not merely elapsed time since authorization. |
| **Quest Bootstrapping Lock** | `1800 seconds` | Quests strictly gated until `hasTwapWindow(poolId)` is true (full 30-minute history). Blocks spot-tick manipulation on first swaps. |
| **Quest Directional Intent** | Intent-based | Evaluated in `beforeSwap`: qualifies if the swap moves the 30-minute TWAP toward `targetTick[poolId]`. |
| **Quest Rewards** | `2x Pity` + `-500 bps Epic Threshold` | Applied to qualifying trades for that swap only. |

---

## 6. Gacha Tiers, Pity & Solvency Rules (Engine 5)

### Base Tier Distribution (0 to 9999 roll)
| Tier | Roll Range | Base Probability | Payout Formula |
|---|---|---|---|
| **Common** | `0000 – 7499` | 75.0% | $0.00 cash + XP / streak progression. |
| **Rare** | `7500 – 9489` | 19.9% (min 4.9%) | 50% of the marked surcharge (`0.5 * surchargeUsdc`). |
| **Epic** | `9490 – 9989` | 5.0% (max 20.0%) | 8.5× marked surcharge refund ceiling, pity-scaled (`M(t)`) and capped at 500 USDC. |
| **Legendary** | `9990 – 9999` | 0.1% | `min(0.25 * vaultBalance, 100 * feeUsdc)`. |

### Pity and Streak Threshold Floor Clamping
- **Accounting recovery:** After a ledger failure, hook governance may install a previously unused ledger bound to the same custody. Old LP credits are not restored; existing positions are lazily tracked at their actual liquidity with zero credit, and new eligible additions accrue at the replacement ledger’s configured rate. Swap pity and principal are separate.
Current accepted and unresolved issues: [FINDINGS.md](FINDINGS.md).
- Pity increment: `min(pity + (volume / BASE_VOLUME_UNIT), 20)`.
- Liquidity-backed pity is tracked separately in 18-decimal points. A pool's points-per-dollar rate defaults to zero; an enabled rate applies only to subsequently added eligible liquidity. LP and swap pity are combined under the existing 20-point cap when calculating a roll.
- LP credit requires the added position to contain the current tick, a full 1,800-second target-pool TWAP window, and a target spot tick within 100 ticks of that TWAP. Existing pool and benchmark admission requirements remain in force.
- Withdrawing liquidity debits the position's credited LP points in proportion to the liquidity removed, rounded up. Moving out of range and resolving a roll do not erase the remaining LP bonus. Governance may pause bonuses or reset a pool's credit epoch.
- Total threshold shift = `(pity * 25) + streakBonus + questBonus`.
- **Threshold Clamping Floor:** `max(7990, 9490 - totalShift)`:
  - Maximum shift allowed is **1,500 bps**.
  - Clamping at `7990` guarantees that the **Rare tier range `[7500, 7989]` (4.9%) is never swallowed**.
  - Epic tier probability can reach **20.0%** at the 7990 floor, not 14.9%. A flat 8.5x refund at 20% odds is strictly positive-EV (`E[Payout] = 1.80x surcharge`). LootJar therefore applies Option B **pity-adjusted Epic multiplier**:
    $$M(t) = \frac{17990 - t}{2 \cdot (9990 - t)}$$
    where `t` is the effective Epic threshold. `M(9490) = 8.5x`, `M(8990) = 4.5x`, and `M(7990) = 2.5x`. Assuming uniformly distributed outcomes, the theoretical expected payout is at most **0.6245 × the marked surcharge** at every threshold; payout caps, vault balance, and integer rounding can lower it. If the USDC actually received equals that marked value, 70% allocated to the vault exceeds this upper bound by 7.55 percentage points. This is not a guaranteed realized margin.

### Revenue and reward funding

Let `S` be the sum of marked-USDC surcharge values used for eligible rewards, and `R` the USDC actually received and synchronized from the corresponding surcharge assets. Assuming uniform roll outcomes, the uncapped expected payout is at most `0.6245 * S`, while the vault allocation is `0.70 * R`. Before other costs and subject to integer rounding, the vault allocation exceeds the conservative expected-payout upper bound when `R / S > 0.6245 / 0.70`, approximately **89.2143%**. This is a sufficient condition against that bound, not a necessary condition for profitability when actual expected payouts are lower. It is an aggregate model, not an enforced per-release guarantee. The 30% LP reserve is a separate allocation; a remaining vault balance is not automatically withdrawable business profit.

Actual TokenJar clearances, external token prices, selection of released assets, operating costs, and pool admission evidence determine realized economics. `syncUsdc` also counts direct transfers, so its total alone is not proof of surcharge revenue. The contract caps each credited payout to the available vault, which protects accounting but can reduce a user's payout when the vault is underfunded. See [FINDINGS.md](FINDINGS.md) for operational pricing and clearance risks.

- A swap with zero marked surcharge produces zero cash payout, though other eligibility rules still apply.
- The pity-adjusted Epic multiplier is mandatory; caps and rounding can reduce expected payout below the theoretical bound.

---

## 7. Security, Access Control & Uniswap v4 Callbacks

| Function | Access Control | Invariant / Guard |
|---|---|---|
| `beforeInitialize` | `onlyPoolManager` + owner | Reverts with `Unauthorized()` unless the callback sender is the hook owner, and with `PoolNotAuthorized()` unless the pool was registered via `authorizePool()`. Prevents a third party from front-running an authorized empty pool and choosing its opening price. |
| `beforeSwap` | `onlyPoolManager` | Verifies pool authorization, snapshots the pre-swap price, sets the reward-eligibility flag and carries the block volume into transient storage. Reward eligibility does not gate tax. |
| `afterSwap` | `onlyPoolManager` | Meters the actual executed delta, advances `blockVolume`, takes 100% of the surcharge via `poolManager.take()` to `tokenJar`, then processes rewards only if the reward route is liquid. Depth/impact zero the reward/cash basis only. |
| `claimRoll` | Permissionless | All eligible swaps commit in block $N$; anyone can resolve a roll in $N+1$..$N+256$ using `blockhash(N)`. This prevents atomic revert-grinding, but block producers can influence block hashes and unclaimed rolls expire. |
| `beforeAddLiquidity` | `onlyPoolManager` | Records `depositBlock = block.number`. |
| `beforeRemoveLiquidity` | `onlyPoolManager` | Enforces `block.number >= depositBlock + lockBlocks`. |
| `authorizePool` | `onlyOwner` | Registers pool, validates `key.hooks == address(this)`, the dynamic fee flag, the initial target tick against Uniswap's tick bounds, and an explicit `lockBlocks` in `[1, 1_000]`. A fresh pool stores 1 (volatile) or 100 (stable); re-authorization preserves it. |
| `setPoolLockBlocks` | `onlyOwner` | Requires an authorized pool and a lock in `[1, 1_000]`. Capped at `MAX_LOCK_BLOCKS` so the owner cannot freeze LPs indefinitely. |
| `setTargetTick` | `onlyCurator` | Enforces Uniswap's tick bounds, the 30-minute cooldown and 500-tick maximum slew rate. |
| `hasTwapWindow` | View | True when the oldest retained observation is at least 1,800 seconds old; the oracle is seeded at initialization. |
| `donateLpReserve` | `onlyOwner` | Requires an authorized USDC-paired pool using this hook; can spend only LP reserve not held for tracked sale budgets. |
| `donateTrackedLpReserve` | `onlyOwner` | Consumes selected released pool contributions and sale budget, and donates atomically; failed donations roll back consumption. |
| `SurchargeAccounting.forfeit` | Hook owner | Retires selected released records; when no records remain, unused sale budget becomes unreserved. |
| `syncUsdc` | Permissionless | Inflow accounting: 70% to `lootVaultUsdc` (gacha prizes), 30% to `curatedLpReserveUsdc` (LP bonus yield). |
| `claimUsdc` | `nonReentrant` | Users withdraw their accrued `claimableUsdc`. |

### 7.1 Pool Admission & Initialization Policy (Admin-Reviewed)

`authorizePool` is `onlyOwner`; there is no permissionless pool creation. The admin will only initialize a pool after a review. The admission policy is a security control, not an operational convenience:

1. **Asset review:** only assets with real external value and a credible price/liquidity source are admitted. Junk, illiquid, or attacker-controlled tokens are rejected.
2. **Price review:** the pool is initialized at a sane price, with an independent external reference available for review.
3. **Depth review:** the pool is seeded with materially more than the code's `MIN_POOL_USD_DEPTH` ($50k USDC-side). Depth should be assessed over a price band, not only raw active liquidity.
4. **Admin initialization and deep seeding:** `beforeInitialize` only accepts the hook owner, so a third party cannot initialize an authorized empty pool. The owner must still initialize the reviewed pool and seed deep liquidity in one atomic batch (or private bundle) before rewards are enabled. Do not leave an authorized pool uninitialized or unseeded. An attacker must not be the first/dominant LP of a reviewed, admin-initialized pool.
5. **Monitoring:** admitted pools remain deep and attacker-uncontrolled. A pool that later becomes shallow is a changed risk state.

**Admission record (required):** asset identity, external price/liquidity source, measured depth over a price band, pool key, initialization transaction, seed-liquidity transaction, reviewer/date, and monitoring owner. The record is part of the security evidence for pool admission.

Current accepted and unresolved issues: [FINDINGS.md](FINDINGS.md).

### 7.2 Tier 2/3 Benchmark Admission Policy (Admin-Reviewed)

Tier 2/3 pools have no USDC; the hook values them from a registered benchmark. `setPoolPricing` is `onlyOwner`, takes both the target and benchmark `PoolKey`, and rejects a base token that is not in the target pool or a `baseTokenIndex` that does not point at the base-token side of the benchmark. A route is admitted only after review:

1. **Composition:** the benchmark must contain the configured base token on the correct side. Tier 2 uses a `baseToken/USDC` benchmark; Tier 3 uses a `baseToken/WETH` benchmark plus the canonical WETH/USDC pool registered via `setWethUsdcPool`.
2. **USD depth over a price band:** the code's `MIN_BENCHMARK_LIQUIDITY` is raw `L`, not USD depth. The review must measure real depth over the active band; daily volume is not a depth test.
3. **Price impact:** measure the cost to move the benchmark enough to distort the tax.
4. **Monitoring and re-review:** a benchmark that later becomes thin is a changed risk state. Re-review before changing a route or enabling Tier 2/3 cash rewards.

**Benchmark admission record (required):** target pool, tier, base token/side, benchmark pool key/id, both legs for Tier 3, USD depth measurement, price-impact measurement, reviewer/date, and monitoring owner.

Current accepted and unresolved issues: [FINDINGS.md](FINDINGS.md).
