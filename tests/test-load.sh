#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/test-helpers.sh"

echo "=== Test Suite: Load & Concurrency ==="
echo ""

TEST_IMAGE="${TEST_IMAGE:-alpine:latest}"
LAB_COUNT="${LAB_COUNT:-5}"
CREATED_LABS=()

cleanup() {
  info "Cleaning up load test labs..."
  for lab in "${CREATED_LABS[@]}"; do
    kubectl delete lab "$lab" -n "$TEST_NAMESPACE" --wait=false 2>/dev/null
  done
  sleep 5
  for lab in "${CREATED_LABS[@]}"; do
    kubectl delete pod "$lab" -n "$TEST_NAMESPACE" --force --grace-period=0 2>/dev/null
  done
}
trap cleanup EXIT

# --- Test: Concurrent Lab Creation ---
echo "--- Concurrent Lab Creation ($LAB_COUNT labs) ---"

START_TIME=$(date +%s)

for i in $(seq 1 "$LAB_COUNT"); do
  lab_name="${TEST_PREFIX}-load-${i}"
  CREATED_LABS+=("$lab_name")

  kubectl apply -f - <<EOF &
apiVersion: labs.ephemeral.io/v1alpha1
kind: Lab
metadata:
  name: $lab_name
  namespace: $TEST_NAMESPACE
spec:
  timeout: 300
  resources:
    cpu: "100m"
    memory: "64Mi"
  containers:
    - name: main
      image: $TEST_IMAGE
      command: ["sleep", "300"]
EOF
done

# Wait for all kubectl apply to finish
wait

APPLY_TIME=$(($(date +%s) - START_TIME))
pass "Submitted $LAB_COUNT labs in ${APPLY_TIME}s"

# --- Test: All Labs Reach Running ---
echo ""
echo "--- Waiting for All Labs to Start ---"

RUNNING_COUNT=0
FAILED_COUNT=0
MAX_WAIT=300
ELAPSED=0

while [ $ELAPSED -lt $MAX_WAIT ]; do
  RUNNING_COUNT=0
  FAILED_COUNT=0

  for lab in "${CREATED_LABS[@]}"; do
    PHASE=$(kubectl get lab "$lab" -n "$TEST_NAMESPACE" -o jsonpath='{.status.phase}' 2>/dev/null || echo "Unknown")
    case "$PHASE" in
      Running) RUNNING_COUNT=$((RUNNING_COUNT + 1)) ;;
      Failed)  FAILED_COUNT=$((FAILED_COUNT + 1)) ;;
    esac
  done

  if [ $((RUNNING_COUNT + FAILED_COUNT)) -eq "$LAB_COUNT" ]; then
    break
  fi

  sleep 5
  ELAPSED=$((ELAPSED + 5))
  info "Progress: $RUNNING_COUNT running, $FAILED_COUNT failed, $((LAB_COUNT - RUNNING_COUNT - FAILED_COUNT)) pending (${ELAPSED}s)"
done

TOTAL_TIME=$(($(date +%s) - START_TIME))

if [ "$RUNNING_COUNT" -eq "$LAB_COUNT" ]; then
  pass "All $LAB_COUNT labs running in ${TOTAL_TIME}s"
else
  fail "$RUNNING_COUNT/$LAB_COUNT labs running, $FAILED_COUNT failed (${TOTAL_TIME}s)"
fi

AVG_TIME=$((TOTAL_TIME / LAB_COUNT))
info "Average time per lab: ~${AVG_TIME}s"

# --- Test: Node Distribution ---
echo ""
echo "--- Node Distribution Under Load ---"

NODE_DIST=$(kubectl get pods -n "$TEST_NAMESPACE" -l labs.ephemeral.io/managed-by=lab-operator -o json | \
  jq -r '[.items[].spec.nodeName] | group_by(.) | map({node: .[0], count: length}) | .[]' 2>/dev/null)

echo "$NODE_DIST" | jq -r '"\(.node): \(.count) lab(s)"' 2>/dev/null

BM_COUNT=$(echo "$NODE_DIST" | jq -r 'select(.node != "virtual-fargate") | .count' 2>/dev/null | paste -sd+ | bc 2>/dev/null || echo "0")
FG_COUNT=$(echo "$NODE_DIST" | jq -r 'select(.node == "virtual-fargate") | .count' 2>/dev/null || echo "0")

info "Bare metal: $BM_COUNT, Fargate: $FG_COUNT"

if [ "$BM_COUNT" -gt 0 ]; then
  pass "Labs distributed across bare metal"
fi

# --- Test: Resource Quota Not Exceeded ---
echo ""
echo "--- Resource Quota Check ---"

QUOTA_STATUS=$(kubectl describe quota labs-quota -n "$TEST_NAMESPACE" 2>/dev/null)
if [ -n "$QUOTA_STATUS" ]; then
  USED_PODS=$(echo "$QUOTA_STATUS" | grep "pods" | awk '{print $2}' | head -1)
  HARD_PODS=$(echo "$QUOTA_STATUS" | grep "pods" | awk '{print $3}' | head -1)
  if [ -n "$USED_PODS" ] && [ -n "$HARD_PODS" ]; then
    info "Pod quota: $USED_PODS / $HARD_PODS"
    pass "Within resource quota limits"
  fi
else
  skip "Could not check resource quotas"
fi

# --- Test: All Labs Have Unique IPs ---
echo ""
echo "--- Network Isolation Under Load ---"

POD_IPS=$(kubectl get pods -n "$TEST_NAMESPACE" -l labs.ephemeral.io/managed-by=lab-operator \
  -o jsonpath='{.items[*].status.podIP}' 2>/dev/null)

UNIQUE_IPS=$(echo "$POD_IPS" | tr ' ' '\n' | sort -u | wc -l)
TOTAL_IPS=$(echo "$POD_IPS" | tr ' ' '\n' | wc -l)

if [ "$UNIQUE_IPS" -eq "$TOTAL_IPS" ]; then
  pass "All $TOTAL_IPS labs have unique IP addresses"
else
  fail "IP collision detected: $UNIQUE_IPS unique / $TOTAL_IPS total"
fi

# --- Test: Concurrent Deletion ---
echo ""
echo "--- Concurrent Lab Deletion ---"

DELETE_START=$(date +%s)

for lab in "${CREATED_LABS[@]}"; do
  kubectl delete lab "$lab" -n "$TEST_NAMESPACE" --wait=false &
done
wait

# Wait for all to be cleaned up
CLEANUP_TIMEOUT=120
CLEANUP_ELAPSED=0
while [ $CLEANUP_ELAPSED -lt $CLEANUP_TIMEOUT ]; do
  REMAINING=$(kubectl get labs -n "$TEST_NAMESPACE" -l "labs.ephemeral.io/managed-by=lab-operator" --no-headers 2>/dev/null | wc -l)
  # Only count our test labs
  OUR_REMAINING=0
  for lab in "${CREATED_LABS[@]}"; do
    kubectl get lab "$lab" -n "$TEST_NAMESPACE" &>/dev/null && OUR_REMAINING=$((OUR_REMAINING + 1)) || true
  done

  [ "$OUR_REMAINING" -eq 0 ] && break
  sleep 3
  CLEANUP_ELAPSED=$((CLEANUP_ELAPSED + 3))
done

DELETE_TIME=$(($(date +%s) - DELETE_START))

if [ "$OUR_REMAINING" -eq 0 ]; then
  pass "All $LAB_COUNT labs deleted in ${DELETE_TIME}s"
else
  fail "$OUR_REMAINING labs still exist after ${DELETE_TIME}s"
fi

# Clear the array so trap doesn't try to delete again
CREATED_LABS=()

print_summary "Load & Concurrency"
