# LOOTJAR — Master Architecture: Issues, Invariants & Solutions

> **Historical snapshot:** Descriptions and proposed fixes below reflect an earlier code version. Immediate-roll and `tx.origin` fallback proposals are superseded; all eligible swaps now use later-block commit-claim. For the current flow and deployment see [../lootjar_confirmed_project_flow.md](../docs/lootjar_confirmed_project_flow.md) and [../DEPLOYED_SEPOLIA.md](../docs/DEPLOYED_SEPOLIA.md). Historical audit findings are preserved and have not been revalidated by this notice.
## Cross-Cutting Specification Index (Module 00)

> **Status:** Production-grade specification. Canonical reference for cross-cutting mechanics.
> **Scope:** Hook identity, permission mask, global/per-pool storage, transient storage, currency model, cross-cutting invariants, master issue→solution index, interface map, and the canonical parameter set.
> **Modules:** 01 Decay · 02 Anti-JIT · 03 TJAR · 04 Curation · 05 Gacha/Streak.

---

## 0. Positioning (one paragraph)

`LootJar` is a single Uniswap v4 hook contract attached to multiple pools. It turns **predator extraction** (top-of-block latency arbitrage, JIT liquidity) and **fee fragmentation** into a **self-balancing retail retention flywheel**, while giving active liquidity curators **zero-gas crowdsourced rebalancing**. It competes simultaneously in the **Themed Track (Active Management & Curation)** and the **Off-Themed Track (Gamification & MEV Internalization)**.

Flywheel: **predators fund → TJAR consolidates to USDC → 70/30 split (LootVault / Curated LP Reserve) → gacha + streak drive volume → volume rebalances pools → deeper liquidity.**

---

## 1. Contract Identity & Hook Permission Mask

LootJar is deployed via `CREATE2` with a salt mined so that the low 14 bits of the address encode the permission mask (Uniswap v4 `Hooks` library).

### 1.1 Enabled callbacks

| Callback | Flag | Purpose |
|---|---|---|
| `beforeInitialize` | `BEFORE_INITIALIZE_FLAG` | Require hook owner; enforce dynamic fee; require authorized pool; seed the TWAP |
| `beforeSwap` | `BEFORE_SWAP_FLAG` | Compute continuous integral surcharge; quest vector; attribute user; transient handoff |
| `afterSwap` | `AFTER_SWAP_FLAG` | Gacha + streak execution; direct delta settlement |
| `afterSwap` (returns delta) | `AFTER_SWAP_RETURNS_DELTA_FLAG` | Divert surcharge into hook balance for direct `take` to TokenJar |
| `beforeAddLiquidity` | `BEFORE_ADD_LIQUIDITY_FLAG` | Record `depositBlock[positionId]` |
| `beforeRemoveLiquidity` | `BEFORE_REMOVE_LIQUIDITY_FLAG` | Enforce 1-block hard revert (Anti-JIT) |

### 1.2 Permission mask (canonical)

```solidity
// Exact 6-callback hook mask for LootJar: 0x2AC4 (10948)
uint160 public constant LOOTJAR_FLAGS =
    Hooks.BEFORE_INITIALIZE_FLAG        | // 1 << 13 = 0x2000
    Hooks.BEFORE_SWAP_FLAG              | // 1 << 7  = 0x0080
    Hooks.AFTER_SWAP_FLAG               | // 1 << 6  = 0x0040
    Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG | // 1 << 2  = 0x0004
    Hooks.BEFORE_ADD_LIQUIDITY_FLAG     | // 1 << 11 = 0x0800
    Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG;   // 1 << 9  = 0x0200
                                          // SUM     = 0x2AC4
```

### 1.3 Address mining invariant

```
keccak256(CREATE2) → address where (uint160(address) & Hooks.HOOKS_MASK) == LOOTJAR_FLAGS (0x2AC4)
```

Deployment verifies with `Hooks.isValidHookAddress(address(this), LOOTJAR_FLAGS)`.

---

## 2. Currency Model

- **Denomination of rewards:** All gacha payouts and the Legendary jackpot are paid in **USDC** (clean, stable, institutional-grade). No reward is ever paid in a volatile fee token.
- **Consolidation:** Heterogeneous surcharge tokens accumulate in the **TokenJar**; a searcher atomically sweeps them by posting **USDC** at a posted price (`ExchangeReleaser`).
- **USDC receipt & Split:** The hook is the `resource` recipient; the **70/30 split** (70% `lootVaultUsdc` / 30% `curatedLpReserveUsdc`) is applied at credit time (Module 03).
- **Available vs Reserved Accounting:** The hook tracks `available = usdc.balanceOf(address(this)) - reservedForClaims`, ensuring `totalPaidOut` and `totalDonated` never cause reverts.
- **No oracle for split:** USDC is treated as the numéraire by the *releaser's* posted-price mechanism; the hook itself never needs a price feed for the 70/30 split (it splits the USDC it actually receives).

---

## 3. Global & Per-Pool Storage

A v4 hook is a **singleton** shared across pools. All pool-specific state is keyed by `poolId`. The only global state is deployment-constant configuration and the shared jar address.

### 3.1 Deployment constants (immutable)

```solidity
IPoolManager  public immutable poolManager;
ITokenJar     public immutable tokenJar;
IERC20        public immutable usdc;
uint24        public immutable baseFee;          // 30 bps  (3000 pips)
uint24        public immutable maxSurcharge;     // 300 bps (30000 pips)
uint24        public immutable lpShareBps;       // 3000    (30%)
uint24        public immutable lpShareLootBps;   // 7000    (70%)
uint128       public immutable defaultMinSwapUSD;// e.g. $10 on L2 or $30 on L1 (USDC 6-decimals)
uint256       public constant  MAX_EPIC_PAYOUT = 500 * 1e6; // $500 hard cap on Epic 8.5x refund ceiling
```

### 3.2 Per-pool decay/curator state (2-slot layout)

```solidity
struct PackedPoolState {
    uint32  lastBlockNumber;   // block of last swap on this pool
    uint96  blockVolume;       // cumulative volume this block (USDC 6-decimals)
    int24   targetTick;        // curator rebalance target
    uint128 minQualifyingSwap; // pool-token units (uint128 prevents truncation)
    uint128 baseVolumeUnit;    // pool-token units per 1 pity point
    uint32  lastRebalanceTime; // timestamp of last curator update
}
mapping(bytes32 poolId => PackedPoolState) public poolState;
```

> **Why `blockVolume` is persistent (not transient):** EIP-1153 transient storage is cleared at the end of each *transaction*, so it cannot carry "cumulative volume across transactions within a block." The decay accumulator **must** live in persistent storage and be reset when `block.number` changes. See Module 01.

### 3.3 Per-user state

```solidity
struct UserLootState {
    uint32  pityCounter;       // volume-weighted pity units (capped at 20)
    uint32  streakCount;       // consecutive active days
    uint64  lastActiveDay;     // block.timestamp / 86400
    uint64  nonce;             // per-user roll nonce (RNG entropy + replay guard)
    uint128 accumulatedXP;
}
mapping(address user => UserLootState) public userProfiles;
```

### 3.4 Anti-JIT position state

```solidity
mapping(bytes32 positionId => uint32 depositBlock) public positionDepositBlock;
```

`positionId = keccak256(abi.encode(sender, key.toId(), tickLower, tickUpper, salt))` where `sender` is the **callback `sender` param** (not `msg.sender`, which is `PoolManager`). The lock length lives in `PoolConfig.lockBlocks` and is explicit at authorization (`1` volatile, `100` stable, valid `[1, 1_000]`).

### 3.5 Vaults (USDC-denominated global accounting)

```solidity
uint256 public lootVaultUsdc;        // 70% of cleared USDC
uint256 public curatedLpReserveUsdc; // 30% of cleared USDC
uint256 public totalUsdcReceived;
uint256 public totalUsdcPaidOut;
uint256 public totalUsdcDonated;
uint256 public reservedForClaims;
mapping(address user => uint256) public claimableUsdc;
```

---

## 4. Transient Storage Map (EIP-1153, transaction-scoped only)

Used **exclusively** for intra-transaction handoff (`beforeSwap → afterSwap`). Keys are hashed with `poolId` to prevent multi-hop swap collisions:

```solidity
bytes32 slotUser          = keccak256(abi.encode(poolId, "lootjar.user"));
bytes32 slotSurchargeBps  = keccak256(abi.encode(poolId, "lootjar.surcharge.bps"));
bytes32 slotNotional      = keccak256(abi.encode(poolId, "lootjar.notional"));
bytes32 slotRebalance     = keccak256(abi.encode(poolId, "lootjar.rebalance"));
bytes32 slotQualifying    = keccak256(abi.encode(poolId, "lootjar.qualifying"));
```

---

## 5. User Attribution & Streak Protection

```solidity
function _attributedUser(address sender, bytes calldata hookData)
    internal pure returns (address user)
{
    user = (hookData.length >= 32)
        ? abi.decode(hookData, (address))
        : sender;
}
```

- **Anti-Wipe Invariant:** Unauthenticated or third-party swaps can NEVER wipe or reset a user's streak. Streaks only increment or reset on swaps authenticated by the user (`sender == tx.origin` or signed EIP-712 payload).

---

## 6. Reentrancy & Access Control

- All hook callbacks inherit `ImmutableState` and are strictly protected with `onlyPoolManager`; `beforeInitialize` additionally requires the callback sender to be the hook owner.
- External interactions enforce **checks-effects-interactions** ordering.
- `donateLpReserve` is protected (`onlyOwner` / internal), validates `key.hooks == address(this)`, and requires an authorized pool.

---

## 7. Security Controls

Current accepted and unresolved issues: [FINDINGS.md](../docs/FINDINGS.md).

### 7.1 Pool Admission Control

Pool admission is owner-only. The admin reviews each asset’s real external value, independent price and liquidity source, and depth over a price band. The owner authorizes, initializes, and seeds deep liquidity in one owner-controlled batch or private bundle before enabling rewards. Keep a record of asset, external reference, depth, pool key, initialization and seeding transactions, reviewer, and monitoring owner. Monitor admitted pools; `MIN_POOL_USD_DEPTH` is only a backstop.

Current accepted and unresolved issues: [FINDINGS.md](../docs/FINDINGS.md).

### 7.2 Benchmark Admission and Anti-JIT Lock

Benchmark configuration is owner-only. Review the base-token and benchmark composition, external price, USD-normalized depth over a price band, and price impact for the relevant manipulation size. Tier 3 requires the canonical WETH/USDC pool. Maintain the route, depth, impact, reviewer, and monitoring records and re-review routes when liquidity changes. `MIN_BENCHMARK_LIQUIDITY` is a raw-liquidity backstop, not the admission standard.

Pool authorization requires explicit `lockBlocks`: 1 for volatile pairs and 100 for correlated stable pairs, bounded to [1, 1,000]; re-authorization preserves the stored value. The capped setter is the mutation path.

Current accepted and unresolved issues: [FINDINGS.md](../docs/FINDINGS.md).

### 7.3 Tax/Reward Separation

Tax settlement and block-volume accounting use actual executed deltas independently of reward eligibility. Reward depth and impact checks gate rewards and cash only. Tier 2/3 meters the configured base-token leg in both directions.

---

## 8. Canonical Parameter Set

| Parameter | Value | Description |
|---|---|---|
| `BASE_LP_FEE` | 30 bps (3,000 pips) | LP fee via dynamic-fee override |
| `MAX_SURCHARGE` | 300 bps (30,000 pips) | Top-of-block surcharge; total ≤ 3.30% |
| `V0_DECAY` | 1,500 USDC (`1500 * 1e6`) | Cumulative intra-block volume halving constant |
| `BASE_VOLUME_UNIT` | 30 USDC (`30 * 1e6`) | 1 volume-weighted pity point per unit |
| `MIN_QUALIFYING_SWAP` | 30 USDC (`30 * 1e6`) L1 / 10 USDC L2 | Gate for gacha eligibility |
| `LEGENDARY_PAYOUT` | `min(0.25 * vault, 100 * feeUsdc)` | Top jackpot cap |
| `EPIC_PAYOUT` | `min(8.5 * feeUsdc, 500 USDC)` scaled by `M(t)` | 8.5× fee refund ceiling, pity-scaled, capped at $500 |
| `RARE_PAYOUT` | `0.5 * feeUsdc` | 50% fee rebate |
| `REVENUE_SPLIT` | 70% LootVault / 30% LP Reserve | Applied at TJAR clearance credit (`syncUsdc`) |
| `TJAR_THRESHOLD` | 500 USDC (`500 * 1e6`) | Searcher posted-price clearance threshold |

---

## 9. Cross-Cutting Invariants

1. **Solvency Invariant:** `lootVaultUsdc + curatedLpReserveUsdc <= totalUsdcReceived - totalUsdcPaidOut - totalUsdcDonated`. Expected payouts satisfy $\mathbb{E}[\text{Payout}] \le 0.70 \times \text{Surcharge}$.
2. **Per-Payout Caps:** Legendary $\le \min(0.25 \times \text{vault}, 100 \times \text{fee})$; Epic $\le \min(10 \times \text{fee}, 500\text{ USDC})$; Rare $\le 0.5 \times \text{fee}$.
3. **Clean Fee Separation:** `beforeSwap` returns strictly `baseFee` (30 bps); `afterSwap` takes surcharge directly to `TokenJar`.
4. **Anti-JIT Invariant:** `beforeRemoveLiquidity` reverts iff `block.number < depositBlock + lockBlocks`.
5. **Anti-Splitting Invariant:** Continuous integral guarantees $\text{Fee}(a, c) \le \text{Fee}(a, b) + \text{Fee}(b, c)$.
6. **Tax/Reward Separation:** Every authorized pool with `pricingTier != TIER_DISQUALIFIED` advances `blockVolume` and settles the surcharge from the actual executed delta; depth/impact gates zero rewards/cash only.
7. **Two-Direction Tier 2/3 Metering:** Both swap directions meter the configured base-token leg; quote-specified uses the actual unspecified base delta.
8. **Streak Integrity:** Streaks only wipe on authenticated user swaps where `currentDay > lastActiveDay + 1`.

---

## 10. Interface Map

- **Implements:** `ImmutableState` (v4-periphery), `IHooks` (v4-core).
- **Integrates:** `ITokenJar`, `IReleaser` (Uniswap `tjar`), `IERC20` (USDC), `IPoolManager`.
- **Permissionless entry points:** `syncUsdc()`, `claimUsdc()`, `claimRewards()`, `claimRoll()`.
- **Role-gated entry points:** `authorizePool()` / `setPoolPricing()` / `setPoolLockBlocks()` / `setPoolMinQualifyingSwap()` / `setWethUsdcPool()` / `donateLpReserve()` [owner]; `setTargetTick()` [curator].
