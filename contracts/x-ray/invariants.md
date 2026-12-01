# Invariant Map — LootJar

> **Historical snapshot:** Descriptions and proposed fixes below reflect an earlier code version. Immediate-roll and `tx.origin` fallback proposals are superseded; all eligible swaps now use later-block commit-claim. For the current flow and deployment see [../../lootjar_confirmed_project_flow.md](../../docs/lootjar_confirmed_project_flow.md) and [../../DEPLOYED_SEPOLIA.md](../../docs/DEPLOYED_SEPOLIA.md). Historical audit findings are preserved and have not been revalidated by this notice.

Source scan: `x-ray/entry-points-scan.txt` (updated 2026-11-27 covering all 16 core contracts, libraries, and custody subsystem).

Four sections: enforced guards, single-contract invariants, cross-contract invariants, economic invariants.

---

## 1. Enforced Guards (Reference)

#### G-1 — PoolManager-only callbacks
- **Location:** `LootJarHook.sol:185-188`, `490`, `523`, `572`, `602`, `657`, `983`
- **Guard:** `msg.sender == address(poolManager)` via `onlyPoolManagerCallback`; `beforeInitialize` also requires `sender == owner`.
- **Purpose:** Prevents arbitrary callers from driving hook state or initializing an authorized pool.

#### G-2 — Owner-only configuration
- **Location:** `LootJarHook.sol:178-181`, `297`, `360`, `436`, `445`, `454`, `462`, `960`
- **Guard:** `msg.sender == owner`
- **Purpose:** Gates pool admission, lock, pricing, custody binding, and reserve donation.

#### G-3 — Curator-only target updates
- **Location:** `LootJarHook.sol:336-354`
- **Guard:** `msg.sender == cfg.curator`, 1,800s cooldown, `|delta| <= 500`
- **Purpose:** Bounds quest-direction changes.

#### G-4 — Lock range
- **Location:** `LootJarHook.sol:269-273`, `307`, `436-441`
- **Guard:** `lockBlocks - 1 < 1_000` (unchecked) → valid `[1,1000]`
- **Purpose:** Prevents zero/unbounded JIT locks; code enforces explicit bounds.

#### G-5 — Commit window
- **Location:** `LootJarHook.sol:1039-1073`
- **Guard:** `block.number > commitBlock` and `<= commitBlock + 256`; one-shot `claimed`.
- **Purpose:** Fixed-blockhash roll; prevents same-block or late claiming.

#### G-6 — TokenJar one-shot releaser
- **Location:** `TokenJar.sol:50-58`
- **Guard:** `!releaserLocked`, non-zero, `_releaser != owner`.
- **Purpose:** Owner cannot rotate the releaser after configuration.

#### G-7 — Reentrancy
- **Location:** `LootJarHook.sol:190-195`, `afterSwap`, `syncUsdc`, `claim*`, `donateLpReserve`, `LootPositionCustody.sol:60-66`
- **Guard:** `_reentrancyStatus` transient; donation callback hash-bound; custody `nonReentrant`.
- **Purpose:** Blocks nested entry during settlement or position operations.

#### G-8 — TokenJar releaser-only release
- **Location:** `TokenJar.sol:80-82`
- **Guard:** `msg.sender == releaser`
- **Purpose:** Only configured releaser can sweep jar assets.

#### G-9 — Delegated EOA & contract commit-claim routing
- **Location:** `LootJarHook.sol:1129-1134`
- **Guard:** `if (sender == tx.origin && sender.code.length == 0)` routes immediate; otherwise routes to `_commitRoll(ctx)`.
- **Purpose:** Prevents code-bearing accounts (e.g. EIP-7702 delegated EOAs, smart contract swappers) from atomically reverting losing rolls.

#### G-10 — One-time Pity Custody binding
- **Location:** `LootJarHook.sol:454-460`
- **Guard:** `pityCustody == address(0) && custody != address(0) && ILpBonusCustody(custody).hook() == address(this)`.
- **Purpose:** Immutable binding of the trusted custody contract.

---

## 2. Inferred Invariants (Single-Contract)

#### I-1 — Vault accounting identity
- **Location:** `LootJarHook.sol:930-944`, `946-958`, `960-980`, `1199-1212`
- **Property:** `lootVaultUsdc + curatedLpReserveUsdc + reservedForClaims == totalUsdcReceived - totalUsdcPaidOut - totalUsdcDonated`.
- **Derivation:** `syncUsdc` adds incoming split; `_creditPayout` moves vault $\to$ reserved; `_claim` moves reserved $\to$ paidOut; `donateLpReserve` moves curated $\to$ donated.
- **On-chain:** Yes.

#### I-2 — Split bounds
- **Location:** `LootVaultLib.sol:17-20`, `LootJarHook.sol:714-717`
- **Property:** Cumulative vault side $\le 70\%$ of received; LP side $\ge 30\%$ (rounding remainder to LP).
- **Derivation:** `toLootVault = floor(incoming * 7000 / 10000)`, `toLpReserve = incoming - toLootVault`.
- **On-chain:** Yes.

#### I-3 — Reserved-claim solvency
- **Location:** `LootJarHook.sol:1006-1018`, `1199-1212`
- **Property:** `claimableUsdc[user] <= reservedForClaims <= usdc.balanceOf(hook)`.
- **Derivation:** Credit increases reserved by exact paid amount; claim checks both before transfer.
- **On-chain:** Yes.

#### I-4 — Reward basis never exceeds tax basis
- **Location:** `SwapTaxLib.sol:104-114`; `LootJarHook.sol:773-802`
- **Property:** `rewardNotional == 0 || rewardNotional == taxNotional`; `rewardNotional` requires `rewardEligible` and `liquidityOk`.
- **Derivation:** `rewardNotional` returns `taxNotional` only after gate; `_advanceVolume` sets `taxNotional` first.
- **On-chain:** Yes.

#### I-5 — Cash basis is collected-token value
- **Location:** `LootJarHook.sol:834-895`; `PricingLib.sol:295-327`
- **Property:** Tier 1 cash = exact collected token at pre-swap price; Tier 2/3 cash = exact collected base token through benchmark; quote-token cash = 0 (documented).
- **Derivation:** `valueInUsdcAtPrice` / `valueCollectedInUsdc`; `if (!(token == baseToken)) return 0`.
- **On-chain:** Yes (documented directional limitation).

#### I-6 — Pool route consistency
- **Location:** `LootJarHook.sol:360-406`, `786-813`
- **Property:** A Tier 2/3 pool's configured `baseToken` is one of its currencies and `baseTokenIndex` matches the benchmark side.
- **Derivation:** The key-based `setPoolPricing` resolves both keys and rejects a wrong base token, wrong benchmark side, or wrong Tier 2/3 quote asset.
- **On-chain:** Yes.

#### I-7 — Anti-JIT lock applies to removal
- **Location:** `LootJarHook.sol:572-585`; `AntiJITLib.sol:54-64`
- **Property:** A position cannot be removed before `depositBlock + cfg.lockBlocks`.
- **Derivation:** `beforeRemoveLiquidity` reads stored deposit block and current lock.
- **On-chain:** Yes, explicit bounds enforced.

#### I-8 — LP Pity Credit Round-Down
- **Location:** `LpPityMath.sol:19-21`; `LpPityLedger.sol:105`
- **Property:** Fractional LP pity credits round down (`mulDiv(valueUsdc, rateWad, 1e6)`).
- **Derivation:** Splitting a deposit into $N$ micro-deposits produces $\le$ the credits of a single combined deposit.
- **On-chain:** Yes.

#### I-9 — LP Pity Debit Round-Up
- **Location:** `LpPityMath.sol:27-36`; `LpPityLedger.sol:125`
- **Property:** Debits on liquidity removal round up (`mulDivRoundingUp(creditWad, removed, total)`).
- **Derivation:** Splitting a withdrawal into micro-withdrawals never leaves unearned residual credit.
- **On-chain:** Yes.

#### I-10 — LP Pity Persistence Across Roll Resets
- **Location:** `LootJarHook.sol:1186-1191`; `LpPityLedger.sol:77-80`
- **Property:** An Epic/Legendary roll hit resets `streak.pityPoints = 0`, but does not decrement `_balances` in `LpPityLedger`.
- **Derivation:** LP points are separately tracked from swap pity; they persist until liquidity removal or epoch reset.
- **On-chain:** Yes.

#### I-11 — LP Pity Cap Integration
- **Location:** `LpPityMath.sol:39-43`; `LootJarHook.sol:1110-1117`
- **Property:** Combined effective pity $\le \text{PITY\_CAP} = 20$.
- **Derivation:** Whole LP points (`wad / 1e18`) add to `streak.pityPoints` strictly bounded by 20.
- **On-chain:** Yes.

---

## 3. Inferred Invariants (Cross-Contract)

#### X-1 — Authorized pool cannot be initialized at an arbitrary price
- **Caller side:** `LootJarHook.beforeInitialize:490-514` requires `sender == owner` before checking authorization, dynamic fee, and hook identity.
- **Callee side:** `PoolManager.initialize` is one-shot; only the owner can reach the hook's initializer.
- **Property:** Only the owner can initialize; production submits authorize + initialize + seed as one `SimpleMultisig` batch.
- **On-chain:** Yes. Evidence: `test/audit/PoolInitializationRace.t.sol` proves a non-owner reverts; `ContractFixes.t.sol` proves the multisig batch.

#### X-2 — Tier 2/3 benchmark is canonical and deep
- **Caller side:** Key-based `setPoolPricing` validates base-token membership and benchmark side; `setWethUsdcPool` validates USDC/WETH consistency.
- **Callee side:** `PricingLib.baseAmountNotionalUsdc` uses the validated side and live `slot0`.
- **Property:** Composition/side is code-enforced; benchmark depth, quality, and canonical WETH/USDC identity remain admission-record controls.
- **On-chain:** Composition/side yes; depth/quality operational.

#### X-3 — TokenJar cannot be permanently disabled
- **Caller side:** `renounceOwnership:72-80` requires `releaserLocked`.
- **Callee side:** `setReleaser` is the only way to set a releaser; the jar cannot be renounced before that path is configured.
- **Property:** Owner renounce implies a usable releaser.
- **On-chain:** Yes.

#### X-4 — Custody Position Non-Transferability & Valuation Integrity
- **Caller side:** `LootPositionCustody.sol:116-200` holds the PositionManager ERC-721 token in its own address. No transfer functions exist.
- **Callee side:** `LpPityValuator.sol:50-102` verifies `hook.hasTwapWindow(id)` and $|\text{tick} - \text{twapTick}| \le 100$.
- **Property:** A position cannot be moved across accounts to duplicate credits; deposits in manipulated/unwarmed pools receive zero credits.
- **On-chain:** Yes.

---

## 4. Economic Invariants

#### E-1 — Gacha remains negative-EV & Solvency-Constant (Option B)
- **Location:** `GachaEngine.sol:31-107`; `LootVaultLib.sol:32-81`; `LootJarHook.sol:1174-1212`
- **Property:** Total expected cash payout $\mathbb{E}[\text{Payout}] = 0.6245 \times \text{surcharge}$ as a theoretical uncapped upper bound under uniform outcomes, across all valid thresholds $t \in [7990, 9490]$.
- **Derivation:** $M(t) = \frac{17990 - t}{2(9990 - t)}$ cancels out $t$ with the Rare payout, yielding exactly $0.5245 + 0.1000 = 0.6245 \times \text{surcharge}$, leaving a 7.55-percentage-point gap to the vault allocation only if realized USDC clearance equals marked surcharge.
- **On-chain:** Yes (covered by `Module05GachaScenarios`).

#### E-2 — No free tax direction
- **Location:** `SwapTaxLib.sol:48-94`; `LootJarHook.sol:773-802`
- **Property:** Every authorized non-disqualified swap advances `blockVolume` and settles tax from the executed delta, regardless of depth or quote/base direction.
- **Derivation:** `taxNotionalUsdc` does not call `liquidityOk`; `rewardNotional` does.
- **On-chain:** Yes for pools with a valid route; malformed routes are rejected at configuration time (`I-6`).

#### E-3 — Pool and benchmark admission controls
- **Location:** `AGENTS.md` pool and benchmark admission policy; `LootJarHook.sol:297`, `490`; deploy scripts.
- **Property:** Only vetted, deep, externally priced pools are authorized; initialization is owner-gated and seeding is atomic; benchmarks are reviewed and canonical.
- **Derivation:** Initialization is owner-gated in code; deep seeding and benchmark depth remain operational controls.
- **On-chain:** Initialization gate yes; deep-seeding and benchmark-depth controls operational.
