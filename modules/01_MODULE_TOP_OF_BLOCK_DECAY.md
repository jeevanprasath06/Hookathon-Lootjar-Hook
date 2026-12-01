# Module 01 — Top-of-Block Volume-Decay MEV Surcharge (The Swap Shield)

## 1. Objective

Internalize **top-of-block latency arbitrage** (the highest-value, most LVR-damaging form of MEV) by charging the first executed notional in each block a maximal surcharge that **decays exponentially with the pool's cumulative intra-block notional**. The surcharge flows directly to the TokenJar, funding the community LootVault and Curated LP Reserve. Crucially, the tax targets **sequencing position, not gas price**, making it immune to out-of-band builder bribes.

## 2. Why this mechanism is unbypassable

| Alternative | Failure mode | LootJar answer |
|---|---|---|
| `tx.gasprice` inspection | Searchers pay builders via `block.coinbase.transfer()`; on-chain gas price is `1 wei`. | Sequencing-position tax, not gas-price tax. |
| Priority-fee detection | Retail "Aggressive" MetaMask gas = false positive. | Volume-decay; retail lands later in the block at ~base fee. |
| Transaction-index decay | Dust spam consumes tx slots and clears the surcharge. | Decay by **volume**, not tx count. |

**Invariant:** A latency searcher must be *first to take liquidity*. Whoever takes the first notional pays the max surcharge — no bribe changes that.

## 3. Decay formula & Exact Continuous Integration

$$\text{surcharge}(v) = \text{maxSurcharge} \cdot 2^{-v / V_0}$$

Where `v` is cumulative intra-block volume for this pool, and `V0` is the decay half-life (`1500 * 1e6` USDC for MVP pools).

| Block notional so far (`v`) | Surcharge | Effective fee (Base + Surcharge) |
|---|---:|---:|
| 0 (top of block) | 300 bps (3.00%) | 3.30% |
| V0 (1,500 USDC) | 150 bps (1.50%) | 1.80% |
| 2·V0 (3,000 USDC) | 75 bps (0.75%) | 1.05% |
| 5·V0 (7,500 USDC) | ~9 bps (0.09%) | 0.39% |
| ≥8·V0 (12,000 USDC) | ~0 bps (0.00%) | 0.30% |

### 3.1 Continuous Integral Surcharge (Anti-Splitting Invariant - Fix F-05)

To mathematically guarantee that an arbitrageur cannot reduce their surcharge by splitting a single trade into $N$ micro-swaps, the fee is calculated via the **exact continuous integral** over the volume interval $[v_1, v_2]$:

$$\Delta \text{Fee} = \int_{v_1}^{v_2} s_{\max} \cdot 2^{-v / V_0} \, dv = \frac{s_{\max} \cdot V_0}{\ln 2} \left(2^{-v_1 / V_0} - 2^{-v_2 / V_0}\right)$$

Where:
- $v_1 = \text{blockVolume}$ (pre-swap volume).
- $v_2 = v_1 + \text{swapVolume}$ (post-swap volume).
- Calculation uses `Math.Rounding.Ceil` (rounds UP in favor of protocol solvency).

**Mathematical Anti-Splitting Guarantee:** Because the integral of an exponential function is strictly additive:
$$\int_{0}^{V} s(v) \, dv = \int_{0}^{v_1} s(v) \, dv + \int_{v_1}^{V} s(v) \, dv$$
An arbitrageur splitting a trade into 100 pieces pays **identical or slightly higher fees** due to ceil rounding. Splitting confers **0% fee discount**.

### 3.2 Decimals Standardization (Fix F-03)

For all flagship MVP pools (`X/USDC`), volumes are tracked and evaluated directly in native 6-decimal USDC units (`uint128`). This eliminates WAD decimal inflation errors:
- $30 USDC trade = `30_000_000` (`30 * 1e6`).
- `V0` = `1_500_000_000` (`1500 * 1e6`).

---

## 4. Storage & State Model

### 4.1 Persistent per-pool accumulator (2-slot `PackedPoolState`)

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

> **Why persistent:** EIP-1153 transient storage is cleared at the end of each **transaction**, not each block. Tracking cumulative volume across a block requires persistent SSTORE, zeroed once per block.

### 4.2 Transient handoff (per-transaction only)

Transient slots are keyed by `keccak256(abi.encode(poolId, slotKey))` to prevent multi-hop swap collisions:
- `T_SURCHARGE_BPS`: computed surcharge for this swap.
- `T_NOTIONAL`: volume for this swap.

---

## 5. Callback Flow & Direct Delta Settlement

> **Implementation note:** the snippets below are simplified design sketches. The deployed hook stores the pre-swap price and reward flag in `beforeSwap` and computes the tax/decay basis in `afterSwap` from the actual executed `BalanceDelta`; §5.3 is authoritative for the tax/reward split.

### 5.1 `beforeSwap` (`onlyPoolManager`)

```solidity
function beforeSwap(
    address sender,
    PoolKey calldata key,
    IPoolManager.SwapParams calldata params,
    bytes calldata hookData
) external onlyPoolManager returns (bytes4, BeforeSwapDelta, uint24) {
    PoolId poolId = key.toId();
    PackedPoolState memory ps = poolState[poolId];

    // (1) Block-boundary reset (persistent)
    if (block.number != ps.lastBlockNumber) {
        ps.lastBlockNumber = uint32(block.number);
        ps.blockVolume = 0;
    }

    // (2) Compute continuous integral surcharge
    uint128 notional = uint128(params.amountSpecified < 0 ? -params.amountSpecified : params.amountSpecified);
    uint128 v1 = ps.blockVolume;
    uint128 v2 = v1 + notional;
    uint24 surchargePips = _computeIntegralSurchargePips(v1, v2, V0);

    // (3) Accumulate volume
    ps.blockVolume = v2;
    poolState[poolId] = ps;

    // (4) Transient handoff
    _tstore(keccak256(abi.encode(poolId, "surcharge")), surchargePips);
    _tstore(keccak256(abi.encode(poolId, "notional")), notional);

    // (5) Return strictly LP base fee (30 bps); surcharge taken in afterSwap
    return (
        IHooks.beforeSwap.selector,
        BeforeSwapDeltaLibrary.ZERO_DELTA,
        baseFee | LPFeeLibrary.OVERRIDE_FEE_FLAG
    );
}
```

### 5.2 `afterSwap` (`onlyPoolManager` — Direct Take Settlement, Fix F-06)

In Uniswap v4, `afterSwap` runs inside the pool unlock. Surcharge tokens are transferred **directly to `TokenJar`** using `poolManager.take()`. This settles the delta cleanly without triggering a nested `unlock()`:

```solidity
function afterSwap(
    address sender,
    PoolKey calldata key,
    IPoolManager.SwapParams calldata params,
    BalanceDelta delta,
    bytes calldata hookData
) external onlyPoolManager returns (bytes4, int128) {
    PoolId poolId = key.toId();
    uint24 surchargePips = uint24(_tload(keccak256(abi.encode(poolId, "surcharge"))));
    uint128 notional = uint128(_tload(keccak256(abi.encode(poolId, "notional"))));

    if (surchargePips == 0 || notional == 0) return (IHooks.afterSwap.selector, 0);

    // Derive unspecified side
    bool unspecifiedIsCurrency0 = (params.amountSpecified < 0) != params.zeroForOne;
    Currency unspecifiedCurrency = unspecifiedIsCurrency0 ? key.currency0 : key.currency1;
    int128 unspecifiedDelta = unspecifiedIsCurrency0 ? delta.amount0() : delta.amount1();

    uint256 unspecifiedMag = unspecifiedDelta < 0
        ? uint256(uint128(-unspecifiedDelta))
        : uint256(uint128(unspecifiedDelta));

    uint128 surchargeTake = uint128(FullMath.mulDiv(unspecifiedMag, surchargePips, 1e6));

    // DIRECT SETTLEMENT (Fix F-06):
    // Take surcharge tokens directly to TokenJar inside the existing unlock.
    // No nested unlock() is called!
    poolManager.take(unspecifiedCurrency, address(tokenJar), surchargeTake);

    // Execute gacha if qualifying
    if (notional >= poolState[poolId].minQualifyingSwap) {
        _executeGacha(sender, poolId, notional, hookData);
    }

    return (IHooks.afterSwap.selector, int128(surchargeTake));
}
```

### 5.3 Tax Basis vs Reward Basis (FA-02/FA-03)

The tax/decay basis and the reward basis are deliberately different:

| Decision | Source | Depth/impact effect |
|---|---|---|
| **Taxable?** | `pricingTier != TIER_DISQUALIFIED` | None. Tier 0 is the only intentional exemption. |
| **Tax notional** | Actual executed delta, converted at the pre-swap price (Tier 1) or through the configured base-token route (Tier 2/3). | None. A shallow pool still pays tax. |
| **`blockVolume`** | Advanced by the tax notional on every taxable swap. | None. A shallow pool cannot reset the curve. |
| **Reward notional** | Same value, but only when the reward route is liquid (`MIN_POOL_USD_DEPTH` / `MIN_BENCHMARK_LIQUIDITY`). | Failing the gate zeroes rewards. |
| **Cash basis** | Exact collected token value, only when the reward notional is non-zero and `MAX_PRICE_IMPACT_BPS` passes. | Failing either gate zeroes cash only. |

A failed reward gate does not suppress tax calculation, but collection can still be skipped when the PoolManager lacks the requested unspecified-token balance; the hook emits `SurchargeSkipped` (see RT-A2 in `../FINDINGS.md`). `SwapTaxLib.taxNotionalUsdc` performs the ungated tax conversion; `SwapTaxLib.rewardNotional` reuses the value only after `PricingLib.liquidityOk` passes. Tier 2/3 metering always uses the configured base-token leg: if the quote token was specified, the actual unspecified base-token delta is the tax basis. This closes the quote-side bypass without taxing the wrong token.

---

## 6. Key Invariants

1. **Continuous Integral Invariance:** $\text{Fee}(a, c) == \text{Fee}(a, b) + \text{Fee}(b, c)$ under exact integration.
2. **Direct Delta Settlement:** Surcharge is transferred directly to `TokenJar` via `take()`; no nested `unlock()` calls.
3. **LP Protection:** Base fee (30 bps) goes 100% to LPs; surcharge flows 100% to `TokenJar`.
4. **Tax/Reward Separation:** A failed reward-depth or impact gate zeroes the reward/cash basis only; it cannot skip the tax or `blockVolume` advancement (FA-02).
5. **Two-Direction Tier 2/3 Metering:** Both base-specified and quote-specified swaps meter the configured base-token leg; quote-specified uses the actual unspecified base delta (FA-03).
