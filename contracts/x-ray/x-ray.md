# X-Ray Report

> **Historical snapshot:** Descriptions and proposed fixes below reflect an earlier code version. Immediate-roll and `tx.origin` fallback proposals are superseded; all eligible swaps now use later-block commit-claim. For the current flow and deployment see [../../lootjar_confirmed_project_flow.md](../../docs/lootjar_confirmed_project_flow.md) and [../../DEPLOYED_SEPOLIA.md](../../docs/DEPLOYED_SEPOLIA.md). Historical audit findings are preserved and have not been revalidated by this notice.

> LootJar | 2,538 nSLOC | no commits (untracked workspace) | Foundry | 2026-11-27 (Post-Fix Full Re-Audit)

---

## 1. Protocol Overview

**What it does:** A Uniswap v4 hook that charges a top-of-block decay surcharge on swaps, routes the fee to a multi-asset TokenJar, splits cleared USDC 70/30 between a LootVault and an LP reserve, resolves gacha rewards for qualifying swaps, and provides liquidity-backed pity bonuses via position custody.

- **Users:** Swappers, LPs, gacha claimants, TJAR searchers, position custody depositors.
- **Core flow:** swap $\to$ hook tax $\to$ TokenJar $\to$ `syncUsdc` 70/30 $\to$ gacha credit $\to$ pull claim.
- **Key mechanism:** Dynamic-fee v4 hook with transient per-pool swap handoff; on-chain 30-minute TWAP for rebalance quests and LP valuation.
- **Token model:** Canonical 6-decimal USDC for vault accounting; surcharge collected in the swap's unspecified token; Tier 2/3 valued through registered benchmarks.
- **Admin model:** Immutable owner (production `SimpleMultisig`); per-pool curator for target-tick updates; TokenJar owner one-shot releaser lock, renounce only after lock.
- **Pity Custody model:** `LootPositionCustody` holds non-transferable `PositionManager` ERC-721 positions; in-range principal is valued in USDC via `LpPityValuator`; points accrue in `LpPityLedger` and persist across gacha roll resets.

For a visual overview, see [architecture.svg](architecture.svg).

### Contracts in Scope

| Subsystem | Key Contracts | nSLOC | Role |
|-----------|--------------|------:|------|
| **Hook** | `LootJarHook` | 954 | Callbacks, volume-decay surcharge, rewards, vault accounting |
| **Pity Custody** | `LootPositionCustody` | 234 | PositionManager ERC-721 custody, Permit2 integration |
| **LP Ledger** | `LpPityLedger` | 101 | Fractional LP pity credits, epoch isolation, rate management |
| **LP Valuator** | `LpPityValuator` | 93 | In-range principal valuation, 30-min TWAP + 100-tick spot guard |
| **LP Math** | `LpPityMath` | 24 | Round-down credit, round-up debit, 20-point pity cap integration |
| **Pricing** | `PricingLib`, `SwapTaxLib` | 377 | Executed tax basis, tiered USD notional, benchmark valuation |
| **Decay/Gacha** | `DecayMath`, `GachaEngine`, `LootVaultLib`, `DecayMathHelper` | 150 | Decay integral, Option B payout scaling ($M(t)$), tier resolution |
| **Anti-JIT** | `AntiJITLib` | 28 | Per-position block lockups |
| **TWAP** | `TwapOracle` | 118 | 30-minute average tick ring buffer & warmup gating |
| **TJAR** | `TokenJar`, `ExchangeReleaser` | 105 | Surcharge sink, posted-price release |
| **Access** | `SimpleMultisig` | 114 | N-of-M hook owner with threshold-gated batch execution |
| **Deploy** | `script/*.s.sol` | external | Ownership, pool authorization, initialization, seeding; production uses multisig batch |

---

### How It Fits Together

The hook never custodies swap output. It meters the executed delta, takes the surcharge directly from the PoolManager to the jar, and only then resolves a reward.

```text
User
 └─ PoolManager.swap
     ├─ LootJarHook.beforeSwap
     │   ├─ reset per-block decay if new block
     │   ├─ snapshot pre-swap sqrtPriceX96 (transient)
     │   └─ set rewardEligible (depth gate for Tier 1)
     ├─ PoolManager executes swap
     └─ LootJarHook.afterSwap
         ├─ _advanceVolume: actual executed delta → tax notional
         ├─ _settleFrame: impact gate for cash basis
         ├─ _settleSurcharge: take unspecified token → TokenJar
         ├─ fetch LP pity from pityCustody (if authenticated)
         ├─ calculate threshold: GachaEngine.effectiveEpicThreshold(effectivePity, streak, quest)
         ├─ if sender == tx.origin && sender.code.length == 0:
         │    └─ instant roll in afterSwap
         └─ else:
              └─ record 256-block commit-claim for contract swappers
```

```text
Position Custody
 └─ User → LootPositionCustody.openPosition(key, lower, upper, liquidity)
     ├─ transfer tokens via Permit2
     ├─ mint PositionManager NFT to custody
     ├─ LpPityValuator.quote: verify 30-min TWAP and |spot - twap| <= 100 ticks
     └─ LpPityLedger.recordAdd: credit points rounded down
```

```text
TokenJar
 └─ Searcher → ExchangeReleaser.release(nonce, assets, recipient, maxFee)
     ├─ nonce check/increment
     ├─ transfer fixed USDC threshold → hook
     └─ TokenJar.release(assets, recipient)
```

```text
Hook Vault Accounting
 └─ Anyone → LootJarHook.syncUsdc()
     ├─ read current hook USDC balance
     ├─ 70% → lootVaultUsdc (prizes)
     └─ 30% → curatedLpReserveUsdc (LP donations)
```
