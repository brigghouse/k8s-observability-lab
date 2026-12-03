#!/usr/bin/env bash
# Delete the kind cluster and everything in it (including the PVC data).
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/versions.env
source scripts/versions.env
kind delete cluster --name "$CLUSTER_NAME"
