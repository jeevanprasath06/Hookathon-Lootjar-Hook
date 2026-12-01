# Economic Viability & Gas-Cost Asymmetry Guide
## Auditing & Development Protocol for High-Friction and Chain-Dependent Attack Vectors

> **Target Audience:** AI Auditing Agents, Human Security Researchers, and Implementing Developers.  
> **Canonical Path:** `ECONOMIC_VIABILITY_AND_GAS_ASYMMETRY.md` (Repository Root)  
> **Applies to:** All contracts in `/contracts/`, specifically `LootJarHook.sol` and connected modules.

---

## 1. Executive Summary & Core Definitions

In smart contract security, theoretical attack vectors frequently exist in protocol logic that cannot be profitably executed in practice due to external friction. When reviewing or implementing smart contracts, agents must distinguish between **real vulnerabilities** and **economically unviable scenarios**.

### 1.1 Core Terms

| Term | Technical Definition | Practical Real-World Impact |
|:---|:---|:---|
| **Economically Unviable Attack** (or **Cost-Prohibitive Attack**) | An attack vector where the total operational execution cost strictly exceeds the maximum extractable value ($\text{Cost} \gg \text{Value}$). | The attacker loses money on every attempt. No rational actor will execute it for financial gain. |
| **Negative-EV Exploit** | An attack where the statistical expected value after gas, protocol fees, and slippage is strictly negative ($E[\text{Net Profit}] < 0$). | Repeated execution leads to deterministic capital decay for the attacker. |
| **Self-Griefing** | An adversarial attempt where the only entity suffering financial or resource loss is the attacker themselves. | The contract and honest participants remain completely solvent and unharmed. |
| **Environment-Dependent Vulnerability** (or **Chain Asymmetry**) | A flaw whose viability depends entirely on the underlying execution layer's gas economics (e.g. Ethereum L1 vs. L2 rollups). | Safe on Ethereum Mainnet due to high gas friction, but potentially exploitable on low-fee L2s if not architecturally guarded. |

---

## 2. The Economic Profitability Formula

Before an auditing agent or researcher flags an issue as a vulnerability, they **MUST** evaluate the **Expected Net Profit ($E[\Pi]$)**:

$$E[\Pi] = \left( \sum_{i=1}^{n} P_i \cdot V_i \right) - \left( C_{\text{gas}} + C_{\text{fee}} + C_{\text{slippage}} \right)$$

Where:
* $P_i$ = Probability of achieving payout tier $i$.
* $V_i$ = Value of payout tier $i$ (strictly bounded by contract caps).
* $C_{\text{gas}}$ = Total cumulative gas burned across all attempts (including reverted transactions).
* $C_{\text{fee}}$ = Non-refundable swap fees and hook surcharges.
* $C_{\text{slippage}}$ = Price impact and execution friction.

### 2.1 The Ethereum Mainnet Example (L1 Friction)
Consider a swapper attempting to **revert-grind** a random roll in `afterSwap`:
* **Revert Cost on L1:** ~$5.00 to $15.00 in gas per reverted transaction.
* **Prize Extracted:** 100× fee rebate on a $30 qualifying swap ($0.09 base fee) = **$9.00 USDC**.
* **Odds:** 0.1% (1 in 1,000 rolls).
* **Cost to Win:** $1,000 \times \$5.00 = \mathbf{\$5,000.00\text{ in gas}}$.
* **Net Return:** $\$9.00 - \$5,000.00 = \mathbf{-\$4,991.00}$ (Suicidal negative-EV).

> **Verdict:** On Ethereum Mainnet, this is **NOT** a fund-loss vulnerability. The contract's treasury is 100% safe.

---

## 3. The L1 vs. L2 Chain Divergence (The Trap of "Proof by Gas Cost")

While gas friction acts as an unyielding natural barrier on Ethereum Mainnet, **relying solely on gas friction for security is a critical anti-pattern on Layer 2 networks**.

```
┌────────────────────────────────────────────────────────────────────────────────────────┐
│                               CHAIN COST DIVERGENCE                                     │
│                                                                                        │
│  [ETHEREUM MAINNET (L1)]                          [LAYER 2 ROLLUPS (Base, Arbitrum)]  │
│  • Gas per tx: $5.00 - $15.00                     • Gas per tx: $0.0005 - $0.002       │
│  • 1,000 Revert Grinds: $5,000+                   • 1,000 Revert Grinds: $0.50 - $2.00 │
│  • Outcome for $9 Prize: -$4,991 (Suicide)        • Outcome for $9 Prize: +$7.00 (PROFIT!)│
│                                                                                        │
│  STATUS: Economically Protected by L1 Gas         STATUS: VULNERABLE WITHOUT CODE GUARD│
└────────────────────────────────────────────────────────────────────────────────────────┘
```

### 3.1 Architectural Rule for Multi-Chain Deployment
When writing or auditing contracts intended for L2 deployment:
1. **Never rely on gas friction as the sole defense.**
2. Contracts **MUST** implement architectural barriers that remain secure even when gas cost approaches zero ($C_{\text{gas}} \to 0$).
3. In LootJar, all eligible swaps commit in block $N$ and are resolved in blocks $N+1$ through $N+256$. This prevents same-transaction revert grinding regardless of gas cost. Block producers can influence block hashes and unclaimed commitments expire.

---

## 4. Directives for AI Auditing Agents

When an AI agent is instructed to audit this codebase, it **MUST** follow this filtering protocol before reporting findings to avoid generating low-value, unwanted noise.

### 4.1 Pre-Reporting Triage Checklist

```mermaid
flowchart TD
    Start["Identified Theoretical Attack Vector"] --> CalcEV["Calculate Expected Net Profit E[Π] after Gas & Fees"]
    CalcEV --> IsProfitable{"Is E[Π] > 0 on Target Chain?"}

    IsProfitable -- "No (E[Π] < 0)" --> CheckChain{"Does it become profitable on L2?"}
    IsProfitable -- "Yes (E[Π] > 0)" --> ReportHigh["Report as HIGH / CRITICAL Vulnerability"]

    CheckChain -- "No (Architectural guard prevents it)" --> Discard["DISCARD / DO NOT REPORT (Economically Unviable)"]
    CheckChain -- "Yes (No code guard, gas is only defense)" --> ReportMed["Report as MEDIUM: L2 Chain-Specific Friction Flaw"]
```

### 4.2 Severity Classification Rules

| Condition | Permissible Severity | Required Remediation |
|:---|:---:|:---|
| Attack burns more gas on the target chain than it extracts ($E[\Pi] < 0$) AND code includes an architectural guard for L2. | **DO NOT REPORT** (or Informational Note) | None needed; system functions as designed. |
| Attack is unprofitable on L1 ($E[\Pi] < 0$), but would be profitable on L2 AND contract lacks an architectural guard. | **Medium Severity** | Implement structural guard (e.g. commit-claim, rate-limiting, EOA checks). |
| **Mathematical / Single-Tx +EV Vector:** Attack extracts positive EV ($E[\Pi] > 0$) without revert grinding (e.g., via pity floor miscalibration or tier distortion) across normal trades. | **HIGH / CRITICAL Severity** | Gas friction does NOT protect against single-trade +EV exploits; math and tier bounds must be fixed directly. |

---

## 5. Critical Distinction: Grinding vs. Structural Mathematical Exploits

Auditing agents must not misapply the economic viability filter to dismiss **genuine mathematical formula flaws**:
1. **Revert-Grinding Attacks:** Involves repeatedly reverting transactions to cherry-pick random outcomes. Protected by gas friction on L1 and commit-claim on L2.
2. **Single-Transaction / State-Machine Exploits:** Involves a rational actor legitimately accumulating on-chain state (e.g., farming pity with legitimate volume) and executing a single trade where payout exceeds fee ($E[\text{Payout}] > \text{Cost}$). Because this occurs in genuine, non-reverting swaps, **gas friction offers zero protection on any chain**. Mathematical bounds and floor clamping (e.g., clamping Epic floor at `7990` to preserve the Rare tier) must be enforced at the contract level.
| Attack is profitable on the target deployment chain ($E[\Pi] > 0$). | **High / Critical Severity** | Immediate mathematical or state-machine redesign required. |

---

## 5. Directives for AI Implementing / Coding Agents

When implementing or modifying smart contracts in this repository, any function that relies on economic friction or negative EV **MUST** be explicitly annotated with standardized NatSpec tags.

### 5.1 Mandatory NatSpec Tags

1. **`@custom:economic-defense`**:
   Must explain:
   - The theoretical vector (e.g., revert grinding, flash-loan volume inflation).
   - Why the vector has strictly negative expected value ($E[\Pi] < 0$).
   - The mathematical proof or economic cost barrier.

2. **`@custom:gas-asymmetry`**:
   Must explain:
   - The behavior on high-gas L1 vs. low-gas L2.
   - The architectural code defense that prevents exploitation when gas is negligible.

### 5.2 Implementation Example

```solidity
/**
 * @notice Resolves gacha rolls and loyalty streak updates for qualifying swaps.
 * @dev Emits GachaRolled and updates user claimable USDC balances.
 * 
 * @custom:economic-defense
 * Theoretical Attack: Revert-grinding via smart contract wrapper.
 * Economic Defense: Under uniform outcomes expected payout is at most 0.6245 * marked surcharge; the gap to the 70% vault allocation depends on actual USDC clearance.
 * On Ethereum Mainnet, 1,000 reverts cost ~$5,000 in gas to extract a $9 reward,
 * making grinding economically suicidal (negative-EV).
 * 
 * @custom:gas-asymmetry
 * L1 vs L2: On L2 rollups, sub-cent gas fees could enable profitable grinding.
 * Architectural Guard: All eligible swaps use a 2-step commit-claim (commit in block N, claim in blocks N+1 through N+256),
 * preventing same-transaction revert grinding even with zero gas cost.
 */
function _executeGachaRoll(address user, uint256 notional, bool towardTarget) internal {
    // ...
}
```

---

## 6. Operational Admission Controls

### 6.1 Pool admission

Pool admission is owner-only. The admin reviews each asset’s real external value, independent price and liquidity source, and depth over a price band. The owner authorizes, initializes, and seeds deep liquidity in one owner-controlled batch or private bundle before enabling rewards. Keep a record of asset, external reference, depth, pool key, initialization and seeding transactions, reviewer, and monitoring owner. Monitor admitted pools; `MIN_POOL_USD_DEPTH` is only a backstop.

Current accepted and unresolved issues: [FINDINGS.md](FINDINGS.md).

### 6.2 Benchmark admission

Benchmark configuration is owner-only. Review the base-token and benchmark composition, external price, USD-normalized depth over a price band, and price impact for the relevant manipulation size. Tier 3 requires the canonical WETH/USDC pool. Maintain the route, depth, impact, reviewer, and monitoring records and re-review routes when liquidity changes. `MIN_BENCHMARK_LIQUIDITY` is a raw-liquidity backstop, not the admission standard.

Current accepted and unresolved issues: [FINDINGS.md](FINDINGS.md).

### 6.3 FA-05 (Fresh Audit F-05) Anti-JIT Lock Is an Architectural Guard

The anti-JIT lock is not an economic-friction defense, so it does not evaporate on cheap L2 gas. It is a block-number check:

- `authorizePool` requires an explicit `lockBlocks` (`1` volatile, `100` stable, valid in `[1, 1_000]`).
- A flash loan must be borrowed and repaid in the same transaction. Add + remove in the same block makes repayment impossible, so **atomic flash-loan JIT has $E[\Pi] < 0$ by construction** regardless of gas price.
- A capital-backed JIT needs no loan. On a volatile pair, one block of price risk is the economic defense; on a stable pair that risk is negligible, so the 100-block policy is the defense.
- The owner-only `setPoolLockBlocks` is capped at 1,000 blocks, bounding a retroactive LP freeze to ~3.3 hours on L1.
- **Residual:** lowering a stable pool's lock toward one block reopens capital-backed stable JIT. That is a security-relevant policy change, not routine tuning.

### 6.4 FA-02/FA-03 Tax/Depth Separation

The depth gate is an anti-sybil reward control, not a tax exemption. Treating it as a tax gate creates a **negative-EV state for the protocol**, not an attack cost for the user:

- A Tier 1 pool below `MIN_POOL_USD_DEPTH` pays 0% instead of the integral surcharge and does not advance `blockVolume`. The avoided tax is up to ~$64.93 per pool per block.
- A quote-specified Tier 2/3 swap previously returned zero notional, making one direction of every configured pool tax-free.

The fix separates the two bases:

- **Tax/decay:** actual executed delta, converted at the pre-swap price (Tier 1) or through the configured base-token route (Tier 2/3). No depth gate; `blockVolume` always advances for non-disqualified pools.
- **Reward:** the same value only when `liquidityOk` passes.
- **Cash:** exact collected-token value only when the reward basis is non-zero and the impact bound passes.

**Economic triage:** this is not a new attack surface; it removes a protocol-revenue leak. A shallow pool can still be wash-traded for tax, but it earns zero rewards, preserving the anti-sybil gate. Tier 0 remains intentionally exempt. A misconfigured Tier 2/3 route whose base token is absent from the pool key still yields zero tax basis; that is an admin configuration failure, not a user-exploitable bypass.

## 7. Summary Check

Before committing code or submitting an audit:
- [ ] Has every function exhibiting economic asymmetry been annotated with `@custom:economic-defense` and `@custom:gas-asymmetry`?
- [ ] Does any reported issue demonstrate a real positive expected return ($E[\Pi] > 0$) taking into account real transaction gas?
- [ ] Are low-fee L2 execution paths architecturally protected against zero-friction grinding?
- [ ] If a finding depends on an authorized shallow/low-quality/attacker-controlled pool , is the admin pool-review/initialization/deep-seed record present? Check [FINDINGS.md](FINDINGS.md) and reclassify as High if the control is absent or broken.
- [ ] If a finding depends on a Tier 2/3 benchmark , is the benchmark admission record present (USD depth over a band, price impact, both legs for Tier 3)? Is the cost to move the benchmark greater than the tax saved? Check [FINDINGS.md](FINDINGS.md) and reclassify as High if the control is absent or broken.
- [ ] Does every authorized non-disqualified swap advance `blockVolume` and settle tax regardless of reward depth? Does each Tier 2/3 direction meter the configured base-token leg? If not, the finding is a tax-settlement bug (FA-02/FA-03), not a reward-gating issue.
