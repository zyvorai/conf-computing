"""
Validation webhook for Lab resources.
Runs alongside the operator to validate lab specs before admission.
"""

import json
import logging
import re
from http.server import HTTPServer, BaseHTTPRequestHandler
import ssl

logger = logging.getLogger(__name__)

# Validation constants
MAX_LAB_NAME_LENGTH = 53  # K8s DNS subdomain limit for generated names
MAX_CONTAINERS = 10
MAX_PORTS_PER_CONTAINER = 10
MAX_ENV_VARS = 50
ALLOWED_PORT_RANGE = (1, 65535)
MAX_CPU_CORES = 8
MAX_MEMORY_GI = 16
VALID_NAME_PATTERN = re.compile(r'^[a-z0-9]([a-z0-9\-]*[a-z0-9])?$')
RESERVED_PORT_NAMES = {"metrics", "health", "readiness"}


def validate_lab(spec: dict, name: str) -> list[str]:
    """Validate a Lab spec and return a list of errors."""
    errors = []

    # Name validation
    if len(name) > MAX_LAB_NAME_LENGTH:
        errors.append(f"Lab name too long: {len(name)} chars (max {MAX_LAB_NAME_LENGTH})")

    if not VALID_NAME_PATTERN.match(name):
        errors.append(f"Lab name '{name}' must match DNS subdomain pattern [a-z0-9-]")

    # Containers validation
    containers = spec.get("containers", [])
    if not containers:
        errors.append("spec.containers is required and must not be empty")
        return errors

    if len(containers) > MAX_CONTAINERS:
        errors.append(f"Too many containers: {len(containers)} (max {MAX_CONTAINERS})")

    container_names = set()
    all_port_names = set()

    for i, c in enumerate(containers):
        cname = c.get("name", "")

        # Unique container names
        if cname in container_names:
            errors.append(f"Duplicate container name: '{cname}'")
        container_names.add(cname)

        # Image validation
        image = c.get("image", "")
        if not image:
            errors.append(f"Container '{cname}' missing image")
        if image.startswith("docker.io/") or ":" not in image:
            errors.append(f"Container '{cname}': use fully qualified image with tag (e.g., registry/image:tag)")

        # Ports
        ports = c.get("ports", [])
        if len(ports) > MAX_PORTS_PER_CONTAINER:
            errors.append(f"Container '{cname}' has too many ports: {len(ports)} (max {MAX_PORTS_PER_CONTAINER})")

        for p in ports:
            pname = p.get("name", "")
            if pname in all_port_names:
                errors.append(f"Duplicate port name: '{pname}'")
            if pname in RESERVED_PORT_NAMES:
                errors.append(f"Port name '{pname}' is reserved")
            all_port_names.add(pname)

            port_num = p.get("port", 0)
            if port_num < ALLOWED_PORT_RANGE[0] or port_num > ALLOWED_PORT_RANGE[1]:
                errors.append(f"Port {port_num} out of range ({ALLOWED_PORT_RANGE[0]}-{ALLOWED_PORT_RANGE[1]})")

        # Env vars
        env_vars = c.get("env", [])
        if len(env_vars) > MAX_ENV_VARS:
            errors.append(f"Container '{cname}' has too many env vars: {len(env_vars)} (max {MAX_ENV_VARS})")

        for e in env_vars:
            if e.get("name", "").startswith("KUBERNETES_"):
                errors.append(f"Env var '{e['name']}' uses reserved prefix KUBERNETES_")

    # Resources validation
    resources = spec.get("resources", {})
    cpu_str = resources.get("cpu", "2")
    try:
        cpu_val = float(cpu_str.rstrip("m")) / (1000 if cpu_str.endswith("m") else 1)
        if cpu_val > MAX_CPU_CORES:
            errors.append(f"CPU request {cpu_str} exceeds maximum ({MAX_CPU_CORES} cores)")
    except ValueError:
        errors.append(f"Invalid CPU value: {cpu_str}")

    mem_str = resources.get("memory", "4Gi")
    try:
        if mem_str.endswith("Gi"):
            mem_val = float(mem_str[:-2])
        elif mem_str.endswith("Mi"):
            mem_val = float(mem_str[:-2]) / 1024
        else:
            mem_val = 0
            errors.append(f"Memory must use Gi or Mi suffix: {mem_str}")
        if mem_val > MAX_MEMORY_GI:
            errors.append(f"Memory request {mem_str} exceeds maximum ({MAX_MEMORY_GI}Gi)")
    except ValueError:
        errors.append(f"Invalid memory value: {mem_str}")

    # Timeout validation
    timeout = spec.get("timeout", 3600)
    if timeout < 300:
        errors.append(f"Timeout {timeout}s too short (minimum 300s)")
    if timeout > 86400:
        errors.append(f"Timeout {timeout}s too long (maximum 86400s / 24h)")

    # Network policy validation
    net_policy = spec.get("networkPolicy", {})
    allowed_ports = net_policy.get("allowedPorts", [])
    if allowed_ports and not net_policy.get("allowOutbound", False):
        errors.append("allowedPorts specified but allowOutbound is false")

    # Multi-VM validation
    if spec.get("multiVM", False):
        vm_groups = spec.get("vmGroups", [])
        if not vm_groups:
            errors.append("multiVM=true but no vmGroups defined")

        referenced_containers = set()
        for vg in vm_groups:
            for ref in vg.get("containers", []):
                if ref not in container_names:
                    errors.append(f"vmGroup '{vg.get('name')}' references unknown container '{ref}'")
                if ref in referenced_containers:
                    errors.append(f"Container '{ref}' referenced in multiple vmGroups")
                referenced_containers.add(ref)

        unreferenced = container_names - referenced_containers
        if unreferenced:
            errors.append(f"Containers not assigned to any vmGroup: {unreferenced}")

    return errors


class WebhookHandler(BaseHTTPRequestHandler):
    """Handle admission webhook requests."""

    def do_POST(self):
        content_length = int(self.headers.get("Content-Length", 0))
        body = self.rfile.read(content_length)
        review = json.loads(body)

        request = review.get("request", {})
        obj = request.get("object", {})
        spec = obj.get("spec", {})
        name = obj.get("metadata", {}).get("name", "")

        errors = validate_lab(spec, name)

        if errors:
            response = {
                "apiVersion": "admission.k8s.io/v1",
                "kind": "AdmissionReview",
                "response": {
                    "uid": request.get("uid", ""),
                    "allowed": False,
                    "status": {
                        "code": 400,
                        "message": "Lab validation failed: " + "; ".join(errors),
                    },
                },
            }
        else:
            response = {
                "apiVersion": "admission.k8s.io/v1",
                "kind": "AdmissionReview",
                "response": {
                    "uid": request.get("uid", ""),
                    "allowed": True,
                },
            }

        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(response).encode())

    def log_message(self, format, *args):
        logger.info(format, *args)


def run_webhook(port: int = 9443, cert_file: str = "", key_file: str = ""):
    """Run the webhook server."""
    server = HTTPServer(("0.0.0.0", port), WebhookHandler)

    if cert_file and key_file:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(cert_file, key_file)
        server.socket = context.wrap_socket(server.socket, server_side=True)

    logger.info(f"Webhook server listening on port {port}")
    server.serve_forever()


if __name__ == "__main__":
    import argparse

    logging.basicConfig(level=logging.INFO)

    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=9443)
    parser.add_argument("--cert", default="/certs/tls.crt")
    parser.add_argument("--key", default="/certs/tls.key")
    args = parser.parse_args()

    run_webhook(args.port, args.cert, args.key)
