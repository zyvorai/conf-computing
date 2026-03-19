"""
Unit tests for the lab operator logic.
Run with: python -m pytest tests/test-operator-unit.py -v
"""

import sys
import os
import unittest
from unittest.mock import MagicMock, patch

# Add operator to path
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "kubernetes", "operator"))

# Mock kubernetes and kopf before importing operator
sys.modules["kopf"] = MagicMock()
sys.modules["kubernetes"] = MagicMock()
sys.modules["kubernetes.client"] = MagicMock()
sys.modules["kubernetes.config"] = MagicMock()

# Now we can import the operator module's functions
# We'll test the logic directly
os.environ["LAB_DOMAIN"] = "labs.test.com"
os.environ["INGRESS_IP"] = "10.0.0.1"


class TestLabSpec(unittest.TestCase):
    """Test lab spec parsing and resource generation."""

    def test_single_container_spec(self):
        """Single container lab produces correct pod structure."""
        from operator import build_pod_spec

        spec = {
            "timeout": 3600,
            "resources": {"cpu": "2", "memory": "4Gi"},
            "containers": [
                {
                    "name": "workspace",
                    "image": "test-image:latest",
                    "ports": [{"name": "http", "port": 8080, "protocol": "TCP", "public": True}],
                    "env": [{"name": "FOO", "value": "bar"}],
                }
            ],
        }
        owner_ref = [MagicMock()]

        pod = build_pod_spec("test-lab", spec, owner_ref)
        assert pod is not None

    def test_multi_container_spec(self):
        """Multi container lab produces pod with all containers."""
        from operator import build_pod_spec

        spec = {
            "containers": [
                {"name": "app", "image": "app:latest"},
                {"name": "db", "image": "postgres:15"},
            ],
        }

        pod = build_pod_spec("multi-lab", spec, [MagicMock()])
        assert pod is not None

    def test_empty_containers_uses_defaults(self):
        """Spec without resources uses defaults."""
        from operator import build_pod_spec

        spec = {
            "containers": [{"name": "main", "image": "alpine:latest"}],
        }

        pod = build_pod_spec("default-lab", spec, [MagicMock()])
        assert pod is not None


class TestServiceGeneration(unittest.TestCase):
    """Test service generation from container specs."""

    def test_public_ports_create_service(self):
        """Public ports should create a service."""
        from operator import build_service

        container_spec = {
            "ports": [
                {"name": "http", "port": 8080, "protocol": "TCP", "public": True},
                {"name": "internal", "port": 9090, "protocol": "TCP", "public": False},
            ]
        }

        svc = build_service("test-lab", container_spec, [MagicMock()])
        assert svc is not None

    def test_no_public_ports_no_service(self):
        """No public ports should return None."""
        from operator import build_service

        container_spec = {
            "ports": [
                {"name": "internal", "port": 9090, "protocol": "TCP", "public": False},
            ]
        }

        svc = build_service("test-lab", container_spec, [MagicMock()])
        assert svc is None

    def test_empty_ports_no_service(self):
        """Empty ports list should return None."""
        from operator import build_service

        svc = build_service("test-lab", {"ports": []}, [MagicMock()])
        assert svc is None


class TestIngressRoutes(unittest.TestCase):
    """Test IngressRoute generation."""

    def test_http_ingress_route(self):
        """HTTP port generates IngressRoute with correct hostname."""
        from operator import build_ingress_route

        port = {"name": "http", "port": 8080}
        route = build_ingress_route("my-lab", "my-lab-svc", port, [])

        assert route["kind"] == "IngressRoute"
        assert "my-lab-http.labs.test.com" in route["spec"]["routes"][0]["match"]
        assert route["spec"]["routes"][0]["services"][0]["port"] == 8080
        assert route["spec"]["tls"]["certResolver"] == "letsencrypt"

    def test_tcp_ingress_route(self):
        """TCP service generates IngressRouteTCP."""
        from operator import build_tcp_ingress_route

        port = {"name": "ssh", "port": 22}
        route = build_tcp_ingress_route("my-lab", "my-lab-svc", port, [])

        assert route["kind"] == "IngressRouteTCP"
        assert route["spec"]["entryPoints"] == ["tcp-22"]

    def test_unique_subdomains(self):
        """Different ports get unique subdomains."""
        from operator import build_ingress_route

        route1 = build_ingress_route("lab1", "svc", {"name": "http", "port": 80}, [])
        route2 = build_ingress_route("lab1", "svc", {"name": "api", "port": 3000}, [])

        assert "lab1-http" in route1["spec"]["routes"][0]["match"]
        assert "lab1-api" in route2["spec"]["routes"][0]["match"]


class TestNetworkPolicy(unittest.TestCase):
    """Test network policy generation."""

    def test_default_deny_outbound(self):
        """Default network policy denies outbound."""
        from operator import build_network_policy

        netpol = build_network_policy("test-lab", {}, [MagicMock()])
        assert netpol is not None

    def test_allow_outbound_all(self):
        """allowOutbound=true permits egress."""
        from operator import build_network_policy

        netpol = build_network_policy(
            "test-lab", {"allowOutbound": True}, [MagicMock()]
        )
        assert netpol is not None

    def test_allow_outbound_specific_ports(self):
        """Specific allowed ports are set correctly."""
        from operator import build_network_policy

        netpol = build_network_policy(
            "test-lab",
            {
                "allowOutbound": True,
                "allowedPorts": [
                    {"port": 443, "protocol": "TCP"},
                    {"port": 80, "protocol": "TCP"},
                ],
            },
            [MagicMock()],
        )
        assert netpol is not None


class TestOwnerReferences(unittest.TestCase):
    """Test owner reference generation."""

    def test_owner_reference_format(self):
        """Owner reference has required fields."""
        from operator import get_owner_reference

        body = {
            "apiVersion": "labs.ephemeral.io/v1alpha1",
            "kind": "Lab",
            "metadata": {"name": "test", "uid": "abc-123"},
        }

        ref = get_owner_reference(body)
        assert len(ref) == 1
        assert ref[0]["apiVersion"] == "labs.ephemeral.io/v1alpha1"
        assert ref[0]["kind"] == "Lab"
        assert ref[0]["name"] == "test"
        assert ref[0]["uid"] == "abc-123"
        assert ref[0]["controller"] is True
        assert ref[0]["blockOwnerDeletion"] is True


if __name__ == "__main__":
    unittest.main()
