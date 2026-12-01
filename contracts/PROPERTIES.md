# LootJar Properties

> Historical campaign evidence below describes the versions tested at the time; it does not independently validate the 2026-11-29 release-accounting and oracle changes. See the current flow in [Module 03](../modules/03_MODULE_TJAR_CONSOLIDATION.md) and [Module 04](../modules/04_MODULE_ACTIVE_CURATION_QUESTS.md).

Status: Previously implemented and executed by `test/fizz/FuzzTester.sol` (Echidna), `test/LpPityMath.t.sol`, `test/LpPityValuator.t.sol`, `test/LootPositionCustody.t.sol`, and `test/scenarios/Module05GachaScenarios.t.sol`.

## Global Properties

- [x] **GL-01 — Vault identity.** `lootVaultUsdc + curatedLpReserveUsdc + reservedForClaims == totalUsdcReceived - totalUsdcPaidOut - totalUsdcDonated`, and `usdc.balanceOf(hook) == accounted`.
- [x] **GL-02 — Split bounds.** Cumulative vault side `<= 70%`; LP side `>= 30%`, with per-sync rounding remainder to LP.
- [x] **GL-03 — Reserved solvency.** `claimableUsdc[actor] <= reservedForClaims <= usdc.balanceOf(hook)`.
- [x] **GL-04 — Router cleanliness.** Swap and liquidity routers retain no USDC/WETH after any action.
- [x] **GL-05 — Pool authorization.** The base pool remains authorized after setup.

## Specific Properties

- [x] **SP-01 — Shallow-pool tax isolation.** A successful shallow-pool swap advances that pool's volume and settles tax, does not create a reward commitment, and does not mutate the deep pool's decay state.
- [x] **SP-02 — Pity cap.** `userStreaks[actor].pityPoints <= 20` at every state.
- [x] **SP-03 — Pool config bounds.** Every authorized pool keeps `1 <= lockBlocks <= 1000`, `pricingTier <= 3`, and `minQualifyingSwap > 0`.
- [x] **SP-04 — Tax basis advances.** A successful deep-pool swap advances `blockVolume` and increases the jar balance.
- [x] **SP-05 — Tier 2/3 both directions taxed.** A successful DAI→WETH and WETH→DAI swap on a Tier 2 pool advances volume and collects tax in both directions.
- [x] **SP-06 — Anti-JIT same-block block.** Add + remove in the same transaction reverts under the configured lock.
- [x] **SP-07 — Commitment same-block gate.** A commitment cannot be claimed in its commit block.
- [x] **SP-08 — Streak authentication.** A third-party swap cannot wipe an expired victim streak.
- [x] **SP-09 — TWAP quest gate.** `hasTwapWindow` cannot be true before the 1,800-second seed window.
- [x] **SP-10 — TokenJar releaser lock.** After setup, the jar releaser is non-zero and permanently locked.
- [x] **SP-11 — Expected payout bound (Option B).** Under uniform outcomes and before payout caps, $\mathbb{E}[\text{Payout}] = 0.6245 \times \text{surcharge}$ is the theoretical upper bound across all valid thresholds $t \in [7990, 9490]$, verified in `LootVaultLib.t.sol` and `Module05GachaScenarios.t.sol`.
- [x] **SP-12 — No dust pity.** Reconciled: `GachaEngine.pityIncrement` sub-unit behavior is covered by `Gacha.t.sol`.
- [x] **SP-13 — LP Pity Credit Round-Down.** `LpPityMath.credit(v1 + v2) >= LpPityMath.credit(v1) + LpPityMath.credit(v2)`. Fuzz tested (256 runs) in `LpPityMath.t.sol`.
- [x] **SP-14 — LP Pity Debit Round-Up.** `LpPityMath.debit(c, r, tot)` rounds up; full withdrawal zeroes credit; partial withdrawals cannot retain excess credit. Fuzz tested (256 runs) in `LpPityMath.t.sol`.
- [x] **SP-15 — Combined Effective Pity Cap.** `LpPityMath.effective(swapPity, lpPoints, 20) <= 20` holds for all uint16/uint256 inputs. Tested in `LpPityMath.t.sol`.
- [x] **SP-16 — Custody TWAP Warmup & Deviation Gate.** `LpPityValuator.quote` returns 0 if `!hook.hasTwapWindow(id)` or $|tick - twapTick| > 100$. Tested in `LpPityValuator.t.sol`.
- [x] **SP-17 — Custody Non-Transferability.** Positions minted to `LootPositionCustody` remain owned by custody; only the original depositor can modify or burn. Tested in `LootPositionCustody.t.sol`.

## Campaign Evidence

- Stateful Echidna suite: `test/fizz/FuzzTester.sol` (5,040 calls, 15/15 passing, seed `4546212782932494473`).
- Subsystem property & fuzz suites: `test/LpPityMath.t.sol` (512 fuzz runs), `test/LpPityValuator.t.sol`, `test/LootPositionCustody.t.sol`, and `test/scenarios/Module05GachaScenarios.t.sol` (100 scenario permutations). All passing with 0 failures.
