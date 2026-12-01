# Fizz Property Plan — LootJar

Synthesis of five discovery lenses:
conservation, round-trip/rounding, state-transition, adversarial-profit, and protocol-type.
The full candidate sets are in `fizz_data/discovery/`; this file maps them to the implemented
harness.

## Implemented

| Spec | Property | Source lenses | Guarantee | Implementation |
|---|---|---|---|---|
| GL-01 | Vault-flow identity | CON-01, CON-03, ST-08, VAULT-02 | SHOULD-HOLD | `LootJarEchidna.echidna_vault_identity` |
| GL-02 | 70/30 split bounds | CON-04, RD-01, RD-02 | SHOULD-HOLD | `LootJarEchidna.echidna_split_bounds` |
| GL-03 | Reserved-claim solvency | CON-02, CON-05, ADV-02, VAULT-03 | SHOULD-HOLD | `LootJarEchidna.echidna_reserved_solvent` |
| GL-04 | Router cleanliness | flow-gap | SHOULD-HOLD | `LootJarEchidna.echidna_router_clean` |
| GL-05 | Pool authorization latch | ST-01 | SHOULD-HOLD | `LootJarEchidna.echidna_pool_authorized` |
| SP-01 | Shallow-pool tax isolation | ADV-03, DEX-02 | SHOULD-HOLD | `LootJarFuzzGaps.echidna_shallow_tax_and_pool_isolation` |
| SP-02 | Pity cap | CON-10, ST-10, RD-07 | SHOULD-HOLD | `LootJarFuzzGaps.echidna_pity_cap` |
| SP-03 | Pool config bounds | ST-02, ST-03, LP-01 | SHOULD-HOLD | `LootJarFuzzGaps.echidna_pool_config_bounds` |
| SP-04 | Tax basis advances | DEX-01, RT-01, RD-05, ADV-03 | SHOULD-HOLD | `LootJarEchidna.echidna_tax_basis_advances` |
| SP-05 | Tier 2/3 both directions taxed | DEX-03, RD-06 | SHOULD-HOLD | `LootJarFuzzGaps.echidna_tier2_both_directions_taxed` |
| SP-06 | Anti-JIT same-block block | LP-01, ST-04, ST-05, ADV-04 | SHOULD-HOLD | `LootJarEchidna.echidna_jit_same_block_blocked` |
| SP-07 | Commitment same-block gate | ST-07, ADV-08 | SHOULD-HOLD | `LootJarEchidna.echidna_commit_window_same_block_blocked` |
| SP-08 | Streak authentication | ADV-09, ST-11 | SHOULD-HOLD | `LootJarEchidna.echidna_streak_auth` |
| SP-09 | TWAP quest gate | ORACLE-01 | SHOULD-HOLD | `LootJarEchidna.echidna_twap_gate` |
| SP-10 | TokenJar releaser lock | ST-12 | SHOULD-HOLD | `LootJarEchidna.echidna_jar_releaser_locked` |

## Reconciled to pure-math Foundry tests

| Spec | Property | Source lenses | Guarantee | Coverage |
|---|---|---|---|---|
| SP-11 | Expected payout bound | ADV-07, GACHA-01, RD-09 | SHOULD-HOLD | `Gacha.t.sol` and `Module05GachaScenarios` |
| SP-12 | No dust pity/XP | ADV-06, RD-07 | SHOULD-HOLD | `Gacha.t.sol` sub-unit pity tests |

SP-11/SP-12 are deterministic pure-math properties; adding them as stateful Echidna properties
would duplicate the existing Foundry assertions without adding state coverage.

## Implementation note

Fifteen stateful properties are implemented across `LootJarEchidna` and `LootJarFuzzGaps`
(including tax basis, Tier 2/3 direction, anti-JIT, commitment window, streak auth, TWAP gate,
and TokenJar releaser lock). The Fizz entry point `test/fizz/FuzzTester.sol` inherits the
harness. SP-11/SP-12 are reconciled to the existing pure-math Foundry tests.

## Campaign

`echidna test/fizz/FuzzTester.sol --contract FuzzTester --config echidna.yaml`:

```text
calls:      5,040
coverage:   32,845 instructions
corpus:     18
seed:       4546212782932494473
properties: 15/15 passing
```

## Verdict

All planned properties are addressed: 15 are stateful Echidna properties, and SP-11/SP-12 are
explicitly reconciled to the existing pure-math Foundry tests. The main current-code harness
also passes 11/11 properties over 20,058 calls (`security-reports/ECHIDNA_CURRENT.log`).
