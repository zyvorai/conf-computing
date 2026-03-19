#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/test-helpers.sh"

echo "=== Test Suite: Observability Stack ==="
echo ""

MON_NS="monitoring"

# --- Test: Monitoring Namespace ---
echo "--- Monitoring Namespace ---"

if kubectl get namespace "$MON_NS" &>/dev/null; then
  pass "Monitoring namespace exists"
else
  skip "Monitoring namespace not found - skipping all observability tests"
  print_summary "Observability Stack"
  exit 0
fi

# --- Test: Prometheus ---
echo ""
echo "--- Prometheus ---"

PROM_PODS=$(kubectl get pods -n "$MON_NS" -l app.kubernetes.io/name=prometheus --no-headers 2>/dev/null)
if [ -n "$PROM_PODS" ]; then
  PROM_RUNNING=$(echo "$PROM_PODS" | grep -c "Running" || true)
  if [ "$PROM_RUNNING" -gt 0 ]; then
    pass "Prometheus is running ($PROM_RUNNING pod(s))"
  else
    fail "Prometheus pods exist but not Running"
  fi

  # Check Prometheus targets
  PROM_SVC=$(kubectl get service -n "$MON_NS" -l app.kubernetes.io/name=prometheus -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
  if [ -n "$PROM_SVC" ]; then
    # Port-forward and check targets
    TARGET_COUNT=$(kubectl exec -n "$MON_NS" -l app.kubernetes.io/name=prometheus -c prometheus -- \
      wget -qO- http://localhost:9090/api/v1/targets 2>/dev/null | jq '.data.activeTargets | length' 2>/dev/null || echo "0")
    if [ "$TARGET_COUNT" -gt 0 ]; then
      pass "Prometheus has $TARGET_COUNT active targets"
    else
      skip "Could not query Prometheus targets"
    fi
  fi
else
  fail "Prometheus pods not found"
fi

# Check ServiceMonitors
SM_COUNT=$(kubectl get servicemonitors -n "$MON_NS" --no-headers 2>/dev/null | wc -l)
if [ "$SM_COUNT" -gt 0 ]; then
  pass "Found $SM_COUNT ServiceMonitor(s)"
else
  skip "No ServiceMonitors found"
fi

# Check PrometheusRules
RULE_COUNT=$(kubectl get prometheusrules -n "$MON_NS" --no-headers 2>/dev/null | wc -l)
if [ "$RULE_COUNT" -gt 0 ]; then
  pass "Found $RULE_COUNT PrometheusRule(s)"

  # Check for our custom rules
  if kubectl get prometheusrule ephemeral-labs-alerts -n "$MON_NS" &>/dev/null; then
    pass "Custom ephemeral-labs-alerts PrometheusRule exists"
  else
    fail "Custom ephemeral-labs-alerts PrometheusRule missing"
  fi
else
  fail "No PrometheusRules found"
fi

# --- Test: Grafana ---
echo ""
echo "--- Grafana ---"

GRAFANA_PODS=$(kubectl get pods -n "$MON_NS" -l app.kubernetes.io/name=grafana --no-headers 2>/dev/null)
if [ -n "$GRAFANA_PODS" ]; then
  GRAFANA_RUNNING=$(echo "$GRAFANA_PODS" | grep -c "Running" || true)
  if [ "$GRAFANA_RUNNING" -gt 0 ]; then
    pass "Grafana is running ($GRAFANA_RUNNING pod(s))"
  else
    fail "Grafana pods exist but not Running"
  fi
else
  fail "Grafana pods not found"
fi

# Check for custom dashboards
DASHBOARD_CM=$(kubectl get configmap grafana-lab-dashboards -n "$MON_NS" 2>/dev/null)
if [ -n "$DASHBOARD_CM" ]; then
  pass "Custom lab dashboards ConfigMap exists"

  DASHBOARD_KEYS=$(kubectl get configmap grafana-lab-dashboards -n "$MON_NS" -o json | jq -r '.data | keys[]')
  for key in $DASHBOARD_KEYS; do
    pass "Dashboard found: $key"
  done
else
  fail "Custom lab dashboards ConfigMap not found"
fi

# Check Grafana datasources
GRAFANA_DS=$(kubectl get configmap -n "$MON_NS" -l grafana_datasource=1 --no-headers 2>/dev/null | wc -l)
if [ "$GRAFANA_DS" -gt 0 ]; then
  pass "Grafana datasource ConfigMap(s) found"
else
  skip "Grafana datasource ConfigMaps not labeled"
fi

# --- Test: Alertmanager ---
echo ""
echo "--- Alertmanager ---"

AM_PODS=$(kubectl get pods -n "$MON_NS" -l app.kubernetes.io/name=alertmanager --no-headers 2>/dev/null)
if [ -n "$AM_PODS" ]; then
  AM_RUNNING=$(echo "$AM_PODS" | grep -c "Running" || true)
  if [ "$AM_RUNNING" -gt 0 ]; then
    pass "Alertmanager is running ($AM_RUNNING pod(s))"
  else
    fail "Alertmanager pods exist but not Running"
  fi
else
  fail "Alertmanager pods not found"
fi

# --- Test: Loki ---
echo ""
echo "--- Loki ---"

LOKI_PODS=$(kubectl get pods -n "$MON_NS" -l app=loki --no-headers 2>/dev/null)
if [ -n "$LOKI_PODS" ]; then
  LOKI_RUNNING=$(echo "$LOKI_PODS" | grep -c "Running" || true)
  if [ "$LOKI_RUNNING" -gt 0 ]; then
    pass "Loki is running ($LOKI_RUNNING pod(s))"
  else
    fail "Loki pods exist but not Running"
  fi
else
  skip "Loki pods not found (may use different labels)"
fi

# Check Promtail
PROMTAIL_PODS=$(kubectl get pods -n "$MON_NS" -l app=promtail --no-headers 2>/dev/null)
if [ -n "$PROMTAIL_PODS" ]; then
  PROMTAIL_RUNNING=$(echo "$PROMTAIL_PODS" | grep -c "Running" || true)
  PROMTAIL_TOTAL=$(echo "$PROMTAIL_PODS" | wc -l)
  if [ "$PROMTAIL_RUNNING" -eq "$PROMTAIL_TOTAL" ]; then
    pass "Promtail running on all nodes ($PROMTAIL_RUNNING/$PROMTAIL_TOTAL)"
  else
    fail "Promtail: $PROMTAIL_RUNNING/$PROMTAIL_TOTAL running"
  fi
else
  skip "Promtail pods not found"
fi

# --- Test: Node Exporter ---
echo ""
echo "--- Node Exporter ---"

NE_PODS=$(kubectl get pods -n "$MON_NS" -l app.kubernetes.io/name=node-exporter --no-headers 2>/dev/null)
if [ -n "$NE_PODS" ]; then
  NE_RUNNING=$(echo "$NE_PODS" | grep -c "Running" || true)
  NE_TOTAL=$(echo "$NE_PODS" | wc -l)
  if [ "$NE_RUNNING" -eq "$NE_TOTAL" ]; then
    pass "Node exporter running on all nodes ($NE_RUNNING/$NE_TOTAL)"
  else
    fail "Node exporter: $NE_RUNNING/$NE_TOTAL running"
  fi
else
  fail "Node exporter pods not found"
fi

# --- Test: Kube State Metrics ---
echo ""
echo "--- Kube State Metrics ---"

KSM_PODS=$(kubectl get pods -n "$MON_NS" -l app.kubernetes.io/name=kube-state-metrics --no-headers 2>/dev/null)
if [ -n "$KSM_PODS" ]; then
  KSM_RUNNING=$(echo "$KSM_PODS" | grep -c "Running" || true)
  if [ "$KSM_RUNNING" -gt 0 ]; then
    pass "Kube State Metrics is running"
  else
    fail "Kube State Metrics not Running"
  fi
else
  fail "Kube State Metrics pods not found"
fi

# --- Test: Metrics Server ---
echo ""
echo "--- Metrics Server ---"

if kubectl top nodes &>/dev/null; then
  pass "Metrics server is working (kubectl top nodes)"
else
  fail "Metrics server not responding"
fi

print_summary "Observability Stack"
