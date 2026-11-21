#!/usr/bin/env bash
# Smoke test for the observability stack on the current kube context.
# Talks to services through the API server proxy (no port-forward races),
# except Grafana's authenticated API which needs a port-forward.
set -euo pipefail

CTX=${KUBE_CONTEXT:-kind-platform-stack}
K="kubectl --context $CTX"
GRAFANA_PASSWORD=${GRAFANA_PASSWORD:-admin}
fail=0

proxy() { # namespace service:port path
  $K get --raw "/api/v1/namespaces/$1/services/$2/proxy$3"
}

check() { # description command...
  local desc=$1; shift
  local out
  if out=$("$@" 2>&1); then
    printf 'PASS  %s\n' "$desc"
  else
    printf 'FAIL  %s\n      %s\n' "$desc" "$(echo "$out" | head -c 300)"
    fail=1
  fi
}

retry() { # attempts delay command...
  local n=$1 d=$2; shift 2
  for ((i = 1; i <= n; i++)); do
    if "$@" >/dev/null 2>&1; then return 0; fi
    sleep "$d"
  done
  "$@"
}

grafana_health() { proxy monitoring vmks-grafana:80 /api/health | grep -q '"database": *"ok"'; }

vmselect_up() {
  proxy monitoring vmselect-vmks:8481 '/select/0/prometheus/api/v1/query?query=up' | grep -q '"status":"success"'
}

vmselect_has_series() { # metric
  local n
  n=$(proxy monitoring vmselect-vmks:8481 "/select/0/prometheus/api/v1/query?query=count($1)" \
    | sed -n 's/.*"value":\[[^,]*,"\([0-9]*\)"\].*/\1/p')
  [ "${n:-0}" -gt 0 ]
}

vmalert_has_group() { # group name
  proxy monitoring vmalert-vmks:8080 /api/v1/rules | grep -q "\"name\":\"$1\""
}

slo_recorded() {
  local n
  n=$(proxy monitoring vmselect-vmks:8481 '/select/0/prometheus/api/v1/query?query=count(slo:sli_error:ratio_rate5m)' \
    | sed -n 's/.*"value":\[[^,]*,"\([0-9]*\)"\].*/\1/p')
  [ "${n:-0}" -gt 0 ]
}

opensearch_health() {
  proxy logging opensearch-node:9200 '/_cluster/health' | grep -Eq '"status":"(green|yellow)"'
}

opensearch_ism_policy() {
  proxy logging opensearch-node:9200 '/_plugins/_ism/policies/logs-retention' | grep -q '"min_index_age"'
}

opensearch_template() {
  proxy logging opensearch-node:9200 '/_index_template/logs' | grep -q '"logs-\*"'
}

opensearch_has_logs() {
  local n
  n=$(proxy logging opensearch-node:9200 '/logs-k8s-*/_count' | sed -n 's/.*"count":\([0-9]*\).*/\1/p')
  [ "${n:-0}" -gt 0 ]
}

opensearch_index_managed() {
  proxy logging opensearch-node:9200 '/_plugins/_ism/explain/logs-k8s-*' | grep -q '"policy_id":"logs-retention"'
}

dashboards_status() {
  proxy logging opensearch-dashboards:5601 '/api/status' | grep -q '"state":"green"\|"level":"available"'
}

grafana_dashboards() {
  local port=13000 pf found rc=0
  $K -n monitoring port-forward svc/vmks-grafana "$port:80" >/dev/null 2>&1 &
  pf=$!
  for _ in $(seq 1 20); do curl -s "localhost:$port/api/health" >/dev/null && break; sleep 1; done
  found=$(curl -s -u "admin:$GRAFANA_PASSWORD" "localhost:$port/api/search?tag=platform")
  for uid in platform-overview platform-deployments windows-host; do
    echo "$found" | grep -q "\"uid\":\"$uid\"" || { echo "dashboard $uid missing: $found"; rc=1; }
  done
  kill "$pf" 2>/dev/null || true
  wait "$pf" 2>/dev/null || true
  return "$rc"
}

echo "Smoke testing observability stack on context $CTX"
check "Grafana /api/health"                           retry 30 5 grafana_health
check "vmselect answers PromQL (up)"                  retry 30 5 vmselect_up
check "metrics flowing: node_exporter series"         retry 30 10 vmselect_has_series node_cpu_seconds_total
check "metrics flowing: kube-state-metrics series"    retry 30 10 vmselect_has_series kube_pod_info
check "vmalert loaded platform SLO rules"             retry 30 5 vmalert_has_group slo-kube-apiserver-availability-alerts
check "vmalert loaded host/windows/hyperv rules"      retry 30 5 vmalert_has_group hyperv-hosts
check "SLO recording rules produce data"              retry 30 10 slo_recorded
check "Grafana provisioned platform dashboards"       retry 10 6 grafana_dashboards
check "OpenSearch cluster green/yellow"               retry 30 5 opensearch_health
check "OpenSearch ISM policy logs-retention exists"   retry 20 5 opensearch_ism_policy
check "OpenSearch index template logs exists"         retry 20 5 opensearch_template
check "Fluent Bit shipped container logs"             retry 30 10 opensearch_has_logs
check "New log indices are attached to ISM policy"    retry 30 10 opensearch_index_managed
check "OpenSearch Dashboards available"               retry 30 5 dashboards_status
check "OpenSearch exporter scraped by vmagent"        retry 30 10 vmselect_has_series elasticsearch_cluster_health_status
check "Fluent Bit metrics scraped by vmagent"         retry 30 10 vmselect_has_series fluentbit_input_records_total

if [ "$fail" -ne 0 ]; then
  echo "SMOKE TEST FAILED"
  exit 1
fi
echo "SMOKE TEST PASSED"
