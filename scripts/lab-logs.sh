#!/usr/bin/env bash
set -euo pipefail

# Stream or fetch logs from a running lab
# Usage: ./lab-logs.sh <lab-name> [container-name] [--follow] [--previous] [--tail N]

LAB_NAME="${1:-}"
NAMESPACE="${NAMESPACE:-labs}"
CONTAINER=""
FOLLOW=""
PREVIOUS=""
TAIL=""

shift || true

while [ "$#" -gt 0 ]; do
  case "$1" in
    -c|--container) CONTAINER="-c $2"; shift ;;
    -f|--follow) FOLLOW="-f" ;;
    -p|--previous) PREVIOUS="--previous" ;;
    --tail) TAIL="--tail=$2"; shift ;;
    *) CONTAINER="-c $1" ;;
  esac
  shift
done

if [ -z "$LAB_NAME" ]; then
  echo "Usage: $0 <lab-name> [container-name] [--follow] [--previous] [--tail N]"
  echo ""
  echo "Options:"
  echo "  -c, --container NAME   Container name (default: first container)"
  echo "  -f, --follow           Stream logs in real-time"
  echo "  -p, --previous         Show logs from previous container instance"
  echo "      --tail N           Show last N lines"
  echo ""
  echo "Active labs:"
  kubectl get labs -n "$NAMESPACE" -o custom-columns=NAME:.metadata.name,PHASE:.status.phase,CONTAINERS:.spec.containers[*].name 2>/dev/null
  exit 1
fi

# Verify lab exists
if ! kubectl get lab "$LAB_NAME" -n "$NAMESPACE" &>/dev/null; then
  echo "ERROR: Lab '$LAB_NAME' not found"
  exit 1
fi

PHASE=$(kubectl get lab "$LAB_NAME" -n "$NAMESPACE" -o jsonpath='{.status.phase}' 2>/dev/null)
echo "Lab: $LAB_NAME (phase: $PHASE)"

if [ "$PHASE" != "Running" ] && [ -z "$PREVIOUS" ]; then
  echo "WARNING: Lab is not running. Use --previous to see logs from last run."
fi

# Show containers if multiple
CONTAINERS=$(kubectl get pod "$LAB_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.containers[*].name}' 2>/dev/null)
CONTAINER_COUNT=$(echo "$CONTAINERS" | wc -w)
if [ "$CONTAINER_COUNT" -gt 1 ] && [ -z "$CONTAINER" ]; then
  echo "Containers: $CONTAINERS"
  echo "Showing logs from first container. Use -c <name> to specify."
fi

echo "---"
# shellcheck disable=SC2086
kubectl logs "$LAB_NAME" -n "$NAMESPACE" $CONTAINER $FOLLOW $PREVIOUS ${TAIL:-}
