# Runbook: IncidentApiPodRestarting

**Alert (warning):** the `api` container restarted 3 or more times in 30 minutes.

## Check

```bash
kubectl -n incident-api get pods -l app.kubernetes.io/name=incident-api
kubectl -n incident-api describe pod -l app.kubernetes.io/name=incident-api | sed -n '/Last State/,/Ready/p'
kubectl -n incident-api logs deploy/incident-api --previous --tail=100
```

| Last state reason | Likely cause | Next step |
|---|---|---|
| `OOMKilled` | memory limit hit (often Argon2 hashing under concurrent logins) | [memory-near-limit.md](memory-near-limit.md) |
| `Error`, exit 1, `SECRET_KEY must be set` | Secret missing or too short | recreate `incident-api-secret` |
| `Error`, `unable to open database file` / `readonly database` | PVC not mounted or not writable by UID 10001 | check the PVC and `fsGroup` in values |
| Liveness probe failed in events | process hung or starved of CPU | [high-latency.md](high-latency.md) |

Restarts with the database on a PVC lose no data, but each restart drops in-flight requests and resets the in-memory login throttle (which an attacker could use to get more password guesses).
