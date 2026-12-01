# LootJar current Base Sepolia deployment

The current LootJar testnet stack was deployed to Base Sepolia (chain ID `84532`) on 2026-12-01. All ten protocol contracts have published source on BaseScan through the Etherscan V2 API. The existing mock tokens and canonical Uniswap v4 dependencies were reused.

## Protocol contracts

| Contract | Address |
|---|---|
| TokenJar | [`0x3faf6eE6305531bc9d598296f2592Dc7244c8275`](https://sepolia.basescan.org/address/0x3faf6ee6305531bc9d598296f2592dc7244c8275#code) |
| LootJarHook | [`0xc66ec1eb32cFff116C5CE1805ed870f66D89aAC4`](https://sepolia.basescan.org/address/0xc66ec1eb32cfff116c5ce1805ed870f66d89aac4#code) |
| Hook DecayMathHelper | [`0x776649009fC246DF9b6a7cC390227C894AA762Bd`](https://sepolia.basescan.org/address/0x776649009fc246df9b6a7cc390227c894aa762bd#code) |
| SurchargeAccounting | [`0xdDe051e4d1cc3e9010d7715502BF890927950562`](https://sepolia.basescan.org/address/0xdde051e4d1cc3e9010d7715502bf890927950562#code) |
| ExchangeReleaser | [`0xE80C7238deFd2CAb674BA82ed399511d3088D901`](https://sepolia.basescan.org/address/0xe80c7238defd2cab674ba82ed399511d3088d901#code) |
| LootPositionCustody | [`0x4c3A0412E07B8440dA35A9E3970287434E513aAd`](https://sepolia.basescan.org/address/0x4c3a0412e07b8440da35a9e3970287434e513aad#code) |
| LpPityLedger | [`0x2AD6BF61A46517A94DA71B01F0b4042cF5cBeE76`](https://sepolia.basescan.org/address/0x2ad6bf61a46517a94da71b01f0b4042cf5cbee76#code) |
| LpPityValuator | [`0x9d5Ba771AB3256f14B43f5537d3c3516C545B26d`](https://sepolia.basescan.org/address/0x9d5ba771ab3256f14b43f5537d3c3516c545b26d#code) |
| JudgeJitProbe | [`0x4173b88129015177773FEDbbd306d5cC5423054d`](https://sepolia.basescan.org/address/0x4173b88129015177773fedbbd306d5cc5423054d#code) |
| Standalone DecayMathHelper | [`0xf30f856a7592F0fbE7a3cac0A29dF651D0447164`](https://sepolia.basescan.org/address/0xf30f856a7592f0fbe7a3cac0a29df651d0447164#code) |

## Demo pools

These pools use freely mintable mock tokens and test prices. They are testnet demonstrations, not production admission evidence. The user explicitly approved their initialization. Authorization, initialization, LP pity configuration, and initial custody seeding were performed atomically in transaction [`0xa8583d322d308e476619f2f3d606efa2010316f1925604437f8d94d4a3945f6a`](https://sepolia.basescan.org/tx/0xa8583d322d308e476619f2f3d606efa2010316f1925604437f8d94d4a3945f6a).

| Pool | Pool ID | Initial active liquidity |
|---|---|---:|
| WETH/USDC | `0x1b4ed6213ffd55cc51c306960d8a95abf9d7ddb3ca309c78a8fca06fdfc3fed9` | `51961472265542090` |
| USDC/PEPE | `0xdc1565ebfcd42e0b3719edf995feb3fac313a62a721de078bfd0487928d0b61e` | `3162274497890719162` |
| USDC/DOGE | `0xad6b9135b81a34bce307523db86eba40935e44c17a69eaa787bffb25544139cb` | `316227449789071916` |

## Onchain validation

The 2026-12-01 validation executed six real swaps covering both directions of all three pools. Five qualifying swaps created commitments and all five were resolved in later blocks. A custody position was opened and closed after the one-block lock. The same-block JudgeJitProbe returned the exact `AntiJIT_HardRevertSameBlock()` selector. An ExchangeReleaser sale advanced the 70/30 accounting totals.

- WETH/USDC swaps: `0xa4801630d58763b45c36902a9738b2117cd9927445c9f498606b9f685b043694`, `0x1f2045fe466ac3b5082239364d7f25bad6f9bb7a48619caa88744a95830da559`
- USDC/PEPE swaps: `0x6c9eed62b05d52b2c5b19c9b43714412144fc838dcff4eb9230c8be3925fd72e`, `0xc5d4fd087ce8aa21b630ec8237031825ff1f88f50fb49459b6b580906cd4d3de`
- USDC/DOGE swaps: `0x993bf5ccb4a3aeefedfd6065f32425e595bd5b74799e0d8c9bda53bf15eb2aef`, `0x6ac3751b962dd5609ecc0b63419843f4c641edc54075fe2a5ef45e1089ecdad8`
- Custody open/close: `0x1106f9d3ba4aba08ae4ca90598e32ec57f3b2f23fd1cfc1eb27e03602b770495`, `0xa0d0b689728c893ecd23ff509eb90c2bff1919452dde94224d4669a7d33a21a0`
- TokenJar release: `0xe92ddaf0d0710af335de8ec50ea63cbdb7dc098279a8c0feaa5d2e10ed061948`

The release accounted for `501.783650` USDC: `351.248555` to the loot vault and `150.535095` to the curated LP reserve.

## Dependencies and legacy access

The deployment reuses PoolManager `0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408`, PositionManager `0x4b2c77d209d3405f41a037ec6c77f7f5b8e2ca80`, Permit2 `0x000000000022D473030F116dDEE9F6B43aC78BA3`, StateView `0x571291b572ed32ce6751a2cb2486ebee8defb9b4`, Quoter `0x5e6B8B8AFA7e5CEF6C09dd2A67aBA9FB12C75623`, and Universal Router `0x8702463e73f74d0b6765aBceb314Ef07aCb92650`.

The frontend’s `OLD` Base profile keeps the 2026-11-30 hook and custody reachable so users can close positions that belong to the previous pool IDs. New swaps and deposits use the normal `BASE` profile.

Machine-readable records are in [`deployments/base-sepolia-stack-2026-12-01.json`](../deployments/base-sepolia-stack-2026-12-01.json) and [`deployments/base-sepolia-pools-2026-12-01.json`](../deployments/base-sepolia-pools-2026-12-01.json).
