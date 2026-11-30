#!/bin/sh
# Install the Roc release named by $ROC_VERSION (see workflows/ci.yml) and
# put it on the PATH of the following steps.
set -eu
asset="roc-linux_x86_64-$ROC_VERSION.tar.gz"
curl -fsSL -o /tmp/roc.tar.gz "https://github.com/roc-lang/roc/releases/download/$ROC_VERSION/$asset"
mkdir -p "$HOME/roc"
tar -xzf /tmp/roc.tar.gz -C "$HOME/roc"
# Find the binary rather than assume the archive's layout.
bin=$(find "$HOME/roc" -type f -name roc -perm -u+x | head -n 1)
[ -n "$bin" ] || { echo "no roc binary in $asset" >&2; exit 1; }
dirname "$bin" >> "$GITHUB_PATH"
"$bin" version
