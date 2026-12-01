# AUDIT_SCOPE.md — Frozen Audit Scope

> **Historical frozen scope (2026-11-27):** Hashes and descriptions below identify a past audit snapshot; they do not establish coverage of later source changes or a current clean checkout. In particular, the current local releaser uses an immutable posted price and `SurchargeAccounting` is additional scope. See [Module 03](../modules/03_MODULE_TJAR_CONSOLIDATION.md) and [Module 04](../modules/04_MODULE_ACTIVE_CURATION_QUESTS.md) before planning a new review.


**Audit Date**: November 27, 2026  
**Auditor**: Senior Smart Contract Security & DeFi Economic Auditor  
**Repository**: LootJar (`Hook`)  
**Commit Status**: Clean working directory snapshot  

---

## 1. Toolchain & Compiler Configuration

| Parameter | Value |
|---|---|
| **Framework** | Foundry (forge / cast) |
| **Solidity Version** | `0.8.26` |
| **EVM Target** | `cancun` (EIP-1153 transient storage, EIP-4844, EIP-6780) |
| **Yul / IR Pipeline** | `via_ir = true` (Mandatory for contract sizing and compilation) |
| **Optimizer** | `true` |
| **Optimizer Runs** | `1` (Size-optimized release profile for EIP-170 limit compliance) |
| **Hook Address Constraint** | Deployed with prefix flags `0x2AC4` |
| **Core Dependencies** | `@uniswap/v4-core` (`lib/v4-core/`), `@uniswap/v4-periphery` (`lib/v4-periphery/`), `solmate` |

---

## 2. Frozen Scope Inventory & Unique Scope IDs

### Core Contracts & Implementations
| Scope ID | File Path | Type | SHA-256 Hash |
|---|---|---|---|
| `SCOPE-01` | `contracts/src/LootJarHook.sol` | Contract (Main Hook) | `e2106e61cc91e8af048bcb89e189fa0b2e779c2047de79cf4e62fc1326c42a14` |
| `SCOPE-02` | `contracts/src/LootPositionCustody.sol` | Contract (Custody) | `7ed70770321cde6c3a793bff3360cca656cb17ae153bc5c8b07b4d551bd5c334` |
| `SCOPE-03` | `contracts/src/LpPityLedger.sol` | Contract (Accounting) | `c174e64588ec2890552c766802101d2a6635dd45431df28f72efc56b267bf627` |
| `SCOPE-04` | `contracts/src/LpPityValuator.sol` | Contract (Valuator) | `a3335599669512ed145581b3321776a0804f85f5f520e0be119375e7f7a00d48` |
| `SCOPE-05` | `contracts/src/access/multisig.sol` | Contract (Governance) | `698b36441ccc0e929b52b215fab591753e472399a1d48826c9d4fe8f38f0ba79` |
| `SCOPE-06` | `contracts/src/tjar/TokenJar.sol` | Contract (Vault) | `54cb297cb35bab5e30a8c94e03e91de80a2ba58fd2af289fd3e4dd4c5697e949` |
| `SCOPE-07` | `contracts/src/tjar/ExchangeReleaser.sol` | Contract (Auction) | `066e6fb54551ef34886a17c20847d09bfdee453f8aaa5a6dc7a4401a97ca57fe` |
| `SCOPE-16` | `contracts/src/DecayMathHelper.sol` | Contract (Helper) | `2dfa807c0df31c8c00c900130d1f4cba04ccfcda76c79af256c97a6a052f4bfc` |

### Core Libraries
| Scope ID | File Path | Type | SHA-256 Hash |
|---|---|---|---|
| `SCOPE-08` | `contracts/src/libraries/AntiJITLib.sol` | Library | `60004aa3e45c60beb04cd3c86951482c66f32e339ed79a652efc82ddd6532504` |
| `SCOPE-09` | `contracts/src/libraries/DecayMath.sol` | Library | `88438ef98c1885d78c2efc3171cd712a532d7bfda62eb1c2c8e6275f9d880a00` |
| `SCOPE-10` | `contracts/src/libraries/GachaEngine.sol` | Library | `0b0f069d7e89ec693ddd29ce253e2666a7ab1c4fa76be26c719f3069bd1507e4` |
| `SCOPE-11` | `contracts/src/libraries/LootVaultLib.sol` | Library | `9efa93bb006b3a6f817c36913613abba60065386c426c34e8c24b78b6617c382` |
| `SCOPE-12` | `contracts/src/libraries/LpPityMath.sol` | Library | `bf79ca58c779e17c7f62339b1c4f3bddec6822e74b8260a75d959f4adb13d9f6` |
| `SCOPE-13` | `contracts/src/libraries/PricingLib.sol` | Library | `82039ccdeef4eacdef50a20a0680505c557e8e08d59e9cf2af804871fe4dcd7b` |
| `SCOPE-14` | `contracts/src/libraries/SwapTaxLib.sol` | Library | `86595def1c32b9799bb407009f187b6d6f26011ff18bef4bb7e56746212c81e2` |
| `SCOPE-15` | `contracts/src/libraries/TwapOracle.sol` | Library | `9c4b330d2b3e483522edbc9a0e9eae3793b0cb1ad73a1fff46b484db420f0333` |

### Interfaces & Mocks
| Scope ID | File Path | Type | SHA-256 Hash |
|---|---|---|---|
| `SCOPE-17` | `contracts/src/interfaces/ILootJarHook.sol` | Interface | `51fd455de61ac3b28d8d545427dfd02e59d59bd4bbc5689ee821a894fd6e416d` |
| `SCOPE-18` | `contracts/src/interfaces/ITokenJar.sol` | Interface | `a83305a3804daba3639f50b9312d6dc263a2540f5ff4e300ee69c083db746db2` |
| `SCOPE-19` | `contracts/src/interfaces/IExchangeReleaser.sol` | Interface | `7c1757443f167d984a2c5231dee3f3df7fa7051f7ef349d14088d42a26ffde5c` |
| `SCOPE-20` | `contracts/src/mocks/MockERC20.sol` | Mock Token | `f2d2f8464bd663a697f5eb7d8c40d9fe01b49d6d96e1f83332dcaf1369e5489e` |

### Deployment & Configuration Scripts
| Scope ID | File Path | Type | SHA-256 Hash |
|---|---|---|---|
| `SCOPE-21` | `contracts/script/00_DeployMocks.s.sol` | Script | `833732d47981ee29ced34fca9e5580e02c7b6268938a559ec1d61ecd34d7864c` |
| `SCOPE-22` | `contracts/script/01_DeployTJAR.s.sol` | Script | `9e42c775d57ebdeaa5d1eeaf704a89f487727ae1121726370c5c0e869371095c` |
| `SCOPE-23` | `contracts/script/02_DeployHook.s.sol` | Script | `74da13db8673bebceef9ada0c8ad52b527ad83132bb5c94cff05e07afe48eb49` |
| `SCOPE-24` | `contracts/script/03_DeployReleaser.s.sol` | Script | `cbac63559fc0e85ae3f62649a099ec8a54ac1bf9a8149b66102e2e4a24bbb641` |
| `SCOPE-25` | `contracts/script/04_InitializePools.s.sol` | Script | `939ba9bf5605653ceb0c4e354a19ac3472110a3efbdd5e93538171d89ea1a1ac` |
| `SCOPE-26` | `contracts/script/05_DeployPityCustody.s.sol` | Script | `a6dbaef3c920f4c80f26d5651acf1f4971fd7219f35f4e3780bd8ea85f17fbf6` |
| `SCOPE-27` | `contracts/script/BaseScript.sol` | Script Base | `6534cbd15f4710ff5887ba718e76ffeb1c997a231f223a8603006047a102e57e` |
| `SCOPE-28` | `contracts/script/DeployAll.s.sol` | Script Orchestrator | `ad9d31f2eff9a78f29f656e9f091ecb2d854a46f56e6fc40cdee2cec551822ac` |
| `SCOPE-29` | `contracts/script/ScriptPricing.sol` | Script Helper | `ae33281e4be9870e0aa8acceffb78f15b1682bb4b3b119c8ca2a840292339317` |

---

## 3. Structural & Architectural Classifications

- **Proxies / Upgradeability**: No upgradeable proxies. All contracts are immutable once deployed. `LootJarHook` code sits at deterministic vanity hook address `0x2AC4`.
- **Inheritance & Hooks**:
  - `LootJarHook` inherits `ILootJarHook`, `IHooks`.
  - `LootPositionCustody` holds Uniswap v4 `PositionManager` ERC-721 positions on behalf of users.
  - `TokenJar` is an ownable ERC20 accumulator with a latching releaser mechanism.
  - `ExchangeReleaser` conducts continuous Dutch auctions to convert accumulated tokens to USDC.
  - `SimpleMultisig` provides m-of-n multisig governance for privileged administrative calls.
- **Scope Boundary**: External Uniswap v4 contracts (`PoolManager`, `PositionManager`, `Permit2`) are treated as external trust boundaries and validated according to Uniswap v4 core specifications.
