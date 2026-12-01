# STATE_MACHINE_MATRIX.md — Exhaustive Protocol State Machine Matrix

> **Historical matrix (2026-11-27):** The releaser rows below are superseded: the current posted-price releaser permits contract callers and has no Dutch auction reset. Sale generations and tracked donation budgets are described in [Module 03](../modules/03_MODULE_TJAR_CONSOLIDATION.md). Oracle readiness requires a full window retained in the ring, along with the other valuation checks. This notice is not a rerun of the historical state tests.


**Date**: November 27, 2026  
**Methodology**: Temporal, ordering, and state-transition stress testing  

---

## 1. Protocol State Transitions & Anomaly Matrix

| State Name | Attempted Function | Caller | Allowed? | Resulting State | Accounting / Security Consequence |
|---|---|---|:---:|---|---|
| **Uninitialized Pool** | `initialize()` | Hook Owner | ✅ YES | Initialized & TWAP Seeded | Seeds initial tick into TWAP ring from `sqrtPriceX96`. |
| **Uninitialized Pool** | `initialize()` | Third Party | ❌ NO | Uninitialized | Reverts with `CallerNotHookOwner()` (**Fix F-01**). |
| **Uninitialized Pool** | `swap()` | Any | ❌ NO | Uninitialized | Reverts with PoolNotInitialized in v4 core. |
| **Initialized Pool (< 1800s)**| `LpPityValuator.quote()`| Any | ❌ NO (Returns 0)| Initialized (< 1800s) | Prevents un-warmed TWAP from valuing LP deposits. |
| **Initialized Pool (>= 1800s)**| `LpPityValuator.quote()`| Any | ✅ YES | Initialized (>= 1800s)| Values in-range principal if spot deviation $\le 100$ ticks. |
| **LP Deposit (Block N)** | `custody.decrease()` | Position Owner | ❌ NO | Locked Deposit | Reverts with `AntiJIT_Locked(N, lockBlocks)`. |
| **LP Deposit (Block N)** | `custody.close()` | Position Owner | ❌ NO | Locked Deposit | Reverts with `AntiJIT_Locked(N, lockBlocks)`. |
| **LP Deposit (Block N + lock)**| `custody.decrease()` | Position Owner | ✅ YES | Active Position (reduced)| Debits pity points proportionally (rounds UP in favor of protocol). |
| **LP Deposit (Block N + lock)**| `custody.close()` | Position Owner | ✅ YES | Closed (Burned) | Wipes remaining LP pity credits, burns PositionManager NFT. |
| **Closed Position** | `custody.decrease()` | Prior Owner | ❌ NO | Closed | Reverts with `Unauthorized()`. |
| **Closed Position** | `custody.close()` | Prior Owner | ❌ NO | Closed | Reverts with `Unauthorized()`. |
| **Gacha Swap (Contract)** | `afterSwap()` | Swapper Router | ✅ YES | Committed (Block N) | Records `RollCommitment`, increments user roll count. |
| **Committed (Block N)** | `claimRoll()` | Any (Premature) | ❌ NO | Committed (Block N) | Reverts with `ClaimTooSoon()`. Prevents atomic revert-grinding. |
| **Committed (Block N + 1..256)**| `claimRoll()` | Any (On-Time) | ✅ YES | Resolved / Claimed | Computes roll from `blockhash(N)`, credits pull-based USDC. |
| **Committed (Block N + >256)** | `claimRoll()` | Any (Expired) | ❌ NO | Expired Commitment | Reverts with `CommitmentExpired()`. |
| **Resolved Commitment** | `claimRoll()` | Any (Repeated) | ❌ NO | Resolved / Claimed | Reverts with `InvalidCommitment()`. Prevents double-payouts. |
| **Unclaimed USDC Payout** | `claimUsdc()` | Winner | ✅ YES | Zero Balance | Transfers USDC from hook, decrements `reservedForClaims`. |
| **Zero USDC Balance** | `claimUsdc()` | Winner (Repeated)| ❌ NO | Zero Balance | Reverts with `NothingToClaim()`. |
| **Unconfigured TokenJar** | `TokenJar.setReleaser()`| Owner | ✅ YES | Locked Releaser | Releaser set, ownership locked forever. |
| **Configured TokenJar** | `TokenJar.setReleaser()`| Owner | ❌ NO | Locked Releaser | Reverts with `ReleaserLocked()`. |
| **Unconfigured TokenJar** | `TokenJar.renounce()` | Owner | ❌ NO | Unconfigured | Reverts with `ReleaserNotConfigured()` (**Fix F-02**). |
| **Configured TokenJar** | `TokenJar.renounce()` | Owner | ✅ YES | Renounced Owner | Safe: releaser is locked and auction is self-sustaining. |
| **Active Releaser Auction** | `ExchangeReleaser.release()`| Searcher (EOA)| ✅ YES | Reset Auction | Pulls USDC, transfers jar tokens to searcher, sends USDC to hook. |
| **Active Releaser Auction** | `ExchangeReleaser.release()`| Searcher (Contract)|❌ NO | Active Auction | Reverts with `Unauthorized()`. Blocks MEV atomic flash-buyouts. |

---

## 2. Temporal & Ordering Stress Investigation Results

1. **Operation Too Early**:
   - `claimRoll()` at Block $N$: Correctly reverts with `ClaimTooSoon()`.
   - `LpPityValuator.quote()` at $t < 1,800\text{s}$: Correctly returns 0.
   - `custody.decrease()` / `close()` at block $< \text{depositBlock} + \text{lockBlocks}$: Correctly reverts with `AntiJIT_Locked`.
2. **Operation Too Late**:
   - `claimRoll()` at Block $N > 256$: Correctly reverts with `CommitmentExpired()`.
   - Rebalance quest target update after cooldown: Allowed, but rate-limited to 500 ticks.
3. **Repeated Operations**:
   - Repeated `claimRoll()`: Blocked by `commitment.claimed == true` (`InvalidCommitment`).
   - Repeated `claimUsdc()`: Blocked by zero claimable balance (`NothingToClaim`).
   - Repeated `TokenJar.setReleaser()`: Blocked by `releaserLocked == true` (`ReleaserLocked`).
   - Repeated `hook.setPityCustody()`: Blocked by `pityCustody != address(0)` (`InvalidPoolKey`).
   - Repeated `custody.configure()`: Blocked by `address(ledger) != address(0)` (`InvalidConfiguration`).
