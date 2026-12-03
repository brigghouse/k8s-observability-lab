#!/usr/bin/env bash
# Bring up the whole lab on kind:
#   cluster -> image build + load -> kube-prometheus-stack -> blackbox exporter
#   -> Kyverno + policies -> namespaces/secrets -> incident-api chart.
# Safe to re-run: every step is an upgrade/apply, and secrets are only created once.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/versions.env
source scripts/versions.env

API_SRC="${API_SRC:-.work/secure-api-platform}"
SKIP_CLUSTER_CREATE="${SKIP_CLUSTER_CREATE:-false}"

log() { printf '\n==> %s\n' "$*"; }

if [[ ! -d "$API_SRC/.git" ]]; then
  log "Cloning $API_REPO into $API_SRC"
  git clone --depth 1 "$API_REPO" "$API_SRC"
fi
TAG="$(git -C "$API_SRC" rev-parse --short=12 HEAD)"
IMAGE="incident-tracker-api:${TAG}"

if [[ "$SKIP_CLUSTER_CREATE" != "true" ]]; then
  if ! kind get clusters | grep -qx "$CLUSTER_NAME"; then
    log "Creating kind cluster $CLUSTER_NAME"
    kind create cluster --config kind/cluster.yaml --wait 120s
  fi
fi

log "Building $IMAGE from $API_SRC"
docker build -t "$IMAGE" "$API_SRC"
kind load docker-image "$IMAGE" --name "$CLUSTER_NAME"

log "Namespaces"
kubectl apply -f platform/namespaces.yaml

# Secrets are generated here, on the machine running the lab, and never written
# to the repository. Existing ones are kept so re-runs do not invalidate tokens.
ensure_secret() { # namespace name key=value...
  local ns="$1" name="$2"; shift 2
  if ! kubectl -n "$ns" get secret "$name" >/dev/null 2>&1; then
    local args=()
    for kv in "$@"; do args+=(--from-literal="$kv"); done
    kubectl -n "$ns" create secret generic "$name" "${args[@]}" >/dev/null
    echo "created secret $ns/$name"
  fi
}
ensure_secret monitoring grafana-admin admin-user=admin "admin-password=$(openssl rand -hex 16)"
ensure_secret incident-api incident-api-secret "SECRET_KEY=$(openssl rand -hex 32)"

log "Helm repositories"
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts --force-update >/dev/null
helm repo add kyverno https://kyverno.github.io/kyverno/ --force-update >/dev/null
helm repo update prometheus-community kyverno >/dev/null

log "kube-prometheus-stack $KPS_CHART_VERSION"
helm upgrade --install kps prometheus-community/kube-prometheus-stack \
  --version "$KPS_CHART_VERSION" --namespace monitoring \
  -f platform/kube-prometheus-stack-values.yaml --wait --timeout 10m

log "blackbox exporter $BLACKBOX_CHART_VERSION"
helm upgrade --install blackbox prometheus-community/prometheus-blackbox-exporter \
  --version "$BLACKBOX_CHART_VERSION" --namespace monitoring \
  -f platform/blackbox-exporter-values.yaml --wait --timeout 5m

log "Kyverno $KYVERNO_CHART_VERSION and lab policies"
helm upgrade --install kyverno kyverno/kyverno \
  --version "$KYVERNO_CHART_VERSION" --namespace kyverno \
  -f platform/kyverno-values.yaml --wait --timeout 10m
kubectl apply -k policies/kyverno/base
kubectl wait --for=jsonpath='{.status.conditionStatus.ready}'=true \
  validatingpolicies.policies.kyverno.io --all --timeout=180s
kubectl wait --for=jsonpath='{.status.conditionStatus.ready}'=true \
  imagevalidatingpolicies.policies.kyverno.io --all --timeout=180s

log "incident-api ($IMAGE)"
helm upgrade --install incident-api charts/incident-api --namespace incident-api \
  --set image.tag="$TAG" --wait --timeout 5m

log "Done"
kubectl -n incident-api get pods -o wide
cat <<EOF

API:        kubectl -n incident-api port-forward svc/incident-api 8000:8000
Prometheus: kubectl -n monitoring port-forward svc/kps-prometheus 9090:9090
Grafana:    kubectl -n monitoring port-forward svc/grafana 3000:80
            password: kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d
Tests:      make test
EOF
