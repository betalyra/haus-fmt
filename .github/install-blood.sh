#!/bin/sh
# Install the Blood release named by $BLOOD_VERSION (see workflows/ci.yml)
# with a repo-pinned SHA-256 checksum and put it on the PATH of the following steps.
set -eu
ver="${BLOOD_VERSION:?BLOOD_VERSION must be set}"
platform=$(uname -sm)
case "$ver:$platform" in
  "0.0.23:Darwin arm64")
    host=macos-arm64
    sha256=f211878a859e2c230a952092a10b07979783afc18d68ab321f4ea927c3e34355
    ;;
  "0.0.23:Linux x86_64")
    host=linux-x86_64
    sha256=22bc7b4896607dfc0d69dab91db54416b94367b81646e77d12054f682866ec9a
    ;;
  "0.0.23:Linux aarch64")
    host=linux-arm64
    sha256=d91624e00ac7560d213b17b6e0e44bd147710971a15a4fbd6985bf6efb506d7e
    ;;
  *) echo "no pinned SHA-256 for blood $ver on $platform in .github/install-blood.sh" >&2; exit 1 ;;
esac

archive="blood-$ver-$host.tar.gz"
base="https://github.com/anomalyco/blood/releases/download/v$ver"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

curl -fsSL "$base/$archive" -o "$tmp/$archive"
(
  cd "$tmp"
  printf '%s  %s\n' "$sha256" "$archive" > archive.sha256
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
