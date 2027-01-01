<p align="center"><img src="docs/assets/hero.svg" alt="Training Labs: Hardware-isolated labs that destroy themselves." width="100%"></p>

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

[Getting Started](#getting-started) |
[Architecture](#architecture) |
[Lab Spec](docs/readme-reference.md#lab-specification) |
[Security](#security) |
[Docs](#documentation)

</div>

---

## The short version

**On-demand lab environments where every lab runs in its own microVM and disappears on a timer.**

<table>
<tr>
<td width="50%" valign="top"><b>microVM per lab</b><br>Kata Containers with Cloud Hypervisor</td>
<td width="50%" valign="top"><b>Labs as CRDs</b><br>Managed with ordinary <code>kubectl</code> workflows</td>
</tr>
<tr>
<td width="50%" valign="top"><b>Auto-destroy</b><br>Configurable timeout with automatic cleanup</td>
<td width="50%" valign="top"><b>Burst to cloud</b><br>Overflow to AWS Fargate when bare metal is full</td>
</tr>
<tr>
<td width="50%" valign="top"><b>Zero trust</b><br>Cross-lab traffic and metadata endpoints are blocked</td>
<td width="50%" valign="top"><b>Observability</b><br>Prometheus, Grafana, Loki and alerting</td>
</tr>
</table>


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

## Getting Started

### Option A: Quick Demo (Single Machine)

```bash
git clone https://github.com/zyvorai/conf-computing.git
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

# Deploy platform resources
kubectl apply -k kubernetes/base/
```

The lab operator image is not published. Building it (needs Docker), its configuration and secrets, and the Helm releases are steps 3 to 5 of the guide below.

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

## Reference

- [Repository Structure](docs/readme-reference.md#repository-structure)
- [Lab Specification](docs/readme-reference.md#lab-specification)
- [Tech Stack](docs/readme-reference.md#tech-stack)

## Licence

**Free** on up to 3 nodes for your own use, production included.\
**Free to evaluate** for 60 days on any number of nodes (not for production).\
**Anything else** needs a paid order: [pricing](https://zyvor.dev/pricing) · sales@zyvor.dev

Source-available under the [Zyvor Production Licence v2.0](LICENSE) with the
[Free Use Addendum](FREE-USE-ADDENDUM.md). Those files are the terms; this is a summary.
Earlier releases keep the licence they shipped with.
