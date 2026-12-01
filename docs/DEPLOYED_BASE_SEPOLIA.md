# LootJar legacy Base Sepolia deployment

This file records the 2026-11-30 stack retained for legacy position access. The current verified deployment is documented in [BASE_SEPOLIA_CURRENT.md](BASE_SEPOLIA_CURRENT.md).

The complete LootJar testnet stack was deployed to Base Sepolia (chain ID `84532`) on 2026-11-30. All fourteen deployed contracts are source verified on BaseScan through the Etherscan v2 API. No pool was authorized or initialized during deployment; pool admission remains a separate owner-reviewed operation.

## Tokens

| Contract | Address |
|---|---|
| Mock USDC | [`0x481a56821788F25ADD24Ed73cB6172dC259Da98d`](https://sepolia.basescan.org/address/0x481a56821788F25ADD24Ed73cB6172dC259Da98d#code) |
| Mock WETH | [`0x16A278975F19E846B8E7ED3dEB8d3Fe07e212090`](https://sepolia.basescan.org/address/0x16A278975F19E846B8E7ED3dEB8d3Fe07e212090#code) |
| Mock PEPE | [`0x0b3586a7d2e5e8c4df650cCa58a88717D58Cb1a9`](https://sepolia.basescan.org/address/0x0b3586a7d2e5e8c4df650cCa58a88717D58Cb1a9#code) |
| Mock DOGE | [`0x78500B7fCfbA48D09d51dB0060f3AFC8F14b2e10`](https://sepolia.basescan.org/address/0x78500B7fCfbA48D09d51dB0060f3AFC8F14b2e10#code) |

## Protocol contracts

| Contract | Address |
|---|---|
| TokenJar | [`0x4eeAec34417B6B83AA6781F905137355FA75B4a1`](https://sepolia.basescan.org/address/0x4eeAec34417B6B83AA6781F905137355FA75B4a1#code) |
| LootJarHook | [`0x7463adE02d5f4a534191b9101054e783ed7f6AC4`](https://sepolia.basescan.org/address/0x7463adE02d5f4a534191b9101054e783ed7f6AC4#code) |
| Hook DecayMathHelper | [`0xC3be57dAee2998343514A287580F03a223deeee0`](https://sepolia.basescan.org/address/0xC3be57dAee2998343514A287580F03a223deeee0#code) |
| SurchargeAccounting | [`0x949b0A2c81edB34695C2515Dd9F8c4Dad2f990A4`](https://sepolia.basescan.org/address/0x949b0A2c81edB34695C2515Dd9F8c4Dad2f990A4#code) |
| ExchangeReleaser | [`0xA74e63208cc7037BFDc1fbc3023465b35706A31c`](https://sepolia.basescan.org/address/0xA74e63208cc7037BFDc1fbc3023465b35706A31c#code) |
| LootPositionCustody | [`0x63B8813609b0e236a159436d10bbE385E95D2AA6`](https://sepolia.basescan.org/address/0x63B8813609b0e236a159436d10bbE385E95D2AA6#code) |
| LpPityLedger | [`0x9297a5DbbEde12f61cd20a89bca7ADf26930D064`](https://sepolia.basescan.org/address/0x9297a5DbbEde12f61cd20a89bca7ADf26930D064#code) |
| LpPityValuator | [`0xB108457228E864B713Fb6d1E394437eFaEe73C0C`](https://sepolia.basescan.org/address/0xB108457228E864B713Fb6d1E394437eFaEe73C0C#code) |
| JudgeJitProbe | [`0xDbfd6c28B319c9b9d4E9cb75368457cfE8d93F2E`](https://sepolia.basescan.org/address/0xDbfd6c28B319c9b9d4E9cb75368457cfE8d93F2E#code) |
| Standalone DecayMathHelper | [`0x06f0ee3730975Ac230A561f6a1e5c21555E0eB2A`](https://sepolia.basescan.org/address/0x06f0ee3730975Ac230A561f6a1e5c21555E0eB2A#code) |

## Canonical dependencies

| Contract | Address |
|---|---|
| Uniswap v4 PoolManager | `0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408` |
| Uniswap v4 PositionManager | `0x4b2c77d209d3405f41a037ec6c77f7f5b8e2ca80` |
| Permit2 | `0x000000000022D473030F116dDEE9F6B43aC78BA3` |
| StateView | `0x571291b572ed32ce6751a2cb2486ebee8defb9b4` |
| Quoter | `0x5e6B8B8AFA7e5CEF6C09dd2A67aBA9FB12C75623` |
| Universal Router | `0x492e6456d9528771018deb9e87ef7750ef184104` |

## Validated wiring

- Hook owner and TokenJar owner: `0x61C2897ceF370fba33D8aA7270861f949D7fA5dc`.
- Hook address has the required `0x2AC4` callback flag suffix and a 23,918-byte runtime.
- Hook points to the canonical PoolManager, Mock USDC, TokenJar, SurchargeAccounting, and custody contracts above.
- TokenJar permanently locks the ExchangeReleaser, which points back to the same jar, hook, USDC, and accounting contract.
- Custody is configured with the listed ledger and valuator and validates the canonical PositionManager and Permit2 in its constructor.
- Default minimum qualifying swap is 10 USDC raw (`10_000_000`), and the TokenJar release threshold is 500 USDC raw (`500_000_000`).

The machine-readable record is [`deployments/base-sepolia-stack-2026-11-30.json`](../deployments/base-sepolia-stack-2026-11-30.json).
