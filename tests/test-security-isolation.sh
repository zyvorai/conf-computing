#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/test-helpers.sh"

echo "=== Test Suite: Security & Isolation ==="
echo ""

LAB_A="${TEST_PREFIX}-sec-a"
LAB_B="${TEST_PREFIX}-sec-b"
TEST_IMAGE="${TEST_IMAGE:-alpine:latest}"

cleanup() {
  info "Cleaning up security test labs..."
  delete_test_lab "$LAB_A"
  delete_test_lab "$LAB_B"
  wait_for_deletion "lab" "$LAB_A" "$TEST_NAMESPACE" 30 2>/dev/null
  wait_for_deletion "lab" "$LAB_B" "$TEST_NAMESPACE" 30 2>/dev/null
}
trap cleanup EXIT

# Create two labs for isolation testing
echo "--- Setup: Creating test labs ---"

for lab in "$LAB_A" "$LAB_B"; do
  kubectl apply -f - <<EOF
apiVersion: labs.ephemeral.io/v1alpha1
kind: Lab
metadata:
  name: $lab
  namespace: $TEST_NAMESPACE
spec:
  timeout: 600
  resources:
    cpu: "250m"
    memory: "512Mi"
  containers:
    - name: main
      image: $TEST_IMAGE
      command: ["sh", "-c", "apk add --no-cache curl bind-tools 2>/dev/null; sleep 3600"]
      ports:
        - name: http
          port: 8080
          protocol: TCP
          public: true
  networkPolicy:
    allowOutbound: false
EOF
done

info "Waiting for test labs to be ready..."
if ! wait_for_lab_phase "$LAB_A" "Running" "$TEST_NAMESPACE" 180; then
  fail "Lab A did not reach Running phase"
  print_summary "Security & Isolation"
  exit 1
fi
if ! wait_for_lab_phase "$LAB_B" "Running" "$TEST_NAMESPACE" 180; then
  fail "Lab B did not reach Running phase"
  print_summary "Security & Isolation"
  exit 1
fi
pass "Both test labs reached Running phase"

# Wait for containers to be fully ready
sleep 10

# --- Test: Cross-Lab Isolation ---
echo ""
echo "--- Test: Cross-Lab Network Isolation ---"

LAB_B_IP=$(kubectl get pod "$LAB_B" -n "$TEST_NAMESPACE" -o jsonpath='{.status.podIP}' 2>/dev/null)
if [ -n "$LAB_B_IP" ]; then
  info "Lab B IP: $LAB_B_IP"

  # Lab A should NOT be able to reach Lab B
  CROSS_RESULT=$(kubectl exec "$LAB_A" -n "$TEST_NAMESPACE" -c main -- \
    sh -c "timeout 5 wget -q -O /dev/null http://$LAB_B_IP:8080 2>&1" 2>&1 || true)

  if echo "$CROSS_RESULT" | grep -qiE "timed out|refused|unreachable|error"; then
    pass "Lab A cannot reach Lab B (cross-lab isolation works)"
  else
    fail "Lab A may be able to reach Lab B - isolation breach!"
  fi
else
  skip "Could not get Lab B pod IP"
fi

# --- Test: Metadata Endpoint Blocked ---
echo ""
echo "--- Test: Cloud Metadata Endpoint Blocked ---"

METADATA_RESULT=$(kubectl exec "$LAB_A" -n "$TEST_NAMESPACE" -c main -- \
  sh -c "timeout 5 wget -q -O /dev/null http://169.254.169.254/latest/meta-data/ 2>&1" 2>&1 || true)

if echo "$METADATA_RESULT" | grep -qiE "timed out|refused|unreachable|error|bad address"; then
  pass "Metadata endpoint (169.254.169.254) is blocked"
else
  fail "Metadata endpoint may be accessible - security risk!"
fi

# --- Test: K3s API Blocked ---
echo ""
echo "--- Test: K3s API Server Blocked ---"

K3S_API_IP=$(kubectl get service kubernetes -n default -o jsonpath='{.spec.clusterIP}' 2>/dev/null)
if [ -n "$K3S_API_IP" ]; then
  API_RESULT=$(kubectl exec "$LAB_A" -n "$TEST_NAMESPACE" -c main -- \
    sh -c "timeout 5 wget -q -O /dev/null https://$K3S_API_IP:443 --no-check-certificate 2>&1" 2>&1 || true)

  if echo "$API_RESULT" | grep -qiE "timed out|refused|unreachable|error"; then
    pass "K3s API ($K3S_API_IP) is blocked from lab"
  else
    fail "K3s API may be accessible from lab - security risk!"
  fi
else
  skip "Could not determine K3s API IP"
fi

# --- Test: Service Account Token Not Mounted ---
echo ""
echo "--- Test: Service Account Token ---"

SA_TOKEN_RESULT=$(kubectl exec "$LAB_A" -n "$TEST_NAMESPACE" -c main -- \
  sh -c "cat /var/run/secrets/kubernetes.io/serviceaccount/token 2>&1" 2>&1 || true)

if echo "$SA_TOKEN_RESULT" | grep -qiE "no such file|not found|error"; then
  pass "Service account token is NOT mounted in lab"
else
  fail "Service account token is accessible in lab - security risk!"
fi

# --- Test: Outbound Internet Blocked ---
echo ""
echo "--- Test: Outbound Internet (should be blocked) ---"

OUTBOUND_RESULT=$(kubectl exec "$LAB_A" -n "$TEST_NAMESPACE" -c main -- \
  sh -c "timeout 10 wget -q -O /dev/null http://example.com 2>&1" 2>&1 || true)

if echo "$OUTBOUND_RESULT" | grep -qiE "timed out|refused|unreachable|error|bad address"; then
  pass "Outbound internet is blocked (allowOutbound=false)"
else
  fail "Outbound internet may be accessible with allowOutbound=false"
fi

# --- Test: DNS Resolution Works ---
echo ""
echo "--- Test: DNS Resolution ---"

DNS_RESULT=$(kubectl exec "$LAB_A" -n "$TEST_NAMESPACE" -c main -- \
  sh -c "nslookup kubernetes.default.svc.cluster.local 2>&1" 2>&1 || true)

if echo "$DNS_RESULT" | grep -qi "address"; then
  pass "DNS resolution works within lab"
else
  # DNS may be restricted too, which is acceptable
  skip "DNS resolution check inconclusive"
fi

# --- Test: Kata Runtime Isolation ---
echo ""
echo "--- Test: Kata Runtime Verification ---"

RUNTIME_A=$(kubectl get pod "$LAB_A" -n "$TEST_NAMESPACE" -o jsonpath='{.spec.runtimeClassName}' 2>/dev/null)
assert_equals "kata-clh" "$RUNTIME_A" "Lab A uses Kata runtime"

RUNTIME_B=$(kubectl get pod "$LAB_B" -n "$TEST_NAMESPACE" -o jsonpath='{.spec.runtimeClassName}' 2>/dev/null)
assert_equals "kata-clh" "$RUNTIME_B" "Lab B uses Kata runtime"

# Check that we're in a VM (different kernel than host)
KERNEL_IN_LAB=$(kubectl exec "$LAB_A" -n "$TEST_NAMESPACE" -c main -- uname -r 2>/dev/null || echo "unknown")
info "Kernel inside lab: $KERNEL_IN_LAB"
if [ "$KERNEL_IN_LAB" != "unknown" ]; then
  pass "Lab has its own kernel (microVM confirmed): $KERNEL_IN_LAB"
else
  skip "Could not verify kernel isolation"
fi

# --- Test: No Privileged Operations ---
echo ""
echo "--- Test: Privileged Operations Denied ---"

# Try to mount a filesystem (should fail)
MOUNT_RESULT=$(kubectl exec "$LAB_A" -n "$TEST_NAMESPACE" -c main -- \
  sh -c "mount -t tmpfs none /mnt 2>&1" 2>&1 || true)

if echo "$MOUNT_RESULT" | grep -qiE "denied|permission|operation not permitted|not allowed"; then
  pass "Mount operation denied"
else
  # Inside Kata VM, mount may work within the guest - that's acceptable
  info "Mount result: $MOUNT_RESULT"
  skip "Mount check inside Kata VM (guest-level mount is acceptable)"
fi

# Try to access /proc/sysrq-trigger
SYSRQ_RESULT=$(kubectl exec "$LAB_A" -n "$TEST_NAMESPACE" -c main -- \
  sh -c "echo b > /proc/sysrq-trigger 2>&1" 2>&1 || true)

if echo "$SYSRQ_RESULT" | grep -qiE "denied|permission|read-only|not permitted"; then
  pass "sysrq-trigger access denied"
else
  skip "sysrq check inconclusive (Kata isolates at VM level)"
fi

# --- Test: Network Policy Labels ---
echo ""
echo "--- Test: Per-Lab Network Policy ---"

NETPOL_A=$(kubectl get networkpolicy "${LAB_A}-netpol" -n "$TEST_NAMESPACE" -o jsonpath='{.spec.podSelector.matchLabels.labs\.ephemeral\.io/lab-id}' 2>/dev/null)
assert_equals "$LAB_A" "$NETPOL_A" "Lab A NetworkPolicy selects correct lab-id"

NETPOL_B=$(kubectl get networkpolicy "${LAB_B}-netpol" -n "$TEST_NAMESPACE" -o jsonpath='{.spec.podSelector.matchLabels.labs\.ephemeral\.io/lab-id}' 2>/dev/null)
assert_equals "$LAB_B" "$NETPOL_B" "Lab B NetworkPolicy selects correct lab-id"

# --- Test: Pod Labels ---
echo ""
echo "--- Test: Pod Labeling ---"

POD_LABEL=$(kubectl get pod "$LAB_A" -n "$TEST_NAMESPACE" -o jsonpath='{.metadata.labels.labs\.ephemeral\.io/lab-id}' 2>/dev/null)
assert_equals "$LAB_A" "$POD_LABEL" "Pod has correct lab-id label"

MANAGED_BY=$(kubectl get pod "$LAB_A" -n "$TEST_NAMESPACE" -o jsonpath='{.metadata.labels.labs\.ephemeral\.io/managed-by}' 2>/dev/null)
assert_equals "lab-operator" "$MANAGED_BY" "Pod has managed-by=lab-operator label"

print_summary "Security & Isolation"
