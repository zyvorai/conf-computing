# Architecture

> Deep dive into system design, component interactions, and key design decisions.

---

## Table of Contents

- [High-Level Overview](#high-level-overview)
- [System Architecture Diagram](#system-architecture-diagram)
- [Component Details](#component-details)
- [Lab Lifecycle](#lab-lifecycle)
- [Scheduling Strategy](#scheduling-strategy)
- [Network Architecture](#network-architecture)
- [Security Architecture](#security-architecture)
- [Data Flow](#data-flow)
- [Design Decisions](#design-decisions)

---

## High-Level Overview

The platform provides secure, disposable lab environments by combining three core ideas:

1. **Kubernetes-native orchestration** - Labs are CRDs, managed by a controller, with standard K8s primitives (Pods, Services, NetworkPolicies)
2. **Hardware-level isolation** - Every lab pod runs inside its own microVM (Kata Containers + Cloud Hypervisor), giving each lab its own kernel
3. **Transparent hybrid scheduling** - Bare metal is preferred, with automatic overflow to AWS Fargate when capacity is exhausted

```
 ┌─────────────────────────────────────────────────────────────────────────┐
 │                        EPHEMERAL LABS PLATFORM                         │
 │                                                                        │
 │  ┌─────────────┐    ┌─────────────┐    ┌─────────────────────────────┐ │
 │  │   CONTROL   │    │   COMPUTE   │    │         NETWORKING          │ │
 │  │   PLANE     │    │   LAYER     │    │                             │ │
 │  │             │    │             │    │  Traefik ──> Cloudflare     │ │
 │  │  K3s API    │    │  Bare Metal │    │  NetworkPolicies            │ │
 │  │  Lab CRD    │    │  (Kata VMs) │    │  Wildcard TLS              │ │
 │  │  Operator   │    │      +      │    │  Per-lab DNS               │ │
 │  │  RBAC       │    │  Fargate    │    │                             │ │
 │  │             │    │  (burst)    │    │                             │ │
 │  └─────────────┘    └─────────────┘    └─────────────────────────────┘ │
 │                                                                        │
 │  ┌─────────────┐    ┌─────────────┐    ┌─────────────────────────────┐ │
 │  │  SECURITY   │    │ OBSERV.     │    │           IaC               │ │
 │  │             │    │             │    │                             │ │
 │  │  Kata VMs   │    │  Prometheus │    │  Terraform (AWS)           │ │
 │  │  Seccomp    │    │  Grafana    │    │  Ansible (bare metal)      │ │
 │  │  AppArmor   │    │  Loki       │    │  Kustomize (K8s)           │ │
 │  │  NetPol     │    │  Alerting   │    │  Helmfile (charts)         │ │
 │  └─────────────┘    └─────────────┘    └─────────────────────────────┘ │
 └─────────────────────────────────────────────────────────────────────────┘
```

---

## System Architecture Diagram

```
                              INTERNET
                                 │
                    ┌────────────▼────────────┐
                    │   Cloudflare DNS        │
                    │   *.labs.domain.com     │
                    │   (wildcard A record)   │
                    └────────────┬────────────┘
                                 │
                    ┌────────────▼────────────┐
                    │      Traefik Ingress     │
                    │   (TLS termination)      │
                    │   Host-based routing     │
                    │   Rate limiting          │
                    └───┬────────────────┬─────┘
                        │                │
          ┌─────────────▼──┐       ┌─────▼───────────────┐
          │  BARE METAL    │       │  AWS FARGATE         │
          │                │       │  (burst overflow)    │
          │  ┌──────────┐  │       │                      │
          │  │ Node 1   │  │       │  ┌────────────────┐  │
          │  │ K3s Srv  │  │       │  │ Fargate Task   │  │
          │  │          │  │       │  │ (Firecracker)  │  │
          │  │ ┌──────┐ │  │       │  │                │  │
          │  │ │Kata  │ │  │       │  │  ┌──────────┐  │  │
          │  │ │microVM│ │  │       │  │  │ Lab Pod  │  │  │
          │  │ │ ┌───┐ │ │  │       │  │  └──────────┘  │  │
          │  │ │ │Lab│ │ │  │       │  └────────────────┘  │
          │  │ │ └───┘ │ │  │       │                      │
          │  │ └──────┘ │  │       └──────────────────────┘
          │  └──────────┘  │
          │                │
          │  ┌──────────┐  │       ┌──────────────────────┐
          │  │ Node 2   │  │       │  OBSERVABILITY       │
          │  │ K3s Agt  │  │       │                      │
          │  │          │  │       │  Prometheus ──────┐   │
          │  │ ┌──────┐ │  │       │  Grafana    ◄─────┘   │
          │  │ │Kata  │ │  │       │  Loki + Promtail     │
          │  │ │microVM│ │  │       │  Alertmanager        │
          │  │ └──────┘ │  │       │                      │
          │  └──────────┘  │       └──────────────────────┘
          └────────────────┘
```

---

## Component Details

### Control Plane

| Component | Role | Details |
|:----------|:-----|:--------|
| **K3s API Server** | Kubernetes API | Receives Lab CRD create/delete from backend via scoped kubeconfig |
| **Lab CRD** | Resource definition | Defines the `Lab` custom resource schema (timeout, containers, ports, network policy) |
| **Lab Operator** | Reconciler | Go controller-runtime operator that watches Lab CRDs and creates Pods, Services, IngressRoutes, NetworkPolicies, DNS records. ~32Mi memory, sub-second startup, informer-based watches |
| **Validation Webhook** | Admission control | Validates lab specs before creation (name length, port conflicts, resource limits) |
| **Cleanup CronJob** | Garbage collection | Runs every 5 minutes to catch expired labs and orphaned resources |

### Compute Layer

| Component | Role | Details |
|:----------|:-----|:--------|
| **Kata Containers** | Container runtime | Provides `kata-clh` RuntimeClass; every lab pod runs in its own VM |
| **Cloud Hypervisor** | VMM | Lightweight virtual machine monitor; boots a real Linux kernel per microVM |
| **K3s Kubelet** | Node agent | Schedules pods, manages containerd with Kata runtime plugin |
| **Virtual Kubelet** | Fargate bridge | Registers a `virtual-fargate` node; translates K8s pod specs to ECS Fargate tasks |

### Networking

| Component | Role | Details |
|:----------|:-----|:--------|
| **Traefik** | Ingress controller | Host-based routing, automatic Let's Encrypt TLS via Cloudflare DNS challenge |
| **Cloudflare** | DNS provider | Dynamic A record creation/deletion per lab via API |
| **NetworkPolicies** | Isolation | Default deny in `labs` namespace; per-lab policies allow only intra-lab + Traefik ingress |
| **Flannel** | CNI | K3s default pod networking (VXLAN overlay) |

### Observability

| Component | Role | Details |
|:----------|:-----|:--------|
| **Prometheus** | Metrics | Scrapes node-exporter, kube-state-metrics, Traefik; 30-day retention |
| **Grafana** | Dashboards | Pre-built dashboards: Cluster Health, Lab Metrics |
| **Loki + Promtail** | Logging | Centralized log aggregation with 7-day retention |
| **Alertmanager** | Alerts | Node down, high capacity, lab failures, Fargate burst, security events |

---

## Lab Lifecycle

```
                    ┌──────────┐
                    │  CREATE  │  kubectl apply -f lab.yaml
                    └────┬─────┘
                         │
                    ┌────▼─────┐
                    │ Pending  │  CRD created, operator notified
                    └────┬─────┘
                         │
               ┌─────────▼─────────┐
               │   Provisioning    │  Operator creating resources:
               │                   │   - Pod (with Kata runtime)
               │                   │   - Service (ClusterIP)
               │                   │   - IngressRoute (Traefik)
               │                   │   - NetworkPolicy (per-lab)
               │                   │   - DNS record (Cloudflare)
               └─────────┬─────────┘
                         │
                    ┌────▼─────┐
                    │ Running  │  Lab is accessible via URL
                    │          │  Timer checking every 60s
                    └──┬────┬──┘
                       │    │
              Timeout ─┘    └─ kubectl delete
                       │    │
               ┌───────▼────▼───────┐
               │    Destroying      │  Operator cleanup:
               │                    │   - Delete DNS records
               │                    │   - K8s owner refs cascade-delete
               │                    │     all pods, services, routes, policies
               └────────┬───────────┘
                        │
                   ┌────▼─────┐
                   │ Destroyed│  Zero residual state
                   └──────────┘
```

**Key design choice:** All child resources (Pod, Service, IngressRoute, NetworkPolicy) have `ownerReferences` pointing to the Lab CRD. When the Lab is deleted, Kubernetes automatically garbage-collects everything.

---

## Scheduling Strategy

```
                        New Lab Pod
                             │
                     ┌───────▼───────┐
                     │  K3s Scheduler │
                     └───────┬───────┘
                             │
                  ┌──────────▼──────────┐
                  │  Bare metal nodes   │ ◄── Preferred (affinity weight=100)
                  │  have capacity?     │
                  └──┬──────────────┬───┘
                     │              │
                   Yes              No
                     │              │
              ┌──────▼──────┐  ┌───▼───────────────┐
              │ Schedule on │  │ Schedule on        │
              │ bare metal  │  │ virtual-fargate    │
              │ (Kata VM)   │  │ (Fargate task)     │
              └─────────────┘  └───────────────────┘
```

- Bare metal nodes are **always preferred** via weighted node affinity (`weight: 100`)
- The `virtual-fargate` node has a `PreferNoSchedule` taint
- Lab pods tolerate this taint as a fallback
- The internal backend's API calls are **identical** regardless of where the lab runs

---

## Network Architecture

### Ingress Flow

```
Client ──HTTPS──> Cloudflare DNS ──> Traefik (port 443)
                                       │
                                  Host(`lab-id-http.labs.domain.com`)
                                       │
                                  ClusterIP Service
                                       │
                                  Pod (inside Kata VM)
```

### Isolation Model

```
 ┌─────────────────────────────────────────────────────┐
 │                   labs namespace                     │
 │                                                      │
 │  ┌─────────────┐     X ← blocked →  ┌─────────────┐│
 │  │   Lab A      │    ╳ ╳ ╳ ╳ ╳ ╳    │   Lab B      ││
 │  │  (own VM)    │                    │  (own VM)    ││
 │  └──────┬───────┘                    └──────┬───────┘│
 │         │                                   │        │
 │         │ ◄── Traefik OK ──►                │        │
 │         │                                   │        │
 │    X ← blocked → K3s API (10.43.0.1)                │
 │    X ← blocked → Metadata (169.254.169.254)         │
 │    X ← blocked → Host network                       │
 │    ? ← configurable → Internet (per-lab policy)     │
 └─────────────────────────────────────────────────────┘
```

### URL Pattern

Each public port in a lab gets its own subdomain:

```
https://<lab-name>-<port-name>.labs.yourdomain.com
```

| Lab Name | Port Name | URL |
|:---------|:----------|:----|
| `abc123` | `http` | `https://abc123-http.labs.domain.com` |
| `abc123` | `ide` | `https://abc123-ide.labs.domain.com` |
| `abc123` | `ssh` | TCP passthrough on dedicated port |

---

## Security Architecture

### Seven Layers of Defense

```
┌─────────────────────────────────────────────────────────────────┐
│ Layer 7: Host Hardening                                         │
│   Sysctl tuning, disabled kernel modules, auditd, fail2ban     │
├─────────────────────────────────────────────────────────────────┤
│ Layer 6: API Protection                                         │
│   RBAC (scoped roles), PodSecurityAdmission (restricted)       │
├─────────────────────────────────────────────────────────────────┤
│ Layer 5: Resource Controls                                      │
│   ResourceQuota, LimitRange, per-VM CPU/memory/disk limits     │
├─────────────────────────────────────────────────────────────────┤
│ Layer 4: Network Segmentation                                   │
│   Default-deny NetworkPolicy, per-lab isolation, blocked APIs  │
├─────────────────────────────────────────────────────────────────┤
│ Layer 3: Mandatory Access Control                               │
│   AppArmor profile (deny raw sockets, mount, ptrace)           │
├─────────────────────────────────────────────────────────────────┤
│ Layer 2: Syscall Filtering                                      │
│   Seccomp allowlist (restricted set of safe syscalls)           │
├─────────────────────────────────────────────────────────────────┤
│ Layer 1: Hardware VM Isolation                                  │
│   Kata Containers + Cloud Hypervisor (separate kernel per lab) │
└─────────────────────────────────────────────────────────────────┘
```

---

## Design Decisions

| Decision | Rationale |
|:---------|:----------|
| **K3s over K8s** | Lighter footprint on bare metal; single-binary; same API compatibility |
| **Kata + Cloud Hypervisor over gVisor** | True hardware VM isolation vs. syscall interception; stronger security boundary for untrusted code |
| **Cloud Hypervisor over QEMU** | Minimal attack surface; purpose-built for cloud workloads; faster boot times |
| **CRD + Operator over raw pods** | Clean API for the backend team; automatic lifecycle management; status tracking |
| **Traefik over Nginx Ingress** | Native CRD-based routing; built-in Let's Encrypt; TCP/UDP support |
| **Virtual Kubelet over Karpenter** | Works with non-cloud bare metal as primary; Fargate is secondary/burst only |
| **Go controller-runtime** | Industry standard for K8s operators; type-safe, low memory (~32Mi), single static binary, informer-based watches with owner tracking |
| **Owner references over finalizers** | Simpler cascade deletion; no stuck resources if operator crashes |
| **Default-deny NetworkPolicy** | Zero-trust model; labs must be explicitly allowed to communicate |
