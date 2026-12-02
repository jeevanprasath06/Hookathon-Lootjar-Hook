# LootJar Contracts (Foundry)

> For the user-deployed Sepolia stack and verified connections, see [DEPLOYED_SEPOLIA.md](../docs/DEPLOYED_SEPOLIA.md). The deployment commands below describe a separate deployment procedure.

LootJar is a multi-engine Uniswap v4 hook that turns value normally lost to transaction ordering
into a shared pool for users and long-term liquidity. It combines a volume-decaying top-of-block
surcharge, position-level anti-JIT locks, active-liquidity quests, and consumer rewards in one
settlement path.

The composition is the core idea: the hook does not merely detect extractive flow. It prices that
flow from the swap's actual executed delta, keeps the ordinary LP fee separate, sends the surcharge
into a common conversion rail, and uses the resulting USDC to fund the LootVault and Curated LP
Reserve. The outcome is useful to several sides of the pool at once:

- LPs keep the base LP fee and gain protection from atomic, just-in-time liquidity extraction.
- Swappers can earn committed rewards, pity progression, streaks, and curator-aligned quest boosts.
- Curators receive a TWAP-grounded coordination signal rather than a gas-heavy active-management bot.
- The protocol consolidates mixed surcharge assets permissionlessly instead of operating a private
  offchain liquidation service.

## Hook lifecycle at a glance

Only the callbacks needed by the design are enabled:

| Callback | Role in LootJar |
| --- | --- |
| `beforeInitialize` | Requires an owner-controlled, authorized dynamic-fee pool and seeds its TWAP from the opening price. |
| `beforeAddLiquidity` | Records the add or top-up block for the position identified by sender, pool, range, and salt. |
| `beforeRemoveLiquidity` | Rejects a withdrawal until that pool's configured block lock has matured. |
| `beforeSwap` | Resets a new block's volume curve, snapshots the pre-swap price, evaluates quest and reward gates, passes the snapshot through transient storage, and returns the base LP fee override. |
| `afterSwap` | Uses the actual executed `BalanceDelta` to advance block volume and integrate the decaying surcharge, settles it directly to `TokenJar`, updates the TWAP, and commits any eligible reward. Its return-delta permission keeps settlement inside the active PoolManager unlock. |

Tax and rewards deliberately have separate gates: a failed reward depth or price-impact check can
zero the reward basis, but it cannot create a tax-free path or stop taxable `blockVolume` from
advancing.

## Anti-JIT lineage and distinction

LootJar shares a real conceptual primitive with
[AntiSnipingHook](https://github.com/jerzy-kraszewski/anti-sniping-hook/blob/master/src/AntiSnipingHook.sol):
both stamp a position when liquidity is added and prevent it from being removed before a block-based
lock expires. That is prior art worth crediting, and it is the closest match at the anti-JIT layer.

The surrounding mechanisms differ. AntiSnipingHook uses one global lock duration, tracks and
redistributes fees earned in a position's first block, and requires a full withdrawal. LootJar uses
an explicit per-pool lock chosen at admission (`1` block for volatile pools and `100` for correlated
stable pools, bounded to `1..1,000`), refreshes the lock on a top-up, and permits ordinary partial
withdrawals after maturity. It does not redistribute first-block position fees. Instead, anti-JIT is
one part of a broader swap architecture: a continuous top-of-block surcharge follows cumulative
executed volume, settles to a shared jar, and funds the downstream reward and LP-reserve system.

## Built with the Uniswap ecosystem

A special shout-out to [Uniswap TJAR](https://developers.uniswap.org/docs/protocols/tjar/overview).
Its Token Jar and posted-price releaser primitive provides the clean idea for consolidating mixed
assets without making the hook run its own swaps. LootJar integrates a local `TokenJar` and
`ExchangeReleaser`, then adds hook-specific contribution accounting and a 70/30 USDC allocation to
the retail LootVault and Curated LP Reserve.

## Layout

```
contracts/
├── foundry.toml      # solc 0.8.26, evm_version = cancun (EIP-1153)
├── src/              # LootJarHook.sol
├── test/             # Foundry tests
├── script/           # deployment scripts
└── lib/              # dependencies (forge install, git-ignored)
```

## Dependencies

```bash
forge install foundry-rs/forge-std Uniswap/v4-core Uniswap/v4-periphery --no-git
```

## Build & test

```bash
forge build
forge test -vvv
```

## Mainnet fork tests

```bash
# Runs every suite against canonical USDC/WETH and the live v4 PoolManager.
MAINNET_RPC_URL=<archive-rpc> ./scripts/mainnet-fork-test.sh
```

The script pins a block, starts a local Anvil fork, runs the suite, and stops Anvil.
By default it pins 16 blocks behind the RPC head; use `MAINNET_FORK_BLOCK` for a fixed block
and `MATCH_PATH` to filter suites. See `test/mainnet/README.md` for details.

## Security tooling (local only)

```bash
# Stateful property campaign.
echidna test/echidna/LootJarEchidna.sol --contract LootJarEchidna --config echidna/echidna.yaml

# Fizz entry point (same actions/properties, FuzzTester wrapper).
echidna test/fizz/FuzzTester.sol --contract FuzzTester --config echidna.yaml

# Symbolic analysis of first-party contracts and math libraries.
./scripts/mythril-analyze.sh
```

x-ray and the assembled auditor report are under `x-ray/` and `security-reports/`.
Echidna runs the hook at `0x2AC4` with local mock tokens. Mythril flattens each target and
writes raw output under `security-reports/mythril/` (git-ignored). Curated results are in
`security-reports/AUDIT_SUMMARY.md`, `security-reports/ECHIDNA_REPORT.md`, and
`security-reports/MYTHRIL_REPORT.md`.

## Deployment order

```bash
# 1. TokenJar (owner defaults to the broadcaster; use TOKEN_JAR_OWNER for a timelock)
forge script script/01_DeployTJAR.s.sol --rpc-url $RPC_URL --broadcast
# 2. Hook (mining the 0x2AC4 CREATE2 salt; requires TOKEN_JAR_ADDRESS)
forge script script/02_DeployHook.s.sol --rpc-url $RPC_URL --broadcast
# 3. ExchangeReleaser (requires TOKEN_JAR_ADDRESS, HOOK_ADDRESS and USDC_ADDRESS;
#    broadcaster must be TokenJar owner because the script calls setReleaser)
forge script script/03_DeployReleaser.s.sol --rpc-url $RPC_URL --broadcast
# 4. Authorize + initialize the WETH/USDC pool (the broadcaster must be the hook owner;
#    with a multisig owner, submit authorize + initialize + seed as one SimpleMultisig batch)
forge script script/04_InitializePools.s.sol --rpc-url $RPC_URL --broadcast
```

Production checklist:
- Set `TOKEN_JAR_OWNER` to a 7-day timelock/multisig, or renounce ownership after the releaser is configured.
- Deploy `SimpleMultisig` and set `HOOK_OWNER` to its address (pool authorization, pricing routes and LP-reserve donations are privileged). Use the multisig batch for authorize + initialize + seed.
- Use canonical 6-decimal USDC; the constructor rejects any other decimal count.
- `TJAR_THRESHOLD` defaults to 500 USDC in the releaser script. Verify it and all immutable bindings before the jar's one-shot releaser is locked. The supplied script calls `setReleaser` directly, so a timelock or multisig owner must arrange deployment and configuration through its own authorized transaction flow.
- The deploy scripts authorize the volatile WETH/USDC pool with `POOL_LOCK_BLOCKS` (default `1`). Stable/correlated pairs must be authorized with `100`; never deploy a stable pair with a one-block lock.

## Confirmed design reference

- `../docs/lootjar_confirmed_project_flow.md` — confirmed engine-by-engine flow
- `../modules/` — per-module specifications and threat matrix
- `../docs/LOOTJAR_SPEC.md` — canonical product spec

## Reviewing tracked LP contributions

On deployments with `surchargeAccounting()`, the hook deploys an immutable accounting contract.
The public getters can be read by an explorer, `cast call`, or the application. The jar and
releaser must be configured for the same hook before releasing. When accounting is available, the
releaser constructor validates the accounting hook, jar and USDC resource bindings; also verify the
jar locks this intended releaser. The canonical release price is
500 USDC (`500_000_000` raw units); the constructor accepts any nonzero threshold, so deployment
configuration must set and verify the intended price before locking the releaser. Existing deployments without
this getter do not have this accounting.

For a USDC-paired pool, read:

1. `hook.surchargeAccounting()` for the accounting contract address.
2. `generation(token)` and `contribution(token, generation, poolId)` for each pool currency to
   see contributions since that token's most recent tracked release.
3. `saleEpoch(saleId, token)` for each currency. Zero means that token was not released in that
   sale; otherwise subtract one to obtain its released generation. Read that generation with
   `contribution(token, epoch, poolId)`. A zero result means that pool's record was consumed or
   forfeited. `saleBudget(saleId)` is the remaining USDC budget, not a per-pool entitlement.
4. `outstandingBudget()` for the total remaining sale budgets. The standard owner donation can
   spend only the rest of the global LP reserve. The hook owner can call
   `donateTrackedLpReserve(key, amount, saleId, tokens)` to donate against a sale while consuming
   the specified pool's released contribution records atomically.

Only the hook owner can call `forfeit(saleId, poolId, tokens)` on the accounting contract to
retire records without a donation. For example, this can free a remaining sale budget after all
of its pools have either been allocated or intentionally forfeited. All such actions emit events.
The owner still decides the amount assigned to each pool; token amounts do not themselves imply
an exchange rate or an automatic share of the 500 USDC payment.
