#!/usr/bin/env bash
# Exercise the real alert rules against the real app without Kubernetes.
# Useful where kind cannot run (some CI sandboxes, locked-down laptops).
#
# Starts, on a private Docker network:
#   - the API image with the same restrictions as the pod (read-only root FS,
#     tmpfs /tmp, volume /data, UID 10001, no capabilities, no-new-privileges,
#     384 MiB memory, 0.5 CPU)
#   - blackbox exporter and Prometheus loaded with the chart's rendered rules
# Then: registers a user and creates an incident, replaces the container and
# checks the data survived, stops the API and times IncidentApiDown going
# pending and firing, starts it again and times the alert clearing.
#
# Usage: IMAGE=incident-tracker-api:local tests/docker-alert-check.sh
# kube-state-metrics and cAdvisor are not present, so the restart and memory
# alerts are not exercised here; the kind e2e covers those.
set -euo pipefail
cd "$(dirname "$0")/.."
IMAGE="${IMAGE:?set IMAGE to a locally built secure-api-platform image}"
PROM_IMAGE=quay.io/prometheus/prometheus:v3.16.0
BB_IMAGE=quay.io/prometheus/blackbox-exporter:v0.29.1
NET=obslab-check
WORK="$(mktemp -d)"
KEY="$(openssl rand -hex 32)"
PASS="$(openssl rand -hex 16)"

cleanup() {
  docker rm -f obslab-api obslab-bb obslab-prom >/dev/null 2>&1 || true
  docker network rm "$NET" >/dev/null 2>&1 || true
  docker volume rm obslab-data >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

./scripts/render-rules.sh >/dev/null
mkdir -p "$WORK/rules"
cp build/rules/probe-sli.yaml "$WORK/rules/"
cat > "$WORK/bb.yml" <<'EOF'
modules:
  http_2xx:
    prober: http
    timeout: 5s
    http: {follow_redirects: false, preferred_ip_protocol: ip4}
EOF
# Same job name, labels, probe interval and rule interval as the chart and
# kube-prometheus-stack values, so the alert timing is comparable.
cat > "$WORK/prom.yml" <<'EOF'
global: {scrape_interval: 10s, evaluation_interval: 15s}
rule_files: [/etc/prometheus/rules/*.yaml]
scrape_configs:
  - job_name: incident-api-health
    metrics_path: /probe
    params: {module: [http_2xx]}
    static_configs:
      - targets: [http://incident-api.incident-api.svc:8000/health]
        labels: {namespace: incident-api, service: incident-api}
    relabel_configs:
      - {source_labels: [__address__], target_label: __param_target}
      - {source_labels: [__param_target], target_label: instance}
      - {target_label: __address__, replacement: obslab-bb:9115}
EOF
chmod -R a+rX "$WORK"

docker network create "$NET" >/dev/null
docker volume create obslab-data >/dev/null
run_api() {
  docker run -d --name obslab-api --network "$NET" --network-alias incident-api.incident-api.svc \
    --read-only --tmpfs /tmp:size=64m --mount source=obslab-data,target=/data \
    --user 10001:10001 --cap-drop ALL --security-opt no-new-privileges \
    --memory 384m --cpus 0.5 -e SECRET_KEY="$KEY" -e HOME=/tmp -e TMPDIR=/tmp "$IMAGE" >/dev/null
}
run_api
docker run -d --name obslab-bb --network "$NET" -v "$WORK/bb.yml:/config/bb.yml:ro" "$BB_IMAGE" --config.file=/config/bb.yml >/dev/null
docker run -d --name obslab-prom --network "$NET" -p 127.0.0.1:19090:9090 \
  -v "$WORK/prom.yml:/etc/prometheus/prometheus.yml:ro" -v "$WORK/rules:/etc/prometheus/rules:ro" "$PROM_IMAGE" >/dev/null

api() { echo "http://$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' obslab-api):8000"; }
wait_healthy() { local s=$SECONDS; until curl -fs -o /dev/null "$(api)/health"; do (( SECONDS - s > 60 )) && return 1; sleep 0.5; done; }
alert_state() {
  curl -fsS --get --data-urlencode 'query=ALERTS{alertname="IncidentApiDown"}' http://127.0.0.1:19090/api/v1/query \
    | jq -r '[.data.result[].metric.alertstate] | if index("firing") then "firing" elif index("pending") then "pending" else "" end'
}

wait_healthy
echo "API under pod-equivalent restrictions: $(docker exec obslab-api id -u) uid, CapEff $(docker exec obslab-api sh -c 'grep CapEff /proc/1/status | cut -f2')"
docker exec obslab-api sh -c 'echo x > /home/app/x' 2>/dev/null && { echo "FAIL: root FS writable"; exit 1; }
echo "ok   root filesystem read-only"

[[ "$(curl -s -o /dev/null -w '%{http_code}' -X POST "$(api)/auth/register" -H 'content-type: application/json' \
  -d "{\"username\":\"check-admin\",\"password\":\"$PASS\"}")" == 201 ]] || { echo "FAIL: register"; exit 1; }
TOKEN=$(curl -fsS -X POST "$(api)/auth/token" --data-urlencode username=check-admin --data-urlencode "password=$PASS" | jq -r .access_token)
ID=$(curl -fsS -X POST "$(api)/incidents" -H "Authorization: Bearer $TOKEN" -H 'content-type: application/json' \
  -d '{"title":"Docker check incident","description":"tests/docker-alert-check.sh","severity":"low"}' | jq -r .id)
echo "ok   register 201, login, incident $ID created"

docker rm -f obslab-api >/dev/null; s=$SECONDS; run_api; wait_healthy
echo "ok   replacement container healthy after $((SECONDS - s))s"
[[ "$(curl -s -o /dev/null -w '%{http_code}' "$(api)/incidents/$ID" -H "Authorization: Bearer $TOKEN")" == 200 ]] || { echo "FAIL: data lost"; exit 1; }
echo "ok   incident $ID survived the replacement"

s=$SECONDS
until [[ "$(curl -fsS --get --data-urlencode 'query=probe_success{job="incident-api-health"}' http://127.0.0.1:19090/api/v1/query | jq -r '.data.result[0].value[1] // empty')" == 1 ]]; do
  (( SECONDS - s > 120 )) && { echo "FAIL: probe never succeeded"; exit 1; }; sleep 3
done
echo "ok   probe_success=1"

docker stop obslab-api >/dev/null; s=$SECONDS; pending=""
while (( SECONDS - s < 200 )); do
  st=$(alert_state)
  [[ -z "$pending" && -n "$st" ]] && pending=$((SECONDS - s))
  [[ "$st" == firing ]] && break
  sleep 3
done
[[ "$(alert_state)" == firing ]] || { echo "FAIL: IncidentApiDown did not fire within 200s"; exit 1; }
echo "ok   API stopped: IncidentApiDown pending after ${pending}s, firing after $((SECONDS - s))s"

docker start obslab-api >/dev/null; s=$SECONDS
while [[ -n "$(alert_state)" ]]; do (( SECONDS - s > 200 )) && { echo "FAIL: alert did not clear"; exit 1; }; sleep 3; done
echo "ok   API started: IncidentApiDown cleared after $((SECONDS - s))s"
