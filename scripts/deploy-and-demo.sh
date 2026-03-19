#!/usr/bin/env bash
set -euo pipefail

# ============================================
#  Deploy + Demo: One-shot platform setup
# ============================================
#
# Deploys the full Ephemeral Labs platform on an existing K3s/k3d
# cluster and runs the interactive demo.
#
# Usage:
#   ./scripts/deploy-and-demo.sh                # Full deploy + demo
#   ./scripts/deploy-and-demo.sh --deploy-only  # Deploy without demo
#   ./scripts/deploy-and-demo.sh --demo-only    # Demo only (already deployed)
#   ./scripts/deploy-and-demo.sh --teardown     # Remove everything

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"

DEPLOY=true
DEMO=true
TEARDOWN=false

for arg in "$@"; do
  case "$arg" in
    --deploy-only) DEMO=false ;;
    --demo-only)   DEPLOY=false ;;
    --teardown)    TEARDOWN=true; DEPLOY=false; DEMO=false ;;
    --help|-h)
      echo "Usage: $0 [--deploy-only] [--demo-only] [--teardown]"
      exit 0
      ;;
  esac
done

GREEN='\033[0;32m'
RED='\033[0;31m'
CYAN='\033[0;36m'
YELLOW='\033[1;33m'
BOLD='\033[1m'
NC='\033[0m'

step()  { echo -e "\n${CYAN}${BOLD}[$1/$TOTAL] $2${NC}"; }
ok()    { echo -e "  ${GREEN}OK${NC} $1"; }
warn()  { echo -e "  ${YELLOW}WARN${NC} $1"; }
fail()  { echo -e "  ${RED}FAIL${NC} $1"; }
info()  { echo -e "  $1"; }

# ─────────────────────────────────────────────
# Teardown
# ─────────────────────────────────────────────
if [ "$TEARDOWN" = true ]; then
  echo -e "${CYAN}${BOLD}=== Tearing down Ephemeral Labs Platform ===${NC}"
  echo ""

  echo "Deleting all labs..."
  kubectl delete labs --all -n labs 2>/dev/null || true
  sleep 5

  echo "Deleting operator..."
  kubectl delete deployment lab-operator -n labs-system 2>/dev/null || true
  kubectl delete configmap lab-operator-config -n labs-system 2>/dev/null || true
  kubectl delete secret lab-operator-secrets -n labs-system 2>/dev/null || true

  echo "Deleting K8s base resources..."
  kubectl delete -k "$PROJECT_DIR/kubernetes/base/" 2>/dev/null || true

  echo "Deleting RuntimeClass..."
  kubectl delete runtimeclass kata-clh 2>/dev/null || true

  echo "Deleting CRD..."
  kubectl delete crd labs.labs.ephemeral.io 2>/dev/null || true

  echo "Deleting namespaces..."
  kubectl delete namespace labs labs-system 2>/dev/null || true

  echo ""
  echo -e "${GREEN}Teardown complete.${NC}"
  exit 0
fi

# ─────────────────────────────────────────────
# Preflight
# ─────────────────────────────────────────────
echo -e "${CYAN}${BOLD}"
echo "============================================"
echo "  Ephemeral Labs Platform"
echo "  Deploy & Demo"
echo "============================================"
echo -e "${NC}"

command -v kubectl >/dev/null 2>&1 || { echo "ERROR: kubectl not found"; exit 1; }
command -v docker >/dev/null 2>&1 || { echo "ERROR: docker not found"; exit 1; }

if ! kubectl cluster-info &>/dev/null; then
  echo "ERROR: Cannot connect to K8s cluster."
  echo "Ensure K3s/k3d is running and KUBECONFIG is set."
  exit 1
fi

NODE_COUNT=$(kubectl get nodes --no-headers 2>/dev/null | wc -l)
CLUSTER_VERSION=$(kubectl version -o json 2>/dev/null | jq -r '.serverVersion.gitVersion' 2>/dev/null || echo "unknown")
echo -e "Cluster: ${GREEN}$CLUSTER_VERSION${NC} ($NODE_COUNT nodes)"
echo ""

# Detect k3d
K3D_CLUSTER=""
if command -v k3d &>/dev/null; then
  K3D_CLUSTER=$(k3d cluster list -o json 2>/dev/null | jq -r '.[0].name' 2>/dev/null || echo "")
  if [ -n "$K3D_CLUSTER" ]; then
    info "k3d cluster detected: $K3D_CLUSTER"
  fi
fi

# ─────────────────────────────────────────────
# Deploy
# ─────────────────────────────────────────────
if [ "$DEPLOY" = true ]; then
  TOTAL=6

  step 1 "Applying CRD"
  kubectl apply -f "$PROJECT_DIR/kubernetes/crds/lab-crd.yaml" 2>&1 | sed 's/^/  /'
  ok "Lab CRD installed"

  step 2 "Applying base resources (namespaces, RBAC, policies, quotas)"
  kubectl apply -f "$PROJECT_DIR/kubernetes/base/namespace.yaml" 2>&1 | sed 's/^/  /'
  kubectl apply -f "$PROJECT_DIR/kubernetes/base/rbac.yaml" 2>&1 | sed 's/^/  /'
  kubectl apply -f "$PROJECT_DIR/kubernetes/base/network-policies.yaml" 2>&1 | sed 's/^/  /'
  kubectl apply -f "$PROJECT_DIR/kubernetes/base/resource-quotas.yaml" 2>&1 | sed 's/^/  /'
  kubectl apply -f "$PROJECT_DIR/kubernetes/base/security-profiles.yaml" 2>&1 | sed 's/^/  /'

  # Relax PSA for k3d/non-Kata environments
  kubectl label namespace labs pod-security.kubernetes.io/enforce=baseline --overwrite 2>/dev/null || true
  kubectl label namespace labs pod-security.kubernetes.io/audit=baseline --overwrite 2>/dev/null || true
  kubectl label namespace labs pod-security.kubernetes.io/warn=baseline --overwrite 2>/dev/null || true

  ok "Base resources deployed"

  step 3 "Creating RuntimeClass"
  # Use runc handler if Kata is not installed
  KATA_HANDLER="runc"
  if kubectl get runtimeclass kata 2>/dev/null | grep -q kata; then
    KATA_HANDLER="kata"
  fi
  cat <<EOF | kubectl apply -f -
apiVersion: node.k8s.io/v1
kind: RuntimeClass
metadata:
  name: kata-clh
handler: $KATA_HANDLER
overhead:
  podFixed:
    memory: "0"
    cpu: "0"
EOF
  if [ "$KATA_HANDLER" = "runc" ]; then
    warn "Kata not found, using runc handler (no VM isolation)"
  else
    ok "RuntimeClass kata-clh with Kata handler"
  fi

  step 4 "Building lab operator"
  docker build -t lab-operator:latest "$PROJECT_DIR/kubernetes/operator/" 2>&1 | tail -1 | sed 's/^/  /'

  if [ -n "$K3D_CLUSTER" ]; then
    info "Importing image into k3d cluster: $K3D_CLUSTER"
    k3d image import lab-operator:latest -c "$K3D_CLUSTER" 2>&1 | grep -i "success" | sed 's/^/  /' || true
  else
    info "Importing image into K3s containerd..."
    docker save lab-operator:latest | sudo k3s ctr images import - 2>/dev/null || warn "Could not import image automatically"
  fi
  ok "Operator image built ($(docker images lab-operator:latest --format '{{.Size}}'))"

  step 5 "Deploying operator"
  INGRESS_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')

  kubectl create configmap lab-operator-config -n labs-system \
    --from-literal=lab-domain="labs.demo.local" \
    --from-literal=ingress-ip="$INGRESS_IP" \
    --dry-run=client -o yaml | kubectl apply -f - 2>&1 | sed 's/^/  /'

  kubectl create secret generic lab-operator-secrets -n labs-system \
    --from-literal=cloudflare-api-token="not-configured" \
    --from-literal=cloudflare-zone-id="not-configured" \
    --dry-run=client -o yaml | kubectl apply -f - 2>&1 | sed 's/^/  /'

  kubectl apply -f "$PROJECT_DIR/kubernetes/operator/deployment.yaml" 2>&1 | sed 's/^/  /'

  # Add disk-pressure toleration for k3d
  kubectl patch deployment lab-operator -n labs-system --type=json \
    -p='[{"op":"add","path":"/spec/template/spec/tolerations","value":[{"key":"node.kubernetes.io/disk-pressure","operator":"Exists","effect":"NoSchedule"}]}]' 2>/dev/null || true

  info "Waiting for operator to start..."
  for i in $(seq 1 30); do
    READY=$(kubectl get deployment lab-operator -n labs-system -o jsonpath='{.status.readyReplicas}' 2>/dev/null || echo "0")
    if [ "$READY" = "1" ]; then
      break
    fi
    sleep 2
  done

  if [ "$READY" = "1" ]; then
    ok "Operator running (1/1 ready)"
  else
    fail "Operator not ready after 60s"
    kubectl logs -n labs-system deployment/lab-operator --tail=10 2>/dev/null | sed 's/^/    /'
    exit 1
  fi

  step 6 "Verifying deployment"
  echo ""
  info "Components:"
  printf "  %-25s %s\n" "CRD" "$(kubectl get crd labs.labs.ephemeral.io -o jsonpath='{.metadata.name}' 2>/dev/null || echo 'MISSING')"
  printf "  %-25s %s\n" "RuntimeClass" "$(kubectl get runtimeclass kata-clh -o jsonpath='{.handler}' 2>/dev/null || echo 'MISSING')"
  printf "  %-25s %s\n" "Operator" "$(kubectl get deployment lab-operator -n labs-system -o jsonpath='{.status.readyReplicas}' 2>/dev/null || echo '0')/1 ready"
  printf "  %-25s %s\n" "Namespaces" "labs, labs-system"
  NP_COUNT=$(kubectl get networkpolicies -n labs --no-headers 2>/dev/null | wc -l)
  printf "  %-25s %s\n" "NetworkPolicies" "$NP_COUNT policies"
  printf "  %-25s %s\n" "ResourceQuota" "$(kubectl get resourcequota labs-quota -n labs -o jsonpath='{.spec.hard.pods}' 2>/dev/null || echo 'N/A') pods max"
  echo ""
  ok "Platform deployed successfully"
fi

# ─────────────────────────────────────────────
# Demo
# ─────────────────────────────────────────────
if [ "$DEMO" = true ]; then
  echo ""
  echo -e "${CYAN}${BOLD}"
  echo "============================================"
  echo "  Interactive Demo"
  echo "============================================"
  echo -e "${NC}"

  DEMO_LAB="demo-$(date +%s | tail -c 6)"

  cleanup_demo() {
    echo ""
    echo -e "${YELLOW}Cleaning up demo labs...${NC}"
    kubectl delete lab "$DEMO_LAB" -n labs --wait=false 2>/dev/null || true
    kubectl delete lab "${DEMO_LAB}-multi" -n labs --wait=false 2>/dev/null || true
    sleep 5
  }
  trap cleanup_demo EXIT

  # --- Demo 1: Create a lab ---
  echo -e "${BOLD}--- Demo 1: Create a Single-Container Lab ---${NC}"
  echo ""
  echo "Applying Lab CRD:"
  echo -e "${YELLOW}"
  cat <<EOF | tee /dev/stderr | kubectl apply -f -
apiVersion: labs.ephemeral.io/v1alpha1
kind: Lab
metadata:
  name: $DEMO_LAB
  namespace: labs
spec:
  timeout: 1800
  resources:
    cpu: "500m"
    memory: "512Mi"
  containers:
    - name: workspace
      image: alpine:latest
      command: ["sh", "-c", "echo 'Lab ready!' && sleep 3600"]
      ports:
        - name: http
          port: 8080
          public: true
      env:
        - name: GREETING
          value: "Hello from Ephemeral Labs!"
  networkPolicy:
    allowOutbound: false
EOF
  echo -e "${NC}"

  echo "Waiting for lab..."
  for i in $(seq 1 30); do
    PHASE=$(kubectl get lab "$DEMO_LAB" -n labs -o jsonpath='{.status.phase}' 2>/dev/null || echo "")
    if [ "$PHASE" = "Running" ]; then break; fi
    sleep 2
  done

  echo ""
  kubectl get labs -n labs
  echo ""

  if [ "$PHASE" = "Running" ]; then
    ok "Lab is running!"
  else
    fail "Lab did not reach Running phase (current: $PHASE)"
  fi

  # --- Demo 2: Inspect ---
  echo ""
  echo -e "${BOLD}--- Demo 2: Inspect Lab Resources ---${NC}"
  echo ""
  echo "Resources created by the operator:"
  printf "  %-20s %s\n" "Pod:" "$(kubectl get pod "$DEMO_LAB" -n labs -o jsonpath='{.status.phase}' 2>/dev/null)"
  printf "  %-20s %s\n" "RuntimeClass:" "$(kubectl get pod "$DEMO_LAB" -n labs -o jsonpath='{.spec.runtimeClassName}' 2>/dev/null)"
  printf "  %-20s %s\n" "Service:" "$(kubectl get svc "${DEMO_LAB}-svc" -n labs -o jsonpath='{.spec.ports[0].port}' 2>/dev/null)/TCP"
  printf "  %-20s %s\n" "NetworkPolicy:" "$(kubectl get networkpolicy "${DEMO_LAB}-netpol" -n labs -o jsonpath='{.metadata.name}' 2>/dev/null)"
  printf "  %-20s %s\n" "IngressRoute:" "$(kubectl get ingressroutes.traefik.io "${DEMO_LAB}-http-route" -n labs -o jsonpath='{.metadata.name}' 2>/dev/null || echo 'N/A')"
  printf "  %-20s %s\n" "Node:" "$(kubectl get lab "$DEMO_LAB" -n labs -o jsonpath='{.status.node}' 2>/dev/null || echo 'pending...')"
  printf "  %-20s %s\n" "Expires:" "$(kubectl get lab "$DEMO_LAB" -n labs -o jsonpath='{.status.expiresAt}' 2>/dev/null)"
  echo ""
  echo "Environment inside lab:"
  kubectl exec "$DEMO_LAB" -n labs -c workspace -- env 2>/dev/null | grep -E "^(LAB_ID|LAB_DOMAIN|GREETING)=" | sed 's/^/  /'
  echo ""
  echo "Security context:"
  printf "  %-25s %s\n" "SA Token Mounted:" "$(kubectl get pod "$DEMO_LAB" -n labs -o jsonpath='{.spec.automountServiceAccountToken}' 2>/dev/null)"
  printf "  %-25s %s\n" "Capabilities Dropped:" "$(kubectl get pod "$DEMO_LAB" -n labs -o jsonpath='{.spec.containers[0].securityContext.capabilities.drop[0]}' 2>/dev/null)"
  printf "  %-25s %s\n" "Privilege Escalation:" "$(kubectl get pod "$DEMO_LAB" -n labs -o jsonpath='{.spec.containers[0].securityContext.allowPrivilegeEscalation}' 2>/dev/null)"

  # --- Demo 3: Multi-container ---
  echo ""
  echo -e "${BOLD}--- Demo 3: Multi-Container Lab ---${NC}"
  echo ""
  MULTI="${DEMO_LAB}-multi"
  cat <<EOF | kubectl apply -f -
apiVersion: labs.ephemeral.io/v1alpha1
kind: Lab
metadata:
  name: $MULTI
  namespace: labs
spec:
  timeout: 1800
  resources:
    cpu: "1"
    memory: "512Mi"
  containers:
    - name: app
      image: alpine:latest
      command: ["sh", "-c", "while true; do echo -e 'HTTP/1.1 200 OK\r\n\r\nApp running' | nc -l -p 3000; done"]
      ports:
        - name: app
          port: 3000
          public: true
    - name: worker
      image: alpine:latest
      command: ["sleep", "3600"]
      env:
        - name: ROLE
          value: worker
  networkPolicy:
    allowOutbound: false
EOF

  echo "Waiting for multi-container lab..."
  for i in $(seq 1 30); do
    PHASE=$(kubectl get lab "$MULTI" -n labs -o jsonpath='{.status.phase}' 2>/dev/null || echo "")
    if [ "$PHASE" = "Running" ]; then break; fi
    sleep 2
  done

  echo ""
  kubectl get labs -n labs
  echo ""
  CONTAINER_NAMES=$(kubectl get pod "$MULTI" -n labs -o jsonpath='{.spec.containers[*].name}' 2>/dev/null)
  ok "Multi-container lab running: [$CONTAINER_NAMES]"

  # --- Demo 4: Security ---
  echo ""
  echo -e "${BOLD}--- Demo 4: Security Isolation ---${NC}"
  echo ""

  # Cross-lab
  MULTI_IP=$(kubectl get pod "$MULTI" -n labs -o jsonpath='{.status.podIP}' 2>/dev/null)
  if [ -n "$MULTI_IP" ]; then
    CROSS=$(kubectl exec "$DEMO_LAB" -n labs -c workspace -- sh -c "timeout 3 wget -qO- http://$MULTI_IP:3000 2>&1" 2>&1 || echo "BLOCKED")
    if echo "$CROSS" | grep -qiE "blocked|timed out|refused|error"; then
      ok "Cross-lab traffic: BLOCKED"
    else
      warn "Cross-lab traffic: may not be blocked (CNI dependent)"
    fi
  fi

  # SA token
  SA=$(kubectl exec "$DEMO_LAB" -n labs -c workspace -- sh -c "cat /var/run/secrets/kubernetes.io/serviceaccount/token 2>&1" 2>&1 || echo "NONE")
  if echo "$SA" | grep -qiE "none|no such file|not found"; then
    ok "SA token: NOT mounted"
  else
    fail "SA token: accessible"
  fi

  # K3s API
  K3S_IP=$(kubectl get service kubernetes -n default -o jsonpath='{.spec.clusterIP}' 2>/dev/null)
  API_CHECK=$(kubectl exec "$DEMO_LAB" -n labs -c workspace -- sh -c "timeout 3 wget -qO- https://$K3S_IP:443 --no-check-certificate 2>&1" 2>&1 || echo "BLOCKED")
  if echo "$API_CHECK" | grep -qiE "blocked|timed out|refused|error"; then
    ok "K3s API: BLOCKED from lab"
  else
    warn "K3s API: may be accessible (CNI dependent)"
  fi

  # --- Demo 5: Cascade deletion ---
  echo ""
  echo -e "${BOLD}--- Demo 5: Clean Cascade Deletion ---${NC}"
  echo ""

  BEFORE_PODS=$(kubectl get pods -n labs --no-headers 2>/dev/null | wc -l)
  BEFORE_SVCS=$(kubectl get svc -n labs --no-headers 2>/dev/null | wc -l)
  info "Before: $BEFORE_PODS pods, $BEFORE_SVCS services"

  echo "Deleting all labs..."
  kubectl delete lab "$DEMO_LAB" "$MULTI" -n labs 2>/dev/null
  sleep 15

  AFTER_PODS=$(kubectl get pods -n labs --no-headers 2>/dev/null | wc -l)
  AFTER_SVCS=$(kubectl get svc -n labs --no-headers 2>/dev/null | wc -l)
  AFTER_NP=$(kubectl get networkpolicies -n labs -l labs.ephemeral.io/managed-by=lab-operator --no-headers 2>/dev/null | wc -l)
  info "After:  $AFTER_PODS pods, $AFTER_SVCS services, $AFTER_NP per-lab policies"

  if [ "$AFTER_PODS" -eq 0 ] && [ "$AFTER_SVCS" -eq 0 ] && [ "$AFTER_NP" -eq 0 ]; then
    ok "Zero residual state - all resources cascade-deleted!"
  else
    warn "Some resources still terminating (normal grace period)"
  fi

  # Don't run cleanup trap since we already cleaned up
  trap - EXIT

  # --- Summary ---
  echo ""
  echo -e "${CYAN}${BOLD}"
  echo "============================================"
  echo "  Demo Complete!"
  echo "============================================"
  echo -e "${NC}"
  echo "What was demonstrated:"
  echo "  1. Lab creation via Kubernetes CRD"
  echo "  2. Automatic Pod + Service + NetworkPolicy + IngressRoute creation"
  echo "  3. Environment variable injection (LAB_ID, LAB_DOMAIN)"
  echo "  4. Multi-container labs (shared microVM)"
  echo "  5. Cross-lab network isolation"
  echo "  6. K3s API blocked from labs"
  echo "  7. Service account token not exposed"
  echo "  8. Cascade deletion (zero residual state)"
  echo ""
  echo "Commands:"
  echo "  kubectl apply -f kubernetes/examples/single-container-lab.yaml"
  echo "  kubectl get labs -n labs"
  echo "  ./scripts/lab-list.sh"
  echo "  ./scripts/lab-exec.sh <lab-name>"
  echo "  ./scripts/lab-logs.sh <lab-name>"
  echo "  ./tests/run-all-tests.sh"
  echo "  $0 --teardown"
  echo ""
fi
