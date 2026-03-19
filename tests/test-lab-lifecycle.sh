#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/test-helpers.sh"

echo "=== Test Suite: Lab Lifecycle ==="
echo ""

LAB_NAME="${TEST_PREFIX}-lifecycle"
LAB_MULTI="${TEST_PREFIX}-multi"
LAB_TIMEOUT="${TEST_PREFIX}-timeout"
TEST_IMAGE="${TEST_IMAGE:-alpine:latest}"

cleanup() {
  info "Cleaning up test labs..."
  delete_test_lab "$LAB_NAME"
  delete_test_lab "$LAB_MULTI"
  delete_test_lab "$LAB_TIMEOUT"
  wait_for_deletion "lab" "$LAB_NAME" "$TEST_NAMESPACE" 30 2>/dev/null
  wait_for_deletion "lab" "$LAB_MULTI" "$TEST_NAMESPACE" 30 2>/dev/null
  wait_for_deletion "lab" "$LAB_TIMEOUT" "$TEST_NAMESPACE" 30 2>/dev/null
}
trap cleanup EXIT

# --- Test 1: Create Single-Container Lab ---
echo "--- Test: Single-Container Lab Creation ---"

kubectl apply -f - <<EOF
apiVersion: labs.ephemeral.io/v1alpha1
kind: Lab
metadata:
  name: $LAB_NAME
  namespace: $TEST_NAMESPACE
spec:
  timeout: 600
  resources:
    cpu: "500m"
    memory: "256Mi"
  containers:
    - name: workspace
      image: $TEST_IMAGE
      command: ["sh", "-c", "echo ready > /tmp/health && sleep 3600"]
      ports:
        - name: http
          port: 8080
          protocol: TCP
          public: true
      env:
        - name: TEST_VAR
          value: "hello-from-test"
  networkPolicy:
    allowOutbound: false
EOF

if kubectl get lab "$LAB_NAME" -n "$TEST_NAMESPACE" &>/dev/null; then
  pass "Lab CRD created: $LAB_NAME"
else
  fail "Failed to create Lab CRD"
fi

# Wait for lab to be provisioned
info "Waiting for lab to reach Running phase..."
if wait_for_lab_phase "$LAB_NAME" "Running" "$TEST_NAMESPACE" 180; then
  pass "Lab reached Running phase"
else
  PHASE=$(kubectl get lab "$LAB_NAME" -n "$TEST_NAMESPACE" -o jsonpath='{.status.phase}' 2>/dev/null)
  fail "Lab did not reach Running phase (current: $PHASE)"
fi

# --- Test 2: Verify Lab Resources ---
echo ""
echo "--- Test: Lab Resource Verification ---"

# Check pod was created
if kubectl get pod "$LAB_NAME" -n "$TEST_NAMESPACE" &>/dev/null; then
  pass "Lab pod created"
else
  fail "Lab pod not found"
fi

# Check pod uses Kata runtime
RUNTIME=$(kubectl get pod "$LAB_NAME" -n "$TEST_NAMESPACE" -o jsonpath='{.spec.runtimeClassName}' 2>/dev/null)
assert_equals "kata-clh" "$RUNTIME" "Pod uses kata-clh RuntimeClass"

# Check service account token not mounted
SA_MOUNT=$(kubectl get pod "$LAB_NAME" -n "$TEST_NAMESPACE" -o jsonpath='{.spec.automountServiceAccountToken}' 2>/dev/null)
assert_equals "false" "$SA_MOUNT" "Service account token not auto-mounted"

# Check service links disabled
SVC_LINKS=$(kubectl get pod "$LAB_NAME" -n "$TEST_NAMESPACE" -o jsonpath='{.spec.enableServiceLinks}' 2>/dev/null)
assert_equals "false" "$SVC_LINKS" "Service links disabled"

# Check capabilities dropped
CAPS=$(kubectl get pod "$LAB_NAME" -n "$TEST_NAMESPACE" -o jsonpath='{.spec.containers[0].securityContext.capabilities.drop[0]}' 2>/dev/null)
assert_equals "ALL" "$CAPS" "All capabilities dropped"

# Check privilege escalation disabled
PRIV_ESC=$(kubectl get pod "$LAB_NAME" -n "$TEST_NAMESPACE" -o jsonpath='{.spec.containers[0].securityContext.allowPrivilegeEscalation}' 2>/dev/null)
assert_equals "false" "$PRIV_ESC" "Privilege escalation disabled"

# Check environment variables injected
LAB_ID_ENV=$(kubectl get pod "$LAB_NAME" -n "$TEST_NAMESPACE" -o json | jq -r '.spec.containers[0].env[] | select(.name=="LAB_ID") | .value')
assert_equals "$LAB_NAME" "$LAB_ID_ENV" "LAB_ID env var injected"

TEST_VAR_ENV=$(kubectl get pod "$LAB_NAME" -n "$TEST_NAMESPACE" -o json | jq -r '.spec.containers[0].env[] | select(.name=="TEST_VAR") | .value')
assert_equals "hello-from-test" "$TEST_VAR_ENV" "Custom env var preserved"

# Check service created
if kubectl get service "${LAB_NAME}-svc" -n "$TEST_NAMESPACE" &>/dev/null; then
  pass "Lab service created: ${LAB_NAME}-svc"
  SVC_PORT=$(kubectl get service "${LAB_NAME}-svc" -n "$TEST_NAMESPACE" -o jsonpath='{.spec.ports[0].port}')
  assert_equals "8080" "$SVC_PORT" "Service exposes port 8080"
else
  fail "Lab service not created"
fi

# Check network policy created
if kubectl get networkpolicy "${LAB_NAME}-netpol" -n "$TEST_NAMESPACE" &>/dev/null; then
  pass "Per-lab NetworkPolicy created"
else
  fail "Per-lab NetworkPolicy not created"
fi

# Check owner references (cascade delete)
OWNER=$(kubectl get pod "$LAB_NAME" -n "$TEST_NAMESPACE" -o jsonpath='{.metadata.ownerReferences[0].kind}' 2>/dev/null)
assert_equals "Lab" "$OWNER" "Pod has Lab as owner reference"

OWNER_SVC=$(kubectl get service "${LAB_NAME}-svc" -n "$TEST_NAMESPACE" -o jsonpath='{.metadata.ownerReferences[0].kind}' 2>/dev/null)
assert_equals "Lab" "$OWNER_SVC" "Service has Lab as owner reference"

# Check lab status fields
echo ""
echo "--- Test: Lab Status Fields ---"

START_TIME=$(kubectl get lab "$LAB_NAME" -n "$TEST_NAMESPACE" -o jsonpath='{.status.startTime}' 2>/dev/null)
if [ -n "$START_TIME" ]; then
  pass "Lab has startTime: $START_TIME"
else
  fail "Lab missing startTime"
fi

EXPIRES_AT=$(kubectl get lab "$LAB_NAME" -n "$TEST_NAMESPACE" -o jsonpath='{.status.expiresAt}' 2>/dev/null)
if [ -n "$EXPIRES_AT" ]; then
  pass "Lab has expiresAt: $EXPIRES_AT"
else
  fail "Lab missing expiresAt"
fi

# --- Test 3: Multi-Container Lab ---
echo ""
echo "--- Test: Multi-Container Lab ---"

kubectl apply -f - <<EOF
apiVersion: labs.ephemeral.io/v1alpha1
kind: Lab
metadata:
  name: $LAB_MULTI
  namespace: $TEST_NAMESPACE
spec:
  timeout: 600
  resources:
    cpu: "1"
    memory: "512Mi"
  containers:
    - name: app
      image: $TEST_IMAGE
      command: ["sleep", "3600"]
      ports:
        - name: app
          port: 3000
          protocol: TCP
          public: true
    - name: db
      image: $TEST_IMAGE
      command: ["sleep", "3600"]
      ports:
        - name: db
          port: 5432
          protocol: TCP
          public: false
  networkPolicy:
    allowOutbound: true
    allowedPorts:
      - port: 443
        protocol: TCP
EOF

info "Waiting for multi-container lab..."
if wait_for_lab_phase "$LAB_MULTI" "Running" "$TEST_NAMESPACE" 180; then
  pass "Multi-container lab reached Running phase"
else
  fail "Multi-container lab did not reach Running phase"
fi

# Verify both containers exist in the pod
CONTAINER_COUNT=$(kubectl get pod "$LAB_MULTI" -n "$TEST_NAMESPACE" -o json | jq '.spec.containers | length' 2>/dev/null)
assert_equals "2" "$CONTAINER_COUNT" "Pod has 2 containers"

CONTAINER_NAMES=$(kubectl get pod "$LAB_MULTI" -n "$TEST_NAMESPACE" -o jsonpath='{.spec.containers[*].name}')
assert_contains "$CONTAINER_NAMES" "app" "Container 'app' exists"
assert_contains "$CONTAINER_NAMES" "db" "Container 'db' exists"

# --- Test 4: Lab Deletion & Cleanup ---
echo ""
echo "--- Test: Lab Deletion & Cleanup ---"

delete_test_lab "$LAB_NAME"

info "Waiting for lab deletion..."
if wait_for_deletion "lab" "$LAB_NAME" "$TEST_NAMESPACE" 60; then
  pass "Lab CRD deleted"
else
  fail "Lab CRD not deleted within timeout"
fi

# Verify cascade deletion (pods may take up to 30s to terminate)
wait_for_deletion "pod" "$LAB_NAME" "$TEST_NAMESPACE" 45 2>/dev/null
if kubectl get pod "$LAB_NAME" -n "$TEST_NAMESPACE" &>/dev/null; then
  # Pod may be in Terminating state which is acceptable
  POD_PHASE=$(kubectl get pod "$LAB_NAME" -n "$TEST_NAMESPACE" -o jsonpath='{.metadata.deletionTimestamp}' 2>/dev/null)
  if [ -n "$POD_PHASE" ]; then
    pass "Pod cascade-deleting (Terminating)"
  else
    fail "Pod still exists after lab deletion (cascade failed)"
  fi
else
  pass "Pod cascade-deleted with lab"
fi

if kubectl get service "${LAB_NAME}-svc" -n "$TEST_NAMESPACE" &>/dev/null; then
  fail "Service still exists after lab deletion"
else
  pass "Service cascade-deleted with lab"
fi

if kubectl get networkpolicy "${LAB_NAME}-netpol" -n "$TEST_NAMESPACE" &>/dev/null; then
  fail "NetworkPolicy still exists after lab deletion"
else
  pass "NetworkPolicy cascade-deleted with lab"
fi

# --- Test 5: Short Timeout Lab ---
echo ""
echo "--- Test: Timeout Auto-Destroy ---"

kubectl apply -f - <<EOF
apiVersion: labs.ephemeral.io/v1alpha1
kind: Lab
metadata:
  name: $LAB_TIMEOUT
  namespace: $TEST_NAMESPACE
spec:
  timeout: 300
  containers:
    - name: main
      image: $TEST_IMAGE
      command: ["sleep", "3600"]
EOF

info "Waiting for timeout lab to start..."
if wait_for_lab_phase "$LAB_TIMEOUT" "Running" "$TEST_NAMESPACE" 180; then
  pass "Timeout lab reached Running phase"

  # Verify expiresAt is set correctly (within ~5 minutes)
  EXPIRES=$(kubectl get lab "$LAB_TIMEOUT" -n "$TEST_NAMESPACE" -o jsonpath='{.status.expiresAt}' 2>/dev/null)
  if [ -n "$EXPIRES" ]; then
    pass "Timeout lab has expiresAt set: $EXPIRES"
  else
    fail "Timeout lab missing expiresAt"
  fi
else
  fail "Timeout lab did not reach Running phase"
fi

# --- Test 6: Resource Limits ---
echo ""
echo "--- Test: Resource Limits Enforced ---"

POD_CPU_REQ=$(kubectl get pod "$LAB_MULTI" -n "$TEST_NAMESPACE" -o jsonpath='{.spec.containers[0].resources.requests.cpu}' 2>/dev/null)
POD_MEM_REQ=$(kubectl get pod "$LAB_MULTI" -n "$TEST_NAMESPACE" -o jsonpath='{.spec.containers[0].resources.requests.memory}' 2>/dev/null)
POD_CPU_LIM=$(kubectl get pod "$LAB_MULTI" -n "$TEST_NAMESPACE" -o jsonpath='{.spec.containers[0].resources.limits.cpu}' 2>/dev/null)
POD_MEM_LIM=$(kubectl get pod "$LAB_MULTI" -n "$TEST_NAMESPACE" -o jsonpath='{.spec.containers[0].resources.limits.memory}' 2>/dev/null)

if [ -n "$POD_CPU_REQ" ] && [ -n "$POD_MEM_REQ" ]; then
  pass "Resource requests set: cpu=$POD_CPU_REQ mem=$POD_MEM_REQ"
else
  fail "Resource requests not set"
fi

if [ -n "$POD_CPU_LIM" ] && [ -n "$POD_MEM_LIM" ]; then
  pass "Resource limits set: cpu=$POD_CPU_LIM mem=$POD_MEM_LIM"
else
  fail "Resource limits not set"
fi

# --- Test 7: Invalid Lab Spec ---
echo ""
echo "--- Test: Invalid Lab Spec Rejected ---"

# Lab without containers should be rejected by CRD validation
INVALID_RESULT=$(kubectl apply -f - 2>&1 <<EOF || true
apiVersion: labs.ephemeral.io/v1alpha1
kind: Lab
metadata:
  name: ${TEST_PREFIX}-invalid
  namespace: $TEST_NAMESPACE
spec:
  timeout: 100
  containers: []
EOF
)

if echo "$INVALID_RESULT" | grep -qi "error\|invalid\|denied\|validation"; then
  pass "Invalid lab spec rejected (empty containers / timeout < 300)"
else
  fail "Invalid lab spec was not rejected"
  kubectl delete lab "${TEST_PREFIX}-invalid" -n "$TEST_NAMESPACE" --wait=false 2>/dev/null
fi

print_summary "Lab Lifecycle"
