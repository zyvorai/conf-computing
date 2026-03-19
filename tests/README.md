# Tests

Integration and E2E tests for the Ephemeral Labs Platform.
Requires a running K3s cluster with the lab CRD and operator deployed.

## Test Suites

| Suite | Description | Command |
|-------|-------------|---------|
| `test-cluster-health.sh` | Verify K3s cluster, nodes, components | `./test-cluster-health.sh` |
| `test-lab-lifecycle.sh` | Full lab create → verify → extend → destroy cycle | `./test-lab-lifecycle.sh` |
| `test-security-isolation.sh` | Network policies, metadata blocking, cross-lab isolation | `./test-security-isolation.sh` |
| `test-kata-runtime.sh` | Kata Containers + Cloud Hypervisor verification | `./test-kata-runtime.sh` |
| `test-burst-scheduling.sh` | Fargate burst capacity scheduling | `./test-burst-scheduling.sh` |
| `test-ingress-dns.sh` | Traefik ingress routing and DNS | `./test-ingress-dns.sh` |
| `test-observability.sh` | Prometheus, Grafana, Loki stack | `./test-observability.sh` |

## Run All Tests

```bash
./run-all-tests.sh
```

## Prerequisites

- `kubectl` configured with cluster access
- `jq` installed
- Cluster has CRDs, operator, and base resources deployed
- For Kata tests: must run from a cluster node or have SSH access
