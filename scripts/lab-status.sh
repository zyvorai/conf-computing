#!/usr/bin/env bash
set -euo pipefail

# Display the current status of the ephemeral labs platform
# Usage: ./lab-status.sh [--json]

JSON_OUTPUT=false
[ "${1:-}" = "--json" ] && JSON_OUTPUT=true

echo "=== Ephemeral Labs Platform Status ==="
echo ""

# Cluster nodes
echo "--- Nodes ---"
kubectl get nodes -o wide 2>/dev/null || echo "ERROR: Cannot connect to K3s API"
echo ""

# Active labs
echo "--- Active Labs ---"
LABS=$(kubectl get labs -n labs 2>/dev/null)
if [ -n "$LABS" ]; then
  echo "$LABS"
else
  echo "No active labs"
fi
echo ""

# Lab count by location
echo "--- Lab Distribution ---"
BARE_METAL=$(kubectl get pods -n labs -l labs.ephemeral.io/managed-by=lab-operator \
  --field-selector spec.nodeName!=virtual-fargate -o name 2>/dev/null | wc -l)
FARGATE=$(kubectl get pods -n labs -l labs.ephemeral.io/managed-by=lab-operator \
  --field-selector spec.nodeName=virtual-fargate -o name 2>/dev/null | wc -l)
echo "Bare Metal: $BARE_METAL"
echo "Fargate:    $FARGATE"
echo "Total:      $((BARE_METAL + FARGATE))"
echo ""

# Resource usage
echo "--- Node Resource Usage ---"
kubectl top nodes 2>/dev/null || echo "Metrics server not available"
echo ""

# Resource quotas
echo "--- Labs Namespace Quota ---"
kubectl describe quota -n labs 2>/dev/null | grep -E "(Name|Used|Hard|cpu|memory|pods)" || echo "No quotas"
echo ""

# Operator status
echo "--- Lab Operator ---"
kubectl get deployment -n labs-system lab-operator -o wide 2>/dev/null || echo "Operator not deployed"
echo ""

# Traefik status
echo "--- Traefik Ingress ---"
kubectl get deployment -n traefik traefik -o wide 2>/dev/null || echo "Traefik not deployed"
ROUTE_COUNT=$(kubectl get ingressroutes -n labs -o name 2>/dev/null | wc -l)
echo "Active IngressRoutes: $ROUTE_COUNT"
echo ""

# Virtual kubelet (Fargate)
echo "--- Fargate Burst ---"
VK_NODE=$(kubectl get node virtual-fargate 2>/dev/null)
if [ -n "$VK_NODE" ]; then
  echo "$VK_NODE"
else
  echo "Virtual-kubelet node not registered"
fi
echo ""

# Monitoring
echo "--- Monitoring Stack ---"
kubectl get pods -n monitoring --no-headers 2>/dev/null | awk '{printf "%-50s %s\n", $1, $3}' || echo "Monitoring not deployed"
echo ""

# Expiring soon (within 10 minutes)
echo "--- Labs Expiring Soon (<10 min) ---"
kubectl get labs -n labs -o json 2>/dev/null | \
  jq -r '.items[] |
    select(.status.expiresAt != null) |
    select((.status.expiresAt | fromdateiso8601) - now < 600) |
    "\(.metadata.name) expires at \(.status.expiresAt)"' 2>/dev/null || echo "None"
