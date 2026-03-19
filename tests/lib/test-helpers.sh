#!/usr/bin/env bash
# Shared test helper functions

TESTS_PASSED=0
TESTS_FAILED=0
TESTS_SKIPPED=0
TEST_NAMESPACE="labs"
TEST_PREFIX="test-$(date +%s | tail -c 6)"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

pass() {
  echo -e "  ${GREEN}PASS${NC} $1"
  TESTS_PASSED=$((TESTS_PASSED + 1))
}

fail() {
  echo -e "  ${RED}FAIL${NC} $1"
  TESTS_FAILED=$((TESTS_FAILED + 1))
}

skip() {
  echo -e "  ${YELLOW}SKIP${NC} $1"
  TESTS_SKIPPED=$((TESTS_SKIPPED + 1))
}

info() {
  echo -e "  ${YELLOW}INFO${NC} $1"
}

assert_equals() {
  local expected="$1" actual="$2" msg="$3"
  if [ "$expected" = "$actual" ]; then
    pass "$msg"
  else
    fail "$msg (expected='$expected', got='$actual')"
  fi
}

assert_contains() {
  local haystack="$1" needle="$2" msg="$3"
  if echo "$haystack" | grep -q "$needle"; then
    pass "$msg"
  else
    fail "$msg (expected to contain '$needle')"
  fi
}

assert_not_contains() {
  local haystack="$1" needle="$2" msg="$3"
  if echo "$haystack" | grep -q "$needle"; then
    fail "$msg (should NOT contain '$needle')"
  else
    pass "$msg"
  fi
}

assert_exit_code() {
  local expected="$1" actual="$2" msg="$3"
  if [ "$expected" -eq "$actual" ]; then
    pass "$msg"
  else
    fail "$msg (expected exit code $expected, got $actual)"
  fi
}

wait_for_pod_ready() {
  local name="$1" namespace="${2:-$TEST_NAMESPACE}" timeout="${3:-120}"
  kubectl wait --for=condition=Ready "pod/$name" -n "$namespace" --timeout="${timeout}s" 2>/dev/null
}

wait_for_pod_phase() {
  local name="$1" phase="$2" namespace="${3:-$TEST_NAMESPACE}" timeout="${4:-120}"
  local elapsed=0
  while [ $elapsed -lt "$timeout" ]; do
    local current
    current=$(kubectl get pod "$name" -n "$namespace" -o jsonpath='{.status.phase}' 2>/dev/null)
    [ "$current" = "$phase" ] && return 0
    sleep 2
    elapsed=$((elapsed + 2))
  done
  return 1
}

wait_for_lab_phase() {
  local name="$1" phase="$2" namespace="${3:-$TEST_NAMESPACE}" timeout="${4:-120}"
  local elapsed=0
  local current=""
  while [ $elapsed -lt "$timeout" ]; do
    current=$(kubectl get lab "$name" -n "$namespace" -o jsonpath='{.status.phase}' 2>/dev/null || echo "")
    if [ "$current" = "$phase" ]; then
      return 0
    fi
    sleep 2
    elapsed=$((elapsed + 2))
  done
  return 1
}

wait_for_deletion() {
  local resource="$1" name="$2" namespace="${3:-$TEST_NAMESPACE}" timeout="${4:-60}"
  local elapsed=0
  while [ $elapsed -lt "$timeout" ]; do
    kubectl get "$resource" "$name" -n "$namespace" &>/dev/null || return 0
    sleep 2
    elapsed=$((elapsed + 2))
  done
  return 1
}

create_test_lab() {
  local name="$1" image="${2:-alpine:latest}" timeout="${3:-300}"
  kubectl apply -f - <<EOF
apiVersion: labs.ephemeral.io/v1alpha1
kind: Lab
metadata:
  name: $name
  namespace: $TEST_NAMESPACE
spec:
  timeout: $timeout
  resources:
    cpu: "500m"
    memory: "256Mi"
  containers:
    - name: main
      image: $image
      command: ["sleep", "3600"]
      ports:
        - name: http
          port: 8080
          protocol: TCP
          public: true
  networkPolicy:
    allowOutbound: false
EOF
}

delete_test_lab() {
  local name="$1"
  kubectl delete lab "$name" -n "$TEST_NAMESPACE" --wait=false 2>/dev/null
}

cleanup_test_resources() {
  info "Cleaning up test resources with prefix: $TEST_PREFIX"
  kubectl delete labs -n "$TEST_NAMESPACE" -l "test-run=$TEST_PREFIX" --wait=false 2>/dev/null
  kubectl delete pods -n "$TEST_NAMESPACE" -l "test-run=$TEST_PREFIX" --wait=false 2>/dev/null
  kubectl delete services -n "$TEST_NAMESPACE" -l "test-run=$TEST_PREFIX" --wait=false 2>/dev/null
  kubectl delete networkpolicies -n "$TEST_NAMESPACE" -l "test-run=$TEST_PREFIX" --wait=false 2>/dev/null
}

print_summary() {
  local suite="$1"
  echo ""
  echo "=== $suite Results ==="
  echo -e "  ${GREEN}Passed: $TESTS_PASSED${NC}"
  echo -e "  ${RED}Failed: $TESTS_FAILED${NC}"
  echo -e "  ${YELLOW}Skipped: $TESTS_SKIPPED${NC}"
  echo ""
  if [ "$TESTS_FAILED" -gt 0 ]; then
    echo -e "${RED}SUITE FAILED${NC}"
    return 1
  else
    echo -e "${GREEN}SUITE PASSED${NC}"
    return 0
  fi
}
