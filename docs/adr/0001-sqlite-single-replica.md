# ADR 0001: One replica, PVC and Recreate while the app uses SQLite

- Status: accepted
- Date: 2026-12-03

## Context

The original brief asked for 2 replicas, an HPA and a PodDisruptionBudget. The application (secure-api-platform) stores everything in a SQLite file and keeps its failed-login throttle in process memory.

With two replicas:

- each pod would open its own SQLite file (on an emptyDir or its own volume). A user registered through pod A would not exist on pod B, and the "first user becomes admin" rule would run once per pod, so there would be two admins.
- a single ReadWriteOnce volume cannot be mounted by pods on different nodes, and two processes writing one SQLite file over network storage risks corruption.
- the login throttle would be per pod, so an attacker gets N times the guesses.

## Decision

- `replicaCount: 1`, data on a PersistentVolumeClaim, Deployment strategy `Recreate` (the old pod is stopped before the new one starts, so the file is never open twice).
- The HPA, PDB and anti-affinity templates stay in the chart, but rendering **fails** if `replicaCount > 1` or autoscaling is on, unless `allowSplitData=true` is set, and it always fails if several replicas would share a ReadWriteOnce PVC. CI renders them with `ci/scale-out-values.yaml` so their schema and lint stay correct for the day the backend changes.
- The PDB only renders with more than one replica: `minAvailable: 1` on a single pod would block every node drain.
- The SLO is 99.5%, not 99.9%, because each deploy and each node drain is a brief outage (docs/SLO.md).

## Consequences

- Deploys cause a short outage (measured in the CI chaos test: pod deletion to Ready, reported in the job summary).
- Pod deletion loses no data: tests/chaos.sh checks that the incident created before the deletion is still there afterwards.
- To scale out, the app needs Postgres (or another shared database) and a shared throttle store such as Redis. Then: set `persistence.enabled=false`, raise `replicaCount`, enable the PDB and HPA, and switch the strategy back to RollingUpdate (automatic when persistence is off).
