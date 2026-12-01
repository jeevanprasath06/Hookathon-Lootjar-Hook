# Implementation Plan: The Grand LootJar Architecture (LootJar + Top-of-Block + Anti-JIT + TJAR)

> [!WARNING]
> **ARCHIVED DESIGN LOG:** This document is an early decision log from the initial brainstorming phase.
> The authoritative single source of truth for all parameters, math, and architecture is:
> - [`PARAMETERS.md`](file:///home/sparkout/Hook/docs/PARAMETERS.md) (Canonical Parameters)
> - [`lootjar_confirmed_project_flow.md`](file:///home/sparkout/Hook/docs/lootjar_confirmed_project_flow.md) (Confirmed Execution Flow)
> - [`LOOTJAR_SPEC.md`](file:///home/sparkout/Hook/docs/LOOTJAR_SPEC.md) (Master Specification)
> - [`modules/`](file:///home/sparkout/Hook/modules/) (Modular Architecture)

## Goal Description

Unify the complete four-pillar architecture into [`LOOTJAR_SPEC.md`](file:///home/sparkout/Hook/docs/LOOTJAR_SPEC.md):
1. **Top-of-Block Volume-Decay MEV Surcharge (The Swap Shield)**: Internalizes latency arbitrage at the beginning of each block via continuous integral volume tracking.
2. **Anti-JIT Liquidity Defense (The LP Shield)**: Protects active curators and passive LPs from predatory Just-In-Time liquidity attacks by enforcing a hard revert lockup.
3. **Uniswap Token Jar (TJAR) Consolidation (The Currency Engine)**: Uses Uniswap's official `tjar` infrastructure to permissionlessly convert heterogeneous multi-token fee surcharges into clean, institutional-grade **USDC** via posted-price searcher clearances.
4. **Active Curation & Rebalance Quests (The Themed Curator Engine)**: Curators define target inventory ticks; swappers who rebalance the pool receive **$2\times$ Pity Points** and **+500 bps Epic Gacha Odds** (crowdsourcing zero-gas rebalancing).
5. **Gacha Mystery Box, Pity Timer & Streak-as-Odds (The Consumer Engine)**: Visceral retail retention engine paying fee rebates and clean USDC jackpots, where missing a day wipes all farmed odds.

---

## Closed Architectural Decisions

1. **Anti-JIT Fee Handling**:
   - **Decision: Hard Revert (`error SameBlockJitDisallowed()`)**.
   - Withdrawals in the same block as deposit strictly revert.
2. **Surcharge & Penalty Revenue Allocation**:
   - **70%** to `LootVault` (Clean USDC Jackpots & Swapper Fee Rebates).
   - **30%** to `CuratedLpReserve` (Clean USDC Yield streaming to active LPs as LVR/impermanent loss compensation).
3. **Hook Permission Bitmask**:
   - Address mined with: `BEFORE_SWAP | AFTER_SWAP | AFTER_SWAP_RETURNS_DELTA | BEFORE_ADD_LIQUIDITY | BEFORE_REMOVE_LIQUIDITY | BEFORE_INITIALIZE` (`0x2AC4`).
4. **Decay Volume Tracking**:
   - Persistent per-pool `blockVolume` in storage (reset per block), as EIP-1153 transient storage is per-transaction.
