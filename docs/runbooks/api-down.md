# Runbook: IncidentApiDown / IncidentApiProbeMissing

**Alerts**
- `IncidentApiDown` (critical, pages): every blackbox probe of `GET /health` through the Service has failed for 1 minute.
- `IncidentApiProbeMissing` (warning): Prometheus has no `probe_success` series for the API at all, so `IncidentApiDown` cannot fire. Treat it as "monitoring is blind".

**User impact:** analysts cannot log in, read or record incidents.

## Check, in this order

1. Is there a Ready pod?
   ```bash
   kubectl -n incident-api get pods -l app.kubernetes.io/name=incident-api -o wide
   kubectl -n incident-api get endpoints incident-api
   ```
   - No pod or `0/1`: go to step 2.
   - Pod Ready but alert firing: go to step 4 (probe path).
2. Why is it not running?
   ```bash
   kubectl -n incident-api describe pod -l app.kubernetes.io/name=incident-api
   kubectl -n incident-api logs deploy/incident-api --previous --tail=100
   kubectl -n incident-api get events --sort-by=.lastTimestamp | tail -20
   ```
   Common causes:
   - `SECRET_KEY must be set and at least 32 characters long` in the logs: the Secret `incident-api-secret` is missing or short. Recreate it (`openssl rand -hex 32`). Existing tokens become invalid.
   - `CreateContainerConfigError`: same Secret missing.
   - Pod `Pending` with a volume message: the PVC cannot attach. With `Recreate` the old pod must be gone first; check `kubectl get volumeattachments`.
   - Admission denied in events: Kyverno or Pod Security rejected the pod. Read the message; it names the policy.
   - `OOMKilled`: see [memory-near-limit.md](memory-near-limit.md).
3. Was there a deploy? `helm -n incident-api history incident-api`. Roll back with `helm -n incident-api rollback incident-api <revision>` if the failure started with it.
4. Probe path (pod Ready, probe failing):
   ```bash
   kubectl -n monitoring logs deploy/blackbox-exporter --tail=50
   kubectl -n incident-api get networkpolicy incident-api -o yaml
   ```
   The NetworkPolicy only admits the `monitoring` and `ingress-nginx` namespaces. A renamed monitoring namespace breaks probing without breaking the API.
5. `IncidentApiProbeMissing`: check the `Probe` object exists (`kubectl -n incident-api get probes`) and that Prometheus lists target `probe/incident-api/incident-api-health` under Status > Targets.

## After recovery

The outage spent error budget. Check the Grafana "Incident API" dashboard, "Error budget remaining (30d)", and note the figure in the incident record.
