#!/usr/bin/env bash
# Run the complete LootJar Foundry suite against a pinned mainnet fork.
#
# Required:
#   MAINNET_RPC_URL   Archive-capable Ethereum RPC used to prime the local fork.
#
# Optional:
#   MAINNET_FORK_BLOCK  Block to pin (default: 26471480).
#   ANVIL_PORT          Local Anvil port (default: 8546).
#   MATCH_PATH          Forge --match-path filter, e.g. "test/scenarios/*".
#
# The script starts a local Anvil fork, points the tests at it, runs the suite, and
# stops Anvil on exit. No transaction is ever broadcast to mainnet.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

UPSTREAM_RPC="${MAINNET_RPC_URL:-}"
if [[ -z "$UPSTREAM_RPC" ]]; then
  echo "MAINNET_RPC_URL is required (an archive-capable Ethereum RPC)." >&2
  exit 1
fi

FORK_BLOCK="${MAINNET_FORK_BLOCK:-}"
if [[ -z "$FORK_BLOCK" ]]; then
  HEAD="$(cast block-number --rpc-url "$UPSTREAM_RPC")"
  FORK_BLOCK=$((HEAD - 16))
fi
PORT="${ANVIL_PORT:-8546}"
LOG="${TMPDIR:-/tmp}/lootjar-anvil-${PORT}.log"
LOCAL_RPC="http://127.0.0.1:${PORT}"

anvil \
  --fork-url "$UPSTREAM_RPC" \
  --fork-block-number "$FORK_BLOCK" \
  --chain-id 1 \
  --port "$PORT" \
  --silent >"$LOG" 2>&1 &
ANVIL_PID=$!

cleanup() {
  kill "$ANVIL_PID" >/dev/null 2>&1 || true
  wait "$ANVIL_PID" 2>/dev/null || true
}
trap cleanup EXIT

ready=0
for _ in $(seq 1 60); do
  if cast chain-id --rpc-url "$LOCAL_RPC" >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 1
done

if [[ "$ready" -ne 1 ]]; then
  echo "Anvil failed to start. Log:" >&2
  cat "$LOG" >&2
  exit 1
fi

ARGS=()
if [[ -n "${MATCH_PATH:-}" ]]; then
  ARGS+=(--match-path "$MATCH_PATH")
fi

echo "Fork block: $FORK_BLOCK"
echo "Local RPC:  $LOCAL_RPC"
LOOTJAR_FORK=1 \
MAINNET_RPC_URL="$LOCAL_RPC" \
MAINNET_FORK_BLOCK="$FORK_BLOCK" \
  forge test "${ARGS[@]}" "$@"
