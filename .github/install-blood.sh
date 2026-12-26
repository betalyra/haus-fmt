#!/bin/sh
# Install the Blood release named by $BLOOD_VERSION (see workflows/ci.yml)
# with SHA-256 verification and put it on the PATH of the following steps.
set -eu
ver="${BLOOD_VERSION:?BLOOD_VERSION must be set}"
platform=$(uname -sm)
case "$platform" in
  "Darwin arm64") host=macos-arm64 ;;
  "Linux x86_64") host=linux_x86_64 ;;
  "Linux aarch64") host=linux-arm64 ;;
  *) echo "no prebuilt blood $ver for $platform" >&2; exit 1 ;;
esac

archive="blood-$ver-$host.tar.gz"
base="https://github.com/anomalyco/blood/releases/download/v$ver"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

curl -fsSL "$base/$archive" -o "$tmp/$archive"
curl -fsSL "$base/SHA256SUMS.txt" -o "$tmp/SHA256SUMS.txt"
(
  cd "$tmp"
  grep "  $archive\$" SHA256SUMS.txt > archive.sha256
  if command -v sha256sum >/dev/null; then
    sha256sum -c archive.sha256
  else
    shasum -a 256 -c archive.sha256
  fi
)

dir="$HOME/.local/blood"
rm -rf "$dir"
mkdir -p "$dir"
tar -xzf "$tmp/$archive" -C "$dir"
[ -x "$dir/blood" ] && [ -s "$dir/std-store/sysroot.k2" ] || {
  echo "expected blood binary and std-store in $archive" >&2
  exit 1
}
if [ -n "${GITHUB_PATH:-}" ]; then
  echo "$dir" >> "$GITHUB_PATH"
fi
"$dir/blood" --version
