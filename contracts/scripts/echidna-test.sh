#!/usr/bin/env bash
# Local-only Echidna campaign for the LootJar hook.
#
# Install Echidna 2.4+ and make it available as `echidna`, or set ECHIDNA_BIN.
# The default config is echidna/echidna.yaml.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

ECHIDNA_BIN="${ECHIDNA_BIN:-echidna}"
if ! command -v "$ECHIDNA_BIN" >/dev/null 2>&1; then
  echo "Echidna not found. Set ECHIDNA_BIN=/path/to/echidna or install Echidna 2.4+." >&2
  exit 1
fi

CONFIG="${ECHIDNA_CONFIG:-echidna/echidna.yaml}"
mkdir -p echidna/corpus echidna/coverage

exec "$ECHIDNA_BIN" \
  test/echidna/LootJarEchidna.sol \
  --contract LootJarEchidna \
  --config "$CONFIG" \
  --contract-addr 0x0000000000000000000000000000000000002AC4 \
  "$@"
