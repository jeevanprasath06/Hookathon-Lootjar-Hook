# VALIDATION_LEDGER.md — Exhaustive Branch & Gate Ledger

> Historical 2026-11-27 ledger: entries below are a prior review record and contain superseded behavior, including immediate rolls and releaser restrictions. They do not validate the current source. See [the current flow](lootjar_confirmed_project_flow.md), [Module 03](../modules/03_MODULE_TJAR_CONSOLIDATION.md), and [Module 04](../modules/04_MODULE_ACTIVE_CURATION_QUESTS.md).

**Date**: November 27, 2026  
**Scope**: All 20 first-party contracts & libraries  
**Methodology**: Exhaustive conditional branch tracing  

---

| ID | Contract | Function | Condition / Gate | True Path Consequence | False Path Consequence | Security & Accounting Consequence |
|---|---|---|---|---|---|---|
| `VL-001` | `LootJarHook` | `beforeInitialize` | `sender == hookOwner` | Proceeds to initialize target tick & seed TWAP | Reverts with `CallerNotHookOwner()` | **Fix F-01 verified**: Blocks unauthorized third-party pool initialization races. |
| `VL-002` | `LootJarHook` | `beforeInitialize` | `cfg.authorized == true` | Initializes pool state | Reverts with `PoolNotAuthorized()` | Unapproved pools cannot attach hook callbacks. |
| `VL-003` | `LootJarHook` | `authorizePool` | `msg.sender == owner` | Sets curator, initial tick, lock duration | Reverts with `OnlyOwner()` | Prevents permissionless pool creation with malicious parameters. |
| `VL-004` | `LootJarHook` | `setTargetTick` | `msg.sender == curator` | Checks cooldown & slew | Reverts with `Unauthorized()` | Only authorized curator can adjust rebalance quest target. |
| `VL-005` | `LootJarHook` | `setTargetTick` | `now >= lastRebalanceTime + 1800` | Checks 500-tick slew | Reverts with `CooldownActive()` | Prevents flash-loan target oscillation to trigger quest bonuses. |
| `VL-006` | `LootJarHook` | `setTargetTick` | `abs(new - old) <= 500` | Updates `targetTick` | Reverts with `TargetTickSlewExceeded()` | Prevents jumping target far away to bias swap quest conditions. |
| `VL-007` | `LootJarHook` | `setPoolPricing` | `msg.sender == owner` | Configures Tier 2/3 pricing route | Reverts with `OnlyOwner()` | Enforces admin benchmark admission policy. |
| `VL-008` | `LootJarHook` | `setPoolPricing` | `tier <= TIER_ANCHOR_WETH` | Checks benchmark validity | Reverts with `InvalidPricingTier()` | Rejects undefined pricing tier modes. |
| `VL-009` | `LootJarHook` | `setPoolLockBlocks`| `lockBlocks in [1, 1000]` | Updates pool lock blocks | Reverts with `InvalidLockBlocks()` | Capped adjustment prevents reopening stable-pair JIT (FA-05). |
| `VL-010` | `LootJarHook` | `setPityCustody` | `pityCustody == address(0)` | Binds custody contract | Reverts with `InvalidPoolKey()` | Strictly one-time immutable latch; cannot be hijacked later. |
| `VL-011` | `LootJarHook` | `beforeRemoveLiquidity` | `block.number < depositBlock + lock` | Reverts with `AntiJIT_Locked()` | Allows liquidity removal | Anti-JIT defense: prevents same-block liquidity extraction. |
| `VL-012` | `LootJarHook` | `afterSwap` | `notionalUSD >= minQualifyingSwap` | Proceeds to Gacha engine | Bypasses Gacha (emits normal swap) | Wash-trading on dust amounts yields zero rolls, zero pity. |
| `VL-013` | `LootJarHook` | `afterSwap` | `sender == tx.origin && code.length == 0` | Resolves roll immediately | Commits roll to `rollCommitments` | **Fix L-02 verified**: Blocks atomic revert-grinding by smart contracts / delegated EOAs. |
| `VL-014` | `LootJarHook` | `afterSwap` | `pityCustody != address(0) && authenticated` | Queries `custody.bonusOf()` | Skips custody query, uses swap pity | Prevents third-party swaps from pulling another user's LP pity. |
| `VL-015` | `LootJarHook` | `claimRoll` | `block.number <= commitBlock` | Reverts with `ClaimTooSoon()` | Proceeds to expiry check | Prevents resolving roll in same block as swap. |
| `VL-016` | `LootJarHook` | `claimRoll` | `block.number > commitBlock + 256` | Reverts with `CommitmentExpired()` | Proceeds to resolve roll | 256-block boundary ensures fixed `blockhash(N)` is accessible. |
| `VL-017` | `LootJarHook` | `claimRoll` | `commitment.claimed == true` | Reverts with `InvalidCommitment()` | Sets `claimed = true` | Prevents double-claiming the same roll. |
| `VL-018` | `LootJarHook` | `syncUsdc` | `cumulativeReceived > totalUsdcReceived` | Splits 70/30 incoming USDC | No-op early return | Prevents double-counting previously accounted USDC inflows. |
| `VL-019` | `LootJarHook` | `claimUsdc` | `claimableUsdc[user] > 0` | Transfers USDC, decrements balance | Reverts with `NothingToClaim()` | Pull-based claims isolate user balances from vault operations. |
| `VL-020` | `LootJarHook` | `donateLpReserve` | `msg.sender == owner` | Calls `manager.unlock()` to donate | Reverts with `OnlyOwner()` | Distributes 30% LP reserve to active in-range LPs. |
| `VL-021` | `LootPositionCustody`| `configure` | `msg.sender == governance && ledger == 0` | Binds ledger and valuator | Reverts with `Unauthorized()` / `InvalidConfiguration()` | Strictly one-time configuration; cannot be re-bound. |
| `VL-022` | `LootPositionCustody`| `openPosition` | `liquidity > 0 && hook matches` | Calls `posm.modifyLiquidities()` | Reverts with `InvalidAmount()` / `InvalidPool()` | Rejects empty positions and mismatched hook addresses. |
| `VL-023` | `LootPositionCustody`| `_recordAdd / _recordRemove` | `catch` block triggered | Sets `accountingDisabled = true` | Continues execution | Fail-safe protects LP withdrawals if ledger reverts. |
| `VL-024` | `LpPityValuator` | `quote` | `hook.hasTwapWindow(id) == true` | Evaluates spot deviation | Returns 0 | Enforces mandatory 30-min TWAP warmup gate before valuing LPs. |
| `VL-025` | `LpPityValuator` | `quote` | `abs(spotTick - twapTick) <= 100` | Calculates in-range principal value | Returns 0 | Enforces 100-tick manipulation threshold gate. |
| `VL-026` | `LpPityLedger` | `recordAdd` | `msg.sender == custody` | Credits pity points | Reverts with `Unauthorized()` | Only custody can record credits. |
| `VL-027` | `LpPityLedger` | `setPaused` | `paused == true` | `bonusOf` returns 0 | `bonusOf` returns user balance | Emergency pause disables bonus application without touching principal. |
| `VL-028` | `TokenJar` | `setReleaser` | `releaserLocked == false` | Sets releaser and locks forever | Reverts with `ReleaserLocked()` | Prevents owner from changing releaser once auction is live. |
| `VL-029` | `TokenJar` | `renounceOwnership` | `releaserLocked == true` | Renounces ownership | Reverts with `ReleaserNotConfigured()` | **Fix F-02 verified**: Prevents locking TokenJar without an active releaser. |
| `VL-030` | `TokenJar` | `release` | `msg.sender == releaser` | Transfers tokens to recipient | Reverts with `OnlyReleaser()` | Only auction releaser can extract accumulated tokens. |
| `VL-031` | `ExchangeReleaser` | `release` | `msg.sender == tx.origin && code.length == 0` | Executes Dutch buyout | Reverts with `Unauthorized()` | Prevents smart-contract atomic arbitrage front-running auctions. |
| `VL-032` | `SimpleMultisig` | `execute / executeBatch` | `validSignatures >= threshold` | Executes target calls | Reverts with `InvalidSignature()` / `InsufficientSigners()` | Cryptographic multisig validation for all administrative powers. |
