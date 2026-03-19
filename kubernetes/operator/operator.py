"""
Lab Operator - Reconciles Lab CRDs into Kubernetes resources.

Handles:
- Creating pods with Kata runtime for lab workloads
- Creating services and Traefik IngressRoutes for public ports
- Managing Cloudflare DNS records for lab subdomains
- Auto-destroying labs after timeout
- Cleaning up all resources on lab deletion
"""

import asyncio
import datetime
import logging
import os
from typing import Any

import kopf
import kubernetes
from kubernetes import client, config

# Configuration
LAB_DOMAIN = os.environ.get("LAB_DOMAIN", "labs.yourdomain.com")
CLOUDFLARE_API_TOKEN = os.environ.get("CLOUDFLARE_API_TOKEN", "")
CLOUDFLARE_ZONE_ID = os.environ.get("CLOUDFLARE_ZONE_ID", "")
TRAEFIK_ENTRYPOINT_WEB = os.environ.get("TRAEFIK_ENTRYPOINT_WEB", "web")
TRAEFIK_ENTRYPOINT_WEBSECURE = os.environ.get("TRAEFIK_ENTRYPOINT_WEBSECURE", "websecure")
INGRESS_IP = os.environ.get("INGRESS_IP", "")
DEFAULT_TIMEOUT = 3600
NAMESPACE = "labs"

logger = logging.getLogger(__name__)

try:
    config.load_incluster_config()
except config.ConfigException:
    config.load_kube_config()

core_v1 = client.CoreV1Api()
apps_v1 = client.AppsV1Api()
networking_v1 = client.NetworkingV1Api()
custom_api = client.CustomObjectsApi()


def build_pod_spec(lab_name: str, lab_spec: dict, owner_ref: list) -> client.V1Pod:
    """Build a Pod spec from a Lab CRD spec."""
    containers = []
    for c in lab_spec.get("containers", []):
        ports = []
        for p in c.get("ports", []):
            ports.append(client.V1ContainerPort(
                name=p["name"],
                container_port=p["port"],
                protocol=p.get("protocol", "TCP"),
            ))

        env_vars = []
        for e in c.get("env", []):
            env_vars.append(client.V1EnvVar(name=e["name"], value=e["value"]))
        # Inject lab metadata
        env_vars.extend([
            client.V1EnvVar(name="LAB_ID", value=lab_name),
            client.V1EnvVar(name="LAB_DOMAIN", value=LAB_DOMAIN),
        ])

        env_from = []
        for ef in c.get("envFrom", []):
            if "secretRef" in ef:
                env_from.append(client.V1EnvFromSource(
                    secret_ref=client.V1SecretEnvSource(name=ef["secretRef"]["name"])
                ))
            if "configMapRef" in ef:
                env_from.append(client.V1EnvFromSource(
                    config_map_ref=client.V1ConfigMapEnvSource(name=ef["configMapRef"]["name"])
                ))

        volume_mounts = []
        for vm in c.get("volumeMounts", []):
            volume_mounts.append(client.V1VolumeMount(
                name=vm["name"],
                mount_path=vm["mountPath"],
                read_only=vm.get("readOnly", False),
            ))

        resources = lab_spec.get("resources", {})
        containers.append(client.V1Container(
            name=c["name"],
            image=c["image"],
            command=c.get("command"),
            args=c.get("args"),
            ports=ports or None,
            env=env_vars or None,
            env_from=env_from or None,
            volume_mounts=volume_mounts or None,
            resources=client.V1ResourceRequirements(
                requests={
                    "cpu": resources.get("cpu", "1"),
                    "memory": resources.get("memory", "2Gi"),
                },
                limits={
                    "cpu": resources.get("cpu", "2"),
                    "memory": resources.get("memory", "4Gi"),
                },
            ),
            security_context=client.V1SecurityContext(
                allow_privilege_escalation=False,
                read_only_root_filesystem=False,
                run_as_non_root=False,
                capabilities=client.V1Capabilities(
                    drop=["ALL"],
                ),
            ),
        ))

    # Build volumes from secrets
    volumes = []
    for secret in lab_spec.get("secrets", []):
        # Create the secret first
        secret_name = f"{lab_name}-{secret['name']}"
        volumes.append(client.V1Volume(
            name=secret["name"],
            secret=client.V1SecretVolumeSource(secret_name=secret_name),
        ))

    pod = client.V1Pod(
        metadata=client.V1ObjectMeta(
            name=lab_name,
            namespace=NAMESPACE,
            labels={
                "labs.ephemeral.io/lab-id": lab_name,
                "labs.ephemeral.io/managed-by": "lab-operator",
            },
            annotations={
                "labs.ephemeral.io/timeout": str(lab_spec.get("timeout", DEFAULT_TIMEOUT)),
            },
            owner_references=owner_ref,
        ),
        spec=client.V1PodSpec(
            runtime_class_name="kata-clh",
            containers=containers,
            volumes=volumes or None,
            restart_policy="Never",
            automount_service_account_token=False,
            enable_service_links=False,
            dns_policy="Default",
            security_context=client.V1PodSecurityContext(
                run_as_non_root=False,
                seccomp_profile=client.V1SeccompProfile(
                    type="Localhost",
                    localhost_profile="profiles/lab-restricted.json",
                ),
            ),
            tolerations=[
                # Allow scheduling on Fargate virtual node when bare metal is full
                client.V1Toleration(
                    key="ephemeral.io/burst",
                    operator="Equal",
                    value="fargate",
                    effect="PreferNoSchedule",
                ),
            ],
            # Prefer bare metal nodes
            affinity=client.V1Affinity(
                node_affinity=client.V1NodeAffinity(
                    preferred_during_scheduling_ignored_during_execution=[
                        client.V1PreferredSchedulingTerm(
                            weight=100,
                            preference=client.V1NodeSelectorTerm(
                                match_expressions=[
                                    client.V1NodeSelectorRequirement(
                                        key="node.kubernetes.io/type",
                                        operator="NotIn",
                                        values=["fargate"],
                                    ),
                                ],
                            ),
                        ),
                    ],
                ),
            ),
        ),
    )
    return pod


def build_service(lab_name: str, container_spec: dict, owner_ref: list) -> client.V1Service:
    """Build a Service for a lab's exposed ports."""
    ports = []
    for p in container_spec.get("ports", []):
        if p.get("public", False):
            ports.append(client.V1ServicePort(
                name=p["name"],
                port=p["port"],
                target_port=p["port"],
                protocol=p.get("protocol", "TCP"),
            ))

    if not ports:
        return None

    return client.V1Service(
        metadata=client.V1ObjectMeta(
            name=f"{lab_name}-svc",
            namespace=NAMESPACE,
            labels={
                "labs.ephemeral.io/lab-id": lab_name,
                "labs.ephemeral.io/managed-by": "lab-operator",
            },
            owner_references=owner_ref,
        ),
        spec=client.V1ServiceSpec(
            selector={"labs.ephemeral.io/lab-id": lab_name},
            ports=ports,
            type="ClusterIP",
        ),
    )


def build_ingress_route(lab_name: str, service_name: str, port: dict, owner_ref: list) -> dict:
    """Build a Traefik IngressRoute for a public lab port."""
    subdomain = f"{lab_name}-{port['name']}"
    hostname = f"{subdomain}.{LAB_DOMAIN}"

    return {
        "apiVersion": "traefik.io/v1alpha1",
        "kind": "IngressRoute",
        "metadata": {
            "name": f"{lab_name}-{port['name']}-route",
            "namespace": NAMESPACE,
            "labels": {
                "labs.ephemeral.io/lab-id": lab_name,
                "labs.ephemeral.io/managed-by": "lab-operator",
            },
            "ownerReferences": owner_ref,
        },
        "spec": {
            "entryPoints": [TRAEFIK_ENTRYPOINT_WEBSECURE],
            "routes": [
                {
                    "match": f"Host(`{hostname}`)",
                    "kind": "Rule",
                    "services": [
                        {
                            "name": service_name,
                            "port": port["port"],
                        }
                    ],
                }
            ],
            "tls": {
                "certResolver": "letsencrypt",
            },
        },
    }


def build_tcp_ingress_route(lab_name: str, service_name: str, port: dict, owner_ref: list) -> dict:
    """Build a Traefik IngressRouteTCP for non-HTTP services (e.g., SSH)."""
    subdomain = f"{lab_name}-{port['name']}"
    hostname = f"{subdomain}.{LAB_DOMAIN}"

    return {
        "apiVersion": "traefik.io/v1alpha1",
        "kind": "IngressRouteTCP",
        "metadata": {
            "name": f"{lab_name}-{port['name']}-tcp-route",
            "namespace": NAMESPACE,
            "labels": {
                "labs.ephemeral.io/lab-id": lab_name,
                "labs.ephemeral.io/managed-by": "lab-operator",
            },
            "ownerReferences": owner_ref,
        },
        "spec": {
            "entryPoints": [f"tcp-{port['port']}"],
            "routes": [
                {
                    "match": "HostSNI(`*`)",
                    "services": [
                        {
                            "name": service_name,
                            "port": port["port"],
                        }
                    ],
                }
            ],
        },
    }


def build_network_policy(lab_name: str, network_spec: dict, owner_ref: list) -> client.V1NetworkPolicy:
    """Build per-lab network policy."""
    egress_rules = [
        # Always allow DNS
        client.V1NetworkPolicyEgressRule(
            ports=[
                client.V1NetworkPolicyPort(protocol="UDP", port=53),
                client.V1NetworkPolicyPort(protocol="TCP", port=53),
            ],
        ),
    ]

    if network_spec.get("allowOutbound", False):
        allowed_ports = network_spec.get("allowedPorts", [])
        if allowed_ports:
            ports = [
                client.V1NetworkPolicyPort(
                    protocol=p.get("protocol", "TCP"),
                    port=p["port"],
                )
                for p in allowed_ports
            ]
            egress_rules.append(client.V1NetworkPolicyEgressRule(
                to=[client.V1NetworkPolicyPeer(
                    ip_block=client.V1IPBlock(
                        cidr="0.0.0.0/0",
                        _except=["169.254.169.254/32", "10.43.0.0/16"],
                    ),
                )],
                ports=ports,
            ))
        else:
            egress_rules.append(client.V1NetworkPolicyEgressRule(
                to=[client.V1NetworkPolicyPeer(
                    ip_block=client.V1IPBlock(
                        cidr="0.0.0.0/0",
                        _except=["169.254.169.254/32", "10.43.0.0/16"],
                    ),
                )],
            ))

    # Allow intra-lab traffic
    egress_rules.append(client.V1NetworkPolicyEgressRule(
        to=[client.V1NetworkPolicyPeer(
            pod_selector=client.V1LabelSelector(
                match_labels={"labs.ephemeral.io/lab-id": lab_name},
            ),
        )],
    ))

    return client.V1NetworkPolicy(
        metadata=client.V1ObjectMeta(
            name=f"{lab_name}-netpol",
            namespace=NAMESPACE,
            labels={
                "labs.ephemeral.io/lab-id": lab_name,
                "labs.ephemeral.io/managed-by": "lab-operator",
            },
            owner_references=owner_ref,
        ),
        spec=client.V1NetworkPolicySpec(
            pod_selector=client.V1LabelSelector(
                match_labels={"labs.ephemeral.io/lab-id": lab_name},
            ),
            policy_types=["Ingress", "Egress"],
            ingress=[
                # Allow from Traefik
                client.V1NetworkPolicyIngressRule(
                    _from=[client.V1NetworkPolicyPeer(
                        namespace_selector=client.V1LabelSelector(
                            match_labels={"name": "traefik"},
                        ),
                    )],
                ),
                # Allow intra-lab
                client.V1NetworkPolicyIngressRule(
                    _from=[client.V1NetworkPolicyPeer(
                        pod_selector=client.V1LabelSelector(
                            match_labels={"labs.ephemeral.io/lab-id": lab_name},
                        ),
                    )],
                ),
            ],
            egress=egress_rules,
        ),
    )


async def manage_cloudflare_dns(action: str, lab_name: str, ports: list[dict]) -> list[dict]:
    """Create or delete Cloudflare DNS records for lab services."""
    import requests as req

    if not CLOUDFLARE_API_TOKEN or not CLOUDFLARE_ZONE_ID:
        logger.warning("Cloudflare credentials not configured, skipping DNS management")
        return []

    headers = {
        "Authorization": f"Bearer {CLOUDFLARE_API_TOKEN}",
        "Content-Type": "application/json",
    }
    base_url = f"https://api.cloudflare.com/client/v4/zones/{CLOUDFLARE_ZONE_ID}/dns_records"
    urls = []

    for port in ports:
        if not port.get("public", False):
            continue

        subdomain = f"{lab_name}-{port['name']}"
        hostname = f"{subdomain}.{LAB_DOMAIN}"

        if action == "create":
            resp = req.post(base_url, headers=headers, json={
                "type": "A",
                "name": hostname,
                "content": INGRESS_IP,
                "ttl": 60,
                "proxied": False,
            }, timeout=10)
            if resp.ok:
                logger.info(f"Created DNS record: {hostname} -> {INGRESS_IP}")
                urls.append({"service": port["name"], "url": f"https://{hostname}"})
            else:
                logger.error(f"Failed to create DNS record: {resp.text}")

        elif action == "delete":
            # Find and delete the record
            resp = req.get(base_url, headers=headers, params={
                "name": hostname,
                "type": "A",
            }, timeout=10)
            if resp.ok:
                for record in resp.json().get("result", []):
                    del_resp = req.delete(
                        f"{base_url}/{record['id']}",
                        headers=headers,
                        timeout=10,
                    )
                    if del_resp.ok:
                        logger.info(f"Deleted DNS record: {hostname}")
                    else:
                        logger.error(f"Failed to delete DNS record: {del_resp.text}")

    return urls


def get_owner_reference(body: dict) -> list:
    """Build owner reference from the Lab CRD."""
    return [
        {
            "apiVersion": body["apiVersion"],
            "kind": body["kind"],
            "name": body["metadata"]["name"],
            "uid": body["metadata"]["uid"],
            "controller": True,
            "blockOwnerDeletion": True,
        }
    ]


def get_owner_ref_v1(body: dict) -> list[client.V1OwnerReference]:
    """Build V1OwnerReference from the Lab CRD."""
    return [
        client.V1OwnerReference(
            api_version=body["apiVersion"],
            kind=body["kind"],
            name=body["metadata"]["name"],
            uid=body["metadata"]["uid"],
            controller=True,
            block_owner_deletion=True,
        )
    ]


@kopf.on.create("labs.ephemeral.io", "v1alpha1", "labs")
async def lab_create(body: dict, spec: dict, name: str, namespace: str, **kwargs: Any) -> dict:
    """Handle Lab creation."""
    logger.info(f"Creating lab: {name}")

    owner_ref = get_owner_ref_v1(body)
    owner_ref_dict = get_owner_reference(body)
    timeout = spec.get("timeout", DEFAULT_TIMEOUT)

    # Update status to Provisioning
    custom_api.patch_namespaced_custom_object_status(
        group="labs.ephemeral.io",
        version="v1alpha1",
        namespace=namespace,
        plural="labs",
        name=name,
        body={"status": {"phase": "Provisioning"}},
    )

    # Create secrets if specified
    for secret in spec.get("secrets", []):
        secret_name = f"{name}-{secret['name']}"
        secret_obj = client.V1Secret(
            metadata=client.V1ObjectMeta(
                name=secret_name,
                namespace=namespace,
                labels={"labs.ephemeral.io/lab-id": name},
                owner_references=owner_ref,
            ),
            string_data=secret.get("data", {}),
        )
        try:
            core_v1.create_namespaced_secret(namespace, secret_obj)
        except client.ApiException as e:
            if e.status != 409:
                raise

    # Create the pod
    pod = build_pod_spec(name, spec, owner_ref)
    try:
        core_v1.create_namespaced_pod(namespace, pod)
    except client.ApiException as e:
        if e.status != 409:
            raise

    # Collect all public ports
    all_public_ports = []
    for c in spec.get("containers", []):
        for p in c.get("ports", []):
            if p.get("public", False):
                all_public_ports.append(p)

    # Create service if there are public ports
    if all_public_ports:
        for c in spec.get("containers", []):
            svc = build_service(name, c, owner_ref)
            if svc:
                try:
                    core_v1.create_namespaced_service(namespace, svc)
                except client.ApiException as e:
                    if e.status != 409:
                        raise

        # Create IngressRoutes
        service_name = f"{name}-svc"
        for p in all_public_ports:
            if p.get("protocol", "TCP") == "TCP" and p["port"] not in [22, 2222]:
                route = build_ingress_route(name, service_name, p, owner_ref_dict)
            else:
                route = build_tcp_ingress_route(name, service_name, p, owner_ref_dict)

            try:
                custom_api.create_namespaced_custom_object(
                    group="traefik.io",
                    version="v1alpha1",
                    namespace=namespace,
                    plural="ingressroutes" if route["kind"] == "IngressRoute" else "ingressroutetcps",
                    body=route,
                )
            except client.ApiException as e:
                if e.status != 409:
                    raise

    # Create per-lab network policy
    net_spec = spec.get("networkPolicy", {})
    netpol = build_network_policy(name, net_spec, owner_ref)
    try:
        networking_v1.create_namespaced_network_policy(namespace, netpol)
    except client.ApiException as e:
        if e.status != 409:
            raise

    # Create DNS records
    urls = await manage_cloudflare_dns("create", name, all_public_ports)

    # Update status
    now = datetime.datetime.now(datetime.timezone.utc)
    expires_at = now + datetime.timedelta(seconds=timeout)

    status = {
        "status": {
            "phase": "Running",
            "startTime": now.isoformat(),
            "expiresAt": expires_at.isoformat(),
            "urls": urls,
        }
    }

    custom_api.patch_namespaced_custom_object_status(
        group="labs.ephemeral.io",
        version="v1alpha1",
        namespace=namespace,
        plural="labs",
        name=name,
        body=status,
    )

    logger.info(f"Lab {name} created successfully, expires at {expires_at.isoformat()}")
    return {"message": f"Lab {name} created", "urls": urls}


@kopf.on.delete("labs.ephemeral.io", "v1alpha1", "labs")
async def lab_delete(body: dict, spec: dict, name: str, namespace: str, **kwargs: Any) -> None:
    """Handle Lab deletion - cleanup DNS records."""
    logger.info(f"Deleting lab: {name}")

    # Delete DNS records
    all_public_ports = []
    for c in spec.get("containers", []):
        for p in c.get("ports", []):
            if p.get("public", False):
                all_public_ports.append(p)

    await manage_cloudflare_dns("delete", name, all_public_ports)

    # K8s owner references handle pod, service, ingress, netpol, secret cleanup
    logger.info(f"Lab {name} cleanup complete")


@kopf.timer("labs.ephemeral.io", "v1alpha1", "labs", interval=60)
async def lab_timeout_check(body: dict, spec: dict, name: str, namespace: str, **kwargs: Any) -> None:
    """Check if lab has exceeded its timeout and delete if so."""
    status = body.get("status", {})
    expires_at_str = status.get("expiresAt")

    if not expires_at_str or status.get("phase") in ("Destroying", "Destroyed"):
        return

    expires_at = datetime.datetime.fromisoformat(expires_at_str)
    now = datetime.datetime.now(datetime.timezone.utc)

    if now >= expires_at:
        logger.info(f"Lab {name} has expired, initiating cleanup")

        custom_api.patch_namespaced_custom_object_status(
            group="labs.ephemeral.io",
            version="v1alpha1",
            namespace=namespace,
            plural="labs",
            name=name,
            body={"status": {"phase": "Destroying"}},
        )

        custom_api.delete_namespaced_custom_object(
            group="labs.ephemeral.io",
            version="v1alpha1",
            namespace=namespace,
            plural="labs",
            name=name,
        )


@kopf.on.startup()
async def startup(**kwargs: Any) -> None:
    logger.info("Lab operator starting up")


@kopf.on.probe(id="health")
async def health_check(**kwargs: Any) -> dict:
    return {"status": "healthy"}
