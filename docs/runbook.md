# Operations Runbook

## Common Operations

### Add a New Bare Metal Node

1. Update `ansible/inventory/hosts` with the new node
2. Run the provisioning playbook:
   ```bash
   cd ansible
   ansible-playbook -i inventory/hosts playbooks/site.yml --limit new-node-hostname
   ```
3. Verify the node joined:
   ```bash
   kubectl get nodes
   ```
4. Label the node:
   ```bash
   kubectl label node <node-name> node.kubernetes.io/type=bare-metal
   ```

### Rotate K3s Server Certificate

1. On the K3s server node:
   ```bash
   systemctl stop k3s
   k3s certificate rotate
   systemctl start k3s
   ```
2. Update the kubeconfig:
   ```bash
   cat /etc/rancher/k3s/k3s.yaml
   ```
3. Regenerate backend kubeconfig:
   ```bash
   ./scripts/generate-backend-kubeconfig.sh > new-kubeconfig.yaml
   ```

### Rotate Cloudflare API Token

1. Generate new token in Cloudflare dashboard
2. Update the K8s secrets:
   ```bash
   kubectl create secret generic traefik-cloudflare -n traefik \
     --from-literal=email=admin@yourdomain.com \
     --from-literal=api-token=NEW_TOKEN \
     --dry-run=client -o yaml | kubectl apply -f -

   kubectl create secret generic lab-operator-secrets -n labs-system \
     --from-literal=cloudflare-api-token=NEW_TOKEN \
     --from-literal=cloudflare-zone-id=ZONE_ID \
     --dry-run=client -o yaml | kubectl apply -f -
   ```
3. Restart affected pods:
   ```bash
   kubectl rollout restart deployment traefik -n traefik
   kubectl rollout restart deployment lab-operator -n labs-system
   ```

### Rotate ECR Credentials

The ECR token refresh runs automatically via cron every 10 hours. To manually refresh:
```bash
ansible-playbook -i inventory/hosts playbooks/site.yml --tags ecr
```

## Troubleshooting

### Lab Fails to Create

1. Check operator logs:
   ```bash
   kubectl logs -n labs-system deployment/lab-operator -f
   ```
2. Check the Lab resource status:
   ```bash
   kubectl describe lab <lab-name> -n labs
   ```
3. Check pod events:
   ```bash
   kubectl describe pod <lab-name> -n labs
   ```
4. Common causes:
   - **Image pull failure**: Check ECR credentials (`/var/log/ecr-refresh.log`)
   - **Insufficient resources**: Check node capacity (`kubectl top nodes`)
   - **Kata runtime error**: Check Kata logs (`journalctl -u k3s -f` on the node)

### Lab Pod Stuck in Pending

1. Check node resources:
   ```bash
   kubectl describe nodes | grep -A 5 "Allocated resources"
   ```
2. Check if Fargate burst is working:
   ```bash
   kubectl get nodes
   # Should see "virtual-fargate" node
   systemctl status virtual-kubelet  # On master node
   ```
3. Check resource quotas:
   ```bash
   kubectl describe quota -n labs
   ```

### Kata/Cloud Hypervisor Issues

1. Verify Kata installation:
   ```bash
   kata-runtime check
   ```
2. Check Cloud Hypervisor:
   ```bash
   cloud-hypervisor --version
   ls -la /dev/kvm
   ```
3. Check containerd Kata runtime:
   ```bash
   crictl info | jq '.config.containerd.runtimes.kata'
   ```
4. View microVM logs:
   ```bash
   journalctl -u k3s -f | grep -i kata
   journalctl -u k3s -f | grep -i cloud-hypervisor
   ```

### DNS/Ingress Issues

1. Check Traefik:
   ```bash
   kubectl logs -n traefik deployment/traefik -f
   kubectl get ingressroutes -n labs
   ```
2. Verify DNS records:
   ```bash
   dig <lab-id>-<service>.labs.yourdomain.com
   ```
3. Check TLS certificate:
   ```bash
   kubectl exec -n traefik deployment/traefik -- cat /data/acme.json | jq '.letsencrypt'
   ```

### Network Policy Issues

1. Verify policies are applied:
   ```bash
   kubectl get networkpolicies -n labs
   ```
2. Test connectivity from a lab pod:
   ```bash
   # This should work (DNS):
   kubectl exec -n labs <pod> -- nslookup google.com
   # This should be blocked (metadata):
   kubectl exec -n labs <pod> -- curl -s 169.254.169.254
   # This should be blocked (K3s API):
   kubectl exec -n labs <pod> -- curl -sk https://10.43.0.1:443
   ```

## Disaster Recovery

### K3s Server Recovery

If the K3s server node is lost:

1. Restore from the latest etcd snapshot:
   ```bash
   k3s server --cluster-reset --cluster-reset-restore-path=/path/to/snapshot
   ```
2. Re-run Ansible to ensure configuration:
   ```bash
   ansible-playbook -i inventory/hosts playbooks/site.yml --tags k3s-server
   ```
3. Rejoin agent nodes:
   ```bash
   ansible-playbook -i inventory/hosts playbooks/site.yml --tags k3s-agent
   ```

### Full Cluster Rebuild

1. Provision bare metal:
   ```bash
   ansible-playbook -i inventory/hosts playbooks/site.yml
   ```
2. Apply K8s base resources:
   ```bash
   kubectl apply -k kubernetes/base/
   ```
3. Deploy Helm charts:
   ```bash
   cd helm && helmfile apply
   ```
4. Deploy operator:
   ```bash
   kubectl apply -f kubernetes/operator/deployment.yaml
   ```
5. Regenerate backend kubeconfig and distribute to internal team

### Etcd Backup

K3s automatically creates etcd snapshots. To manually create one:
```bash
k3s etcd-snapshot save --name manual-backup
```

Snapshots are stored in `/var/lib/rancher/k3s/server/db/snapshots/`.
