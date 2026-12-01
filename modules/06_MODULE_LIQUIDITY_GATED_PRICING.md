# Module 06 — Liquidity-Gated Trade Notional & Sybil-Proof Valuation Engine

> LP pity valuation is implemented separately in `LpPityValuator`: it values actual in-range position principal through the configured Tier 1/2/3 spot route, requires a full 30-minute target-pool TWAP window and at most 100 ticks of target spot deviation, and returns zero for ineligible deposits. This guard does not remove benchmark spot manipulation risk; pool and benchmark admission and monitoring remain necessary. See `../lootjar_confirmed_project_flow.md` for the current lifecycle.

> **Deployment Note (MVP Scope):** For the flagship MVP launch, LootJar officially operates on **Tier 1 Direct USDC-quoted pairs** (`X/USDC`, e.g., `WETH/USDC`, `USDT/USDC`), where amounts are directly comparable in native 6-decimal USDC units. The multi-hop Tier 2/3 routing specifications below represent the Phase 2 roadmap for unanchored synthetic pools.

## 1. Objective

Provide an autonomous, oracle-free, gas-minimal, and sybil-proof **USD trade notional valuation system** across arbitrary token pairs in `LootJar`.

This module formalizes **Liquidity-Gated Privilege** and **Deployment-Configurable Gates**:
1. **Deployment-Configurable Notional Floor:** The global minimum qualifying threshold (`defaultMinSwapUSD`) is passed directly at deployment (e.g., `$10` on L2s like Base/Arbitrum, or `$30` on L1 Mainnet), with optional per-pool curator overrides (`minQualifyingSwap`).
2. **Wash-Trading Disqualification on Unanchored Pairs:** Swaps on illiquid, unverified, or synthetic token pairs (e.g., `PEPE/DOGE` or attacker-minted junk pools) execute normally on Uniswap v4 core but receive $\text{Notional USD} = 0$, completely blocking Gacha rolls, streak progression, and pity farming.
3. **Deterministic 3-Tier Routing Hierarchy:** Resolves trade notional autonomously inside Uniswap v4's singleton `PoolManager` via `USDC/USDT` $\to$ `WETH` $\to$ `Disqualification`.
4. **Ghost-Pool & Flash-Loan Protection:** Enforces an active raw-liquidity floor (`MIN_BENCHMARK_LIQUIDITY`). The current code reads live benchmark spot; the floor raises the cost of tick distortion but is not a TWAP. Admin benchmark admission (§6.4) is the operational control; a bounded TWAP/external price and USD-normalized depth are the recommended hardening.
5. **Pre-Resolved 8-Bit Storage Packing:** Resolves routing at pool registration/initialization, ensuring routine swaps pay **$\le 2,100$ gas** (`extsload`) rather than running iterative runtime search loops.

---

## 2. Threat Model: The Wash-Trading & Sybil Exploit

### 2.1 The Exploit Vector (Unanchored Pools)
In a permissionless AMM an attacker could deploy two worthless tokens ($X$ and $Y$) and create an $X/Y$ pool. LootJar blocks that path at admission: `authorizePool` is `onlyOwner` and `beforeInitialize` requires the hook owner, so an attacker cannot attach the hook or initialize an authorized pool. The notional defense below still applies to any pool the owner does admit.

If the hook granted Gacha rolls, streak updates, and volume pity points based on raw reported trade units or unverified prices:
1. The attacker scripts rapid back-and-forth trades $X \leftrightarrow Y$ hundreds of times per block.
2. The real-world capital cost and fee contribution to the protocol is **$0.00**.
3. The attacker accumulates:
   - High daily streak multipliers (up to 7-day maximum odds).
   - Volume pity counters (forcing 100% Epic tier odds).
   - Continuous Gacha rolls to siphon real, institutional-grade **USDC** from the shared `LootVault`.

### 2.2 The Liquidity-Gated Defense
Any trade executed in a pool that cannot be reliably, verifiably, and robustly mapped to a deep, canonical fiat or native asset benchmark (**USDC**, **USDT**, or **WETH**) is assigned:
$$\text{Notional USD} = 0$$
$$\Delta\text{Pity} = 0, \quad \Delta\text{Streak} = 0, \quad \text{Gacha Roll} = \text{Bypassed}$$

The trade settles frictionlessly on Uniswap v4, but the reward engine completely ignores it.

---

## 3. Tiered Valuation Hierarchy & Liquidity Cascade

Valuation proceeds through a strict priority cascade:

```mermaid
flowchart TD
    Start["Swap Initiated: beforeSwap(key, params)"] --> ReadTier["Read poolPricingRegistry[poolId]"]
    
    ReadTier --> CheckTier{"Pricing Tier"}
    
    CheckTier -- "TIER_DIRECT_USD (1)" --> DirectUSD["Direct Stablecoin Pair<br/>Key contains USDC or USDT directly.<br/>Read slot0 tick of this pool.<br/>Cost: 0 extra lookups."]
    
    CheckTier -- "TIER_ANCHOR_USD (2)" --> AnchorUSD["1-Hop USD Route<br/>Token A is paired with USDC/USDT in canonical pool.<br/>Read benchmark pool slot0 tick.<br/>Verify liquidity >= MIN_BENCHMARK_LIQUIDITY."]
    
    CheckTier -- "TIER_ANCHOR_WETH (3)" --> AnchorWETH["2-Hop WETH Route<br/>Token A is paired with WETH.<br/>Read Token/WETH tick + WETH/USDC tick.<br/>Verify liquidity >= MIN_BENCHMARK_LIQUIDITY."]
    
    CheckTier -- "TIER_DISQUALIFIED (0)" --> Disqualified["NO REWARD GATE<br/>Pair has no verified benchmark route.<br/>Set Notional = $0.<br/>Skip Gacha, Streak, & Pity.<br/>Gas: Single SLOAD (~100 gas)."]
    
    DirectUSD --> EvalThreshold{"Notional USD >= effectiveMinSwapUSD?"}
    AnchorUSD --> EvalThreshold
    AnchorWETH --> EvalThreshold
    
    EvalThreshold -- Yes --> Qualify["Qualifies for Gacha Roll + Pity + Streak"]
    EvalThreshold -- No --> Dust["Dust Trade: Set Notional, Skip Rewards"]
```

### 3.1 Tier Definitions

| Pricing Tier | Classification | Benchmark Route | Extra Lookups | Code Liquidity Floor |
|---|---|---|---|---|
| **Tier 0** | `TIER_DISQUALIFIED` | None (Unverified / Low Depth) | 0 | None (Zero Rewards) |
| **Tier 1** | `TIER_DIRECT_USD` | Direct `USDC` or `USDT` in pool key | 0 | Native Pool Liquidity |
| **Tier 2** | `TIER_ANCHOR_USD` | 1-Hop to a registered `baseToken/USDC` benchmark | 1 `extsload` | `getLiquidity(benchmarkPoolId) >= MIN_BENCHMARK_LIQUIDITY` (raw `L`) |
| **Tier 3** | `TIER_ANCHOR_WETH` | 2-Hop: `baseToken/WETH` benchmark $\to$ canonical `WETH/USDC` | 2 `extsload` | Both legs must meet `MIN_BENCHMARK_LIQUIDITY` (raw `L`) |

**Tier 2 vs Tier 3 — the practical difference:**

- **Tier 2** is a single price lookup in a token/USDC pool. The target pool's configured base token must be one side of that benchmark. It fails closed for **rewards** if the benchmark is below the raw-liquidity floor or the base-token side is misconfigured; tax is still metered when a price exists. If the benchmark has no price, the tax basis is zero (configuration error).
- **Tier 3** is a triangular route: `baseToken/WETH` spot × `WETH/USDC` spot. It is for a token that has no deep direct USDC pool but does have a WETH benchmark. It requires the owner to register the canonical WETH/USDC pool via `setWethUsdcPool` and passes two liquidity checks. It adds one hop of valuation risk; the canonical WETH/USDC leg is the deep leg, while the token/WETH benchmark is the review focus.
- **Neither tier is an oracle.** Both use live benchmark spot and are used only for reward gating/tax notional, never for custody or settlement. Tier 2/3 cash basis is direction-specific: base-specified swaps collect the quote token (cash basis zero); quote-specified swaps collect the base token (valued through the benchmark when the route is liquid).
- **Two-direction metering (FA-03):** both directions meter the configured base-token leg. If the quote token was specified, the actual unspecified base-token delta is used, so the swap is taxed and the collected base token can be valued. There is no free direction.
- **Raw `L` is not USD depth.** `MIN_BENCHMARK_LIQUIDITY` is a backstop. The admission review must measure USD-normalized depth over a price band and the price impact an attacker would need to move the benchmark.

### 3.2 Tax Settlement vs Reward Gating (FA-02/FA-03)

Tier 2/3 valuation is used twice, with different gates:

| Use | Basis | Gate |
|---|---|---|
| **Tax/decay** | Actual executed base-token amount through the configured route. | None beyond `pricingTier != TIER_DISQUALIFIED`; the route may be thin. |
| **Reward** | The same value. | `liquidityOk`: benchmark (and WETH/USDC for Tier 3) must meet `MIN_BENCHMARK_LIQUIDITY`. |
| **Cash** | Exact collected token value. | Reward notional non-zero and swap impact within `MAX_PRICE_IMPACT_BPS`. |

A quote-specified swap collects the base token and can therefore produce a valued cash basis; a base-specified swap collects the quote token, whose conservative cash basis remains zero. Tax is always settled on the actual executed delta, so neither direction can bypass it.

---

## 4. Deployment & Storage Architecture

### 4.1 Deployment Parameters (Immutable)
The minimum qualifying trade size is parameterized directly in the constructor at deployment:

```solidity
IPoolManager  public immutable poolManager;
ITokenJar     public immutable tokenJar;
IERC20        public immutable usdc;
uint256       public immutable defaultMinSwapUSD; // Injected at deployment (e.g. 10e6 on L2, 30e6 on L1)
Currency      public immutable CANONICAL_USDC;
Currency      public immutable CANONICAL_USDT;
Currency      public immutable CANONICAL_WETH;
PoolId        public immutable WETH_USDC_POOL_ID;
```

### 4.2 Packed Storage Layout (`PoolPricingState`)
To guarantee optimal gas efficiency, the hook stores pool pricing metadata in a packed 256-bit slot:

```solidity
struct PoolPricingState {
    uint8   pricingTier;           // 0 = DISQUALIFIED, 1 = DIRECT_USD, 2 = ANCHOR_USD, 3 = ANCHOR_WETH
    uint8   baseTokenIndex;        // 0 = token0 is priced asset, 1 = token1
    uint16  minQualifyingSwapUSD;  // Per-pool override in whole USD (0 = use defaultMinSwapUSD)
    uint32  lastVerifiedBlock;     // Block number when benchmark liquidity was verified
    PoolId  benchmarkPoolId;       // Canonical benchmark pool ID in PoolManager
}
mapping(PoolId => PoolPricingState) public poolPricingRegistry;
```

---

## 5. Mathematical Specification of Notional Derivation

### 5.1 Direct USD Pool (Tier 1)
For pools where `key.currency1 == CANONICAL_USDC` (6 decimals):
- If `zeroForOne == true` (selling token0 for USDC):
  $$\text{notionalUSD} = \frac{\text{rawAmount} \times (\text{sqrtPriceX96})^2}{2^{192}} \times 10^{\text{decimalsAdjustment}}$$
- If `zeroForOne == false` (buying with USDC):
  $$\text{notionalUSD} = \text{rawAmount} \quad (\text{exact USDC specified})$$

### 5.2 Triangular Cross-Tick Valuation (Tier 2 & Tier 3)
For a trade of token $A$ in an exotic pair (e.g. `PEPE/DOGE`):
1. Read tick $i_{A/\text{WETH}}$ from the verified benchmark pool.
2. Read tick $i_{\text{WETH/USDC}}$ from the canonical `WETH/USDC` pool.
3. Sum composite ticks:
   $$i_{A/\text{USD}} = i_{A/\text{WETH}} + i_{\text{WETH/USDC}}$$
4. Convert composite tick to ratio via `TickMath.getSqrtRatioAtTick(int24 tick)`:
   $$\text{sqrtPriceX96} = \text{TickMath.getSqrtRatioAtTick}(i_{A/\text{USD}})$$
   $$\text{notionalUSD} = \text{FullMath.mulDiv}(\text{rawAmount}, \text{sqrtPriceX96}^2, 2^{192})$$

---

## 6. Flash-Loan & Ghost-Pool Defenses

### 6.1 Minimum Benchmark Liquidity Floor (`MIN_BENCHMARK_LIQUIDITY`)
An attacker cannot bypass the filter by creating a fake `PEPE/USDC` pool with $1 of liquidity and manipulating the tick:
```solidity
uint128 poolLiquidity = poolManager.getLiquidity(state.benchmarkPoolId);
if (poolLiquidity < MIN_BENCHMARK_LIQUIDITY) {
    return 0; // Reward/cash gate only; tax is metered separately by SwapTaxLib.
}
```

### 6.2 Benchmark pricing

Tier 2/3 valuation reads live benchmark spot; `MIN_BENCHMARK_LIQUIDITY` measures raw liquidity and is only a backstop. Current accepted and unresolved issues: [FINDINGS.md](../docs/FINDINGS.md).

### 6.3 Admin Pool Admission

Pool admission is owner-only. The admin reviews each asset’s real external value, independent price and liquidity source, and depth over a price band. The owner authorizes, initializes, and seeds deep liquidity in one owner-controlled batch or private bundle before enabling rewards. Keep a record of asset, external reference, depth, pool key, initialization and seeding transactions, reviewer, and monitoring owner. Monitor admitted pools; `MIN_POOL_USD_DEPTH` is only a backstop.

Current accepted and unresolved issues: [FINDINGS.md](../docs/FINDINGS.md).

### 6.4 Benchmark Admission

Benchmark configuration is owner-only. Review the base-token and benchmark composition, external price, USD-normalized depth over a price band, and price impact for the relevant manipulation size. Tier 3 requires the canonical WETH/USDC pool. Maintain the route, depth, impact, reviewer, and monitoring records and re-review routes when liquidity changes. `MIN_BENCHMARK_LIQUIDITY` is a raw-liquidity backstop, not the admission standard.

Current accepted and unresolved issues: [FINDINGS.md](../docs/FINDINGS.md).

---

## 7. Concrete Execution Scenarios

### Scenario A: Standard Swapper on `PEPE / DOGE`
1. Trader swaps 10,000,000 PEPE for DOGE.
2. Hook reads `poolPricingRegistry[PEPE_DOGE_POOL_ID]`:
   - Configured route: `TIER_ANCHOR_WETH` pointing to canonical `PEPE/WETH` pool.
   - Benchmark liquidity: 180 WETH of active depth. The admin admission record captures USD-normalized depth and price impact; the code's raw `MIN_BENCHMARK_LIQUIDITY` floor is only a backstop.
3. Hook derives USD value:
   - 10,000,000 PEPE $\to 0.02\text{ WETH} \approx \$64.00\text{ USD}$.
4. Evaluation:
   - $\$64.00 \ge \text{effectiveMinSwapUSD}$ ($\$10$ or $\$30$).
5. **Outcome:** Qualifies. Trader receives Gacha roll, volume pity points ($\Delta\text{pity} = 64 / \text{base}$), and daily streak increment.

### Scenario B: Wash-Trading Exploit on Unanchored Meme Pair
1. Attacker deploys tokens `SHIT1` and `SHIT2`, creates a pool, and wash-trades $1,000,000 worth of synthetic tokens back and forth.
2. Hook reads `poolPricingRegistry[SHIT1_SHIT2_POOL_ID]`:
   - No verified route to USDC, USDT, or WETH exists.
   - Route status: `TIER_DISQUALIFIED (0)`.
3. Hook skips valuation:
   - $\text{notionalUSD} = 0$.
4. **Outcome:** Swap executes normally on Uniswap v4 AMM.
   - **Zero Gacha rolls.**
   - **Zero pity points.**
   - **Zero streak progression.**
   - Attacker burns gas and extracts zero USDC from the vault.

---

## 8. Solidity Reference Implementation (`LootJarPricingLib.sol`)

```solidity
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "v4-core/types/Currency.sol";
import {StateLibrary} from "v4-core/libraries/StateLibrary.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";
import {FullMath} from "v4-core/libraries/FullMath.sol";

library LootJarPricingLib {
    using StateLibrary for IPoolManager;
    using CurrencyLibrary for Currency;
    using PoolIdLibrary for PoolKey;

    uint8 public constant TIER_DISQUALIFIED = 0;
    uint8 public constant TIER_DIRECT_USD    = 1;
    uint8 public constant TIER_ANCHOR_USD    = 2;
    uint8 public constant TIER_ANCHOR_WETH   = 3;

    uint128 public constant MIN_BENCHMARK_LIQUIDITY_USD  = 50_000 * 1e6; // $50,000 USDC
    uint128 public constant MIN_BENCHMARK_LIQUIDITY_WETH = 25 * 1e18;    // 25 WETH

    struct PoolPricingState {
        uint8   pricingTier;
        uint8   baseTokenIndex;
        uint16  minQualifyingSwapUSD;
        uint32  lastVerifiedBlock;
        PoolId  benchmarkPoolId;
    }

    function resolveTradeNotionalUSD(
        IPoolManager poolManager,
        PoolKey calldata key,
        uint128 rawAmount,
        bool zeroForOne,
        PoolPricingState memory state,
        Currency canonicalUsdc,
        Currency canonicalWeth,
        PoolId wethUsdcPoolId
    ) internal view returns (uint256 notionalUSD) {
        if (state.pricingTier == TIER_DISQUALIFIED) {
            return 0;
        }

        // Tier 1: Direct USD Stablecoin Pair
        if (state.pricingTier == TIER_DIRECT_USD) {
            if (key.currency0 == canonicalUsdc) {
                return zeroForOne ? rawAmount : _convertFromTick(poolManager, key.toId(), rawAmount, false);
            }
            if (key.currency1 == canonicalUsdc) {
                return zeroForOne ? _convertFromTick(poolManager, key.toId(), rawAmount, true) : rawAmount;
            }
        }

        // Tier 2: 1-Hop to Canonical USDC/USDT
        if (state.pricingTier == TIER_ANCHOR_USD) {
            uint128 benchLiq = poolManager.getLiquidity(state.benchmarkPoolId);
            if (benchLiq < MIN_BENCHMARK_LIQUIDITY_USD) return 0;
            return _convertFromTick(poolManager, state.benchmarkPoolId, rawAmount, state.baseTokenIndex == 0);
        }

        // Tier 3: 2-Hop to WETH -> USDC
        if (state.pricingTier == TIER_ANCHOR_WETH) {
            uint128 benchLiq = poolManager.getLiquidity(state.benchmarkPoolId);
            if (benchLiq < MIN_BENCHMARK_LIQUIDITY_WETH) return 0;

            uint256 wethAmount = _convertFromTick(poolManager, state.benchmarkPoolId, rawAmount, state.baseTokenIndex == 0);
            return _convertEthToUsd(poolManager, wethUsdcPoolId, wethAmount);
        }

        return 0;
    }

    function _convertEthToUsd(
        IPoolManager poolManager,
        PoolId wethUsdcPoolId,
        uint256 ethAmount
    ) private view returns (uint256) {
        (uint160 sqrtPriceX96, , , ) = poolManager.getSlot0(wethUsdcPoolId);
        uint256 priceX192 = uint256(sqrtPriceX96) * uint256(sqrtPriceX96);
        return FullMath.mulDiv(ethAmount, priceX192, (1 << 192) * 1e12);
    }

    function _convertFromTick(
        IPoolManager poolManager,
        PoolId poolId,
        uint256 amount,
        bool zeroForOne
    ) private view returns (uint256) {
        (uint160 sqrtPriceX96, , , ) = poolManager.getSlot0(poolId);
        uint256 priceX192 = uint256(sqrtPriceX96) * uint256(sqrtPriceX96);
        return zeroForOne
            ? FullMath.mulDiv(amount, priceX192, 1 << 192)
            : FullMath.mulDiv(amount, 1 << 192, priceX192);
    }
}
```

---

## 9. Integration Crosswalk with Master Architecture

| Module | Cross-Cutting Linkage | Invariant Protected |
|---|---|---|
| **Module 00 (§2, §3.1, §7)** | Currency Model & Solvency Proof | Guarantees only economically legitimate volume can claim from the global USDC `LootVault`. |
| **Module 04 (§2.1)** | Curation Quests & Rebalance Gates | Prevents spam rebalance quests on synthetic or illiquid pairs. |
| **Module 05 (§2.0, §2.5)** | Qualifying Gate & Volume Pity Timer | Connects `defaultMinSwapUSD` deployment configuration with real-time USD notional evaluation. |

---

## 10. Canonical Parameter Set

> **Implementation note:** the constants below are the original design reference. The deployed hook uses a single raw-liquidity backstop, `MIN_BENCHMARK_LIQUIDITY = 100_000_000_000`, for the Tier 2 benchmark, the Tier 3 token/WETH leg, and the WETH/USDC leg. It does **not** implement separate `$50,000`/`25 WETH` constants; USD-normalized depth is enforced by admin benchmark admission, not by these constants.

```solidity
// Minimum benchmark liquidity gates
uint128 public constant MIN_BENCHMARK_LIQUIDITY_USD  = 50_000 * 1e6; // $50,000
uint128 public constant MIN_BENCHMARK_LIQUIDITY_WETH = 25 * 1e18;    // 25 WETH

// Pricing Tier Identifiers
uint8   public constant TIER_DISQUALIFIED            = 0;
uint8   public constant TIER_DIRECT_USD              = 1;
uint8   public constant TIER_ANCHOR_USD              = 2;
uint8   public constant TIER_ANCHOR_WETH             = 3;
```
