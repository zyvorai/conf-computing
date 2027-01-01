# Fresh Machine Setup Guide

> From bare metal to running labs in under 30 minutes.

---

## Table of Contents

- [Prerequisites](#prerequisites)
- [Quick Start (Single Node)](#quick-start-single-node-demo)
- [Production Setup](#production-setup)
  - [Step 1: Control Plane Node](#step-1-control-plane-node)
  - [Step 2: Worker Node](#step-2-worker-node)
  - [Step 3: Platform Resources](#step-3-deploy-platform-resources)
  - [Step 4: Traefik Ingress](#step-4-deploy-traefik-ingress)
  - [Step 5: Observability](#step-5-deploy-observability)
  - [Step 6: Fargate Burst](#step-6-deploy-aws-fargate-burst-optional)
  - [Step 7: Backend Access](#step-7-generate-backend-kubeconfig)
  - [Step 8: Verify](#step-8-run-tests)
  - [Step 9: First Lab](#step-9-create-your-first-lab)
- [Component Versions](#component-versions)
- [Supported Operating Systems](#supported-operating-systems)
- [Troubleshooting](#troubleshooting)

---

## Prerequisites

| Requirement | Minimum | Recommended |
|:------------|:--------|:------------|
| **Servers** | 1 (demo) | 2 (production) |
| **CPU** | 4 cores with VT-x/AMD-V | 8+ cores |
| **RAM** | 8 GB | 16+ GB |
| **Disk** | 50 GB SSD | 100+ GB NVMe |
| **OS** | Ubuntu 22.04 | Ubuntu 24.04 |
| **Network** | Servers can reach each other | Dedicated lab network |
| **Virtualization** | Hardware VT-x/AMD-V enabled in BIOS | Required for Kata |

---

## Quick Start (Single Node Demo)

Get the platform running on a single machine in ~10 minutes:

```bash
# 1. Clone the repo
git clone https://github.com/ssahani/conf-computing.git
cd conf-computing

# 2. Install everything (K3s + Kata + Cloud Hypervisor + tools)
sudo ./scripts/install-dependencies.sh

# 3. Run the interactive demo
./scripts/demo.sh
```

The demo will:
1. Verify the cluster
2. Deploy CRDs, RBAC, and network policies
3. Build and deploy the lab operator
4. Create a lab and show VM isolation (different kernel inside the lab)
5. Test cross-lab network blocking
6. Test metadata endpoint blocking
7. Extend a lab's timeout
8. Clean up everything

---

## Production Setup

### Step 1: Control Plane Node

On the **first server** (will be the K3s server + worker):

```bash
git clone https://github.com/ssahani/conf-computing.git
cd conf-computing

# Install K3s server + Kata Containers + Cloud Hypervisor
sudo ./scripts/install-dependencies.sh --control-plane
```

**Verify the installation:**

```bash
# K3s is running
kubectl get nodes
# NAME    STATUS   ROLES                  AGE   VERSION
# node1   Ready    control-plane,master   1m    v1.30.2+k3s1

# Kata is working
kata-runtime check
# System is capable of running Kata Containers

# Cloud Hypervisor is installed
cloud-hypervisor --version
```

**Save the node token** (needed for worker):
```bash
cat /var/lib/rancher/k3s/server/node-token
```

---

### Step 2: Worker Node

On the **second server**:

```bash
git clone https://github.com/ssahani/conf-computing.git
cd conf-computing

# Install and join the cluster
sudo K3S_URL="https://<node1-ip>:6443" \
     K3S_TOKEN="<token-from-step-1>" \
     ./scripts/install-dependencies.sh --worker
```

**Verify from node 1:**
```bash
kubectl get nodes -o wide
# NAME    STATUS   ROLES                  AGE   VERSION          INTERNAL-IP
# node1   Ready    control-plane,master   5m    v1.30.2+k3s1     10.0.0.1
# node2   Ready    <none>                 1m    v1.30.2+k3s1     10.0.0.2
```

---

### Step 3: Deploy Platform Resources

From the control plane node:

```bash
# Apply all CRDs, RBAC, network policies, runtime class, quotas
kubectl apply -k kubernetes/base/

# Label bare metal nodes for scheduling
kubectl label node node1 node.kubernetes.io/type=bare-metal
kubectl label node node2 node.kubernetes.io/type=bare-metal

# Build the lab operator (Go binary, ~56MB distroless image)
docker build -t lab-operator:latest kubernetes/operator/
docker save lab-operator:latest | sudo k3s ctr images import -

# Deploy operator (the pod starts once the secret from step 4 exists)
kubectl apply -f kubernetes/operator/deployment.yaml

# Set your own config: deployment.yaml ships placeholder values, so do this after it
INGRESS_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
kubectl create configmap lab-operator-config -n labs-system \
  --from-literal=lab-domain="labs.yourdomain.com" \
  --from-literal=ingress-ip="$INGRESS_IP" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n labs-system rollout restart deployment

# Verify
kubectl get pods -n labs-system
kubectl get runtimeclass
kubectl get crd labs.labs.ephemeral.io
kubectl get networkpolicies -n labs
```

---

### Step 4: Deploy Traefik Ingress

```bash
# Create Cloudflare secrets
kubectl create namespace traefik
kubectl create secret generic traefik-cloudflare -n traefik \
  --from-literal=email=admin@yourdomain.com \
  --from-literal=api-token=YOUR_CLOUDFLARE_API_TOKEN

kubectl create secret generic lab-operator-secrets -n labs-system \
  --from-literal=cloudflare-api-token=YOUR_CLOUDFLARE_API_TOKEN \
  --from-literal=cloudflare-zone-id=YOUR_CLOUDFLARE_ZONE_ID

# Deploy Traefik
cd helm
helmfile -l name=traefik apply

# Verify
kubectl get pods -n traefik
kubectl get service traefik -n traefik
```

---

### Step 5: Deploy Observability

```bash
cd helm

# Deploy Prometheus + Grafana
helmfile -l name=kube-prometheus-stack apply

# Deploy Loki (log aggregation)
helmfile -l name=loki apply

# Apply custom dashboards and alerting rules
kubectl apply -f observability/grafana-dashboards.yaml
kubectl apply -f observability/alerting-rules.yaml

# Access Grafana
kubectl port-forward -n monitoring svc/kube-prometheus-stack-grafana 3000:80
# Open http://localhost:3000
# Default credentials: admin / changeme
```

---

### Step 6: Deploy AWS Fargate Burst (Optional)

```bash
# On a dev machine with Terraform + AWS CLI
sudo ./scripts/install-dependencies.sh --dev

# Configure AWS
aws configure

# Deploy infrastructure
cd terraform/aws
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars with your values
terraform init
terraform apply
```

Then deploy virtual-kubelet on the control plane node using the `ansible/roles/virtual-kubelet` role.

---

### Step 7: Generate Backend Kubeconfig

```bash
API_SERVER="https://$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}'):6443" \
  ./scripts/generate-backend-kubeconfig.sh > backend-kubeconfig.yaml

# Distribute backend-kubeconfig.yaml to the internal team
```

---

### Step 8: Run Tests

```bash
# Run all 8 test suites
./tests/run-all-tests.sh

# Or run individual suites
./tests/test-cluster-health.sh       # Cluster components
./tests/test-lab-lifecycle.sh        # Lab CRUD operations
./tests/test-security-isolation.sh   # Network isolation
./tests/test-kata-runtime.sh         # VM isolation
```

---

### Step 9: Create Your First Lab

```bash
# Create a lab
kubectl apply -f kubernetes/examples/single-container-lab.yaml

# Watch it come up
kubectl get labs -n labs -w

# Check status and URLs
kubectl describe lab demo-web-lab -n labs

# Shell into it
./scripts/lab-exec.sh demo-web-lab

# Clean up
kubectl delete lab demo-web-lab -n labs
```

---

## Component Versions

| Component | Version | Purpose |
|:----------|:--------|:--------|
| **K3s** | v1.30.2+k3s1 | Lightweight Kubernetes |
| **Kata Containers** | 3.7.0 | microVM container runtime |
| **Cloud Hypervisor** | 40.0 | Lightweight VMM |
| **kubectl** | latest stable | Kubernetes CLI |
| **Helm** | 3.x | Chart management |
| **Helmfile** | 0.167.1 | Declarative Helm |
| **Terraform** | 1.7.5 | AWS infrastructure |
| **Ansible** | latest | Configuration management |
| **AWS CLI** | v2 | AWS management |
| **Trivy** | latest | Security scanner |
| **k9s** | 0.32.5 | Terminal UI for K8s |
| **SOPS** | 3.9.0 | Secret encryption |

---

## Supported Operating Systems

| OS | Version | Status | Package Manager |
|:---|:--------|:-------|:---------------|
| **Ubuntu** | 24.04 LTS | Fully supported (primary target) | apt |
| **Ubuntu** | 22.04 LTS | Fully supported | apt |
| **Ubuntu** | 20.04 LTS | Supported | apt |
| **Debian** | 12 (Bookworm) | Supported | apt |
| **Debian** | 11 (Bullseye) | Supported | apt |
| **Fedora** | 38+ | Supported | dnf |
| **RHEL** | 8/9 | Supported | dnf |
| **Rocky Linux** | 8/9 | Supported | dnf |
| **AlmaLinux** | 8/9 | Supported | dnf |

**Ubuntu-specific notes:**
- Ubuntu 24.04+: Uses `chrony` instead of `ntp`, configures `iptables-legacy` for K3s nftables compatibility
- Ubuntu 23.04+: Uses `pipx` for Ansible installation (PEP 668 compliance)

---

## Troubleshooting

<details>
<summary><strong>K3s won't start</strong></summary>

```bash
journalctl -u k3s -f              # Check logs
swapoff -a                         # Ensure swap is off
sysctl net.bridge.bridge-nf-call-iptables  # Should be 1
sysctl net.ipv4.ip_forward         # Should be 1
```
</details>

<details>
<summary><strong>Kata runtime check fails</strong></summary>

```bash
ls -la /dev/kvm                    # Check KVM device
modprobe kvm && modprobe kvm_intel # Load modules (or kvm_amd)
grep -cE '(vmx|svm)' /proc/cpuinfo # Check CPU virt support
```

If running in a VM, enable nested virtualization on the host.
</details>

<details>
<summary><strong>Worker node won't join</strong></summary>

```bash
curl -k https://<server-ip>:6443   # Test connectivity
cat /var/lib/rancher/k3s/server/node-token  # Verify token
journalctl -u k3s-agent -f        # Check agent logs
```
</details>

<details>
<summary><strong>Lab pods stuck in Pending</strong></summary>

```bash
kubectl describe pod <lab-name> -n labs  # Check events
kubectl top nodes                        # Check resources
kubectl get runtimeclass                 # Verify kata-clh exists
```

Common causes: RuntimeClass not found (Kata not installed), insufficient resources, image pull errors.
</details>
