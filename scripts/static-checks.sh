#!/usr/bin/env bash
# Check functions are called through run(), which shellcheck cannot see.
# shellcheck disable=SC2329
# All checks that need no cluster. Used by `make lint` and the CI "static" job.
# Runs every check even if an earlier one fails, prints a summary table and
# writes it to build/static-results.md (CI appends that to the job summary).
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
export PATH="$PWD/.bin:$PATH"

K8S_VERSION="${K8S_VERSION:-1.35.0}"
CRD_SCHEMAS='https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
CHART=charts/incident-api
OUT=build
RESULTS="$OUT/static-results.md"
mkdir -p "$OUT/rendered"
printf '### Static checks\n\n| Check | Result |\n|---|---|\n' > "$RESULTS"
failed=0

run() { # run <label> <command...>
  local label="$1"; shift
  printf '\n==> %s\n' "$label"
  if "$@"; then
    printf '| %s | pass |\n' "$label" >> "$RESULTS"
  else
    printf '| %s | **FAIL** |\n' "$label" >> "$RESULTS"
    failed=1
  fi
}

render_all() {
  helm template incident-api "$CHART" -n incident-api > "$OUT/rendered/default.yaml" &&
  helm template incident-api "$CHART" -n incident-api -f "$CHART/ci/scale-out-values.yaml" > "$OUT/rendered/scale-out.yaml" &&
  helm template incident-api "$CHART" -n incident-api -f environments/dev/values.yaml > "$OUT/rendered/env-dev.yaml" &&
  helm template incident-api "$CHART" -n incident-api -f environments/prod/values.yaml > "$OUT/rendered/env-prod.yaml" &&
  kubectl kustomize policies/kyverno/base > "$OUT/rendered/policies-lab.yaml" &&
  kubectl kustomize policies/kyverno/production > "$OUT/rendered/policies-prod.yaml"
}

# The chart must refuse unsafe combinations instead of rendering them.
guards_hold() {
  local ok=0
  helm template x "$CHART" --set replicaCount=2 >/dev/null 2>&1 && { echo "rendered 2 replicas on SQLite"; ok=1; }
  helm template x "$CHART" --set image.tag=latest >/dev/null 2>&1 && { echo "rendered image tag latest"; ok=1; }
  helm template x "$CHART" --set secret.existingSecret= >/dev/null 2>&1 && { echo "rendered without a secret"; ok=1; }
  helm template x "$CHART" --set replicaCount=2 --set allowSplitData=true >/dev/null 2>&1 && { echo "rendered 2 replicas sharing an RWO PVC"; ok=1; }
  helm template x "$CHART" --set image.requireDigest=true >/dev/null 2>&1 && { echo "rendered a tag where a digest is required"; ok=1; }
  [[ $ok == 0 ]] && echo "all five unsafe combinations refused"
  return "$ok"
}

kubeconform_all() {
  kubeconform -strict -summary -kubernetes-version "$K8S_VERSION" \
    -schema-location default -schema-location "$CRD_SCHEMAS" \
    "$OUT"/rendered/*.yaml argocd/*.yaml platform/namespaces.yaml
}

kyverno_on_chart() {
  # The rendered Deployment (lab values and prod values) must pass every Deny
  # policy. Namespace labels come from the values file the policy unit tests use.
  # Only the Deployment is passed: the CLI cannot load CRD kinds it has no schema for.
  local variant out
  for variant in default env-prod; do
    yq 'select(.kind == "Deployment")' "$OUT/rendered/$variant.yaml" > "$OUT/deployment-$variant.yaml"
    out=$(kyverno apply \
      policies/kyverno/base/disallow-privileged-containers.yaml \
      policies/kyverno/base/require-run-as-non-root.yaml \
      policies/kyverno/base/require-resource-limits.yaml \
      policies/kyverno/base/disallow-latest-tag.yaml \
      --resource "$OUT/deployment-$variant.yaml" \
      --values-file policies/kyverno/tests/values.yaml 2>&1) || { echo "$out"; return 1; }
    echo "$variant: $(grep -E '^pass:' <<<"$out")"
    # Require real evaluations (4 policies, not skipped) and zero failures/errors.
    grep -qE '^pass: 4, fail: 0, warn: 0, error: 0, skip: 0' <<<"$out" || { echo "$out"; return 1; }
  done
}

run "helm lint (default, scale-out, dev, prod)" bash -c "
  helm lint --strict $CHART &&
  helm lint --strict $CHART -f $CHART/ci/scale-out-values.yaml &&
  helm lint --strict $CHART -f environments/dev/values.yaml &&
  helm lint --strict $CHART -f environments/prod/values.yaml"
run "helm template (4 value sets) + kustomize (2 policy profiles)" render_all
run "chart refuses unsafe values" guards_hold
run "kubeconform -strict (k8s $K8S_VERSION + CRD schemas)" kubeconform_all
run "kube-linter (all built-in checks, justified exclusions)" \
  kube-linter lint --config .kube-linter.yaml "$OUT/rendered/default.yaml" "$OUT/rendered/scale-out.yaml" "$OUT/rendered/env-prod.yaml"
run "trivy config (HIGH/CRITICAL)" \
  trivy config --quiet --exit-code 1 --severity HIGH,CRITICAL "$OUT/rendered"
run "promtool check rules" bash -c "scripts/render-rules.sh && promtool check rules build/rules/*.yaml"
run "promtool test rules" promtool test rules tests/rules/probe-sli.test.yaml tests/rules/request-sli.test.yaml
run "every alert links to an existing runbook" scripts/check-runbooks.sh
run "kyverno test (policy unit tests)" kyverno test policies/kyverno/tests
run "kyverno apply: rendered chart passes Deny policies" kyverno_on_chart
run "dashboard JSON parses" jq -e '.uid == "incident-api"' "$CHART/dashboards/incident-api.json"
run "actionlint" actionlint
run "shellcheck" bash -c 'shellcheck -x scripts/*.sh tests/*.sh'

echo
cat "$RESULTS"
exit $failed
