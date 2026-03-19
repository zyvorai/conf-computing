# Lab Specification Reference

## Custom Resource Definition

Labs are managed via a Kubernetes Custom Resource Definition (CRD). The internal backend creates labs by applying `Lab` resources to the K8s API.

### API Details

| Field | Value |
|-------|-------|
| API Group | `labs.ephemeral.io` |
| API Version | `v1alpha1` |
| Kind | `Lab` |
| Plural | `labs` |
| Short Name | `lb` |
| Namespace | `labs` |

### Spec Fields

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `spec.timeout` | integer | `3600` | Seconds before auto-destroy (min: 300, max: 86400) |
| `spec.resources.cpu` | string | `"2"` | CPU cores for the microVM |
| `spec.resources.memory` | string | `"4Gi"` | Memory for the microVM |
| `spec.resources.disk` | string | `"20Gi"` | Ephemeral disk size |
| `spec.containers` | array | required | List of containers in the lab |
| `spec.secrets` | array | `[]` | Secrets to mount into the lab |
| `spec.networkPolicy.allowOutbound` | boolean | `false` | Allow outbound internet |
| `spec.networkPolicy.allowedPorts` | array | `[]` | Allowed outbound ports |
| `spec.multiVM` | boolean | `false` | Multi-microVM lab |
| `spec.vmGroups` | array | `[]` | VM group definitions |

### Container Fields

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `name` | string | yes | Container name |
| `image` | string | yes | Container image (from private ECR) |
| `command` | string[] | no | Override entrypoint |
| `args` | string[] | no | Override CMD |
| `ports` | array | no | Exposed ports |
| `env` | array | no | Environment variables |
| `envFrom` | array | no | Environment from secrets/configmaps |
| `volumeMounts` | array | no | Volume mounts |

### Port Fields

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `name` | string | required | Port name (used in URL) |
| `port` | integer | required | Port number (1-65535) |
| `protocol` | string | `"TCP"` | TCP or UDP |
| `public` | boolean | `false` | Create a public URL |

### Status Fields (read-only)

| Field | Type | Description |
|-------|------|-------------|
| `status.phase` | string | Pending, Provisioning, Running, Destroying, Destroyed, Failed |
| `status.urls` | array | Public URLs for each exposed service |
| `status.startTime` | datetime | When the lab was created |
| `status.expiresAt` | datetime | When the lab will be auto-destroyed |
| `status.node` | string | Node where lab is running |

## Usage Examples

### Create a Lab
```bash
kubectl apply -f - <<EOF
apiVersion: labs.ephemeral.io/v1alpha1
kind: Lab
metadata:
  name: my-lab-abc123
  namespace: labs
spec:
  timeout: 3600
  containers:
    - name: workspace
      image: 123456789012.dkr.ecr.us-east-1.amazonaws.com/lab-workspace:latest
      ports:
        - name: http
          port: 8080
          protocol: TCP
          public: true
EOF
```

### Check Lab Status
```bash
kubectl get labs -n labs
kubectl describe lab my-lab-abc123 -n labs
```

### Get Lab URLs
```bash
kubectl get lab my-lab-abc123 -n labs -o jsonpath='{.status.urls}'
```

### Delete a Lab
```bash
kubectl delete lab my-lab-abc123 -n labs
```

### List All Active Labs
```bash
kubectl get labs -n labs -o wide
```

## URL Pattern

Each public port gets a unique subdomain:
```
https://<lab-name>-<port-name>.labs.yourdomain.com
```

Examples:
- `https://my-lab-abc123-http.labs.yourdomain.com`
- `https://my-lab-abc123-ide.labs.yourdomain.com`

For TCP services (SSH), a dedicated port is used on the ingress.
