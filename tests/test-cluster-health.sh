#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/test-helpers.sh"

echo "=== Test Suite: K3s Cluster Health ==="
echo ""

# --- Node Health ---
echo "--- Node Checks ---"

NODE_COUNT=$(kubectl get nodes --no-headers 2>/dev/null | wc -l)
if [ "$NODE_COUNT" -ge 2 ]; then
  pass "Cluster has $NODE_COUNT nodes (expected >= 2)"
else
  fail "Cluster has $NODE_COUNT nodes (expected >= 2)"
fi

READY_NODES=$(kubectl get nodes --no-headers 2>/dev/null | grep -c " Ready")
assert_equals "$NODE_COUNT" "$READY_NODES" "All nodes are Ready"

# Check bare metal node labels
BM_NODES=$(kubectl get nodes -l node.kubernetes.io/type=bare-metal --no-headers 2>/dev/null | wc -l)
if [ "$BM_NODES" -ge 1 ]; then
  pass "Found $BM_NODES bare-metal labeled node(s)"
else
  fail "No nodes labeled node.kubernetes.io/type=bare-metal"
fi

# Check node resources
for node in $(kubectl get nodes -o jsonpath='{.items[*].metadata.name}'); do
  ALLOCATABLE_CPU=$(kubectl get node "$node" -o jsonpath='{.status.allocatable.cpu}')
  ALLOCATABLE_MEM=$(kubectl get node "$node" -o jsonpath='{.status.allocatable.memory}')
  if [ -n "$ALLOCATABLE_CPU" ] && [ -n "$ALLOCATABLE_MEM" ]; then
    pass "Node $node allocatable: cpu=$ALLOCATABLE_CPU mem=$ALLOCATABLE_MEM"
  else
    fail "Node $node has no allocatable resources"
  fi
done

# --- K3s System Components ---
echo ""
echo "--- K3s System Components ---"

SYSTEM_PODS=$(kubectl get pods -n kube-system --no-headers 2>/dev/null)
for component in coredns metrics-server local-path-provisioner; do
  if echo "$SYSTEM_PODS" | grep -q "$component"; then
    STATUS=$(echo "$SYSTEM_PODS" | grep "$component" | awk '{print $3}' | head -1)
    if [ "$STATUS" = "Running" ]; then
      pass "$component is Running"
    else
      fail "$component status: $STATUS"
    fi
  else
    skip "$component not found in kube-system"
  fi
done

# --- K3s API Server ---
echo ""
echo "--- API Server ---"

API_RESPONSE=$(kubectl get --raw /healthz 2>/dev/null)
assert_equals "ok" "$API_RESPONSE" "API server /healthz returns ok"

API_VERSION=$(kubectl version -o json 2>/dev/null | jq -r '.serverVersion.gitVersion')
assert_contains "$API_VERSION" "k3s" "Server is K3s (version: $API_VERSION)"

# Check API audit logging
AUDIT_ARGS=$(kubectl get pods -n kube-system -l component=kube-apiserver -o json 2>/dev/null | jq -r '.items[0].spec.containers[0].command[]' 2>/dev/null | grep audit-log-path || true)
if [ -n "$AUDIT_ARGS" ]; then
  pass "API audit logging is enabled"
else
  info "API audit logging check: K3s embeds API server - check config on host"
  skip "Cannot verify audit logging remotely"
fi

# --- Namespaces ---
echo ""
echo "--- Required Namespaces ---"

for ns in labs labs-system; do
  if kubectl get namespace "$ns" &>/dev/null; then
    pass "Namespace '$ns' exists"
  else
    fail "Namespace '$ns' does not exist"
  fi
done

# Check PSA labels on labs namespace
PSA_ENFORCE=$(kubectl get namespace labs -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/enforce}' 2>/dev/null)
assert_equals "restricted" "$PSA_ENFORCE" "Labs namespace has PSA enforce=restricted"

# --- CRDs ---
echo ""
echo "--- Custom Resource Definitions ---"

if kubectl get crd labs.labs.ephemeral.io &>/dev/null; then
  pass "Lab CRD is installed"
  # Verify CRD is serving
  if kubectl get labs -n labs &>/dev/null; then
    pass "Lab CRD is serving API requests"
  else
    fail "Lab CRD exists but API is not responding"
  fi
else
  fail "Lab CRD (labs.labs.ephemeral.io) not installed"
fi

# --- RuntimeClass ---
echo ""
echo "--- RuntimeClass ---"

if kubectl get runtimeclass kata-clh &>/dev/null; then
  HANDLER=$(kubectl get runtimeclass kata-clh -o jsonpath='{.handler}')
  assert_equals "kata" "$HANDLER" "RuntimeClass kata-clh handler is 'kata'"
else
  fail "RuntimeClass kata-clh does not exist"
fi

# --- RBAC ---
echo ""
echo "--- RBAC Configuration ---"

if kubectl get serviceaccount lab-backend -n labs-system &>/dev/null; then
  pass "lab-backend ServiceAccount exists"
else
  fail "lab-backend ServiceAccount missing"
fi

if kubectl get serviceaccount lab-operator -n labs-system &>/dev/null; then
  pass "lab-operator ServiceAccount exists"
else
  fail "lab-operator ServiceAccount missing"
fi

if kubectl get role lab-manager -n labs &>/dev/null; then
  pass "lab-manager Role exists in labs namespace"
else
  fail "lab-manager Role missing"
fi

if kubectl get clusterrole lab-operator &>/dev/null; then
  pass "lab-operator ClusterRole exists"
else
  fail "lab-operator ClusterRole missing"
fi

# --- Network Policies ---
echo ""
echo "--- Base Network Policies ---"

for policy in default-deny-all allow-dns allow-traefik-ingress block-metadata block-k3s-api; do
  if kubectl get networkpolicy "$policy" -n labs &>/dev/null; then
    pass "NetworkPolicy '$policy' exists"
  else
    fail "NetworkPolicy '$policy' missing"
  fi
done

# --- Resource Quotas ---
echo ""
echo "--- Resource Quotas ---"

if kubectl get resourcequota labs-quota -n labs &>/dev/null; then
  pass "ResourceQuota 'labs-quota' exists"
  HARD_PODS=$(kubectl get resourcequota labs-quota -n labs -o jsonpath='{.spec.hard.pods}')
  info "Pod limit: $HARD_PODS"
else
  fail "ResourceQuota 'labs-quota' missing"
fi

if kubectl get limitrange labs-limit-range -n labs &>/dev/null; then
  pass "LimitRange 'labs-limit-range' exists"
else
  fail "LimitRange 'labs-limit-range' missing"
fi

# --- Lab Operator ---
echo ""
echo "--- Lab Operator ---"

OPERATOR_DEPLOY=$(kubectl get deployment lab-operator -n labs-system -o json 2>/dev/null)
if [ -n "$OPERATOR_DEPLOY" ]; then
  READY=$(echo "$OPERATOR_DEPLOY" | jq -r '.status.readyReplicas // 0')
  DESIRED=$(echo "$OPERATOR_DEPLOY" | jq -r '.spec.replicas')
  if [ "$READY" = "$DESIRED" ]; then
    pass "Lab operator: $READY/$DESIRED replicas ready"
  else
    fail "Lab operator: $READY/$DESIRED replicas ready"
  fi
else
  fail "Lab operator deployment not found"
fi

# --- Storage ---
echo ""
echo "--- Storage ---"

PVC_COUNT=$(kubectl get pvc -n labs --no-headers 2>/dev/null | wc -l)
assert_equals "0" "$PVC_COUNT" "No PVCs in labs namespace (ephemeral only)"

# --- DNS / CoreDNS ---
echo ""
echo "--- DNS ---"

DNS_POD=$(kubectl get pods -n kube-system -l k8s-app=kube-dns -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
if [ -n "$DNS_POD" ]; then
  DNS_STATUS=$(kubectl get pod "$DNS_POD" -n kube-system -o jsonpath='{.status.phase}')
  assert_equals "Running" "$DNS_STATUS" "CoreDNS pod is running"
else
  fail "CoreDNS pod not found"
fi

print_summary "K3s Cluster Health"
