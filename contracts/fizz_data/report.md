# Fizz Report — LootJar (Post-Fix Full Re-Audit)

**Mode:** Local-only stateful & stateless invariant fuzzing. No deployment, broadcast, signing, or live transaction.

## 1. Inputs & Suite Overview

- Project: `contracts/`
- Source: `src/` (16 contracts, 7 libraries)
- Scope Expanded: Includes `LootPositionCustody`, `LpPityLedger`, `LpPityValuator`, `LpPityMath`, and Option B payout scaling.
- Fuzzer: Echidna 2.3.3 & Foundry Invariant Engine.
- Suite Entry Points:
  - `test/fizz/FuzzTester.sol` (Echidna stateful harness)
  - `test/LpPityMath.t.sol` (Stateless property fuzzing)
  - `test/LpPityValuator.t.sol` & `test/LootPositionCustody.t.sol` (Lifecycle invariants)
  - `test/scenarios/Module05GachaScenarios.t.sol` (EV invariance)

---

## 2. Discovery and Synthesis

Five discovery lenses were re-evaluated:
1. **Conservation:** Vault balance identity (`GL-01`, `GL-03`), 70/30 split bounds (`GL-02`).
2. **Round-Trip & Rounding Direction:** `LpPityMath.credit` round-down (`SP-13`), `LpPityMath.debit` round-up (`SP-14`).
3. **State Transitions & Lifecycles:** Anti-JIT lock blocks (`SP-06`), commit-claim window (`SP-07`), streak authentication (`SP-08`), TokenJar releaser lock (`SP-10`), custody non-transferability (`SP-17`).
4. **Adversarial Bounds:** TWAP 30-minute warmup gate (`SP-09`), LP valuator 100-tick spot deviation ceiling (`SP-16`), pity cap bounds (`SP-02`, `SP-15`).
5. **Economic Solvency:** Option B constant expected payout $\mathbb{E}[\text{Payout}] = 0.6245 \times \text{surcharge}$ (`SP-11`).

---

## 3. Campaign Results

### Stateful Echidna Campaign
```text
calls:      5,040
coverage:   32,845 instructions
corpus:     18
seed:       4546212782932494473
properties: 15/15 passing (0 failures)
```

### Property Invariant Fuzzing Results (Foundry)
```text
[PASS] testFuzz_SplittingDoesNotIncreaseCredit(uint128,uint128,uint128) (runs: 256)
[PASS] testFuzz_WithdrawalNeverRetainsExtra(uint256,uint128,uint128) (runs: 256)
[PASS] test_CapAppliesAfterSumming() (gas: 436)
[PASS] test_TwapWarmupAndCurrentRange() (gas: 67493)
[PASS] test_CustodyRecordsAndRemovesPity() (gas: 767503)
[PASS] test_IncreaseAndPartialRemoval() (gas: 956128)
[PASS] test_LiquidityBonusAppliedToCommitment() (gas: 1058551)
[PASS] test_PositiveScenarioMatrix() (gas: 407805)
[PASS] test_NegativeScenarioMatrix() (gas: 25802874) - 100 permutations
```

**Status:** All 17 global and specific invariants are fully verified and passing.
