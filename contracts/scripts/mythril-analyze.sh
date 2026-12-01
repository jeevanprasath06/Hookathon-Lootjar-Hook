#!/usr/bin/env bash
# Local-only Mythril symbolic analysis for LootJar.
#
# Requires:
#   - myth (Mythril 0.24+)
#   - solc 0.8.26 available to Mythril/solcx
#   - forge
#
# Raw outputs go to security-reports/mythril/ (git-ignored). Curated findings
# belong in security-reports/MYTHRIL_REPORT.md.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if ! command -v myth >/dev/null 2>&1; then
  echo "Mythril not found in PATH." >&2
  exit 1
fi
if ! command -v forge >/dev/null 2>&1; then
  echo "forge not found in PATH." >&2
  exit 1
fi

# Mythril uses solcx, not solc-select. Reuse Foundry's 0.8.26 binary when available.
if [[ ! -x "$HOME/.solcx/solc-v0.8.26" && -x "$HOME/.local/share/svm/0.8.26/solc-0.8.26" ]]; then
  mkdir -p "$HOME/.solcx"
  cp "$HOME/.local/share/svm/0.8.26/solc-0.8.26" "$HOME/.solcx/solc-v0.8.26"
  chmod +x "$HOME/.solcx/solc-v0.8.26"
fi

OUT="${MYTHRIL_OUT:-security-reports/mythril}"
FLAT="$OUT/flat"
mkdir -p "$FLAT"

TIMEOUT="${MYTHRIL_TIMEOUT:-300}"
DEPTH="${MYTHRIL_DEPTH:-50}"

TARGETS=(
  "src/LootJarHook.sol"
  "src/tjar/TokenJar.sol"
  "src/tjar/ExchangeReleaser.sol"
  "src/libraries/AntiJITLib.sol"
  "src/libraries/DecayMath.sol"
  "src/libraries/GachaEngine.sol"
  "src/libraries/LootVaultLib.sol"
  "src/libraries/PricingLib.sol"
  "src/libraries/SwapTaxLib.sol"
  "src/libraries/TwapOracle.sol"
  "test/security/MythrilMathHarness.sol"
)

echo "Mythril version: $(myth version 2>/dev/null | head -1)"
echo "Solc: $(solc --version 2>/dev/null | tail -1)"
echo "Output: $OUT"
echo "Timeout: ${TIMEOUT}s, max depth: $DEPTH"

for target in "${TARGETS[@]}"; do
  name="$(basename "$target" .sol)"
  flat="$FLAT/$name.sol"
  out="$OUT/$name.txt"

  echo
  echo "== $name =="
  forge flatten "$target" -o "$flat" >/dev/null

  set +e
  myth analyze "$flat" \
    --solv 0.8.26 \
    --execution-timeout "$TIMEOUT" \
    --max-depth "$DEPTH" \
    --no-onchain-data \
    --outform text >"$out" 2>&1
  code=$?
  set -e

  if grep -q "No issues were detected" "$out"; then
    echo "PASS: no issues detected"
  elif grep -q "SWC ID" "$out"; then
    echo "FINDINGS:"
    grep -E "====|SWC ID|Severity|Contract:|Function name:" "$out" | head -20
  else
    echo "ANALYSIS INCOMPLETE (exit $code):"
    tail -n 5 "$out"
  fi
done

echo
echo "Done. Curate into security-reports/MYTHRIL_REPORT.md."
