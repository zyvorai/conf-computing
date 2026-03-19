#!/usr/bin/env bash
set -euo pipefail

# Cluster backup script
# Backs up: etcd snapshots, K8s resources, configs
# Usage: ./backup-cluster.sh [backup-dir]

BACKUP_DIR="${1:-/tmp/ephemeral-labs-backup-$(date +%Y%m%d-%H%M%S)}"
MASTER_NODE="${MASTER_NODE:-}"

mkdir -p "$BACKUP_DIR"

echo "=== Ephemeral Labs Cluster Backup ==="
echo "Backup directory: $BACKUP_DIR"
echo ""

# 1. Export K8s resources
echo "--- Exporting Kubernetes resources ---"
mkdir -p "$BACKUP_DIR/kubernetes"

for resource in labs networkpolicies services configmaps secrets; do
  echo "  Exporting $resource from labs namespace..."
  kubectl get "$resource" -n labs -o yaml > "$BACKUP_DIR/kubernetes/labs-$resource.yaml" 2>/dev/null || true
done

echo "  Exporting CRDs..."
kubectl get crd labs.labs.ephemeral.io -o yaml > "$BACKUP_DIR/kubernetes/lab-crd.yaml" 2>/dev/null || true

echo "  Exporting RBAC..."
kubectl get roles,rolebindings -n labs -o yaml > "$BACKUP_DIR/kubernetes/labs-rbac.yaml" 2>/dev/null || true
kubectl get roles,rolebindings -n labs-system -o yaml > "$BACKUP_DIR/kubernetes/labs-system-rbac.yaml" 2>/dev/null || true
kubectl get clusterroles,clusterrolebindings -l labs.ephemeral.io/managed-by=lab-operator -o yaml > "$BACKUP_DIR/kubernetes/cluster-rbac.yaml" 2>/dev/null || true

echo "  Exporting namespaces..."
kubectl get namespace labs labs-system -o yaml > "$BACKUP_DIR/kubernetes/namespaces.yaml" 2>/dev/null || true

echo "  Exporting RuntimeClass..."
kubectl get runtimeclass -o yaml > "$BACKUP_DIR/kubernetes/runtimeclasses.yaml" 2>/dev/null || true

echo "  Exporting Helm releases..."
helm list -A -o yaml > "$BACKUP_DIR/kubernetes/helm-releases.yaml" 2>/dev/null || true

# 2. Export monitoring config
echo ""
echo "--- Exporting monitoring configuration ---"
mkdir -p "$BACKUP_DIR/monitoring"
kubectl get prometheusrules -n monitoring -o yaml > "$BACKUP_DIR/monitoring/prometheus-rules.yaml" 2>/dev/null || true
kubectl get configmaps -n monitoring -l grafana_dashboard=1 -o yaml > "$BACKUP_DIR/monitoring/grafana-dashboards.yaml" 2>/dev/null || true

# 3. K3s etcd snapshot (if we can SSH to master)
echo ""
echo "--- K3s etcd snapshot ---"
if [ -n "$MASTER_NODE" ]; then
  echo "  Creating etcd snapshot on $MASTER_NODE..."
  ssh "$MASTER_NODE" "sudo k3s etcd-snapshot save --name backup-$(date +%Y%m%d)"
  echo "  Downloading snapshot..."
  SNAPSHOT_NAME=$(ssh "$MASTER_NODE" "ls -t /var/lib/rancher/k3s/server/db/snapshots/ | head -1")
  scp "$MASTER_NODE:/var/lib/rancher/k3s/server/db/snapshots/$SNAPSHOT_NAME" "$BACKUP_DIR/etcd-snapshot"
  echo "  etcd snapshot saved."
else
  echo "  MASTER_NODE not set. To include etcd snapshot:"
  echo "  MASTER_NODE=user@node1 $0 $BACKUP_DIR"
  echo "  Skipping etcd backup."
fi

# 4. Create archive
echo ""
echo "--- Creating backup archive ---"
ARCHIVE="${BACKUP_DIR}.tar.gz"
tar czf "$ARCHIVE" -C "$(dirname "$BACKUP_DIR")" "$(basename "$BACKUP_DIR")"
echo "Backup archive: $ARCHIVE"
echo "Size: $(du -h "$ARCHIVE" | cut -f1)"

# Cleanup uncompressed
rm -rf "$BACKUP_DIR"

echo ""
echo "=== Backup Complete ==="
echo "Archive: $ARCHIVE"
echo ""
echo "To restore:"
echo "  1. Extract: tar xzf $ARCHIVE"
echo "  2. Apply K8s resources: kubectl apply -f kubernetes/"
echo "  3. Restore etcd: k3s server --cluster-reset --cluster-reset-restore-path=etcd-snapshot"
