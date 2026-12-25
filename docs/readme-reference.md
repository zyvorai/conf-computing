# Training Labs: reference

Detail moved out of the [README](../README.md).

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

> See **[Lab Spec Reference](lab-spec.md)** for the complete field reference, multi-container examples, and multi-VM labs.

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

**[Get Started](fresh-install-guide.md)** |
**[Run the Demo](../scripts/demo.sh)** |
**[Read the Docs](architecture.md)**

</div>
