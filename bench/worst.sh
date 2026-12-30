#!/usr/bin/env bash
# The dearest inputs of one machine: what a step of the spec's cost model takes
# and what a character needs in memory, in each language of the bench image
# (fuzz/src/plain/worst.ts). A language whose runner can't be built is left out. Meant for the image of bench/Dockerfile (bench/remote.sh
# --worst runs it on a Hetzner server), but runs anywhere with the toolchains:
#
#   bench/worst.sh                                 # writes bench/results/worst-<date>-<commit>/
#   BENCH_QUICK=1 bench/worst.sh                   # small inputs, to check the script (bench/.out/worst-quick/)
#
# Environment: BENCH_LANGS (default typescript,rust,go,python,jvm,zig,swift,ocaml,roc,blood),
# BENCH_QUICK, BENCH_COMMIT and BENCH_MACHINE (as bench/run.sh).
set -euo pipefail
cd "$(dirname "$0")/.."

langs=${BENCH_LANGS:-typescript,rust,go,python,jvm,zig,swift,ocaml,roc,blood}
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
# The TypeScript runner's package, which also writes the results (to-haus.ts).
pnpm --dir typescript --filter ./packages/haus build
# Only the rule runners, which decode whole values: not every part of fuzz/build.sh.
build() {
  case $1 in
    typescript) ;; # built above
    rust) cargo build -q --release --manifest-path rust/Cargo.toml -p haus-fmt-schema --example rule_runner ;;
    go) mkdir -p fuzz/.build && go -C go build -o ../fuzz/.build/go-rule-runner ./internal/cmd/haus-rule-runner ;;
    zig) cd zig && zig build rule-runner -Doptimize=ReleaseSafe -Dcpu=baseline ;;
    jvm) cd jvm && ./gradlew -q --no-daemon :haus:testClasses ;;
    python)
      # The environment that the runners expect, with the native core as in bench/run.sh.
      cd python
      uv sync -q
      if [ -d native ]; then VIRTUAL_ENV="$PWD/.venv" uvx --from 'maturin>=1.9,<2' maturin develop --release --uv; fi
      ;;
    swift)
      mkdir -p fuzz/.build
      cd swift
      swift build -q -c release --product haus-rule-runner
      cp "$(swift build -c release --show-bin-path)/haus-rule-runner" ../fuzz/.build/swift-rule-runner
      ;;
    ocaml) cd ocaml && dune build --profile release fuzz/rule_runner.exe ;;
    blood) sh fuzz/build.sh blood ;;
    roc)
      # Rust loads the schemas for it (haus-gen's side), Roc checks the values.
      cargo build -q --release --manifest-path rust/Cargo.toml -p haus-fmt-build --example rule_compile
      mkdir -p fuzz/.build
      cd roc/rules-runner
      roc build --output=../../fuzz/.build/roc-rules-runner main.roc
      ;;
    *) echo "bench/worst.sh: no runner for $1" >&2; return 2 ;;
  esac
}
built=
failed=
for lang in $(echo "$langs" | tr , ' '); do
  step "build $lang"
  # Not `if ( … )`: bash ignores `set -e` inside a condition.
  set +e
  ( set -e; build "$lang" )
  status=$?
  set -e
  if [ "$status" -eq 0 ]; then built=${built:+$built,}$lang; else failed="$failed $lang"; fi
done
[ -n "$built" ] || { echo "bench/worst.sh: no runner could be built" >&2; exit 1; }

step "run"
json=$(mktemp -d)/worst.json
free=$(awk '/MemAvailable/ { print int($2 / 1024) }' /proc/meminfo 2>/dev/null || true)
# At most three quarters of the memory that is free, for each run.
rss=$(( ${free:-2700} * 3 / 4 ))
export HAUS_JVM_OPTIMIZE=1
export JAVA_TOOL_OPTIONS="${JAVA_TOOL_OPTIONS:-} -Xmx$(( rss * 3 / 4 ))m"
printf 'commit %s\nmachine %s\nnode %s, %s, %s\n\n' "$commit" "$machine" "$(node --version)" "$(rustc --version 2>/dev/null)" "$(go version 2>/dev/null)" > "$dest/results.txt"
[ -z "$failed" ] || printf 'not measured, the build failed (the log says why):%s\n\n' "$failed" | tee -a "$dest/results.txt"
node fuzz/src/plain/worst.ts --runners "$built" --rss "$rss" --out "$json" ${BENCH_QUICK:+--quick} | tee -a "$dest/results.txt" \
  || echo "a runner failed: the numbers of the others are in $dest"
if [ -f "$json" ]; then node bench/to-haus.ts worst "$json" "$dest/worst.haus" || cp "$json" "$dest/"; fi
step "done: $dest"
