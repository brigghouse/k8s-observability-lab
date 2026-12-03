#!/usr/bin/env bash
# Collect cluster state for debugging a failed e2e run. Never fails itself.
set -uo pipefail
OUT="${1:-build/logs}"
mkdir -p "$OUT"
kubectl get all,pvc,networkpolicy,probes,prometheusrules -A -o wide > "$OUT/resources.txt" 2>&1
kubectl get events -A --sort-by=.lastTimestamp > "$OUT/events.txt" 2>&1
kubectl get validatingpolicies,imagevalidatingpolicies -o yaml > "$OUT/kyverno-policies.yaml" 2>&1
kubectl get policyreports.wgpolicyk8s.io -A -o yaml > "$OUT/policyreports.yaml" 2>&1
kubectl get reports.openreports.io -A -o yaml > "$OUT/openreports.yaml" 2>&1
for ns in incident-api monitoring kyverno; do
  kubectl -n "$ns" describe pods > "$OUT/describe-$ns.txt" 2>&1
  for pod in $(kubectl -n "$ns" get pods -o name 2>/dev/null); do
    kubectl -n "$ns" logs "$pod" --all-containers --tail=300 > "$OUT/logs-$ns-${pod#pod/}.txt" 2>&1
    kubectl -n "$ns" logs "$pod" --all-containers --previous --tail=300 > "$OUT/logs-$ns-${pod#pod/}-previous.txt" 2>/dev/null || true
  done
done
echo "cluster state written to $OUT"
exit 0
