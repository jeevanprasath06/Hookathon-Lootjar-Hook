# Module 02 — Anti-JIT Liquidity Defense (The LP Shield)

## 1. Objective

Eliminate **atomic (same-block) Just-In-Time liquidity extraction**: a bot that mints a hyper-concentrated position immediately before a large swap to capture ~90%+ of its fees, then burns it immediately after in the same block with **zero inventory risk**.

LootJar enforces a **strict per-pool block lock**: a position may not be removed before `depositBlock + lockBlocks`, where `lockBlocks` is chosen explicitly at authorization (`1` volatile, `100` stable, capped at `1,000`). This converts a risk-free, zero-capital-time MEV strategy into a directional position that must survive across block boundaries — destroying the economic premise of atomic JIT. Honest LPs (who hold for days/months) and active rebalancers experience **zero friction**.

## 2. Mechanism & Callbacks

### 2.1 Callbacks used

| Callback | Guard | Purpose |
|---|---|---|
| `beforeAddLiquidity` | `onlyPoolManager` | Stamp `depositBlock[positionId] = block.number` |
| `beforeRemoveLiquidity` | `onlyPoolManager` | Revert if `block.number < depositBlock + lockBlocks` |

### 2.2 Position Identity (Key Hashing)

```solidity
function _positionId(
    address sender,
    PoolKey calldata key,
    IPoolManager.ModifyLiquidityParams calldata params
) internal pure returns (bytes32) {
    return keccak256(abi.encode(
        sender, key.toId(), params.tickLower, params.tickUpper, params.salt
    ));
}
```

> **Critical:** The identity uses the callback **`sender` parameter**, never `msg.sender` (which is always the `PoolManager`). For liquidity routed through `PositionManager`, `sender` is the PositionManager and `salt` is the NFT tokenId — a stable, unique, non-forgeable identity.

### 2.3 `beforeAddLiquidity` (`onlyPoolManager`)

```solidity
function beforeAddLiquidity(
    address sender,
    PoolKey calldata key,
    IPoolManager.ModifyLiquidityParams calldata params,
    bytes calldata
) external onlyPoolManager returns (bytes4) {
    bytes32 pid = _positionId(sender, key, params);
    positionDepositBlock[pid] = uint32(block.number);
    emit LiquidityStamped(pid, uint32(block.number));
    return IHooks.beforeAddLiquidity.selector;
}
```

### 2.4 `beforeRemoveLiquidity` (`onlyPoolManager`)

```solidity
error AntiJIT_HardRevertSameBlock();

function beforeRemoveLiquidity(
    address sender,
    PoolKey calldata key,
    IPoolManager.ModifyLiquidityParams calldata params,
    bytes calldata
) external onlyPoolManager returns (bytes4) {
    bytes32 pid = _positionId(sender, key, params);
    uint32 deposited = positionDepositBlock[pid];
    uint32 lockBlocks = poolConfigs[key.toId()].lockBlocks;

    if (block.number < uint256(deposited) + uint256(lockBlocks)) {
        revert AntiJIT_HardRevertSameBlock();
    }
    return IHooks.beforeRemoveLiquidity.selector;
}
```

The lock is never zero: `authorizePool` and `setPoolLockBlocks` reject values outside `[MIN_LOCK_BLOCKS = 1, MAX_LOCK_BLOCKS = 1_000]`, so the fallback-to-one branch used in early drafts is unnecessary.

### 2.5 Storage

```solidity
mapping(bytes32 positionId => uint32 depositBlock) public positionDepositBlock;
```

---

## 3. Analysis & Residual Risk

- **Volatile Pools (e.g. `ETH/USDC`):** authorize with `lockBlocks = 1`. The one-block lock forces directional price exposure; with typical intra-block volatility exceeding 30 bps, unhedged divergence loss can overwhelm fee capture.
- **Correlated Stable Pairs (e.g. `USDC/USDT`):** authorize with `lockBlocks = 100`. Single-block price variance is minimal (~0.01%), so a one-block lock does not impose meaningful inventory risk. A capital-backed JIT bot can add in block $N$, capture a predictable $N+1$ swap, and remove in $N+1$; the 100-block lock makes that position carry the peg risk across many blocks.
- **Flash-Loan JIT:** 100% prevented regardless of the configured value because flash loans must borrow and repay in the same transaction; the hard revert blocks same-block removal.
- **Uniform 50-block default:** not used. It over-locks honest volatile LPs by ~10 minutes on L1 and still under-protects stable pairs on fast L2s. The lock is per pool and explicit at admission.

### 3.1 FA-05 (Fresh Audit F-05): Explicit Lock at Authorization

`authorizePool(key, curator, initialTargetTick, lockBlocks)` requires the lock as an admission parameter:

- volatile pairs: `1`
- correlated stable pairs: `100`
- valid range: `[MIN_LOCK_BLOCKS = 1, MAX_LOCK_BLOCKS = 1_000]`

A fresh pool stores the supplied value. Re-authorizing an existing pool preserves the stored value, and `setPoolLockBlocks` is the only mutation path. The setter is capped at `MAX_LOCK_BLOCKS`, so an owner cannot freeze LPs indefinitely; a change applies to existing positions at removal time and is therefore bounded to ~3.3 hours on L1.

**Residual risk:** the owner can still lower a stable pool's lock toward one block. That reopens capital-backed stable-pair JIT and must be treated as a policy violation. The code cannot infer "stable" from a `PoolKey`; the admission review must set 100 and keep it.

---

## 4. Key Invariants

1. `depositBlock` is recorded on every liquidity addition.
2. Removal is strictly forbidden until `block.number >= depositBlock + lockBlocks`.
3. Adding liquidity to an existing position resets the lock timer.
