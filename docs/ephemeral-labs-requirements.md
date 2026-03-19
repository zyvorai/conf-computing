# Ephemeral Training Labs Platform - Requirements

## 1. Project Overview

Build a secure, ephemeral lab orchestration platform for running untrusted dev workloads in isolated environments. Each lab is provisioned on-demand via API, runs in hardware-isolated microVMs, and is automatically destroyed after use.

The freelancer is responsible for the infrastructure, orchestration, and DevSecOps layer only. The backend/frontend application and lab content (container images) are built by the internal team.

## 2. Architecture Summary

### Hybrid Compute Model

| Layer | Technology | Purpose |
|-------|-----------|---------|
| Fixed capacity | 2x bare metal servers -> K3s + Kata Containers + Cloud Hypervisor | Primary lab hosting with microVM-level isolation |
| Burst capacity | AWS Fargate | Overflow when bare metal is at capacity; Fargate's native Firecracker isolation replaces the need for Kata |

### Interaction Model

- The internal team's backend calls the K3s API directly (kubectl / K8s API) to create and destroy labs
- No intermediary web service required initially (may be added later by the internal team)
- The freelancer delivers the infrastructure that makes these API calls work end-to-end

## 3. Scope

### In Scope

- K3s cluster setup and configuration across bare metal nodes
- Kata Containers + Cloud Hypervisor runtime installation and configuration
- AWS Fargate integration for burst capacity (auto-scheduling when bare metal is full)
- Networking: inter-container within a microVM, cross-microVM within the same lab
- Traefik ingress controller with dynamic DNS integration (Cloudflare API)
- Wildcard DNS and TLS (e.g., `*.labs.yourdomain.com`) with per-lab subdomains
- Support for multiple URLs per lab (one per exposed service)
- Lab lifecycle management: creation via K8s-style spec, timeout-based auto-destroy (1 hour default)
- Security hardening for untrusted workloads
- Observability stack (monitoring, logging, alerting)
- Infrastructure as Code (IaC) repository with documentation

### Out of Scope (Internal Team)

- Backend/frontend application development
- Lab content creation and container image building
- Container images hosted in private AWS ECR (managed by internal team)
- User authentication and authorization
- Billing and usage tracking

## 4. Detailed Requirements

### 4.1 K3s Cluster

- Deploy K3s across 2 bare metal servers
- Configure Kata Containers as a RuntimeClass using Cloud Hypervisor as the VMM
- All lab workloads MUST run under Kata (never runc) on bare metal nodes
- K3s API must be accessible for the internal backend to submit lab specs
- RBAC configuration: provide a scoped kubeconfig for the backend to create/delete lab resources in designated namespace(s)

### 4.2 Lab Specification & Lifecycle

Labs are defined using a Kubernetes-native spec (Custom Resource Definition or similar), submitted by the internal team's backend. The spec must support:

- **Single-container labs** - one container inside one microVM
- **Multi-container labs** - multiple containers within the same microVM (pod-level)
- **Multi-microVM labs** - multiple microVMs that can communicate within the same lab (good-to-have)
- Per-lab resource limits (default: 2 vCPU, 4 GB RAM, 20 GB disk)
- List of exposed services (port + protocol) that each get a unique public URL
- Custom environment variables and mounted secrets
- Base image reference (from private ECR)

**Lifecycle:**

- **Creation**: API call to K3s (kubectl apply or equivalent)
- **Destruction**: API call to K3s (kubectl delete) OR automatic timeout after 1 hour of inactivity
- **Cleanup**: All resources (microVM, networking, DNS records, storage) fully removed on destroy - no residual state

### 4.3 Networking

**Ingress & DNS:**

- Traefik as the ingress controller
- Cloudflare API integration for dynamic DNS record creation/deletion on lab create/destroy
- Wildcard TLS certificate (Let's Encrypt or Cloudflare-origin cert) for `*.labs.<domain>`
- Each exposed service in a lab gets a unique subdomain (e.g., `<lab-id>-<service>.labs.<domain>`)
- Support for HTTP/HTTPS and arbitrary TCP services (e.g., SSH on a custom port)

**Intra-lab networking:**

- Containers within the same microVM (pod): standard localhost networking
- Cross-microVM within the same lab (good-to-have): private network namespace per lab; microVMs in the same lab can reach each other by service name; isolated from other labs

**Isolation:**

- Labs MUST NOT be able to communicate with other labs
- Labs MUST NOT be able to reach the host network, K3s control plane, or other infrastructure
- Labs MUST NOT be able to reach other cloud metadata services (169.254.169.254)
- Outbound internet access: configurable per-lab (default: restricted to specific ports/protocols)

### 4.4 AWS Fargate Burst

When bare metal capacity is exhausted, labs must automatically schedule on AWS Fargate.

- **Trigger**: K3s scheduler detects insufficient resources on bare metal nodes
- **Mechanism**: Use a virtual-kubelet provider or similar approach (e.g., AWS Virtual Kubelet for Fargate, or Karpenter-style autoscaling) so that the internal team's API calls remain identical - they always talk to K3s, and scheduling is transparent
- **Fargate specifics**:
  - Labs run as Fargate tasks with awsvpc networking
  - Same DNS/ingress pattern applies (Traefik routes to Fargate-hosted labs)
  - Same timeout and cleanup logic
  - Pull images from the same private ECR
- **Scale-down**: When Fargate-hosted labs are destroyed and bare metal has capacity, no new Fargate tasks are created - bare metal is always preferred
- **Networking**: Fargate tasks must be reachable through the same ingress layer (Traefik) so URLs work identically regardless of backend

### 4.5 Security Hardening

**Threat model**: Assume lab users are running untrusted code that may attempt:

- Container/microVM escape
- Lateral movement to other labs or host
- Network sniffing of other labs' traffic
- Attacking the K3s control plane or host OS
- DDoS or resource abuse (outbound or intra-cluster)

**Required hardening:**

- Kata + Cloud Hypervisor provides the primary isolation boundary (hardware virtualization)
- Seccomp and AppArmor profiles for all lab workloads
- Network policies enforcing per-lab isolation (no cross-lab traffic)
- Block access to cloud metadata endpoints
- Block access to K3s API from within labs
- Resource quotas enforced at microVM level (CPU, memory, disk, network bandwidth)
- Rate limiting on outbound network traffic
- Read-only root filesystem where possible
- No privileged containers, no host mounts, no host networking
- Kernel hardening on bare metal hosts (sysctl tuning, disabled unnecessary modules)
- Regular automated security scanning of host OS and K3s components

### 4.6 Observability

**Metrics**: Prometheus + Grafana

- Cluster health (node status, resource utilization)
- Per-lab resource usage (CPU, memory, disk, network)
- Lab lifecycle metrics (creation time, active count, timeout events)
- Fargate burst metrics (tasks running, cost tracking if possible)

**Logging**: Centralized log aggregation (Loki, EFK, or similar)

- K3s control plane logs
- Kata/Cloud Hypervisor runtime logs
- Traefik access and error logs
- Lab stdout/stderr (optional, may contain sensitive user data - discuss retention policy)

**Alerting**: Alerts for

- Node down / unreachable
- High resource utilization (>80% bare metal capacity)
- Lab creation failures
- Security events (escape attempts, unexpected network traffic)
- Fargate burst activation

### 4.7 Infrastructure as Code

All infrastructure must be codified and reproducible:

- **Bare metal provisioning**: Ansible (or equivalent) for OS setup, K3s install, Kata/Cloud Hypervisor configuration, security hardening
- **AWS resources**: Terraform (or Pulumi) for VPC, subnets, Fargate cluster, ECR access, IAM roles, security groups
- **K8s resources**: Helm charts or Kustomize for Traefik, observability stack, RBAC, network policies, RuntimeClass definitions
- **CI/CD**: Pipeline definitions for applying infrastructure changes (GitHub Actions, GitLab CI, or similar)
- All secrets managed via SOPS, Sealed Secrets, or AWS Secrets Manager - no plaintext secrets in repo

## 5. Deliverables

| # | Deliverable | Description |
|---|------------|-------------|
| 1 | IaC Repository | Single Git repo with all Terraform, Ansible, Helm charts, and K8s manifests |
| 2 | Documentation | Architecture doc, runbook for common operations (add node, rotate certs, troubleshoot lab failures), disaster recovery procedures |
| 3 | Lab CRD/Spec | Custom Resource Definition (or documented spec format) that the internal backend uses to create labs, with examples |
| 4 | Working Environment | Fully deployed and tested platform on the 2 bare metal servers + AWS Fargate burst |
| 5 | Security Audit | Document of security measures implemented, threat model coverage, and known limitations |
| 6 | Observability Dashboards | Pre-built Grafana dashboards for cluster health, lab metrics, and alerting rules |

## 6. Suggested Milestones

### Phase 1 - Foundation (Bare Metal + K3s + Kata)

- OS provisioning and hardening on 2 bare metal servers
- K3s cluster setup with Kata + Cloud Hypervisor
- Lab CRD and operator for lifecycle management
- Basic networking (pod-level, no ingress yet)
- Security hardening and network policies

### Phase 2 - Networking & Ingress

- Traefik ingress controller deployment
- Cloudflare DNS integration
- Wildcard TLS certificates
- Per-lab subdomain routing
- TCP service support (SSH)

### Phase 3 - AWS Fargate Burst

- Terraform for AWS VPC, ECS, IAM
- Virtual-kubelet integration
- Transparent scheduling between bare metal and Fargate
- Fargate networking through Traefik

### Phase 4 - Observability & Polish

- Prometheus + Grafana deployment
- Loki log aggregation
- Custom dashboards and alerting rules
- Security scanning automation
- Documentation and runbooks
- Integration test suite
