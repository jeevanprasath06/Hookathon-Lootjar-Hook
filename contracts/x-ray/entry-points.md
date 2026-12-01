# Entry Points — LootJar

> **Historical snapshot:** Descriptions and proposed fixes below reflect an earlier code version. Immediate-roll and `tx.origin` fallback proposals are superseded; all eligible swaps now use later-block commit-claim. For the current flow and deployment see [../../lootjar_confirmed_project_flow.md](../../docs/lootjar_confirmed_project_flow.md) and [../../DEPLOYED_SEPOLIA.md](../../docs/DEPLOYED_SEPOLIA.md). Historical audit findings are preserved and have not been revalidated by this notice.

Source scan: `x-ray/entry-points-scan.txt` (updated 2026-11-27 covering all 16 core contracts, libraries, and custody subsystem).

## Protocol Flow Paths

```text
Deploy
  Deploy TokenJar(owner)
    └─ setReleaser(releaser) [one-shot, owner]
  Deploy Hook(manager, jar, owner, USDC, minSwap)
    └─ authorizePool(key, curator, target, lockBlocks) [owner]
        └─ PoolManager.initialize(key, sqrtPrice) [hookOwner only in beforeInitialize]
            └─ seed liquidity [via SimpleMultisig batch]
                └─ setPoolPricing(key, tier, baseIndex, benchmarkKey, baseToken) [owner]
  Deploy Pity Custody System:
    Deploy LpPityLedger(multisigOwner, custodyPlaceholder)
    Deploy LpPityValuator(manager, hook)
    Deploy LootPositionCustody(manager, posm, permit2, hook)
    └─ Hook.setPityCustody(custody) [one-shot, owner]
    └─ Custody.configure(ledger, valuator) [one-shot, owner]

Swap
  User → PoolManager.swap
    → beforeSwap (authorized pool, dynamic fee, decay tax basis, quest evaluation)
    → afterSwap (tax from executed delta, take surcharge to TokenJar, reward eligibility check)
    → commit (contract / delegated EOA with code) / instant roll (pure EOA)

Claim
  claimRoll(id) [permissionless] → resolve roll in [N+1, N+256], credit claimable[commitment.user]
  claimUsdc() [permissionless] → transfer to msg.sender
  claimRewards() [permissionless] → alias for claimUsdc

TJAR
  Searcher → ExchangeReleaser.release(nonce, assets, recipient, maxFee)
    → transfer threshold USDC to hook
    → TokenJar.release(assets, recipient) [onlyReleaser]
    → hook.syncUsdc() splits 70% LootVault / 30% Curated LP Reserve

LP Position Custody
  User → LootPositionCustody.openPosition(key, lower, upper, liquidity, ...)
    → mint PositionManager NFT to custody
    → LpPityValuator.quote() checks 30-min TWAP + 100-tick spot bound
    → LpPityLedger.recordAdd() stores round-down pity points
  User → LootPositionCustody.decrease() / close()
    → LpPityLedger.recordRemove() debits round-up pity points
    → Hook enforces configured Anti-JIT lock blocks
```

## Permissionless Entry Points

| Function | Contract:Line | State Modified | Value Flow | Guard / Condition |
|---|---|---|---|---|
| `syncUsdc()` | LootJarHook:930 | `totalUsdcReceived`, `lootVaultUsdc`, `curatedLpReserveUsdc` | in (unallocated hook balance) | `nonReentrant` |
| `claimUsdc()` | LootJarHook:946 | `claimableUsdc`, `reservedForClaims`, `totalUsdcPaidOut` | out (USDC to caller) | `nonReentrant` |
| `claimRewards()` | LootJarHook:951 | same as `claimUsdc` | out (USDC to caller) | `nonReentrant` |
| `claimRoll(uint256)` | LootJarHook:1039 | commitment status, user streak/pity, `claimableUsdc`, `lootVaultUsdc` | none (credit allocation) | Block window `[N+1, N+256]`, `nonReentrant` |
| `openPosition(...)` | LootPositionCustody:116 | creates position record, mints NFT to custody | in (token approvals via Permit2) | `nonReentrant`, valid pool with hook |
| `increase(...)` | LootPositionCustody:144 | updates position liquidity, accrues points | in (tokens) | `nonReentrant`, position owner only |
| `decrease(...)` | LootPositionCustody:168 | reduces position liquidity, debits points | out (principal/fees to owner) | `nonReentrant`, owner only, hook lock |
| `close(...)` | LootPositionCustody:187 | burns position record, burns NFT | out (principal/fees to owner) | `nonReentrant`, owner only, hook lock |
| `bonusOf(bytes32,address)` | LootPositionCustody:104 | view only | none | try/catch gas: 30_000 |
| `quote(PoolKey,int24,int24,uint128)` | LpPityValuator:50 | view only | none | 30-min TWAP, 100-tick spot bound |
| `bonusOf(bytes32,address)` | LpPityLedger:77 | view only | none | returns epoch-active balance |
| `ExchangeReleaser.release(...)` | ExchangeReleaser:48 | `nonce`, transfers USDC to hook | in/out | exact nonce; caller pays threshold USDC |
| `TokenJar.release(...)` | TokenJar:80 | sweeps jar tokens to recipient | out | `msg.sender == releaser` |

## Role-Gated & Custody-Gated Entry Points

| Function | Contract:Line | Role | Notes |
|---|---|---|---|
| `setTargetTick(PoolId,int24)` | LootJarHook:336 | Appointed pool curator | 30-minute cooldown; 500-tick maximum slew |
| `configure(LpPityLedger,LpPityValuator)` | LootPositionCustody:88 | Hook owner (governance) | One-time binding before positions open |
| `recordAdd(uint256,bytes32,address,uint128,uint128)` | LpPityLedger:86 | `onlyCustody` | Round-down credit; awards points from verified principal |
| `recordRemove(uint256,uint128)` | LpPityLedger:118 | `onlyCustody` | Round-up debit; prevents fractional points retention |

## Admin-Only Entry Points

| Function | Contract:Line | Capability |
|---|---|---|
| `authorizePool(PoolKey,address,int24,uint32)` | LootJarHook:297 | Authorizes hook attachment, sets curator, target tick, explicit lock blocks (1..1000) |
| `setPoolPricing(PoolKey,uint8,uint8,PoolKey,Currency)` | LootJarHook:360 | Validates base-token membership and benchmark side for Tier 2/3 routes |
| `setPoolLockBlocks(PoolId,uint32)` | LootJarHook:436 | Configures anti-JIT lock blocks in `[1, 1000]` |
| `setPoolMinQualifyingSwap(PoolId,uint128)` | LootJarHook:445 | Sets per-pool qualifying trade size override |
| `setPityCustody(address)` | LootJarHook:454 | One-time binding of `LootPositionCustody` |
| `setWethUsdcPool(PoolKey)` | LootJarHook:462 | Registers canonical WETH/USDC benchmark pool for Tier 3 routing |
| `donateLpReserve(PoolKey,uint256)` | LootJarHook:960 | Authorized pool donation via hash-bound unlock, `nonReentrant` |
| `TokenJar.setReleaser(address)` | TokenJar:50 | One-time releaser binding, cannot be owner |
| `TokenJar.transferOwnership(address)` | TokenJar:61 | Owner rotation |
| `TokenJar.renounceOwnership()` | TokenJar:72 | Renounce ownership; requires `releaserLocked == true` |
| `LpPityLedger.setRate(bytes32,uint128)` | LpPityLedger:59 | Sets 18-decimal points rate per USD for future deposits |
| `LpPityLedger.setPaused(bytes32,bool)` | LpPityLedger:65 | Pauses/unpauses points accrual and bonus application |
| `LpPityLedger.resetEpoch(bytes32)` | LpPityLedger:71 | Invalidates historical points in pool without affecting principal |

## Multisig Owner (`SimpleMultisig`)

| Function | Capability |
|---|---|
| `submit(address,uint256,bytes)` | Propose single transaction; auto-confirms for proposer |
| `submitBatch(address[],uint256[],bytes[])` | Propose atomic batch (used for `authorizePool` + `initialize` + seed) |
| `confirm(uint256)` | Add confirmation from an owner |
| `execute(uint256)` | Execute transaction once `threshold` confirmations are reached |
| `executeBatch(...)` | Internal self-call target for atomic batch execution |

## PoolManager-Only Callbacks

All hook callbacks require `msg.sender == address(poolManager)`:
* `beforeInitialize` (line 490): Enforces dynamic LP fee, pool authorization, verifies hook address, **requires `sender == hookOwner`**, and seeds TWAP oracle with initial tick.
* `beforeAddLiquidity` (line 523): Records position deposit block for Anti-JIT tracking.
* `beforeRemoveLiquidity` (line 572): Enforces Anti-JIT lockup (`block.number >= depositBlock + lockBlocks`).
* `beforeSwap` (line 602): Computes continuous volume decay tax notional, evaluates quest vector, passes data transiently.
* `afterSwap` (line 657): Returns surcharge delta, settles surcharge to TokenJar, executes immediate roll for pure EOAs (`sender == tx.origin && sender.code.length == 0`) or creates commit-claim for contracts/delegations.
* `unlockCallback` (line 983): Verifies pending donation hash and settles LP reserve donation.
