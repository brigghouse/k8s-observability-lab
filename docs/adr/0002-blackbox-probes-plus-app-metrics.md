# ADR 0002: Blackbox probes always, application metrics when available

- Status: accepted
- Date: 2026-12-03

## Context

The API has no `/metrics` endpoint today; one is being added in secure-api-platform (request count, latency histogram, failed logins). We need monitoring that works now and improves when metrics arrive, without rewriting the alerts.

## Options

1. **Blackbox only.** Works with any HTTP service and sees total outages (no pods, NetworkPolicy mistakes) because it tests from outside the pod. But it samples one cheap endpoint every 10 s and cannot see errors on real requests.
2. **App metrics only.** Shows exactly what users get, per endpoint. Goes silent when the process is gone or no one is using it, which is precisely when you need to know.
3. **Both, with one set of alert rules.**

## Decision

Option 3.

- A `Probe` (blackbox exporter, `http_2xx`) checks `GET /health` through the Service every 10 s. `IncidentApiDown` and `IncidentApiProbeMissing` always use it.
- With `metrics.enabled=true` the chart adds a `ServiceMonitor` for `/metrics` and the SLI recording rules switch from probe results to request outcomes (5xx / all, excluding `/health` and `/metrics`). Request-latency and failed-login alerts are added.
- Burn-rate alerts read only the recording rules `incident_api:slo_errors:ratio_rate<window>`, so they are the same in both modes. Both variants have `promtool` unit tests.
- Metric names the rules expect are values (`metrics.names.*`), so a different instrumentation library means a values change, not a template change.
- kube-state-metrics and cAdvisor (both from kube-prometheus-stack) cover restarts, CPU and memory.

## Consequences

- `/metrics` is served on the app port. The chart's Ingress routes only `/auth`, `/incidents`, `/audit` and `/health`, so `/metrics` and `/docs` are not exposed outside the cluster, and the NetworkPolicy only admits the monitoring and ingress namespaces.
- Request-based alerts depend on the exact metric and label names the app exports. Until the app's endpoint is released, the request-SLI tests run against the names in values.yaml, not against the real exporter.
