# Runbook: IncidentApiMemoryNearLimit

**Alert (warning):** the `api` container's working set has been above 90% of its memory limit (384 MiB) for 5 minutes. The next step is an OOM kill.

## Why this service uses memory in bursts

Password hashing uses Argon2 with its default 64 MiB memory cost per hash. Each concurrent login therefore needs about 64 MiB on top of the baseline, so five simultaneous logins can take the container to its limit. A burst of logins, legitimate or an attack, is the first thing to check.

## Check

```promql
container_memory_working_set_bytes{namespace="incident-api", container="api"}
sum(rate(incident_api_login_failures_total{namespace="incident-api"}[5m]))   # needs metrics.enabled
```

```bash
kubectl -n incident-api logs deploy/incident-api --since=15m | grep -c '/auth/token'
```

## Mitigate

- Attack or abuse: see [login-failures.md](login-failures.md); rate-limit at the ingress.
- Legitimate growth: raise `resources.limits.memory` in values.yaml. Keep the request close to the measured baseline so scheduling stays honest.
- Steady growth without login traffic is a leak: capture the trend from the dashboard and raise it with the app owners.
