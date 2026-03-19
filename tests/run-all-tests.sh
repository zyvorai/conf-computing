#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUITES_PASSED=0
SUITES_FAILED=0
FAILED_SUITES=()

echo "============================================"
echo "  Ephemeral Labs Platform - Full Test Suite"
echo "============================================"
echo ""

# Check prerequisites
command -v kubectl >/dev/null 2>&1 || { echo "ERROR: kubectl not found"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "ERROR: jq not found"; exit 1; }

# Verify cluster connectivity
if ! kubectl cluster-info &>/dev/null; then
  echo "ERROR: Cannot connect to K3s cluster"
  echo "Ensure KUBECONFIG is set correctly"
  exit 1
fi
echo "Cluster connected: $(kubectl cluster-info 2>/dev/null | head -1)"
echo ""

SUITES=(
  "test-cluster-health.sh"
  "test-lab-lifecycle.sh"
  "test-security-isolation.sh"
  "test-kata-runtime.sh"
  "test-burst-scheduling.sh"
  "test-ingress-dns.sh"
  "test-observability.sh"
)

# Allow filtering suites via CLI args
if [ "$#" -gt 0 ]; then
  SUITES=("$@")
fi

for suite in "${SUITES[@]}"; do
  SUITE_PATH="$SCRIPT_DIR/$suite"
  if [ ! -f "$SUITE_PATH" ]; then
    echo "WARNING: Suite not found: $suite"
    continue
  fi

  echo ""
  echo "============================================"

  if bash "$SUITE_PATH"; then
    SUITES_PASSED=$((SUITES_PASSED + 1))
  else
    SUITES_FAILED=$((SUITES_FAILED + 1))
    FAILED_SUITES+=("$suite")
  fi
done

echo ""
echo "============================================"
echo "  Overall Results"
echo "============================================"
echo "  Suites passed: $SUITES_PASSED"
echo "  Suites failed: $SUITES_FAILED"
if [ ${#FAILED_SUITES[@]} -gt 0 ]; then
  echo ""
  echo "  Failed suites:"
  for s in "${FAILED_SUITES[@]}"; do
    echo "    - $s"
  done
fi
echo "============================================"
echo ""

[ "$SUITES_FAILED" -eq 0 ]
