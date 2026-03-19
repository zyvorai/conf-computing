#!/usr/bin/env bash
set -euo pipefail

# List all labs with detailed information
# Usage: ./lab-list.sh [--json] [--wide] [--expired]

NAMESPACE="${NAMESPACE:-labs}"
FORMAT="table"
SHOW_EXPIRED=false

for arg in "$@"; do
  case "$arg" in
    --json)    FORMAT="json" ;;
    --wide)    FORMAT="wide" ;;
    --expired) SHOW_EXPIRED=true ;;
    --help|-h)
      echo "Usage: $0 [--json] [--wide] [--expired]"
      exit 0
      ;;
  esac
done

if [ "$FORMAT" = "json" ]; then
  kubectl get labs -n "$NAMESPACE" -o json
  exit 0
fi

echo "=== Active Labs ==="
echo ""

if [ "$FORMAT" = "wide" ]; then
  kubectl get labs -n "$NAMESPACE" -o custom-columns=\
NAME:.metadata.name,\
PHASE:.status.phase,\
NODE:.status.node,\
CPU:.spec.resources.cpu,\
MEMORY:.spec.resources.memory,\
CONTAINERS:.spec.containers[*].name,\
STARTED:.status.startTime,\
EXPIRES:.status.expiresAt,\
AGE:.metadata.creationTimestamp 2>/dev/null || echo "No labs found"
else
  kubectl get labs -n "$NAMESPACE" 2>/dev/null || echo "No labs found"
fi

echo ""

# Summary
TOTAL=$(kubectl get labs -n "$NAMESPACE" --no-headers 2>/dev/null | wc -l)
RUNNING=$(kubectl get labs -n "$NAMESPACE" --no-headers 2>/dev/null | grep -c "Running" || true)
PENDING=$(kubectl get labs -n "$NAMESPACE" --no-headers 2>/dev/null | grep -c "Pending\|Provisioning" || true)
FAILED=$(kubectl get labs -n "$NAMESPACE" --no-headers 2>/dev/null | grep -c "Failed" || true)

echo "Total: $TOTAL | Running: $RUNNING | Pending: $PENDING | Failed: $FAILED"

# Show expired labs
if [ "$SHOW_EXPIRED" = true ]; then
  echo ""
  echo "=== Expired Labs (not yet cleaned up) ==="
  kubectl get labs -n "$NAMESPACE" -o json 2>/dev/null | \
    jq -r '.items[] |
      select(.status.expiresAt != null) |
      select((.status.expiresAt | fromdateiso8601) < now) |
      "\(.metadata.name)\t\(.status.phase)\t\(.status.expiresAt)"' 2>/dev/null | \
    column -t -s $'\t' || echo "None"
fi

# Node distribution
echo ""
echo "=== Node Distribution ==="
kubectl get pods -n "$NAMESPACE" -l labs.ephemeral.io/managed-by=lab-operator -o json 2>/dev/null | \
  jq -r '[.items[].spec.nodeName] | group_by(.) | map({node: .[0], count: length}) | .[] | "\(.node): \(.count) lab(s)"' 2>/dev/null || echo "No lab pods"

# Resource usage
echo ""
echo "=== Labs Resource Usage ==="
TOTAL_CPU_REQ=$(kubectl get pods -n "$NAMESPACE" -l labs.ephemeral.io/managed-by=lab-operator -o json 2>/dev/null | \
  jq '[.items[].spec.containers[].resources.requests.cpu // "0" | rtrimstr("m") | if test("^[0-9]+$") then tonumber elif test("^[0-9]+\\.[0-9]+$") then tonumber * 1000 else 0 end] | add // 0' 2>/dev/null || echo "0")
TOTAL_MEM_REQ=$(kubectl get pods -n "$NAMESPACE" -l labs.ephemeral.io/managed-by=lab-operator -o json 2>/dev/null | \
  jq '[.items[].spec.containers[].resources.requests.memory // "0" | rtrimstr("Gi") | rtrimstr("Mi") | if test("^[0-9]+$") then tonumber else 0 end] | add // 0' 2>/dev/null || echo "0")

echo "Total CPU requests: ${TOTAL_CPU_REQ}m"
echo "Total Memory requests: ${TOTAL_MEM_REQ} (units vary)"
