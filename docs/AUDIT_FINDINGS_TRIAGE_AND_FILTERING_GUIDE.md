# Audit Findings Triage & Filtering Guide

> **Current-flow note:** All eligible swaps use later-block commit-claim. Earlier examples below reflect their review context and do not prove selective non-claiming is impossible; permissionless claiming reduces but does not guarantee liveness. See [current flow](lootjar_confirmed_project_flow.md) and [Sepolia deployment](DEPLOYED_SEPOLIA.md). Historical findings have not been revalidated by this note.
## Systematically Separating Fatal Smart Contract Vulnerabilities from Blind Theoretical Findings

> **Target Audience:** AI Auditing Agents, Security Reviewers, Protocol Engineers, and Bug Bounty Triagers.  
> **Status:** Canonical Protocol Governance Document (Repository Root)  
> **Complements:** [BUSINESS_LOGIC_AND_REAL_WORLD_AUDIT_PROTOCOL.md](file:///home/sparkout/Hook/docs/BUSINESS_LOGIC_AND_REAL_WORLD_AUDIT_PROTOCOL.md) and [ECONOMIC_VIABILITY_AND_GAS_ASYMMETRY.md](file:///home/sparkout/Hook/docs/ECONOMIC_VIABILITY_AND_GAS_ASYMMETRY.md).  
> **Core Mandate:** Never accept an audit finding at face value. Every reported issue must be triaged into **Bucket A (Real Critical Bugs)** or **Bucket B (Blind Theoretical Findings)** based on runtime EVM execution, market competition, net capital extraction, and user experience impact.

---

## 1. The Two-Bucket Triage Taxonomy

Audit reports in DeFi often mix catastrophic execution crashes with academic, negative-EV edge cases. This confusion leads engineering teams to waste cycles implementing complex cryptographic bandages that damage user experience, while missing fatal bugs that crash core liquidity pools.

To prevent this, every candidate finding must be categorized into one of two mutually exclusive buckets:

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                       AUDIT FINDING TRIAGE TAXONOMY                         │
├──────────────────────────────────────┬──────────────────────────────────────┤
│    BUCKET A: REAL CRITICAL BUGS      │ BUCKET B: BLIND THEORETICAL FINDINGS │
│            (MUST FIX)                │         (DISCARD / LOW-PRIO)         │
├──────────────────────────────────────┼──────────────────────────────────────┤
│ 1. EVM Runtime Reverts & Deadlocks   │ 1. Theoretical MEV Accumulation      │
│ 2. Missing Access Control on Hooks   │ 2. Phantom Sunk-Capital Options      │
│ 3. Hook Context Misunderstandings    │ 3. Economic Self-Griefing Attacks    │
│ 4. Variable Type Width Truncations   │ 4. Over-Engineered UX Destroyers     │
│ 5. Formula Asymmetries & Split Arb   │ 5. High-Frequency Gas Revert Grinds  │
│ 6. Decimal & Numéraire Mismatches    │ 6. Storage Packing & Micro-Gas Trivia│
│ 7. Game Loop Probability Collapses   │ 7. Off-Chain Legal / Regulatory FUD  │
│ 8. Treasury Insolvent Entitlements   │ 8. Intentional Quest Simplifications │
└──────────────────────────────────────┴──────────────────────────────────────┘
```

---

## 2. Bucket A: Real Critical Bugs (In-Depth Dissection)

Bucket A findings represent **code-level flaws** that break core invariants, cause transaction reverts for benign users, allow unprivileged state manipulation, or mathematically drain the protocol treasury in a single legitimate transaction.

---

### Category A.1: EVM Runtime Reverts & Call Boundary Violations
* **Definition:** Violating the EVM call lifecycle, re-entrancy locks, or Uniswap v4 lock boundaries, causing legitimate user transactions to crash and revert.
* **Canonical Case Study (F-06): The Nested Unlock Crash**
  * *Code Pattern:* Inside Uniswap v4's `afterSwap` callback, a hook function calls `donateLpReserve()`, which in turn attempts to call `poolManager.unlock(...)`.
  * *Why It Is Fatal:* When `afterSwap` executes, the Uniswap v4 `PoolManager` is **already locked** (executing inside an active `unlock` session). Calling `poolManager.unlock()` again triggers a nested unlock attempt, which instantly reverts with `AlreadyUnlocked()`.
  * *Real-World Impact:* **100% of swaps through the pool revert**, permanently freezing all trading.
  * *Resolution:* Never call `unlock()` inside a hook callback. Instead, take or settle deltas directly with the `PoolManager` using the transient accounting balance or native hook delta returns.

---

### Category A.2: Missing Access Control on External Callbacks
* **Definition:** Public or external hook callbacks that fail to enforce caller authentication, allowing arbitrary external accounts to trigger internal hook logic.
* **Canonical Case Study: Missing `onlyPoolManager` Guard**
  * *Code Pattern:*
    ```solidity
    // VULNERABLE: Anyone can call this directly!
    function afterSwap(address sender, PoolKey calldata key, IPoolManager.SwapParams calldata params, BalanceDelta delta, bytes calldata hookData) external returns (bytes4, int128) {
        _processLootMechanics(sender, key, params);
        return (IHooks.afterSwap.selector, 0);
    }
    ```
  * *Why It Is Fatal:* An attacker can directly invoke `afterSwap` with spoofed parameters, forging trade volume, claiming payouts, or manipulating decay state without executing a real trade or depositing tokens into the pool.
  * *Resolution:* Strictly guard all Uniswap v4 hook callbacks with:
    ```solidity
    modifier onlyPoolManager() {
        if (msg.sender != address(poolManager)) revert CallerNotPoolManager();
        _;
    }
    ```

---

### Category A.3: Context Variable Misunderstandings in Hooks
* **Definition:** Using standard Solidity context assumptions that do not hold inside Uniswap v4 hooks.
* **Canonical Case Study: The `tx.origin == msg.sender` EOA Check**
  * *Code Pattern:* A hook checks `require(tx.origin == msg.sender, "Must be EOA")` to prevent smart contracts from rolling gacha.
  * *Why It Is Fatal:* Inside a Uniswap v4 hook callback, `msg.sender` is **ALWAYS the `PoolManager`** contract, while `tx.origin` is the end user. Therefore, `tx.origin == msg.sender` is **mathematically impossible** for normal users!
  * *Real-World Impact:* Reverts 100% of swaps, completely bricking the hook for all users (EOAs and contracts alike).
  * *Resolution:* Authenticate caller identity via the `sender` argument passed by `PoolManager` into the callback, or require EOA verification at the router/periphery level.

---

### Category A.4: Variable Type Width Truncations & Overflows
* **Definition:** Using undersized integer types (`uint24`, `uint32`) that overflow or saturate under standard token amounts or decimals.
* **Canonical Case Study: `uint24` Volume Overflow**
  * *Code Pattern:* Storing cumulative swap volume or qualifying threshold as `uint24`.
  * *Why It Is Fatal:* The maximum value of `uint24` is $2^{24} - 1 = 16,777,215$. In USDC (6 decimals), this is only **$16.77 USDC**. In ETH (18 decimals), it is $0.000000000016$ ETH.
  * *Real-World Impact:* A normal $30.00 swap instantly overflows the accumulator, resetting or corrupting state.
  * *Resolution:* Standardize all volume, liquidity, and token balances to `uint128` or `uint256`.

---

### Category A.5: Mathematical Asymmetries & Split-Volume Arbitrage
* **Definition:** Non-linear fee or decay curves implemented as discrete Riemann staircases that allow traders to gain unfair fee discounts by splitting trades.
* **Canonical Case Study: Discrete Steps vs. Continuous Integral Decay**
  * *Code Pattern:* Surcharge calculation based on snapshot volume $V$ at swap end rather than integrating the marginal rate over $[V_0, V_0 + \Delta V]$.
  * *Why It Is Fatal:* A trader executing a single $10,000 trade pays a high surcharge, whereas a bot splitting the trade into ten $1,000 trades inside the same block pays a fraction of the surcharge, bypassing the anti-mev mechanism.
  * *Resolution:* Implement continuous closed-form integral decay:
    $$S(\Delta V) = \int_{V_0}^{V_0 + \Delta V} f(v) \, dv$$
    Guaranteeing that $\sum S(\Delta V_i) = S(\sum \Delta V_i)$.

---

### Category A.6: Numéraire & Decimal Scaling Mismatches
* **Definition:** Applying 18-decimal (`WAD`) math constants directly to 6-decimal assets (e.g. USDC/USDT) without proper normalization.
* **Canonical Case Study: The 1e12 Scaling Explosion**
  * *Code Pattern:* Computing pity points as `(swapAmount * 1e18) / PITY_UNIT`.
  * *Why It Is Fatal:* For 6-decimal USDC, $30.00 is represented as $30 \times 10^6$. Multiplying by $10^{18}$ scales it to $30 \times 10^{24}$, awarding 3,000,000 pity points on a single $30 trade, permanently draining the prize pool on the first roll.
  * *Resolution:* Normalize all inputs to asset native units before scaling, or use strictly typed math libraries.

---

### Category A.7: Game Loop Probability Collapses (Tier Swallowing)
* **Definition:** Dynamic pity or boost curves that adjust probability thresholds until higher tiers completely eliminate intermediate prize tiers.
* **Canonical Case Study: Clamped Epic Floor Swallowing Rare Tier**
  * *Code Pattern:* If the Epic threshold is clamped down to 7500 at max pity, while Rare is defined on the range [7500, 8999].
  * *Why It Is Fatal:* When Epic threshold reaches 7500, the Rare range $[7500, \min(8999, \text{EpicThreshold})]$ has width 0. Rare is completely swallowed, and Epic odds expand to 25.00%. At an 8.5× fee refund capped at $500, this creates a **strictly positive mathematical expected value (+EV)** where players farm pity and then execute a single large trade to guarantee risk-free profit from the treasury.
  * *Resolution:* Clamp the Epic pity floor strictly at **7990**, preserving a minimum 10.00% window for Rare [7990, 8990] and capping Epic odds at 20.00%, ensuring player EV remains negative.

---

### Category A.8: Treasury Solvency Decoupling
* **Definition:** Awarding refunds, rebates, or cash prizes to trades where the protocol collected zero surcharge or revenue.
* **Canonical Case Study: Rebating Uncollected Fees**
  * *Code Pattern:* An Epic roll triggers an 8.5× fee refund based on total swap fee, even if the trade occurred during a 0-decay window where the LootJar hook collected $0 surcharge.
  * *Why It Is Fatal:* The hook pays out cash from the vault that was never paid into the vault by that user, directly subsidizing normal DEX trading out of LP and treasury reserves.
  * *Resolution:* Fee refunds must be strictly capped by:
    $$\text{Refund} = \min\left(10 \times \text{Surcharge}_{\text{collected}}, \; \$500 \text{ USDC}\right)$$

---

## 3. Bucket B: Blind / Theoretical Findings (In-Depth Dissection)

Bucket B findings sound dangerous in an academic vacuum, but collapse under real-world analysis. They are either **physically impossible in competitive markets**, represent **economic self-harm**, or propose **toxic remediations** that destroy protocol usability.

---

### Example B.1: The "95% Jar Buyout Leakage" Myth
* **The Theoretical Claim:** *"The Token Jar collects tokens and allows a buyout when threshold $T = 500$ USDC is met. If the jar accumulates $10,000 of tokens, a searcher will buy it out for 500 USDC and steal $9,500 of protocol value!"*
* **The Real-World Counter-Proof:**
  1. The jar contract is public, open-source, and permissionless.
  2. Hundreds of MEV bots continuously monitor the token jar on-chain and in the mempool.
  3. Searchers compete in Priority Gas Auctions (PGA) for margins as low as **$1.00 to $5.00**.
  4. The absolute instant the jar's contents equal **$501.00**, a bot will atomically execute the buyout to harvest the $1 profit before any other bot does.
  5. The jar **never accumulates $10,000** unless every arbitrageur and bot in Web3 ceases to exist for multiple weeks.
* **Triage Verdict:** **DISCARD (Market-Extinguished Theoretical Scenario).**

---

### Example B.2: The Contract Wallet "Free Option" Fallacy
* **The Theoretical Claim:** *"Smart contract swappers can commit a roll in Block $N$, simulate the result in Block $N+1$, and if they roll Common, they simply abandon the claim. This gives them a 'free option' to only claim winning rolls!"*
* **The Real-World Counter-Proof:**
  1. **Non-Refundable Sunk Cost:** To commit the roll in Block $N$, the swapper **already executed a real swap and paid non-refundable swap fees and surcharges**. That capital is gone forever.
  2. **Non-Negative Reward:** A Common roll does **NOT** penalize the player. It awards **+1 Pity Point and +XP**.
  3. **Irrational Abandonment:** Abandoning a Common roll does not refund the swap fee. It only destroys the player's pity point.
  4. The only rolls that consume pity are Epic (8.5× fee refund up to $500) and Legendary (25% jackpot). No rational actor will ever abandon a $500 cash win to keep $1.80 worth of pity.
* **Triage Verdict:** **DISCARD (Sunk Capital Fallacy / Irrational Action).**

---

### Example B.3: The `hookData` Streak-Wiping Self-Griefing Myth
* **The Theoretical Claim:** *"Anyone can pass any `recipient` in `hookData`. An attacker can submit a swap for a victim after the victim misses a day, resetting the victim's 50-day streak!"*
* **The Real-World Counter-Proof:**
  1. A qualifying swap requires **$30.00 of capital** plus swap fees.
  2. If the victim hasn't swapped for 36 hours, their streak is **already expired** under protocol rules.
  3. The victim's next natural swap will reset their streak anyway.
  4. An attacker who spends $30 of their own money to execute a swap for the victim has spent $30 to do what time and the victim's own next swap would do for free.
* **Triage Verdict:** **DISCARD (Economic Self-Griefing / Zero Marginal Impact).**  
  *(Note: Apply the 1-line guard `if (!isSender) doNotResetStreak();` as a hygiene fix without breaking UX).*

---

### Example B.4: The Mandatory EIP-712 Dual-Signature "Trap"
* **The Theoretical Recommendation:** *"To guarantee that `recipient` cannot be spoofed, require every user to produce an off-chain EIP-712 cryptographic signature before every swap."*
* **Why This Recommendation is Destructive:**
  1. **Destroys User Experience:** Every user must sign an off-chain message popup, wait, and then sign the transaction popup in their wallet.
  2. **Breaks Aggregators:** 1inch, Uniswap Universal Router, CowSwap, and Odos route swaps through standard interfaces. None of them support interactive off-chain hook signatures. This would isolate the pool from 90% of DEX trading volume.
  3. **Unnecessary:** The only real concern with unauthenticated `hookData` is malicious state reset, which is solved by a simple code invariant without any signatures.
* **Triage Verdict:** **REJECT REMEDIATION (Architectural Over-Engineering).**

---

### Example B.5: High-Frequency Revert-Grinding in Gas-Constrained Networks
* **The Theoretical Claim:** *"An attacker will submit 10,000 transactions and revert the ones that do not hit a Rare roll, grinding the jackpot."*
* **The Real-World Counter-Proof:**
  1. On Ethereum L1, a reverted swap burns ~80,000 gas ($\approx \$3.00 - \$8.00$). Grinding 100 reverts costs $300 to $800 to chase a $9.00 prize (Net Expected Profit: -$791).
  2. On L2, commit-claim blocks same-block simulation.
* **Triage Verdict:** **DISCARD ON L1 / CLASSIFY AS CONTEXT-DEPENDENT (L2) ONLY IF ARCHITECTURAL GUARD IS MISSING.**

---

### Example B.6: Storage Packing & Micro-Gas Trivia
* **The Theoretical Claim:** *"A user profile struct uses 2 storage slots instead of 1 slot. This is a Medium severity storage optimization vulnerability."*
* **The Real-World Counter-Proof:**
  1. Sub-optimal storage packing is an informational gas efficiency observation, not a vulnerability.
  2. It poses zero threat to user funds, contract state, or execution validity.
* **Triage Verdict:** **DOWNGRADE TO INFORMATIONAL / GAS OPTIMIZATION.**

---

## 4. Case Studies and Current Dispositions

Current accepted and unresolved issues are recorded in [FINDINGS.md](FINDINGS.md). Historical audit material is preserved in the archives under `audit/`.

## 4.1 Pool and Benchmark Admission

The admin-only pool and benchmark review, initialization, seeding, depth monitoring and record requirements remain mandatory. See [PARAMETERS.md](PARAMETERS.md) and [FINDINGS.md](FINDINGS.md) for the policy and current risk dispositions.

### 4.3 Security Controls

Pool lock values are explicit and bounded. Tax settlement and volume advancement use actual executed deltas independently of reward eligibility. Tier 2/3 meters the configured base-token leg in both directions.

## 5. Automated Triage Decision Tree for AI Agents

Auditing agents must execute this logic flow before outputting any audit issue:

```mermaid
flowchart TD
    Issue[Candidate Issue Identified] --> Q1{Does this cause an EVM revert<br/>for normal users or break access control?}
    
    Q1 -- Yes --> BucketA_Revert[Classify as BUCKET A: Real Critical Bug]
    Q1 -- No --> Q2{Does a single transaction yield<br/>guaranteed net profit ΔWealth > 0?}
    
    Q2 -- Yes --> Q3{Does the profit come from code math/logic<br/>rather than uncompetitive bot assumptions?}
    Q3 -- Yes --> BucketA_Math[Classify as BUCKET A: Real Math / Treasury Bug]
    Q3 -- No (Assumes $10k jar sits idle) --> BucketB_MEV[Classify as BUCKET B: Market-Extinguished Myth]
    
    Q2 -- No --> Q4{Does the exploit require non-refundable<br/>capital where Cost > Damage?}
    Q4 -- Yes --> BucketB_SelfGrief[Classify as BUCKET B: Costly Self-Griefing]
    Q4 -- No --> Q5{Is the issue an off-chain concern<br/>or micro-gas storage layout?}
    
    Q5 -- Yes --> BucketB_Trivia[Classify as BUCKET B: Informational / Gas Trivia]
    Q5 -- No --> Q6{Does fixing this require destroying UX<br/>e.g. dual EIP-712 popups for swaps?}
    
    Q6 -- Yes --> BucketB_UX[Classify as BUCKET B: Over-Engineering Anti-Pattern]
    Q6 -- No --> ManualReview[Flag for Focused Human Review]
```

---

## 6. Verification and Reporting Mandate

When preparing audit deliverables or reviewing issues:

### For Bucket A Findings (Confirmed Bugs)
The agent **MUST** provide:
1. **Root Cause:** Exact line and variable where EVM boundary, math, or access control fails.
2. **Deterministic PoC:** Concrete numbers demonstrating the failure or positive-EV extraction.
3. **Zero-UX-Friction Remediation:** A clean, minimal code fix that does not degrade user experience or aggregator composability.

### For Bucket B Findings (Theoretical Claims)
The agent **MUST** dismiss the finding with a structured disclaimer:
> *"Dismissed under [AUDIT_FINDINGS_TRIAGE_AND_FILTERING_GUIDE.md](file:///home/sparkout/Hook/docs/AUDIT_FINDINGS_TRIAGE_AND_FILTERING_GUIDE.md) (Bucket B). Attack is economically unviable ($\Delta \text{Wealth} \le 0$), naturally extinguished by mempool competition, or represents costly self-griefing. No code modification required."*
