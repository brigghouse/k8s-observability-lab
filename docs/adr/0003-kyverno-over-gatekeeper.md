# ADR 0003: Kyverno rather than OPA Gatekeeper for admission policy

- Status: accepted
- Date: 2026-12-03

## Context

We want the cluster, not only CI, to refuse workloads that are privileged, run as root, have no resource limits, use `:latest`, or are not signed by our pipeline. Both Kyverno and OPA Gatekeeper are CNCF admission controllers.

## Comparison

| Need | Kyverno | Gatekeeper |
|---|---|---|
| Write the four hardening rules | Kubernetes YAML + CEL expressions (`ValidatingPolicy`), the same CEL used by built-in ValidatingAdmissionPolicy | Rego in a ConstraintTemplate plus a Constraint per use |
| Verify cosign signatures and attestations | Built in (`ImageValidatingPolicy`, keyless identities, Rekor) | Not built in; needs an external data provider such as Ratify |
| Unit-test policies offline | `kyverno test` with pass/fail fixtures (in CI here) | `gator verify` |
| Audit mode with reports | `validationActions: [Audit]` writes PolicyReports | `enforcementAction: dryrun`, results on the Constraint status |

## Decision

Kyverno. The deciding point is signature verification: one tool covers both the hardening rules and the supply-chain check, with no extra component. A second reason is that CEL is the direction of Kubernetes' own ValidatingAdmissionPolicy, so the expressions transfer.

Kyverno 1.20 removed the legacy `kyverno.io/v1 ClusterPolicy` engine, so the policies are written as `policies.kyverno.io/v1 ValidatingPolicy` and `ImageValidatingPolicy`.

## Consequences

- Kyverno's admission webhook is now on the path for pods in labelled namespaces. Policies are scoped with a namespace label (`security.lab/enforce: "true"`), so a Kyverno outage can only affect pods in those namespaces, never kube-system or the monitoring stack.
- Rego knowledge on the team does not carry over.
- Pod Security Admission (`restricted`) stays on as well: it is built in and does not depend on a webhook being up.
