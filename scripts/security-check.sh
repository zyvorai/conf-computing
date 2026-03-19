#!/usr/bin/env bash
set -euo pipefail

# Security verification script - validates all security controls are in place
# Usage: ./security-check.sh

PASS=0
FAIL=0
WARN=0

check_pass() { echo "  [PASS] $1"; ((PASS++)); }
check_fail() { echo "  [FAIL] $1"; ((FAIL++)); }
check_warn() { echo "  [WARN] $1"; ((WARN++)); }

echo "=== Ephemeral Labs Security Check ==="
echo ""

# 1. RuntimeClass
echo "--- Runtime Isolation ---"
if kubectl get runtimeclass kata-clh &>/dev/null; then
  check_pass "Kata RuntimeClass 'kata-clh' exists"
else
  check_fail "Kata RuntimeClass 'kata-clh' not found"
fi

# Check all lab pods use Kata
NON_KATA_PODS=$(kubectl get pods -n labs -o json 2>/dev/null | \
  jq -r '.items[] | select(.spec.runtimeClassName != "kata-clh") | .metadata.name' 2>/dev/null)
if [ -z "$NON_KATA_PODS" ]; then
  check_pass "All lab pods use Kata runtime"
else
  check_fail "Pods NOT using Kata: $NON_KATA_PODS"
fi

# 2. Network Policies
echo ""
echo "--- Network Isolation ---"
if kubectl get networkpolicy default-deny-all -n labs &>/dev/null; then
  check_pass "Default deny NetworkPolicy exists"
else
  check_fail "Default deny NetworkPolicy missing"
fi

if kubectl get networkpolicy block-metadata -n labs &>/dev/null; then
  check_pass "Metadata endpoint blocking NetworkPolicy exists"
else
  check_fail "Metadata endpoint blocking NetworkPolicy missing"
fi

if kubectl get networkpolicy block-k3s-api -n labs &>/dev/null; then
  check_pass "K3s API blocking NetworkPolicy exists"
else
  check_fail "K3s API blocking NetworkPolicy missing"
fi

# 3. Pod Security
echo ""
echo "--- Pod Security ---"
NS_LABELS=$(kubectl get namespace labs -o json 2>/dev/null | jq -r '.metadata.labels["pod-security.kubernetes.io/enforce"] // "not-set"')
if [ "$NS_LABELS" = "restricted" ]; then
  check_pass "PodSecurityAdmission 'restricted' enforced on labs namespace"
else
  check_warn "PodSecurityAdmission level: $NS_LABELS (expected: restricted)"
fi

# Check for privileged pods
PRIV_PODS=$(kubectl get pods -n labs -o json 2>/dev/null | \
  jq -r '.items[] | select(.spec.containers[].securityContext.privileged == true) | .metadata.name' 2>/dev/null)
if [ -z "$PRIV_PODS" ]; then
  check_pass "No privileged pods in labs namespace"
else
  check_fail "Privileged pods found: $PRIV_PODS"
fi

# Check automountServiceAccountToken
SA_MOUNTED=$(kubectl get pods -n labs -o json 2>/dev/null | \
  jq -r '.items[] | select(.spec.automountServiceAccountToken != false) | .metadata.name' 2>/dev/null)
if [ -z "$SA_MOUNTED" ]; then
  check_pass "Service account tokens not mounted in lab pods"
else
  check_warn "Pods with SA token mounted: $SA_MOUNTED"
fi

# 4. Resource Quotas
echo ""
echo "--- Resource Controls ---"
if kubectl get resourcequota labs-quota -n labs &>/dev/null; then
  check_pass "ResourceQuota exists on labs namespace"
else
  check_fail "ResourceQuota missing on labs namespace"
fi

if kubectl get limitrange labs-limit-range -n labs &>/dev/null; then
  check_pass "LimitRange exists on labs namespace"
else
  check_fail "LimitRange missing on labs namespace"
fi

# 5. RBAC
echo ""
echo "--- RBAC ---"
if kubectl get serviceaccount lab-backend -n labs-system &>/dev/null; then
  check_pass "lab-backend ServiceAccount exists"
else
  check_fail "lab-backend ServiceAccount missing"
fi

if kubectl get role lab-manager -n labs &>/dev/null; then
  check_pass "lab-manager Role exists (scoped to labs namespace)"
else
  check_fail "lab-manager Role missing"
fi

# Check for overly permissive bindings
CLUSTER_ADMIN_BINDINGS=$(kubectl get clusterrolebindings -o json 2>/dev/null | \
  jq -r '.items[] | select(.roleRef.name == "cluster-admin") | select(.subjects[]?.namespace == "labs") | .metadata.name' 2>/dev/null)
if [ -z "$CLUSTER_ADMIN_BINDINGS" ]; then
  check_pass "No cluster-admin bindings for labs namespace"
else
  check_fail "cluster-admin bindings found: $CLUSTER_ADMIN_BINDINGS"
fi

# 6. Ingress/TLS
echo ""
echo "--- Ingress & TLS ---"
if kubectl get deployment traefik -n traefik &>/dev/null; then
  check_pass "Traefik ingress controller deployed"
else
  check_fail "Traefik ingress controller not found"
fi

# 7. Observability
echo ""
echo "--- Observability ---"
if kubectl get deployment -n monitoring -l app.kubernetes.io/name=prometheus &>/dev/null 2>&1; then
  check_pass "Prometheus deployed"
else
  check_warn "Prometheus not detected"
fi

if kubectl get deployment -n monitoring -l app.kubernetes.io/name=grafana &>/dev/null 2>&1; then
  check_pass "Grafana deployed"
else
  check_warn "Grafana not detected"
fi

# 8. Host checks (if running on a cluster node)
echo ""
echo "--- Host Security (if accessible) ---"
if [ -f /etc/audit/rules.d/hardening.rules ]; then
  check_pass "Audit rules configured"
else
  check_warn "Cannot verify audit rules (not running on cluster node)"
fi

if command -v kata-runtime &>/dev/null; then
  if kata-runtime check &>/dev/null; then
    check_pass "Kata runtime check passed"
  else
    check_fail "Kata runtime check failed"
  fi
else
  check_warn "kata-runtime not available locally (expected if not on cluster node)"
fi

# Summary
echo ""
echo "=== Security Check Summary ==="
echo "  PASS: $PASS"
echo "  FAIL: $FAIL"
echo "  WARN: $WARN"
echo ""

if [ "$FAIL" -gt 0 ]; then
  echo "RESULT: FAILED - $FAIL security control(s) not in place"
  exit 1
else
  echo "RESULT: PASSED (with $WARN warnings)"
  exit 0
fi
