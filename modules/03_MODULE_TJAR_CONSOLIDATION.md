# Module 03 — Uniswap Token Jar (TJAR) Multi-Asset Consolidation (The Currency Engine)

## 1. Objective

Convert heterogeneous, illiquid surcharge tokens (WETH, PEPE, UNI, DAI, …) into a single clean numéraire: **USDC**. LootJar uses its local **TokenJar + ExchangeReleaser** implementation inspired by the TJAR primitive so that a permissionless searcher atomically sweeps the mixed assets by posting **USDC** at a fixed threshold (500 USDC), and the hook credits **70% to the retail LootVault** and **30% to the Curated LP Reserve**.

## 2. Mechanism, Interfaces & Callbacks

The local implementation is in `contracts/src/tjar/TokenJar.sol`, `ExchangeReleaser.sol`,
`SurchargeAccounting.sol` and `LootJarHook.sol`. The previously deployed immutable contracts may
have different release behavior; use the verified deployment addresses and ABIs.

### 2.1 Surcharge intake

Inside `afterSwap`, the hook uses `poolManager.take()` to send the collected token to the jar.
For an authorized USDC-paired pool, the hook also records the amount against that pool, token and
current token generation in its immutable `SurchargeAccounting` contract. Other authorized pools
retain their existing tax and swap behavior; their contributions are outside this LP-allocation
ledger.

### 2.2 Release and accounting

A searcher selects the non-USDC tokens to buy and pays the configured release price (500 USDC is the canonical deployment setting, not a constructor-enforced constant). The local
releaser first syncs previous unaccounted hook USDC, forwards jar USDC to the hook and syncs it,
then transfers and syncs the buyer's payment. The buyer receives the selected non-USDC tokens with nonzero jar balances. The releaser checks the nonce and charges the immutable price; it currently ignores `maxFee` and does not enforce minimum received amounts, so buyers must inspect the selected assets and configuration.
Each nonempty transferred token generation is sealed before its transfer; a failed transfer, accounting
operation or sync reverts the entire release.

The hook splits each synchronized incoming amount: 70% to the loot vault, rounded down, and the
remainder to the global curated LP reserve. The accounting contract assigns the release's actual
new LP-reserve funding to that release when it contains tracked contributions. A direct transfer
previously synced to the hook is not included in the release budget. If no tracked records were sealed, no sale budget is reserved. When accounting is available the releaser constructor checks the hook, jar and USDC resource bindings; confirm the jar is locked to the intended releaser and that its immutable price is correct. The fixed price does not
guarantee that the proceeds equal the market value of the tokens.

### 2.3 Owner donation and contribution consumption

The hook owner can call `donateTrackedLpReserve(key, amount, saleId, tokens)` for an authorized
USDC-paired pool. The call consumes that pool's selected released contribution records and the
sale's remaining USDC budget, then donates USDC to in-range liquidity through the PoolManager.
If donation fails, consumption rolls back. Contributions recorded after a token's release belong
to a later generation and are not cleared. The owner chooses the amount; token units do not define
an automatic exchange rate or pool allocation.

Untracked owner donations can use the unreserved portion of the global LP reserve. An owner may
forfeit specific released records, for example when a pool can no longer accept a donation. Once
all records for a sale have been consumed or forfeited, its unused budget returns to the
unreserved LP reserve. See `contracts/README.md` for the public getters used to review records.
There is no separate USDC claim system for non-USDC pools and no one-hour eligibility rule.

---

## 3. Key Invariants

1. **Strict 70/30 Division:** All incoming USDC from TJAR clearances is partitioned 70% to `lootVaultUsdc` and 30% to `curatedLpReserveUsdc`.
2. **Access-Controlled Donations:** Donations are owner-only, limited to authorized USDC-paired pools and bounded by the available global reserve. Tracked donations also consume their release budget and selected pool records atomically.
3. **No Nested Unlocks:** Swap callbacks never trigger secondary `poolManager.unlock()` calls.
4. **Single Use:** A pool/token/generation record can be consumed or forfeited only once; sale allocations cannot exceed the sale's funded LP budget.
