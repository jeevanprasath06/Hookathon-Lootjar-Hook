# Module 05 — LootVault Gacha, Pity Timer & Streak-as-Odds (The Consumer Engine)

> Current implementation: authenticated swaps can also use separately tracked liquidity-backed pity from the configured custody contract. Whole LP points and swap-earned pity share the 20-point cap; LP points persist through roll and streak resets and are debited proportionally on liquidity removal. All eligible swaps use commit-claim. See `../lootjar_confirmed_project_flow.md` for the current flow; the older illustrative snippets below do not fully describe these additions.

## 1. Objective

Turn qualifying swaps into an on-chain **mystery-box roll** with fee rebates and a clean-USDC jackpot, governed by a **volume-weighted pity timer** and a **streak-as-odds** loyalty ladder where the next authenticated qualifying swap after a missed day resets streak and swap-earned pity; LP-backed points remain separate. This is the **Off-Themed retention engine**: it converts the LootVault's USDC into habit-forming, loss-averse daily volume.

## 2. Mechanism, State Layout & Callbacks

### 2.0 Deployment & Calibration Constants

```solidity
uint128 public immutable defaultMinSwapUSD; // Configured at deployment (e.g. 10 * 1e6 for $10 or 30 * 1e6 for $30)
```

The minimum qualifying trade size is stored as `uint128` (preventing `uint24` truncation) and parameterized at deployment:
- **L2 Deployments (Base, Arbitrum, Unichain):** Configured to `$10` (`10 * 1e6`).
- **L1 Deployments (Ethereum Mainnet):** Configured to `$30` (`30 * 1e6`).

### 2.1 Per-User State

The hook stores `UserStreak` in `userStreaks`, auxiliary nonce and XP in `userMetas`, and withdrawable amounts in `claimableUsdc`. Roll commitments and the committed streak multiplier are stored separately. See `ILootJarHook.sol` for the actual struct fields.

### 2.2 Two-step roll execution

Every eligible swap records a commitment in block N. Anyone can resolve it in blocks N+1 through N+256 using the fixed block hash of N; the reward is credited to the committed user. The same-block claim reverts and unclaimed commitments expire. A valid beneficiary must match the transaction origin or pool caller. Invalid or unverified beneficiary data skips rewards but does not block the swap. The swap-time streak multiplier is recorded for later resolution. See [the confirmed flow](../docs/lootjar_confirmed_project_flow.md) and [deployment record](../docs/DEPLOYED_SEPOLIA.md).

### 2.3 Tier Distribution & House Edge

| Tier | Base Band | Probability | Payout Formula | Expected Return |
|---|---|---:|---|---|
| **Common** | `0000 – 7499` | 75.0% | XP +1, streak maintenance, pity accumulates | $0.00 \times \text{fee}$ |
| **Rare** | `7500 – 9489` | 19.9% (min 4.9%) | 50% marked surcharge rebate (`0.5 * feeUsdc`) | $0.0995 \times \text{fee}$ |
| **Epic** | `9490 – 9989` | 5.0% (max 20.0%) | 8.5× fee refund ceiling, pity-scaled (`M(t)`) and capped at 500 USDC | $0.425 \times \text{fee}$ |
| **Legendary** | `9990 – 9999` | 0.1% | `min(0.25 * vault, 100 * feeUsdc)` | $0.10 \times \text{fee}$ |
| **Total** | | **100%** | | **$0.6245 \times \text{fee}$ (7.55% cushion below the 70% vault share)** |

*Here `fee` means the marked surcharge, not the Uniswap LP fee. Under uniform outcomes and before payout caps, the displayed value is a theoretical upper bound based on the marked surcharge. Actual clearance and operating costs determine the realized margin; see [PARAMETERS.md](../docs/PARAMETERS.md).*

### 2.4 Bounded Pity Shift & Rare Tier Preservation (Fix F-02)

To prevent Epic from swallowing the Rare tier:
1. Pity accumulates up to a cap of **20 points**: `pityIncrement = volume / BASE_VOLUME_UNIT`.
2. Each pity point provides 25 bps shift. Combined with streak and quest bonuses, total shift is clamped to **1,500 bps maximum**.
3. **Floor Clamping at `7990`:**
   $$\text{epicThreshold} = \max(7990, \; 9490 - \text{totalShift})$$
4. Evaluation order:
   ```solidity
   if (roll >= legendaryThreshold) {
       // Legendary payout
   } else if (roll >= epicThreshold) {
       // Epic payout (pity-scaled 8.5x ceiling; max 20.0% odds)
       userProfiles[user].pityCounter = 0;
   } else if (roll >= 7500) {
       // Rare payout (GUARANTEED min 4.9% odds, 7500 to 7989)
   } else {
       // Common
       userProfiles[user].pityCounter = min(userProfiles[user].pityCounter + pityIncrement, 20);
   }
   ```

> Clamping at `7990` ensures the Rare tier `[7500, 7989]` is **never empty**, eliminating positive-EV vault drain strategies.

### 2.5 Revenue-Backed Solvency (Fix F-01)

- `lootVaultUsdc` receives 70% of synchronized USDC, including direct transfers and clearance payments; synchronization alone does not prove realized surcharge revenue.
- The base swap fee (30 bps) goes entirely to LPs.
- A qualifying zero-marked-surcharge swap may still commit a roll and progress non-cash state, but it cannot produce a cash payout from that zero basis. Cash credits are capped by the available vault. Expected marked payout and actual clearance proceeds are distinct; see the conditional economic model in [PARAMETERS.md](../docs/PARAMETERS.md).

### 2.6 Anti-Wipe Streak Protection (Fix F-12)

- Streaks increment when a user trades on consecutive UTC days (`day == lastActiveDay + 1`).
- Unauthenticated or third-party swaps can **never** reset or wipe a user's streak. Streaks only reset to 1 if the authenticated user initiates a swap after missing a full day (`day > lastActiveDay + 1`).

---

## 3. Key Invariants

1. **Rare Tier Preservation:** `epicThreshold >= 7990` always, guaranteeing Rare probability $\ge 4.9\%$.
2. **Commitment timing:** Every eligible roll is committed before it can be resolved in a later block.
3. **Vault accounting:** Credited cash payouts are capped by the available vault, which is funded from synchronized USDC and may include direct transfers. This does not prove surcharge profitability.
