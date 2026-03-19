#!/usr/bin/env bash
set -euo pipefail

# Execute a command inside a running lab
# Usage: ./lab-exec.sh <lab-name> [container-name] [-- command]

LAB_NAME="${1:-}"
NAMESPACE="${NAMESPACE:-labs}"

if [ -z "$LAB_NAME" ]; then
  echo "Usage: $0 <lab-name> [container-name] [-- command]"
  echo ""
  echo "Examples:"
  echo "  $0 my-lab                    # interactive shell"
  echo "  $0 my-lab -- ls /tmp         # run a command"
  echo "  $0 my-lab db -- psql -U postgres  # exec in specific container"
  echo ""
  echo "Active labs:"
  kubectl get labs -n "$NAMESPACE" -o custom-columns=NAME:.metadata.name,PHASE:.status.phase 2>/dev/null
  exit 1
fi

shift

# Check if lab is running
PHASE=$(kubectl get lab "$LAB_NAME" -n "$NAMESPACE" -o jsonpath='{.status.phase}' 2>/dev/null)
if [ "$PHASE" != "Running" ]; then
  echo "ERROR: Lab '$LAB_NAME' is not running (phase: $PHASE)"
  exit 1
fi

CONTAINER=""
CMD=("sh")

# Parse args
if [ "$#" -gt 0 ] && [ "$1" != "--" ]; then
  # First non-'--' arg could be container name
  CONTAINERS=$(kubectl get pod "$LAB_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.containers[*].name}' 2>/dev/null)
  if echo "$CONTAINERS" | grep -qw "$1"; then
    CONTAINER="-c $1"
    shift
  fi
fi

if [ "$#" -gt 0 ]; then
  if [ "$1" = "--" ]; then
    shift
  fi
  CMD=("$@")
fi

echo "Lab: $LAB_NAME | Container: ${CONTAINER:-(default)}"
echo "Command: ${CMD[*]}"
echo "---"

# shellcheck disable=SC2086
exec kubectl exec -it "$LAB_NAME" -n "$NAMESPACE" $CONTAINER -- "${CMD[@]}"
