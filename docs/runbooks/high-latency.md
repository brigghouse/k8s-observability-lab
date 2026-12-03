# Runbook: IncidentApiHighLatency / IncidentApiHighRequestLatency

**Alerts (warning, ticket)**
- `IncidentApiHighLatency`: p95 of blackbox probe duration for `GET /health` over 5 minutes is above 0.5 s, for 10 minutes.
- `IncidentApiHighRequestLatency` (only with `metrics.enabled=true`): p95 of real request duration, excluding `/health` and `/metrics`, above 0.5 s for 10 minutes.

`/health` does no database or crypto work, so a slow health check means the process or node is starved, not that one endpoint is slow.

## Check

1. CPU throttling. The container limit is 500m.
   ```promql
   rate(container_cpu_cfs_throttled_periods_total{namespace="incident-api", container="api"}[5m])
     / rate(container_cpu_cfs_periods_total{namespace="incident-api", container="api"}[5m])
   ```
   Above about 0.25 means throttling is the likely cause. Argon2 password hashing is CPU and memory heavy, so a login burst (or a password-spraying attack, see [login-failures.md](login-failures.md)) shows up here first.
2. Memory pressure near the limit causes GC churn: see the memory panel on the dashboard.
3. Node pressure: `kubectl describe node <node>` (look for `MemoryPressure`, `DiskPressure`), `kubectl top node`.
4. Storage: SQLite writes go to the PVC. Slow disks hurt writes, not `/health`; if only request latency is high, compare handlers on the "Request p95 by handler" panel.

## Mitigate

- Throttled by legitimate load: raise `resources.limits.cpu` (values.yaml) and redeploy. Do not raise replicas while the app uses SQLite (docs/adr/0001).
- Login burst from a few sources: rate-limit at the ingress (`nginx.ingress.kubernetes.io/limit-rps` is set in prod values).
