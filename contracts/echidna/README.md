# Echidna Campaign

Run from `contracts/`:

```bash
# Uses echidna from PATH.
./scripts/echidna-test.sh

# Explicit binary (e.g. a downloaded release).
ECHIDNA_BIN=/path/to/echidna ./scripts/echidna-test.sh
```

The harness is `test/echidna/LootJarEchidna.sol`. Echidna deploys it at `0x2AC4` so the
inherited `LootJarHook` constructor satisfies the hook-flag invariant.

## What is exercised

- USDC and WETH swaps in both directions
- add/remove liquidity and the anti-JIT lock
- direct USDC donations + `syncUsdc`
- `donateLpReserve`
- gacha commitment claims and actor claims
- curator target updates within cooldown/slew
- vault identity, 70/30 split bounds, reserved-claim solvency, router cleanliness
- Tier 2 both-direction tax, shallow-pool isolation, commitment window, streak auth
- TWAP quest gate and TokenJar releaser lock

## Properties

- `echidna_vault_identity`
- `echidna_split_bounds`
- `echidna_reserved_solvent`
- `echidna_router_clean`
- `echidna_pool_authorized`
- `echidna_shallow_tax_and_pool_isolation`
- `echidna_pity_cap`
- `echidna_pool_config_bounds`
- `echidna_tax_basis_advances`
- `echidna_tier2_both_directions_taxed`
- `echidna_jit_same_block_blocked`
- `echidna_commit_window_same_block_blocked`
- `echidna_streak_auth`
- `echidna_twap_gate`
- `echidna_jar_releaser_locked`

## Notes

- The Fizz entry point is `test/fizz/FuzzTester.sol` (same actions/properties).
- `codeSize` is raised in `echidna.yaml` for local fuzzing instrumentation. The release hook
  runtime is 24,355 bytes with `via_ir = true` and `optimizer_runs = 1`, under EIP-170.
- Corpus and coverage are written to `echidna/corpus/` and `echidna/coverage/` (git-ignored).
- Curated results belong in `security-reports/ECHIDNA_REPORT.md`.
