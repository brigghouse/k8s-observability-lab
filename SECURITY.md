# Security

## Reporting a problem

Please report vulnerabilities privately through GitHub's "Report a vulnerability" (Security tab of this repository) rather than in a public issue. I aim to reply within a week. This is a personal portfolio project with no production users, so there is no bounty.

## What this repository is responsible for

This repo deploys [secure-api-platform](https://github.com/brigghouse/secure-api-platform); vulnerabilities in the application code belong there. Here the scope is the deployment and the pipeline:

| Area | Control | Where it is enforced or tested |
|---|---|---|
| Container runtime | non-root UID 10001, read-only root FS, no capabilities, no privilege escalation, seccomp RuntimeDefault, no service-account token | chart `values.yaml`; Pod Security `restricted` on the namespace; checked live in `tests/smoke.sh` |
| Admission | Kyverno: no privileged, runAsNonRoot, limits required, no `:latest`; registry + signature in production | `policies/kyverno/`; `kyverno test` in CI; live denial in `tests/smoke.sh` |
| Network | default-deny NetworkPolicy for the API pods, ingress only from `monitoring` and `ingress-nginx`, egress only DNS | `templates/networkpolicy.yaml`; blocked request checked in `tests/smoke.sh` |
| Secrets | `SECRET_KEY` and the Grafana password are generated at install time (`openssl rand`) and never committed; the chart only references a Secret by name | `scripts/up.sh`, CI workflow |
| Supply chain | image SBOM (CycloneDX, syft), cosign keyless signature and SBOM attestation from GitHub OIDC, pushed only from `main`; verified with `cosign verify` | `.github/workflows/ci.yml` (`supply-chain` job) |
| CI | every third-party action pinned to a commit SHA, `permissions: contents: read` by default, `id-token`/`packages` write only in the job that signs and pushes; CLI tools downloaded with pinned SHA-256 checksums; Dependabot for action updates; actionlint | `.github/` and `scripts/install-tools.sh` |
| Misconfiguration scanning | kube-linter (all checks, each exclusion justified), trivy config, kubeconform -strict | `scripts/static-checks.sh` |

## Known limitations

See the "Limits" section of the README. The most security-relevant ones:

- `SECRET_KEY` is passed as an environment variable (the app only reads it from the environment), so it is visible to anyone who can `exec` into the pod or read the pod's environment through the node.
- The app's login throttle is in memory and per process; restarts reset it.
- The kind lab runs the signature policy in Audit mode, because the lab image is built locally and is not signed.
