#!/usr/bin/env bash
set -euo pipefail

# Generate a scoped kubeconfig for the internal backend team
# This kubeconfig only allows managing Lab resources in the labs namespace

NAMESPACE="labs-system"
SA_NAME="lab-backend"
CLUSTER_NAME="${CLUSTER_NAME:-ephemeral-labs}"
API_SERVER="${API_SERVER:-https://k3s-api.yourdomain.com:6443}"
TOKEN_DURATION="${TOKEN_DURATION:-8760h}"

echo "Generating scoped kubeconfig for backend service account..."

# Create a long-lived token
TOKEN=$(kubectl create token "$SA_NAME" \
  --namespace "$NAMESPACE" \
  --duration "$TOKEN_DURATION")

# Get the cluster CA certificate
CA_CERT=$(kubectl config view --raw --minify --flatten -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')

# Generate kubeconfig
cat <<EOF
apiVersion: v1
kind: Config
clusters:
  - name: ${CLUSTER_NAME}
    cluster:
      server: ${API_SERVER}
      certificate-authority-data: ${CA_CERT}
contexts:
  - name: ${CLUSTER_NAME}-lab-backend
    context:
      cluster: ${CLUSTER_NAME}
      user: lab-backend
      namespace: labs
current-context: ${CLUSTER_NAME}-lab-backend
users:
  - name: lab-backend
    user:
      token: ${TOKEN}
EOF

echo ""
echo "Kubeconfig generated. The backend can use this to:"
echo "  - Create/delete Lab resources in the 'labs' namespace"
echo "  - View pod status and logs"
echo "  - Manage lab secrets and configmaps"
echo ""
echo "Token expires in: ${TOKEN_DURATION}"
