#!/usr/bin/env bash
# Resilience checks. Run after tests/smoke.sh (it reuses the token and incident).
#
# Phase A, pod deletion: delete the only API pod. Assert a new pod is Ready
# within RECOVERY_BUDGET seconds and the incident created by the smoke test is
# still there (the PVC, not the pod, holds the data). Record whether Prometheus
# saw any failed probe during the gap.
#
# Phase B, sustained outage: scale to zero. Assert IncidentApiDown goes pending
# and then firing within bounded times, reaches Alertmanager, and clears after
# the API is back. A single pod deletion normally recovers faster than the
# alert's 1m "for" window, so phase A alone would not exercise the alert path.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=tests/lib.sh
source tests/lib.sh
# shellcheck disable=SC1091
source build/smoke-state.env

NS=incident-api
RECOVERY_BUDGET="${RECOVERY_BUDGET:-90}"
PENDING_BUDGET="${PENDING_BUDGET:-90}"
FIRING_BUDGET="${FIRING_BUDGET:-180}"
RESOLVE_BUDGET="${RESOLVE_BUDGET:-180}"

{
  echo
  echo "### Chaos test"
  echo
  echo "| Check | Result | Detail |"
  echo "|---|---|---|"
} >> "$RESULTS"

port_forward monitoring svc/kps-prometheus 19090 9090
alert_state() { # prints pending|firing|<empty>
  curl -fsS --get --data-urlencode 'query=ALERTS{alertname="IncidentApiDown"}' "$PROM/api/v1/query" \
    | jq -r '[.data.result[].metric.alertstate] | if index("firing") then "firing" elif index("pending") then "pending" else "" end'
}

# ---------------------------------------------------------------- phase A
step "Pod deletion: a new pod is Ready within ${RECOVERY_BUDGET}s"
OLD_POD=$(kubectl -n "$NS" get pod -l app.kubernetes.io/name=incident-api -o jsonpath='{.items[0].metadata.name}')
t0=$SECONDS
kubectl -n "$NS" delete pod "$OLD_POD" --wait=false >/dev/null
new_pod_ready() {
  kubectl -n "$NS" get pod -l app.kubernetes.io/name=incident-api \
    -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}' \
    | grep -v "^$OLD_POD " | grep -q ' True$'
}
retry "$RECOVERY_BUDGET" 1 new_pod_ready || die "no Ready pod after ${RECOVERY_BUDGET}s"
RECOVERY=$((SECONDS - t0))
ok "Ready after ${RECOVERY}s"

step "Data survives the pod deletion (PVC)"
port_forward "$NS" svc/incident-api 18000 8000
code=$(curl -s -o build/after.json -w '%{http_code}' "http://127.0.0.1:18000/incidents/$INCIDENT_ID" -H "Authorization: Bearer $TOKEN")
[[ "$code" == 200 ]] || die "GET /incidents/$INCIDENT_ID returned $code after restart"
ok "incident $INCIDENT_ID still present; JWT still valid (same SECRET_KEY)"

step "What Prometheus saw during the gap"
sleep 20   # let at least one more probe and rule evaluation happen
min_success=$(prom_query 'min_over_time(probe_success{job="incident-api-health"}[3m])')
failed=$(prom_query 'count_over_time((probe_success{job="incident-api-health"} == 0)[3m:10s])')
ok "min probe_success over 3m = ${min_success:-n/a}, failed probe samples = ${failed:-0}; IncidentApiDown state: '$(alert_state)' (expected empty: gap < 1m)"

# ---------------------------------------------------------------- phase B
step "Outage: IncidentApiDown goes pending within ${PENDING_BUDGET}s"
kubectl -n "$NS" scale deploy/incident-api --replicas=0 >/dev/null
t0=$SECONDS
alert_active() { [[ -n "$(alert_state)" ]]; }
alert_firing() { [[ "$(alert_state)" == firing ]]; }
alert_clear() { [[ -z "$(alert_state)" ]]; }
retry "$PENDING_BUDGET" 3 alert_active \
  || die "IncidentApiDown not pending after ${PENDING_BUDGET}s"
T_PENDING=$((SECONDS - t0))
ok "pending after ${T_PENDING}s"

step "Outage: IncidentApiDown fires within ${FIRING_BUDGET}s"
retry "$FIRING_BUDGET" 3 alert_firing \
  || die "IncidentApiDown not firing after ${FIRING_BUDGET}s"
T_FIRING=$((SECONDS - t0))
ok "firing after ${T_FIRING}s (for: 1m, probe every 10s, rules every 15s)"

stop_port_forwards
port_forward monitoring svc/kps-alertmanager 19093 9093
step "Alertmanager received the alert and routed it to 'page'"
am_has() {
  curl -fsS 'http://127.0.0.1:19093/api/v2/alerts?filter=alertname%3D%22IncidentApiDown%22' \
    | jq -e 'length > 0 and (.[0].receivers | map(.name) | index("page"))' >/dev/null
}
retry 90 3 am_has || die "IncidentApiDown not in Alertmanager with receiver 'page'"
ok

stop_port_forwards
step "Recovery: alert clears within ${RESOLVE_BUDGET}s of scaling back"
kubectl -n "$NS" scale deploy/incident-api --replicas=1 >/dev/null
kubectl -n "$NS" rollout status deploy/incident-api --timeout=120s >/dev/null
port_forward monitoring svc/kps-prometheus 19090 9090
t0=$SECONDS
retry "$RESOLVE_BUDGET" 3 alert_clear \
  || die "IncidentApiDown still active ${RESOLVE_BUDGET}s after recovery"
ok "cleared after $((SECONDS - t0))s"

echo
echo "All chaos checks passed."
