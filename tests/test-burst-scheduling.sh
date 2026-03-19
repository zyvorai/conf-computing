#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/test-helpers.sh"

echo "=== Test Suite: Fargate Burst Scheduling ==="
echo ""

TEST_IMAGE="${TEST_IMAGE:-alpine:latest}"
CREATED_LABS=()

cleanup() {
  info "Cleaning up burst test labs..."
  for lab in "${CREATED_LABS[@]}"; do
    delete_test_lab "$lab"
  done
  sleep 5
}
trap cleanup EXIT

# --- Test: Virtual Kubelet Node ---
echo "--- Virtual Kubelet Node ---"

VK_NODE=$(kubectl get node virtual-fargate --no-headers 2>/dev/null || true)
if [ -n "$VK_NODE" ]; then
  VK_STATUS=$(echo "$VK_NODE" | awk '{print $2}')
  assert_equals "Ready" "$VK_STATUS" "Virtual-fargate node is Ready"

  VK_TYPE=$(kubectl get node virtual-fargate -o jsonpath='{.metadata.labels.node\.kubernetes\.io/type}' 2>/dev/null)
  assert_equals "fargate" "$VK_TYPE" "Virtual node labeled as fargate"

  # Check taint
  VK_TAINT=$(kubectl get node virtual-fargate -o json | jq -r '.spec.taints[]? | select(.key=="ephemeral.io/burst") | .effect' 2>/dev/null)
  if [ -n "$VK_TAINT" ]; then
    pass "Fargate node has burst taint: $VK_TAINT"
  else
    fail "Fargate node missing burst taint"
  fi
else
  skip "Virtual-fargate node not found (virtual-kubelet not deployed)"
  echo ""
  echo "Skipping remaining burst tests - virtual-kubelet not available"
  print_summary "Fargate Burst Scheduling"
  exit 0
fi

# --- Test: Node Capacity Reporting ---
echo ""
echo "--- Fargate Node Capacity ---"

VK_CPU=$(kubectl get node virtual-fargate -o jsonpath='{.status.capacity.cpu}' 2>/dev/null)
VK_MEM=$(kubectl get node virtual-fargate -o jsonpath='{.status.capacity.memory}' 2>/dev/null)
if [ -n "$VK_CPU" ] && [ -n "$VK_MEM" ]; then
  pass "Fargate node reports capacity: cpu=$VK_CPU mem=$VK_MEM"
else
  fail "Fargate node not reporting capacity"
fi

# --- Test: Bare Metal Preference ---
echo ""
echo "--- Scheduling Preference ---"

LAB_PREF="${TEST_PREFIX}-pref"
CREATED_LABS+=("$LAB_PREF")

kubectl apply -f - <<EOF
apiVersion: labs.ephemeral.io/v1alpha1
kind: Lab
metadata:
  name: $LAB_PREF
  namespace: $TEST_NAMESPACE
spec:
  timeout: 300
  resources:
    cpu: "250m"
    memory: "128Mi"
  containers:
    - name: main
      image: $TEST_IMAGE
      command: ["sleep", "300"]
EOF

info "Waiting for scheduling preference lab..."
if wait_for_lab_phase "$LAB_PREF" "Running" "$TEST_NAMESPACE" 180; then
  NODE=$(kubectl get pod "$LAB_PREF" -n "$TEST_NAMESPACE" -o jsonpath='{.spec.nodeName}' 2>/dev/null)
  if [ "$NODE" != "virtual-fargate" ]; then
    pass "Lab scheduled on bare-metal (preferred): $NODE"
  else
    info "Lab scheduled on Fargate - bare metal may be full"
    skip "Lab went to Fargate (bare metal may be at capacity)"
  fi
else
  fail "Scheduling preference lab did not start"
fi

# --- Test: Pod Toleration ---
echo ""
echo "--- Fargate Toleration ---"

TOLERATIONS=$(kubectl get pod "$LAB_PREF" -n "$TEST_NAMESPACE" -o json | \
  jq -r '.spec.tolerations[]? | select(.key=="ephemeral.io/burst") | .effect' 2>/dev/null)

if [ -n "$TOLERATIONS" ]; then
  pass "Pod has Fargate burst toleration: $TOLERATIONS"
else
  fail "Pod missing Fargate burst toleration"
fi

# --- Test: Node Affinity ---
echo ""
echo "--- Node Affinity ---"

AFFINITY=$(kubectl get pod "$LAB_PREF" -n "$TEST_NAMESPACE" -o json | \
  jq -r '.spec.affinity.nodeAffinity.preferredDuringSchedulingIgnoredDuringExecution[0].preference.matchExpressions[0].key' 2>/dev/null)

assert_equals "node.kubernetes.io/type" "$AFFINITY" "Pod has bare-metal node affinity"

WEIGHT=$(kubectl get pod "$LAB_PREF" -n "$TEST_NAMESPACE" -o json | \
  jq -r '.spec.affinity.nodeAffinity.preferredDuringSchedulingIgnoredDuringExecution[0].weight' 2>/dev/null)

assert_equals "100" "$WEIGHT" "Bare-metal affinity weight is 100 (max preference)"

# --- Test: Capacity Reporting ---
echo ""
echo "--- Cluster Capacity ---"

BM_NODES=$(kubectl get nodes -l node.kubernetes.io/type=bare-metal --no-headers 2>/dev/null | wc -l)
TOTAL_NODES=$(kubectl get nodes --no-headers 2>/dev/null | wc -l)
info "Bare metal nodes: $BM_NODES / Total nodes: $TOTAL_NODES"

BM_ALLOCATABLE_CPU=$(kubectl get nodes -l node.kubernetes.io/type=bare-metal -o json | \
  jq '[.items[].status.allocatable.cpu | rtrimstr("m") | tonumber] | add' 2>/dev/null || echo "0")
info "Total bare-metal allocatable CPU: ${BM_ALLOCATABLE_CPU}m"

USED_CPU=$(kubectl get pods -n "$TEST_NAMESPACE" -o json | \
  jq '[.items[].spec.containers[].resources.requests.cpu // "0" | rtrimstr("m") | if test("[0-9]+$") then tonumber else 0 end] | add' 2>/dev/null || echo "0")
info "Labs CPU requests: ${USED_CPU}m"

if [ "$BM_ALLOCATABLE_CPU" -gt 0 ]; then
  pass "Bare metal capacity data available for scheduling decisions"
else
  skip "Could not calculate bare metal capacity"
fi

print_summary "Fargate Burst Scheduling"
