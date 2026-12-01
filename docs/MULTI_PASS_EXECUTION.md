# MULTI_PASS_EXECUTION.md — Comprehensive 10-Pass Deep Security Review

> **Historical snapshot:** Descriptions and proposed fixes below reflect an earlier code version. Immediate-roll and `tx.origin` fallback proposals are superseded; all eligible swaps now use later-block commit-claim. For the current flow and deployment see [lootjar_confirmed_project_flow.md](lootjar_confirmed_project_flow.md) and [DEPLOYED_SEPOLIA.md](DEPLOYED_SEPOLIA.md). Historical audit findings are preserved and have not been revalidated by this notice.

**Date**: November 27, 2026  
**Auditor**: Senior Smart Contract Security Auditor, DeFi Economic Auditor & Adversarial Researcher  
**Scope**: 20 Contracts/Libraries, 90 Functions (`F-001` through `F-090`)  

---

## Pass 1: Function-Level Security Analysis (Phase 7)
Every single inventoried function (`F-001` to `F-090`) was examined in isolation against:
- **Access Control**: `onlyOwner` restricts pool authorization, pricing setup, lock adjustments, and LP reserve donations. `onlyPoolManagerCallback` enforces callbacks from Uniswap v4's singleton manager. `onlyCustody` strictly guards `LpPityLedger` credit mutations.
- **Reentrancy**: State-modifying entry points (`claimUsdc`, `claimRewards`, `claimRoll`, `syncUsdc`, `donateLpReserve`, `custody.openPosition`, `increase`, `decrease`, `close`) use `nonReentrant` locks.
- **Unsafe Casting**:
  - `LootJarHook.sol`: Checked typecasts. Min swap USD is `uint128` (preventing `uint24` truncation). Surcharge is bounded by `type(int128).max`. Commitments clamp values to `uint96`.
  - `LpPityMath.sol`: Credits and debits are verified under bounds; `effective` clamps sum at `uint16(cap)`.
- **Zero Address Validation**: Constructor and configuration setters validate non-zero addresses for manager, tokenJar, usdc, custody, ledger, and valuator.
- **Division by Zero**: All denominators in `DecayMath`, `LootVaultLib`, `PricingLib`, `TwapOracle`, and `LpPityMath` are explicitly checked or guarded by non-zero requires/clamps.

---

## Pass 2: Cross-Function Interaction Audit (Phase 8)
We audited multi-function call sequences within and across contracts:
- `custody.openPosition` $\to$ `custody.decrease` (Same Block): Blocked by `AntiJIT_Locked`.
- `custody.openPosition` $\to$ `custody.increase` $\to$ `custody.close` (Subsequent Blocks): Succeeded; credits aggregate and are cleanly wiped upon close.
- `custody.decrease` (partial) $\to$ `custody.increase`: Position remains active in custody; credits scale down on removal and scale up on addition.
- `beforeSwap` $\to$ `afterSwap`: State cleanly transferred via transient storage (EIP-1153) and cleared at transaction conclusion.
- `swap` (Contract) $\to$ `claimRoll` (Block $N$): Blocked by `ClaimTooSoon()`.
- `swap` (Contract) $\to$ `claimRoll` (Block $N+1$): Succeeded; resolves roll and credits USDC.
- `claimRoll` $\to$ `claimRoll` (Repeated): Second call blocked by `InvalidCommitment()`.
- `syncUsdc` $\to$ `claimUsdc`: Clean separation of global vault state and pull-based user claims.

---

## Pass 3: Cross-Contract Call Flow Audit (Phase 9)
We traced full call graphs across contract boundaries:
1. `User -> PoolManager.swap() -> Hook.beforeSwap() -> Hook.afterSwap() -> TokenJar`:
   - Caller validation: `PoolManager` authenticated via `onlyPoolManagerCallback`.
   - Asset delivery: Surcharge taken via `poolManager.take()` directly into `TokenJar`.
   - Fee valuation: Surcharge valued in 6-decimal USDC using pre-swap price; neither direction of Tier 2/3 can bypass settlement.
2. `User -> Custody.openPosition() -> PositionManager -> PoolManager -> Valuator -> Ledger`:
   - Custody transfers tokens via `Permit2` to `PositionManager`.
   - Custody calls `valuator.quote()`.
   - Valuator reads pool slot0 and TWAP tick. If valid, returns USDC principal.
   - Custody calls `ledger.recordAdd()`. Ledger verifies caller is custody.
3. `Searcher -> ExchangeReleaser.release() -> TokenJar.release() -> Hook`:
   - Searcher sends clean USDC to hook; `TokenJar` transfers accumulated fees to searcher.
   - Hook accounts USDC via `syncUsdc()`.

---

## Pass 4: Economic & Accounting Conservation Audit (Phase 10)
We verified the conservation of assets and mathematical solvency:
- **Conservation of USDC**:
  $$\text{totalUsdcReceived} = \text{lootVaultUsdc} + \text{curatedLpReserveUsdc} + \text{reservedForClaims} + \text{totalUsdcPaidOut} + \text{totalUsdcDonated}$$
  - Synced USDC strictly splits 70% to LootVault and 30% to Curated LP Reserve.
  - User claims debit `reservedForClaims` and transfer exact USDC.
- **Gacha Payout Solvency**:
  - Payouts are capped to unallocated `lootVaultUsdc` via `LootVaultLib.capToVault()`.
  - Payout expected value is strictly invariant under Option B:
    $$\mathbb{E}[\text{Payout}] = 0.6245 \times \text{Surcharge}$$
    a theoretical uncapped upper bound under uniform outcomes. The apparent 7.55-percentage-point gap to the vault allocation assumes USDC clearance equals marked surcharge value; it is not guaranteed profit. See `PARAMETERS.md`.
- **Rounding Conservation**:
  - `LpPityMath.credit` rounds down (protects against deposit splitting).
  - `LpPityMath.debit` rounds up (protects against partial withdrawal retention).

---

## Pass 5: Adversarial User & Attacker Audit (Phase 11)
We evaluated attack strategies assuming a sophisticated, malicious user:
- **Flash-Loan Pity Farming**: Borrowing flash capital to make huge swaps is bounded by the 20-point pity cap and gas friction. The gacha remains negative-EV.
- **Atomic Revert-Grinding**: Contract swappers cannot roll immediately; they are forced into 2-step commit-claim using fixed `blockhash(N)`, preventing revert-on-loss exploits.
- **Streak Wiping Griefing**: An attacker trading with `hookData = abi.encode(victim)` cannot wipe the victim's streak because `authenticated` requires `sender == user || sender == tx.origin`.
- **Synthetic Pair Wash Trading**: Unanchored pools are classified as Tier 0 (`TIER_DISQUALIFIED`), receiving $\text{Notional} = \$0$, zero Gacha rolls, zero pity, and zero streak progress.

---

## Pass 6: Privileged & Malicious Admin Audit (Phase 12)
We analyzed capabilities if administrative keys are compromised:
- **SimpleMultisig Guard**: All owner functions require threshold multi-signatures ($k$ of $n$).
- **Capped Parameters**:
  - `setPoolLockBlocks` is hard-capped within $[1, 1000]$ blocks.
  - `setTargetTick` is rate-limited to once every 1,800 seconds and slew-limited to 500 ticks.
- **TokenJar Non-Extractability**: Once `setReleaser` is locked, the owner cannot change the releaser or drain tokens. Tokens can only exit through Dutch auctions.
- Current accepted and unresolved issues: [FINDINGS.md](FINDINGS.md).

---

## Pass 7: Boundary & Precision Audit (Phase 13)
We analyzed extreme edge cases and numerical limits:
- **Threshold Boundaries**: Evaluated rolls at 0, 1, 7499, 7500, 7989, 7990, 9489, 9490, 9989, 9990, 9999.
- **Floor Clamp (7990)**: Guaranteed minimum Rare tier probability of $\ge 4.90\%$.
- **Swap Size Extremes**: Evaluated amounts at 1 wei, $29.99e6, $30.00e6, $500e6, $1,000,000e6. Payouts correctly respect the $500 cap.
- **Liquidity Depth Extremes**: Tested depth boundaries at $50,000e6 - 1$ (rejected) vs $50,000e6$ (accepted).

---

## Pass 8: Timing & Lifecycle Audit (Phase 14)
We investigated timestamp and block boundaries:
- **TWAP Warmup**: Evaluated at 1,799s (fails closed, returns 0) vs 1,800s (passes).
- **Curator Cooldown**: Evaluated at 1,799s (reverts) vs 1,800s (passes).
- **Commit-Claim Window**: Evaluated at block $N$ (reverts `ClaimTooSoon`), $[N+1, N+256]$ (succeeds), and $N+257$ (reverts `CommitmentExpired`).
- **Calendar Day Epoch**: Evaluated at $T = 86,399$ (same day) vs $T = 86,400$ (consecutive day streak increment).

---

## Pass 9: Upgradeability & Initialization Audit (Phase 15)
- **Immutability**: All contracts are non-upgradeable and contain no delegatecalls or proxies.
- **Vanity Hook Address**: `LootJarHook` deployed at `0x2AC4` prefix matching required Uniswap v4 callback flags.
- **One-Time Latches**:
  - `beforeInitialize` caller restricted to hook owner.
  - `setPityCustody` restricted to one-time call.
  - `TokenJar.setReleaser` irreversibly locks releaser.
  - `custody.configure` restricted to one-time call.

---

## Pass 10: Attack-Chain Composition Audit (Phase 16)
We attempted to combine individually benign mechanisms into composite exploits:
- *Chain A*: Flash-loan pump benchmark $\to$ swap target pool $\to$ extract gacha $\to$ unwind.
  - *Result*: Blocked. Price impact $> 500$ bps zeroes cash basis; benchmark must pass deep admission review.
- *Chain B*: Deposit LP $\to$ claim pity $\to$ swap $\to$ immediate withdraw.
  - *Result*: Blocked. Anti-JIT lock blocks same-block withdrawal; withdrawal debits pity points rounded up.
- *Chain C*: Low gas call to `custody.openPosition` to trigger `accountingDisabled`.
  - *Result*: Tested via PoC. 63/64 gas rule prevents transaction from succeeding if subcall runs out of gas. However, permanent latch remains an architectural risk if a legitimate ledger bug occurs.
