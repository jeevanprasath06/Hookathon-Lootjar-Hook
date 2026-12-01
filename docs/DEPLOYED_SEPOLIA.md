# Sepolia deployment and current flow

The following fresh stack was deployed and independently checked against Sepolia RPC on 2026-11-30 (chain ID 11155111). Deployment and flow receipts are recorded under `contracts/broadcast/`; every receipt in the listed artifacts has status `0x1`. This is a testnet deployment, not evidence of production readiness.

| Contract | Address | Observed connection |
|---|---|---|
| TokenJar | `0x77eCC9Dcdc03b2165ED45065D8C34584ee5a0754` | Fresh jar; WETH was released and PEPE/DOGE surcharges remain |
| LootJarHook | `0x7474184b898c01B2338Eba08Dd08EA8C160e6aC4` | Fresh hook; runtime code is 23,918 bytes |
| SurchargeAccounting | `0xBD34f7319749f28D65419820f280E79d11B8cAC6` | Hook accounting component |
| ExchangeReleaser | `0x07F66243719dc61dA6B78ef757d5e2d12976C65A` | Jar release threshold is 500 USDC |
| LootPositionCustody | `0x69aEe4f6Ea04721197b7A44f9Ac15d997f8aD9dd` | Fresh custody bound to hook, ledger and valuator |
| LpPityLedger | `0x564E2fA86E1A7435321958074B936eD6Eb79402b` | Fresh ledger bound to custody |
| LpPityValuator | `0x2682e2AD45f4AAd73Aa141cE8D7ef5e8469B509E` | Fresh valuator bound to hook and PoolManager |
| JudgeJitProbe | `0x91D43c7053a1C8eEFBD4D3e693f985c44003C246` | Fresh anti-JIT probe |
| DecayMathHelper | `0x41df521E1A0816e1d21058968d0ac935428A04bD` | Fresh helper deployment; hook also owns its internal helper |

The hook owner read on chain is `0x61C2897ceF370fba33D8aA7270861f949D7fA5dc`. Its PoolManager is `0xE03A1074c86CFeDd5C142C4F04F1a1536e203543` and USDC is `0xfa4ACe8BeEEAade73Cf68a1005F5f7a8fF04340C`. Existing WETH (`0x2E031771A9925aE61DC2b32c39887Ed3CDa47d83`), PEPE (`0x95350dbD5768a19BC1EB06dead2b7f65cEa1Aa94`) and DOGE (`0xbE596A0CCE621e13aC744Ea16CB3939679D7F936`) contracts were reused.

The deployed pool IDs exercised by the scripts are:

- WETH/USDC canonical pool: `0x66ed858c32bde88c624e962017031a2c67df141a75effc695140ea3300b931a6`.
- WETH/PEPE Tier-2 pool: `0x8eadd80f36f4cf5830863e7734f5bdfc372960b3e9eb423ea55eb5ce4007ebc4`.
- PEPE/DOGE Tier-3 pool: `0x8c7141bc6ab0313b0101d60add8153bfe2387f51bc5a5d8088244f74b22d5b25`.

Receipt artifacts: `06_DeployStackNoTokens` (11/11), `04_InitializePools` (2/2), `07_OnchainTestMainFlows` (9/9), `08_OnchainTestAdditionalFlows` (13/13), `07b_ClaimRoll` (1/1), and `09_TestPepeDogePool` (14/14), all successful. All nine fresh Solidity deployments are verified on [Sepolia Etherscan](https://sepolia.etherscan.io): TokenJar, LootJarHook, SurchargeAccounting, ExchangeReleaser, LootPositionCustody, LpPityLedger, LpPityValuator, JudgeJitProbe and DecayMathHelper.

> **Source-version boundary (2026-11-29):** The bytecode comparison above was made on 2026-11-27 against the build then available. It does not establish that this immutable stack contains later tracked surcharge accounting, the current release logic, or the quiet-pool oracle change. Check deployed code and getters for the specific address before using those flows.

## Reward and liquidity flow

1. An authorized pool settles the surcharge from the actual executed swap. Reward eligibility is checked separately.
2. A qualifying swap with a valid beneficiary creates a commitment in block N. An address in hookData must match the transaction origin or pool caller; missing or invalid beneficiary information skips rewards without blocking the swap. Relayed and smart-wallet routes may therefore be ineligible.
3. Anyone may call `claimRoll` in N+1 through N+256. The fixed block hash of N determines the roll; reward credit belongs to the committed user. Same-block resolution reverts. Unclaimed commitments expire; validators can influence block hashes.
4. USDC rewards credited to the user are withdrawn using `claimUsdc`. Custody, ledger and valuator provide the separately tracked LP pity path when configured and applicable.

A keeper is optional and is not confirmed running. The executable onchain flows verified release/accounting, donation, Tier-2 and Tier-3 pricing, anti-sybil disqualification, two-direction base-leg metering, commitment creation, and claim-roll handling. The canonical pool's 30-minute TWAP-dependent LP pity accrual was intentionally deferred because the fresh pool had not warmed; the harness now reports that boundary instead of treating it as a failure. The frontend env and contract defaults now target this fresh stack. Historical pool records and legacy mode may point to different hooks; do not treat them as this deployment. See `lootjar_confirmed_project_flow.md` and `PARAMETERS.md` for the full current flow and admission policy.
