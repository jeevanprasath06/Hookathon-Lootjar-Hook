# State-transition lens

- ST-01 authorization is a one-way latch.
- ST-02 reauthorization preserves lock; first lock in [1,1000].
- ST-03 initialization requires authorization and seeds TWAP.
- ST-04 positive liquidity add/top-up refreshes position lock.
- ST-05 removal respects current pool lock; equality removable.
- ST-06 commitment IDs and records stay in sync.
- ST-07 claims are one-shot and window-bounded [N+1,N+256].
- ST-08 vault accounting identity preserved across sync/claim/donate.
- ST-09 roll/nonce counters advance per qualifying roll.
- ST-10 pity capped and tier-specific resets.
- ST-11 unauthenticated activity cannot wipe an expired streak.
- ST-12 TokenJar releaser configuration is irreversible.
