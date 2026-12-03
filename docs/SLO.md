# Service level objective: Incident API availability

## Objective

**99.5% of events succeed, measured over a rolling 30 days.**

| | |
|---|---|
| Error budget | 0.5% of events |
| As downtime | 30 d x 24 h x 0.005 = **3.6 h (3 h 36 min) per 30 days** |
| Per week, if spread evenly | about 50 minutes |

99.5% is deliberately not 99.9%. The service runs as one replica on SQLite (docs/adr/0001), so every deploy and every node drain is a short outage. A target the architecture cannot meet would only teach people to ignore the alerts.

## What an "event" is

Two SLI sources, selected by `metrics.enabled` in the chart. The alerts are identical for both because they read the same recording rules (`incident_api:slo_errors:ratio_rate<window>`).

| Source | Good event | Bad event | When |
|---|---|---|---|
| Blackbox probe (default) | `GET /health` through the Service returns 2xx within 5 s | anything else, including timeouts and no endpoints | always available, even if the app is fully down |
| Request metrics | an API request (not `/health` or `/metrics`) answered with a non-5xx status | a 5xx response | once the app exposes `/metrics` |

Probe-based measurement sees outages the app cannot report (no pods, broken NetworkPolicy, Service with no endpoints) but samples only every 10 s and does not exercise the database. Request-based measurement reflects what users saw but goes silent when there is no traffic or no process. That is why `IncidentApiDown` stays probe-based in both modes.

4xx responses are not errors: a wrong password or a malformed request is the caller's problem, and counting it would let an attacker spend our budget.

## Error budget and burn rate

Burn rate = observed error ratio / budget ratio. At burn rate 1 the budget lasts exactly 30 days. At 14.4 it is gone in about 2 days.

Alerting follows the multi-window, multi-burn-rate method from the Google SRE Workbook (chapter 5, "Alerting on SLOs"):

| Alert | Long window | Short window | Burn rate | Budget spent when it fires | Severity |
|---|---|---|---|---|---|
| ErrorBudgetBurnFast | 1h | 5m | 14.4 | 2% | page |
| ErrorBudgetBurnFast | 6h | 30m | 6 | 5% | page |
| ErrorBudgetBurnSlow | 1d | 2h | 3 | 10% | ticket |
| ErrorBudgetBurnSlow | 3d | 6h | 1 | 10% | ticket |

- The long window gives precision: a short blip cannot spend 2% of a month's budget.
- The short window gives fast reset: once the problem stops, the alert stops within minutes instead of staying red for the rest of the hour.

These thresholds are tested in `tests/rules/*.test.yaml` with `promtool test rules`, including "one failed probe in five minutes does not page" and "a steady 2% failure rate opens a ticket but does not page".

## What happens when the budget is spent

Agreed in advance, so the number decides and not the loudest person:

1. Budget below 25%: changes need a rollback plan written in the PR.
2. Budget spent: only fixes for reliability or security ship until the 30-day window recovers.
3. Each page gets a short write-up: what spent the budget, and what stops it happening again.

## Known gaps

- Latency is alerted on (p95 > 0.5 s) but is not part of the SLO yet. A latency SLO would need the request histogram from `/metrics`.
- With the probe SLI, 10 s resolution means outages shorter than about 10 s may be missed entirely.
- On a Prometheus with less history than an alert's long window (a new cluster), the long window is dominated by recent data, so a few minutes of outage can fire both burn-rate alerts. The `make docker-check` run shows exactly this. With days of history the alerts behave as the unit tests describe.
