# Module 04 — Active Curation & Rebalance Quests

## Purpose and scope

A pool curator sets a target tick. A qualifying swap whose direction points from the 30-minute average tick toward that target can earn a quest bonus: twice the swap-derived pity increment on a Common roll and a 500-basis-point reduction in the Epic threshold, subject to the existing caps. The quest is a directional incentive; it does not move LP position ranges, guarantee a completed rebalance, or ensure that users will trade.

## Curator configuration

The hook owner authorizes a pool with its curator and initial target. `PoolConfig` stores the curator, target and last update time. `setTargetTick(poolId, newTargetTick)` requires the configured curator, an authorized pool, a valid Uniswap tick, at least 1,800 seconds since the last update and a change of at most 500 ticks. Reauthorization can update pool configuration through the owner; consult `LootJarHook.sol` and `ILootJarHook.sol` for the exact state and checks.

## Oracle and quest flow

1. `beforeInitialize` seeds the pool's oracle at the initial price tick. Owner authorization alone does not seed it.
2. `afterSwap` updates the live cumulative tick using the previous tick and elapsed time, and records a post-swap tick checkpoint at most once per 60 seconds. Up to 32 checkpoints are retained; same-block swaps at the same tick avoid redundant writes.
3. `beforeSwap` sets the quest flag only if the oldest retained observation gives a full 1,800-second window. It consults the average tick and tests `zeroForOne ? averageTick > targetTick : averageTick < targetTick`. Normal reward, beneficiary and qualifying-notional checks still apply.
4. The swap commits the quest flag for later roll resolution. The quest bonus affects the applicable Common pity increment and Epic threshold; it does not change the Legendary boundary.

The oracle maintains the live cumulative endpoint even when a swap is too soon for a new stored checkpoint. When the requested target is after the last live update, it extrapolates using the last tick, including across a quiet pool. When the target lies between stored checkpoints or within the unsampled tail, it interpolates cumulative endpoints. Interpolation is an approximation if the tick changed inside the interval; neither a full window nor a 32-slot ring guarantees manipulation resistance. `LpPityValuator` also requires a full target-pool window and a spot tick within 100 ticks of the average before valuing a position; benchmark routes use spot prices and retain the admission and monitoring requirements in [Module 06](06_MODULE_LIQUIDITY_GATED_PRICING.md).

## Invariants and validation

- No quest bonus is granted before a full retained window exists.
- Curator changes are bounded by the configured cooldown and slew limit.
- Quest eligibility expresses swap direction relative to the average tick, not actual completion of a rebalance.
- Oracle estimates and the LP-pity guard depend on pool history and checkpoint granularity; a full window is not an independent external price.

Relevant local tests include `test/audit/TwapQuietPoolPoC.t.sol`, `test/audit/TwapQuietIntegration.t.sol`, and curation and LP-valuator tests. Their presence alone is not a claim that a particular source revision passed or that fork/security validation is complete.
