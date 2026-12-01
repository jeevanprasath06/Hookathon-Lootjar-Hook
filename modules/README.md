# LootJar Modular Architecture & Threat Matrix Index

Welcome to the comprehensive modular architecture suite for **LootJar**, an autonomous Uniswap v4 hook that turns predatory MEV extraction into a crowdsourced rebalancing and retail loyalty flywheel.

---

## 📚 Complete Module Directory

| Module | Title | Primary Role & Track | Key Issues Solved |
|:---|:---|:---|:---|
| **[Module 00](file:///home/sparkout/Hook/modules/00_MASTER_ISSUES_AND_SOLUTIONS.md)** | **Master Issues, Invariants & Solutions** | Cross-cutting architecture, hook flags, storage layouts, interface map | Master issue-to-solution crosswalk (15 cross-cutting issues), universal solvency proof ($\sum \text{payouts} \le \text{vault}$), reentrancy defenses. |
| **[Module 01](file:///home/sparkout/Hook/modules/01_MODULE_TOP_OF_BLOCK_DECAY.md)** | **Top-of-Block Decay Surcharge** | The Swap Shield (LVR Mitigation) | EIP-1153 per-tx vs per-block storage correction, builder bribe immunity proof, dust trade clearing defense, exact-output notional derivation, tax/reward separation (FA-02/FA-03). |
| **[Module 02](file:///home/sparkout/Hook/modules/02_MODULE_ANTI_JIT_DEFENSE.md)** | **Anti-JIT Liquidity Defense** | The LP Shield (Liquidity Lock) | Explicit per-pool lock at authorization (1 volatile / 100 stable, capped at 1,000), flash-loan vs capital-backed JIT, PositionManager / UniversalRouter `positionId` hashing, position top-up tranches, L2 block reorg edge cases. |
| **[Module 03](file:///home/sparkout/Hook/modules/03_MODULE_TJAR_CONSOLIDATION.md)** | **TJAR Multi-Asset Fee Sweeper** | The Currency Engine | Local posted-price releaser, atomic USDC synchronization, 70/30 split, generation-based contribution and sale-budget tracking, and owner-directed donation to in-range liquidity. |
| **[Module 04](file:///home/sparkout/Hook/modules/04_MODULE_ACTIVE_CURATION_QUESTS.md)** | **Active Curation & Rebalance Quests** | The Themed Curator Engine | Automated smart contract (ALM) failure modes (keeper stalls in gas spikes, flash loan spot manipulation), 30-min geometric TWAP anchors, whipsaw dampening, zero fund custody proof. |
| **[Module 05](file:///home/sparkout/Hook/modules/05_MODULE_GACHA_PITY_STREAK.md)** | **Gacha, Pity Timer & Streak-as-Odds** | The Consumer Retention Engine | Later-block commit-claim using the fixed swap-block hash, dust griefing ($30 gate + volume-weighted pity), whale-split payout cap ($\min(0.25\times\text{vault}, 100\times\text{feeUsdc})$), back-to-back jackpot solvency recurrence ($V_n = 0.75^n V_0 > 0$), strict calendar day streak wipe. |
| **[Module 06](file:///home/sparkout/Hook/modules/06_MODULE_LIQUIDITY_GATED_PRICING.md)** | **Liquidity-Gated Valuation & Anti-Sybil** | The Pricing & Defense Engine | Wash-trade zero-reward disqualification on unanchored exotic pools (e.g. `PEPE/DOGE`), deterministic 3-tier routing hierarchy (`USDC` → `WETH` → `Disqualified`), Tier 2 vs Tier 3 benchmark routes, two-direction base-leg metering (FA-03), admin benchmark admission, raw-liquidity backstop. |

---

## 🎯 Quick Navigation Links
* Master Index: [00_MASTER_ISSUES_AND_SOLUTIONS.md](file:///home/sparkout/Hook/modules/00_MASTER_ISSUES_AND_SOLUTIONS.md)
* Module 01: [01_MODULE_TOP_OF_BLOCK_DECAY.md](file:///home/sparkout/Hook/modules/01_MODULE_TOP_OF_BLOCK_DECAY.md)
* Module 02: [02_MODULE_ANTI_JIT_DEFENSE.md](file:///home/sparkout/Hook/modules/02_MODULE_ANTI_JIT_DEFENSE.md)
* Module 03: [03_MODULE_TJAR_CONSOLIDATION.md](file:///home/sparkout/Hook/modules/03_MODULE_TJAR_CONSOLIDATION.md)
* Module 04: [04_MODULE_ACTIVE_CURATION_QUESTS.md](file:///home/sparkout/Hook/modules/04_MODULE_ACTIVE_CURATION_QUESTS.md)
* Module 05: [05_MODULE_GACHA_PITY_STREAK.md](file:///home/sparkout/Hook/modules/05_MODULE_GACHA_PITY_STREAK.md)
* Module 06: [06_MODULE_LIQUIDITY_GATED_PRICING.md](file:///home/sparkout/Hook/modules/06_MODULE_LIQUIDITY_GATED_PRICING.md)
