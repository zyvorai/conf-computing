#!/usr/bin/env bash
set -euo pipefail

# Terraform deployment wrapper with safety checks
# Usage: ./deploy-terraform.sh [plan|apply|destroy]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TF_DIR="$SCRIPT_DIR/../terraform/aws"
ACTION="${1:-plan}"

# Verify prerequisites
command -v terraform >/dev/null 2>&1 || { echo "ERROR: terraform not found"; exit 1; }

if [ ! -f "$TF_DIR/terraform.tfvars" ] && [ "$ACTION" != "plan" ]; then
  echo "ERROR: terraform.tfvars not found"
  echo "Copy terraform.tfvars.example and fill in your values"
  exit 1
fi

# Check AWS credentials
if [ -z "${AWS_ACCESS_KEY_ID:-}" ] && [ ! -f "${AWS_SHARED_CREDENTIALS_FILE:-$HOME/.aws/credentials}" ]; then
  echo "ERROR: AWS credentials not configured"
  echo "Set AWS_ACCESS_KEY_ID/AWS_SECRET_ACCESS_KEY or configure ~/.aws/credentials"
  exit 1
fi

cd "$TF_DIR"

case "$ACTION" in
  init)
    echo "=== Terraform Init ==="
    terraform init
    ;;
  plan)
    echo "=== Terraform Plan ==="
    terraform init -backend=false 2>/dev/null || terraform init
    terraform plan -out=tfplan
    echo ""
    echo "To apply: $0 apply"
    ;;
  apply)
    echo "=== Terraform Apply ==="
    if [ -f tfplan ]; then
      echo "Applying saved plan..."
      terraform apply tfplan
      rm -f tfplan
    else
      echo "No saved plan found. Running plan first..."
      terraform plan -out=tfplan
      echo ""
      read -rp "Apply this plan? (yes/no): " CONFIRM
      if [ "$CONFIRM" = "yes" ]; then
        terraform apply tfplan
        rm -f tfplan
      else
        echo "Aborted."
        rm -f tfplan
        exit 0
      fi
    fi
    ;;
  destroy)
    echo "=== Terraform Destroy ==="
    echo ""
    echo "WARNING: This will destroy ALL AWS infrastructure!"
    echo "Resources to be destroyed:"
    terraform plan -destroy -no-color | grep -E "^  #" | head -20
    echo ""
    read -rp "Type 'destroy' to confirm: " CONFIRM
    if [ "$CONFIRM" = "destroy" ]; then
      terraform destroy -auto-approve
    else
      echo "Aborted."
      exit 0
    fi
    ;;
  output)
    echo "=== Terraform Outputs ==="
    terraform output
    ;;
  *)
    echo "Usage: $0 [init|plan|apply|destroy|output]"
    exit 1
    ;;
esac
