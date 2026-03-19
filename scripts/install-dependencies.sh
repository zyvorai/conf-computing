#!/usr/bin/env bash
set -euo pipefail

# Install all dependencies on a fresh machine
# Supported: Ubuntu 20.04/22.04/24.04, Debian 11/12, Fedora 38+, RHEL 8/9, Rocky 8/9
# Usage: sudo ./install-dependencies.sh [--control-plane] [--worker] [--dev]
#
# Modes:
#   --control-plane  Install everything needed for K3s server node
#   --worker         Install everything needed for K3s agent node
#   --dev            Install dev tools (kubectl, helm, terraform, ansible) for managing the cluster remotely
#   (no flag)        Install everything

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

INSTALL_K3S=true
INSTALL_KATA=true
INSTALL_DEV=true
INSTALL_MONITORING_DEPS=true
K3S_ROLE="server"

# Detect OS
detect_os() {
  if [ -f /etc/os-release ]; then
    . /etc/os-release
    OS_ID="$ID"
    OS_VERSION="$VERSION_ID"
    OS_NAME="$PRETTY_NAME"
  else
    echo "ERROR: Cannot detect OS. /etc/os-release not found."
    exit 1
  fi

  case "$OS_ID" in
    ubuntu)
      PKG_MANAGER="apt"
      case "$OS_VERSION" in
        20.04|22.04|24.04|24.10|25.04) ;;
        *) echo "WARNING: Ubuntu $OS_VERSION not tested. Proceeding anyway..." ;;
      esac
      ;;
    debian)
      PKG_MANAGER="apt"
      ;;
    fedora)
      PKG_MANAGER="dnf"
      ;;
    rhel|rocky|almalinux|centos)
      PKG_MANAGER="dnf"
      ;;
    *)
      echo "WARNING: Unsupported OS '$OS_ID'. Will attempt to detect package manager."
      if command -v apt-get &>/dev/null; then
        PKG_MANAGER="apt"
      elif command -v dnf &>/dev/null; then
        PKG_MANAGER="dnf"
      elif command -v yum &>/dev/null; then
        PKG_MANAGER="yum"
      else
        echo "ERROR: No supported package manager found."
        exit 1
      fi
      ;;
  esac

  echo "Detected OS: $OS_NAME (ID=$OS_ID, Version=$OS_VERSION, Package manager=$PKG_MANAGER)"
}

detect_os

for arg in "$@"; do
  case "$arg" in
    --control-plane)
      K3S_ROLE="server"
      INSTALL_DEV=false
      ;;
    --worker)
      K3S_ROLE="agent"
      INSTALL_DEV=false
      INSTALL_MONITORING_DEPS=false
      ;;
    --dev)
      INSTALL_K3S=false
      INSTALL_KATA=false
      INSTALL_MONITORING_DEPS=false
      ;;
    --help|-h)
      echo "Usage: sudo $0 [--control-plane] [--worker] [--dev]"
      echo ""
      echo "  --control-plane  K3s server node dependencies"
      echo "  --worker         K3s agent node dependencies"
      echo "  --dev            Dev/management machine only (kubectl, helm, terraform, ansible)"
      echo "  (no flag)        Install everything"
      exit 0
      ;;
  esac
done

if [ "$(id -u)" -ne 0 ] && [ "$INSTALL_K3S" = true ]; then
  echo "ERROR: Run with sudo for node installation"
  echo "       Dev-only mode (--dev) can run without sudo"
  exit 1
fi

ARCH=$(uname -m)
case "$ARCH" in
  x86_64) ARCH_ALT="amd64" ;;
  aarch64) ARCH_ALT="arm64" ;;
  *) echo "Unsupported architecture: $ARCH"; exit 1 ;;
esac

echo "============================================"
echo "  Ephemeral Labs - Dependency Installer"
echo "============================================"
echo ""
echo "Architecture: $ARCH ($ARCH_ALT)"
echo "K3s: $INSTALL_K3S (role: $K3S_ROLE)"
echo "Kata: $INSTALL_KATA"
echo "Dev tools: $INSTALL_DEV"
echo ""

# ─────────────────────────────────────────────
# Base System Packages
# ─────────────────────────────────────────────
install_base() {
  echo "=== Installing base packages ==="

  if [ "$PKG_MANAGER" = "apt" ]; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y \
      apt-transport-https \
      ca-certificates \
      curl \
      gnupg \
      lsb-release \
      jq \
      unzip \
      wget \
      git \
      make \
      htop \
      iotop \
      net-tools \
      ipvsadm \
      conntrack \
      socat \
      nfs-common \
      open-iscsi \
      fail2ban \
      ufw \
      auditd \
      apparmor \
      apparmor-utils \
      libseccomp2 \
      python3 \
      python3-pip \
      software-properties-common

    # Ubuntu-specific: install chrony instead of ntp on newer versions
    if [ "$OS_ID" = "ubuntu" ]; then
      case "$OS_VERSION" in
        24.04|24.10|25.04)
          apt-get install -y chrony
          systemctl enable --now chrony
          ;;
        *)
          apt-get install -y ntp
          systemctl enable --now ntp 2>/dev/null || true
          ;;
      esac

      # Ubuntu 24.04+ uses nftables by default - ensure iptables legacy for K3s
      if dpkg --compare-versions "${OS_VERSION:-0}" ge "24.04" 2>/dev/null; then
        apt-get install -y iptables
        update-alternatives --set iptables /usr/sbin/iptables-legacy 2>/dev/null || true
        update-alternatives --set ip6tables /usr/sbin/ip6tables-legacy 2>/dev/null || true
        echo "Configured iptables-legacy for K3s compatibility."
      fi
    fi

  elif [ "$PKG_MANAGER" = "dnf" ] || [ "$PKG_MANAGER" = "yum" ]; then
    $PKG_MANAGER install -y \
      ca-certificates \
      curl \
      gnupg2 \
      jq \
      unzip \
      wget \
      git \
      make \
      htop \
      iotop \
      net-tools \
      ipvsadm \
      conntrack-tools \
      socat \
      nfs-utils \
      iscsi-initiator-utils \
      chrony \
      fail2ban \
      audit \
      libseccomp-devel \
      python3 \
      python3-pip \
      tar

    # Firewalld instead of ufw on RHEL-family
    if command -v firewall-cmd &>/dev/null; then
      systemctl enable --now firewalld
      firewall-cmd --permanent --add-port=6443/tcp    # K3s API
      firewall-cmd --permanent --add-port=443/tcp     # HTTPS
      firewall-cmd --permanent --add-port=80/tcp      # HTTP
      firewall-cmd --permanent --add-port=8472/udp    # Flannel VXLAN
      firewall-cmd --permanent --add-port=10250/tcp   # Kubelet
      firewall-cmd --permanent --add-port=9100/tcp    # Node exporter
      firewall-cmd --reload
      echo "Firewalld configured."
    fi

    systemctl enable --now chronyd
    systemctl enable --now auditd
    systemctl enable --now iscsid

    # Disable SELinux for K3s (or set to permissive)
    if command -v setenforce &>/dev/null; then
      setenforce 0 2>/dev/null || true
      sed -i 's/^SELINUX=enforcing$/SELINUX=permissive/' /etc/selinux/config 2>/dev/null || true
      echo "SELinux set to permissive."
    fi
  fi

  echo "Base packages installed."
}

# ─────────────────────────────────────────────
# Kernel Modules & Sysctl
# ─────────────────────────────────────────────
configure_kernel() {
  echo ""
  echo "=== Configuring kernel ==="

  # Load modules
  for mod in br_netfilter overlay ip_vs ip_vs_rr ip_vs_wrr ip_vs_sh nf_conntrack vhost_net vhost_vsock; do
    modprobe "$mod" 2>/dev/null || true
  done

  cat > /etc/modules-load.d/k3s-kata.conf <<EOF
br_netfilter
overlay
ip_vs
ip_vs_rr
ip_vs_wrr
ip_vs_sh
nf_conntrack
vhost_net
vhost_vsock
EOF

  # Sysctl
  cat > /etc/sysctl.d/99-k3s.conf <<EOF
net.bridge.bridge-nf-call-iptables = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward = 1
net.ipv4.conf.all.forwarding = 1
net.ipv6.conf.all.forwarding = 1
vm.swappiness = 0
vm.overcommit_memory = 1
fs.inotify.max_user_instances = 8192
fs.inotify.max_user_watches = 524288
EOF

  cat > /etc/sysctl.d/99-security.conf <<EOF
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.icmp_echo_ignore_broadcasts = 1
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.conf.default.accept_source_route = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv4.conf.all.log_martians = 1
net.ipv4.tcp_syncookies = 1
kernel.randomize_va_space = 2
kernel.kptr_restrict = 2
kernel.yama.ptrace_scope = 2
kernel.dmesg_restrict = 1
fs.protected_hardlinks = 1
fs.protected_symlinks = 1
EOF

  sysctl --system

  # Disable swap
  swapoff -a
  sed -i '/\sswap\s/d' /etc/fstab

  echo "Kernel configured."
}

# ─────────────────────────────────────────────
# KVM Check
# ─────────────────────────────────────────────
check_kvm() {
  echo ""
  echo "=== Checking KVM support ==="

  if grep -cE '(vmx|svm)' /proc/cpuinfo > /dev/null 2>&1; then
    echo "CPU virtualization supported."
  else
    echo "WARNING: CPU virtualization (vmx/svm) not detected!"
    echo "Kata Containers requires hardware virtualization."
    echo "If running in a VM, enable nested virtualization."
  fi

  if [ -e /dev/kvm ]; then
    echo "/dev/kvm exists."
    chmod 666 /dev/kvm
  else
    echo "WARNING: /dev/kvm not found. Loading kvm modules..."
    modprobe kvm 2>/dev/null || true
    modprobe kvm_intel 2>/dev/null || modprobe kvm_amd 2>/dev/null || true
    if [ -e /dev/kvm ]; then
      echo "/dev/kvm now available."
      chmod 666 /dev/kvm
    else
      echo "ERROR: Cannot create /dev/kvm. Kata will not work."
    fi
  fi
}

# ─────────────────────────────────────────────
# K3s
# ─────────────────────────────────────────────
K3S_VERSION="${K3S_VERSION:-v1.30.2+k3s1}"

install_k3s_server() {
  echo ""
  echo "=== Installing K3s server ($K3S_VERSION) ==="

  if command -v k3s &>/dev/null; then
    CURRENT=$(k3s --version | awk '{print $3}')
    echo "K3s already installed: $CURRENT"
    if [ "$CURRENT" = "$K3S_VERSION" ]; then
      echo "Version matches, skipping."
      return
    fi
    echo "Upgrading to $K3S_VERSION..."
  fi

  mkdir -p /etc/rancher/k3s

  cat > /etc/rancher/k3s/config.yaml <<EOF
write-kubeconfig-mode: "0644"
disable:
  - traefik
  - servicelb
kubelet-arg:
  - "max-pods=110"
  - "eviction-hard=memory.available<500Mi,nodefs.available<10%"
kube-apiserver-arg:
  - "anonymous-auth=false"
  - "enable-admission-plugins=NodeRestriction,PodSecurityAdmission"
protect-kernel-defaults: true
secrets-encryption: true
EOF

  curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="$K3S_VERSION" sh -s - server

  # Wait for K3s
  echo "Waiting for K3s to be ready..."
  local retries=0
  until k3s kubectl get nodes &>/dev/null || [ $retries -ge 30 ]; do
    sleep 5
    ((retries++))
  done

  if k3s kubectl get nodes &>/dev/null; then
    echo "K3s server is ready."
    k3s kubectl get nodes
  else
    echo "ERROR: K3s did not start within 150 seconds."
    journalctl -u k3s --no-pager -n 50
    exit 1
  fi

  # Copy kubeconfig for local use
  mkdir -p "$HOME/.kube"
  cp /etc/rancher/k3s/k3s.yaml "$HOME/.kube/config"
  chmod 600 "$HOME/.kube/config"

  echo ""
  echo "K3s server installed."
  echo "Node token: $(cat /var/lib/rancher/k3s/server/node-token)"
}

install_k3s_agent() {
  echo ""
  echo "=== Installing K3s agent ($K3S_VERSION) ==="

  if [ -z "${K3S_URL:-}" ] || [ -z "${K3S_TOKEN:-}" ]; then
    echo "ERROR: K3S_URL and K3S_TOKEN must be set for agent installation"
    echo ""
    echo "On the server node, get the token:"
    echo "  cat /var/lib/rancher/k3s/server/node-token"
    echo ""
    echo "Then run:"
    echo "  K3S_URL=https://<server-ip>:6443 K3S_TOKEN=<token> $0 --worker"
    exit 1
  fi

  mkdir -p /etc/rancher/k3s

  cat > /etc/rancher/k3s/config.yaml <<EOF
server: "$K3S_URL"
token: "$K3S_TOKEN"
kubelet-arg:
  - "max-pods=110"
  - "eviction-hard=memory.available<500Mi,nodefs.available<10%"
protect-kernel-defaults: true
EOF

  curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="$K3S_VERSION" sh -s - agent

  echo "K3s agent installed. Check server for node status."
}

# ─────────────────────────────────────────────
# Kata Containers + Cloud Hypervisor
# ─────────────────────────────────────────────
KATA_VERSION="${KATA_VERSION:-3.7.0}"
CLH_VERSION="${CLH_VERSION:-40.0}"

install_kata() {
  echo ""
  echo "=== Installing Kata Containers ($KATA_VERSION) + Cloud Hypervisor ($CLH_VERSION) ==="

  if command -v kata-runtime &>/dev/null; then
    echo "Kata already installed."
    kata-runtime --version
  else
    echo "Downloading Kata Containers..."
    curl -fsSL "https://github.com/kata-containers/kata-containers/releases/download/${KATA_VERSION}/kata-static-${KATA_VERSION}-${ARCH}.tar.xz" \
      -o /tmp/kata-static.tar.xz

    echo "Extracting..."
    tar xf /tmp/kata-static.tar.xz -C /
    rm /tmp/kata-static.tar.xz

    # Symlinks
    ln -sf /opt/kata/bin/kata-runtime /usr/local/bin/kata-runtime
    ln -sf /opt/kata/bin/kata-monitor /usr/local/bin/kata-monitor
    ln -sf /opt/kata/bin/containerd-shim-kata-v2 /usr/local/bin/containerd-shim-kata-v2
  fi

  # Cloud Hypervisor
  if command -v cloud-hypervisor &>/dev/null; then
    echo "Cloud Hypervisor already installed."
  else
    echo "Downloading Cloud Hypervisor..."
    curl -fsSL "https://github.com/cloud-hypervisor/cloud-hypervisor/releases/download/v${CLH_VERSION}/cloud-hypervisor-static" \
      -o /opt/kata/bin/cloud-hypervisor
    chmod +x /opt/kata/bin/cloud-hypervisor
    ln -sf /opt/kata/bin/cloud-hypervisor /usr/local/bin/cloud-hypervisor
  fi

  # Configure Kata to use Cloud Hypervisor
  mkdir -p /etc/kata-containers

  cat > /etc/kata-containers/configuration-clh.toml <<'TOML'
[hypervisor.clh]
path = "/opt/kata/bin/cloud-hypervisor"
kernel = "/opt/kata/share/kata-containers/vmlinux.container"
image = "/opt/kata/share/kata-containers/kata-containers.img"
default_vcpus = 1
default_maxvcpus = 0
default_memory = 2048
block_device_driver = "virtio-blk"
shared_fs = "virtio-fs"
virtio_fs_daemon = "/opt/kata/libexec/kata-qemu/virtiofsd"
valid_hypervisor_paths = ["/opt/kata/bin/cloud-hypervisor"]
enable_annotations = ["default_vcpus", "default_memory"]
sandbox_cgroup_only = true

[agent.kata]
enable_tracing = false
debug_console_enabled = false

[runtime]
enable_debug = false
internetworking_model = "tcfilter"
disable_guest_seccomp = false
sandbox_cgroup_only = true
static_sandbox_resource_mgmt = true
TOML

  ln -sf /etc/kata-containers/configuration-clh.toml /etc/kata-containers/configuration.toml

  # Configure containerd for Kata (K3s containerd)
  K3S_CONTAINERD_DIR="/var/lib/rancher/k3s/agent/etc/containerd"
  mkdir -p "$K3S_CONTAINERD_DIR"

  if [ -f "$K3S_CONTAINERD_DIR/config.toml.tmpl" ]; then
    if ! grep -q "kata" "$K3S_CONTAINERD_DIR/config.toml.tmpl"; then
      cat >> "$K3S_CONTAINERD_DIR/config.toml.tmpl" <<'EOF'

[plugins."io.containerd.grpc.v1.cri".containerd.runtimes.kata]
  runtime_type = "io.containerd.kata.v2"
  privileged_without_host_devices = true
  pod_annotations = ["io.katacontainers.*"]
  [plugins."io.containerd.grpc.v1.cri".containerd.runtimes.kata.options]
    ConfigPath = "/etc/kata-containers/configuration-clh.toml"
EOF
    fi
  else
    cat > "$K3S_CONTAINERD_DIR/config.toml.tmpl" <<'EOF'
[plugins."io.containerd.grpc.v1.cri".containerd.runtimes.kata]
  runtime_type = "io.containerd.kata.v2"
  privileged_without_host_devices = true
  pod_annotations = ["io.katacontainers.*"]
  [plugins."io.containerd.grpc.v1.cri".containerd.runtimes.kata.options]
    ConfigPath = "/etc/kata-containers/configuration-clh.toml"
EOF
  fi

  # Restart K3s to pick up containerd config
  if systemctl is-active --quiet k3s; then
    systemctl restart k3s
    echo "Restarted K3s to load Kata runtime."
  elif systemctl is-active --quiet k3s-agent; then
    systemctl restart k3s-agent
    echo "Restarted K3s agent to load Kata runtime."
  fi

  # Verify
  echo ""
  echo "Verifying Kata installation..."
  if kata-runtime check 2>/dev/null; then
    echo "Kata runtime check: PASSED"
  else
    echo "WARNING: kata-runtime check failed. Check KVM and kernel support."
  fi

  echo "Kata + Cloud Hypervisor installed."
}

# ─────────────────────────────────────────────
# kubectl
# ─────────────────────────────────────────────
install_kubectl() {
  echo ""
  echo "=== Installing kubectl ==="

  if command -v kubectl &>/dev/null; then
    echo "kubectl already installed: $(kubectl version --client --short 2>/dev/null || kubectl version --client -o yaml | grep gitVersion | awk '{print $2}')"
    return
  fi

  curl -fsSL "https://dl.k8s.io/release/$(curl -fsSL https://dl.k8s.io/release/stable.txt)/bin/linux/${ARCH_ALT}/kubectl" \
    -o /usr/local/bin/kubectl
  chmod +x /usr/local/bin/kubectl
  echo "kubectl installed: $(kubectl version --client --short 2>/dev/null || true)"
}

# ─────────────────────────────────────────────
# Helm
# ─────────────────────────────────────────────
install_helm() {
  echo ""
  echo "=== Installing Helm ==="

  if command -v helm &>/dev/null; then
    echo "Helm already installed: $(helm version --short)"
    return
  fi

  curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
  echo "Helm installed: $(helm version --short)"
}

# ─────────────────────────────────────────────
# Helmfile
# ─────────────────────────────────────────────
install_helmfile() {
  echo ""
  echo "=== Installing Helmfile ==="

  if command -v helmfile &>/dev/null; then
    echo "Helmfile already installed."
    return
  fi

  HELMFILE_VERSION="0.167.1"
  curl -fsSL "https://github.com/helmfile/helmfile/releases/download/v${HELMFILE_VERSION}/helmfile_${HELMFILE_VERSION}_linux_${ARCH_ALT}.tar.gz" \
    | tar xz -C /usr/local/bin helmfile
  chmod +x /usr/local/bin/helmfile
  echo "Helmfile installed."
}

# ─────────────────────────────────────────────
# Terraform
# ─────────────────────────────────────────────
install_terraform() {
  echo ""
  echo "=== Installing Terraform ==="

  if command -v terraform &>/dev/null; then
    echo "Terraform already installed: $(terraform version -json | jq -r .terraform_version)"
    return
  fi

  TF_VERSION="1.7.5"
  curl -fsSL "https://releases.hashicorp.com/terraform/${TF_VERSION}/terraform_${TF_VERSION}_linux_${ARCH_ALT}.zip" \
    -o /tmp/terraform.zip
  unzip -o /tmp/terraform.zip -d /usr/local/bin/
  rm /tmp/terraform.zip
  echo "Terraform installed: $(terraform version -json | jq -r .terraform_version)"
}

# ─────────────────────────────────────────────
# Ansible
# ─────────────────────────────────────────────
install_ansible() {
  echo ""
  echo "=== Installing Ansible ==="

  if command -v ansible-playbook &>/dev/null; then
    echo "Ansible already installed: $(ansible --version | head -1)"
    return
  fi

  # Ubuntu 24.04+ requires --break-system-packages or pipx
  if [ "$OS_ID" = "ubuntu" ] && dpkg --compare-versions "${OS_VERSION:-0}" ge "23.04" 2>/dev/null; then
    apt-get install -y pipx 2>/dev/null && pipx install ansible-core && pipx ensurepath 2>/dev/null || \
    pip3 install --break-system-packages ansible
  else
    pip3 install --break-system-packages ansible 2>/dev/null || pip3 install ansible
  fi
  echo "Ansible installed: $(ansible --version | head -1)"
}

# ─────────────────────────────────────────────
# AWS CLI
# ─────────────────────────────────────────────
install_awscli() {
  echo ""
  echo "=== Installing AWS CLI ==="

  if command -v aws &>/dev/null; then
    echo "AWS CLI already installed: $(aws --version)"
    return
  fi

  curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-${ARCH}.zip" -o /tmp/awscliv2.zip
  cd /tmp && unzip -o awscliv2.zip
  /tmp/aws/install --update 2>/dev/null || /tmp/aws/install
  rm -rf /tmp/awscliv2.zip /tmp/aws
  echo "AWS CLI installed: $(aws --version)"
}

# ─────────────────────────────────────────────
# SOPS (secret management)
# ─────────────────────────────────────────────
install_sops() {
  echo ""
  echo "=== Installing SOPS ==="

  if command -v sops &>/dev/null; then
    echo "SOPS already installed."
    return
  fi

  SOPS_VERSION="3.9.0"
  curl -fsSL "https://github.com/getsops/sops/releases/download/v${SOPS_VERSION}/sops-v${SOPS_VERSION}.linux.${ARCH_ALT}" \
    -o /usr/local/bin/sops
  chmod +x /usr/local/bin/sops
  echo "SOPS installed."
}

# ─────────────────────────────────────────────
# Trivy (security scanner)
# ─────────────────────────────────────────────
install_trivy() {
  echo ""
  echo "=== Installing Trivy ==="

  if command -v trivy &>/dev/null; then
    echo "Trivy already installed."
    return
  fi

  curl -sfL https://raw.githubusercontent.com/aquasecurity/trivy/main/contrib/install.sh | sh -s -- -b /usr/local/bin
  echo "Trivy installed."
}

# ─────────────────────────────────────────────
# k9s (TUI for K8s)
# ─────────────────────────────────────────────
install_k9s() {
  echo ""
  echo "=== Installing k9s ==="

  if command -v k9s &>/dev/null; then
    echo "k9s already installed."
    return
  fi

  K9S_VERSION="0.32.5"
  curl -fsSL "https://github.com/derailed/k9s/releases/download/v${K9S_VERSION}/k9s_Linux_${ARCH_ALT}.tar.gz" \
    | tar xz -C /usr/local/bin k9s
  chmod +x /usr/local/bin/k9s
  echo "k9s installed."
}

# ─────────────────────────────────────────────
# Main
# ─────────────────────────────────────────────

if [ "$INSTALL_K3S" = true ] || [ "$INSTALL_KATA" = true ]; then
  install_base
  configure_kernel
fi

if [ "$INSTALL_KATA" = true ]; then
  check_kvm
fi

if [ "$INSTALL_K3S" = true ]; then
  if [ "$K3S_ROLE" = "server" ]; then
    install_k3s_server
  else
    install_k3s_agent
  fi
fi

if [ "$INSTALL_KATA" = true ]; then
  install_kata
fi

# Dev tools (always install kubectl/helm for all modes)
install_kubectl
install_helm
install_helmfile

if [ "$INSTALL_DEV" = true ]; then
  install_terraform
  install_ansible
  install_awscli
  install_sops
  install_trivy
  install_k9s
fi

echo ""
echo "============================================"
echo "  Installation Complete!"
echo "============================================"
echo ""
echo "Installed components:"
command -v k3s &>/dev/null && echo "  K3s:              $(k3s --version 2>/dev/null | head -1)"
command -v kata-runtime &>/dev/null && echo "  Kata Containers:  $(kata-runtime --version 2>/dev/null | head -1)"
command -v cloud-hypervisor &>/dev/null && echo "  Cloud Hypervisor: $(cloud-hypervisor --version 2>/dev/null)"
command -v kubectl &>/dev/null && echo "  kubectl:          $(kubectl version --client -o json 2>/dev/null | jq -r .clientVersion.gitVersion)"
command -v helm &>/dev/null && echo "  Helm:             $(helm version --short 2>/dev/null)"
command -v helmfile &>/dev/null && echo "  Helmfile:         installed"
command -v terraform &>/dev/null && echo "  Terraform:        $(terraform version -json 2>/dev/null | jq -r .terraform_version)"
command -v ansible &>/dev/null && echo "  Ansible:          $(ansible --version 2>/dev/null | head -1)"
command -v aws &>/dev/null && echo "  AWS CLI:          $(aws --version 2>/dev/null)"
command -v sops &>/dev/null && echo "  SOPS:             installed"
command -v trivy &>/dev/null && echo "  Trivy:            installed"
command -v k9s &>/dev/null && echo "  k9s:              installed"
echo ""

if [ "$INSTALL_K3S" = true ] && [ "$K3S_ROLE" = "server" ]; then
  echo "K3s kubeconfig: $HOME/.kube/config"
  echo "Node token:     $(cat /var/lib/rancher/k3s/server/node-token 2>/dev/null || echo 'N/A')"
  echo ""
  echo "Next steps:"
  echo "  1. Run the demo:  ./scripts/demo.sh"
  echo "  2. Add worker:    K3S_URL=https://$(hostname -I | awk '{print $1}'):6443 K3S_TOKEN=<token> sudo ./scripts/install-dependencies.sh --worker"
fi
