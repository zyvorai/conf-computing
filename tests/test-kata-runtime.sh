#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/test-helpers.sh"

echo "=== Test Suite: Kata Containers + Cloud Hypervisor ==="
echo ""

LAB_NAME="${TEST_PREFIX}-kata"
TEST_IMAGE="${TEST_IMAGE:-alpine:latest}"

cleanup() {
  delete_test_lab "$LAB_NAME"
  wait_for_deletion "lab" "$LAB_NAME" "$TEST_NAMESPACE" 30 2>/dev/null
}
trap cleanup EXIT

# --- Test: RuntimeClass Exists ---
echo "--- RuntimeClass Configuration ---"

if kubectl get runtimeclass kata-clh &>/dev/null; then
  pass "RuntimeClass kata-clh exists"

  HANDLER=$(kubectl get runtimeclass kata-clh -o jsonpath='{.handler}')
  assert_equals "kata" "$HANDLER" "Handler is 'kata'"

  OVERHEAD_CPU=$(kubectl get runtimeclass kata-clh -o jsonpath='{.overhead.podFixed.cpu}' 2>/dev/null)
  OVERHEAD_MEM=$(kubectl get runtimeclass kata-clh -o jsonpath='{.overhead.podFixed.memory}' 2>/dev/null)
  if [ -n "$OVERHEAD_CPU" ] && [ -n "$OVERHEAD_MEM" ]; then
    pass "Pod overhead configured: cpu=$OVERHEAD_CPU mem=$OVERHEAD_MEM"
  else
    fail "Pod overhead not configured"
  fi

  NODE_SELECTOR=$(kubectl get runtimeclass kata-clh -o jsonpath='{.scheduling.nodeSelector}' 2>/dev/null)
  if [ -n "$NODE_SELECTOR" ]; then
    pass "Node selector configured for bare-metal"
  else
    skip "No node selector on RuntimeClass"
  fi
else
  fail "RuntimeClass kata-clh does not exist"
fi

# --- Test: Create Lab with Kata Runtime ---
echo ""
echo "--- Kata Lab Creation ---"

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
    - name: main
      image: $TEST_IMAGE
      command: ["sh", "-c", "sleep 3600"]
EOF

info "Waiting for Kata lab to start..."
if wait_for_lab_phase "$LAB_NAME" "Running" "$TEST_NAMESPACE" 240; then
  pass "Kata lab reached Running phase"
else
  PHASE=$(kubectl get lab "$LAB_NAME" -n "$TEST_NAMESPACE" -o jsonpath='{.status.phase}' 2>/dev/null)
  EVENTS=$(kubectl describe pod "$LAB_NAME" -n "$TEST_NAMESPACE" 2>/dev/null | tail -15)
  fail "Kata lab did not reach Running phase (current: $PHASE)"
  info "Pod events: $EVENTS"
fi

# Wait for pod to be fully running
wait_for_pod_ready "$LAB_NAME" "$TEST_NAMESPACE" 120 2>/dev/null
sleep 5

# --- Test: Kernel Isolation ---
echo ""
echo "--- Kernel Isolation Verification ---"

# Get host kernel version
HOST_KERNEL=""
for node in $(kubectl get nodes -o jsonpath='{.items[*].metadata.name}' | tr ' ' '\n' | grep -v virtual | head -1); do
  HOST_KERNEL=$(kubectl get node "$node" -o jsonpath='{.status.nodeInfo.kernelVersion}')
done

GUEST_KERNEL=$(kubectl exec "$LAB_NAME" -n "$TEST_NAMESPACE" -c main -- uname -r 2>/dev/null || echo "")

if [ -n "$HOST_KERNEL" ] && [ -n "$GUEST_KERNEL" ]; then
  info "Host kernel: $HOST_KERNEL"
  info "Guest kernel: $GUEST_KERNEL"
  if [ "$HOST_KERNEL" != "$GUEST_KERNEL" ]; then
    pass "Guest runs a different kernel than host (VM isolation confirmed)"
  else
    fail "Guest has same kernel as host (may not be running in VM)"
  fi
else
  skip "Could not compare host vs guest kernel"
fi

# --- Test: /proc/cpuinfo Inside VM ---
echo ""
echo "--- vCPU Verification ---"

VCPU_COUNT=$(kubectl exec "$LAB_NAME" -n "$TEST_NAMESPACE" -c main -- \
  sh -c "grep -c processor /proc/cpuinfo" 2>/dev/null || echo "0")

if [ "$VCPU_COUNT" -gt 0 ]; then
  pass "Guest sees $VCPU_COUNT vCPU(s)"
else
  skip "Could not read /proc/cpuinfo in guest"
fi

# --- Test: Memory Inside VM ---
echo ""
echo "--- Memory Verification ---"

GUEST_MEM=$(kubectl exec "$LAB_NAME" -n "$TEST_NAMESPACE" -c main -- \
  sh -c "awk '/MemTotal/ {printf \"%.0f\", \$2/1024}' /proc/meminfo" 2>/dev/null || echo "0")

if [ "$GUEST_MEM" -gt 0 ]; then
  pass "Guest sees ${GUEST_MEM}Mi memory"
else
  skip "Could not read /proc/meminfo in guest"
fi

# --- Test: Hypervisor Detection ---
echo ""
echo "--- Hypervisor Detection ---"

DMI_PRODUCT=$(kubectl exec "$LAB_NAME" -n "$TEST_NAMESPACE" -c main -- \
  sh -c "cat /sys/class/dmi/id/product_name 2>/dev/null || echo unknown" 2>/dev/null || echo "unknown")

info "DMI product_name: $DMI_PRODUCT"
if echo "$DMI_PRODUCT" | grep -qiE "cloud.hypervisor|kvm|virtual|kata"; then
  pass "Hypervisor detected inside guest: $DMI_PRODUCT"
else
  # Cloud Hypervisor may not always expose DMI
  HYPERVISOR=$(kubectl exec "$LAB_NAME" -n "$TEST_NAMESPACE" -c main -- \
    sh -c "cat /sys/hypervisor/type 2>/dev/null || echo none" 2>/dev/null || echo "none")
  if [ "$HYPERVISOR" != "none" ]; then
    pass "Hypervisor type: $HYPERVISOR"
  else
    skip "Could not detect hypervisor (may be hidden by Cloud Hypervisor)"
  fi
fi

# --- Test: Block Device (virtio) ---
echo ""
echo "--- Storage Verification ---"

BLOCK_DEVS=$(kubectl exec "$LAB_NAME" -n "$TEST_NAMESPACE" -c main -- \
  sh -c "ls /sys/block/ 2>/dev/null" 2>/dev/null || echo "")

if echo "$BLOCK_DEVS" | grep -qE "vd[a-z]|pmem"; then
  pass "Virtio block devices present (VM storage): $BLOCK_DEVS"
else
  info "Block devices: $BLOCK_DEVS"
  skip "Could not confirm virtio block devices"
fi

# --- Test: Network Device (virtio-net) ---
echo ""
echo "--- Network Device Verification ---"

NET_DRIVER=$(kubectl exec "$LAB_NAME" -n "$TEST_NAMESPACE" -c main -- \
  sh -c "ls /sys/class/net/eth0/device/driver/module/drivers/ 2>/dev/null || echo unknown" 2>/dev/null || echo "unknown")

info "Network driver: $NET_DRIVER"
if echo "$NET_DRIVER" | grep -qi "virtio"; then
  pass "Virtio network driver in use"
else
  # Check via ethtool alternative
  NET_INFO=$(kubectl exec "$LAB_NAME" -n "$TEST_NAMESPACE" -c main -- \
    sh -c "cat /sys/class/net/eth0/type 2>/dev/null || echo unknown" 2>/dev/null || echo "unknown")
  info "Network type: $NET_INFO"
  skip "Could not confirm virtio-net driver"
fi

# --- Test: Node Placement ---
echo ""
echo "--- Node Placement ---"

NODE_NAME=$(kubectl get pod "$LAB_NAME" -n "$TEST_NAMESPACE" -o jsonpath='{.spec.nodeName}' 2>/dev/null)
if [ -n "$NODE_NAME" ]; then
  info "Lab scheduled on node: $NODE_NAME"
  if [ "$NODE_NAME" != "virtual-fargate" ]; then
    pass "Lab scheduled on bare-metal node (not Fargate)"
  else
    info "Lab on Fargate - Kata not used (Firecracker instead)"
    skip "Lab on Fargate node (Kata test not applicable)"
  fi
else
  fail "Could not determine lab node"
fi

print_summary "Kata Containers + Cloud Hypervisor"
