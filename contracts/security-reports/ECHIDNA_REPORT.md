# Echidna Property Campaign — LootJar

> **Mode:** Local-only stateful fuzzing. No deployment, broadcast, signing, or live transaction.
> **Date:** 2026-11-22
> **Tool:** Echidna 2.4.0
> **Harness:** `test/echidna/LootJarEchidna.sol`
> **Config:** `echidna/echidna.yaml`
> **Command:** `./scripts/echidna-test.sh`

## Harness design

- Echidna deploys `LootJarEchidna` at `0x2AC4`, so the inherited `LootJarHook` constructor
  satisfies the hook-flag invariant.
- A separate actor contract holds trader USDC/WETH. The hook address never holds trader funds.
- Local mocks are used for USDC and WETH; the real v4 `PoolManager` is deployed locally.
- `setup()` is idempotent and is called by every action, so no action can run against an
  uninitialized pool.

## Actions

- `swapUsdcForWeth(uint256)`
- `swapWethForUsdc(uint256)`
- `addLiquidity(uint256)`
- `removeLiquidity(uint256)`
- `sync()`
- `donateUsdc(uint256)`
- `donateReserve(uint256)`
- `claim()`
- `claimRollAction(uint256)`
- `setTargetTickAction(uint256)`
- `refillActor()`
- `taxBasisSwap(uint256)`
- `jitAddRemove(uint256)`
- `commitAndSameBlockClaim(uint256)`
- `victimSwap(uint256)`
- `thirdPartySwapForVictim(uint256)`

## Properties

- `echidna_vault_identity` — `lootVault + curatedReserve + reservedForClaims` equals
  `totalReceived - totalPaidOut - totalDonated`, and the hook's USDC balance equals the
  accounted total.
- `echidna_split_bounds` — the vault side never exceeds 70% and the LP side never falls below
  30%, accounting for per-sync rounding.
- `echidna_reserved_solvent` — the actor's claimable amount never exceeds `reservedForClaims`,
  and reserved claims never exceed the hook's USDC balance.
- `echidna_router_clean` — swap and liquidity routers retain no USDC/WETH.
- `echidna_pool_authorized` — the base pool remains authorized after setup.
- `echidna_shallow_tax_and_pool_isolation` — a shallow-pool swap advances its own volume/tax without touching the deep pool.
- `echidna_pity_cap` — pity never exceeds the canonical cap.
- `echidna_pool_config_bounds` — every authorized pool keeps a valid lock, tier, and reward gate.
- `echidna_tax_basis_advances` — a successful deep swap advances volume and the jar balance.
- `echidna_tier2_both_directions_taxed` — both Tier 2 directions advance volume and collect tax.
- `echidna_jit_same_block_blocked` — same-transaction add/remove reverts under the lock.
- `echidna_commit_window_same_block_blocked` — a commitment cannot be claimed in its commit block.
- `echidna_streak_auth` — a third party cannot wipe an expired victim streak.
- `echidna_twap_gate` — the 30-minute TWAP gate cannot open before its window.
- `echidna_jar_releaser_locked` — the TokenJar releaser is non-zero and permanently locked.

## Smoke campaign

```text
test-limit: 2,000
seq-len:    20
result:    5/5 properties passing
coverage:  29,945 instructions
corpus:    14
seed:      4413230104449644065
```

## Long campaign

```text
command:   --test-limit 500000 --seq-len 20 --timeout 3600
result:    5/5 properties passing
calls:     500,000
sequences: 25,000
coverage:  30,521 instructions
corpus:    30
seed:      1654732503734608118
```

All five properties held for the full campaign. No counterexample or shrinking sequence was
produced.

## Current-code campaign (26/11/26)

After the pool-admission and settlement changes, the main harness was rerun:

```text
command:   --test-limit 20000 --seq-len 20 --timeout 300
calls:     20,058
coverage:  29,161 instructions
corpus:    20
seed:      7386571519044218252
result:    11/11 properties passing
```

The Fizz entry point (`test/fizz/FuzzTester.sol`, inherits `LootJarFuzzGaps`) was also run.
Five discovery lenses fed `fizz_data/property-plan.md`; the SP-04 through SP-10 properties were
added to the harness (tax basis, Tier 2/3 direction, anti-JIT, commitment window, streak auth,
TWAP gate, and TokenJar releaser lock):

```text
calls:     5,040
coverage:  32,845 instructions
corpus:    18
seed:      4546212782932494473
result:    15/15 properties passing
```

## Triage

No property violated in the smoke, long, or current-code campaigns.

## Limitations

- Local mock tokens only; not a mainnet-fork campaign.
- `codeSize` is raised in `echidna.yaml` because the hook runtime is larger than EIP-170. This is
  a local fuzzing accommodation, **not** a mainnet deployment approval.
- Echidna does not prove absence of bugs; it complements Foundry, Mythril, and manual review.

## Deployment-size note

`forge build --sizes` reports:

```text
non-viaIR baseline (historical):   27,518 bytes  (margin -2,942)
current viaIR runtime (runs = 1):  24,355 bytes  (margin +221)
EIP-170 limit:                     24,576 bytes
```

The deployment script uses `new LootJarHook{ salt: salt }(...)`. A non-viaIR mainnet
deployment would revert with `max code size exceeded`; the current `foundry.toml` sets
`via_ir = true` and `optimizer_runs = 1`, which bring the runtime under the limit. Keep viaIR for release and add a
size check. Foundry tests use `deployCodeTo` (etch), which bypasses the limit, so the normal
test suite does not catch the non-viaIR case. Echidna's raised `codeSize` is only a local
fuzzing setting.


