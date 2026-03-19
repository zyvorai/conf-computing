#!/usr/bin/env bash
set -euo pipefail

# Extend a running lab's timeout
# Usage: ./lab-extend.sh <lab-name> [additional-seconds]
#
# Example:
#   ./lab-extend.sh my-lab-abc123         # extend by 1 hour (default)
#   ./lab-extend.sh my-lab-abc123 7200    # extend by 2 hours

LAB_NAME="${1:-}"
EXTEND_SECONDS="${2:-3600}"
NAMESPACE="${NAMESPACE:-labs}"

if [ -z "$LAB_NAME" ]; then
  echo "Usage: $0 <lab-name> [additional-seconds]"
  echo ""
  echo "Active labs:"
  kubectl get labs -n "$NAMESPACE" -o custom-columns=NAME:.metadata.name,PHASE:.status.phase,EXPIRES:.status.expiresAt
  exit 1
fi

# Verify lab exists
if ! kubectl get lab "$LAB_NAME" -n "$NAMESPACE" &>/dev/null; then
  echo "ERROR: Lab '$LAB_NAME' not found in namespace '$NAMESPACE'"
  exit 1
fi

# Get current expiration
CURRENT_EXPIRES=$(kubectl get lab "$LAB_NAME" -n "$NAMESPACE" -o jsonpath='{.status.expiresAt}')
CURRENT_PHASE=$(kubectl get lab "$LAB_NAME" -n "$NAMESPACE" -o jsonpath='{.status.phase}')

if [ "$CURRENT_PHASE" != "Running" ]; then
  echo "ERROR: Lab is not running (current phase: $CURRENT_PHASE)"
  exit 1
fi

echo "Lab: $LAB_NAME"
echo "Current expiration: $CURRENT_EXPIRES"

# Calculate new expiration
if command -v python3 &>/dev/null; then
  NEW_EXPIRES=$(python3 -c "
import datetime
current = datetime.datetime.fromisoformat('${CURRENT_EXPIRES}'.replace('Z', '+00:00'))
new = current + datetime.timedelta(seconds=${EXTEND_SECONDS})
print(new.isoformat())
")
elif command -v date &>/dev/null; then
  # GNU date
  CURRENT_EPOCH=$(date -d "$CURRENT_EXPIRES" +%s 2>/dev/null || date -j -f "%Y-%m-%dT%H:%M:%S" "$CURRENT_EXPIRES" +%s 2>/dev/null)
  NEW_EPOCH=$((CURRENT_EPOCH + EXTEND_SECONDS))
  NEW_EXPIRES=$(date -u -d "@$NEW_EPOCH" +"%Y-%m-%dT%H:%M:%S+00:00" 2>/dev/null || date -u -r "$NEW_EPOCH" +"%Y-%m-%dT%H:%M:%S+00:00")
else
  echo "ERROR: Neither python3 nor GNU date available"
  exit 1
fi

echo "New expiration: $NEW_EXPIRES"
echo "Extension: ${EXTEND_SECONDS}s ($(( EXTEND_SECONDS / 60 ))m)"

# Patch the lab status
kubectl patch lab "$LAB_NAME" -n "$NAMESPACE" --type merge --subresource status -p \
  "{\"status\": {\"expiresAt\": \"${NEW_EXPIRES}\"}}"

echo ""
echo "Lab '$LAB_NAME' extended successfully."
echo "New expiration: $NEW_EXPIRES"
