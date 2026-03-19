# Lab Specification Reference

> Complete API reference for the `Lab` Custom Resource Definition.

---

## Table of Contents

- [Overview](#overview)
- [API Details](#api-details)
- [Spec Fields](#spec-fields)
- [Status Fields](#status-fields-read-only)
- [Examples](#examples)
- [CLI Quick Reference](#cli-quick-reference)
- [URL Pattern](#url-pattern)
- [Validation Rules](#validation-rules)

---

## Overview

Labs are managed as Kubernetes Custom Resources. The internal backend creates labs by applying `Lab` resources to the K8s API using a scoped kubeconfig. The Lab Operator watches for these resources and automatically provisions all underlying infrastructure.

```
kubectl apply ──> Lab CRD ──> Operator ──> Pod + Service + Ingress + DNS + NetworkPolicy
```

---

## API Details

| Property | Value |
|:---------|:------|
| **API Group** | `labs.ephemeral.io` |
| **API Version** | `v1alpha1` |
| **Kind** | `Lab` |
| **Plural** | `labs` |
| **Short Name** | `lb` |
| **Scope** | Namespaced (`labs`) |

---

## Spec Fields

### Top-Level

| Field | Type | Default | Required | Description |
|:------|:-----|:--------|:---------|:------------|
| `spec.timeout` | `integer` | `3600` | No | Seconds before auto-destroy. Min: 300 (5m), Max: 86400 (24h) |
| `spec.resources` | `object` | see below | No | MicroVM resource allocation |
| `spec.containers` | `array` | - | **Yes** | List of containers (min: 1) |
| `spec.secrets` | `array` | `[]` | No | Secrets to create and mount |
| `spec.networkPolicy` | `object` | see below | No | Outbound network access control |
| `spec.multiVM` | `boolean` | `false` | No | Enable multi-microVM mode |
| `spec.vmGroups` | `array` | `[]` | No | VM group definitions (when multiVM=true) |

### `spec.resources`

| Field | Type | Default | Description |
|:------|:-----|:--------|:------------|
| `cpu` | `string` | `"2"` | CPU cores for the microVM |
| `memory` | `string` | `"4Gi"` | Memory (Gi or Mi suffix) |
| `disk` | `string` | `"20Gi"` | Ephemeral disk size |

### `spec.containers[]`

| Field | Type | Required | Description |
|:------|:-----|:---------|:------------|
| `name` | `string` | **Yes** | Unique container name |
| `image` | `string` | **Yes** | Fully qualified image (from private ECR) |
| `command` | `string[]` | No | Override entrypoint |
| `args` | `string[]` | No | Override CMD arguments |
| `ports` | `array` | No | Exposed ports (see below) |
| `env` | `array` | No | Environment variables (`name`/`value` pairs) |
| `envFrom` | `array` | No | Env from `secretRef` or `configMapRef` |
| `volumeMounts` | `array` | No | Volume mount definitions |

### `spec.containers[].ports[]`

| Field | Type | Default | Description |
|:------|:-----|:--------|:------------|
| `name` | `string` | - | **Required.** Port name (used in URL subdomain) |
| `port` | `integer` | - | **Required.** Port number (1-65535) |
| `protocol` | `string` | `"TCP"` | `TCP` or `UDP` |
| `public` | `boolean` | `false` | If `true`, creates a public URL via Traefik |

### `spec.networkPolicy`

| Field | Type | Default | Description |
|:------|:-----|:--------|:------------|
| `allowOutbound` | `boolean` | `false` | Allow outbound internet access |
| `allowedPorts` | `array` | `[]` | Restrict outbound to specific ports (only when `allowOutbound: true`) |
| `allowedPorts[].port` | `integer` | - | Port number |
| `allowedPorts[].protocol` | `string` | `"TCP"` | `TCP` or `UDP` |

### `spec.secrets[]`

| Field | Type | Description |
|:------|:-----|:------------|
| `name` | `string` | Secret name (referenced in volumeMounts) |
| `data` | `object` | Key-value pairs (string data) |

### `spec.vmGroups[]` (multi-VM only)

| Field | Type | Description |
|:------|:-----|:------------|
| `name` | `string` | VM group name |
| `containers` | `string[]` | References to container names from `spec.containers` |
| `resources` | `object` | Override `cpu`/`memory` for this VM group |

---

## Status Fields (read-only)

These are set by the operator and can be read by the backend.

| Field | Type | Description |
|:------|:-----|:------------|
| `status.phase` | `string` | Current lifecycle phase (see below) |
| `status.urls` | `array` | Public URLs for each exposed service |
| `status.urls[].service` | `string` | Port name |
| `status.urls[].url` | `string` | Full HTTPS URL |
| `status.startTime` | `datetime` | ISO 8601 timestamp of lab creation |
| `status.expiresAt` | `datetime` | ISO 8601 timestamp of auto-destroy deadline |
| `status.node` | `string` | Node where lab is running (`node1`, `virtual-fargate`, etc.) |
| `status.conditions` | `array` | Kubernetes-style conditions |

### Phase Values

| Phase | Description |
|:------|:------------|
| `Pending` | Lab CRD created, waiting for operator |
| `Provisioning` | Operator is creating resources |
| `Running` | Lab is active and accessible |
| `Destroying` | Cleanup in progress |
| `Destroyed` | All resources removed |
| `Failed` | Provisioning failed (check conditions) |

---

## Examples

### Single Container Lab

```yaml
apiVersion: labs.ephemeral.io/v1alpha1
kind: Lab
metadata:
  name: web-lab-001
  namespace: labs
spec:
  timeout: 3600
  resources:
    cpu: "2"
    memory: "4Gi"
    disk: "20Gi"
  containers:
    - name: workspace
      image: 123456789012.dkr.ecr.us-east-1.amazonaws.com/lab-workspace:latest
      ports:
        - name: http
          port: 8080
          public: true
      env:
        - name: WELCOME_MSG
          value: "Hello!"
  networkPolicy:
    allowOutbound: false
```

### Multi-Container Lab (IDE + Database + App)

```yaml
apiVersion: labs.ephemeral.io/v1alpha1
kind: Lab
metadata:
  name: fullstack-lab-042
  namespace: labs
spec:
  timeout: 7200                    # 2 hours
  resources:
    cpu: "4"
    memory: "8Gi"
  containers:
    - name: ide
      image: 123456789012.dkr.ecr.us-east-1.amazonaws.com/lab-ide:latest
      ports:
        - name: ide
          port: 8443
          public: true             # https://fullstack-lab-042-ide.labs.domain.com
      env:
        - name: PASSWORD
          value: "changeme"
    - name: database
      image: 123456789012.dkr.ecr.us-east-1.amazonaws.com/lab-postgres:15
      ports:
        - name: db
          port: 5432
          public: false            # Internal only (accessible via localhost)
      env:
        - name: POSTGRES_PASSWORD
          value: "labpassword"
    - name: app
      image: 123456789012.dkr.ecr.us-east-1.amazonaws.com/lab-app:latest
      ports:
        - name: app
          port: 3000
          public: true             # https://fullstack-lab-042-app.labs.domain.com
      env:
        - name: DATABASE_URL
          value: "postgresql://postgres:labpassword@localhost:5432/labdb"
  networkPolicy:
    allowOutbound: true
    allowedPorts:
      - port: 443
        protocol: TCP
      - port: 80
        protocol: TCP
```

### SSH Lab

```yaml
apiVersion: labs.ephemeral.io/v1alpha1
kind: Lab
metadata:
  name: ssh-lab-099
  namespace: labs
spec:
  timeout: 3600
  containers:
    - name: terminal
      image: 123456789012.dkr.ecr.us-east-1.amazonaws.com/lab-terminal:latest
      ports:
        - name: ssh
          port: 22
          public: true             # TCP passthrough via Traefik
        - name: web-terminal
          port: 7681
          public: true             # https://ssh-lab-099-web-terminal.labs.domain.com
      env:
        - name: SSH_PUBLIC_KEY
          value: "ssh-ed25519 AAAA... user@example.com"
  networkPolicy:
    allowOutbound: true
```

### Lab with Mounted Secrets

```yaml
apiVersion: labs.ephemeral.io/v1alpha1
kind: Lab
metadata:
  name: secret-lab-007
  namespace: labs
spec:
  timeout: 3600
  containers:
    - name: workspace
      image: 123456789012.dkr.ecr.us-east-1.amazonaws.com/lab-workspace:latest
      volumeMounts:
        - name: credentials
          mountPath: /etc/lab-secrets
          readOnly: true
  secrets:
    - name: credentials
      data:
        api-key: "sk-1234567890"
        config.json: '{"endpoint": "https://api.example.com"}'
```

---

## CLI Quick Reference

```bash
# Create a lab
kubectl apply -f lab.yaml

# List all labs
kubectl get labs -n labs
kubectl get labs -n labs -o wide

# Check lab status and URLs
kubectl get lab <name> -n labs -o jsonpath='{.status.phase}'
kubectl get lab <name> -n labs -o jsonpath='{.status.urls}'

# Watch lab creation
kubectl get labs -n labs -w

# View lab details
kubectl describe lab <name> -n labs

# Delete a lab
kubectl delete lab <name> -n labs

# Extend a lab (using helper script)
./scripts/lab-extend.sh <name> 3600

# View lab logs
./scripts/lab-logs.sh <name> -f

# Shell into a lab
./scripts/lab-exec.sh <name>
```

---

## URL Pattern

Each public port generates a unique subdomain:

```
https://<lab-name>-<port-name>.labs.<domain>
```

| Lab | Port | Generated URL |
|:----|:-----|:--------------|
| `web-lab-001` | `http` | `https://web-lab-001-http.labs.domain.com` |
| `fullstack-042` | `ide` | `https://fullstack-042-ide.labs.domain.com` |
| `fullstack-042` | `app` | `https://fullstack-042-app.labs.domain.com` |
| `ssh-lab-099` | `ssh` | TCP passthrough (dedicated port) |

---

## Validation Rules

The admission webhook enforces these rules before lab creation:

| Rule | Limit |
|:-----|:------|
| Lab name length | Max 53 characters (DNS subdomain limit) |
| Lab name pattern | `[a-z0-9][a-z0-9-]*[a-z0-9]` |
| Containers per lab | Max 10 |
| Ports per container | Max 10 |
| Env vars per container | Max 50 |
| CPU per lab | Max 8 cores |
| Memory per lab | Max 16Gi |
| Timeout | 300s - 86400s (5 min - 24 hours) |
| Port range | 1 - 65535 |
| Duplicate port names | Not allowed across all containers |
| Reserved port names | `metrics`, `health`, `readiness` |
| `allowedPorts` without `allowOutbound` | Not allowed |
