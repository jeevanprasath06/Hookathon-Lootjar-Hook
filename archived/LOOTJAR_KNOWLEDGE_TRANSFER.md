# Knowledge Transfer & Project Brief: `LootJar` (Uniswap v4 Hook)

> [!WARNING]
> **DEPRECATED / HISTORICAL BRIEF:** This document is an early conceptual brief.
> The authoritative single source of truth for all parameters, math, and architecture is:
> - [`PARAMETERS.md`](file:///home/sparkout/Hook/docs/PARAMETERS.md) (Canonical Parameters)
> - [`lootjar_confirmed_project_flow.md`](file:///home/sparkout/Hook/docs/lootjar_confirmed_project_flow.md) (Confirmed Execution Flow)
> - [`LOOTJAR_SPEC.md`](file:///home/sparkout/Hook/docs/LOOTJAR_SPEC.md) (Master Specification)
> - [`modules/`](file:///home/sparkout/Hook/modules/) (Modular Architecture)

---

## 1. Executive Summary & Brand Identity
* **Name:** `LootJar` (Contract: `LootJarHook.sol`)
* **Core Tagline:** *"Predators fund the vault. Curators direct the flow. Your streak decides your luck."*
* **What It Is:** An institutional-grade, self-balancing Uniswap v4 Hook that internalizes predatory MEV (latency arbitrage and JIT liquidity), sweeps multi-asset fees into clean USDC via Uniswap’s official Token Jar (TJAR), crowdsources pool rebalancing to retail swappers via gamified quests, and drives unprecedented user retention using volume-weighted pity timers and Duolingo-style streak wipes.
* **Dual-Track Hackathon Positioning:**
  * **Themed Track (Active Management & Curation):** Eliminates the #1 cost in concentrated liquidity management—rebalancing gas and adverse selection—by converting retail traders into zero-gas decentralized rebalancers, protected by an Anti-JIT shield and funded by a 30% MEV yield stream.
  * **Off-Themed Track (Gamified Retentive Trading & MEV Internalization):** Features on-chain gacha boxes, volume-weighted pity timers, clean USDC jackpots, and streak loss aversion, 100% funded by captured bot revenue rather than inflationary tokens.

---

## 2. The 5 Core Engines

### Engine 1: Top-of-Block Exponential Volume-Decay MEV Surcharge (Swap Shield)
* **Problem:** Stale AMM quotes at the start of a block are exploited by CEX-DEX latency arbitrageurs ($500M+/yr LVR). Searchers pay block builders out-of-band via `block.coinbase.transfer()`, bypassing gas price checks.
* **Mechanism:** The first trade in a block pays a peak surcharge (up to 3.30%) that decays exponentially as cumulative intra-block volume increases:
  $$\Delta \text{Fee} = \frac{s_{\max} \cdot V_0}{\ln 2} \left(2^{-v_1 / V_0} - 2^{-v_2 / V_0}\right)$$
* **Implementation:** 
  * Tracked via persistent per-pool storage `poolState[poolId].blockVolume` (reset once per block).
  * In `beforeSwap`: Calculates surcharge via continuous integral, overrides dynamic fee to LPs (`baseFee = 30 bps`).
  * In `afterSwap`: Calculates surcharge delta and settles directly to `TokenJar` via `poolManager.take()`.

### Engine 2: Anti-JIT Liquidity Defense (The LP Shield)
* **Problem:** Just-In-Time (JIT) bots sandwich retail swaps by injecting hyper-concentrated liquidity right before a swap and pulling it right after, stealing 90%+ of honest LP fees with zero price risk.
* **Mechanism:** Enforces a strict 1-block lockup on all liquidity modifications (configurable multi-block for correlated stable pairs).
* **Implementation:**
  * Position ID: `bytes32 posId = keccak256(abi.encode(sender, poolId, tickLower, tickUpper, salt))`.
  * In `beforeAddLiquidity`: Record `depositBlock[posId] = uint32(block.number)`.
  * In `beforeRemoveLiquidity`: `require(block.number >= depositBlock[posId] + lockBlocks, "SameBlockJitDisallowed")`.
  * Completely destroys JIT bots and flash-loan-funded JIT attacks because flash loans must be repaid in the same block.

### Engine 3: Uniswap Token Jar (TJAR) Multi-Asset Consolidation Hub
* **Problem:** Surcharges across diverse pools accumulate in fragmented, volatile tokens (PEPE, WETH, UNI, ARB, SHIB).
* **Mechanism:** Integrates Uniswap’s official `TokenJar.sol` + `ExchangeReleaser.sol` (`github.com/Uniswap/tjar`).
* **Architecture:** A **Single Unified Token Jar** across all LootJar pools.
  * All pools dump their multi-token surcharges into the central `TokenJar`.
  * External searchers monitor the jar. When accumulated assets exceed the posted threshold (e.g., **500 USDC**), searchers compete in priority gas auctions to deposit **500 clean USDC** into the Hook contract to sweep the mixed tokens.
* **Dual-Vault 70 / 30 Split:**
  * **70% ($350 USDC):** Directly credited to `lootVaultUsdc` (funding retail jackpots and fee refunds).
  * **30% ($150 USDC):** Credited to `curatedLpReserveUsdc`. For USDC pairs, the hook calls native `poolManager.donate()`, auto-compounding yield directly into in-range LPs.

### Engine 4: Active Management & Crowdsourced Rebalance Quests (Themed Engine)
* **Problem:** Active concentrated liquidity managers burn heavy gas rebalancing drifted positions.
* **Mechanism:** Curators broadcast an on-chain `targetTick`. Swappers whose trade moves the current tick closer to `targetTick` complete an **Active Rebalance Quest**.
* **Reward:** Rebalancing swappers receive **$2\times$ Pity Points** and **+500 bps Epic Gacha Odds**.
* **Autonomous Execution:** The curator update enforces a 30-minute timestamp cooldown (`block.timestamp >= lastRebalanceTime + 30 minutes`) and a 500-tick slew bound.
* **Spot Tick Evaluation:** Uses `StateLibrary.getSlot0(poolManager, poolId)`.

### Engine 5: Gacha Mystery Box, Volume Pity Timer & Streak-as-Odds (Retention Engine)
* **Gacha Tier Matrix:**
  * **Common (75.0%):** 0 cash payout, volume-weighted pity points added, XP +1.
  * **Rare (20.0% base, min 5.0%):** 50% swap fee rebate in USDC (`0.5 * feeUsdc`).
  * **Epic (4.9% base, max 14.9%):** 10× swap fee refund in USDC (`min(10 * feeUsdc, 500 USDC)`); resets pity.
  * **Legendary (0.1% base):** Grand Jackpot = 25% of current `lootVaultUsdc` (capped at `min(0.25 * vault, 100 * feeUsdc)`).
* **Volume-Weighted Pity Timer:** 
  $$\Delta\text{pity} = \frac{\text{swapVolume}}{\text{BASE\_UNIT}} \quad (\text{BASE\_UNIT} = 30 \times 10^6 \text{ USDC})$$
  * $\text{EffectiveEpicThreshold} = \max(7990, \; 9490 - \text{totalShift})$. Clamping at 7990 guarantees that the Rare tier is never swallowed.
  * At 20 pity points, Epic probability reaches 10% (up to 14.9% with streak/quest).
* **Streak-as-Odds Loyalty Ladder:**
  * Day 1: 1.0× pity, base odds.
  * Day 7 (Week 1): −300 Epic threshold, 1.3× Legendary odds, 1.25× pity rate.
  * Day 30 (Month 1): −1000 Epic threshold, 2.0× Legendary odds, 2.0× pity rate.
  * Day 60+ (God Tier): −1200 Epic threshold, 2.5× Legendary odds, 2.5× pity rate.
* **The Daily Streak Wipe (Loss Aversion):**
  * If `currentDay > lastActiveDay + 1`: `streakCount = 1`, `pityCounter = 0`, `oddsBonusBps = 0` (only resets on authenticated user swaps).

---

## 3. Key Economic & Solvency Invariants
1. **Mathematical Solvency Invariant:** Cumulative cash payouts $\le 0.70 \times \text{Surcharge}$. A single jackpot is capped at $25\%$ of current vault balance.
2. **Flash Loan Immunity:** Round-trip flash loan attacks face strictly negative expected value ($-EV$); flash loan JIT is blocked by the anti-JIT lock.

---

## 4. Hook Permissions & Callbacks
* **CREATE2 Hook Flags:**
  `BEFORE_INITIALIZE | BEFORE_SWAP | AFTER_SWAP | AFTER_SWAP_RETURNS_DELTA | BEFORE_ADD_LIQUIDITY | BEFORE_REMOVE_LIQUIDITY` (`0x2AC4`)
* Callbacks are strictly protected with `onlyPoolManager`.
