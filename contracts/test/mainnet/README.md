# Mainnet Fork Suite

The fork suite runs the same LootJar scenarios against:

- canonical USDC `0xA0b86991c6218b36c1d19d4a2e9Eb0cE3606eB48`
- canonical WETH `0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2`
- the live Uniswap v4 `PoolManager` `0x000000000004444c5dc75cB358380D2e3dE08A90`

No deployment, signing, broadcast, or live transaction is performed.

## One command

```bash
cd contracts
MAINNET_RPC_URL=<archive-rpc> ./scripts/mainnet-fork-test.sh
```

The script starts a local Anvil fork, points Foundry at it, runs all tests, and stops Anvil.
By default it pins 16 blocks behind the RPC head; set `MAINNET_FORK_BLOCK` for a fixed block.
A local Anvil fork is strongly recommended: it caches upstream state and avoids public-RPC
rate limits during the 1,200+ scenario cases.

Filter a subset with `MATCH_PATH`:

```bash
MAINNET_RPC_URL=<archive-rpc> MATCH_PATH="test/mainnet/*" ./scripts/mainnet-fork-test.sh
MAINNET_RPC_URL=<archive-rpc> MATCH_PATH="test/exploits/*" ./scripts/mainnet-fork-test.sh
```

## Direct Foundry command

If you already have a local fork node running:

```bash
LOOTJAR_FORK=1 \
MAINNET_RPC_URL=http://127.0.0.1:8546 \
MAINNET_FORK_BLOCK=26471480 \
forge test
```

`LOOTJAR_FORK=1` makes `LootJarTestBase` use the canonical tokens and the live PoolManager.
Without it, the test suite uses the deterministic local mocks.

## What runs

- Every engine, module, rare-path, scenario, and exploit suite.
- Every local attack case, now against real USDC/WETH and the real v4 singleton.
- `MainnetForkSmoke.t.sol` additionally uses a realistic USDC/WETH tick (`196020`) and a
  realistic dynamic-fee pool, covering swap surcharge, vault split/donation, anti-JIT,
  gacha commit/claim, TWAP, and access control.
- `MainnetForkMultiHop.t.sol` executes an atomic PEPE→WETH→USDC two-hop swap through two
  hooked pools, checks both surcharges and both commitments, and proves a reverting second
  hop rolls the first hop back.
- `MainnetForkRealTokens.t.sol` uses the canonical mainnet PEPE and DOGE ERC-20 contracts:
  PEPE→WETH→USDC, DOGE→WETH→USDC, and a real PEPE/DOGE pool priced as Tier 3 through
  PEPE/WETH and WETH/USDC.

The full scenario suite keeps the base pool at the 1:1 tick so the deterministic module
matrices stay comparable with the offline suite. The smoke and multi-hop suites cover
realistic pricing.

## Pinning

Pinning is required: public load-balanced RPCs can disagree about `latest`, and archive
state for an old block may be rejected. Override `MAINNET_FORK_BLOCK` when the default
block is no longer served by your RPC.
