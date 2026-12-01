# Conservation lens

- CON-01 vault-flow identity: `lootVault + curatedReserve + reserved + paidOut + donated == totalReceived` (high).
- CON-02 reserved claims equal sum of `claimableUsdc` (requires ghost user set).
- CON-03 physical USDC backs tracked balances (`balanceOf(hook) >= accounted`).
- CON-04 per-sync 70/30 complement with remainder to LP.
- CON-05 payout credit is value-neutral: vault decreases by paid, reserved/claimable increase by paid.
- CON-06 listed jar assets are swept (exploratory; direct donations/omissions possible).
- CON-07 per-block volume equals capped sum of executed tax notionals (needs ghosts).
- CON-08 commitment IDs contiguous.
- CON-09 user nonce/roll counters align (mod wrap).
- CON-10 pity <= PITY_CAP.
- CON-11 initialized streak has timestamp and currentStreak >= 1.
