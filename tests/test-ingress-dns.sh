#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/test-helpers.sh"

echo "=== Test Suite: Ingress & DNS ==="
echo ""

LAB_NAME="${TEST_PREFIX}-ingress"
TEST_IMAGE="${TEST_IMAGE:-alpine:latest}"

cleanup() {
  delete_test_lab "$LAB_NAME"
  wait_for_deletion "lab" "$LAB_NAME" "$TEST_NAMESPACE" 30 2>/dev/null
}
trap cleanup EXIT

# --- Test: Traefik Deployment ---
echo "--- Traefik Ingress Controller ---"

TRAEFIK_NS="traefik"

if kubectl get namespace "$TRAEFIK_NS" &>/dev/null; then
  pass "Traefik namespace exists"
else
  skip "Traefik namespace not found"
  print_summary "Ingress & DNS"
  exit 0
fi

TRAEFIK_DEPLOY=$(kubectl get deployment -n "$TRAEFIK_NS" -l app.kubernetes.io/name=traefik --no-headers 2>/dev/null | head -1)
if [ -n "$TRAEFIK_DEPLOY" ]; then
  TRAEFIK_READY=$(echo "$TRAEFIK_DEPLOY" | awk '{print $2}')
  pass "Traefik deployment ready: $TRAEFIK_READY"
else
  fail "Traefik deployment not found"
fi

# Check Traefik service
TRAEFIK_SVC_TYPE=$(kubectl get service traefik -n "$TRAEFIK_NS" -o jsonpath='{.spec.type}' 2>/dev/null)
if [ -n "$TRAEFIK_SVC_TYPE" ]; then
  pass "Traefik service type: $TRAEFIK_SVC_TYPE"

  if [ "$TRAEFIK_SVC_TYPE" = "LoadBalancer" ]; then
    TRAEFIK_IP=$(kubectl get service traefik -n "$TRAEFIK_NS" -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null)
    TRAEFIK_HOSTNAME=$(kubectl get service traefik -n "$TRAEFIK_NS" -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null)
    if [ -n "$TRAEFIK_IP" ] || [ -n "$TRAEFIK_HOSTNAME" ]; then
      pass "Traefik has external endpoint: ${TRAEFIK_IP:-$TRAEFIK_HOSTNAME}"
    else
      info "Traefik LoadBalancer pending external IP"
      skip "External IP not yet assigned"
    fi
  fi
else
  fail "Traefik service not found"
fi

# Check Traefik entrypoints
echo ""
echo "--- Traefik Entrypoints ---"

TRAEFIK_PORTS=$(kubectl get service traefik -n "$TRAEFIK_NS" -o json 2>/dev/null | \
  jq -r '.spec.ports[] | "\(.name):\(.port)"' 2>/dev/null)

if echo "$TRAEFIK_PORTS" | grep -q "web:80"; then
  pass "HTTP entrypoint (port 80) configured"
else
  fail "HTTP entrypoint (port 80) not found"
fi

if echo "$TRAEFIK_PORTS" | grep -q "websecure:443"; then
  pass "HTTPS entrypoint (port 443) configured"
else
  fail "HTTPS entrypoint (port 443) not found"
fi

# Check Traefik middleware
echo ""
echo "--- Traefik Middleware ---"

if kubectl get middleware rate-limit -n "$TRAEFIK_NS" &>/dev/null; then
  pass "Rate-limit middleware exists"
else
  skip "Rate-limit middleware not found"
fi

if kubectl get middleware security-headers -n "$TRAEFIK_NS" &>/dev/null; then
  pass "Security-headers middleware exists"
else
  skip "Security-headers middleware not found"
fi

# --- Test: Lab IngressRoute Creation ---
echo ""
echo "--- Lab IngressRoute Creation ---"

kubectl apply -f - <<EOF
apiVersion: labs.ephemeral.io/v1alpha1
kind: Lab
metadata:
  name: $LAB_NAME
  namespace: $TEST_NAMESPACE
spec:
  timeout: 300
  resources:
    cpu: "250m"
    memory: "128Mi"
  containers:
    - name: web
      image: $TEST_IMAGE
      command: ["sh", "-c", "while true; do echo -e 'HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok' | nc -l -p 8080; done"]
      ports:
        - name: http
          port: 8080
          protocol: TCP
          public: true
        - name: api
          port: 3000
          protocol: TCP
          public: true
        - name: internal
          port: 9090
          protocol: TCP
          public: false
  networkPolicy:
    allowOutbound: false
EOF

info "Waiting for ingress lab..."
wait_for_lab_phase "$LAB_NAME" "Running" "$TEST_NAMESPACE" 180
sleep 5

# Check IngressRoutes created for public ports
if kubectl get ingressroute "${LAB_NAME}-http-route" -n "$TEST_NAMESPACE" &>/dev/null; then
  pass "IngressRoute created for 'http' port"

  ROUTE_HOST=$(kubectl get ingressroute "${LAB_NAME}-http-route" -n "$TEST_NAMESPACE" -o json | \
    jq -r '.spec.routes[0].match' 2>/dev/null)
  assert_contains "$ROUTE_HOST" "${LAB_NAME}-http" "Route matches lab subdomain"
else
  fail "IngressRoute for 'http' port not created"
fi

if kubectl get ingressroute "${LAB_NAME}-api-route" -n "$TEST_NAMESPACE" &>/dev/null; then
  pass "IngressRoute created for 'api' port"
else
  fail "IngressRoute for 'api' port not created"
fi

# Internal port should NOT have an IngressRoute
if kubectl get ingressroute "${LAB_NAME}-internal-route" -n "$TEST_NAMESPACE" &>/dev/null; then
  fail "IngressRoute created for non-public 'internal' port (should not exist)"
else
  pass "No IngressRoute for non-public 'internal' port"
fi

# Check IngressRoute TLS config
ROUTE_TLS=$(kubectl get ingressroute "${LAB_NAME}-http-route" -n "$TEST_NAMESPACE" -o json | \
  jq -r '.spec.tls.certResolver // "none"' 2>/dev/null)
if [ "$ROUTE_TLS" != "none" ] && [ -n "$ROUTE_TLS" ]; then
  pass "IngressRoute has TLS cert resolver: $ROUTE_TLS"
else
  fail "IngressRoute missing TLS configuration"
fi

# Check service routes to correct port
ROUTE_SVC_PORT=$(kubectl get ingressroute "${LAB_NAME}-http-route" -n "$TEST_NAMESPACE" -o json | \
  jq -r '.spec.routes[0].services[0].port' 2>/dev/null)
assert_equals "8080" "$ROUTE_SVC_PORT" "IngressRoute routes to correct port 8080"

# --- Test: Cloudflare Secret ---
echo ""
echo "--- Cloudflare Configuration ---"

if kubectl get secret traefik-cloudflare -n "$TRAEFIK_NS" &>/dev/null; then
  pass "Cloudflare API secret exists in traefik namespace"
else
  skip "Cloudflare API secret not configured"
fi

if kubectl get secret lab-operator-secrets -n labs-system &>/dev/null; then
  pass "Operator Cloudflare secret exists"
else
  skip "Operator Cloudflare secret not configured"
fi

# --- Test: Service Endpoint ---
echo ""
echo "--- Service Endpoint ---"

SVC_ENDPOINTS=$(kubectl get endpoints "${LAB_NAME}-svc" -n "$TEST_NAMESPACE" -o json 2>/dev/null | \
  jq '.subsets[0].addresses | length' 2>/dev/null || echo "0")

if [ "$SVC_ENDPOINTS" -gt 0 ]; then
  pass "Service has $SVC_ENDPOINTS endpoint(s)"
else
  fail "Service has no endpoints"
fi

# --- Test: URL Pattern ---
echo ""
echo "--- URL Pattern Verification ---"

URLS=$(kubectl get lab "$LAB_NAME" -n "$TEST_NAMESPACE" -o jsonpath='{.status.urls}' 2>/dev/null)
if [ -n "$URLS" ] && [ "$URLS" != "[]" ] && [ "$URLS" != "null" ]; then
  pass "Lab status contains URLs"
  info "URLs: $URLS"
else
  info "URLs not in status (Cloudflare DNS may not be configured)"
  skip "Lab URLs not populated (requires Cloudflare config)"
fi

print_summary "Ingress & DNS"
