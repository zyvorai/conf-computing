# Ephemeral Training Labs Platform

Secure, ephemeral lab orchestration platform for running untrusted dev workloads in isolated environments. Each lab is provisioned on-demand via K8s API, runs in hardware-isolated microVMs (Kata Containers + Cloud Hypervisor), and is automatically destroyed after use.

## Architecture

- **Bare Metal**: 2x servers running K3s + Kata Containers + Cloud Hypervisor
- **Burst Capacity**: AWS Fargate for overflow scheduling
- **Ingress**: Traefik with dynamic Cloudflare DNS
- **Observability**: Prometheus + Grafana + Loki
- **Security**: Hardware-level isolation, network policies, seccomp/AppArmor profiles

## Repository Structure

```
.
├── ansible/              # Bare metal provisioning & hardening
├── terraform/            # AWS infrastructure (Fargate, VPC, IAM, ECR access)
├── kubernetes/           # K8s manifests (CRDs, RBAC, network policies, RuntimeClass)
├── helm/                 # Helm charts (Traefik, observability, lab operator)
├── scripts/              # Utility scripts
├── docs/                 # Architecture docs, runbooks, security audit
└── .github/workflows/    # CI/CD pipelines
```

## Quick Start

1. **Provision bare metal servers**:
   ```bash
   cd ansible
   cp inventory/hosts.example inventory/hosts
   # Edit inventory/hosts with your server IPs
   ansible-playbook -i inventory/hosts playbooks/site.yml
   ```

2. **Deploy AWS infrastructure**:
   ```bash
   cd terraform/aws
   cp terraform.tfvars.example terraform.tfvars
   # Edit terraform.tfvars
   terraform init && terraform apply
   ```

3. **Deploy K8s resources**:
   ```bash
   cd helm
   helmfile apply
   ```

4. **Create a lab**:
   ```bash
   kubectl apply -f kubernetes/examples/single-container-lab.yaml
   ```

## Lab Specification

Labs are created via a Custom Resource Definition (CRD). See [docs/lab-spec.md](docs/lab-spec.md) for full reference.

```yaml
apiVersion: labs.ephemeral.io/v1alpha1
kind: Lab
metadata:
  name: my-lab
  namespace: labs
spec:
  timeout: 3600
  resources:
    cpu: "2"
    memory: "4Gi"
    disk: "20Gi"
  containers:
    - name: workspace
      image: <account>.dkr.ecr.<region>.amazonaws.com/lab-workspace:latest
      ports:
        - name: http
          port: 8080
          protocol: TCP
          public: true
  networkPolicy:
    allowOutbound: false
```
