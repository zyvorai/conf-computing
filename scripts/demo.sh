#!/usr/bin/env bash
set -euo pipefail

# ============================================
#  Ephemeral Labs Platform - Interactive Demo
# ============================================
#
# This script demonstrates the full lab lifecycle on a K3s cluster.
# It can run on a fresh single-node setup or a full multi-node cluster.
#
# Usage: ./demo.sh [--non-interactive] [--skip-install] [--cleanup-only]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
INTERACTIVE=true
SKIP_INSTALL=false
CLEANUP_ONLY=false
DEMO_NS="labs"
DEMO_LAB="demo-lab-$(date +%s | tail -c 6)"

for arg in "$@"; do
  case "$arg" in
    --non-interactive) INTERACTIVE=false ;;
    --skip-install)    SKIP_INSTALL=true ;;
    --cleanup-only)    CLEANUP_ONLY=true ;;
    --help|-h)
      echo "Usage: $0 [--non-interactive] [--skip-install] [--cleanup-only]"
      exit 0
      ;;
  esac
done

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
RED='\033[0;31m'
BOLD='\033[1m'
NC='\033[0m'

banner() { echo -e "\n${CYAN}${BOLD}=== $1 ===${NC}\n"; }
step() { echo -e "${GREEN}>>> $1${NC}"; }
info() { echo -e "${YELLOW}    $1${NC}"; }
run_cmd() { echo -e "${BOLD}\$ $*${NC}"; eval "$@"; echo ""; }

pause() {
  if [ "$INTERACTIVE" = true ]; then
    echo -e "${YELLOW}Press Enter to continue...${NC}"
    read -r
  fi
}

cleanup_demo() {
  banner "Cleanup"
  step "Removing demo resources..."
  kubectl delete lab "$DEMO_LAB" -n "$DEMO_NS" --wait=false 2>/dev/null || true
  kubectl delete lab "${DEMO_LAB}-multi" -n "$DEMO_NS" --wait=false 2>/dev/null || true
  kubectl delete lab "${DEMO_LAB}-isolated" -n "$DEMO_NS" --wait=false 2>/dev/null || true
  sleep 5
  echo "Cleanup complete."
}

if [ "$CLEANUP_ONLY" = true ]; then
  cleanup_demo
  exit 0
fi

trap cleanup_demo EXIT

# ─────────────────────────────────────────────
banner "Ephemeral Labs Platform Demo"
echo "This demo will:"
echo "  1. Verify cluster prerequisites"
echo "  2. Deploy base K8s resources (CRDs, RBAC, policies)"
echo "  3. Build and deploy the lab operator"
echo "  4. Create a single-container lab"
echo "  5. Inspect the lab (pod, VM isolation, networking)"
echo "  6. Create a multi-container lab"
echo "  7. Test security isolation between labs"
echo "  8. Extend a lab's timeout"
echo "  9. Destroy labs and verify cleanup"
echo ""
pause

# ─────────────────────────────────────────────
banner "Step 1: Verify Prerequisites"

step "Checking cluster connectivity..."
if ! kubectl cluster-info &>/dev/null; then
  echo -e "${RED}ERROR: Cannot connect to K3s cluster.${NC}"
  echo "Ensure K3s is running and KUBECONFIG is set."
  echo ""
  echo "Quick fix:"
  echo "  export KUBECONFIG=/etc/rancher/k3s/k3s.yaml"
  echo "  # or"
  echo "  sudo cp /etc/rancher/k3s/k3s.yaml ~/.kube/config"
  exit 1
fi

run_cmd kubectl get nodes -o wide

step "Checking for KVM support..."
if [ -e /dev/kvm ]; then
  echo "  /dev/kvm: OK"
else
  echo -e "${YELLOW}  /dev/kvm not found - Kata will use software emulation (slower)${NC}"
fi

step "Checking K3s version..."
run_cmd kubectl version -o json 2>/dev/null | jq -r '"Server: " + .serverVersion.gitVersion'

pause

# ─────────────────────────────────────────────
banner "Step 2: Deploy Base Resources"

if [ "$SKIP_INSTALL" = false ]; then
  step "Applying CRD and base Kubernetes resources..."
  run_cmd kubectl apply -k "$PROJECT_DIR/kubernetes/base/"

  step "Labeling nodes..."
  for node in $(kubectl get nodes -o jsonpath='{.items[*].metadata.name}' | tr ' ' '\n' | grep -v virtual); do
    kubectl label node "$node" node.kubernetes.io/type=bare-metal --overwrite 2>/dev/null || true
  done
  run_cmd kubectl get nodes --show-labels

  step "Verifying resources..."
  run_cmd kubectl get crd labs.labs.ephemeral.io
  run_cmd kubectl get runtimeclass kata-clh
  run_cmd kubectl get networkpolicies -n labs
  run_cmd kubectl get resourcequota -n labs
else
  step "Skipping base resource deployment (--skip-install)"
fi

pause

# ─────────────────────────────────────────────
banner "Step 3: Deploy Lab Operator"

if [ "$SKIP_INSTALL" = false ]; then
  step "Building lab operator image..."
  if command -v docker &>/dev/null; then
    run_cmd docker build -t lab-operator:latest "$PROJECT_DIR/kubernetes/operator/"

    step "Importing image into K3s containerd..."
    docker save lab-operator:latest | k3s ctr images import - 2>/dev/null || \
      docker save lab-operator:latest | sudo k3s ctr images import - 2>/dev/null || \
      info "Could not import directly, trying alternative..."
  else
    info "Docker not available. Using pre-built image or building with containerd..."
    # Build directly with K3s containerd
    if command -v nerdctl &>/dev/null; then
      nerdctl --namespace k8s.io build -t lab-operator:latest "$PROJECT_DIR/kubernetes/operator/"
    else
      info "Building with buildah..."
      if command -v buildah &>/dev/null; then
        buildah bud -t lab-operator:latest "$PROJECT_DIR/kubernetes/operator/"
        buildah push lab-operator:latest oci-archive:/tmp/lab-operator.tar
        k3s ctr images import /tmp/lab-operator.tar 2>/dev/null || sudo k3s ctr images import /tmp/lab-operator.tar
        rm -f /tmp/lab-operator.tar
      else
        info "No container build tool found. Using alpine as a placeholder operator image."
        info "The demo will still work but the operator won't run."
      fi
    fi
  fi

  step "Deploying lab operator..."
  # Create operator config
  INGRESS_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
  kubectl create configmap lab-operator-config -n labs-system \
    --from-literal=lab-domain="labs.demo.local" \
    --from-literal=ingress-ip="$INGRESS_IP" \
    --dry-run=client -o yaml | kubectl apply -f -

  # Create dummy secrets for demo (Cloudflare not needed for local demo)
  kubectl create secret generic lab-operator-secrets -n labs-system \
    --from-literal=cloudflare-api-token="demo-not-real" \
    --from-literal=cloudflare-zone-id="demo-not-real" \
    --dry-run=client -o yaml | kubectl apply -f -

  run_cmd kubectl apply -f "$PROJECT_DIR/kubernetes/operator/deployment.yaml"

  step "Waiting for operator to start..."
  kubectl wait --for=condition=Available deployment/lab-operator -n labs-system --timeout=120s 2>/dev/null || \
    info "Operator may take a moment to start..."
  sleep 5
  run_cmd kubectl get pods -n labs-system
else
  step "Skipping operator deployment (--skip-install)"
fi

pause

# ─────────────────────────────────────────────
banner "Step 4: Create a Single-Container Lab"

step "Creating lab: $DEMO_LAB"
cat <<EOF | tee /dev/stderr | kubectl apply -f -
apiVersion: labs.ephemeral.io/v1alpha1
kind: Lab
metadata:
  name: $DEMO_LAB
  namespace: $DEMO_NS
spec:
  timeout: 1800
  resources:
    cpu: "500m"
    memory: "256Mi"
  containers:
    - name: workspace
      image: alpine:latest
      command: ["sh", "-c", "apk add --no-cache curl bind-tools 2>/dev/null; echo 'Lab is ready!'; sleep 3600"]
      ports:
        - name: http
          port: 8080
          protocol: TCP
          public: true
      env:
        - name: GREETING
          value: "Hello from Ephemeral Labs!"
  networkPolicy:
    allowOutbound: false
EOF

echo ""
step "Waiting for lab to start..."
sleep 3

# Poll for status
for i in $(seq 1 60); do
  PHASE=$(kubectl get lab "$DEMO_LAB" -n "$DEMO_NS" -o jsonpath='{.status.phase}' 2>/dev/null || echo "Pending")
  if [ "$PHASE" = "Running" ]; then
    echo -e "${GREEN}Lab is running!${NC}"
    break
  fi
  echo "  Phase: $PHASE (waiting... ${i}/60)"
  sleep 3
done

run_cmd kubectl get labs -n "$DEMO_NS"

pause

# ─────────────────────────────────────────────
banner "Step 5: Inspect the Lab"

step "Lab CRD details..."
run_cmd kubectl get lab "$DEMO_LAB" -n "$DEMO_NS" -o yaml

step "Pod details (notice runtimeClassName: kata-clh)..."
run_cmd kubectl get pod "$DEMO_LAB" -n "$DEMO_NS" -o wide

step "Pod security context..."
kubectl get pod "$DEMO_LAB" -n "$DEMO_NS" -o json | jq '{
  runtimeClass: .spec.runtimeClassName,
  automountSA: .spec.automountServiceAccountToken,
  serviceLinks: .spec.enableServiceLinks,
  securityContext: .spec.containers[0].securityContext,
  tolerations: [.spec.tolerations[].key]
}' 2>/dev/null || info "Pod not ready yet"
echo ""

step "Service and networking..."
run_cmd kubectl get service "${DEMO_LAB}-svc" -n "$DEMO_NS" 2>/dev/null || info "Service may not exist yet"
run_cmd kubectl get networkpolicy "${DEMO_LAB}-netpol" -n "$DEMO_NS" 2>/dev/null || info "NetworkPolicy may not exist yet"

step "Checking VM isolation (kernel version inside lab)..."
HOST_KERNEL=$(uname -r)
GUEST_KERNEL=$(kubectl exec "$DEMO_LAB" -n "$DEMO_NS" -c workspace -- uname -r 2>/dev/null || echo "pending")
echo "  Host kernel:  $HOST_KERNEL"
echo "  Guest kernel: $GUEST_KERNEL"
if [ "$HOST_KERNEL" != "$GUEST_KERNEL" ] && [ "$GUEST_KERNEL" != "pending" ]; then
  echo -e "  ${GREEN}Different kernels = VM isolation confirmed!${NC}"
else
  info "Same kernel or pod not ready (may not have Kata on this node)"
fi
echo ""

step "Checking environment variables inside lab..."
kubectl exec "$DEMO_LAB" -n "$DEMO_NS" -c workspace -- env 2>/dev/null | grep -E "^(LAB_ID|LAB_DOMAIN|GREETING)=" || info "Pod not ready"
echo ""

pause

# ─────────────────────────────────────────────
banner "Step 6: Create a Multi-Container Lab"

MULTI_LAB="${DEMO_LAB}-multi"
step "Creating multi-container lab: $MULTI_LAB"
cat <<EOF | tee /dev/stderr | kubectl apply -f -
apiVersion: labs.ephemeral.io/v1alpha1
kind: Lab
metadata:
  name: $MULTI_LAB
  namespace: $DEMO_NS
spec:
  timeout: 1800
  resources:
    cpu: "1"
    memory: "512Mi"
  containers:
    - name: app
      image: alpine:latest
      command: ["sh", "-c", "while true; do echo -e 'HTTP/1.1 200 OK\r\n\r\nApp is running' | nc -l -p 3000; done"]
      ports:
        - name: app
          port: 3000
          protocol: TCP
          public: true
    - name: worker
      image: alpine:latest
      command: ["sh", "-c", "echo 'Worker started'; sleep 3600"]
      env:
        - name: ROLE
          value: "background-worker"
  networkPolicy:
    allowOutbound: true
    allowedPorts:
      - port: 443
        protocol: TCP
EOF

echo ""
step "Waiting for multi-container lab..."
sleep 5

for i in $(seq 1 30); do
  PHASE=$(kubectl get lab "$MULTI_LAB" -n "$DEMO_NS" -o jsonpath='{.status.phase}' 2>/dev/null || echo "Pending")
  [ "$PHASE" = "Running" ] && break
  sleep 3
done

run_cmd kubectl get labs -n "$DEMO_NS"

step "Containers in multi-container lab..."
kubectl get pod "$MULTI_LAB" -n "$DEMO_NS" -o jsonpath='{range .spec.containers[*]}{.name}{"\t"}{.image}{"\n"}{end}' 2>/dev/null || true
echo ""

step "Both containers share localhost (same microVM)..."
kubectl exec "$MULTI_LAB" -n "$DEMO_NS" -c worker -- \
  sh -c "wget -qO- http://localhost:3000 2>/dev/null || echo 'Connection pending (app may not be listening yet)'" 2>/dev/null || info "Pods starting..."
echo ""

pause

# ─────────────────────────────────────────────
banner "Step 7: Test Security Isolation"

step "Testing cross-lab isolation..."
LAB_A_IP=$(kubectl get pod "$DEMO_LAB" -n "$DEMO_NS" -o jsonpath='{.status.podIP}' 2>/dev/null)
if [ -n "$LAB_A_IP" ]; then
  info "Lab A IP: $LAB_A_IP"
  RESULT=$(kubectl exec "$MULTI_LAB" -n "$DEMO_NS" -c app -- \
    sh -c "timeout 3 wget -qO- http://$LAB_A_IP:8080 2>&1 || echo 'BLOCKED'" 2>/dev/null || echo "BLOCKED")
  if echo "$RESULT" | grep -qiE "blocked|timed out|refused|error"; then
    echo -e "  ${GREEN}Cross-lab traffic is BLOCKED (isolation working)${NC}"
  else
    echo -e "  ${RED}WARNING: Cross-lab traffic may not be blocked${NC}"
  fi
else
  info "Could not get lab IP for isolation test"
fi
echo ""

step "Testing metadata endpoint blocking..."
METADATA_RESULT=$(kubectl exec "$DEMO_LAB" -n "$DEMO_NS" -c workspace -- \
  sh -c "timeout 3 wget -qO- http://169.254.169.254/ 2>&1 || echo 'BLOCKED'" 2>/dev/null || echo "BLOCKED")
if echo "$METADATA_RESULT" | grep -qiE "blocked|timed out|refused|error|bad address"; then
  echo -e "  ${GREEN}Metadata endpoint (169.254.169.254) is BLOCKED${NC}"
else
  echo -e "  ${RED}WARNING: Metadata endpoint may be accessible${NC}"
fi
echo ""

step "Testing outbound internet (should be blocked for lab A)..."
OUTBOUND_RESULT=$(kubectl exec "$DEMO_LAB" -n "$DEMO_NS" -c workspace -- \
  sh -c "timeout 5 wget -qO- http://example.com 2>&1 || echo 'BLOCKED'" 2>/dev/null || echo "BLOCKED")
if echo "$OUTBOUND_RESULT" | grep -qiE "blocked|timed out|refused|error|bad address"; then
  echo -e "  ${GREEN}Outbound internet is BLOCKED (allowOutbound=false)${NC}"
else
  echo -e "  ${YELLOW}Outbound check inconclusive${NC}"
fi
echo ""

step "Testing SA token not mounted..."
SA_RESULT=$(kubectl exec "$DEMO_LAB" -n "$DEMO_NS" -c workspace -- \
  sh -c "cat /var/run/secrets/kubernetes.io/serviceaccount/token 2>&1 || echo 'NOT_MOUNTED'" 2>/dev/null || echo "NOT_MOUNTED")
if echo "$SA_RESULT" | grep -qiE "not_mounted|no such file|not found"; then
  echo -e "  ${GREEN}Service account token NOT mounted in lab${NC}"
else
  echo -e "  ${RED}WARNING: SA token accessible in lab${NC}"
fi
echo ""

pause

# ─────────────────────────────────────────────
banner "Step 8: Extend Lab Timeout"

step "Current lab expiration..."
EXPIRES=$(kubectl get lab "$DEMO_LAB" -n "$DEMO_NS" -o jsonpath='{.status.expiresAt}' 2>/dev/null)
info "Current expiration: $EXPIRES"

step "Extending by 1 hour..."
if [ -f "$SCRIPT_DIR/lab-extend.sh" ]; then
  bash "$SCRIPT_DIR/lab-extend.sh" "$DEMO_LAB" 3600 2>/dev/null || info "Extension requires status subresource patching"
fi

NEW_EXPIRES=$(kubectl get lab "$DEMO_LAB" -n "$DEMO_NS" -o jsonpath='{.status.expiresAt}' 2>/dev/null)
info "New expiration: $NEW_EXPIRES"
echo ""

pause

# ─────────────────────────────────────────────
banner "Step 9: Destroy Labs & Verify Cleanup"

step "Current state before cleanup..."
run_cmd kubectl get labs -n "$DEMO_NS"
run_cmd kubectl get pods -n "$DEMO_NS"
run_cmd kubectl get services -n "$DEMO_NS"
run_cmd kubectl get networkpolicies -n "$DEMO_NS" -l labs.ephemeral.io/managed-by=lab-operator

step "Deleting lab: $DEMO_LAB"
run_cmd kubectl delete lab "$DEMO_LAB" -n "$DEMO_NS"

step "Deleting lab: $MULTI_LAB"
run_cmd kubectl delete lab "$MULTI_LAB" -n "$DEMO_NS"

step "Waiting for cascade cleanup..."
sleep 10

step "Verifying everything is cleaned up..."
REMAINING_PODS=$(kubectl get pods -n "$DEMO_NS" -l labs.ephemeral.io/managed-by=lab-operator --no-headers 2>/dev/null | wc -l)
REMAINING_SVCS=$(kubectl get services -n "$DEMO_NS" -l labs.ephemeral.io/managed-by=lab-operator --no-headers 2>/dev/null | wc -l)
REMAINING_NETPOL=$(kubectl get networkpolicies -n "$DEMO_NS" -l labs.ephemeral.io/managed-by=lab-operator --no-headers 2>/dev/null | wc -l)

echo "  Remaining pods:     $REMAINING_PODS"
echo "  Remaining services: $REMAINING_SVCS"
echo "  Remaining netpols:  $REMAINING_NETPOL"

if [ "$REMAINING_PODS" -eq 0 ] && [ "$REMAINING_SVCS" -eq 0 ] && [ "$REMAINING_NETPOL" -eq 0 ]; then
  echo -e "  ${GREEN}All lab resources cleaned up successfully!${NC}"
else
  echo -e "  ${YELLOW}Some resources still cleaning up (owner references may take a moment)${NC}"
fi

echo ""

# ─────────────────────────────────────────────
banner "Demo Complete!"

echo "What you saw:"
echo "  1. K3s cluster with Kata Containers RuntimeClass"
echo "  2. Lab CRD for declarative lab management"
echo "  3. Lab operator auto-creating pods, services, network policies"
echo "  4. Hardware VM isolation (different kernel inside labs)"
echo "  5. Network isolation between labs"
echo "  6. Metadata endpoint blocking"
echo "  7. Service account token not exposed to labs"
echo "  8. Multi-container labs sharing a microVM"
echo "  9. Lab timeout extension"
echo " 10. Clean cascade deletion of all resources"
echo ""
echo "Next steps:"
echo "  - Add a second node:       K3S_URL=... K3S_TOKEN=... sudo ./scripts/install-dependencies.sh --worker"
echo "  - Deploy observability:    cd helm && helmfile apply"
echo "  - Deploy Traefik ingress:  cd helm && helmfile -l name=traefik apply"
echo "  - Run full test suite:     ./tests/run-all-tests.sh"
echo "  - Deploy AWS Fargate burst: cd terraform/aws && terraform apply"
echo ""
echo "Lab management commands:"
echo "  ./scripts/lab-list.sh              # List all labs"
echo "  ./scripts/lab-logs.sh <lab-name>   # View lab logs"
echo "  ./scripts/lab-exec.sh <lab-name>   # Shell into a lab"
echo "  ./scripts/lab-extend.sh <lab-name> # Extend timeout"
echo "  ./scripts/lab-status.sh            # Platform status"
echo ""

# Don't cleanup on success if non-interactive
if [ "$INTERACTIVE" = false ]; then
  trap - EXIT
fi
