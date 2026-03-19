# Security Audit Document

## Threat Model Coverage

### Threat: Container/MicroVM Escape

| Control | Implementation | Status |
|---------|---------------|--------|
| Hardware VM isolation | Kata Containers + Cloud Hypervisor | Implemented |
| Seccomp profile | Restricted syscall allowlist | Implemented |
| AppArmor profile | Mandatory access control | Implemented |
| No privileged containers | PodSecurityAdmission enforced | Implemented |
| No host mounts | Pod spec prevents hostPath | Implemented |
| No host networking | Pod spec prevents hostNetwork | Implemented |
| Read-only root filesystem | Configurable per lab | Implemented |
| Dropped capabilities | ALL dropped, none added | Implemented |

### Threat: Lateral Movement to Other Labs

| Control | Implementation | Status |
|---------|---------------|--------|
| Network isolation | Default deny NetworkPolicy | Implemented |
| Per-lab network policy | Only intra-lab traffic allowed | Implemented |
| Separate microVMs | Each lab in its own VM | Implemented |
| No shared volumes | No PVCs allowed in labs namespace | Implemented |

### Threat: Network Sniffing

| Control | Implementation | Status |
|---------|---------------|--------|
| VM-level network isolation | Each microVM has its own network namespace | Implemented |
| Raw socket denied | AppArmor blocks raw/packet sockets | Implemented |
| No promiscuous mode | Denied at hypervisor level | Implemented |

### Threat: Attacking K3s Control Plane

| Control | Implementation | Status |
|---------|---------------|--------|
| API server blocked | NetworkPolicy blocks 10.43.0.1 | Implemented |
| No service account token | automountServiceAccountToken: false | Implemented |
| Service links disabled | enableServiceLinks: false | Implemented |
| RBAC | Labs cannot access K8s API | Implemented |
| API audit logging | All API calls logged | Implemented |

### Threat: Cloud Metadata Attack

| Control | Implementation | Status |
|---------|---------------|--------|
| Metadata endpoint blocked | NetworkPolicy blocks 169.254.169.254 | Implemented |
| IMDS blocked (Fargate) | ECS_AWSVPC_BLOCK_IMDS=true | Implemented |
| No AWS credentials in labs | Task role has deny-all policy | Implemented |

### Threat: DDoS / Resource Abuse

| Control | Implementation | Status |
|---------|---------------|--------|
| CPU/memory limits | Enforced via LimitRange + microVM | Implemented |
| ResourceQuota | Namespace-level resource caps | Implemented |
| Rate limiting | Traefik rate-limit middleware | Implemented |
| Outbound restrictions | Configurable per lab, default deny | Implemented |
| Network bandwidth | Kata/CH level enforcement | Partial |

## Host-Level Hardening

| Control | Implementation |
|---------|---------------|
| SSH hardening | Key-only auth, root login disabled, max 3 retries |
| Firewall (UFW) | Default deny ingress, only required ports open |
| Kernel hardening | Sysctl tuning (ASLR, ptrace scope, dmesg restrict) |
| Disabled kernel modules | cramfs, freevxfs, hfs, usb-storage |
| Audit logging | auditd with rules for K3s, Kata, SSH, privilege changes |
| Fail2ban | SSH brute-force protection |
| File permissions | Sensitive files restricted (shadow, gshadow) |
| Automatic updates | Not implemented - recommend unattended-upgrades |

## Known Limitations

1. **Network bandwidth limiting**: Per-lab network bandwidth throttling is not fully enforced at the microVM level. Cloud Hypervisor has limited QoS controls. Consider adding tc-based rate limiting on the host.

2. **GPU workloads**: Not supported. Cloud Hypervisor has limited GPU passthrough support. Would need QEMU for GPU labs.

3. **Persistent storage**: Labs are fully ephemeral. No persistent volumes are supported. This is by design for security.

4. **Multi-VM lab networking**: Cross-microVM networking within the same lab is implemented as a good-to-have feature using pod-level network policies. Full service-mesh-style discovery is not included.

5. **Fargate security parity**: Fargate tasks do not run Kata Containers (they use Firecracker natively). Seccomp/AppArmor profiles are not applied on Fargate - Fargate's own isolation model applies instead.

6. **Automatic security scanning**: Host OS and K3s component scanning is recommended but not automated. Recommend integrating Trivy or similar into a cron job.

## Recommendations

1. Enable unattended security updates on bare metal hosts
2. Implement regular vulnerability scanning with Trivy
3. Consider adding Falco for runtime security monitoring
4. Set up log-based alerting for escape attempt patterns
5. Conduct periodic penetration testing of the lab isolation boundary
6. Rotate all credentials (Cloudflare, ECR, K3s tokens) on a regular schedule
