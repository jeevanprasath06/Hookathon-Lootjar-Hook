# Accepted and unresolved findings

This is the current findings and risk disposition ledger for the local working tree. Historical audit IDs are scoped to their source report and are not globally unique. A local source fix is not evidence that an immutable deployed contract was updated. Evidence below is from the documented local review and focused tests, not a new full audit. Original reports are retained in the [historical audit archive](../audit/historical-audit-reports-20261128.tar.gz), [Solidity auditor archive](../audit/historical-solidity-auditor-20261128.tar.gz), [policy notes archive](../audit/historical-policy-notes-20261128.tar.gz), and [audit plan archive](../audit/historical-audit-plan-20261128.tar.gz).

## Accepted risks

### RT-G1 — Claim-order swap-pity reset

**Disposition:** Accepted by the project. Claims are permissionless and can be settled out of swap order. Resolving a newer Common and then an older Epic or Legendary can reset swap pity earned by the newer claim. LP-backed pity is separate. The local `contracts/test/audit/ClaimOrderGrief.t.sol` demonstrates the sequence using a chosen block hash; it does not establish its frequency or attacker profit. The current code snapshots the commitment streak, but does not enforce chronological settlement.

### RT-G5 — A selected token can revert a jar release

**Disposition:** Accepted operational risk. Pool-pair assets are reviewed before integration, including transfer behavior. A reverting token reverts a release transaction containing it; a searcher can exclude that token in another attempt, subject to the fixed posted price. Token behavior can change and arbitrary tokens can be sent directly to the jar, so the affected asset may remain stuck and other releases are not guaranteed to be economically viable.

### FA-01 — Self-referential pool spot valuation

**Disposition:** Conditionally accepted operational risk, not eliminated by code. A prior transaction can move pool spot before it is snapshotted for a qualifying swap. The documented acceptance requires owner-only admission, asset and external-price review, deep owner-controlled initial liquidity, and ongoing monitoring. If a shallow, junk or attacker-controlled pool is admitted, is not deeply seeded, or becomes shallow, the project policy classifies the issue as High and calls for manipulation-resistant pricing or realized-inflow funding. The local `PriorSpotManipulationPoC` demonstrates manipulated valuation; it does not establish live deployment profit. Deployment-specific review and seed records have not been verified.

### FA-04 / RT-P1 — Manipulable benchmark spot

**Disposition:** Conditionally accepted operational risk, not eliminated by code. Tier 2/3 pricing uses benchmark spot and can undercharge if an attacker can cheaply move it. Acceptance requires admin review of benchmark composition, USD depth across a price band, manipulation price impact and canonical WETH/USDC routing where required, plus monitoring. An unreviewed, thin or noncanonical benchmark, or the other policy breaches in the project instructions, requires High classification and a manipulation-resistant price. Benchmark admission records have not been verified.

### Claim expiry and block-derived entropy

**Disposition:** Accepted design limitations. Claims are permissionless during blocks N+1 through N+256; they expire afterward. A keeper reduces but does not eliminate non-claiming and censorship risk. Block producers can influence block-derived entropy. The existence or operation of a keeper on a deployment has not been established.

### Stable-pool lock configuration

**Disposition:** Accepted operational dependency. Lock values are explicit and bounded, but the contract does not detect stable pools or enforce the policy's 100-block minimum for them. Governance must review and maintain the stable-pool setting; reducing it toward one block reopens capital-backed stable-pair JIT.

### RT-A2 — Surcharge skipped on insufficient PoolManager balance

**Disposition:** Historically accepted safety branch. The volume curve can advance even if the balance check causes surcharge collection to be skipped. Standard and nonstandard settlement paths should be monitored; this entry is not a claim that every router exposes a free-tax path.

### RT-G3 — Donation callback defense in depth

**Disposition:** Historically classified Low and treated as safe under the current outer reentrancy guard and callback hash binding. The callback has no separate `nonReentrant` modifier; retain the existing outer guard and authorization checks. This is a defense-in-depth observation, not a newly proven exploit.

### Other documented design behavior

Direct USDC transfers are included by `syncUsdc` as split revenue; `ExchangeReleaser` uses a fixed posted price, ignores `maxFee`, and lets the searcher select assets; the minute-sampled TWAP is used for quest direction and the LP-pity valuation guard; it is an approximate internal oracle, not an independent external price. These are documented design behaviors, not newly proven exploits.

## Unfixed issues and unresolved leads

### Fresh F-06 / RT-D2 — Separate-owner deployment workflow

**Status:** Unfixed in the all-in-one script. `DeployAll.s.sol` accepts separate jar and hook owners but performs owner-only setup as the deployer. The calls fail when those owners differ. The script also does not execute authorization, initialization and liquidity seeding as one owner-controlled batch. Previous broadcasts may have created a partial deployment. Prepare and execute setup through the real owners and verify receipts and seeding.

### FINDING-09 — Multisig direct contract creation

**Status:** Unsupported in the current `SimpleMultisig`. `confirm` and `execute` treat a zero destination as missing, and execution uses `CALL`, not `CREATE`. A separately deployed factory can be called through the multisig. Replacing the sentinel alone would not implement contract creation.

### Legendary payout uses claim-time vault

**Status:** Unresolved historical lead. The fixed roll can be claimed at different times and the Legendary payout uses the then-current vault, subject to payout caps. A harmful or profitable end-to-end sequence has not been established; determine intended semantics before changing it.

### Narrow block and timestamp fields

**Status:** Unresolved long-horizon lead. Some values are stored in `uint32`; assess relevant chains' block and timestamp horizons and boundary behavior before assigning impact or changing storage.

### Releaser configuration validation

**Status:** Unresolved deployment-hardening lead. The one-time releaser lock makes correct jar, hook and token wiring important. Verify configuration before locking; a deployment-specific misconfiguration has not been established here.

## Proposed jar and LP-reward flow — pre-implementation security review

**Status: implemented locally; focused validation passed.** The release and atomic sync changes and the USDC-pair contribution and allocation accounting are implemented locally. Focused unit, real-pool, callback, rollback, and existing-flow tests passed; the complete suite and independent audit have not been completed. LP-reserve donations are limited to USDC-paired pools; the proposed separate claims for non-USDC pools have been dropped. These are risks in the proposed flow, not assertions that a live deployment has been exploited. The existing accepted dispositions above remain unchanged. The test-only `contracts/test/design/ProposedFlowModel.t.sol` is an illustrative jar-accounting model, not a production implementation or proof of safety. The proposed one-hour LP reward eligibility rule has been dropped; its maturity-accounting model and associated launch blocker no longer apply.

### PF-01 — Resetting shared contribution counters loses or reuses funds

If pool A contributes 3 tokens, those tokens are released, and A contributes 2 more before allocation, clearing A's combined counter would lose the later 2. Reusing the first 3 could allocate the same proceeds twice. **Local implementation:** `SurchargeAccounting` records USDC-pair contributions by pool, token and generation; the releaser seals each swept token and reserves the LP share actually funded by that sale. A tracked donation consumes selected records and budget atomically; unrelated donations cannot spend reserved sale budgets. New contributions remain in later generations. The owner may forfeit records if a pool cannot be paid, and a sale's unused remainder becomes unreserved after all its records are consumed or forfeited. Direct gifts and unsold assets are not automatically assigned to a pool. Validation and deployment wiring must be checked before use.

### PF-02 — Release can be blocked, or buyers can pay for fewer assets

Requiring every token to transfer allows one failing token to revert the entire release; an unbounded token list can also exceed transaction gas. Silently skipping an asset can harm a buyer who expected it. **Disposition:** the user deferred choosing a token-count cap and accepted the reviewed-token assumption; a buyer may omit a failing token and retry under RT-G5. The releaser now protects against reentrancy, but does not isolate a failing transfer or enforce minimum asset outputs. Benchmark any future token limits on each target chain; arbitrary tokens sent to the jar are not enumerable automatically. Existing RT-G5 remains an accepted current-contract risk until a replacement is implemented and tested. Earlier local cold-access measurements used simple mock tokens and predated the current accounting integration; they do not establish a safe registry limit or represent the gas of a real release.

### PF-03 — Sync and release accounting can be conflated

The local releaser now syncs prior receipts, forwards and syncs jar USDC, and atomically syncs the posted payment; the frontend detects this capability and retains a separate-sync fallback for older deployments. Existing immutable deployments are unchanged. Existing sync counts all previously unaccounted USDC, including direct transfers. Focused tests cover forwarding and rollback when the final sync fails. A sync failure rolls back the associated release, as selected. This preserves consistency but can temporarily or permanently block clearance if the immutable sync path fails; it is an availability tradeoff, not a guaranteed liveness fix. Preserve the existing hook solvency identity and account for actual LP-reserve donations.

### PF-04 — Donation timing and capital-backed liquidity

The project dropped the proposed one-hour reward-eligibility rule. Native v4 donation credits liquidity active in the donated pool and price range when the donation executes. Liquidity added afterward does not receive that donation. The existing anti-JIT lock rejects removal during the configured block interval; it does not exclude a position added before the donation and held for the required blocks. Whether such participation is profitable depends on the pool, reward, capital, price risk, fees and gas; no end-to-end profit is established here. Keep the reviewed stable-pool 100-block policy and volatile-pool 1-block policy.

### PF-07 — Owner and allocation dependencies

The admin chooses pool allocations and can delay distributions. Existing admission and benchmark review records are not verified in this checkout. Review authorization and one-time deployment wiring; do not weaken pool admission, tax settlement, anti-JIT locks, or existing LP-pity recovery.

### PF-08 — Fixed 500 USDC remains an accepted economic tradeoff

The user selected fixed 500 USDC for the non-USDC basket. The releaser's threshold is immutable after construction, but the constructor accepts any nonzero value; deployment configuration must set and verify 500 USDC. Competition can reduce the discount, but neither sale price nor profit is guaranteed. With marked surcharge value S and realized synchronized proceeds R, the existing conservative expected-payout bound is 0.6245*S while the vault receives 0.70*R; the latter exceeds that bound only if R/S is above approximately 89.2143%, subject to the model assumptions. Existing vault caps protect accounting but can reduce rewards; they do not guarantee business profit or cover operating costs.

### PF-09 — Deployment and migration

A local production build after moving initialization tick math to the immutable helper measured the hook at 23,861 runtime bytes, 715 bytes below EIP-170. Rebuild after final changes; this is not deployed-bytecode evidence. Existing jar/releaser and hook/custody wiring is immutable or one-time. Verify production bytecode size and deployment wiring; preserve existing claims and withdrawal paths. The dropped one-hour rule creates no migration clock. No migration or deployment has been performed.
