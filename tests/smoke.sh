#!/usr/bin/env bash
# End-to-end checks against a running lab (make up). Each step proves one claim
# in the README; results go to build/e2e-results.md.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=tests/lib.sh
source tests/lib.sh

NS=incident-api
API=http://127.0.0.1:18000
CREDS_SECRET=smoke-admin

{
  echo "### Smoke test"
  echo
  echo "| Check | Result | Detail |"
  echo "|---|---|---|"
} > "$RESULTS"

# ---------------------------------------------------------------- API
step "Deployment is available"
kubectl -n "$NS" rollout status deploy/incident-api --timeout=180s >/dev/null || die "rollout not complete"
ok "$(kubectl -n "$NS" get deploy incident-api -o jsonpath='{.status.readyReplicas}') ready replica(s)"

port_forward "$NS" svc/incident-api 18000 8000

step "GET /health returns 200"
code=$(curl -s -o /dev/null -w '%{http_code}' "$API/health")
[[ "$code" == 200 ]] || die "got $code"
ok

# The first registered user becomes admin. Its credentials live in a Secret
# created on first run so the test can be re-run against the same database.
step "Register first user (admin)"
if kubectl -n "$NS" get secret "$CREDS_SECRET" >/dev/null 2>&1; then
  USER_NAME=$(kubectl -n "$NS" get secret "$CREDS_SECRET" -o jsonpath='{.data.username}' | base64 -d)
  USER_PASS=$(kubectl -n "$NS" get secret "$CREDS_SECRET" -o jsonpath='{.data.password}' | base64 -d)
  ok "reusing existing admin $USER_NAME"
else
  USER_NAME=smoke-admin
  USER_PASS=$(openssl rand -hex 16)
  code=$(curl -s -o build/register.json -w '%{http_code}' -X POST "$API/auth/register" \
    -H 'content-type: application/json' \
    -d "{\"username\":\"$USER_NAME\",\"password\":\"$USER_PASS\"}")
  [[ "$code" == 201 ]] || die "register returned $code: $(cat build/register.json)"
  [[ "$(jq -r .role build/register.json)" == admin ]] || die "first user is not admin"
  kubectl -n "$NS" create secret generic "$CREDS_SECRET" \
    --from-literal=username="$USER_NAME" --from-literal=password="$USER_PASS" >/dev/null
  ok "201, role=admin"
fi

step "Unauthenticated request is rejected"
code=$(curl -s -o /dev/null -w '%{http_code}' "$API/incidents")
[[ "$code" == 401 ]] || die "GET /incidents without token returned $code"
ok "401"

step "Log in and get a JWT"
TOKEN=$(curl -fsS -X POST "$API/auth/token" \
  --data-urlencode "username=$USER_NAME" --data-urlencode "password=$USER_PASS" | jq -r .access_token)
[[ -n "$TOKEN" && "$TOKEN" != null ]] || die "no access_token"
ok

step "Create an incident"
code=$(curl -s -o build/incident.json -w '%{http_code}' -X POST "$API/incidents" \
  -H "Authorization: Bearer $TOKEN" -H 'content-type: application/json' \
  -d '{"title":"Smoke test incident","description":"Created by tests/smoke.sh","severity":"low","mitre_technique":"T1078"}')
[[ "$code" == 201 ]] || die "POST /incidents returned $code: $(cat build/incident.json)"
INCIDENT_ID=$(jq -r .id build/incident.json)
ok "201, id=$INCIDENT_ID"

step "Incident is listed"
curl -fsS "$API/incidents" -H "Authorization: Bearer $TOKEN" | jq -e --argjson id "$INCIDENT_ID" 'any(.[]; .id == $id)' >/dev/null \
  || die "incident $INCIDENT_ID not in GET /incidents"
ok

# Handed to tests/chaos.sh so it can check the data survives a pod deletion.
printf 'TOKEN=%q\nINCIDENT_ID=%q\n' "$TOKEN" "$INCIDENT_ID" > build/smoke-state.env
stop_port_forwards

# ---------------------------------------------------------------- pod hardening, observed live
POD=$(kubectl -n "$NS" get pod -l app.kubernetes.io/name=incident-api -o jsonpath='{.items[0].metadata.name}')

step "Container runs as UID 10001, not root"
uid=$(kubectl -n "$NS" exec "$POD" -c api -- id -u)
[[ "$uid" == 10001 ]] || die "uid is $uid"
ok "uid=$uid"

step "Root filesystem is read-only"
# /home/app belongs to the app user in the image, so only the read-only root
# filesystem can stop this write.
if kubectl -n "$NS" exec "$POD" -c api -- sh -c 'echo x > /home/app/pwned' 2>/dev/null; then
  die "write to /home/app (owned by the app user) succeeded"
fi
ok "write to /home/app refused although the app user owns it"

step "No service account token mounted"
if kubectl -n "$NS" exec "$POD" -c api -- test -e /var/run/secrets/kubernetes.io/serviceaccount/token; then
  die "token is mounted"
fi
ok

step "No Linux capabilities in the effective set"
capeff=$(kubectl -n "$NS" exec "$POD" -c api -- sh -c "grep CapEff /proc/1/status | cut -f2")
[[ "$capeff" =~ ^0+$ ]] || die "CapEff=$capeff"
ok "CapEff=$capeff"

# ---------------------------------------------------------------- network policy
# A request from "monitoring" must succeed (positive control: DNS, Service and
# image all work) and the identical request from "default" must fail.
# Uses the app image already loaded on the node, so no extra image pull is needed.
APP_IMAGE=$(kubectl -n "$NS" get deploy incident-api -o jsonpath='{.spec.template.spec.containers[0].image}')
pod_finished() { [[ "$(kubectl -n "$1" get pod np-probe -o jsonpath='{.status.phase}')" =~ ^(Succeeded|Failed)$ ]]; }
probe_from() { # probe_from <namespace> -> prints the exit code of a GET /health from that namespace
  local ns="$1"
  kubectl -n "$ns" delete pod np-probe --ignore-not-found >/dev/null
  kubectl -n "$ns" run np-probe --restart=Never --image="$APP_IMAGE" --image-pull-policy=IfNotPresent \
    --command -- python -c "import urllib.request; urllib.request.urlopen('http://incident-api.incident-api.svc:8000/health', timeout=5)" >/dev/null
  retry 90 2 pod_finished "$ns" || { echo "timeout"; return; }
  kubectl -n "$ns" get pod np-probe -o jsonpath='{.status.containerStatuses[0].state.terminated.exitCode}'
  kubectl -n "$ns" delete pod np-probe --wait=false >/dev/null
}

step "NetworkPolicy admits the monitoring namespace (positive control)"
rc=$(probe_from monitoring)
[[ "$rc" == 0 ]] || die "request from monitoring failed (exit $rc)"
ok

step "NetworkPolicy blocks a pod in another namespace"
rc=$(probe_from default)
[[ "$rc" != 0 && "$rc" != timeout ]] || die "a pod in namespace default reached the API (exit $rc)"
ok "request from namespace default failed (exit $rc, timeout)"

# ---------------------------------------------------------------- Kyverno admission
step "Kyverno denies a pod with :latest and no limits (server-side dry run)"
# This pod passes Pod Security 'restricted', so a rejection can only come from Kyverno.
if out=$(kubectl -n "$NS" apply --dry-run=server -f - 2>&1 <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: policy-probe
spec:
  securityContext:
    runAsNonRoot: true
    runAsUser: 10001
    seccompProfile: {type: RuntimeDefault}
  containers:
    - name: c
      image: busybox:latest
      securityContext:
        allowPrivilegeEscalation: false
        capabilities: {drop: [ALL]}
EOF
); then
  die "pod was admitted: $out"
fi
grep -qi 'kyverno' <<<"$out" || die "rejected, but not by Kyverno: $out"
named=$(grep -oE 'disallow-latest-tag|require-resource-limits' <<<"$out" | sort -u | paste -sd, - || true)
ok "rejected by Kyverno admission webhook (policies named: ${named:-see log})"

step "Audit-mode registry policy reports the locally built image"
# Kyverno can write wgpolicyk8s.io PolicyReports or openreports.io Reports; accept either.
report_has_fail() {
  local kind
  for kind in policyreports.wgpolicyk8s.io reports.openreports.io; do
    kubectl -n "$NS" get "$kind" -o json 2>/dev/null \
      | jq -e '[.items[].results[]? | select(.policy == "restrict-image-registry" and .result == "fail")] | length > 0' >/dev/null \
      && return 0
  done
  return 1
}
retry 180 5 report_has_fail || die "no PolicyReport result for restrict-image-registry"
ok "PolicyReport: restrict-image-registry=fail (Audit, not blocked)"

# ---------------------------------------------------------------- monitoring
port_forward monitoring svc/kps-prometheus 19090 9090

step "Blackbox probe of /health is up in Prometheus"
probe_up() { [[ "$(prom_query 'probe_success{job="incident-api-health"}')" == 1 ]]; }
retry 180 5 probe_up || die "probe_success never reached 1"
ok "probe_success=1, p95 latency $(prom_query 'quantile_over_time(0.95, probe_duration_seconds{job="incident-api-health"}[5m])')s"

step "kube-state-metrics is scraped"
ksm_up() { [[ "$(prom_query 'up{job="kube-state-metrics"}')" == 1 ]]; }
retry 60 5 ksm_up || die "up{job=kube-state-metrics} is not 1"
ok

step "Alert and recording rules are loaded"
want=(IncidentApiDown IncidentApiProbeMissing IncidentApiHighLatency IncidentApiErrorBudgetBurnFast
      IncidentApiErrorBudgetBurnSlow IncidentApiPodRestarting IncidentApiMemoryNearLimit)
rules_loaded() {
  local names
  names=$(curl -fsS "$PROM/api/v1/rules" | jq -r '.data.groups[] | select(.name | startswith("incident-api")) | .rules[] | (.name)')
  for a in "${want[@]}"; do grep -qx "$a" <<<"$names" || return 1; done
  grep -q '^incident_api:slo_errors:ratio_rate1h$' <<<"$names"
}
retry 120 5 rules_loaded || die "missing rules; loaded: $(curl -fsS "$PROM/api/v1/rules" | jq -c '[.data.groups[].name]')"
ok "${#want[@]} alerts + 7 recording rules"

# Burn-rate alerts are left out: on a cluster a few minutes old, one failed
# probe during start-up is a large share of a short window.
step "No down, restart or memory alert on a healthy system"
firing=$(prom_query 'count(ALERTS{alertname=~"IncidentApiDown|IncidentApiPodRestarting|IncidentApiMemoryNearLimit", alertstate="firing"})')
[[ -z "$firing" ]] || die "$firing IncidentApi alerts firing"
ok

stop_port_forwards
port_forward monitoring svc/grafana 13000 80

step "Grafana has the dashboard provisioned"
GPASS=$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)
dash_ok() { curl -fsS -u "admin:$GPASS" http://127.0.0.1:13000/api/dashboards/uid/incident-api | jq -e '.dashboard.title == "Incident API"' >/dev/null; }
retry 120 5 dash_ok || die "dashboard uid incident-api not found"
ok "uid=incident-api"

echo
echo "All smoke checks passed."
