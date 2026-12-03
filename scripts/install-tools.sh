#!/usr/bin/env bash
# Install the pinned CLI tools this repo uses into ./.bin (or $BIN_DIR).
# Every download is checked against a SHA-256 recorded here, so a tampered or
# swapped release asset fails the install instead of running in CI.
# Linux x86_64 only, which is what GitHub-hosted runners use.
set -euo pipefail

BIN_DIR="${BIN_DIR:-$(cd "$(dirname "$0")/.." && pwd)/.bin}"
mkdir -p "$BIN_DIR"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# name | version | url | sha256 | path of the binary inside the archive
TOOLS=$(cat <<'EOF'
helm|v4.3.2|https://get.helm.sh/helm-v4.3.2-linux-amd64.tar.gz|d1c0278d46beab79582d7e50f5b3dc206944ba8e577cde618513fd07daa53983|linux-amd64/helm
kubeconform|v0.8.0|https://github.com/yannh/kubeconform/releases/download/v0.8.0/kubeconform-linux-amd64.tar.gz|9bc2bffbf71f261128533edaf912153948b7ff238f9a531ae6d34466ec287883|kubeconform
kube-linter|v0.8.3|https://github.com/stackrox/kube-linter/releases/download/v0.8.3/kube-linter-linux.tar.gz|1a6d8419b11971372971fdbc22682b684ebfb7cf1c39591662d1b6ca736c41df|kube-linter
trivy|v0.76.2|https://github.com/aquasecurity/trivy/releases/download/v0.76.2/trivy_0.76.2_Linux-64bit.tar.gz|bc0fc726e017b8927a62b2d3531d7a84ee01769daf5c99ed866dced54089fdbf|trivy
promtool|v3.16.0|https://github.com/prometheus/prometheus/releases/download/v3.16.0/prometheus-3.16.0.linux-amd64.tar.gz|68727009472a2c02e1ff7f062fd5b3e637285bffc8fc2d340c76fb449d6e0f34|prometheus-3.16.0.linux-amd64/promtool
kyverno|v1.20.0|https://github.com/kyverno/kyverno/releases/download/v1.20.0/kyverno-cli_v1.20.0_linux_x86_64.tar.gz|06b8f3ca7b5626473be8fb4d343ad54ab84e317142766f72420e7d44b80942e2|kyverno
actionlint|v1.7.12|https://github.com/rhysd/actionlint/releases/download/v1.7.12/actionlint_1.7.12_linux_amd64.tar.gz|8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8|actionlint
syft|v1.57.2|https://github.com/anchore/syft/releases/download/v1.57.2/syft_1.57.2_linux_amd64.tar.gz|ad92bd3ec1b94a3df01d4d0aec199afa9c42b72e86da436ff5f837914d32706b|syft
shellcheck|v0.11.0|https://github.com/koalaman/shellcheck/releases/download/v0.11.0/shellcheck-v0.11.0.linux.x86_64.tar.xz|8c3be12b05d5c177a04c29e3c78ce89ac86f1595681cab149b65b97c4e227198|shellcheck-v0.11.0/shellcheck
yq|v4.54.3|https://github.com/mikefarah/yq/releases/download/v4.54.3/yq_linux_amd64.tar.gz|09a25baa0e136b8633949e03117fc82cb9e50d10910f988ef17a1305539ebce4|yq_linux_amd64
EOF
)

want="${*:-all}"
while IFS='|' read -r name version url sha inner; do
  if [[ "$want" != "all" && " $want " != *" $name "* ]]; then continue; fi
  if [[ -x "$BIN_DIR/$name" && -f "$BIN_DIR/.$name.version" && "$(cat "$BIN_DIR/.$name.version")" == "$version" ]]; then
    continue
  fi
  archive="$WORK/$(basename "$url")"
  curl -fsSL --retry 3 -o "$archive" "$url"
  echo "$sha  $archive" | sha256sum --check --quiet - || { echo "checksum mismatch for $name $version" >&2; exit 1; }
  mkdir -p "$WORK/$name"
  tar -xf "$archive" -C "$WORK/$name"
  install -m 0755 "$WORK/$name/$inner" "$BIN_DIR/$name"
  echo "$version" > "$BIN_DIR/.$name.version"
  echo "installed $name $version"
done <<< "$TOOLS"
