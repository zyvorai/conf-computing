# Fresh Machine Setup Guide

Complete guide to setting up the Ephemeral Labs Platform from scratch on bare metal servers.

## Prerequisites

- 2x bare metal servers (or VMs with nested virtualization) running Ubuntu 22.04/24.04 or Debian 12
- Root/sudo access on both machines
- Network connectivity between nodes
- CPU with hardware virtualization (Intel VT-x / AMD-V)
- Minimum per node: 4 CPU cores, 8 GB RAM, 50 GB disk

## Quick Start (Single Node Demo)

For a quick demo on a single machine:

```bash
git clone https://github.com/ssahani/conf-computing.git
cd conf-computing

# Install everything (K3s + Kata + dev tools)
sudo ./scripts/install-dependencies.sh

# Run the interactive demo
./scripts/demo.sh
```

## Full Production Setup

### Step 1: Prepare the Control Plane Node (Node 1)

```bash
# Clone the repo
git clone https://github.com/ssahani/conf-computing.git
cd conf-computing

# Install all dependencies
sudo ./scripts/install-dependencies.sh --control-plane

# Verify
kubectl get nodes
kata-runtime check
```

Save the node token for the worker:
```bash
cat /var/lib/rancher/k3s/server/node-token
```

### Step 2: Join the Worker Node (Node 2)

On the second server:

```bash
git clone https://github.com/ssahani/conf-computing.git
cd conf-computing

# Install and join the cluster
sudo K3S_URL="https://<node1-ip>:6443" \
     K3S_TOKEN="<token-from-step-1>" \
     ./scripts/install-dependencies.sh --worker

# Verify (from node 1)
kubectl get nodes
```

### Step 3: Deploy Platform Resources

From the control plane node:

```bash
# Apply CRDs, RBAC, network policies, runtime class
kubectl apply -k kubernetes/base/

# Label bare metal nodes
kubectl label node node1 node.kubernetes.io/type=bare-metal
kubectl label node node2 node.kubernetes.io/type=bare-metal

# Build and deploy the lab operator
docker build -t lab-operator:latest kubernetes/operator/
docker save lab-operator:latest | sudo k3s ctr images import -
kubectl apply -f kubernetes/operator/deployment.yaml

# Verify
kubectl get pods -n labs-system
kubectl get runtimeclass
kubectl get crd labs.labs.ephemeral.io
```

### Step 4: Deploy Traefik Ingress

```bash
# Create Cloudflare secret
kubectl create namespace traefik
kubectl create secret generic traefik-cloudflare -n traefik \
  --from-literal=email=admin@yourdomain.com \
  --from-literal=api-token=YOUR_CLOUDFLARE_API_TOKEN

# Create operator secret
kubectl create secret generic lab-operator-secrets -n labs-system \
  --from-literal=cloudflare-api-token=YOUR_CLOUDFLARE_API_TOKEN \
  --from-literal=cloudflare-zone-id=YOUR_CLOUDFLARE_ZONE_ID

# Deploy via Helmfile
cd helm
helmfile -l name=traefik apply
```

### Step 5: Deploy Observability Stack

```bash
cd helm
helmfile -l name=kube-prometheus-stack apply
helmfile -l name=loki apply

# Apply custom dashboards and alerting rules
kubectl apply -f observability/grafana-dashboards.yaml
kubectl apply -f observability/alerting-rules.yaml

# Access Grafana
kubectl port-forward -n monitoring svc/kube-prometheus-stack-grafana 3000:80
# Open http://localhost:3000 (admin / changeme)
```

### Step 6: Deploy AWS Fargate Burst (Optional)

```bash
# Set up dev machine with Terraform + AWS CLI
sudo ./scripts/install-dependencies.sh --dev

# Configure AWS credentials
aws configure

# Deploy AWS infrastructure
cd terraform/aws
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars with your values
terraform init
terraform apply

# Deploy virtual-kubelet on the control plane
# (see ansible/roles/virtual-kubelet for full setup)
```

### Step 7: Generate Backend Kubeconfig

```bash
# Generate scoped kubeconfig for the internal backend team
API_SERVER="https://<node1-ip>:6443" ./scripts/generate-backend-kubeconfig.sh > backend-kubeconfig.yaml
```

### Step 8: Run Tests

```bash
# Run all integration tests
./tests/run-all-tests.sh

# Or run individual suites
./tests/test-cluster-health.sh
./tests/test-lab-lifecycle.sh
./tests/test-security-isolation.sh
./tests/test-kata-runtime.sh
```

### Step 9: Create Your First Lab

```bash
kubectl apply -f kubernetes/examples/single-container-lab.yaml

# Watch it come up
kubectl get labs -n labs -w

# Check status
kubectl get lab demo-web-lab -n labs -o yaml
```

## Component Versions

| Component | Version | Notes |
|-----------|---------|-------|
| K3s | v1.30.2+k3s1 | Lightweight Kubernetes |
| Kata Containers | 3.7.0 | Container runtime with VM isolation |
| Cloud Hypervisor | 40.0 | VMM for Kata |
| kubectl | latest stable | K8s CLI |
| Helm | 3.x | Package manager |
| Helmfile | 0.167.1 | Declarative Helm |
| Terraform | 1.7.5 | IaC for AWS |
| Ansible | latest | Configuration management |
| AWS CLI | v2 | AWS management |
| Trivy | latest | Security scanner |
| k9s | 0.32.5 | Terminal UI for K8s |
| SOPS | 3.9.0 | Secret encryption |

## Troubleshooting

### K3s won't start

```bash
# Check logs
journalctl -u k3s -f

# Common fix: ensure swap is off
swapoff -a

# Verify kernel params
sysctl net.bridge.bridge-nf-call-iptables
sysctl net.ipv4.ip_forward
```

### Kata runtime check fails

```bash
# Check KVM
ls -la /dev/kvm

# Load KVM modules
modprobe kvm
modprobe kvm_intel  # or kvm_amd

# Check CPU virtualization
grep -cE '(vmx|svm)' /proc/cpuinfo

# If in a VM, enable nested virtualization on the host
```

### Worker node won't join

```bash
# Check network connectivity
curl -k https://<server-ip>:6443

# Verify token
cat /var/lib/rancher/k3s/server/node-token

# Check agent logs
journalctl -u k3s-agent -f
```

### Lab pods stuck in Pending

```bash
# Check events
kubectl describe pod <lab-name> -n labs

# Common causes:
# - RuntimeClass not found: Kata not installed on node
# - Insufficient resources: Check 'kubectl top nodes'
# - Image pull error: Check ECR credentials
```
