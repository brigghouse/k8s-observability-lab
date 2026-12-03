# Runbook: IncidentApiErrorBudgetBurnFast / IncidentApiErrorBudgetBurnSlow

SLO: 99.5% of events succeed over 30 days. Error budget: 0.5% of events, about 3 h 36 min of total outage. See [../SLO.md](../SLO.md).

| Alert | Condition | Meaning | Response |
|---|---|---|---|
| `IncidentApiErrorBudgetBurnFast` (critical) | burn rate > 14.4 over 1h and 5m, **or** > 6 over 6h and 30m | 2% of the monthly budget gone in an hour, or 5% in six hours | Page: act now |
| `IncidentApiErrorBudgetBurnSlow` (warning) | burn rate > 3 over 1d and 2h, **or** > 1 over 3d and 6h | On track to miss the SLO this month | Ticket: fix this week |

"Events" are blackbox probes by default, or real HTTP requests (5xx = bad) when `metrics.enabled=true`.

## Check

1. Which window is hot? On the dashboard, "SLI error ratio by window" and "Burn rate, last 1h".
2. Is `IncidentApiDown` also firing? Then follow [api-down.md](api-down.md); the burn alert is the same incident.
3. If not down but failing intermittently:
   - probe-based SLI: look for flapping readiness (`kubectl -n incident-api get events`), restarts ([pod-restarts.md](pod-restarts.md)) or timeouts ([high-latency.md](high-latency.md)).
   - request-based SLI: find the handler returning 5xx:
     ```promql
     sum by (handler, status) (rate(http_requests_total{namespace="incident-api", status=~"5.."}[30m]))
     ```
     and read the matching log lines: `kubectl -n incident-api logs deploy/incident-api --since=30m | grep -i error`.
4. Correlate with deploys: `helm -n incident-api history incident-api`.

## Decide

If the budget is nearly spent, freeze risky changes until it recovers. That is the point of the budget: it turns "is it reliable enough?" into a number both developers and operators agreed in advance.
