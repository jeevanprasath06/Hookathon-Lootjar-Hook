# AUDIT_COVERAGE.md — Complete Code Inventory & Protocol Model

> **Historical snapshot:** Descriptions and proposed fixes below reflect an earlier code version. Immediate-roll and `tx.origin` fallback proposals are superseded; all eligible swaps now use later-block commit-claim. For the current flow and deployment see [lootjar_confirmed_project_flow.md](lootjar_confirmed_project_flow.md) and [DEPLOYED_SEPOLIA.md](DEPLOYED_SEPOLIA.md). Historical audit findings are preserved and have not been revalidated by this notice.

**Date**: November 27, 2026  
**Status**: 100% Scope Inventory & Protocol Model Complete  
**Codebase**: 20 Solidity Contracts/Libraries, 2,538 nSLOC  

---

## 1. High-Level Contract Summary Matrix

| Contract | Functions | Modifiers | Roles | Storage | External Calls | Financial Logic | State Changes | Reviewed |
|---|:---:|:---:|---|---|---|---|---|:---:|
| `LootJarHook` (`SCOPE-01`) | 32 | 3 | `owner`, `curator`, `poolManager` | 15 persistent, 4 transient | PoolManager, TokenJar, USDC, PityCustody | Integral surcharge, decay, Gacha PRNG, 70/30 split | PoolConfig, Volume, UserStreak, Commitments, Vault | ✅ YES |
| `LootPositionCustody` (`SCOPE-02`) | 8 | 1 | `governance` (hook owner), `positionOwner` | 5 storage mappings/slots | PositionManager, Permit2, Ledger, Valuator, Tokens | Principal custody, non-transferable LP shares | Positions, Accounting status | ✅ YES |
| `LpPityLedger` (`SCOPE-03`) | 6 | 2 | `owner`, `custody` | 3 mappings | None | Proportional debit round-up, credit round-down | Settings, Credits, User Balances | ✅ YES |
| `LpPityValuator` (`SCOPE-04`) | 4 | 0 | None (Pure/View) | Immutable bindings | PoolManager, Hook | In-range tick delta valuation, TWAP lookback | None (Pure view) | ✅ YES |
| `SimpleMultisig` (`SCOPE-05`) | 5 | 0 | `owners` (threshold `k` of `n`) | 4 mappings/slots | Target execution contracts via call | Batch transaction execution | Signers, Nonce, Executed hashes | ✅ YES |
| `TokenJar` (`SCOPE-06`) | 4 | 1 | `owner`, `releaser` | 3 slots | ERC20 transfers | ERC20 fee holding & release | Owner, Releaser, Latch | ✅ YES |
| `ExchangeReleaser` (`SCOPE-07`) | 2 | 0 | None (Permissionless auction) | 3 slots | TokenJar, USDC, Searcher | Continuous Dutch auction pricing | Nonce, Balance | ✅ YES |
| `AntiJITLib` (`SCOPE-08`) | 2 | 0 | None (Library) | Caller storage | None | Same-block deposit lock | Position deposit block | ✅ YES |
| `DecayMath` (`SCOPE-09`) | 4 | 0 | None (Library) | Stateless | None | Exponential decay integral | None | ✅ YES |
| `GachaEngine` (`SCOPE-10`) | 6 | 0 | None (Library) | Stateless | None | Pity shift, loyalty ladder, roll PRNG | None | ✅ YES |
| `LootVaultLib` (`SCOPE-11`) | 6 | 0 | None (Library) | Stateless | None | $M(t)$ scaled payouts, 70/30 split, caps | None | ✅ YES |
| `LpPityMath` (`SCOPE-12`) | 3 | 0 | None (Library) | Stateless | None | Fixed-point credit/debit rounding | None | ✅ YES |
| `PricingLib` (`SCOPE-13`) | 12 | 0 | None (Library) | Caller state | PoolManager (`extsload`) | 3-tier USD conversion, liquidity checks | None | ✅ YES |
| `SwapTaxLib` (`SCOPE-14`) | 4 | 0 | None (Library) | Caller state | None | Tax notional, reward notional, impact | None | ✅ YES |
| `TwapOracle` (`SCOPE-15`) | 7 | 0 | None (Library) | Ring buffer | None | Geometric mean TWAP, interpolation | Ring observations, head | ✅ YES |
| `DecayMathHelper` (`SCOPE-16`) | 1 | 0 | None (Contract) | Stateless | None | Average pips integration wrapper | None | ✅ YES |
| `ILootJarHook` (`SCOPE-17`) | 0 | 0 | Interface | Interfaces | None | None | None | ✅ YES |
| `ITokenJar` (`SCOPE-18`) | 0 | 0 | Interface | Interfaces | None | None | None | ✅ YES |
| `IExchangeReleaser` (`SCOPE-19`)| 0 | 0 | Interface | Interfaces | None | None | None | ✅ YES |
| `MockERC20` (`SCOPE-20`) | 4 | 0 | Minter | 2 mappings | None | ERC20 balances | Balances, Allowances | ✅ YES |

---

## 2. Exhaustive Function Inventory (`F-001` through `F-090`)

### `LootJarHook.sol` (`SCOPE-01`)
- `F-001`: `authorizePool(PoolKey, address, int24, uint32)` — Admin pool authorization, seeds initial target and lock.
- `F-002`: `setTargetTick(PoolId, int24)` — Curator 30-min rate-limited 500-tick slew target updater.
- `F-003`: `setPoolPricing(PoolKey, uint8, uint8, PoolKey, Currency)` — Admin Tier 2/3 pricing route configuration.
- `F-004`: `setPoolLockBlocks(PoolId, uint32)` — Admin lock duration adjustment within $[1, 1000]$ blocks.
- `F-005`: `setPoolMinQualifyingSwap(PoolId, uint128)` — Admin per-pool minimum swap USD override.
- `F-006`: `setPityCustody(address)` — One-time binding of the `LootPositionCustody` contract.
- `F-007`: `setWethUsdcPool(PoolKey)` — Admin canonical WETH/USDC benchmark pool registration.
- `F-008`: `beforeInitialize(address, PoolKey, uint160)` — Callback restricting pool initialization to hook owner; seeds TWAP oracle.
- `F-009`: `afterInitialize(address, PoolKey, uint160, int24)` — No-op interface callback.
- `F-010`: `beforeAddLiquidity(address, PoolKey, ModifyLiquidityParams, bytes)` — Anti-JIT deposit recordation.
- `F-011`: `afterAddLiquidity(...)` — No-op interface callback.
- `F-012`: `beforeRemoveLiquidity(address, PoolKey, ModifyLiquidityParams, bytes)` — Anti-JIT lock enforcement (`lockBlocks`).
- `F-013`: `afterRemoveLiquidity(...)` — No-op interface callback.
- `F-014`: `beforeSwap(address, PoolKey, SwapParams, bytes)` — Decay integral tax calculation, transient handoffs, quest evaluation.
- `F-015`: `afterSwap(address, PoolKey, SwapParams, BalanceDelta, bytes)` — Surcharge settlement via `take()`, block volume advancement, Gacha execution / commitment.
- `F-016`: `syncUsdc()` — Permissionless cumulative accounting of newly arrived USDC, splits 70% LootVault / 30% LP reserve.
- `F-017`: `claimUsdc()` — Pull-based user jackpot/rebate withdrawal.
- `F-018`: `claimRewards()` — Alias to `claimUsdc()`.
- `F-019`: `donateLpReserve(PoolKey, uint256)` — Admin donation of 30% LP reserve to active pool in-range LPs via `manager.donate()`.
- `F-020`: `unlockCallback(bytes)` — Internal PoolManager callback for LP reserve donation settlement.
- `F-021`: `claimRoll(uint256)` — 2-step commit-claim resolution for smart contract swappers in $[N+1, N+256]$.
- `F-022`: `beforeDonate(...)` — Reverts (`NotImplemented`).
- `F-023`: `afterDonate(...)` — Reverts (`NotImplemented`).
- `F-024`: `_updateTwap(PoolId)` — Ring-buffer TWAP observation recorder.
- `F-025`: `_questFor(...)` — Directional rebalance quest validator.
- `F-026`: `_settleAndAdvance(...)` — Volume advancement and tax settlement dispatch.
- `F-027`: `_settleSurcharge(...)` — Calls `poolManager.take()` and routes funds to `TokenJar`.
- `F-028`: `_valueSurcharge(...)` — Valuation of collected fee token into 6-decimal USDC.
- `F-029`: `_processLoot(...)` — Gacha routing (EOA immediate vs Contract commit).
- `F-030`: `_resolveImmediate(...)` — Direct roll resolution with post-swap delta entropy.
- `F-031`: `_commitRoll(...)` — Storage write of `RollCommitment` for contract swapper.
- `F-032`: `_settleRoll(...)` — Payout calculation, pity increment, and payout crediting.

### `LootPositionCustody.sol` (`SCOPE-02`)
- `F-033`: `configure(LpPityLedger, LpPityValuator)` — One-time governance configuration of ledger & valuator.
- `F-034`: `bonusOf(bytes32, address)` — View returning applicable LP points for user in pool.
- `F-035`: `openPosition(PoolKey, int24, int24, uint128, uint128, uint128, uint256)` — Mints PositionManager NFT owned by custody, values principal, credits ledger.
- `F-036`: `increase(uint256, uint128, uint128, uint128, uint256)` — Adds liquidity to recorded position, records additional credit.
- `F-037`: `decrease(uint256, uint128, uint128, uint128, uint256)` — Removes liquidity, debits ledger points proportionally.
- `F-038`: `close(uint256, uint128, uint128, uint256)` — Burns position NFT, removes remaining credit, returns tokens to user.
- `F-039`: `position(uint256)` — View returning recorded position parameters and owner.
- `F-040`: `_recordAdd(...)` & `_recordRemove(...)` — Internal ledger dispatch with `accountingDisabled` catch latch.

### `LpPityLedger.sol` (`SCOPE-03`)
- `F-041`: `setRate(bytes32, uint128)` — Owner configuration of pity points per USD (18 decimals).
- `F-042`: `setPaused(bytes32, bool)` — Owner emergency pause of pool accrual and bonus application.
- `F-043`: `resetEpoch(bytes32)` — Owner invalidation of prior credits without touching liquidity.
- `F-044`: `bonusOf(bytes32, address)` — View of active epoch balance.
- `F-045`: `recordAdd(uint256, bytes32, address, uint128, uint128)` — Custody-only credit recording.
- `F-046`: `recordRemove(uint256, uint128)` — Custody-only proportional credit deduction.

### `LpPityValuator.sol` (`SCOPE-04`)
- `F-047`: `quote(PoolKey, int24, int24, uint128)` — Quotes in-range position principal in USDC; enforces 30-min TWAP warmup & 100-tick spot deviation gate.
- `F-048`: `_zeroToOne(uint256, uint160)` — Internal price conversion.
- `F-049`: `_oneToZero(uint256, uint160)` — Internal price conversion.

### `multisig.sol` (`SCOPE-05`)
- `F-050`: `execute(address, uint256, bytes, bytes[])` — Threshold signature verification and batch execution.
- `F-051`: `executeBatch(address[], uint256[], bytes[], bytes[])` — Multi-target batch execution.
- `F-052`: `isSigner(address)` — View checking signer membership.
- `F-053`: `nonce()` — Current replay-prevention nonce.

### `TokenJar.sol` (`SCOPE-06`)
- `F-054`: `setReleaser(address)` — Owner one-time setter latching the Dutch auction releaser.
- `F-055`: `transferOwnership(address)` — Ownership transfer (blocked once releaser is locked).
- `F-056`: `renounceOwnership()` — Ownership renouncement (requires releaser to be locked).
- `F-057`: `release(Currency[], address)` — Releaser-only transfer of accumulated tokens to winner.

### `ExchangeReleaser.sol` (`SCOPE-07`)
- `F-058`: `release(Currency[], uint256, uint256)` — Permissionless Dutch auction buyout of jar tokens for USDC.
- `F-059`: `currentPrice(uint256)` — Continuous linear decay price derivation.

### Core Libraries (`SCOPE-08` to `SCOPE-15`)
- `F-060`: `AntiJITLib.checkLock(mapping, bytes32, uint32, uint32)` — Anti-JIT block window validation.
- `F-061`: `AntiJITLib.record(mapping, bytes32, uint32)` — Anti-JIT block window storage write.
- `F-062`: `DecayMath.integral(uint128, uint128, uint128, uint24)` — Analytical continuous decay integration.
- `F-063`: `DecayMath.effectivePips(uint128, uint128, uint128, uint24)` — Average surcharge pip conversion.
- `F-064`: `GachaEngine.effectiveEpicThreshold(uint16, uint32, bool)` — Floor-clamped (7990) Epic threshold derivation.
- `F-065`: `GachaEngine.streakShift(uint32)` — Loyalty ladder threshold reduction.
- `F-066`: `GachaEngine.pityMultiplierBps(uint32)` — Loyalty ladder pity rate multiplier.
- `F-067`: `GachaEngine.pityIncrement(uint256, uint128, uint32, bool)` — Volume-weighted pity unit calculation.
- `F-068`: `GachaEngine.resolveTier(uint16, uint16)` — Uniform outcome categorization into 4 tiers.
- `F-069`: `GachaEngine.roll(uint256)` — Uniform modulo PRNG reduction.
- `F-070`: `LootVaultLib.split(uint256)` — 70% LootVault / 30% LP Reserve math.
- `F-071`: `LootVaultLib.rarePayout(uint256)` — 50% fee rebate formula.
- `F-072`: `LootVaultLib.epicPayout(uint256, uint16)` — $M(t)$ scaled fee refund formula.
- `F-073`: `LootVaultLib.legendaryPayout(uint256, uint256)` — 25% vault jackpot formula.
- `F-074`: `LootVaultLib.capToVault(uint256, uint256)` — Solvency cap enforcement against unallocated vault.
- `F-075`: `LpPityMath.credit(uint128, uint128)` — Fixed-point credit calculation (rounds down).
- `F-076`: `LpPityMath.debit(uint256, uint128, uint128)` — Fixed-point debit calculation (rounds up).
- `F-077`: `LpPityMath.effective(uint16, uint256, uint16)` — 20-point combined cap combination.
- `F-078`: `PricingLib.classify(PoolKey, Currency)` — Direct USD tier detection.
- `F-079`: `PricingLib.directUsdNotional(...)` — Tier 1 pre-swap spot notional valuation.
- `F-080`: `PricingLib.tradeNotionalUsdc(...)` — 3-tier cascade reward notional resolver.
- `F-081`: `PricingLib.baseAmountNotionalUsdc(...)` — Two-direction base leg metering for tax and cash.
- `F-082`: `PricingLib.liquidityOk(...)` — Raw liquidity floor gate check.
- `F-083`: `SwapTaxLib.taxNotionalUsdc(...)` — Unconditional tax basis resolution.
- `F-084`: `SwapTaxLib.rewardNotional(...)` — Liquidity-gated reward basis resolution.
- `F-085`: `SwapTaxLib.impactOk(...)` — 500 bps price impact gate.
- `F-086`: `TwapOracle.write(State, int24, uint32)` — Ring buffer observation updater.
- `F-087`: `TwapOracle.seed(State, int24, uint32)` — Initial tick seeder.
- `F-088`: `TwapOracle.hasFullWindow(State, uint32, uint32)` — 1,800s window check.
- `F-089`: `TwapOracle.consult(State, uint32, uint32, int24)` — Binary-search interpolated TWAP reader.
- `F-090`: `DecayMathHelper.averagePips(...)` — External helper exposing DecayMath.

---

## 3. Protocol Architecture & Execution Models

```mermaid
flowchart TD
    subgraph Swapper["Trader / MEV Searcher"]
        Trader["User Wallet / Bot"]
    end

    subgraph UniswapV4["Uniswap v4 Core"]
        PM["PoolManager (Singleton)"]
    end

    subgraph Hook["LootJarHook (0x2AC4)"]
        BeforeSwap["beforeSwap(): Decay Integral Surcharge"]
        AfterSwap["afterSwap(): Settle Surcharge & Trigger Gacha"]
        LootVault["LootVault (70% USDC)"]
        LPReserve["Curated LP Reserve (30% USDC)"]
        TWAP["TwapOracle (Ring Buffer)"]
    end

    subgraph TJAR["TJAR System"]
        Jar["TokenJar (ERC20 Surcharge Vault)"]
        Releaser["ExchangeReleaser (Dutch Auction)"]
    end

    subgraph CustodySystem["LP Custody & Pity"]
        Custody["LootPositionCustody (Holds Position NFT)"]
        Valuator["LpPityValuator (TWAP & Spot Guard)"]
        Ledger["LpPityLedger (Pity Credits)"]
    end

    Trader -->|swap()| PM
    PM -->|beforeSwap()| BeforeSwap
    BeforeSwap -->|Calculate Tax| Hook
    PM -->|afterSwap()| AfterSwap
    AfterSwap -->|take() Fee| Jar
    AfterSwap -->|Query LP Bonus| Custody
    Custody -->|bonusOf()| Ledger
    AfterSwap -->|Roll / Commit| LootVault
    Releaser -->|Buyout Jar Assets| Jar
    Releaser -->|Send Clean USDC| Hook
    Hook -->|syncUsdc() 70/30| LootVault
    Hook -->|syncUsdc() 70/30| LPReserve
```

### Complete Lifecycle Flow Mapping
1. **Liquidity Addition**: LP deposits tokens into `LootPositionCustody.openPosition` $\to$ `PositionManager` mints ERC-721 $\to$ `LpPityValuator.quote` validates TWAP warmup and $\le 100$ tick deviation $\to$ `LpPityLedger.recordAdd` credits points (rounded down) $\to$ `LootJarHook.beforeAddLiquidity` records `depositBlock`.
2. **Top-of-Block Surcharge**: Swapper calls `PoolManager.swap()` $\to$ `beforeSwap` evaluates block volume and computes exponential decay integral $\to$ swap executes on Uniswap dynamic curve $\to$ `afterSwap` calls `manager.take()` to siphon fee token directly to `TokenJar`.
3. **Consumer Gacha Roll**:
   - `afterSwap` checks `notionalUSD >= minQualifyingSwap`.
   - Queries `custody.bonusOf` and combines LP points with swap pity under the 20-point cap.
   - If `sender == tx.origin && sender.code.length == 0`: Rolls immediately, resolves tier, credits pull-based USDC claimable payout.
   - If contract caller / delegated account: Stores `RollCommitment`, swapper or keeper calls `claimRoll` in block $[N+1, N+256]$.
4. **TJAR Dutch Auction & Vault Funding**: Searchers call `ExchangeReleaser.release()` providing clean USDC $\to$ tokens in `TokenJar` released $\to$ USDC sent to `LootJarHook` $\to$ `syncUsdc()` splits 70% to `lootVaultUsdc` and 30% to `curatedLpReserveUsdc`.
5. **Reserve Donation**: Multisig calls `donateLpReserve()` $\to$ hook calls `manager.unlock()` and `manager.donate()` distributing clean USDC to active in-range LPs.
