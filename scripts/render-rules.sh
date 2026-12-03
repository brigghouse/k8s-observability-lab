#!/usr/bin/env bash
# Render the chart's PrometheusRule twice (probe-based SLI and request-based SLI)
# and write each rule set as a plain Prometheus rules file for promtool.
set -euo pipefail
cd "$(dirname "$0")/.."
HELM="${HELM:-helm}"
OUT="${OUT:-build/rules}"
mkdir -p "$OUT"

render() {
  local name="$1"; shift
  "$HELM" template incident-api charts/incident-api --namespace incident-api "$@" \
    --show-only templates/prometheusrule.yaml | yq '.spec' > "$OUT/$name.yaml"
  echo "wrote $OUT/$name.yaml"
}

render probe-sli
render request-sli --set metrics.enabled=true
