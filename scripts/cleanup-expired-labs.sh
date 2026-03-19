#!/usr/bin/env bash
set -euo pipefail

# Cleanup script for expired labs that weren't caught by the operator
# Run as a CronJob or manually for disaster recovery

NAMESPACE="${NAMESPACE:-labs}"
DRY_RUN="${DRY_RUN:-false}"

echo "Checking for expired labs in namespace: ${NAMESPACE}"

EXPIRED_LABS=$(kubectl get labs -n "$NAMESPACE" -o json | \
  jq -r '.items[] |
    select(.status.expiresAt != null) |
    select((.status.expiresAt | fromdateiso8601) < now) |
    select(.status.phase != "Destroying" and .status.phase != "Destroyed") |
    .metadata.name')

if [ -z "$EXPIRED_LABS" ]; then
  echo "No expired labs found."
  exit 0
fi

echo "Found expired labs:"
echo "$EXPIRED_LABS"

for lab in $EXPIRED_LABS; do
  if [ "$DRY_RUN" = "true" ]; then
    echo "[DRY RUN] Would delete lab: $lab"
  else
    echo "Deleting expired lab: $lab"
    kubectl delete lab "$lab" -n "$NAMESPACE" --wait=false
  fi
done

# Also clean up orphaned resources (pods without Lab owner)
echo ""
echo "Checking for orphaned lab resources..."

ORPHANED_PODS=$(kubectl get pods -n "$NAMESPACE" \
  -l "labs.ephemeral.io/managed-by=lab-operator" \
  -o json | jq -r '.items[] |
    select(.metadata.ownerReferences == null or (.metadata.ownerReferences | length == 0)) |
    .metadata.name')

if [ -n "$ORPHANED_PODS" ]; then
  echo "Found orphaned pods:"
  echo "$ORPHANED_PODS"
  for pod in $ORPHANED_PODS; do
    if [ "$DRY_RUN" = "true" ]; then
      echo "[DRY RUN] Would delete orphaned pod: $pod"
    else
      echo "Deleting orphaned pod: $pod"
      kubectl delete pod "$pod" -n "$NAMESPACE" --grace-period=30
    fi
  done
fi

echo "Cleanup complete."
