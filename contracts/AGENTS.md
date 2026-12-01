# AGENTS.md — Contracts

Scope: `contracts/` — the LootJar Uniswap v4 hook.

## Stack

- Foundry (`forge` 1.6+), Solidity `0.8.26`, `evm_version = cancun` (EIP-1153).
- Dependencies in `lib/` (git-ignored): `forge-std`, `v4-core`, `v4-periphery`.
- Remappings live in `foundry.toml`.

## Commands

```bash
forge build
forge test -vvv
forge test --match-test <name> -vvv
forge fmt
forge snapshot
```

Reinstall dependencies:

```bash
forge install foundry-rs/forge-std Uniswap/v4-core Uniswap/v4-periphery --no-git
```

## Confirmed design

The hook is `LootJarHook` in `src/`. Confirmed callbacks:

`beforeInitialize`, `beforeSwap`, `afterSwap`, `afterSwapReturnsDelta`, `beforeAddLiquidity`, `beforeRemoveLiquidity`.

Behavior is defined in:

- `../lootjar_confirmed_project_flow.md` — confirmed engine-by-engine flow (source of truth)
- `../modules/` — per-module specs, invariants, threat matrix
- `../LOOTJAR_SPEC.md` — product spec

Do not change a confirmed mechanic without updating `../lootjar_confirmed_project_flow.md`.

## Conventions

- Custom errors over require strings.
- NatSpec on every external/public function.
- Mandatory NatSpec annotations: Every function subject to economic asymmetry or gas-cost friction (e.g. gacha rolls, decay surcharge, anti-JIT) **MUST** include `@custom:economic-defense` and `@custom:gas-asymmetry` tags per `../ECONOMIC_VIABILITY_AND_GAS_ASYMMETRY.md`.
- Auditing agents **MUST** consult `../ECONOMIC_VIABILITY_AND_GAS_ASYMMETRY.md`, `../BUSINESS_LOGIC_AND_REAL_WORLD_AUDIT_PROTOCOL.md`, and `../AUDIT_FINDINGS_TRIAGE_AND_FILTERING_GUIDE.md` before reporting findings; discard negative-EV attacks where gas exceeds extracted value, and filter out blind theoretical findings per the Two-Bucket Triage framework.
- Pool admission is admin-review-gated: `authorizePool` is `onlyOwner`; `beforeInitialize` requires the hook owner, and the admin must seed deep liquidity in the same owner-controlled batch before rewards. Follow the pool pricing disposition in `../FINDINGS.md`; reclassify the risk as High if a shallow/junk/attacker-controlled pool is admitted, the admin does not seed deeply, or an admitted pool later becomes shallow. See `../PARAMETERS.md` §7.1 and `../docs/THREAT_MODEL_CLARIFICATIONS.md` Scenario 10.
- Tier 2/3 benchmark admission is admin-review-gated: `setPoolPricing` is `onlyOwner`, takes the target and benchmark `PoolKey`s, and validates base-token membership and benchmark side in code; the benchmark must still be reviewed for USD-normalized depth over a price band and price impact. Follow the benchmark pricing disposition in `../FINDINGS.md`; reclassify the risk as High if a thin/non-canonical benchmark is admitted, a benchmark later becomes thin, or a non-canonical WETH/USDC pool is registered. See `../modules/06_MODULE_LIQUIDITY_GATED_PRICING.md` §6.4.
- `authorizePool` requires an explicit `lockBlocks`: `1` volatile, `100` stable, valid in `[1, 1_000]`. Re-authorization preserves the stored lock; `setPoolLockBlocks` is the capped mutation path. Do not add a silent one-block default or an uncapped lock setter (FA-05, fresh-audit F-05). See `../PARAMETERS.md` §4.
- Tax settlement is independent of reward eligibility (FA-02/FA-03). `SwapTaxLib.taxNotionalUsdc` meters the actual executed delta and every authorized non-disqualified swap advances `blockVolume`; depth/impact gates zero rewards/cash only. Tier 2/3 meters the configured base token in both directions. Do not reintroduce an early return that couples tax to `MIN_POOL_USD_DEPTH` / `MIN_BENCHMARK_LIQUIDITY` or to the specified base side. See `../PARAMETERS.md` §3, `../modules/01_MODULE_TOP_OF_BLOCK_DECAY.md` §5.3, and `../modules/06_MODULE_LIQUIDITY_GATED_PRICING.md` §3.2.
- One test file per engine: `test/TopOfBlockDecay.t.sol`, `AntiJIT.t.sol`, `Tjar.t.sol`, `Curation.t.sol`, `Gacha.t.sol`.
- Keep the 70/30 vault split, the explicit anti-JIT lock policy, and the `sum(payouts) <= vault` invariant intact.
- The hook owner is immutable. Production deployments set `HOOK_OWNER` to `SimpleMultisig` (`src/access/multisig.sol`) and execute authorize + initialize + seed as one multisig batch. Do not default production to the broadcaster EOA.
- `evm_version` must stay `cancun` for transient storage.

## Code intelligence

- GitNexus (v1.6.5) does not parse Solidity symbols; `.sol` files are indexed at file level only.
- Graphify skips `.sol` (no Solidity AST).
- Contract-level graph coverage is deferred; do not claim symbol-level contract intelligence.
