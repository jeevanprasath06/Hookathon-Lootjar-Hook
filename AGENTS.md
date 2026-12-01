<!-- gitnexus:start -->
# GitNexus — Code Intelligence

This project is indexed by GitNexus as **LootJar** (2825 symbols, 3860 relationships, 151 execution flows). Use the GitNexus MCP tools to understand code, assess impact, and navigate safely.

> If any GitNexus tool warns the index is stale, run `npx gitnexus analyze` in terminal first.

## Always Do

- **MUST run impact analysis before editing any symbol.** Before modifying a function, class, or method, run `gitnexus_impact({target: "symbolName", direction: "upstream"})` and report the blast radius (direct callers, affected processes, risk level) to the user.
- **MUST run `gitnexus_detect_changes()` before committing** to verify your changes only affect expected symbols and execution flows.
- **MUST warn the user** if impact analysis returns HIGH or CRITICAL risk before proceeding with edits.
- When exploring unfamiliar code, use `gitnexus_query({query: "concept"})` to find execution flows instead of grepping. It returns process-grouped results ranked by relevance.
- When you need full context on a specific symbol — callers, callees, which execution flows it participates in — use `gitnexus_context({name: "symbolName"})`.

## Never Do

- NEVER edit a function, class, or method without first running `gitnexus_impact` on it.
- NEVER ignore HIGH or CRITICAL risk warnings from impact analysis.
- NEVER rename symbols with find-and-replace — use `gitnexus_rename` which understands the call graph.
- NEVER commit changes without running `gitnexus_detect_changes()` to check affected scope.

## Resources

| Resource | Use for |
|----------|---------|
| `gitnexus://repo/LootJar/context` | Codebase overview, check index freshness |
| `gitnexus://repo/LootJar/clusters` | All functional areas |
| `gitnexus://repo/LootJar/processes` | All execution flows |
| `gitnexus://repo/LootJar/process/{name}` | Step-by-step execution trace |

## CLI

| Task | Read this skill file |
|------|---------------------|
| Understand architecture / "How does X work?" | `.claude/skills/gitnexus/gitnexus-exploring/SKILL.md` |
| Blast radius / "What breaks if I change X?" | `.claude/skills/gitnexus/gitnexus-impact-analysis/SKILL.md` |
| Trace bugs / "Why is X failing?" | `.claude/skills/gitnexus/gitnexus-debugging/SKILL.md` |
| Rename / extract / split / refactor | `.claude/skills/gitnexus/gitnexus-refactoring/SKILL.md` |
| Tools, resources, schema reference | `.claude/skills/gitnexus/gitnexus-guide/SKILL.md` |
| Index, status, clean, wiki CLI commands | `.claude/skills/gitnexus/gitnexus-cli/SKILL.md` |

<!-- gitnexus:end -->

## graphify

This project has a knowledge graph at graphify-out/ with god nodes, community structure, and cross-file relationships.

When the user types `/graphify`, use the installed graphify skill or instructions before doing anything else.

Rules:
- For codebase questions, first run `graphify query "<question>"` when graphify-out/graph.json exists. Use `graphify path "<A>" "<B>"` for relationships and `graphify explain "<concept>"` for focused concepts. These return a scoped subgraph, usually much smaller than GRAPH_REPORT.md or raw grep output.
- Dirty graphify-out/ files are expected after hooks or incremental updates; dirty graph files are not a reason to skip graphify. Only skip graphify if the task is about stale or incorrect graph output, or the user explicitly says not to use it.
- If graphify-out/wiki/index.md exists, use it for broad navigation instead of raw source browsing.
- Read graphify-out/GRAPH_REPORT.md only for broad architecture review or when query/path/explain do not surface enough context.
- After modifying code, run `graphify update .` to keep the graph current (AST-only, no API cost).

## Repository layout

- `contracts/` — Foundry project for the Uniswap v4 hook. See `contracts/AGENTS.md`.
- `frontend/` — React + Vite dApp. See `frontend/AGENTS.md`.
- `modules/` — per-engine specs and threat matrix (see `modules/README.md`).
- `docs/PARAMETERS.md` — authoritative canonical parameters and validation gates.
- `docs/LOOTJAR_SPEC.md` — canonical product spec.
- `docs/lootjar_confirmed_project_flow.md` — confirmed minute-by-minute behavior.
- `docs/ECONOMIC_VIABILITY_AND_GAS_ASYMMETRY.md` — protocol for handling economic viability, negative-EV attacks, and NatSpec annotations.
- `docs/BUSINESS_LOGIC_AND_REAL_WORLD_AUDIT_PROTOCOL.md` — framework for evaluating smart contract business logic, game theory, and practical execution reality without blindly believing abstract theoretical issues.
- `docs/AUDIT_FINDINGS_TRIAGE_AND_FILTERING_GUIDE.md` — systematic triage guide separating real critical bugs (EVM reverts, type truncations, mathematical insolvency) from blind theoretical findings (MEV leakage myths, phantom free options, self-griefing).
- `docs/THREAT_MODEL_CLARIFICATIONS.md` — evidence-based explanations of commonly misunderstood protocol risks, including block randomness, MEV, and commit/claim behavior.
- `archived/` — historical briefs and early planning drafts preserved for lineage.

## Build & test

```bash
cd contracts && forge build && forge test -vvv
cd frontend && npm install && npm run build
```

## Economic Viability & Agent Directives

Before auditing or implementing smart contracts in this repository, agents **MUST** read `docs/ECONOMIC_VIABILITY_AND_GAS_ASYMMETRY.md`, `docs/BUSINESS_LOGIC_AND_REAL_WORLD_AUDIT_PROTOCOL.md`, and `docs/AUDIT_FINDINGS_TRIAGE_AND_FILTERING_GUIDE.md`.

- **For Auditing Agents:**
  - MUST calculate Expected Net Profit: $E[\Pi] = E[\text{Extractable Value}] - (\text{Gas Cost} + \text{Fees})$.
  - MUST cross-examine alleged issues against real-world user journeys, sunk costs, and competitive mempool realities per `docs/BUSINESS_LOGIC_AND_REAL_WORLD_AUDIT_PROTOCOL.md`.
  - MUST categorize candidate findings into Bucket A (Real Critical Bugs) vs Bucket B (Blind Theoretical Findings) per `docs/AUDIT_FINDINGS_TRIAGE_AND_FILTERING_GUIDE.md`.
  - DO NOT raise theoretical issues as High/Critical if the attack is economically unviable (e.g. burning $5,000 in L1 gas to win a $9 reward) or extinguished by competitive arbitrage (e.g. jar buyout leakage).
  - If an issue is safe on L1 due to gas friction but vulnerable on L2, classify strictly as **Medium / Informational: Context-Dependent Economic Risk (L2-Specific)**, and check whether an architectural guard (like commit-claim) already exists.

- **For Implementing Agents:**
  - Whenever implementing functions subject to economic asymmetry or gas-friction protection, the agent **MUST** add standardized NatSpec tags:
    - `@custom:economic-defense` (explains why the attack is negative-EV / economically unviable).
    - `@custom:gas-asymmetry` (explains L1 vs L2 behavior and documents the architectural guard for low-gas environments).

## Pool Admission Operational Control

`authorizePool` is admin-only. The admin will only initialize a pool after a review. The review covers the asset's real external value, external price/liquidity source, and depth; the admin initializes the reviewed pool and seeds deep liquidity before rewards. `beforeInitialize` requires the callback sender to be the hook owner, so a third party cannot initialize an authorized empty pool; the owner must still execute authorization, initialization, and seeding as one batch or private bundle. Only vetted, externally priced, deep pools are admitted. The code's `MIN_POOL_USD_DEPTH` is a backstop, not the admission standard.

- Follow the pool admission disposition in [FINDINGS.md](docs/FINDINGS.md); it is conditional on the policy being followed.
- Auditing agents **MUST** check the admin pool review/initialization/seed record for any finding that depends on an authorized shallow/low-quality/attacker-controlled pool. If the policy is missing or broken, the relevant pool pricing risk reverts to **High** and requires a TWAP/external price or realized-inflow funding.
- Implementing agents **MUST NOT** weaken the admin-only pool admission/initialization control or add permissionless pool creation.

## Tier 2/3 Benchmark Admission & Anti-JIT Lock Policy

- `setPoolPricing` is admin-only. A Tier 2/3 route is admitted only after reviewing the benchmark's composition, USD-normalized depth over a price band, and price impact for the manipulation size. Volume is not the test; the code's `MIN_BENCHMARK_LIQUIDITY` raw-`L` floor is a backstop. Tier 3 also requires the canonical WETH/USDC pool.
- Follow the benchmark admission disposition in [FINDINGS.md](docs/FINDINGS.md); reclassify the relevant risk to **High** if a thin/non-canonical benchmark is admitted, a route is added without review, a benchmark becomes thin, a non-canonical WETH/USDC pool is registered, or Tier 2/3 cash is enabled without a manipulation-resistant price.
- `authorizePool` requires an explicit `lockBlocks`: `1` for volatile pairs, `100` for correlated stable pairs, valid in `[1, 1_000]`. Re-authorization preserves the stored lock; `setPoolLockBlocks` is the capped mutation path. Do not lower a stable pool's lock toward one block; that reopens capital-backed stable-pair JIT (FA-05, fresh-audit F-05).
- Tax settlement is independent of reward eligibility (FA-02/FA-03). Every authorized pool with `pricingTier != TIER_DISQUALIFIED` advances `blockVolume` and settles the surcharge from the actual executed delta; `MIN_POOL_USD_DEPTH` / `MIN_BENCHMARK_LIQUIDITY` and the impact bound zero **rewards/cash only**. Tier 2/3 meters the configured base-token leg in both directions: quote-specified swaps use the actual unspecified base-token delta. Tier 0 remains exempt.
- Auditing agents **MUST** check both the pool admission record and the benchmark admission record before accepting the documented pool and benchmark pricing risks. Implementing agents **MUST NOT** add a silent one-block default, an uncapped lock setter, or a tax-free reward-gate path.

## Conventions

- Confirmed behavior lives in `docs/lootjar_confirmed_project_flow.md`; do not silently diverge from it.
- `graphify-out/` and `.gitnexus/` are generated, git-ignored indexes — never commit them.
- Graphify is AST-only for now: no model or API key is used for extraction.
