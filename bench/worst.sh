#!/usr/bin/env bash
# The dearest inputs of one machine: what a step of the spec's cost model takes
# and what a character needs in memory, in each language of the bench image
# (fuzz/src/worst.ts). Meant for the image of bench/Dockerfile (bench/remote.sh
# --worst runs it on a Hetzner server), but runs anywhere with the toolchains:
#
#   bench/worst.sh                                 # writes bench/results/worst-<date>-<commit>/
#   BENCH_QUICK=1 bench/worst.sh                   # small inputs, to check the script (bench/.out/worst-quick/)
#
# Environment: BENCH_LANGS (default typescript,rust,go,python,jvm,zig),
# BENCH_QUICK, BENCH_COMMIT and BENCH_MACHINE (as bench/run.sh).
set -euo pipefail
cd "$(dirname "$0")/.."

langs=${BENCH_LANGS:-typescript,rust,go,python,jvm,zig}
commit=${BENCH_COMMIT:-$(git rev-parse HEAD 2>/dev/null || echo unknown)}
machine=${BENCH_MACHINE:-$(uname -n)}
if [ -n "${BENCH_QUICK:-}" ]; then
  dest=bench/.out/worst-quick
else
  dest=bench/results/worst-$(date -u +%Y-%m-%dT%H%MZ)-$(printf %.12s "$commit")
fi
mkdir -p "$dest"

step() { printf '\n== %s (%s)\n' "$*" "$(date -u +%H:%M:%S)"; }

step "install"
pnpm --dir typescript install --frozen-lockfile
step "build $langs"
for lang in $(echo "$langs" | tr , ' '); do
  case $lang in
    # Only the rule runners, which decode whole values: not every part of fuzz/build.sh.
    typescript) pnpm --dir typescript --filter ./packages/haus build ;;
    rust) cargo build -q --release --manifest-path rust/Cargo.toml -p haus-fmt-schema --example rule_runner ;;
    go) mkdir -p fuzz/.build && go -C go build -o ../fuzz/.build/go-rule-runner ./internal/cmd/haus-rule-runner ;;
    zig) (cd zig && zig build rule-runner -Doptimize=ReleaseSafe -Dcpu=baseline) ;;
    jvm) (cd jvm && ./gradlew -q --no-daemon :haus:testClasses) ;;
    python)
      # The environment that the runners expect, with the native core as in bench/run.sh.
      (cd python && uv sync -q)
      if [ -d python/native ]; then
        (cd python && VIRTUAL_ENV="$PWD/.venv" uvx --from 'maturin>=1.9,<2' maturin develop --release --uv)
      fi
      ;;
    *) echo "bench/worst.sh: no runner for $lang" >&2; exit 2 ;;
  esac
done

step "run"
free=$(awk '/MemAvailable/ { print int($2 / 1024) }' /proc/meminfo 2>/dev/null || true)
# At most three quarters of the memory that is free, for each run.
rss=$(( ${free:-2700} * 3 / 4 ))
export JAVA_TOOL_OPTIONS="${JAVA_TOOL_OPTIONS:-} -Xmx$(( rss * 3 / 4 ))m"
printf 'commit %s\nmachine %s\nnode %s, %s, %s\n\n' "$commit" "$machine" "$(node --version)" "$(rustc --version 2>/dev/null)" "$(go version 2>/dev/null)" > "$dest/results.txt"
node fuzz/src/worst.ts --runners "$langs" --rss "$rss" --out "$dest/worst.json" ${BENCH_QUICK:+--quick} | tee -a "$dest/results.txt"
step "done: $dest"
