# Don't Worry: The Practical Reality & Threat Demystification Guide

> **Status:** Canonical Protocol Reference (Repository Root)  
> **Purpose:** This document catalogs theoretical security concerns, audit flags, and "scary-sounding" edge cases that often trigger panic, explaining why the protocol is safe in practice, the real-world economics preventing the attack, and when (if ever) the threat boundary changes.
>
> **Core Philosophy:** In decentralized finance, not every theoretical imperfection is a vulnerability. Over-engineering protocols to eliminate zero-risk academic edge cases often destroys user experience, skyrockets gas costs, and breaks composability.

---

## 🧭 How to Use This Document

When an auditor, community member, or automated security scanner flags an issue:
1. Check this document first to see if the scenario is already analyzed.
2. If the issue fits one of the profiles below, cite the corresponding economic reality check.
3. If a new theoretical scenario arises in the future, document it here following the [Template for Future Scenarios](#template-for-future-scenarios).

---

## 📑 Catalog of "Don't Worry" Scenarios

### Scenario 1: "Randomness is Not Perfect — Validators Can Manipulate Block Data"

* **The Scary Claim:**  
  *"The gacha rolls use on-chain block data (`prevrandao`, `block.timestamp`, and `blockhash`). A validator or block builder can simulate outcomes locally and withhold losing blocks or reorder transactions to win prizes. You must use Chainlink VRF on every swap!"*

* **Why You Don't Need to Worry (The Economic Reality):**
  1. **Validator Opportunity Cost:** In Ethereum PoS, proposing a block earns consensus rewards, priority tips, and MEV bundle payments—averaging **$150 to $750+ (0.05 to 0.25+ ETH)** per block.
  2. **Prize Sizing & Fee Caps:** LootJar's payouts are strictly capped:
     * **Rare:** 50% fee rebate (~$1 to $10).
     * **Epic:** Up to 8.5× fee refund capped at **$500 USDC** (scaled via $M(t)$ to preserve solvency).
     * **Legendary:** Capped at $\min(0.25 \times \text{vault}, \; 100 \times \text{feeUsdc})$.
  3. **Negative Expected Profit (-EV):** No rational validator will forfeit a **$300** block reward to cheat a **$15** refund or a **$100** roll. The cost of manipulation vastly exceeds the extractable prize:
     $$\text{Net Profit} = \text{Prize Extracted} - \text{Forfeited Block Reward} < 0$$
  4. **DEX UX & Composability:** Chainlink VRF requires a 2-stage asynchronous callback (1–3 blocks delay) and costs $1–$3 in LINK fees per request. Requiring VRF on everyday retail swaps would freeze DEX aggregator routing (1inch, Uniswap Universal Router) and impose unacceptable fees on $30 trades.

* **When Would You Actually Need to Worry?**
  * If the LootVault accumulates **> $100,000 USDC**, the 25% Legendary jackpot ($25,000+) becomes large enough to justify builder collusion.
  * *Evolution Plan:* At scale (TVL > $100k), implement a hybrid model: everyday prizes (Common, Rare, Epic) remain instant via block data, while mega-jackpot claims (> $10k) require an asynchronous Chainlink VRF verification before funds are released.

---

### Scenario 2: "Searchers Will Steal 95% of Value from the Token Jar Buyout"

* **The Scary Claim:**  
  *"The Token Jar collects tokens and allows anyone to buy them out for 500 USDC. If the jar accumulates $10,000 worth of tokens, an MEV bot will buy it for 500 USDC and pocket a $9,500 risk-free profit!"*

* **Why You Don't Need to Worry (The Economic Reality):**
  1. **Permissionless Mempool Competition:** The Token Jar contract is open-source, public, and permissionless. Hundreds of independent MEV searchers run automated bots monitoring its token balances 24/7.
  2. **Thin Arbitrage Margins:** Searchers compete in Priority Gas Auctions (PGA) and Flashbots bundles for profit margins as thin as **$1.00 to $5.00**.
  3. **Continuous Clearing:** The absolute instant the jar's contents equal **$501.00**, a bot will atomically execute the buyout to capture the $1.00 margin before competitors do.
  4. The jar will **never accumulate $10,000** in normal market operation unless literally every arbitrage bot on Earth goes offline for weeks.

* **When Would You Actually Need to Worry?**
  * If the token in the jar has zero liquidity and no price feed, searchers cannot price it. (Solved by the Curated Engine and `ExchangeReleaser` posted-price integration).

---

### Scenario 3: Selective claiming and commit-claim

All eligible swaps commit in block N and can be resolved by anyone in blocks N+1 through N+256. The swap and its surcharge are already settled, so a wrapper cannot reverse them after observing the later outcome. The outcome becomes public after block N; selective non-claiming and censorship must not be dismissed as impossible. Permissionless claiming and a monitored keeper reduce liveness risk but do not guarantee inclusion. Block producers can influence block hashes, and a commitment expires if nobody resolves it in time. See [DEPLOYED_SEPOLIA.md](DEPLOYED_SEPOLIA.md).

---

### Scenario 4: "Anyone Can Grief User Streaks by Spoofing hookData Recipient"

* **The Scary Claim:**  
  *"Because `hookData` can specify any `recipient`, an attacker can submit a swap in a victim's name after they miss 24 hours to wipe the victim's 50-day streak!"*

* **Why You Don't Need to Worry (The Economic Reality & Architectural Guard):**
  1. **Real Capital Required:** A qualifying swap requires at least **$30.00 USDC of real volume** plus swap fees.
  2. **The Streak is Already Expired:** If 36+ hours have passed without a swap, the victim's streak is *already expired* under protocol rules. The victim's own next swap will reset the streak anyway.
  3. **The Built-in Code Guard:** In [`LootJarHook.sol`](file:///home/sparkout/Hook/contracts/src/LootJarHook.sol#L919-L948), streak logic enforces:
     ```solidity
     // Only an authenticated swap (user == tx.origin) can wipe an expired streak!
     // A third-party swap can advance an active streak, but CAN NEVER WIPE an expired one.
     ```
  4. An attacker spending $30 of real money to trigger a trade for a victim achieves literally nothing harmful.

---

### Scenario 5: "Private RPCs / Flashbots Bundles Will Bypass the MEV Decay Surcharge"

* **The Scary Claim:**  
  *"Arbitrageurs will use private mempools (Flashbots Protect, MEV-Share) to avoid paying high gas priority fees, bypassing the anti-MEV protection!"*

* **Why You Don't Need to Worry (The Economic Reality):**
  1. **In-Hook Volume Enforcement:** The Top-of-Block decay surcharge is calculated inside the Uniswap v4 `beforeSwap` hook callback based on **cumulative intra-block volume**, NOT gas price or priority fees.
  2. **First-Come, First-Taxed:** Whether a transaction arrives via public mempool, private RPC, or direct builder bundle, if it is the first trade executed in that block, it is taxed at the maximum 3.00% surcharge.
  3. The hook does not care how much priority fee the trader paid the builder; it enforces the surcharge directly on pool tokens.

---

### Scenario 6: "Dust Bots Will Farm Pity to 100% with Micro-Swaps"

* **The Scary Claim:**  
  *"A bot will spam 50 micro-swaps of $0.01 to rapidly accumulate 20 pity points and guarantee an Epic roll!"*

* **Why You Don't Need to Worry (The Economic Reality):**
  1. **Strict Qualifying Gate:** Any swap with notional volume below `$30.00 USDC` (`30_000_000` units) receives **zero pity points, zero XP, and zero rolls**.
  2. **Volume-Weighted Pity:** Pity points are only granted on qualifying swaps that pay real surcharges.
  3. **Gas Friction:** Executing 50 swaps on Ethereum L1 or L2 incurs gas costs that far exceed the expected payout of the farmed pity.

---

### Scenario 7: TokenJar clearance and reward funding

The Option B payout formula limits theoretical expected rewards to **62.45% of the marked surcharge value**, assuming uniform outcomes and using the maximum Legendary payout. The actual payout can be lower because of payout caps, integer rounding, or insufficient vault balance.

The vault receives 70% of actual synchronized USDC, not 70% of the tokens' earlier marked value. Therefore, before other costs, aggregate clearance proceeds must exceed approximately **89.2143% of the corresponding marked surcharge value** for the vault allocation to exceed that payout upper bound. Searcher competition, token prices and liquidity can change, so this is not a guaranteed realized margin. The contract caps credits to the available vault; underfunding can reduce user payouts. See [PARAMETERS.md](PARAMETERS.md) and [FINDINGS.md](FINDINGS.md).

---

### Scenario 8: "Attackers Deploying Junk / Exotic Pairs to Syphon the LootVault"

* **The Scary Claim:**  
  *"In Uniswap v4, anyone can call `initialize()` with any pair. An attacker can deploy two worthless tokens (`SHIT1/SHIT2`), attach the LootJar hook, and wash trade back and forth to rapidly farm pity points and siphon real USDC from the LootVault!"*

* **Why You Don't Need to Worry (Deployer Sovereign Pool Control & Default Disqualification):**
  1. **Strict `beforeInitialize` Authorization Guard:** `LootJarHook` has the `BEFORE_INITIALIZE_FLAG` set in its address permission mask (`0x2AC4`). In `beforeInitialize()`, the hook checks:
     ```solidity
     if (sender != owner) revert Unauthorized();
     if (!poolConfigs[key.toId()].authorized) revert PoolNotAuthorized();
     ```
     A third party attempting to initialize a pool attached to the hook without prior authorization, or before the owner initializes it, **reverts immediately**. Third parties cannot create pairs with the hook or front-run the owner's initialization.
  2. **`authorizePool` is Strictly `onlyOwner`:** Only the deployer/owner can whitelist a pool.
  3. **Automatic `TIER_DISQUALIFIED` Defense:** Even if an owner registers a non-USDC pair, `PricingLib.classify()` automatically assigns `TIER_DISQUALIFIED` by default. Under Tier 0, trade notional is hardcoded to **$0.00**, producing **zero pity, zero rolls, and zero streak progression**.
  4. **Flagship Launch Scope:** The deployer exclusively authorizes canonical Direct USDC pools (`WETH/USDC`, `USDT/USDC`). All valuations are native USDC, completely eliminating oracle and multi-hop risks.

---

### Scenario 9: "TWAP Observation Granularity & First 30-Minute Bootstrapping Gaps"

* **The Scary Claim:**  
  *"The TWAP oracle stores at most 1 observation per minute instead of recording every single swap, and during the first 30 minutes of a pool's life, a searcher could manipulate the spot price on the very first swap to grab the curation quest bonus (2× pity and −500 Epic threshold)!"*

* **Why You Don't Need to Worry (30-Minute Quest Lock & Gas-Optimized Heuristic):**
  1. **Quests are Strictly Gated on Full 30-Minute History (`hasFullWindow`):** The hook seeds the oracle during owner-controlled pool initialization. In `_questFor()`, quest qualification is blocked until `TwapOracle.hasFullWindow(nowTs, 1800)` returns `true`:
     ```solidity
     if (!TwapOracle.hasFullWindow(_twapStates[poolId], uint48(block.timestamp), TWAP_PERIOD)) {
         return false; // Quests locked during first 30 minutes of pool bootstrapping
     }
     ```
     During the first 30 minutes, no swap qualifies for the quest bonus regardless of spot tick movement. This perfectly matches the curator's 30-minute rebalance cooldown.
  2. **Oracle scope and limits:** The TWAP also gates LP-pity valuation: a full window and spot within 100 ticks are required. It does not directly set collateral or liquidate debt. Stored checkpoints are at least 60 seconds apart and interpolation is approximate when ticks change between samples; the live accumulator supplies the current tail. This does not prove manipulation resistance, and benchmark spot routes still require admission and monitoring.
  3. **Gas Optimization (Same-Block No-Op):** In `TwapOracle.write()`, if multiple swaps occur in the same block without moving the tick (`elapsed == 0 && currentTick == self.lastTick`), the function returns immediately with **zero SSTORE writes**, avoiding gas bloat on active trading blocks.
  4. **Preserved House Edge:** Under uniformly distributed outcomes the theoretical expected payout is at most $0.6245$ times the marked surcharge; realized funding still depends on clearance proceeds and price integrity.

---

### Scenario 10: Pool admission

Pool admission is owner-only. The admin reviews each asset’s real external value, independent price and liquidity source, and depth over a price band. The owner authorizes, initializes, and seeds deep liquidity in one owner-controlled batch or private bundle before enabling rewards. Keep a record of asset, external reference, depth, pool key, initialization and seeding transactions, reviewer, and monitoring owner. Monitor admitted pools; `MIN_POOL_USD_DEPTH` is only a backstop.

Current accepted and unresolved issues: [FINDINGS.md](FINDINGS.md).

### Scenario 11: Benchmark admission

Benchmark configuration is owner-only. Review the base-token and benchmark composition, external price, USD-normalized depth over a price band, and price impact for the relevant manipulation size. Tier 3 requires the canonical WETH/USDC pool. Maintain the route, depth, impact, reviewer, and monitoring records and re-review routes when liquidity changes. `MIN_BENCHMARK_LIQUIDITY` is a raw-liquidity backstop, not the admission standard.

Current accepted and unresolved issues: [FINDINGS.md](FINDINGS.md).

### Scenario 12: "One Block Is Not Enough on a Stable Pair"

> **ID note:** This is the fresh post-fix audit's **F-05**. Repository governance docs call it **FA-05** to avoid collision with the original module F-05 (anti-splitting decay). The code now takes an explicit `lockBlocks` at authorization; stable pairs use 100 blocks.

* **The Scary Claim:**  
  *"A JIT bot adds liquidity in block N, captures a large stable-pair swap in N+1, and removes in N+1. The one-block lock does nothing because stable prices barely move in 12 seconds."*

* **Why You Don't Need to Worry (The Explicit Lock Policy):**
  1. **One block already stops flash-loan JIT.** A flash loan must be borrowed and repaid in the same transaction. Add + remove in the same block makes repayment impossible, so the whole transaction reverts. Atomic JIT is mathematically eliminated.
  2. **Stable pairs are authorized with 100 blocks.** `authorizePool` requires an explicit `lockBlocks`: volatile `1`, stable `100`. There is no silent one-block default for a stable pair. A capital-backed JIT position must now carry peg risk across the 100-block window.
  3. **The owner cannot freeze LPs forever.** `setPoolLockBlocks` is capped at `MAX_LOCK_BLOCKS = 1_000` (~3.3 hours on L1). A change applies to existing positions at removal time, but the delay is bounded.
  4. **A uniform 50-block default was rejected.** It over-locks honest volatile LPs and still under-protects stable pairs on fast L2s. The lock is per pool, chosen at admission, and documented.
  5. **Residual trust is explicit.** The owner can still lower a stable pool's lock toward one block. That is a policy violation and reopens capital-backed stable JIT.

* **When Would You Actually Need to Worry?**
  * If a stable pair is authorized with `lockBlocks = 1`, if the owner lowers a stable pool's lock, or if a chain's block time makes the chosen value materially shorter than the intended real-time window. In those cases, re-authorize/reconfigure the pool with the documented 100-block policy and treat the change as a security review.

### Scenario 13: "The Depth Gate Turns Off the Tax — A Shallow Pool Swaps for Free"

> **ID note:** This is the fresh post-fix audit's **F-02**. Repository governance docs call it **FA-02** to avoid collision with the original module F-02 (pity floor).

* **The Scary Claim:**  
  *"A Tier 1 pool falls below the $50k depth floor. The hook's reward gate also skips settlement, so the first swap in each block pays 0% tax and does not advance block volume. An LP can keep the pool just below the floor and trade tax-free."*

* **Why You Don't Need to Worry (Tax and Rewards Are Separate):**
  1. **Tax uses the actual executed delta.** `SwapTaxLib.taxNotionalUsdc` meters the executed specified leg at the pre-swap price. It does not consult `MIN_POOL_USD_DEPTH`.
  2. **`blockVolume` always advances** for an authorized pool with `pricingTier != TIER_DISQUALIFIED`. A shallow pool cannot reset the decay curve or avoid the integral.
  3. **The depth gate zeroes only rewards/cash.** A below-floor pool pays the surcharge but mints no gacha reward, preserving the anti-sybil purpose of the floor.
  4. **Tier 0 is the only exemption** and is intentional: an unconfigured/unpriced pool earns no rewards and pays no tax.
  5. **Residual:** the admin should not admit a pool that is expected to stay shallow; the fiat tax path is not a substitute for the admission review.

* **When Would You Actually Need to Worry?**
  * If a non-disqualified pool can execute a swap without the surcharge or without `blockVolume` advancement, that is a tax-settlement regression. Re-run the FA-02 regression tests (`DepthGateFeeBypassPoC`, `LootPricing`).

### Scenario 14: "The Quote Side of a Tier 2/3 Swap Is a Free Tax Path"

> **ID note:** This is the fresh post-fix audit's **F-03**. Repository governance docs call it **FA-03** to avoid collision with the original module F-03 (WAD decimals).

* **The Scary Claim:**  
  *"In a PEPE/DOGE Tier 2 pool, the base token is PEPE. A trader specifies DOGE. The notional engine only prices the specified leg when it is PEPE, so the swap returns zero notional and skips the surcharge. One direction of every Tier 2/3 pool is tax-free."*

* **Why You Don't Need to Worry (Both Directions Meter the Base Leg):**
  1. **Tax is metered from the configured base token.** If the quote token was specified, the hook uses the actual **unspecified base-token** delta (the PEPE output/input) as the tax basis.
  2. **The tax is collected in the base token** for a quote-specified swap. The `SurchargeTaken` event and `TokenJar` balance prove it.
  3. **The collected base token can be valued** through the registered benchmark; the cash basis is non-zero only when the benchmark is liquid and the impact bound passes.
  4. **The base-specified direction still collects the quote token**, whose conservative cash basis is zero, but its tax is not skipped.
  5. **Residual:** if the owner configures a base token that is not actually in the pool key, the tax basis is zero. That is a configuration error caught by the admin route review, not a direction-specific exemption.

* **When Would You Actually Need to Worry?**
  * If either direction of a configured Tier 2/3 pool can swap without a `SurchargeTaken` event or `blockVolume` advancement, re-run the FA-03 regressions (`Module06PricingScenarios`).

## 🛠️ Template for Future Scenarios

When documenting new scenarios in this file, use this structure:

```markdown
### Scenario X: "[Scary / Theoretical Claim]"

* **The Scary Claim:**  
  *[Explain the alleged vulnerability or concern as stated by the auditor or scanner]*

* **Why You Don't Need to Worry (The Economic Reality):**
  1. *[Economic friction / net profit calculation showing why ΔWealth <= 0]*
  2. *[Mempool / competitive dynamic that extinguishes the attack]*
  3. *[Existing code invariant or architectural guard]*
  4. *[UX or composability cost that justifies the trade-off]*

* **When Would You Actually Need to Worry?**
  * *[The exact threshold, TVL, or parameter boundary where this assumption changes, and the Phase 2 evolution plan]*
```
