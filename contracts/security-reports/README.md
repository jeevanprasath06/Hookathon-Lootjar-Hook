# Security Reports

Local-only tooling results for LootJar.

- [AUDIT_PLAN_COMPLETION.md](./AUDIT_PLAN_COMPLETION.md) — phase-by-phase evidence that the audit plan ran
- [FIX_VERIFICATION.md](./FIX_VERIFICATION.md) — selected contract fixes and regression coverage
- [AUDIT_SUMMARY.md](./AUDIT_SUMMARY.md) — consolidated verdict, findings, and required actions
- [AUDIT_REPORT.md](./AUDIT_REPORT.md) — 3-pass solidity-auditor assembled report (3 findings, 14 leads)
- [MYTHRIL_REPORT.md](./MYTHRIL_REPORT.md) — symbolic analysis and triage
- Slither is available as a local static-analysis runner; generated JSON is not committed.
- [ECHIDNA_REPORT.md](./ECHIDNA_REPORT.md) — stateful property campaigns
- [COVERAGE.txt](./COVERAGE.txt) — final `forge coverage --ir-minimum` summary
- [FIZZ_CAMPAIGN.log](./FIZZ_CAMPAIGN.log) — Fizz/Echidna entry-point campaign
- [ECHIDNA_CURRENT.log](./ECHIDNA_CURRENT.log) — current-code campaign
- `fizz_data/report.md` — Fizz suite summary
- `x-ray/` — pre-audit report, entry points, invariants, architecture

Raw Mythril and Slither output, Echidna corpus, and coverage data are git-ignored.

Regenerate:

```bash
cd contracts
./scripts/mythril-analyze.sh
./scripts/slither-analyze.sh
echidna test/echidna/LootJarEchidna.sol --contract LootJarEchidna --config echidna/echidna.yaml
echidna test/fizz/FuzzTester.sol --contract FuzzTester --config echidna.yaml
```

No deployment, broadcast, signing, or live transaction is performed by these scripts.
