# Exhaustive Test Plan — LootJar Modules 00–06

## Goal

Add exhaustive Foundry coverage for every LootJar protocol module with **at least 100 positive, 100 negative, and 100 edge-case scenarios per module**, plus fuzz/invariant properties. The current baseline is 33 passing tests, a clean build, clean lint, and clean formatting.

## Test architecture

- `contracts/test/scenarios/ScenarioBase.sol` — shared harness extending `LootJarTestBase`; snapshot/revert helpers, scenario-ID logging, revert helpers, and coverage counters.
- One scenario suite per module:
  - `Module00CoreScenarios.t.sol` — hook identity, callbacks, access control, reentrancy, admin, commit-claim lifecycle.
  - `Module01DecayScenarios.t.sol` — continuous integral, averaging, split resistance, block-volume boundaries.
  - `Module02AntiJITScenarios.t.sol` — position keys, lock lengths, same-block/N+1, top-ups, stable pairs.
  - `Module03TjarScenarios.t.sol` — 70/30 split, `syncUsdc`, claims, `donateLpReserve`, TokenJar/Releaser.
  - `Module04CurationScenarios.t.sol` — curator auth, cooldown, slew, quest direction, target boundaries.
  - `Module05GachaScenarios.t.sol` — thresholds, tiers, payouts, pity, streaks, commits, expiry, EV bound.
  - `Module06PricingScenarios.t.sol` — Tier 1/2/3 routes, liquidity gates, disqualified pools, notional bounds.
- Every suite exposes:
  - `test_PositiveScenarioMatrix()` — loops over ≥100 valid cases.
  - `test_NegativeScenarioMatrix()` — loops over ≥100 invalid/revert cases.
  - `test_EdgeScenarioMatrix()` — loops over ≥100 boundary cases.
  - `test_ScenarioCoverageMinimums()` — asserts the declared counts are ≥100/100/100.
  - 2–4 `testFuzz_*` or invariant tests for continuous properties.

## Scenario matrix (implemented)

| Module | Positive | Negative | Edge | Representative matrices |
|---|---:|---:|---:|---|
| 00 Core / access | 140 | 200 | 120 | 10 callbacks × 10 random callers; 10 admin actions × 10 non-owners; 10 pools × 10 curator updates; cooldown/slew and commitment-window boundaries |
| 01 Decay | 1000 | 200 | 200 | 10 V0 × 10 v1 × 10 deltas; empty/reversed intervals and zero V0; exp2/integral boundaries |
| 02 Anti-JIT | 120 | 200 | 150 | 10 lock lengths × 12 allowed offsets; 10 salts × 10 locks × 2 blocked offsets; lock± boundaries |
| 03 TJAR | 200 | 200 | 150 | 10 amounts × 10 sync sequences; 10 amounts × 10 donation fractions; 10 invalid keys × 10 amounts; 10×15 sync rounding boundaries |
| 04 Curation | 120 | 300 | 150 | 10 pools × 12 valid updates; 100 non-curator, 100 cooldown, 100 slew violations; 15 boundary cells × 10 pools |
| 05 Gacha | 300 | 300 | 300 | 10 pity × 10 streak × 2 quest; 100 tier resolutions; 100 payout caps; 100 expired commitments; 100 anti-wipe; 100 roll boundaries |
| 06 Pricing | 202 | 200 | 200 | 10 amounts × 10 gates; 10 modes × 10 amounts; 10 exotic pools × 10 amounts; 10 shallow-gate thresholds × 10 amounts; Tier 2/3 routes |

**Total: 4,952 scenario cases** plus the original 33-test suite and the new TokenJar/releaser guard tests.

## Execution tasks

- [x] 1. Create `ScenarioBase.sol` with snapshots, case IDs, counters, and revert helpers.
- [x] 2. Implement Module 00 core/access/reentrancy scenarios.
- [x] 3. Implement Module 01 decay scenarios and split-resistance properties.
- [x] 4. Implement Module 02 anti-JIT scenarios.
- [x] 5. Implement Module 03 TJAR and releaser scenarios.
- [x] 6. Implement Module 04 curation scenarios.
- [x] 7. Implement Module 05 gacha/pity/streak/commit-claim scenarios.
- [x] 8. Implement Module 06 pricing scenarios (including Tier 2/3 routes).
- [x] 9. Add fuzz/invariant properties and a coverage gate.
- [x] 10. Run build/fmt/lint/test/coverage/snapshot; fix failures; report counts.

## Results

```text
forge build --force     Compiler run successful (no warnings)
forge fmt --check       clean
forge lint              clean
forge test              79 passed, 0 failed, 0 skipped (14 suites)
```

Coverage (summary):

| File | Line coverage |
|---|---:|
| `LootJarHook.sol` | 91.85% |
| `DecayMath.sol` | 100.00% |
| `AntiJITLib.sol` | 100.00% |
| `LootVaultLib.sol` | 100.00% |
| `GachaEngine.sol` | 97.14% |
| `PricingLib.sol` | 80.56% |
| `TokenJar.sol` | 100.00% |
| `ExchangeReleaser.sol` | 100.00% |
| `TwapOracle.sol` | 96.72% |

`PricingLib` residual uncovered branches are the Phase 2 Tier 2/3 negative route variants (foreign benchmark, stale verification, alternate base-token indices); the Tier 1 production path is fully exercised. Deployment scripts are intentionally excluded from unit coverage.

Additional guard suites: `test/TwapOracle.t.sol` (8 TWAP unit/fuzz tests) and `test/RarePaths.t.sol` (exact-output surcharges, `SurchargeSkipped`, double-claim, unauthorized-pool callbacks, TWAP quest direction).

## Verification

```bash
cd contracts
forge build --force        # no warnings
forge fmt --check          # clean
forge lint                 # clean
forge test -vvv            # all green
forge coverage --report summary   # target >90% for src (document exceptions)
```

The final report must show the scenario counts per module and per category, all ≥100, and the full test summary.

## Open decisions

1. **Shape:** data-driven scenario matrices (recommended — 100+ cases per category per module with readable case IDs) vs. 100+ separate `test_` functions per category per module.
2. **Scope:** Foundry protocol modules only (recommended) vs. also frontend Playwright E2E and A/B experiment scaffolding.
3. **Count:** 100+ per category per module (recommended) vs. 300+ per category per module.

## Notes

- `e2e-testing` and `ab-test-setup` apply to the frontend; the protocol modules are verified with Foundry. A separate Playwright/A-B plan can be added if requested.
- Stateful integration loops use snapshots to keep runtime bounded.
- RNG-dependent flows assert properties, caps and state transitions, not a specific roll.
- Every scenario must assert a real behavior; no empty "pass" cases.
