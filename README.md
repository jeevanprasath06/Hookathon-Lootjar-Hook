# LootJar

### A Uniswap v4 hook for swap protection, curated liquidity, and onchain rewards

LootJar joins six mechanisms to one pool lifecycle: a volume-sensitive surcharge, a liquidity lock, a multi-token fee jar, curator quests, delayed reward rolls, and liquidity-gated pricing. The hook measures what actually executes, collects eligible surcharges into TokenJar, and uses USDC from token releases to fund a reward vault and a curated LP reserve.

Its design connects those mechanisms into one cycle: early block flow contributes to a shared jar, the jar's USDC funds user rewards and the LP reserve, and curator signals encourage swaps that move the pool toward a target. LPs retain the ordinary pool fee, qualifying swappers can earn delayed rewards, and mixed surcharge assets can be cleared by any searcher. The surcharge and reward paths use separate eligibility checks, so a failed reward gate does not turn an otherwise taxable swap into a free one.

> **Deployment scope:** The addresses below are testnet contracts. Base Sepolia is the current Base stack. The Ethereum Sepolia stack predates some later source changes. Read each deployment record and verified bytecode before applying current-source behavior to an immutable deployment.

## System map

| Module | Purpose | Main components |
|:--|:--|:--|
| **00 · Foundation** | Owner-reviewed pool admission, callback permissions, and accounting boundaries | LootJarHook, PoolManager |
| **01 · Swap shield** | Decaying surcharge on executed swap volume | LootJarHook, DecayMathHelper |
| **02 · LP shield** | Configured block lock against just-in-time exits | LootJarHook, LootPositionCustody |
| **03 · Token jar** | Multi-token collection, USDC release, 70/30 split, and tracked LP allocation | TokenJar, ExchangeReleaser, SurchargeAccounting |
| **04 · Quests** | Curator target tick and directional reward bonus | LootJarHook, TWAP oracle |
| **05 · Rewards** | Commit-and-claim rolls, streaks, swap pity, and LP pity | LootJarHook, LpPityLedger, LpPityValuator |
| **06 · Pricing** | USD valuation and liquidity gates before rewarding a swap | LootJarHook, pricing libraries |

~~~mermaid
flowchart LR
    A[Swap] --> H[LootJarHook callbacks]
    H --> T[Executed-volume surcharge]
    T --> J[TokenJar]
    J --> R[ExchangeReleaser]
    R --> V[70% LootVault]
    R --> L[30% curated LP reserve]
    L --> D[Owner donation to in-range LPs]
    H --> E[Eligible roll commitment]
    E --> C[Later-block resolution and USDC claim]
~~~

## Module guide

### 00 · Foundation: pool admission and shared state

The Uniswap v4 PoolManager invokes LootJarHook at its enabled callback points. The hook address carries the required **0x2AC4 permission suffix**. The owner reviews each proposed pool's external asset value, external price source, and depth before authorizing it. Initialization must be owner-controlled and combined with seeding so an authorized empty pool cannot be taken over. A numerical depth floor is only a backstop to that admission review.

The hook holds persistent per-pool state for volume, curator, price route, and liquidity lock; user state stores commitments, streaks, and rewards. EIP-1153 transient storage passes swap information between callbacks within one transaction. Surcharge collection and reward eligibility are distinct: an authorized but shallow pool can still be charged while earning no roll. Read [Module 00](modules/00_MASTER_ISSUES_AND_SOLUTIONS.md) and the [confirmed execution flow](docs/lootjar_confirmed_project_flow.md).

The enabled callbacks each have a small role in that lifecycle:

| Callback | Role |
|:--|:--|
| `beforeInitialize` | Allows owner-controlled initialization of an authorized pool and seeds its TWAP. |
| `beforeAddLiquidity` | Records the position's latest add or top-up block. |
| `beforeRemoveLiquidity` | Enforces the pool's position lock before a withdrawal. |
| `beforeSwap` | Resets the new block's volume counter, snapshots the pre-swap price and reward flags, and sets the base LP fee. |
| `afterSwap` | Uses the executed delta to advance volume, settle the decaying surcharge to TokenJar, update TWAP, and commit an eligible reward. |

### 01 · Top-of-block volume decay: the swap shield

Each block starts with a high surcharge point. As executed pool volume accumulates, the curve decays. **beforeSwap** prepares the curve segment from existing block volume; **afterSwap** settles the charge using the actual executed token delta. The continuous integral covers the entire volume interval, limiting a trader's ability to lower the total surcharge by splitting one trade into several smaller trades.

The hook takes the settled token through PoolManager and deposits it in TokenJar without a nested pool unlock. The surcharge token depends on the pool and swap direction. Ordinary Uniswap LP fees continue through v4 pool accounting and are separate from this surcharge. Depth or beneficiary failures can stop rewards without exempting a swap from the surcharge. See [Module 01](modules/01_MODULE_TOP_OF_BLOCK_DECAY.md).

### 02 · Anti-JIT defense: the LP shield

A just-in-time LP can add liquidity immediately before a trade and remove it soon after. LootJar records the latest addition block for a position and rejects removal until that pool's explicit lock has elapsed. Increasing an existing position resets its lock. Admission uses **1 block for volatile pairs** and **100 blocks for correlated stable pairs**, with a configurable range of **1–1,000 blocks**. A stable pair must not be assigned the volatile one-block setting.

LootPositionCustody separately manages the supported LP pity position path. Its tracking of eligible liquidity does not replace the hook's removal guard. JudgeJitProbe demonstrates the same-block revert on testnets. See [Module 02](modules/02_MODULE_ANTI_JIT_DEFENSE.md).

The position lock shares a clear conceptual starting point with [AntiSnipingHook](https://github.com/jerzy-kraszewski/anti-sniping-hook/blob/master/src/AntiSnipingHook.sol): both record when liquidity enters and block removal until a lock expires. AntiSnipingHook also tracks and redistributes fees earned in a position's first block, uses a global lock duration, and requires full withdrawal. LootJar instead configures the lock per admitted pool, refreshes it on top-ups, allows partial withdrawals after maturity, and leaves first-block LP fees in ordinary pool accounting. Its anti-JIT guard works alongside the executed-volume surcharge, shared jar, and reward system rather than redistributing a new position's first-block fees.

### 03 · TokenJar: currency conversion and LP funding

Collected surcharges may be WETH, PEPE, DOGE, or another pool currency. TokenJar holds them. A buyer calls ExchangeReleaser with selected assets and pays its configured USDC release price; the canonical test configuration is **500 USDC**, but the price is a deployment setting that must be checked. Payment, token delivery, synchronization, and accounting are atomic.

A shout-out to [Uniswap TJAR](https://developers.uniswap.org/docs/protocols/tjar/overview), whose Token Jar and posted-price releaser primitive inspired this conversion rail. LootJar uses a local `TokenJar` and `ExchangeReleaser` and adds hook-specific contribution accounting and the USDC allocation described below.

The hook splits synchronized USDC **70% into LootVault** and **30% into the curated LP reserve**. For supported USDC-paired pools, SurchargeAccounting records surcharge amounts by **pool, token, and token generation**. A release seals the relevant generations and reserves its newly funded LP share for those records. The owner then chooses an amount for each eligible pool and calls **donateTrackedLpReserve**. The call consumes that pool's released records and sale budget atomically with the donation; in-range LPs receive the donated USDC through v4 accounting. Token quantities alone do not imply an exchange rate or automatic pool allocation. Other authorized pools can still pay surcharges without entering this USDC-paired contribution ledger. See [Module 03](modules/03_MODULE_TJAR_CONSOLIDATION.md) and [accounting getters](contracts/README.md#reviewing-tracked-lp-contributions).

### 04 · Active curation: directional quests

The owner assigns a curator and initial target tick when authorizing a pool. That curator can change the target within the contract's tick limits, **500-tick maximum move**, and **30-minute cooldown**. The hook maintains cumulative tick observations. A quest bonus requires a full **30-minute** observation window and a qualifying swap pointing from the average tick toward the target.

The bonus doubles the swap-derived pity increment on a Common roll and lowers the Epic threshold within its cap. It rewards direction; it does not move LP ranges or guarantee a completed rebalance. Quiet-pool extrapolation and interpolation across sparse checkpoints are approximations, so benchmark and pool quality remain operational controls. See [Module 04](modules/04_MODULE_ACTIVE_CURATION_QUESTS.md).

### 05 · Gacha, pity, streak, and liquidity credit

An authenticated qualifying swap creates a commitment in block **N**. Anyone may resolve it in **N+1 through N+256**, using the fixed hash of the commitment block. The committed user receives the reward. Same-block claims revert; unclaimed commitments expire. A swap with an unverifiable beneficiary can execute and pay its surcharge without creating a roll, including some relayed or smart-wallet paths.

Roll tiers are **Common, Rare, Epic, and Legendary**. Common can add swap pity; Rare is a rebate; Epic and Legendary can credit USDC subject to the payout rules and available vault. Consecutive UTC-day activity grows the authenticated user's streak. Pity raises Epic odds within a bounded shift that preserves a Rare band. Eligible in-range liquidity held through LootPositionCustody earns separate LP-backed points through LpPityLedger and LpPityValuator. Swap and LP points share a **20-point cap**; LP credit persists through swap-pity and streak resets and is reduced proportionally on removal. Users withdraw credited USDC with **claimUsdc**. See [Module 05](modules/05_MODULE_GACHA_PITY_STREAK.md) and [parameters](docs/PARAMETERS.md).

### 06 · Liquidity-gated pricing: reward valuation

A roll needs a credible USDC notional. Tier 1 uses a direct USDC pool. Tier 2 and Tier 3 use owner-admitted benchmark routes, including the canonical WETH/USDC anchor where required. The hook measures the **executed** base-token leg in either direction, then checks active pool depth, benchmark liquidity, and price impact. Failure zeros reward or cash eligibility while taxable authorized swaps continue to settle their surcharge.

Before admitting a benchmark, the owner reviews composition, USD-normalized depth across a price band, and the impact of a plausible manipulation size. A raw liquidity floor alone cannot establish a reliable price. This narrows thin-pool wash-trading incentives, subject to continuing benchmark quality. See [Module 06](modules/06_MODULE_LIQUIDITY_GATED_PRICING.md).

## Verified testnet contract addresses

These tables show protocol deployments, excluding mock tokens and shared Uniswap infrastructure. The links open verified source pages.

### Base Sepolia · current stack · chain ID 84532


| Contract | Address |
|:--|:--|
| TokenJar | [0x3faf6eE6305531bc9d598296f2592Dc7244c8275](https://sepolia.basescan.org/address/0x3faf6ee6305531bc9d598296f2592dc7244c8275#code) |
| LootJarHook | [0xc66ec1eb32cFff116C5CE1805ed870f66D89aAC4](https://sepolia.basescan.org/address/0xc66ec1eb32cfff116c5ce1805ed870f66d89aac4#code) |
| Hook DecayMathHelper | [0x776649009fC246DF9b6a7cC390227C894AA762Bd](https://sepolia.basescan.org/address/0x776649009fc246df9b6a7cc390227c894aa762bd#code) |
| SurchargeAccounting | [0xdDe051e4d1cc3e9010d7715502BF890927950562](https://sepolia.basescan.org/address/0xdde051e4d1cc3e9010d7715502bf890927950562#code) |
| ExchangeReleaser | [0xE80C7238deFd2CAb674BA82ed399511d3088D901](https://sepolia.basescan.org/address/0xe80c7238defd2cab674ba82ed399511d3088d901#code) |
| LootPositionCustody | [0x4c3A0412E07B8440dA35A9E3970287434E513aAd](https://sepolia.basescan.org/address/0x4c3a0412e07b8440da35a9e3970287434e513aad#code) |
| LpPityLedger | [0x2AD6BF61A46517A94DA71B01F0b4042cF5cBeE76](https://sepolia.basescan.org/address/0x2ad6bf61a46517a94da71b01f0b4042cf5cbee76#code) |
| LpPityValuator | [0x9d5Ba771AB3256f14B43f5537d3c3516C545B26d](https://sepolia.basescan.org/address/0x9d5ba771ab3256f14b43f5537d3c3516c545b26d#code) |
| JudgeJitProbe | [0x4173b88129015177773FEDbbd306d5cC5423054d](https://sepolia.basescan.org/address/0x4173b88129015177773fedbbd306d5cc5423054d#code) |
| Standalone DecayMathHelper | [0xf30f856a7592F0fbE7a3cac0A29dF651D0447164](https://sepolia.basescan.org/address/0xf30f856a7592f0fbe7a3cac0a29df651d0447164#code) |


### Ethereum Sepolia · chain ID 11155111


| Contract | Address |
|:--|:--|
| TokenJar | [0x77eCC9Dcdc03b2165ED45065D8C34584ee5a0754](https://sepolia.etherscan.io/address/0x77eCC9Dcdc03b2165ED45065D8C34584ee5a0754#code) |
| LootJarHook | [0x7474184b898c01B2338Eba08Dd08EA8C160e6aC4](https://sepolia.etherscan.io/address/0x7474184b898c01B2338Eba08Dd08EA8C160e6aC4#code) |
| SurchargeAccounting | [0xBD34f7319749f28D65419820f280E79d11B8cAC6](https://sepolia.etherscan.io/address/0xBD34f7319749f28D65419820f280E79d11B8cAC6#code) |
| ExchangeReleaser | [0x07F66243719dc61dA6B78ef757d5e2d12976C65A](https://sepolia.etherscan.io/address/0x07F66243719dc61dA6B78ef757d5e2d12976C65A#code) |
| LootPositionCustody | [0x69aEe4f6Ea04721197b7A44f9Ac15d997f8aD9dd](https://sepolia.etherscan.io/address/0x69aEe4f6Ea04721197b7A44f9Ac15d997f8aD9dd#code) |
| LpPityLedger | [0x564E2fA86E1A7435321958074B936eD6Eb79402b](https://sepolia.etherscan.io/address/0x564E2fA86E1A7435321958074B936eD6Eb79402b#code) |
| LpPityValuator | [0x2682e2AD45f4AAd73Aa141cE8D7ef5e8469B509E](https://sepolia.etherscan.io/address/0x2682e2AD45f4AAd73Aa141cE8D7ef5e8469B509E#code) |
| JudgeJitProbe | [0x91D43c7053a1C8eEFBD4D3e693f985c44003C246](https://sepolia.etherscan.io/address/0x91D43c7053a1C8eEFBD4D3e693f985c44003C246#code) |
| DecayMathHelper | [0x41df521E1A0816e1d21058968d0ac935428A04bD](https://sepolia.etherscan.io/address/0x41df521E1A0816e1d21058968d0ac935428A04bD#code) |


## Test and analysis evidence

| Tool | Recorded scope and result | Run or inspect |
|:--|:--|:--|
| **Foundry** | **259 passed · 0 failed · 3 skipped** in the local suite on **2026-12-02**. The skipped suites require a mainnet fork RPC. | cd contracts && forge test --summary |
| **Echidna** | Historical current-code campaign: **11/11 properties passing** over **20,058 calls**. Separate Fizz/Echidna campaign: **15/15 properties passing** over **5,040 calls**. These were not rerun for this README. | [Campaign report](contracts/security-reports/ECHIDNA_REPORT.md) · [runner](contracts/scripts/echidna-test.sh) |
| **Mythril** | Recorded symbolic run attempted **11 targets**: **9** reported no issues and **2** reported findings (**six raw findings** total). These require triage, not a pass/fail test score. | [Recorded output](contracts/security-reports/MYTHRIL_CURRENT.log) · [runner](contracts/scripts/mythril-analyze.sh) |
| **Slither** | Archived log: **42 contracts** examined with **102 detectors**, **105 raw results**, and a foundry.toml parse warning. This is not a clean current run or a validated finding count. | [Archived log](out/lootjar/static/slither.log) · [runner](contracts/scripts/slither-analyze.sh) |
| **Onchain** | Current Base: six swaps and five later-resolved commitments, plus custody, anti-JIT and release checks. Sepolia: 50 successful recorded receipts across scripts. | [Base evidence](docs/BASE_SEPOLIA_CURRENT.md) · [Sepolia evidence](docs/DEPLOYED_SEPOLIA.md) |

Echidna searches stateful action sequences, Mythril symbolically explores selected contracts, and Slither performs static detection. Their counts cannot be added to the Foundry test total

## Build and repository guide

~~~bash
cd contracts
forge build
forge test --summary

# Optional local analyzer runs; install the tools first.
./scripts/echidna-test.sh
./scripts/mythril-analyze.sh
./scripts/slither-analyze.sh
~~~

The Foundry project targets Solidity **0.8.26** and the **Cancun EVM**. The [contract README](contracts/README.md) covers dependencies, deployment order, and public LP contribution getters. [contracts/script/](contracts/script/) holds Foundry deployment and onchain flow scripts; [contracts/scripts/](contracts/scripts/) holds campaign wrappers. The [module index](modules/README.md) maps all seven module documents and their threat matrices.

For authoritative numbers and the full lifecycle, read [PARAMETERS.md](docs/PARAMETERS.md), [LOOTJAR_SPEC.md](docs/LOOTJAR_SPEC.md), and the [confirmed project flow](docs/lootjar_confirmed_project_flow.md). Historical briefs are under [archived/](archived/).
