// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title TwapOracle
/// @notice Time-weighted average tick oracle for LootJar's 30-minute curation quests.
/// @author LootJar
/// @dev Uniswap v4-core 1.0.2 does not ship a native observation accumulator, so this library
///      implements a compact per-pool ring buffer:
///      * `write()` is called after every swap with the post-swap tick.
///      * The cumulative tick advances by `lastTick * elapsed` on every write.
///      * At most one observation is stored per `WRITE_INTERVAL` (60 seconds), so 32 observations
///        cover a full 30-minute window with a small storage footprint.
///      * `consult()` interpolates the cumulative tick at `now - period` and returns the
///        time-weighted average tick. Before a full window exists it uses the oldest available
///        observation, which gracefully degrades to a shorter TWAP (and to the spot tick before
///        the first swap).
///      The result is a geometric TWAP: price = 1.0001^averageTick.
library TwapOracle {
    /// @notice Minimum time between stored observations.
    uint32 internal constant WRITE_INTERVAL = 60;
    /// @notice Number of observations retained per pool (32 minutes at one per minute).
    uint16 internal constant CARDINALITY = 32;

    /// @notice One cumulative-tick checkpoint.
    struct Observation {
        uint48 timestamp;
        int24 tick;
        int56 tickCumulative;
    }

    /// @notice Per-pool oracle state.
    struct State {
        Observation[CARDINALITY] observations;
        uint16 index;
        uint16 count;
        uint48 lastTimestamp;
        int24 lastTick;
        int56 tickCumulative;
    }

    /// @notice Advances the cumulative tick and stores a checkpoint at most once per interval.
    /// @param self Per-pool state.
    /// @param currentTick Post-swap tick.
    /// @param nowTs Current block timestamp.
    function write(State storage self, int24 currentTick, uint48 nowTs) internal {
        uint48 lastTs = self.lastTimestamp;
        if (lastTs == 0) {
            seed(self, currentTick, nowTs);
            return;
        }

        uint48 elapsed = nowTs - lastTs;
        // Same-block and same-tick swaps do not alter cumulative time or price: skip redundant storage writes.
        if (elapsed == 0 && currentTick == self.lastTick) {
            return;
        }

        // Accumulate `lastTick * elapsed` before updating `lastTick` to the new post-swap tick.
        if (elapsed > 0) {
            self.tickCumulative += int56(self.lastTick) * int56(uint56(elapsed));
            self.lastTimestamp = nowTs;
        }
        if (currentTick != self.lastTick) {
            self.lastTick = currentTick;
        }

        uint16 count = self.count;
        if (count == 0) {
            _store(self, nowTs, currentTick, self.tickCumulative);
            return;
        }

        // Only append a new ring-buffer checkpoint once `WRITE_INTERVAL` has elapsed since the latest sample.
        uint16 latest = (self.index + CARDINALITY - 1) % CARDINALITY;
        if (nowTs - self.observations[latest].timestamp >= WRITE_INTERVAL) {
            _store(self, nowTs, currentTick, self.tickCumulative);
        }
    }

    /// @notice Seeds the oracle at pool authorization time.
    /// @param self Per-pool state.
    /// @param initialTick Starting tick.
    /// @param nowTs Creation timestamp.
    function seed(State storage self, int24 initialTick, uint48 nowTs) internal {
        if (self.lastTimestamp != 0) return;
        self.lastTimestamp = nowTs;
        self.lastTick = initialTick;
        self.tickCumulative = 0;
        _store(self, nowTs, initialTick, 0);
    }

    /// @notice Returns true when the pool has accumulated at least `period` seconds of history.
    /// @param self Per-pool state.
    /// @param nowTs Current block timestamp.
    /// @param period Window duration (e.g. 1800 seconds).
    function hasFullWindow(State storage self, uint48 nowTs, uint32 period) internal view returns (bool) {
        if (self.count == 0) return false;
        Observation memory oldest = _observationAt(self, 0, self.count);
        return nowTs >= oldest.timestamp + period;
    }

    /// @notice Returns the time-weighted average tick over the last `period` seconds.
    /// @param self Per-pool state.
    /// @param nowTs Current block timestamp.
    /// @param period Target window (1,800 seconds for the 30-minute quest).
    /// @param fallbackTick Tick to return before the first observation exists.
    /// @return averageTick Time-weighted average tick, clamped to the int24 range.
    function consult(State storage self, uint48 nowTs, uint32 period, int24 fallbackTick)
        internal
        view
        returns (int24 averageTick)
    {
        uint16 count = self.count;
        if (count == 0) return fallbackTick;

        int56 currentCumulative = self.tickCumulative + int56(self.lastTick) * int56(uint56(nowTs - self.lastTimestamp));
        uint48 target = nowTs > period ? nowTs - period : 0;

        Observation memory oldest = _observationAt(self, 0, count);
        Observation memory newest = _observationAt(self, count - 1, count);

        int56 cumulativeAt;
        if (target <= oldest.timestamp) {
            cumulativeAt = oldest.tickCumulative;
        } else if (target >= newest.timestamp) {
            // Swaps less than WRITE_INTERVAL apart update the live accumulator without storing
            // an observation. Using newest.tick after a quiet period would extrapolate a stale
            // price across the whole gap, even when a later swap changed the live tick.
            if (target >= self.lastTimestamp) {
                cumulativeAt = self.tickCumulative + int56(self.lastTick) * int56(uint56(target - self.lastTimestamp));
            } else {
                // The target is inside the unsampled tail: approximate between its two known
                // cumulative endpoints, as with the other observation intervals below.
                Observation memory latest = Observation(self.lastTimestamp, self.lastTick, self.tickCumulative);
                cumulativeAt = _interpolate(newest, latest, target);
            }
        } else {
            uint16 low = 0;
            uint16 high = count - 1;
            while (low + 1 < high) {
                uint16 mid = (low + high) / 2;
                if (_observationAt(self, mid, count).timestamp <= target) {
                    low = mid;
                } else {
                    high = mid;
                }
            }
            cumulativeAt = _interpolate(_observationAt(self, low, count), _observationAt(self, low + 1, count), target);
        }

        uint48 start = target > oldest.timestamp ? target : oldest.timestamp;
        if (nowTs <= start) return self.lastTick;

        int256 average = (int256(currentCumulative) - int256(cumulativeAt)) / int256(uint256(nowTs - start));
        if (average > type(int24).max) return type(int24).max;
        if (average < type(int24).min) return type(int24).min;
        // The average is explicitly clamped to the int24 range above.
        // forge-lint: disable-next-line(unsafe-typecast)
        averageTick = int24(average);
    }

    /// @dev Returns the `k`-th oldest observation in the ring buffer (`k == 0` is the oldest).
    function _observationAt(State storage self, uint16 k, uint16 count) private view returns (Observation memory) {
        // Before the buffer wraps (`count < CARDINALITY`), entries live sequentially at indices `0..count-1`.
        if (count < CARDINALITY) return self.observations[k];
        return self.observations[(uint16(self.index) + k) % CARDINALITY];
    }

    /// @dev Linearly interpolates `tickCumulative` at `target` between `beforeObs` and `afterObs`.
    function _interpolate(Observation memory beforeObs, Observation memory afterObs, uint48 target)
        private
        pure
        returns (int56)
    {
        uint256 elapsed = uint256(afterObs.timestamp - beforeObs.timestamp);
        int256 deltaCumulative = int256(afterObs.tickCumulative) - int256(beforeObs.tickCumulative);
        int256 numerator = deltaCumulative * int256(uint256(target - beforeObs.timestamp));
        // elapsed is bounded by the uint48 timestamp range.
        // forge-lint: disable-next-line(unsafe-typecast)
        int256 elapsedInt = int256(elapsed);
        int256 interpolated = int256(beforeObs.tickCumulative) + numerator / elapsedInt;
        // The interpolation stays between two int56 cumulative endpoints.
        // forge-lint: disable-next-line(unsafe-typecast)
        return int56(interpolated);
    }

    /// @dev Writes a new observation into the ring buffer and advances `index` (and `count` until full).
    function _store(State storage self, uint48 nowTs, int24 tick, int56 cumulative) private {
        self.observations[self.index] = Observation({ timestamp: nowTs, tick: tick, tickCumulative: cumulative });
        self.index = uint16((uint256(self.index) + 1) % CARDINALITY);
        if (self.count < CARDINALITY) {
            unchecked {
                self.count += 1;
            }
        }
    }
}
