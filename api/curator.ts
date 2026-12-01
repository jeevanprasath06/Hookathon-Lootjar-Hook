import { ethers } from 'ethers';

// Contract Addresses & Fallback RPC
const DEFAULT_RPC = 'https://ethereum-sepolia-rpc.publicnode.com';
const HOOK_ADDRESS = process.env.VITE_HOOK_ADDRESS || process.env.HOOK_ADDRESS || '0xa0c27b6b0e030a92d06672355d21453b6919aac4';
const POOL_ID =
  process.env.VITE_POOL_ID || process.env.POOL_ID || '0xc1be25f032cef0f95a7856bc902e8aa8e752b0a09642071fbe4133b6c0ec59db';

const HOOK_ABI = [
  'function setTargetTick(bytes32 poolId, int24 newTargetTick)',
  'function poolConfigs(bytes32 poolId) view returns (bool authorized, address curator, int24 targetTick, uint32 lastRebalanceTime, uint8 pricingTier, uint8 baseTokenIndex, uint128 minQualifyingSwap, uint32 lastVerifiedBlock, uint32 lockBlocks, bytes32 benchmarkPoolId)',
  'error PoolNotAuthorized()',
  'error Unauthorized()',
  'error CooldownActive()',
  'error SlewBoundExceeded()',
];

export default async function handler(req: any, res: any) {
  // Set CORS headers
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type');

  if (req.method === 'OPTIONS') {
    return res.status(200).end();
  }

  const rawKey =
    process.env.CURATOR_PRIVATE_KEY ||
    process.env.PRIVATE_KEY ||
    process.env.DEPLOYER_PRIVATE_KEY;

  if (req.method === 'GET') {
    let curatorAddress: string | null = null;
    if (rawKey) {
      try {
        const key = rawKey.startsWith('0x') ? rawKey : `0x${rawKey}`;
        curatorAddress = new ethers.Wallet(key).address;
      } catch {
        // invalid key
      }
    }
    return res.status(200).json({
      status: 'active',
      configured: Boolean(rawKey),
      curatorAddress,
      hookAddress: HOOK_ADDRESS,
      poolId: POOL_ID,
    });
  }

  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed. Use POST.' });
  }

  if (!rawKey) {
    return res.status(500).json({
      error:
        'CURATOR_PRIVATE_KEY is not configured in environment variables. In Vercel, go to Project Settings > Environment Variables and set CURATOR_PRIVATE_KEY.',
    });
  }

  try {
    const body = typeof req.body === 'string' ? JSON.parse(req.body) : req.body || {};
    const targetTick = Number(body.targetTick);
    const poolId = body.poolId || POOL_ID;

    if (!Number.isInteger(targetTick)) {
      return res.status(400).json({ error: 'Invalid targetTick. Must be an integer.' });
    }

    const rpcUrl = process.env.VITE_RPC_URL || process.env.RPC_URL || DEFAULT_RPC;
    const provider = new ethers.JsonRpcProvider(rpcUrl, 11155111);
    const key = rawKey.startsWith('0x') ? rawKey : `0x${rawKey}`;
    const wallet = new ethers.Wallet(key, provider);

    const hook = new ethers.Contract(HOOK_ADDRESS, HOOK_ABI, wallet);

    // Fetch config to verify curator, cooldown & slew bounds
    const cfg = await hook.poolConfigs(poolId);
    if (cfg.curator.toLowerCase() !== wallet.address.toLowerCase()) {
      return res.status(403).json({
        error: `Wallet ${wallet.address} is not the authorized curator (${cfg.curator}) on-chain.`,
      });
    }

    const block = await provider.getBlock('latest');
    const now = block?.timestamp ?? Math.floor(Date.now() / 1000);
    const lastRebalance = Number(cfg.lastRebalanceTime);
    const TWAP_PERIOD = 1800;
    if (now < lastRebalance + TWAP_PERIOD) {
      const waitMins = Math.ceil((lastRebalance + TWAP_PERIOD - now) / 60);
      return res.status(400).json({
        error: `Curator rebalance cooldown active. Please wait ${waitMins} minute(s) before updating target tick.`,
      });
    }

    const currentTick = Number(cfg.targetTick);
    const delta = Math.abs(targetTick - currentTick);
    if (delta > 500) {
      return res.status(400).json({
        error: `Slew bound exceeded: target tick shift (${delta}) exceeds MAX_TICK_SLEW (±500).`,
      });
    }

    // Call setTargetTick
    const tx = await hook.setTargetTick(poolId, targetTick, {
      gasLimit: 250_000,
    });

    const receipt = await tx.wait(1);

    return res.status(200).json({
      success: true,
      txHash: receipt?.hash || tx.hash,
      newTargetTick: targetTick,
      curator: wallet.address,
      blockNumber: receipt?.blockNumber,
    });
  } catch (error: any) {
    console.error('Curator execution failed:', error);
    let msg = error?.reason || error?.shortMessage || error?.message || 'Transaction failed on-chain.';
    if (error?.data) {
      try {
        const iface = new ethers.Interface(HOOK_ABI);
        const parsed = iface.parseError(error.data);
        if (parsed?.name === 'CooldownActive') {
          msg = 'Curator rebalance cooldown active (30m TWAP period has not elapsed yet).';
        } else if (parsed?.name === 'SlewBoundExceeded') {
          msg = 'Slew bound exceeded: target tick delta cannot exceed ±500.';
        } else if (parsed?.name === 'Unauthorized') {
          msg = 'Unauthorized: Caller is not the registered pool curator.';
        }
      } catch {
        // fallback
      }
    }
    return res.status(500).json({ error: msg });
  }
}
