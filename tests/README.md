# Test Suites

> Comprehensive integration, security, and load testing for the Ephemeral Labs Platform.

---

## Overview

All tests run against a **live K3s cluster** with the Lab CRD and operator deployed. Tests create real labs, verify isolation, and clean up after themselves.

```
tests/
├── run-all-tests.sh              # Test runner (all suites)
├── lib/
│   └── test-helpers.sh           # Shared assertions and utilities
├── test-cluster-health.sh        # K3s cluster verification
├── test-lab-lifecycle.sh         # Lab CRUD + cascade deletion
├── test-security-isolation.sh    # Network isolation + threat model
├── test-kata-runtime.sh          # Kata VM + Cloud Hypervisor
├── test-burst-scheduling.sh      # Fargate virtual-kubelet
├── test-ingress-dns.sh           # Traefik + TLS + routing
├── test-observability.sh         # Prometheus + Grafana + Loki
├── test-load.sh                  # Concurrent lab stress test
└── test-operator-unit.py         # Operator unit tests (pytest)
```

---

## Quick Start

```bash
# Run all suites
./tests/run-all-tests.sh

# Run a single suite
./tests/test-security-isolation.sh

# Run specific suites
./tests/run-all-tests.sh test-cluster-health.sh test-lab-lifecycle.sh

# Load test with custom count
LAB_COUNT=20 ./tests/test-load.sh

# Unit tests
python -m pytest tests/test-operator-unit.py -v
```

---

## Test Suites

### Cluster Health (`test-cluster-health.sh`)

Verifies the K3s cluster is properly configured.

| Check | What it Validates |
|:------|:-----------------|
| Node count | At least 2 nodes, all Ready |
| Node labels | `node.kubernetes.io/type=bare-metal` present |
| System components | CoreDNS, metrics-server running |
| API server | `/healthz` returns ok, K3s version confirmed |
| Namespaces | `labs` and `labs-system` exist with PSA labels |
| CRD | Lab CRD installed and serving |
| RuntimeClass | `kata-clh` exists with correct handler |
| RBAC | ServiceAccounts, Roles, ClusterRoles present |
| Network Policies | All 5 base policies in place |
| Resource Quotas | Quota and LimitRange configured |
| Lab Operator | Deployment running with desired replicas |
| DNS | CoreDNS operational |

### Lab Lifecycle (`test-lab-lifecycle.sh`)

Full create-verify-destroy cycle.

| Check | What it Validates |
|:------|:-----------------|
| CRD creation | Lab resource accepted by API |
| Phase progression | Pending -> Provisioning -> Running |
| Pod runtime | Uses `kata-clh` RuntimeClass |
| Security context | SA token not mounted, caps dropped, no priv-esc |
| Env injection | `LAB_ID` and custom env vars present |
| Service creation | ClusterIP service on correct port |
| NetworkPolicy | Per-lab policy with correct lab-id selector |
| Owner references | Pod, Service, Policy owned by Lab CRD |
| Status fields | `startTime`, `expiresAt` populated |
| Multi-container | Both containers in same pod |
| Cascade deletion | All resources removed when Lab deleted |
| Invalid spec | Empty containers / short timeout rejected by CRD validation |
| Resource limits | Requests and limits set on containers |

### Security Isolation (`test-security-isolation.sh`)

Validates the threat model controls.

| Check | What it Validates |
|:------|:-----------------|
| Cross-lab blocked | Lab A cannot reach Lab B by pod IP |
| Metadata blocked | `169.254.169.254` unreachable from labs |
| K3s API blocked | Cluster API IP unreachable from labs |
| SA token absent | No token file mounted in lab container |
| Outbound blocked | Internet unreachable when `allowOutbound: false` |
| DNS works | Lab can resolve DNS names |
| Kata runtime | Both labs use `kata-clh` RuntimeClass |
| Kernel isolation | Lab runs a different kernel than host |
| Per-lab NetworkPolicy | Correct `lab-id` label selector |
| Pod labels | `lab-id` and `managed-by` labels present |

### Kata Runtime (`test-kata-runtime.sh`)

Verifies hardware VM isolation.

| Check | What it Validates |
|:------|:-----------------|
| RuntimeClass | `kata-clh` exists with `kata` handler and overhead |
| Kernel isolation | Guest kernel version differs from host |
| vCPU count | Guest sees allocated vCPUs via `/proc/cpuinfo` |
| Memory | Guest sees allocated memory via `/proc/meminfo` |
| Hypervisor detection | DMI product name or `/sys/hypervisor/type` check |
| Block devices | Virtio block devices present (`vd*`) |
| Network driver | Virtio-net in use |
| Node placement | Scheduled on bare-metal (not Fargate) |

### Burst Scheduling (`test-burst-scheduling.sh`)

Tests Fargate overflow behavior.

| Check | What it Validates |
|:------|:-----------------|
| Virtual node | `virtual-fargate` node exists and Ready |
| Node label | Labeled as `node.kubernetes.io/type=fargate` |
| Taint | `ephemeral.io/burst=fargate:PreferNoSchedule` |
| Bare-metal preference | Lab prefers bare-metal (affinity weight=100) |
| Toleration | Pod tolerates Fargate taint |
| Node affinity | Correct affinity expression |
| Capacity reporting | Fargate node reports allocatable resources |

### Ingress & DNS (`test-ingress-dns.sh`)

Tests Traefik and routing.

| Check | What it Validates |
|:------|:-----------------|
| Traefik deployment | Running with correct replica count |
| Service type | LoadBalancer with external endpoint |
| Entrypoints | HTTP (80) and HTTPS (443) configured |
| Middleware | Rate-limit and security-headers exist |
| IngressRoute creation | Route created for each public port |
| Non-public excluded | No route for `public: false` ports |
| TLS config | Cert resolver configured on routes |
| Service endpoint | Backend pods registered |
| URL pattern | Correct hostname in route match rules |
| Cloudflare secret | API credentials configured |

### Observability (`test-observability.sh`)

Verifies monitoring stack.

| Check | What it Validates |
|:------|:-----------------|
| Prometheus | Running, active targets, ServiceMonitors |
| PrometheusRules | Custom `ephemeral-labs-alerts` rule exists |
| Grafana | Running, custom dashboards ConfigMap present |
| Alertmanager | Running |
| Loki | Running |
| Promtail | Running on all nodes |
| Node Exporter | Running on all nodes |
| Kube State Metrics | Running |
| Metrics Server | `kubectl top nodes` works |

### Load Test (`test-load.sh`)

Concurrent lab stress test.

| Check | What it Validates |
|:------|:-----------------|
| Concurrent creation | N labs created simultaneously |
| All running | Every lab reaches Running phase |
| Average boot time | Measured per-lab creation latency |
| Node distribution | Labs spread across bare-metal nodes |
| Quota compliance | Within ResourceQuota limits |
| Unique IPs | No IP address collisions |
| Concurrent deletion | All labs deleted simultaneously |
| Full cleanup | Zero residual resources |

---

## Environment Variables

| Variable | Default | Description |
|:---------|:--------|:------------|
| `TEST_IMAGE` | `alpine:latest` | Container image used in test labs |
| `LAB_COUNT` | `5` | Number of labs for load tests |
| `NAMESPACE` | `labs` | Namespace for test labs |
| `KUBECONFIG` | system default | Path to kubeconfig |

---

## Prerequisites

- `kubectl` configured with cluster access
- `jq` installed
- Lab CRD, operator, and base resources deployed
- For Kata tests: cluster must have Kata + Cloud Hypervisor installed
- For burst tests: virtual-kubelet must be deployed
- For ingress tests: Traefik must be deployed
- For observability tests: Prometheus stack must be deployed

---

## CI Integration

Tests can run via GitHub Actions (`.github/workflows/tests.yml`):

```bash
# Trigger manually
gh workflow run tests.yml -f test_suite=security -f lab_count=10
```
