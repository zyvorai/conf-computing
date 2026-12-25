<div align="center">

# Ephemeral Training Labs Platform

**Secure, on-demand lab environments with hardware-level VM isolation**

[![Infrastructure CI/CD](https://img.shields.io/badge/CI%2FCD-GitHub_Actions-2088FF?logo=github-actions&logoColor=white)](#cicd)
[![K3s](https://img.shields.io/badge/K3s-v1.30-FFC61C?logo=kubernetes&logoColor=white)](#)
[![Kata Containers](https://img.shields.io/badge/Kata_Containers-3.7-0078D4?logo=linux-containers&logoColor=white)](#)
[![Terraform](https://img.shields.io/badge/Terraform-1.7-844FBA?logo=terraform&logoColor=white)](#)
[![Private](https://img.shields.io/badge/Repo-Private-red.svg)](#)

---

*Each lab is provisioned on-demand via Kubernetes API, runs inside a hardware-isolated microVM*
*(Kata Containers + Cloud Hypervisor), and is automatically destroyed after use.*

[Getting Started](#-getting-started) |
[Architecture](#-architecture) |
[Lab Spec](#-lab-specification) |
[Security](#-security) |
[Docs](#-documentation)

</div>

---

## Overview

The Ephemeral Labs Platform orchestrates secure, throwaway development environments for running **untrusted workloads**. It combines the simplicity of Kubernetes with the isolation guarantees of hardware virtualization.

```
User Request ──> K8s API ──> Lab Operator ──> Kata microVM ──> Isolated Lab
                                  │
                                  ├── Pod (inside a real VM)
                                  ├── Service + IngressRoute
                                  ├── NetworkPolicy (per-lab isolation)
                                  └── Cloudflare DNS record
```

### Key Capabilities

| Capability | Implementation |
|:-----------|:--------------|
| **Hardware Isolation** | Every lab runs in its own microVM via Kata Containers + Cloud Hypervisor |
| **Kubernetes-Native** | Labs defined as CRDs, managed through standard `kubectl` workflows |
| **Auto-Destroy** | Configurable timeout (default 1h) with automatic cleanup of all resources |
| **Burst to Cloud** | Transparent overflow to AWS Fargate when bare metal is at capacity |
| **Per-Lab Networking** | Unique `*.labs.domain.com` subdomain per exposed service, full TLS |
| **Zero Trust** | Network policies block cross-lab traffic, metadata endpoints, and K3s API access |
| **Observability** | Prometheus + Grafana dashboards + Loki logs + alerting out of the box |

---

## Repository Structure

```
.
├── ansible/                    # Bare metal provisioning & OS hardening
│   ├── playbooks/
│   │   ├── site.yml            #   Full provisioning playbook
│   │   └── security-scan.yml   #   Security scanning playbook
│   ├── roles/
│   │   ├── base/               #   OS packages, kernel modules, sysctl
│   │   ├── hardening/          #   SSH, firewall, auditd, fail2ban
│   │   ├── k3s-server/         #   K3s control plane setup
│   │   ├── k3s-agent/          #   K3s worker node join
│   │   ├── kata-containers/    #   Kata + Cloud Hypervisor install
│   │   ├── ecr-credentials/    #   AWS ECR token management
│   │   └── virtual-kubelet/    #   Fargate burst provider
│   └── inventory/
│
├── terraform/aws/              # AWS infrastructure (Fargate, VPC, IAM)
│   ├── main.tf                 #   Provider & backend config
│   ├── vpc.tf                  #   VPC, subnets, NAT, flow logs
│   ├── fargate.tf              #   ECS cluster & task definitions
│   ├── iam.tf                  #   Roles for ECS, virtual-kubelet, ECR
│   ├── variables.tf
│   └── outputs.tf
│
├── kubernetes/                 # Kubernetes manifests
│   ├── crds/
│   │   └── lab-crd.yaml        #   Lab Custom Resource Definition
│   ├── base/                   #   Kustomize base (RBAC, policies, quotas)
│   ├── operator/               #   Lab lifecycle operator (Go/controller-runtime)
│   │   ├── main.go             #     Manager entrypoint
│   │   ├── api/v1alpha1/       #     Lab CRD types + deep copy
│   │   ├── internal/controller/#     Reconciler, DNS, Traefik types
│   │   └── Dockerfile          #     Multi-stage distroless build
│   └── examples/               #   Sample lab definitions
│
├── helm/                       # Helm chart values
│   ├── helmfile.yaml           #   Declarative chart management
│   ├── traefik/                #   Ingress + TLS + rate limiting
│   └── observability/          #   Prometheus, Grafana, Loki, alerts
│
├── scripts/                    # Operational tooling
│   ├── install-dependencies.sh #   Fresh machine setup (Ubuntu/Debian/Fedora/RHEL)
│   ├── demo.sh                 #   Interactive platform demo
│   ├── setup-bare-metal.sh     #   End-to-end provisioning
│   ├── lab-list.sh             #   List labs with details
│   ├── lab-logs.sh             #   Stream lab container logs
│   ├── lab-exec.sh             #   Shell into running labs
│   ├── lab-extend.sh           #   Extend lab timeout
│   ├── lab-status.sh           #   Platform health dashboard
│   ├── security-check.sh       #   Validate security controls
│   ├── rotate-credentials.sh   #   Credential rotation helper
│   ├── backup-cluster.sh       #   Cluster backup utility
│   └── node-health-check.sh    #   Node diagnostics
│
├── tests/                      # Integration & E2E test suites
│   ├── run-all-tests.sh
│   ├── test-cluster-health.sh
│   ├── test-lab-lifecycle.sh
│   ├── test-security-isolation.sh
│   ├── test-kata-runtime.sh
│   ├── test-burst-scheduling.sh
│   ├── test-ingress-dns.sh
│   ├── test-observability.sh
│   └── test-load.sh
│
├── docs/                       # Documentation
│   ├── architecture.md
│   ├── fresh-install-guide.md
│   ├── lab-spec.md
│   ├── runbook.md
│   ├── security-audit.md
│   └── ephemeral-labs-requirements.md
│
└── .github/workflows/          # CI/CD pipelines
    ├── infrastructure.yml
    ├── operator.yml
    └── tests.yml
```

---

## Getting Started

### Option A: Quick Demo (Single Machine)

```bash
git clone https://github.com/ssahani/conf-computing.git
cd conf-computing

# Install K3s + Kata + all tools on a fresh Ubuntu/Debian machine
sudo ./scripts/install-dependencies.sh

# Run the guided demo (creates labs, tests isolation, cleans up)
./scripts/demo.sh
```

### Option B: Production Setup (2 Bare Metal Servers)

```bash
# Node 1 (control plane)
sudo ./scripts/install-dependencies.sh --control-plane

# Node 2 (worker) — needs server URL and token
sudo K3S_URL="https://<node1-ip>:6443" \
     K3S_TOKEN="$(cat /var/lib/rancher/k3s/server/node-token)" \
     ./scripts/install-dependencies.sh --worker

# Deploy platform
kubectl apply -k kubernetes/base/
kubectl apply -f kubernetes/operator/deployment.yaml
cd helm && helmfile apply
```

> See **[Fresh Install Guide](docs/fresh-install-guide.md)** for the complete step-by-step walkthrough.

---

## Architecture

```
                         ┌──────────────────────┐
                         │   Internal Backend   │
                         │    kubectl apply/     │
                         │    delete Lab CRDs    │
                         └──────────┬───────────┘
                                    │
                         ┌──────────▼───────────┐
                         │    K3s API Server     │
                         │   (RBAC-scoped)       │
                         └──────────┬───────────┘
                                    │
                    ┌───────────────┼───────────────┐
                    │               │               │
          ┌─────────▼──────┐ ┌─────▼──────┐ ┌──────▼─────────┐
          │  Lab Operator  │ │  Traefik   │ │ Virtual Kubelet│
          │  (reconciler)  │ │  Ingress   │ │ (Fargate burst)│
          └──┬──────┬──────┘ └─────┬──────┘ └──────┬─────────┘
             │      │              │               │
     ┌───────▼┐  ┌──▼──────┐  ┌───▼────┐   ┌──────▼─────────┐
     │  Pod   │  │ Service │  │  TLS   │   │  AWS Fargate   │
     │ (Kata  │  │ + DNS   │  │ Certs  │   │  (Firecracker) │
     │ microVM│  │ Record  │  │        │   │                │
     └────────┘  └─────────┘  └────────┘   └────────────────┘

  ┌──────────────────────────────────────────────────────────────┐
  │                    Security Boundary                         │
  │  ┌─────────┐  ┌───────────┐  ┌───────────┐  ┌───────────┐  │
  │  │ Kata VM │  │  Seccomp  │  │ AppArmor  │  │  Network  │  │
  │  │ (Cloud  │  │  Profile  │  │  Profile  │  │  Policies │  │
  │  │ Hyperv.)│  │           │  │           │  │           │  │
  │  └─────────┘  └───────────┘  └───────────┘  └───────────┘  │
  └──────────────────────────────────────────────────────────────┘
```

| Layer | Technologies |
|:------|:-------------|
| **Compute** | K3s, Kata Containers, Cloud Hypervisor, AWS Fargate |
| **Networking** | Traefik, Cloudflare DNS, K8s NetworkPolicies, Flannel |
| **Security** | Hardware VM isolation, Seccomp, AppArmor, RBAC, PSA |
| **Observability** | Prometheus, Grafana, Loki, Alertmanager |
| **IaC** | Terraform (AWS), Ansible (bare metal), Kustomize (K8s), Helmfile |

> See **[Architecture Deep Dive](docs/architecture.md)** for detailed component diagrams, data flows, and design decisions.

---

## Lab Specification

Labs are Kubernetes Custom Resources. The internal backend creates them with a single API call:

```yaml
apiVersion: labs.ephemeral.io/v1alpha1
kind: Lab
metadata:
  name: my-lab
  namespace: labs
spec:
  timeout: 3600                    # Auto-destroy after 1 hour
  resources:
    cpu: "2"                       # 2 vCPU microVM
    memory: "4Gi"                  # 4 GB RAM
    disk: "20Gi"                   # 20 GB ephemeral disk
  containers:
    - name: workspace
      image: <ecr-registry>/lab-workspace:latest
      ports:
        - name: http
          port: 8080
          public: true             # Gets https://my-lab-http.labs.domain.com
        - name: ssh
          port: 22
          public: true             # Gets TCP passthrough
      env:
        - name: WELCOME
          value: "Hello!"
  networkPolicy:
    allowOutbound: false           # No internet by default
```

**What happens when you `kubectl apply` this:**

1. Lab Operator creates a **Pod** with `runtimeClassName: kata-clh` (runs in a microVM)
2. Creates a **Service** and **Traefik IngressRoute** for each public port
3. Creates a **Cloudflare DNS record** (`my-lab-http.labs.domain.com`)
4. Creates a **per-lab NetworkPolicy** (isolates from other labs)
5. Sets a **timeout timer** that auto-deletes after expiration
6. On deletion, **all resources cascade-delete** including DNS records

> See **[Lab Spec Reference](docs/lab-spec.md)** for the complete field reference, multi-container examples, and multi-VM labs.

---

## Security

The platform assumes **all lab users are running untrusted, potentially malicious code**.

### Defense in Depth

```
Layer 1: Hardware VM Isolation    ──  Kata Containers + Cloud Hypervisor
Layer 2: Syscall Filtering        ──  Seccomp allowlist profile
Layer 3: Mandatory Access Control ──  AppArmor profile
Layer 4: Network Segmentation     ──  Per-lab NetworkPolicies
Layer 5: Resource Limits          ──  ResourceQuota + LimitRange + VM caps
Layer 6: API Protection           ──  RBAC + PodSecurityAdmission
Layer 7: Host Hardening           ──  Sysctl, auditd, UFW, fail2ban
```

### What's Blocked from Inside a Lab

| Attack Vector | Mitigation | Verified By |
|:-------------|:-----------|:------------|
| Container escape | Kata microVM (separate kernel) | `test-kata-runtime.sh` |
| Cross-lab access | Default-deny NetworkPolicy | `test-security-isolation.sh` |
| Metadata endpoint (169.254.169.254) | NetworkPolicy + ECS IMDS block | `test-security-isolation.sh` |
| K3s API access | NetworkPolicy + no SA token mount | `test-security-isolation.sh` |
| Privilege escalation | All caps dropped, no-new-privileges | `test-lab-lifecycle.sh` |
| Network sniffing | VM isolation + AppArmor deny raw sockets | `test-security-isolation.sh` |
| Resource abuse | LimitRange + ResourceQuota + VM limits | `test-lab-lifecycle.sh` |

> See **[Security Audit](docs/security-audit.md)** for the full threat model, control matrix, and known limitations.

---

## Operational Tooling

### Lab Management

```bash
./scripts/lab-list.sh              # List all labs with resource usage
./scripts/lab-list.sh --wide       # Detailed view with node distribution
./scripts/lab-logs.sh <name>       # Stream lab logs
./scripts/lab-logs.sh <name> -f    # Follow mode
./scripts/lab-exec.sh <name>       # Interactive shell inside a lab
./scripts/lab-extend.sh <name>     # Extend timeout by 1 hour
./scripts/lab-extend.sh <name> 7200 # Extend by 2 hours
```

### Platform Operations

```bash
./scripts/lab-status.sh            # Full platform health dashboard
./scripts/security-check.sh        # Verify all security controls
./scripts/node-health-check.sh     # Node diagnostics
./scripts/rotate-credentials.sh    # Rotate ECR/Cloudflare/backend tokens
./scripts/backup-cluster.sh        # Full cluster backup to tarball
./scripts/deploy-terraform.sh plan # Safe Terraform wrapper
```

### Testing

```bash
./tests/run-all-tests.sh                  # Run all 8 test suites
./tests/test-security-isolation.sh        # Just security tests
LAB_COUNT=20 ./tests/test-load.sh         # Load test with 20 concurrent labs
```

---

## Documentation

| Document | Description |
|:---------|:------------|
| **[Architecture](docs/architecture.md)** | System design, component diagrams, data flows, scheduling strategy |
| **[Fresh Install Guide](docs/fresh-install-guide.md)** | Step-by-step from bare metal to running labs |
| **[Lab Spec Reference](docs/lab-spec.md)** | Complete CRD field reference with examples |
| **[Operations Runbook](docs/runbook.md)** | Day-2 operations: add nodes, rotate certs, troubleshoot, DR |
| **[Security Audit](docs/security-audit.md)** | Threat model, controls matrix, hardening details |
| **[Requirements](docs/ephemeral-labs-requirements.md)** | Original project requirements specification |

---

## Tech Stack

| Component | Version | Role |
|:----------|:--------|:-----|
| K3s | v1.30.2 | Lightweight Kubernetes distribution |
| Kata Containers | 3.7.0 | microVM-based container runtime |
| Cloud Hypervisor | 40.0 | Lightweight VMM for Kata |
| Traefik | 28.x | Ingress controller + automatic TLS |
| Prometheus | 61.x | Metrics collection |
| Grafana | latest | Dashboards and visualization |
| Loki | 2.10.x | Log aggregation |
| Terraform | 1.7.x | AWS infrastructure as code |
| Ansible | latest | Bare metal configuration management |

---

<div align="center">

**[Get Started](docs/fresh-install-guide.md)** |
**[Run the Demo](scripts/demo.sh)** |
**[Read the Docs](docs/architecture.md)**

</div>

## Licence

**Free** on up to 3 nodes for your own use, production included.\
**Free to evaluate** for 60 days on any number of nodes (not for production).\
**Anything else** needs a paid order: [pricing](https://zyvor.dev/pricing) · sales@zyvor.dev

Source-available under the [Zyvor Production Licence v2.0](LICENSE) with the
[Free Use Addendum](FREE-USE-ADDENDUM.md). Those files are the terms; this is a summary.
Earlier releases keep the licence they shipped with.
