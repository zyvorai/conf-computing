#!/usr/bin/env bash
set -euo pipefail

# Node health check script - verifies bare metal nodes are healthy
# Can be run locally on a node or remotely via SSH
# Usage: ./node-health-check.sh [--remote user@host]

REMOTE="${1:-}"
REMOTE_HOST=""

if [ "$REMOTE" = "--remote" ] && [ -n "${2:-}" ]; then
  REMOTE_HOST="$2"
  run() { ssh "$REMOTE_HOST" "$@"; }
  echo "=== Remote Health Check: $REMOTE_HOST ==="
else
  run() { eval "$@"; }
  echo "=== Local Node Health Check ==="
fi
echo ""

ISSUES=0

check() {
  local desc="$1"
  shift
  if run "$@" &>/dev/null; then
    echo "[OK]   $desc"
  else
    echo "[FAIL] $desc"
    ISSUES=$((ISSUES + 1))
  fi
}

# System
echo "--- System ---"
check "CPU virtualization (KVM)" "test -e /dev/kvm"
check "Swap disabled" "test \$(swapon --show | wc -l) -eq 0"
check "System clock synced" "timedatectl show -p NTPSynchronized --value | grep -q yes"

# Services
echo ""
echo "--- Services ---"
check "K3s running" "systemctl is-active --quiet k3s || systemctl is-active --quiet k3s-agent"
check "UFW active" "systemctl is-active --quiet ufw"
check "Fail2ban running" "systemctl is-active --quiet fail2ban"
check "Auditd running" "systemctl is-active --quiet auditd"

# Kata/Cloud Hypervisor
echo ""
echo "--- Kata Containers ---"
check "kata-runtime binary" "which kata-runtime"
check "cloud-hypervisor binary" "which cloud-hypervisor"
check "Kata runtime check" "kata-runtime check"
check "Kata containerd config" "test -f /var/lib/rancher/k3s/agent/etc/containerd/config.toml.tmpl"

# Kernel modules
echo ""
echo "--- Kernel Modules ---"
check "br_netfilter loaded" "lsmod | grep -q br_netfilter"
check "overlay loaded" "lsmod | grep -q overlay"
check "vhost_net loaded" "lsmod | grep -q vhost_net"
check "vhost_vsock loaded" "lsmod | grep -q vhost_vsock"

# Disk space
echo ""
echo "--- Disk Space ---"
DISK_USAGE=$(run "df / --output=pcent | tail -1 | tr -d ' %'")
if [ "$DISK_USAGE" -lt 85 ]; then
  echo "[OK]   Root disk usage: ${DISK_USAGE}%"
else
  echo "[WARN] Root disk usage: ${DISK_USAGE}% (>85%)"
  ISSUES=$((ISSUES + 1))
fi

# Memory
echo ""
echo "--- Memory ---"
MEM_AVAILABLE=$(run "awk '/MemAvailable/ {print \$2}' /proc/meminfo")
MEM_TOTAL=$(run "awk '/MemTotal/ {print \$2}' /proc/meminfo")
MEM_USED_PCT=$(( (MEM_TOTAL - MEM_AVAILABLE) * 100 / MEM_TOTAL ))
if [ "$MEM_USED_PCT" -lt 80 ]; then
  echo "[OK]   Memory usage: ${MEM_USED_PCT}%"
else
  echo "[WARN] Memory usage: ${MEM_USED_PCT}% (>80%)"
  ISSUES=$((ISSUES + 1))
fi

# ECR credentials
echo ""
echo "--- ECR Credentials ---"
check "ECR cron job configured" "crontab -l 2>/dev/null | grep -q refresh-ecr-token"
check "K3s registries.yaml exists" "test -f /etc/rancher/k3s/registries.yaml"

# Network
echo ""
echo "--- Network ---"
check "IP forwarding enabled" "sysctl -n net.ipv4.ip_forward | grep -q 1"
check "Bridge nf call iptables" "sysctl -n net.bridge.bridge-nf-call-iptables | grep -q 1"

# Summary
echo ""
echo "=== Summary ==="
if [ "$ISSUES" -eq 0 ]; then
  echo "All checks passed."
else
  echo "$ISSUES issue(s) found."
  exit 1
fi
