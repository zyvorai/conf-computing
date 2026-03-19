# Architecture Overview

## System Architecture

```
                    ┌─────────────────┐
                    │  Internal       │
                    │  Backend App    │
                    │  (out of scope) │
                    └────────┬────────┘
                             │ kubectl / K8s API
                             │ (scoped kubeconfig)
                    ┌────────▼────────┐
                    │   K3s API       │
                    │   Server        │
                    │   (node1)       │
                    └────────┬────────┘
                             │
              ┌──────────────┼──────────────┐
              │              │              │
     ┌────────▼──────┐ ┌────▼────┐ ┌───────▼────────┐
     │  Bare Metal   │ │  Bare   │ │  Virtual Node  │
     │  Node 1       │ │  Metal  │ │  (Fargate)     │
     │  K3s Server   │ │  Node 2 │ │  virtual-      │
     │  + Worker     │ │  K3s    │ │  kubelet       │
     │               │ │  Agent  │ │                │
     │  ┌──────────┐ │ │         │ │  ┌──────────┐  │
     │  │Kata + CH │ │ │  ┌────┐ │ │  │ Fargate  │  │
     │  │ microVM  │ │ │  │Kata│ │ │  │ Task     │  │
     │  │ ┌──────┐ │ │ │  │ VM │ │ │  │(Firecrk) │  │
     │  │ │ Lab  │ │ │ │  │    │ │ │  │          │  │
     │  │ │ Pod  │ │ │ │  └────┘ │ │  └──────────┘  │
     │  │ └──────┘ │ │ │         │ │                │
     │  └──────────┘ │ │         │ │                │
     └──────────────┘ └─────────┘ └────────────────┘
              │              │              │
              └──────────────┼──────────────┘
                             │
                    ┌────────▼────────┐
                    │    Traefik      │
                    │    Ingress      │
                    │    Controller   │
                    └────────┬────────┘
                             │
                    ┌────────▼────────┐
                    │  Cloudflare     │
                    │  DNS            │
                    │  *.labs.domain  │
                    └─────────────────┘
```

## Components

### Compute Layer

| Component | Purpose |
|-----------|---------|
| K3s | Lightweight Kubernetes distribution |
| Kata Containers | Container runtime with hardware-level VM isolation |
| Cloud Hypervisor | VMM (Virtual Machine Monitor) for Kata - lightweight, secure |
| AWS Fargate | Burst capacity with native Firecracker isolation |
| Virtual Kubelet | Bridges K3s scheduler to Fargate for transparent burst |

### Networking Layer

| Component | Purpose |
|-----------|---------|
| Traefik | Ingress controller with automatic TLS |
| Cloudflare | DNS management + wildcard TLS |
| K8s NetworkPolicy | Per-lab network isolation |
| Flannel (K3s default) | Pod networking / CNI |

### Security Layer

| Component | Purpose |
|-----------|---------|
| Kata + Cloud Hypervisor | Hardware VM isolation per lab |
| Seccomp profiles | Syscall filtering |
| AppArmor profiles | Mandatory access control |
| NetworkPolicy | Network segmentation |
| RBAC | API access control |
| Audit logging | K8s API audit trail |

### Observability

| Component | Purpose |
|-----------|---------|
| Prometheus | Metrics collection |
| Grafana | Dashboards and visualization |
| Loki + Promtail | Log aggregation |
| Alertmanager | Alert routing |

## Lab Lifecycle

1. **Backend calls K3s API** with a `Lab` custom resource
2. **Lab Operator** watches for Lab CRD events
3. **Operator creates**: Pod (with Kata runtime), Service, IngressRoute, NetworkPolicy, DNS records
4. **K3s scheduler** places pod on bare metal (preferred) or Fargate (burst)
5. **Timeout timer** runs every 60s checking for expired labs
6. **On expiry/deletion**: Operator cleans up DNS, K8s owner references cascade-delete all resources

## Scheduling Strategy

- Bare metal nodes are **always preferred** (node affinity weight=100)
- Fargate virtual node has a `PreferNoSchedule` taint
- Lab pods tolerate the Fargate taint as fallback
- When bare metal has insufficient resources, K3s schedules to Fargate
- When Fargate labs expire and bare metal has capacity, new labs go to bare metal

## Network Isolation Model

- **Default deny**: All traffic blocked in labs namespace
- **Per-lab policy**: Only allows intra-lab and Traefik ingress traffic
- **Blocked**: Metadata endpoint (169.254.169.254), K3s API, cross-lab traffic
- **Configurable**: Outbound internet access per lab
- **DNS**: Allowed for all labs (required for functionality)
