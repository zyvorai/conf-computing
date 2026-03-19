#!/usr/bin/env bash
set -euo pipefail

# Full bare metal setup script - runs Ansible and deploys K8s resources
# Usage: ./setup-bare-metal.sh [--skip-ansible] [--skip-k8s] [--skip-helm]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"

SKIP_ANSIBLE=false
SKIP_K8S=false
SKIP_HELM=false

for arg in "$@"; do
  case $arg in
    --skip-ansible) SKIP_ANSIBLE=true ;;
    --skip-k8s)     SKIP_K8S=true ;;
    --skip-helm)    SKIP_HELM=true ;;
    --help|-h)
      echo "Usage: $0 [--skip-ansible] [--skip-k8s] [--skip-helm]"
      exit 0
      ;;
  esac
done

echo "=== Ephemeral Labs Platform Setup ==="
echo ""

# Preflight checks
command -v ansible-playbook >/dev/null 2>&1 || { echo "ERROR: ansible-playbook not found"; exit 1; }
command -v kubectl >/dev/null 2>&1 || { echo "ERROR: kubectl not found"; exit 1; }
command -v helm >/dev/null 2>&1 || { echo "ERROR: helm not found"; exit 1; }
command -v helmfile >/dev/null 2>&1 || { echo "ERROR: helmfile not found"; exit 1; }

if [ ! -f "$PROJECT_DIR/ansible/inventory/hosts" ]; then
  echo "ERROR: ansible/inventory/hosts not found"
  echo "Copy ansible/inventory/hosts.example and update with your server IPs"
  exit 1
fi

# Step 1: Ansible provisioning
if [ "$SKIP_ANSIBLE" = false ]; then
  echo ""
  echo "=== Step 1/4: Provisioning bare metal servers ==="
  cd "$PROJECT_DIR/ansible"
  ansible-playbook -i inventory/hosts playbooks/site.yml
  echo "Bare metal provisioning complete."
else
  echo "=== Skipping Ansible provisioning ==="
fi

# Step 2: Verify K3s cluster
echo ""
echo "=== Step 2/4: Verifying K3s cluster ==="
export KUBECONFIG="$PROJECT_DIR/ansible/kubeconfig"

if [ ! -f "$KUBECONFIG" ]; then
  echo "ERROR: kubeconfig not found at $KUBECONFIG"
  echo "Ansible should have generated this. Check K3s server setup."
  exit 1
fi

echo "Waiting for all nodes to be Ready..."
kubectl wait --for=condition=Ready nodes --all --timeout=300s
echo "All nodes ready:"
kubectl get nodes -o wide
echo ""

# Step 3: Deploy K8s base resources
if [ "$SKIP_K8S" = false ]; then
  echo ""
  echo "=== Step 3/4: Deploying Kubernetes resources ==="

  echo "Applying CRDs and base resources..."
  kubectl apply -k "$PROJECT_DIR/kubernetes/base/"

  echo "Labeling bare metal nodes..."
  for node in $(kubectl get nodes -o jsonpath='{.items[*].metadata.name}' | tr ' ' '\n' | grep -v virtual); do
    kubectl label node "$node" node.kubernetes.io/type=bare-metal --overwrite
  done

  echo "Building and deploying lab operator..."
  cd "$PROJECT_DIR/kubernetes/operator"
  if command -v docker >/dev/null 2>&1; then
    docker build -t lab-operator:latest .
    # For bare metal: import image into K3s containerd
    docker save lab-operator:latest | ssh "$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')" sudo k3s ctr images import -
  else
    echo "WARNING: Docker not available, skipping operator build."
    echo "Build the operator image manually and update deployment.yaml"
  fi
  kubectl apply -f deployment.yaml

  echo "K8s resources deployed."
else
  echo "=== Skipping K8s resource deployment ==="
fi

# Step 4: Deploy Helm charts
if [ "$SKIP_HELM" = false ]; then
  echo ""
  echo "=== Step 4/4: Deploying Helm charts ==="
  cd "$PROJECT_DIR/helm"

  echo "Creating required secrets..."
  echo ""
  echo "NOTE: You need to create these secrets manually:"
  echo "  kubectl create secret generic traefik-cloudflare -n traefik \\"
  echo "    --from-literal=email=admin@yourdomain.com \\"
  echo "    --from-literal=api-token=YOUR_CF_TOKEN"
  echo ""
  echo "  kubectl create secret generic lab-operator-secrets -n labs-system \\"
  echo "    --from-literal=cloudflare-api-token=YOUR_CF_TOKEN \\"
  echo "    --from-literal=cloudflare-zone-id=YOUR_ZONE_ID"
  echo ""

  helmfile apply

  echo "Helm charts deployed."
else
  echo "=== Skipping Helm deployment ==="
fi

echo ""
echo "=== Setup Complete ==="
echo ""
echo "Next steps:"
echo "  1. Create Cloudflare secrets (see above)"
echo "  2. Generate backend kubeconfig: ./scripts/generate-backend-kubeconfig.sh"
echo "  3. Test with: kubectl apply -f kubernetes/examples/single-container-lab.yaml"
echo ""
echo "Kubeconfig: $KUBECONFIG"
echo "Grafana:    kubectl port-forward -n monitoring svc/kube-prometheus-stack-grafana 3000:80"
