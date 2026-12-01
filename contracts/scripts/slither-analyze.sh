#!/usr/bin/env bash
# Local-only Slither static analysis for the LootJar Foundry project.
#
# Requires:
#   - slither-analyzer
#   - forge
#
# Raw JSON output is written under security-reports/slither/ (git-ignored).
# Review findings and record only validated conclusions in tracked reports.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if ! command -v slither >/dev/null 2>&1; then
  echo "Slither not found in PATH. Install slither-analyzer first." >&2
  exit 1
fi
if ! command -v forge >/dev/null 2>&1; then
  echo "forge not found in PATH." >&2
  exit 1
fi

OUT="${SLITHER_OUT:-security-reports/slither}"
mkdir -p "$OUT"

echo "Slither: $(slither --version 2>&1 | head -1)"
echo "Foundry: $(forge --version | head -1)"
echo "Target: Foundry project ($ROOT)"
echo "JSON output: $OUT/slither.json"

# Forward optional Slither arguments, such as --fail-high, to the analyzer.
exec slither . --json "$OUT/slither.json" "$@"
