#!/usr/bin/env bash
# Every alert must have a runbook_url, and every runbook_url must point at a
# file that exists in docs/runbooks/. Checks both rule variants.
set -euo pipefail
cd "$(dirname "$0")/.."
base="https://github.com/brigghouse/k8s-observability-lab/blob/main/"
status=0
for f in build/rules/*.yaml; do
  while IFS=$'\t' read -r alert url; do
    if [[ -z "$url" || "$url" == null ]]; then
      echo "FAIL $f: $alert has no runbook_url"; status=1; continue
    fi
    path="${url#"$base"}"
    if [[ "$path" == "$url" ]]; then
      echo "FAIL $f: $alert runbook_url is not under $base"; status=1
    elif [[ ! -f "$path" ]]; then
      echo "FAIL $f: $alert -> $path does not exist"; status=1
    else
      echo "ok   $alert -> $path"
    fi
  done < <(yq -r '.groups[].rules[] | select(.alert) | [.alert, .annotations.runbook_url] | @tsv' "$f")
done
exit $status
