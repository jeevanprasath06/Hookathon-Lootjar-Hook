# Business Logic & Reality-Grounded Audit Protocol

> **Current-flow note:** All eligible swaps use later-block commit-claim. Earlier examples below reflect their review context and do not prove selective non-claiming is impossible; permissionless claiming reduces but does not guarantee liveness. See [current flow](lootjar_confirmed_project_flow.md) and [Sepolia deployment](DEPLOYED_SEPOLIA.md). Historical findings have not been revalidated by this note.
## A Framework for Auditing Agents on Evaluating Smart Contract Mechanics, Game Theory, and Practical Execution Reality

> **Target Audience:** AI Auditing Subagents, Automated Security Scanners, and Human Security Researchers.  
> **Status:** Canonical Protocol Document (Repository Root)  
> **Core Mandate:** An auditing agent must never accept or report theoretical vulnerabilities in a vacuum. It **MUST** cross-examine every alleged issue against the protocol's real-world business logic, practical user journeys, non-refundable capital costs, and competitive market dynamics.

---

## 1. The Reality-Grounded Auditing Principle

Smart contracts do not execute in an abstract mathematical void. They execute on public, adversarial blockchains governed by transaction ordering, mempool competition, non-refundable gas and swap fees, and human economic rationalism.

Automated auditing agents frequently generate **blind findings** because they treat smart contract functions like standalone mathematical derivatives. They identify a theoretical parameter imbalance and immediately assume an exploit exists, without asking:
1. *What did the attacker have to spend or risk to reach this state?*
2. *Does the attacker gain positive wealth after all non-refundable costs are accounted for?*
3. *Does competitive market friction (e.g. MEV searchers, public mempools) naturally extinguish the attack before it can ever be realized?*
4. *Would the proposed fix destroy legitimate user experience (UX) to defend against a phantom threat?*

### The Core Law of Reality-Grounded Auditing
$$\text{Vulnerability Valid} \iff \Delta \text{Wealth}_{\text{attacker}} > 0 \quad \text{AND} \quad \text{Execution Feasible in Real Market Conditions}$$

If an attack requires burning non-refundable capital where $\text{Capital Spent} > \text{Value Extracted}$, or if it relies on market participants acting completely irrationally, it is **NOT a vulnerability**; it is an academic artifact.

---

## 2. Deconstructing the Five Classic "Blind-Audit" Traps

Through the security review of the LootJar protocol, five major archetypes of blind audit findings were identified. Auditing agents must recognize and dismantle these fallacies:

### Trap 1: The Sunk-Capital / Non-Refundable Fee Fallacy
* **The Blind Claim:** *"Smart contract swappers who commit in Block $N$ and claim in Block $N+1$ have a 'free option': they will simulate the roll off-chain in Block $N+1$ and only claim winning rolls, abandoning losing rolls!"*
* **The Reality Check:**
  1. To commit a roll in Block $N$, the user **already executed a real swap and already paid the non-refundable swap fee and surcharge**. That capital is gone forever.
  2. In LootJar, a "losing" roll (Common) **does not charge a penalty or forfeit money**—it awards valuable **+1 Pity Point and +XP**.
  3. If a player refuses to claim a Common roll, they do **not** receive a refund on their swap fee. They simply throw away their pity point!
  4. The only rolls that reset pity are Epic (pity-scaled 8.5× fee refund, up to $500) and Legendary (25% jackpot). No sane user or bot will ever abandon a $500 cash prize to save $1.80 of farmed pity points.
* **Auditing Rule:** An action in Step $N+1$ cannot be classified as a "free option" if non-refundable capital was already committed in Step $N$, and the outcome of the step is strictly non-negative.

---

### Trap 2: The Competitive MEV Vacuum Fallacy
* **The Blind Claim:** *"If the Token Jar collects $10,000 worth of tokens and the buyout threshold is fixed at 500 USDC, a searcher will buy it out for 500 USDC, pocketing $9,500 in profit (95% value leakage)!"*
* **The Reality Check:**
  1. The Token Jar is public and permissionless. Every MEV searcher on Ethereum runs bots monitoring its accumulated balance every second.
  2. Searchers compete in priority gas auctions (PGA) and Flashbots bundles for margins as thin as **$1.00 to $5.00**.
  3. The moment the jar's contents reach **$501 or $505**, a bot will atomically trigger `release()` to capture the $1–$5 margin before a competing bot does.
  4. The jar will **never accumulate $10,000** in normal market operation. Assuming a $10,000 accumulation assumes that 100% of the world's arbitrage bots are completely offline for days.
* **Auditing Rule:** Never calculate value leakage or profit margins based on unrealistic asset accumulation in a permissionless, competitive mempool. Evaluate the system at the competitive equilibrium boundary ($\text{Threshold} + \epsilon$).

---

### Trap 3: The Economic Self-Griefing Fallacy
* **The Blind Claim:** *"Because `hookData` can pass any address, an attacker can submit a swap in a victim's name after they miss a day, wiping the victim's 50-day streak!"*
* **The Reality Check:**
  1. The minimum qualifying swap requires **$30.00 of capital** plus non-refundable swap fees.
  2. If the victim hasn't swapped in 36 hours, the victim's streak is **already broken**. The victim does not have an active streak.
  3. The very next time the victim swaps, their own swap will reset their streak to 1 anyway.
  4. An attacker who spends $30 of real money to trigger a swap for the victim achieves **literally nothing** that the victim's own next swap wouldn't do for free. The attacker has burned their own capital for zero advantage.
* **Auditing Rule:** An attack vector that costs the attacker real capital ($\ge \$30$) to achieve an outcome that would occur naturally without the attack is **self-griefing**, not a protocol vulnerability.

---

### Trap 4: The Over-Engineering / UX Destruction Trap
* **The Blind Recommendation:** *"To prevent any possibility of address spoofing in `hookData`, require an EIP-712 digital signature from the user on every single swap!"*
* **The Reality Check:**
  1. Forcing an EIP-712 signature on every swap requires the end-user to approve **two separate wallet popups** in MetaMask for every trade (one signature, one transaction).
  2. It completely breaks composability with DEX aggregators (1inch, Uniswap Universal Router, CowSwap) that do not support custom EIP-712 hook signatures.
  3. The actual vulnerability can be solved with a simple **1-line logic rule**:
     ```solidity
     // A swap attributed via unauthenticated hookData can advance a streak,
     // but it can NEVER reset or wipe a streak!
     ```
* **Auditing Rule:** Never recommend cryptographic or architectural complexity that degrades user experience or breaks ecosystem composability when a simple contract invariant or logic guard eliminates the threat.

---

### Trap 5: The Static Formula / One-Trade Misapplication
* **The Blind Claim:** *"Gas friction makes grinding impossible: burning $5 gas on L1 to win a $9 reward has an expected loss of -$4,991, so all gacha issues are non-issues!"*
* **The Reality Check:**
  1. Gas friction successfully stops *high-frequency revert-grinding* (attempting 1,000 failed transactions to cherry-pick a win).
  2. But gas friction does **NOT** stop a single-transaction mathematical exploit!
  3. If a game-loop has an algebraic bug where the Epic floor clamps at 7500 and swallows the Rare tier (expanding Epic to 25% odds paying an 8.5× fee), a player can legitimately farm pity with small trades, and then execute a **single $16,000 swap** with guaranteed **+$75 expected profit**.
  4. That trade is legitimate, does not revert, and burns only standard swap gas (~$15 on L1). The attacker nets +$60 profit per roll.
* **Auditing Rule:** Distinguish strictly between **grinding friction** (which gas stops) and **state-machine math bugs** (which execute in a single genuine transaction and drain the treasury regardless of gas price).

---

## 3. The 4-Step Reality-Check Audit Workflow

Before reporting an issue as Medium, High, or Critical, an auditing agent **MUST** execute these four validation steps:

```mermaid
flowchart TD
    Step1["Step 1: Map the Lifecycle\nTrace Inflow, State Change, and Outflow."] --> Step2["Step 2: Calculate Attacker Net Wealth ΔWealth\nAccount for all non-refundable fees & gas."]
    
    Step2 --> CheckWealth{"Is Net Wealth ΔWealth > 0?"}
    CheckWealth -- "No (ΔWealth <= 0)" --> CheckL2{"Does it become profitable on L2?"}
    
    CheckL2 -- "No" --> Discard["DISCARD AS BLIND FINDING / NON-ISSUE"]
    CheckL2 -- "Yes (No code guard)" --> ReportL2["Classify as Context-Dependent (L2-Specific)"]
    
    CheckWealth -- "Yes (ΔWealth > 0)" --> Step3["Step 3: Test Market Dynamics\nWould MEV bots naturally frontrun or extinguish this?"]
    
    Step3 --> IsExtinguished{"Extinguished by Competition?"}
    IsExtinguished -- "Yes (e.g. Bot clears jar at $501)" --> DiscardMarket["DISCARD (Market-Extinguished Scenario)"]
    
    IsExtinguished -- "No (Legitimate Exploit)" --> Step4["Step 4: Formulate Minimal-Friction Fix\nFix with simple logic; avoid UX destruction."]
    Step4 --> ReportCritical["REPORT AS CONFIRMED HIGH / CRITICAL ISSUE"]
```

---

## 3.1 Pool Admission Is a Real Trust Boundary

`authorizePool` is admin-only. The admin will only initialize a pool after a review. This is not a cosmetic deployment step; it defines the protocol's admitted asset set and is a real security control:

1. **Asset review:** the asset must have real external value and a credible price/liquidity source. Junk, illiquid, or attacker-controlled tokens are rejected.
2. **Price review:** the pool must be initialized at a sane price, and the admin must be able to reference an independent price outside the pool.
3. **Depth review:** the pool must be seeded with materially more than the code's $50k backstop. The admin should measure depth over a price band, not just raw `L`.
4. **Initialization and seeding:** the admin initializes the reviewed pool and seeds deep liquidity before rewards are enabled. Do not leave an authorized pool uninitialized or unseeded: `beforeInitialize` only accepts the hook owner, so initialize and seed the reviewed pool in one owner-controlled batch. The attacker must not be the first/dominant LP of a reviewed, admin-initialized pool.
5. **Monitoring:** the admitted pool must remain deep and attacker-uncontrolled; a pool that later becomes shallow is a changed risk state.

Current accepted and unresolved issues: [FINDINGS.md](FINDINGS.md).

## 3.2 Tier 2/3 Benchmark Admission Is a Second Trust Boundary

Tier 2/3 pools contain no USDC; the hook prices them from a benchmark. That makes the benchmark part of the valuation trust boundary:

- **Tier 2:** one hop to a registered `baseToken/USDC` benchmark. The target pool's base token must be one side of the benchmark.
- **Tier 3:** two hops, `baseToken/WETH` then the registered canonical `WETH/USDC` pool. Both legs are checked against the raw-liquidity floor.

The code's `MIN_BENCHMARK_LIQUIDITY` is raw `L`, not USD depth, and it reads live spot. The admission policy must therefore require:

1. **Composition review:** correct base token and side; Tier 2 benchmark must be `baseToken/USDC`; Tier 3 benchmark must be `baseToken/WETH` with the canonical WETH/USDC pool registered.
2. **USD depth over a price band:** not raw `L`, not daily volume. A high-volume pool can still be thin at the active tick.
3. **Price-impact test:** measure what it costs to move the benchmark enough to distort the tax.
4. **Admission record:** target pool, tier, base token/side, benchmark key/id, both legs for Tier 3, depth/impact measurement, reviewer/date, and monitoring owner.
5. **Monitoring and re-review:** a benchmark that later becomes thin is a changed risk state.

Current accepted and unresolved issues: [FINDINGS.md](FINDINGS.md).

## 3.3 Tax Settlement Is Not a Reward Gate (FA-02/FA-03)

A depth gate protects reward quality; it must not become a tax exemption. The hook separates:

- **Tax/decay:** actual executed delta, converted at the pre-swap price (Tier 1) or through the configured base-token route (Tier 2/3). Every authorized pool with `pricingTier != TIER_DISQUALIFIED` advances `blockVolume` and settles the surcharge.
- **Reward:** the same notional only when `MIN_POOL_USD_DEPTH` / `MIN_BENCHMARK_LIQUIDITY` passes.
- **Cash:** exact collected-token value only when the reward basis is non-zero and the impact bound passes.

Tier 2/3 meters the configured base-token leg in both directions. A quote-specified swap uses the actual unspecified base-token delta, so it cannot obtain a free tax path by specifying the quote token. Tier 0 remains exempt by design. Auditors should treat "shallow pool paid no tax" or "one Tier 2/3 direction paid no tax" as a real tax-settlement bug, not as a reward-gating preference.

## 4. Mandatory Audit Verification Checklist

An auditing agent must fill out this checklist for every candidate finding:

- [ ] **1. Non-Refundable Fee Accounting:** Have all upfront swap fees, dynamic surcharges, L1/L2 gas costs, and slippage been subtracted from the gross extractable value?
- [ ] **2. Sunk Capital Integrity:** If alleging a "free option" or "cherry-picking," did the attacker already commit non-refundable capital in a prior step?
- [ ] **3. Competitive Realism:** Does the attack scenario assume that an unhedged, profitable opportunity sits untouched in a public mempool without automated bot competition?
- [ ] **4. Attacker vs. Victim Symmetry:** Does the exploit cost the attacker more capital to execute than the economic damage inflicted on the victim?
- [ ] **5. Single-Transaction vs. Grinding:** Is the attack relying on thousands of reverted transactions, or does a single legitimate transaction yield positive mathematical EV?
- [ ] **6. Context Variable Validity:** Does the finding rely on standard Solidity assumptions that are invalid inside Uniswap v4 hook callbacks (e.g. assuming `msg.sender` is the trader when it is actually the `PoolManager`)?
- [ ] **7. Remediation Friction Check:** Does the proposed remediation preserve standard DEX user experience and ERC-20 / Uniswap v4 composability?
- [ ] **8. Pool Admission Control:** If the finding depends on an authorized shallow/low-quality or attacker-controlled pool, has the admin pool review, initialization, and deep-liquidity seeding record been checked? Apply the disposition in [FINDINGS.md](FINDINGS.md); if the control is missing or broken, reclassify as High.
- [ ] **9. Benchmark Admission Control:** If the finding depends on a Tier 2/3 benchmark, has the benchmark composition, USD depth over a band, and price-impact review been checked? Does moving the benchmark cost more than the tax saved? Apply the disposition in [FINDINGS.md](FINDINGS.md); if the control is missing or broken, reclassify as High.
- [ ] **10. Tax/Reward Separation:** Does the finding rely on a reward depth gate suppressing tax or `blockVolume`? Does it rely on one Tier 2/3 direction avoiding the base-token meter? These are FA-02/FA-03 code issues; the depth gate may zero rewards/cash only.
