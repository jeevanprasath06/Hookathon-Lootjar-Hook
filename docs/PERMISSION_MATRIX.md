# PERMISSION_MATRIX.md — Access Control & Privilege Reachability Matrix

> **Historical matrix (2026-11-27):** The table below assumes a multisig owner and contains superseded releaser restrictions. The current hook accepts an EOA or contract as owner; production policy calls for a multisig. The current releaser permits contract callers, subject to nonce, payment, binding and reentrancy checks. The hook owner alone may call `donateTrackedLpReserve` and `SurchargeAccounting.forfeit`; only the hook records or consumes contributions, and only the jar's configured releaser begins, seals and funds sales. See [Module 03](../modules/03_MODULE_TJAR_CONSOLIDATION.md).


**Date**: November 27, 2026  
**Auditor**: Protocol Architect & Adversarial Solidity Researcher  
**Scope**: All administrative, curator, callback, and user entry points  

---

## 1. Direct Privilege Matrix

| Function | Normal User | Hook Owner | Multisig (Admin) | Pool Curator | PoolManager | Position Owner | Unauthorized Caller |
|---|:---:|:---:|:---:|:---:|:---:|:---:|:---:|
| `hook.authorizePool` | ❌ Reverts | ❌ Direct EOA | ✅ Multisig | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ `OnlyOwner()` |
| `hook.setPoolPricing` | ❌ Reverts | ❌ Direct EOA | ✅ Multisig | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ `OnlyOwner()` |
| `hook.setPoolLockBlocks` | ❌ Reverts | ❌ Direct EOA | ✅ Multisig | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ `OnlyOwner()` |
| `hook.setPoolMinQualifyingSwap`| ❌ Reverts| ❌ Direct EOA| ✅ Multisig | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ `OnlyOwner()` |
| `hook.setPityCustody` | ❌ Reverts | ❌ Direct EOA | ✅ Multisig | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ `OnlyOwner()` |
| `hook.setWethUsdcPool` | ❌ Reverts | ❌ Direct EOA | ✅ Multisig | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ `OnlyOwner()` |
| `hook.donateLpReserve` | ❌ Reverts | ❌ Direct EOA | ✅ Multisig | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ `OnlyOwner()` |
| `hook.setTargetTick` | ❌ Reverts | ❌ Reverts | ❌ Reverts | ✅ Curator | ❌ Reverts | ❌ Reverts | ❌ `Unauthorized()` |
| `hook.beforeInitialize` | ❌ Reverts | ❌ Direct EOA | ✅ Via PM Call | ❌ Reverts | ✅ Callback | ❌ Reverts | ❌ `CallerNotPoolManager()` |
| `hook.beforeSwap / afterSwap` | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ Reverts | ✅ Callback | ❌ Reverts | ❌ `CallerNotPoolManager()` |
| `hook.syncUsdc` | ✅ Allowed | ✅ Allowed | ✅ Allowed | ✅ Allowed | ✅ Allowed | ✅ Allowed | ✅ Permissionless |
| `hook.claimUsdc / claimRewards`| ✅ Own Balance| ✅ Own Balance| ✅ Own Balance| ✅ Own Balance| ❌ Reverts | ✅ Own Balance | ❌ Cannot claim others' |
| `hook.claimRoll` | ✅ Any | ✅ Any | ✅ Any | ✅ Any | ❌ Reverts | ✅ Any | ✅ Permissionless (pull-credit) |
| `custody.configure` | ❌ Reverts | ❌ Direct EOA | ✅ Governance | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ `Unauthorized()` |
| `custody.openPosition` | ✅ Allowed | ✅ Allowed | ✅ Allowed | ✅ Allowed | ❌ Reverts | ✅ Allowed | ✅ Permissionless |
| `custody.increase` | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ Reverts | ✅ Owner Only | ❌ `Unauthorized()` |
| `custody.decrease` | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ Reverts | ✅ Owner Only | ❌ `Unauthorized()` |
| `custody.close` | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ Reverts | ✅ Owner Only | ❌ `Unauthorized()` |
| `ledger.setRate` | ❌ Reverts | ❌ Reverts | ✅ Multisig | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ `Unauthorized()` |
| `ledger.setPaused` | ❌ Reverts | ❌ Reverts | ✅ Multisig | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ `Unauthorized()` |
| `ledger.resetEpoch` | ❌ Reverts | ❌ Reverts | ✅ Multisig | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ `Unauthorized()` |
| `ledger.recordAdd / recordRemove`| ❌ Reverts| ❌ Reverts| ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ `onlyCustody` |
| `TokenJar.setReleaser` | ❌ Reverts | ❌ Direct EOA | ✅ Multisig | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ `OnlyOwner()` |
| `TokenJar.release` | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ Reverts | ❌ `OnlyReleaser()` |
| `ExchangeReleaser.release` | ✅ EOA Searcher| ✅ EOA Searcher| ✅ EOA Searcher| ✅ EOA Searcher| ❌ Reverts | ✅ EOA Searcher| ❌ Contract `Unauthorized()` |

---

## 2. Indirect Privilege Reachability Analysis

We traced all external entry points to determine if unauthorized callers could indirectly trigger privileged operations:

1. **Callback Spoofing via PoolManager**:
   - `beforeInitialize`, `beforeSwap`, `afterSwap`, `beforeAddLiquidity`, `beforeRemoveLiquidity`, `beforeDonate`, `afterDonate`, `unlockCallback`:
   - All protected by `modifier onlyPoolManagerCallback() { if (msg.sender != address(poolManager)) revert CallerNotPoolManager(); _; }`.
   - Cannot be called directly by any external address.
2. **`beforeInitialize` Sender Spoofing**:
   - Uniswap v4 `PoolManager.initialize()` passes the initial caller as `address sender`.
   - `LootJarHook.beforeInitialize` verifies `if (sender != hookOwner) revert CallerNotHookOwner();`.
   - Even though `msg.sender == address(poolManager)`, the original transaction sender must be the hook owner (multisig). This completely eliminates the initialization race.
3. **Custody Position Hijacking**:
   - `LootPositionCustody` stores `_positions[tokenId].owner = msg.sender`.
   - `_owned(tokenId)` verifies `if (p.owner != msg.sender) revert Unauthorized();`.
   - The NFT is held by custody; user cannot transfer the underlying position NFT to bypass custody, and other users cannot call `increase`, `decrease`, or `close` on another user's position.
4. **TokenJar Siphon via Hook Callback**:
   - `afterSwap` calls `poolManager.take(unspecified, address(tokenJar), requested)`.
   - `tokenJar` balance is only decremented via `TokenJar.release(assets, recipient)` which enforces `modifier onlyReleaser()`.
   - Once locked, `tokenJar.releaser` is immutable. No owner, admin, or third party can extract assets from `TokenJar` except through the continuous Dutch auction in `ExchangeReleaser`.
