#!/usr/bin/env bash
# Shared helpers for tests/smoke.sh and tests/chaos.sh.
# Every check appends a row to $RESULTS (Markdown table), which CI copies into
# the job summary, so the evidence for each claim is visible on the run page.

RESULTS="${RESULTS:-build/e2e-results.md}"
mkdir -p "$(dirname "$RESULTS")"
CURRENT=""
PF_PIDS=()

step() { CURRENT="$1"; printf -- '--> %s\n' "$1"; }
ok() { printf '| %s | pass | %s |\n' "$CURRENT" "${1:-}" >> "$RESULTS"; printf '    ok %s\n' "${1:-}"; CURRENT=""; }
die() { printf '    FAIL: %s\n' "$*" >&2; printf '| %s | **FAIL** | %s |\n' "$CURRENT" "$*" >> "$RESULTS"; CURRENT=""; exit 1; }

on_exit() {
  local rc=$?
  if [[ $rc -ne 0 && -n "$CURRENT" ]]; then
    printf '| %s | **FAIL** | exit %s |\n' "$CURRENT" "$rc" >> "$RESULTS"
  fi
  for pid in "${PF_PIDS[@]:-}"; do [[ -n "$pid" ]] && kill "$pid" 2>/dev/null || true; done
  exit "$rc"
}
trap on_exit EXIT

# retry <timeout-seconds> <interval-seconds> <command...>
retry() {
  local timeout="$1" interval="$2"; shift 2
  local start=$SECONDS
  until "$@"; do
    (( SECONDS - start >= timeout )) && return 1
    sleep "$interval"
  done
}

# port_forward <namespace> <resource> <local-port> <remote-port>
port_forward() {
  local ns="$1" res="$2" lport="$3" rport="$4"
  kubectl -n "$ns" port-forward "$res" "${lport}:${rport}" >/dev/null 2>&1 &
  PF_PIDS+=("$!")
  retry 30 1 curl -s -o /dev/null "http://127.0.0.1:${lport}/" || die "port-forward to $ns/$res did not come up"
}

stop_port_forwards() {
  for pid in "${PF_PIDS[@]:-}"; do [[ -n "$pid" ]] && kill "$pid" 2>/dev/null || true; done
  PF_PIDS=()
}

PROM="${PROM:-http://127.0.0.1:19090}"
# prom_query <promql> -> prints the first sample value, or nothing
prom_query() {
  curl -fsS --get --data-urlencode "query=$1" "$PROM/api/v1/query" | jq -r '.data.result[0].value[1] // empty'
}
