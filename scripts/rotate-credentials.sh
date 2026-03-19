#!/usr/bin/env bash
set -euo pipefail

# Credential rotation script
# Usage: ./rotate-credentials.sh [ecr|cloudflare|backend-token|all]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ACTION="${1:-help}"

rotate_ecr() {
  echo "=== Rotating ECR Credentials ==="
  echo "Running ECR token refresh on all nodes..."

  # If Ansible is available, use it
  if command -v ansible-playbook &>/dev/null; then
    cd "$SCRIPT_DIR/../ansible"
    ansible-playbook -i inventory/hosts playbooks/site.yml --tags ecr
  else
    echo "Ansible not available. SSH to each node and run:"
    echo "  /usr/local/bin/refresh-ecr-token.sh"
  fi
  echo "ECR credentials rotated."
}

rotate_cloudflare() {
  echo "=== Rotating Cloudflare API Token ==="
  echo ""
  echo "Steps:"
  echo "1. Generate a new API token in Cloudflare dashboard"
  echo "2. Run the following commands with the new token:"
  echo ""

  read -rp "Enter new Cloudflare API token: " NEW_CF_TOKEN
  read -rp "Enter Cloudflare Zone ID: " CF_ZONE_ID
  read -rp "Enter Cloudflare email: " CF_EMAIL

  echo ""
  echo "Updating Traefik secret..."
  kubectl create secret generic traefik-cloudflare -n traefik \
    --from-literal=email="$CF_EMAIL" \
    --from-literal=api-token="$NEW_CF_TOKEN" \
    --dry-run=client -o yaml | kubectl apply -f -

  echo "Updating lab operator secret..."
  kubectl create secret generic lab-operator-secrets -n labs-system \
    --from-literal=cloudflare-api-token="$NEW_CF_TOKEN" \
    --from-literal=cloudflare-zone-id="$CF_ZONE_ID" \
    --dry-run=client -o yaml | kubectl apply -f -

  echo "Restarting affected deployments..."
  kubectl rollout restart deployment traefik -n traefik
  kubectl rollout restart deployment lab-operator -n labs-system

  echo "Cloudflare credentials rotated."
}

rotate_backend_token() {
  echo "=== Rotating Backend Kubeconfig Token ==="
  echo ""

  API_SERVER="${API_SERVER:-https://$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}'):6443}"
  export API_SERVER

  echo "Generating new scoped kubeconfig..."
  bash "$SCRIPT_DIR/generate-backend-kubeconfig.sh" > "$SCRIPT_DIR/../backend-kubeconfig-$(date +%Y%m%d).yaml"

  echo ""
  echo "New kubeconfig saved to: backend-kubeconfig-$(date +%Y%m%d).yaml"
  echo "Distribute this to the internal backend team."
  echo "The old token will continue to work until it expires."
}

case "$ACTION" in
  ecr)
    rotate_ecr
    ;;
  cloudflare)
    rotate_cloudflare
    ;;
  backend-token)
    rotate_backend_token
    ;;
  all)
    rotate_ecr
    echo ""
    rotate_cloudflare
    echo ""
    rotate_backend_token
    ;;
  help|*)
    echo "Usage: $0 [ecr|cloudflare|backend-token|all]"
    echo ""
    echo "  ecr            - Refresh ECR pull credentials on all nodes"
    echo "  cloudflare     - Rotate Cloudflare API token (interactive)"
    echo "  backend-token  - Generate new scoped kubeconfig for backend"
    echo "  all            - Rotate all credentials"
    ;;
esac
