# k8s-observability-lab

[![ci](https://github.com/brigghouse/k8s-observability-lab/actions/workflows/ci.yml/badge.svg)](https://github.com/brigghouse/k8s-observability-lab/actions/workflows/ci.yml)

Runs my [secure-api-platform](https://github.com/brigghouse/secure-api-platform) incident-tracker API on Kubernetes the way I would want it run in production: a hardened Helm chart, admission policies that reject unsafe pods, a signed and attested image, Prometheus monitoring with SLO burn-rate alerts and runbooks, and a CI pipeline that builds all of it on a throwaway kind cluster, tests it, then breaks it on purpose and checks the alerts fire.

**Stack:** Kubernetes (kind) · Helm · kube-prometheus-stack (Prometheus, Alertmanager, Grafana) · blackbox exporter · Kyverno · cosign · syft · Argo CD · GitHub Actions · promtool · kubeconform · kube-linter · Trivy

## Why

Deploying an API is the easy part. The questions I wanted this project to answer with evidence rather than claims:

- If the pod is compromised, how little can the attacker do? (security context, NetworkPolicy, no service-account token)
- Can someone deploy a privileged container, an unsigned image or `:latest` into this namespace? (Kyverno, Pod Security Admission)
- When the API is down or slow, who finds out, how fast, and what do they do? (blackbox probes, burn-rate alerts, runbooks)
- Do those alerts actually fire? (promtool unit tests, and a chaos step in CI that takes the API down)

## Architecture

```mermaid
flowchart LR
  subgraph gh[GitHub Actions]
    static[static: lint, schemas,<br/>policy + rule unit tests]
    build[build: image, SBOM,<br/>Trivy scan]
    e2e[e2e: kind cluster,<br/>smoke + chaos tests]
    publish[publish main only:<br/>push, cosign sign + attest]
    build --> publish
    e2e --> publish
    static --> publish
  end
  publish -->|signed image + SBOM attestation| ghcr[(ghcr.io/brigghouse/incident-api)]

  subgraph cluster[Kubernetes cluster]
    subgraph ns_app[namespace incident-api<br/>PSA restricted, Kyverno enforced]
      svc[Service :8000] --> pod[incident-api pod<br/>UID 10001, read-only FS]
      pod --> pvc[(PVC: SQLite)]
      np[NetworkPolicy:<br/>default deny]
    end
    subgraph ns_mon[namespace monitoring]
      bb[blackbox exporter] -->|GET /health every 10s| svc
      prom[Prometheus] -->|Probe| bb
      prom -->|ServiceMonitor /metrics<br/>when metrics.enabled| svc
      prom --> ksm[kube-state-metrics<br/>+ cAdvisor]
      prom -->|PrometheusRules| am[Alertmanager<br/>page / ticket]
      graf[Grafana<br/>dashboard from ConfigMap] --> prom
    end
    kyv[Kyverno admission] -.->|deny / audit| ns_app
  end
  ingress[ingress-nginx<br/>routes /auth /incidents /audit /health] --> svc
  argo[Argo CD<br/>dev auto, prod manual] -.->|syncs chart + values| cluster
  ghcr -.-> pod
```

## What is in the repo

| Path | What it is |
|---|---|
| `charts/incident-api/` | Helm chart: Deployment, Service, PVC, NetworkPolicy, ServiceAccount, Probe, PrometheusRule, dashboard ConfigMap; optional Ingress, ServiceMonitor, HPA, PDB |
| `platform/` | Values for kube-prometheus-stack, blackbox exporter and Kyverno, and the namespaces |
| `policies/kyverno/` | Five `ValidatingPolicy` and one `ImageValidatingPolicy`; `base/` (lab) and `production/` profiles; unit tests in `tests/` |
| `tests/rules/` | `promtool` unit tests for every alert, for both SLI modes |
| `tests/smoke.sh`, `tests/chaos.sh` | End-to-end checks run by CI against the kind cluster |
| `tests/docker-alert-check.sh` | The same alert path against the real app in plain Docker, for machines without kind |
| `scripts/` | `up.sh`, `down.sh`, `static-checks.sh`, pinned tool installer with SHA-256 checks |
| `argocd/`, `environments/` | Argo CD project and Applications, dev and prod values |
| `docs/` | [SLO](docs/SLO.md), [ADRs](docs/adr/), [runbooks](docs/runbooks/) |
| `.github/workflows/ci.yml` | static, build, e2e and publish jobs |

## Pod security context

Every setting below is in `charts/incident-api/values.yaml`. The namespace also enforces Pod Security `restricted`, and `tests/smoke.sh` checks the starred rows against the running pod.

| Setting | Why | What it limits |
|---|---|---|
| `runAsNonRoot: true`, `runAsUser: 10001`\* | The process is not root, inside or (after an escape) outside the container | Container-escape exploits that need root; writing to root-owned paths |
| `readOnlyRootFilesystem: true`\* | Only `/data` (PVC) and `/tmp` (64 MiB tmpfs) are writable | Dropping tools or web shells, changing app code at runtime |
| `allowPrivilegeEscalation: false` | Sets `no_new_privs`; setuid binaries cannot raise privileges | Local privilege escalation through setuid/setgid binaries |
| `capabilities: drop [ALL]`\* | The app binds port 8000 and needs no capability | Raw sockets (spoofing, sniffing), `CAP_SYS_ADMIN`-style breakouts |
| `seccompProfile: RuntimeDefault` | Blocks rarely needed syscalls | Kernel exploits that rely on unusual syscalls |
| `automountServiceAccountToken: false`\* | The app never calls the Kubernetes API | Using a stolen token to read Secrets or move laterally in the cluster |
| `privileged: false` | Explicit, and enforced by Kyverno | Full host access |
| CPU and memory limits | 500m CPU, 384 MiB (Argon2 needs about 64 MiB per login in flight) | One pod starving the node, whether from a bug or a resource-exhaustion attack |
| `SECRET_KEY` from `secretKeyRef` | The JWT key is generated at install time with `openssl rand -hex 32` and never in Git or in the manifest | Key leakage through the repo or rendered manifests |
| `enableServiceLinks: false` | No environment variables describing every Service in the namespace | Service discovery by a compromised process |

**NetworkPolicy:** the API pods accept traffic on port 8000 only from the `monitoring` and `ingress-nginx` namespaces, and can send only DNS. The smoke test starts a pod in `default` and checks it cannot reach the API.

## Admission policies (Kyverno)

Applied to namespaces labelled `security.lab/enforce: "true"`.

| Policy | Lab (kind) | Production |
|---|---|---|
| `disallow-privileged-containers` | Deny | Deny |
| `require-run-as-non-root` | Deny | Deny |
| `require-resource-limits` | Deny | Deny |
| `disallow-latest-tag` | Deny | Deny |
| `restrict-image-registry` (only `ghcr.io/brigghouse/incident-api`) | Audit | Deny |
| `verify-image-signatures` (cosign keyless signature **and** CycloneDX SBOM attestation, both from this repo's `ci.yml` on `main`) | Audit | Deny, `failurePolicy: Fail` |

Why the last two audit in the lab: kind runs an image built on the runner, which is not signed and not from GHCR. In Audit mode it is admitted and the violation is written to a PolicyReport; the smoke test checks that report exists, which proves the policy is evaluating. `policies/kyverno/production/` is a kustomize overlay that flips both to Deny; CI renders and schema-checks it.

Evidence: `kyverno test policies/kyverno/tests` (32 pass/fail/skip cases), `kyverno apply` of the rendered chart against the Deny policies (must pass all four), and a server-side dry run in the smoke test showing Kyverno rejecting a `:latest`, limit-less pod that Pod Security alone would admit. Why Kyverno: [ADR 0003](docs/adr/0003-kyverno-over-gatekeeper.md).

## Supply chain

On every run the `build` job builds the image from secure-api-platform, generates a CycloneDX SBOM with syft and fails on fixable HIGH/CRITICAL vulnerabilities (Trivy). Only on a push to `main`, after the static, build and e2e jobs pass, the `publish` job:

1. pushes `ghcr.io/brigghouse/incident-api:sha-<app commit>`,
2. signs the **digest** with cosign keyless signing (GitHub OIDC; no long-lived key exists),
3. attaches the SBOM as a signed attestation,
4. verifies both with the exact identity the Kyverno policy requires.

`id-token: write` and `packages: write` exist only on that job; the workflow default is `contents: read`. Every third-party action is pinned to a commit SHA, Dependabot proposes updates, CLI tools are downloaded with pinned SHA-256 checksums (`scripts/install-tools.sh`), and actionlint checks the workflow.

## Monitoring and alerts

The API serves Prometheus metrics on `/metrics`, but by default the chart measures availability from outside with the blackbox exporter, which requests `GET /health` through the Service every 10 seconds. With `metrics.enabled=true` the chart adds a ServiceMonitor for `/metrics` and the SLI switches to real request outcomes; the alert rules do not change. See [ADR 0002](docs/adr/0002-blackbox-probes-plus-app-metrics.md).

**SLO: 99.5% availability over 30 days**, an error budget of about 3 h 36 min. Full reasoning, including why not 99.9%: [docs/SLO.md](docs/SLO.md).

| Alert | Fires when | Severity | Runbook |
|---|---|---|---|
| `IncidentApiErrorBudgetBurnFast` | burn rate > 14.4 over 1h and 5m, or > 6 over 6h and 30m | critical (page) | [error-budget-burn](docs/runbooks/error-budget-burn.md) |
| `IncidentApiErrorBudgetBurnSlow` | burn rate > 3 over 1d and 2h, or > 1 over 3d and 6h | warning (ticket) | [error-budget-burn](docs/runbooks/error-budget-burn.md) |
| `IncidentApiDown` | every probe failing for 1m | critical | [api-down](docs/runbooks/api-down.md) |
| `IncidentApiProbeMissing` | no probe data for 5m (monitoring is blind) | warning | [api-down](docs/runbooks/api-down.md) |
| `IncidentApiHighLatency` | probe p95 > 500 ms for 10m | warning | [high-latency](docs/runbooks/high-latency.md) |
| `IncidentApiHighRequestLatency` | request p95 > 500 ms for 10m (`metrics.enabled`) | warning | [high-latency](docs/runbooks/high-latency.md) |
| `IncidentApiLoginFailuresHigh` | > 1 failed login/s for 5m (`metrics.enabled`) | warning (security) | [login-failures](docs/runbooks/login-failures.md) |
| `IncidentApiPodRestarting` | 3 or more restarts in 30m | warning | [pod-restarts](docs/runbooks/pod-restarts.md) |
| `IncidentApiMemoryNearLimit` | working set > 90% of the memory limit for 5m | warning | [memory-near-limit](docs/runbooks/memory-near-limit.md) |

Thresholds are chart values (`alerts.*`). Every alert has a `runbook_url`, and CI fails if one points at a file that does not exist. The rules are unit-tested with `promtool test rules` (`tests/rules/`), including the cases that must **not** alert: a 45-second blip does not fire `IncidentApiDown`, one failed probe does not page, a steady 2% error rate opens a ticket but does not page, and 4xx responses and `/health` failures do not count against the request SLI. Alertmanager routes `critical` to a `page` receiver and `warning` to `ticket` (receivers are empty in the lab).

The Grafana dashboard (`charts/incident-api/dashboards/incident-api.json`, provisioned through a labelled ConfigMap) shows availability over 1h and 30d, error budget remaining, burn rate, probe latency p50/p95, restarts, and CPU and memory against requests and limits.

## Resilience test

`tests/chaos.sh` runs in CI after the smoke test:

1. **Delete the pod.** Asserts a new pod is Ready within 90 s and the incident created by the smoke test is still there (the data is on the PVC). With `Recreate` and one replica this is a short outage by design ([ADR 0001](docs/adr/0001-sqlite-single-replica.md)); it is usually shorter than `IncidentApiDown`'s 1-minute `for`, so it should **not** page, and the test records what Prometheus saw.
2. **Sustained outage.** Scales the Deployment to zero and asserts `IncidentApiDown` goes pending within 90 s, fires within 180 s, reaches Alertmanager with receiver `page`, and clears within 180 s of scaling back.

Measured times appear in each CI run's job summary. Running the same rules against the real app in plain Docker (`make docker-check`, same probe and rule intervals), I measured: replacement container healthy after 5-7 s with the incident intact; `IncidentApiDown` pending after 16-18 s, firing after 77 s, cleared 12 s after the API came back. That matches the design: up to 10 s to the next probe, up to 15 s to the next rule evaluation, then the 60 s `for` window.

## Run it

Needs Docker, kind, kubectl, git and openssl. `make tools` installs pinned helm, kubeconform, kube-linter, trivy, promtool, kyverno, actionlint, shellcheck, syft and yq into `./.bin` (Linux x86_64).

```bash
make tools
make lint     # every check that needs no cluster, same as CI's static job
make up       # kind cluster, image from secure-api-platform, monitoring, Kyverno, the app
make test     # smoke test, then chaos test
make down
```

Without kind, `IMAGE=<locally built secure-api-platform image> make docker-check` runs the app under the same restrictions in plain Docker with the blackbox exporter and Prometheus, and times the down alert.

`make up` clones secure-api-platform into `.work/` unless `API_SRC` points at a checkout. It generates `SECRET_KEY` and the Grafana admin password into Kubernetes Secrets on first run; nothing secret is written to the repo. It prints the port-forward commands for the API, Prometheus and Grafana at the end.

## GitOps and promotion

`argocd/` holds an AppProject and three Applications. They are **not exercised in CI**: the kind job installs with Helm directly. They are schema-checked (kubeconform against the Argo CD CRDs) but have not been applied to a running Argo CD.

- **Project** `incident-tracker`: may deploy only from this repo, only to `incident-api` and `incident-api-dev`, and only the kinds the chart produces. Secrets are deliberately not in the allow-list.
- **dev** (`incident-api-dev.yaml`): tracks `main`, automated sync with prune and self-heal, values from `environments/dev/values.yaml`.
- **prod** (`incident-api-prod.yaml`): pinned to a Git tag of this repo, **manual sync**, values from `environments/prod/values.yaml`, which require an image digest (`image.requireDigest: true`; the chart refuses to render a tag).
- **policies** (`kyverno-policies-prod.yaml`): the production Kyverno profile, sync wave -1 so it lands before the app.

Promotion from dev to prod is a pull request, so it is reviewed, recorded and revertible:

1. A merge to `main` publishes `sha-<commit>`, signed and attested; the publish job's summary shows the digest.
2. A PR sets that tag in `environments/dev/values.yaml`; Argo CD syncs dev automatically.
3. Once dev looks healthy (no burn-rate alerts, smoke checks pass), a PR copies the **digest** into `environments/prod/values.yaml`, and after merge the commit is tagged (for example `v0.2.0`) and `targetRevision` in `incident-api-prod.yaml` moves to that tag.
4. Someone presses Sync on `incident-api-prod`. Kyverno in prod admits the pod only if the digest carries a valid signature and SBOM attestation from this workflow.
5. Rollback is reverting that PR and syncing.

The dev tag and prod digest in `environments/` are placeholders (all zeros) until the first promotion.

## What CI proves, and what it does not

| Claim | Proved by |
|---|---|
| Chart renders, is schema-valid and lint-clean for lab, scale-out, dev and prod values | `static` job: helm lint, kubeconform -strict (Kubernetes 1.35 + CRD schemas), kube-linter (all checks; exclusions justified in `.kube-linter.yaml`), trivy config |
| Chart refuses unsafe values (2 replicas on SQLite, `:latest`, no Secret, tag where a digest is required) | `static` job, "chart refuses unsafe values" |
| Alerts fire when they should and stay quiet when they should | `promtool test rules`, both SLI modes |
| Policies allow good pods and reject bad ones | `kyverno test` and `kyverno apply` on the rendered chart |
| The app works on Kubernetes with this security context | `e2e` job, `tests/smoke.sh` (register, login, create incident, 401 without token) |
| The security context is in effect in the running pod | `tests/smoke.sh`: UID, read-only FS, no token, empty capability set |
| NetworkPolicy blocks other namespaces | `tests/smoke.sh` |
| Kyverno enforces in the cluster | `tests/smoke.sh` dry-run denial and PolicyReport |
| Prometheus probes the API, loads the rules; Grafana has the dashboard | `tests/smoke.sh` |
| The down alert fires and reaches Alertmanager; data survives pod loss | `tests/chaos.sh` |
| Image is scanned, has an SBOM, is signed and attested | `build` and `publish` jobs |

Not proved in CI: the Argo CD manifests and promotion flow, the production Kyverno profile in a live cluster (it is rendered and schema-checked only), the Ingress (no ingress controller in the kind cluster), and the request-based SLI against the app's real `/metrics` (the tests use the metric names in `values.yaml`).

## Limits

- **One replica.** SQLite on a ReadWriteOnce volume and an in-memory login throttle mean one pod. Deploys and node drains are short outages, which is why the SLO is 99.5%. Scaling out needs the API's Postgres mode (supported by the API, not yet deployed by this chart) and a shared throttle store; the chart has the HPA and PDB ready but refuses to render them on SQLite ([ADR 0001](docs/adr/0001-sqlite-single-replica.md)).
- **`SECRET_KEY` is an environment variable**, because the app reads it only from the environment. It still comes from a Secret, but anyone who can exec into the pod can read it. A mounted file (or an external secrets operator plus a file) would be better; it needs an app change.
- **No secret rotation or external secret store.** The key is generated once at install. Rotating it logs everyone out.
- **Client IPs behind an ingress.** uvicorn trusts forwarded headers only from 127.0.0.1, so behind ingress-nginx the app's per-IP login throttle sees the ingress pod's address. The prod values add an ingress rate limit, but per-client throttling at the app needs the API's `FORWARDED_ALLOW_IPS` set to the ingress range, which these values do not set yet.
- **Probe-based SLI** samples every 10 s and only tests `/health`, which does not touch the database. Outages under about 10 s can be missed, and a broken database with a healthy process is only caught once request metrics are on.
- **Burn-rate alerts on a fresh Prometheus.** With less history than the long window, the long window is dominated by recent data, so a short outage on a new cluster can fire both burn-rate alerts. Real clusters with days of data behave as the tests describe.
- **Dashboard** assumes the `incident-api` namespace, release name and probe job name.
- **Lab only.** One-node kind cluster, empty Alertmanager receivers, no TLS inside the cluster, no backup of the SQLite volume.
- **Chart versions** for kube-prometheus-stack, blackbox exporter and Kyverno are pinned in `scripts/versions.env`; Dependabot does not update them.

## Related

- [secure-api-platform](https://github.com/brigghouse/secure-api-platform): the application, with its own tests, SAST, dependency audit and image scan.

## License

MIT, see [LICENSE](LICENSE).
