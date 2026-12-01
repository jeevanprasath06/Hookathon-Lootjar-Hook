# LootJar source map

> **Historical snapshot:** Descriptions and proposed fixes below reflect an earlier code version. Immediate-roll and `tx.origin` fallback proposals are superseded; all eligible swaps now use later-block commit-claim. For the current flow and deployment see [../../lootjar_confirmed_project_flow.md](../../docs/lootjar_confirmed_project_flow.md) and [../../DEPLOYED_SEPOLIA.md](../../docs/DEPLOYED_SEPOLIA.md). Historical audit findings are preserved and have not been revalidated by this notice.

> **Historical pre-fix snapshot (2026-11-25).** Current behavior: `beforeInitialize` requires the hook owner, Tier 2/3 route composition is validated by the key-based `setPoolPricing`, and production uses `SimpleMultisig` as the hook owner. See `contracts/security-reports/FIX_VERIFICATION.md`.


Snapshot: working tree with no Git HEAD; see `source-sha256.txt` for the final source fingerprint. Labels: **C** code-enforced; **S** specification-stated; **O** operational assumption; **U** unverified. The graph indexes do not parse Solidity. This map is a focused adaptation of X-Ray, not a complete generated X-Ray scan.

## Actors and trust boundaries

- **C** The hook owner is immutable and alone authorizes pools, configures pricing and locks, and donates LP reserve (`contracts/src/LootJarHook.sol:110`, `:288`, `:349`, `:412`, `:927`). The appointed curator can set its pool target after cooldown and slew checks (`:327`). No timelock or multisig is enforced by the hook; owner identity and operations are **O/U**.
- **C** The PoolManager alone can call hook callbacks (`:458`, `:490`, `:569`, `:624`, `:949`). Pool initialization is permissionless in PoolManager after owner authorization; the hook does not check the initializer (`:458`). Swappers, LPs, searchers and claim keepers are permissionless subject to their relevant checks.
- **C** TokenJar has an owner and a one-time locked releaser; the authorized releaser is the only direct jar withdrawal caller (`contracts/src/tjar/TokenJar.sol:49`, `:75`). Any searcher can pay the fixed threshold to ExchangeReleaser, nominate assets and recipient, and advance the nonce (`contracts/src/tjar/ExchangeReleaser.sol:48`).
- **O/U** Pool asset quality, independent prices, initial/deep liquidity, benchmark composition and depth over a price band, canonical WETH/USDC route, monitoring, transaction ordering and admin key security depend on operational records not established by this checkout.

## Main flows

1. **C** Owner authorizes a dynamic-fee ERC-20 pool with explicit bounded lock; anyone can initialize it afterward. Hook seeds the per-pool TWAP (`LootJarHook.sol:288`, `:458`).
2. **C** Before a swap the hook snapshots price, decay volume, quest and reward-depth eligibility. After it, it calculates tax using executed deltas, advances volume, takes a surcharge in the unspecified token to TokenJar and optionally processes a reward (`LootJarHook.sol:569`, `:624`, `:655`, `:700`, `:794`; `contracts/src/libraries/SwapTaxLib.sol`).
3. **C** A searcher pays USDC to the hook and receives chosen jar assets. Anyone may call `syncUsdc`, which accounts newly received USDC 70/30 to the loot vault and LP reserve. The owner may separately donate reserve through a hash-bound PoolManager unlock (`ExchangeReleaser.sol:48`, `LootJarHook.sol:897`, `:927`).
4. **C** A qualifying swap updates the attributed user's streak and XP; a callback sender equal to `tx.origin` resolves immediately; another sender commits. Anyone may resolve a commitment between blocks N+1 and N+256, crediting the stored user. Payout is limited by the available vault and becomes a pull claim (`LootJarHook.sol:1005`, `:1052`, `:1129`, `:1159`).
5. **C** Liquidity additions set a position-keyed lock block; removal before the configured block boundary reverts (`LootJarHook.sol:490`, `:545`; `contracts/src/libraries/AntiJITLib.sol`).

## Invariants and boundaries to verify

- **C intended accounting:** `lootVaultUsdc + curatedLpReserveUsdc + reservedForClaims = totalUsdcReceived - totalUsdcPaidOut - totalUsdcDonated`, assuming standard USDC behavior and no out-of-band balance loss. Payout moves value from unallocated vault to claims; claim/donation increments outflow (`LootJarHook.sol:897`, `:927`, `:970`, `:1159`). Bounded campaigns are not proof for all states.
- **C** Surcharge is calculated before the reward gate; shallow direct pools and both configured base-token directions are meant to be taxed even when rewards are unavailable (`SwapTaxLib.sol:44`, `:102`). An invalid owner-configured route or unpriceable amount can still yield zero tax notional; route composition is **O/U**.
- **C** The roll bands at base are common 7,500/10,000, rare 1,990/10,000, epic 500/10,000 and legendary 10/10,000. The Epic threshold is bounded below at 7,990; payout scales with threshold (`GachaEngine.sol`, `LootVaultLib.sol`). Expected values additionally depend on actual vault balance, collected surcharge value and realized USDC proceeds.
- **S/O** Stable pools must use a 100-block lock and reviewed pools/benchmarks must stay deep; code enforces a range but does not classify the assets or measure depth over a price band.

## Documentation reconciliation

- `lootjar_confirmed_project_flow.md:71` describes EIP-712 user authentication. The implemented `_attributedUser` decodes a supplied address and authenticates against `tx.origin`; there is no signature verification in that path (`LootJarHook.sol:1255`).
- `lootjar_confirmed_project_flow.md:45` says a full burn deletes the lock record; removal only enforces it and no deletion is present in `beforeRemoveLiquidity` or `AntiJITLib`. A later add overwrites the record. `LOOTJAR_SPEC.md:58` also says same-block fees are confiscated; the implemented action is a hard removal revert.
- `LOOTJAR_SPEC.md:165` and `:357` describe automatic donation, while `syncUsdc` only allocates and owner-only `donateLpReserve` performs a separate donation. The same spec's demonstration at `:464` says 400/100 for a 500 payment; code and parameters use 350/150 (70/30).
- The base Epic band `[9490,9989]` contains 500 outcomes (5.00%), not 4.9%; base Rare `[7500,9489]` contains 1,990 outcomes (19.90%), not 20.0%. The minimum Rare band `[7500,7989]` contains 490 outcomes (4.90%). The legendary threshold is fixed in `GachaEngine.resolveTier`; the streak multipliers for legendary odds stated in `lootjar_confirmed_project_flow.md:79` are not implemented there.
- The confirmed flow says `claimRoll(poolId, nonce)` (`:85`); the actual interface accepts one commitment ID (`LootJarHook.sol:1005`).
