# Operations Runbook

> Day-2 operations guide for managing the Ephemeral Labs Platform.

---

## Table of Contents

- [Quick Commands](#quick-commands)
- [Common Operations](#common-operations)
  - [Add a New Node](#add-a-new-bare-metal-node)
  - [Rotate Credentials](#rotate-credentials)
  - [Scale the Platform](#scale-the-platform)
- [Troubleshooting](#troubleshooting)
  - [Lab Failures](#lab-fails-to-create)
  - [Pod Issues](#lab-pod-stuck-in-pending)
  - [Kata Issues](#katcloud-hypervisor-issues)
  - [Network Issues](#dnsnetworking-issues)
  - [Operator Issues](#lab-operator-issues)
- [Disaster Recovery](#disaster-recovery)
- [Scheduled Maintenance](#scheduled-maintenance)

---

## Quick Commands

```bash
# Platform status at a glance
./scripts/lab-status.sh

# List all active labs
./scripts/lab-list.sh --wide

# Check platform security posture
./scripts/security-check.sh

# Backup everything
./scripts/backup-cluster.sh

# Node health check
./scripts/node-health-check.sh
./scripts/node-health-check.sh --remote user@node2
```

---

## Common Operations

### Add a New Bare Metal Node

**Steps:**

```bash
# 1. Update inventory
echo "node3 ansible_host=203.0.113.12 ansible_user=ubuntu k3s_role=agent" \
  >> ansible/inventory/hosts

# 2. Provision the node
cd ansible
ansible-playbook -i inventory/hosts playbooks/site.yml --limit node3

# 3. Verify it joined
kubectl get nodes -o wide

# 4. Label it for bare-metal scheduling
kubectl label node node3 node.kubernetes.io/type=bare-metal
```

**Verification:**
```bash
kubectl get nodes
# NAME    STATUS   ROLES                  AGE   VERSION
# node1   Ready    control-plane,master   10d   v1.30.2+k3s1
# node2   Ready    <none>                 10d   v1.30.2+k3s1
# node3   Ready    <none>                  1m   v1.30.2+k3s1
```

---

### Rotate Credentials

Use the interactive credential rotation script:

```bash
./scripts/rotate-credentials.sh all       # Rotate everything
./scripts/rotate-credentials.sh ecr        # Just ECR tokens
./scripts/rotate-credentials.sh cloudflare # Just Cloudflare API token
./scripts/rotate-credentials.sh backend-token # New backend kubeconfig
```

**Manual rotation:**

<details>
<summary>Rotate K3s Server Certificate</summary>

```bash
# On the K3s server node
systemctl stop k3s
k3s certificate rotate
systemctl start k3s

# Regenerate backend kubeconfig
./scripts/generate-backend-kubeconfig.sh > backend-kubeconfig.yaml
```
</details>

<details>
<summary>Rotate Cloudflare API Token</summary>

```bash
# 1. Generate new token in Cloudflare dashboard
# 2. Update K8s secrets
kubectl create secret generic traefik-cloudflare -n traefik \
  --from-literal=email=admin@yourdomain.com \
  --from-literal=api-token=NEW_TOKEN \
  --dry-run=client -o yaml | kubectl apply -f -

kubectl create secret generic lab-operator-secrets -n labs-system \
  --from-literal=cloudflare-api-token=NEW_TOKEN \
  --from-literal=cloudflare-zone-id=ZONE_ID \
  --dry-run=client -o yaml | kubectl apply -f -

# 3. Restart affected deployments
kubectl rollout restart deployment traefik -n traefik
kubectl rollout restart deployment lab-operator -n labs-system
```
</details>

<details>
<summary>Rotate ECR Credentials</summary>

ECR tokens auto-refresh every 10 hours via cron. To manually refresh:

```bash
# Via Ansible (all nodes)
ansible-playbook -i inventory/hosts playbooks/site.yml --tags ecr

# Or directly on a node
/usr/local/bin/refresh-ecr-token.sh
```
</details>

---

### Scale the Platform

**Increase bare metal capacity:**
```bash
# Add nodes via Ansible (see "Add a New Node" above)
```

**Increase lab limits:**
```bash
# Edit resource quotas
kubectl edit resourcequota labs-quota -n labs
# Increase pods, CPU, memory limits as needed
```

**Enable/disable Fargate burst:**
```bash
# Check virtual-kubelet status
systemctl status virtual-kubelet    # On master node

# Restart virtual-kubelet
systemctl restart virtual-kubelet

# Verify Fargate node
kubectl get node virtual-fargate
```

---

## Troubleshooting

### Lab Fails to Create

```bash
# 1. Check operator logs
kubectl logs -n labs-system deployment/lab-operator -f --tail=50

# 2. Check Lab resource status
kubectl describe lab <lab-name> -n labs

# 3. Check pod events
kubectl describe pod <lab-name> -n labs

# 4. Check events in the namespace
kubectl get events -n labs --sort-by=.lastTimestamp | tail -20
```

**Common causes:**

| Symptom | Cause | Fix |
|:--------|:------|:----|
| `ImagePullBackOff` | ECR credentials expired | Run `refresh-ecr-token.sh` on all nodes |
| `Insufficient cpu/memory` | Bare metal full, Fargate not available | Add nodes or check virtual-kubelet |
| `RuntimeClass not found` | Kata not configured on node | Re-run `ansible-playbook --tags kata` |
| `Forbidden` | RBAC issue | Check `lab-operator` ClusterRole permissions |
| `FailedScheduling` | No nodes match RuntimeClass selector | Check node labels |

---

### Lab Pod Stuck in Pending

```bash
# Check available resources
kubectl describe nodes | grep -A 8 "Allocated resources"

# Check if Fargate burst is available
kubectl get nodes
kubectl describe node virtual-fargate

# Check quotas
kubectl describe quota -n labs

# Check for unschedulable nodes
kubectl get nodes -o custom-columns=NAME:.metadata.name,STATUS:.status.conditions[-1].type,SCHEDULABLE:.spec.unschedulable
```

---

### Kata/Cloud Hypervisor Issues

```bash
# Verify Kata installation
kata-runtime check

# Check KVM
ls -la /dev/kvm
cat /proc/cpuinfo | grep -cE '(vmx|svm)'

# Check containerd Kata configuration
cat /var/lib/rancher/k3s/agent/etc/containerd/config.toml.tmpl | grep -A 5 kata

# View Kata/CH logs during lab creation
journalctl -u k3s -f | grep -iE '(kata|cloud.hypervisor|clh)'

# Check Cloud Hypervisor binary
cloud-hypervisor --version
```

---

### DNS/Networking Issues

```bash
# Check Traefik
kubectl logs -n traefik deployment/traefik -f --tail=50
kubectl get ingressroutes -n labs

# Verify DNS resolution
dig <lab-id>-<service>.labs.yourdomain.com

# Check TLS certificate
kubectl exec -n traefik deployment/traefik -- cat /data/acme.json | jq '.letsencrypt.Certificates | length'

# Check NetworkPolicies
kubectl get networkpolicies -n labs

# Test from inside a lab pod
kubectl exec -n labs <pod> -- nslookup google.com        # Should work (DNS)
kubectl exec -n labs <pod> -- wget -qO- 169.254.169.254  # Should be blocked
kubectl exec -n labs <pod> -- wget -qO- https://10.43.0.1:443  # Should be blocked
```

---

### Lab Operator Issues

```bash
# Check operator health
kubectl get deployment lab-operator -n labs-system
kubectl logs -n labs-system deployment/lab-operator --tail=100

# Restart operator
kubectl rollout restart deployment lab-operator -n labs-system

# Check if CRD is serving
kubectl get labs -n labs

# Check operator RBAC
kubectl auth can-i create pods --as system:serviceaccount:labs-system:lab-operator -n labs
```

---

## Disaster Recovery

### K3s Server Recovery

```bash
# 1. List available snapshots
ls /var/lib/rancher/k3s/server/db/snapshots/

# 2. Restore from snapshot
k3s server --cluster-reset --cluster-reset-restore-path=/var/lib/rancher/k3s/server/db/snapshots/<snapshot>

# 3. Re-run Ansible to ensure config
ansible-playbook -i inventory/hosts playbooks/site.yml --tags k3s-server

# 4. Rejoin agent nodes
# On each agent:
systemctl restart k3s-agent
```

### Full Platform Rebuild

```bash
# 1. Provision servers
ansible-playbook -i inventory/hosts playbooks/site.yml

# 2. Deploy K8s resources
kubectl apply -k kubernetes/base/

# 3. Deploy Helm charts
cd helm && helmfile apply

# 4. Deploy operator
kubectl apply -f kubernetes/operator/deployment.yaml

# 5. Regenerate backend kubeconfig
./scripts/generate-backend-kubeconfig.sh > backend-kubeconfig.yaml
```

### Restore from Backup

```bash
# 1. Extract backup
tar xzf ephemeral-labs-backup-*.tar.gz
cd ephemeral-labs-backup-*/

# 2. Restore etcd (if available)
k3s server --cluster-reset --cluster-reset-restore-path=etcd-snapshot

# 3. Apply K8s resources
kubectl apply -f kubernetes/

# 4. Apply monitoring config
kubectl apply -f monitoring/
```

---

## Scheduled Maintenance

| Task | Frequency | Method |
|:-----|:----------|:-------|
| ECR token refresh | Every 10h | **Automated** (cron on nodes) |
| Lab cleanup (expired/orphaned) | Every 5m | **Automated** (CronJob) |
| Etcd snapshots | Every 6h | **Automated** (CronJob) |
| TLS certificate renewal | Automatic | **Automated** (Traefik + Let's Encrypt) |
| Host security updates | Weekly | `apt update && apt upgrade` or Ansible |
| K3s version upgrade | Monthly | Update `k3s_version` in inventory, re-run Ansible |
| Security scan | Weekly | `ansible-playbook playbooks/security-scan.yml` |
| Credential rotation | Quarterly | `./scripts/rotate-credentials.sh all` |
| Full backup | Daily | `./scripts/backup-cluster.sh` |
| Capacity review | Monthly | `./scripts/lab-status.sh` + Grafana dashboards |
