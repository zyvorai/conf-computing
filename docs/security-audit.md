# Security Audit

> Comprehensive threat model coverage, implemented controls, and security posture assessment.

---

## Table of Contents

- [Threat Model](#threat-model)
- [Control Matrix](#control-matrix)
- [Host-Level Hardening](#host-level-hardening)
- [Network Security](#network-security)
- [Runtime Security](#runtime-security)
- [Known Limitations](#known-limitations)
- [Recommendations](#recommendations)
- [Compliance Mapping](#compliance-mapping)

---

## Threat Model

**Assumption:** Lab users are running **untrusted, potentially malicious code**. The platform must contain any attack within the lab boundary.

### Threat Actors

| Actor | Capability | Goal |
|:------|:-----------|:-----|
| Malicious lab user | Full root access inside their lab container | Escape isolation, access other labs or infrastructure |
| Compromised container image | Pre-built malicious payloads | Exfiltrate data, establish persistence, pivot laterally |
| Network attacker | Packet injection/sniffing within the cluster network | Intercept other labs' traffic, MITM attacks |

### Attack Vectors

```
 ┌─────────────────────────────────────────────────────────────────────┐
 │                        ATTACK SURFACE                               │
 │                                                                     │
 │  Container Escape ──────► BLOCKED by Kata VM (hardware isolation)   │
 │  Kernel Exploit ────────► BLOCKED (separate kernel per microVM)     │
 │  Lateral Movement ──────► BLOCKED by NetworkPolicy (default deny)   │
 │  Network Sniffing ──────► BLOCKED by VM isolation + AppArmor        │
 │  K3s API Attack ────────► BLOCKED by NetworkPolicy + no SA token    │
 │  Cloud Metadata ────────► BLOCKED by NetworkPolicy + IMDS disable   │
 │  Resource Abuse ────────► LIMITED by Quota + LimitRange + VM caps   │
 │  Privilege Escalation ──► BLOCKED by dropped caps + seccomp + PSA   │
 │  Host Filesystem ───────► BLOCKED by no hostPath + read-only root   │
 │  DDoS Outbound ─────────► LIMITED by rate limiting + egress policy  │
 └─────────────────────────────────────────────────────────────────────┘
```

---

## Control Matrix

### Threat: Container / MicroVM Escape

| # | Control | Implementation | Status | Test |
|:-:|:--------|:--------------|:-------|:-----|
| 1 | Hardware VM isolation | Kata Containers + Cloud Hypervisor | Implemented | `test-kata-runtime.sh` |
| 2 | Separate kernel | Each microVM boots its own Linux kernel | Implemented | `test-kata-runtime.sh` |
| 3 | Seccomp profile | Restricted syscall allowlist | Implemented | `security-profiles.yaml` |
| 4 | AppArmor profile | Mandatory access control policy | Implemented | `security-profiles.yaml` |
| 5 | No privileged containers | `PodSecurityAdmission: restricted` | Implemented | `test-lab-lifecycle.sh` |
| 6 | No host mounts | `hostPath` volumes blocked by PSA | Implemented | `test-lab-lifecycle.sh` |
| 7 | No host networking | `hostNetwork: false` enforced | Implemented | `test-lab-lifecycle.sh` |
| 8 | Capabilities dropped | `drop: [ALL]`, no additions | Implemented | `test-lab-lifecycle.sh` |
| 9 | No privilege escalation | `allowPrivilegeEscalation: false` | Implemented | `test-lab-lifecycle.sh` |

### Threat: Lateral Movement to Other Labs

| # | Control | Implementation | Status | Test |
|:-:|:--------|:--------------|:-------|:-----|
| 1 | Default deny | `default-deny-all` NetworkPolicy in `labs` namespace | Implemented | `test-security-isolation.sh` |
| 2 | Per-lab isolation | Operator creates per-lab NetworkPolicy with lab-id selector | Implemented | `test-security-isolation.sh` |
| 3 | Separate VMs | Each lab in its own microVM (no shared kernel) | Implemented | `test-kata-runtime.sh` |
| 4 | No shared storage | PVCs blocked via ResourceQuota (`persistentvolumeclaims: 0`) | Implemented | `resource-quotas.yaml` |
| 5 | Service links disabled | `enableServiceLinks: false` prevents env var leaks | Implemented | `test-lab-lifecycle.sh` |

### Threat: Network Sniffing

| # | Control | Implementation | Status | Test |
|:-:|:--------|:--------------|:-------|:-----|
| 1 | VM network isolation | Each microVM has its own network namespace | Implemented | `test-kata-runtime.sh` |
| 2 | Raw socket denied | AppArmor: `deny network raw` / `deny network packet` | Implemented | `security-profiles.yaml` |
| 3 | No promiscuous mode | Denied at hypervisor level | Implemented | N/A |

### Threat: K3s Control Plane Attack

| # | Control | Implementation | Status | Test |
|:-:|:--------|:--------------|:-------|:-----|
| 1 | API server blocked | NetworkPolicy blocks `10.43.0.1` | Implemented | `test-security-isolation.sh` |
| 2 | No SA token | `automountServiceAccountToken: false` | Implemented | `test-security-isolation.sh` |
| 3 | Service links off | `enableServiceLinks: false` | Implemented | `test-lab-lifecycle.sh` |
| 4 | RBAC | Labs have no K8s API permissions | Implemented | `rbac.yaml` |
| 5 | API audit logging | All API calls logged for forensics | Implemented | `k3s-server` role |
| 6 | Anonymous auth disabled | `--anonymous-auth=false` on API server | Implemented | `k3s-server` role |

### Threat: Cloud Metadata Attack

| # | Control | Implementation | Status | Test |
|:-:|:--------|:--------------|:-------|:-----|
| 1 | Metadata blocked (K8s) | NetworkPolicy blocks `169.254.169.254/32` | Implemented | `test-security-isolation.sh` |
| 2 | IMDS blocked (Fargate) | `ECS_AWSVPC_BLOCK_IMDS=true` | Implemented | `fargate.tf` |
| 3 | No AWS creds in labs | Task role has explicit `Deny *` policy | Implemented | `iam.tf` |

### Threat: DDoS / Resource Abuse

| # | Control | Implementation | Status | Test |
|:-:|:--------|:--------------|:-------|:-----|
| 1 | CPU/memory limits | `LimitRange` + microVM enforcement | Implemented | `test-lab-lifecycle.sh` |
| 2 | Namespace quota | `ResourceQuota` caps total pods, CPU, memory | Implemented | `resource-quotas.yaml` |
| 3 | Ingress rate limiting | Traefik `rateLimit` middleware (100 req/s) | Implemented | `middlewares.yaml` |
| 4 | Outbound default deny | `allowOutbound: false` by default | Implemented | `test-security-isolation.sh` |
| 5 | Network bandwidth | VM-level enforcement | **Partial** | N/A |

---

## Host-Level Hardening

| Category | Control | Details |
|:---------|:--------|:--------|
| **SSH** | Key-only authentication | `PasswordAuthentication no`, `PermitRootLogin no` |
| **SSH** | Brute-force protection | fail2ban: 3 attempts, 1-hour ban |
| **SSH** | Connection limits | `MaxAuthTries 3`, `ClientAliveInterval 300` |
| **Firewall** | Default deny ingress | UFW (Ubuntu/Debian) or firewalld (RHEL) |
| **Firewall** | Minimal open ports | SSH (22), K3s API (6443), HTTP/S (80/443), Flannel (8472), Kubelet (10250) |
| **Kernel** | ASLR | `kernel.randomize_va_space = 2` |
| **Kernel** | Ptrace restricted | `kernel.yama.ptrace_scope = 2` |
| **Kernel** | dmesg restricted | `kernel.dmesg_restrict = 1` |
| **Kernel** | Symlink/hardlink protection | `fs.protected_symlinks = 1`, `fs.protected_hardlinks = 1` |
| **Kernel** | SYN cookies | `net.ipv4.tcp_syncookies = 1` |
| **Kernel** | Source routing disabled | `net.ipv4.conf.all.accept_source_route = 0` |
| **Kernel** | Martian logging | `net.ipv4.conf.all.log_martians = 1` |
| **Modules** | Unnecessary modules blocked | `cramfs`, `freevxfs`, `hfs`, `hfsplus`, `jffs2`, `udf`, `usb-storage` |
| **Audit** | File integrity | auditd rules for `/etc/passwd`, `/etc/shadow`, `/etc/sudoers` |
| **Audit** | K3s monitoring | auditd rules for `/etc/rancher/`, `/var/lib/rancher/` |
| **Audit** | Kata monitoring | auditd rules for `/opt/kata/`, `/etc/kata-containers/` |
| **Audit** | Root command logging | All `execve` by euid=0 logged |
| **Permissions** | Sensitive files | `/etc/shadow`, `/etc/gshadow` set to `0600` |

---

## Network Security

### NetworkPolicy Stack

```
┌──────────────────────────────────────────────────────┐
│  1. default-deny-all        Block everything         │
│  2. allow-dns               Allow UDP/TCP 53         │
│  3. allow-traefik-ingress   Allow from traefik NS    │
│  4. block-metadata          Except 169.254.169.254   │
│  5. block-k3s-api           Except 10.43.0.1         │
│  6. <lab-id>-netpol         Per-lab: intra-lab only  │
└──────────────────────────────────────────────────────┘
```

### Blocked Destinations from Labs

| Destination | CIDR | Blocking Method |
|:------------|:-----|:---------------|
| Cloud metadata | `169.254.169.254/32` | NetworkPolicy + IMDS disable |
| K3s API | `10.43.0.1/32` | NetworkPolicy |
| K3s service CIDR | `10.43.0.0/16` | NetworkPolicy |
| Other labs | Per-pod IP | Default deny + lab-id selector |
| Host network | Node IPs | NetworkPolicy + Kata VM isolation |

---

## Runtime Security

### What Runs Inside a Lab Pod

```
┌─────────────────────────────────────────────┐
│  Kata microVM                               │
│  ┌─────────────────────────────────────────┐│
│  │  Guest kernel (separate from host)      ││
│  │  ┌───────────────────────────────────┐  ││
│  │  │  Container                        │  ││
│  │  │  - Capabilities: ALL dropped      │  ││
│  │  │  - Seccomp: restricted allowlist  │  ││
│  │  │  - AppArmor: lab-restricted       │  ││
│  │  │  - No privilege escalation        │  ││
│  │  │  - No SA token mounted            │  ││
│  │  │  - No service links               │  ││
│  │  └───────────────────────────────────┘  ││
│  └─────────────────────────────────────────┘│
└─────────────────────────────────────────────┘
```

---

## Known Limitations

| # | Limitation | Impact | Mitigation |
|:-:|:-----------|:-------|:-----------|
| 1 | **Network bandwidth limiting** | Per-lab network bandwidth not fully enforced at VM level | Consider `tc`-based rate limiting on host interfaces |
| 2 | **GPU workloads** | Cloud Hypervisor has limited GPU passthrough | Use QEMU-based Kata for GPU labs (future) |
| 3 | **Persistent storage** | Labs are fully ephemeral (no PVCs) | By design for security; use external storage APIs if needed |
| 4 | **Multi-VM lab networking** | Cross-VM within same lab uses pod-level NetworkPolicy only | Full service mesh not included |
| 5 | **Fargate security parity** | Fargate uses Firecracker, not Kata; no seccomp/AppArmor on Fargate | Fargate's native isolation is comparable |
| 6 | **Automated host scanning** | Host OS CVE scanning not automated | Ansible `security-scan.yml` playbook available for manual runs |

---

## Recommendations

| Priority | Recommendation | Status |
|:---------|:--------------|:-------|
| **High** | Enable unattended security updates on hosts | Recommended |
| **High** | Schedule regular Trivy scans via `security-scan.yml` | Available |
| **High** | Rotate credentials quarterly (Cloudflare, ECR, K3s) | Scripts provided |
| **Medium** | Add Falco for runtime security monitoring | Not yet implemented |
| **Medium** | Set up log-based alerting for escape patterns | Alertmanager configured |
| **Medium** | Periodic penetration testing of isolation boundary | Recommended |
| **Low** | Add `tc`-based network bandwidth limiting | Not yet implemented |
| **Low** | Implement audit log forwarding to SIEM | Logs available via Loki |

---

## Compliance Mapping

| Requirement | Implementation |
|:------------|:--------------|
| **Workload isolation** | Hardware VM per lab (Kata + Cloud Hypervisor) |
| **Least privilege** | Dropped capabilities, restricted seccomp, scoped RBAC |
| **Network segmentation** | Default-deny policies, per-lab microsegmentation |
| **Encryption in transit** | TLS via Traefik + Let's Encrypt for all lab URLs |
| **Secrets management** | SOPS for repo secrets; K8s secrets for runtime |
| **Audit trail** | K8s API audit logs + auditd on hosts |
| **Monitoring** | Prometheus metrics + Grafana dashboards + alerting |
| **Logging** | Centralized via Loki with configurable retention |
| **Automated recovery** | CronJob cleanup, etcd snapshots, Ansible runbooks |
| **IaC** | All infrastructure codified in Git (Terraform, Ansible, Kustomize) |
