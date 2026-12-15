#!/usr/bin/env bash
# The speed benchmark of one machine: TypeScript, Rust, Go, Python, the JVM and
# Zig, each against its language's JSON libraries, on a few sources. Meant for the image of
# bench/Dockerfile (bench/remote.sh runs it on a Hetzner server), but runs
# anywhere with the same toolchains:
#
#   bench/run.sh                                   # writes bench/results/<date>-<commit>/
#   BENCH_ROUNDS=2 bench/run.sh                    # every language twice: the spread between rounds is the noise
#   BENCH_QUICK=1 bench/run.sh                     # each harness's quick mode, to check the script (bench/.out/run-quick/)
#
# Environment: BENCH_SOURCES (default github-rest,kubernetes,geojson),
# BENCH_LANGS (default typescript,rust,go,python,jvm,zig), BENCH_ROUNDS (default 1), BENCH_QUICK, BENCH_COMMIT (the commit the checkout
# is; git rev-parse HEAD when it is a git checkout), BENCH_MACHINE (what the
# machine is, e.g. "hetzner ccx23 fsn1").
set -euo pipefail
cd "$(dirname "$0")/.."

sources=${BENCH_SOURCES:-github-rest,kubernetes,geojson}
rounds=${BENCH_ROUNDS:-1}
langs=,${BENCH_LANGS:-typescript,rust,go,python,jvm,zig},
quick=${BENCH_QUICK:-}
commit=${BENCH_COMMIT:-$(git rev-parse HEAD 2>/dev/null || echo unknown)}
machine=${BENCH_MACHINE:-$(uname -n)}
started=$(date -u +%Y-%m-%dT%H:%M:%SZ)
if [ -n "$quick" ]; then
  dest=bench/.out/run-quick
  ts_quick=--quick
  export HAUS_BENCH_QUICK=1
else
  dest=bench/results/$(date -u +%Y-%m-%dT%H%MZ)-$(printf %.12s "$commit")
  ts_quick=
fi
export HAUS_BENCH_SOURCES=$sources
# A results directory of its own (absolute: each harness runs in its own directory),
# so files of other steps in bench/.out (tokens, compression) don't reach the report.
export HAUS_BENCH_OUT=$PWD/bench/.out/run

step() { printf '\n== %s (%s)\n' "$*" "$(date -u +%H:%M:%S)"; }
# `run`: pnpm has commands of its own named like some scripts (`pnpm fetch`), and they win.
bench() { pnpm --dir typescript --filter haus-bench run "$@"; }

step "install (the bench package and the bindings it builds)"
pnpm --dir typescript install --frozen-lockfile --filter 'haus-bench...'
# Every bench command imports the built bindings (convert and speed build them again).
bench prepare-haus
step "fetch (every source, SHA-256 checked)"
bench fetch
step "convert $sources"
bench convert --sources "$sources"
has() { case $langs in *,$1,*) return 0 ;; *) return 1 ;; esac; }
step "build"
if has go; then go -C bench/speed/go generate; fi
if has rust; then cargo bench --manifest-path bench/speed/rust/Cargo.toml --no-run; fi
if has python; then
  uv sync --directory bench/speed/py --frozen
  # The binding's native core (python/native, Rust via PyO3), where the checkout has one: built
  # into the benchmark's environment, so the run measures what users install from a wheel.
  if [ -d python/native ]; then
    (cd python && VIRTUAL_ENV="$OLDPWD/bench/speed/py/.venv" uvx --from 'maturin>=1.9,<2' maturin develop --release --uv)
  fi
  python_core=$(uv run --directory bench/speed/py --frozen --no-sync python -c "import haus, haus._accel as a; print('native' if getattr(a, 'native', None) else 'pure')" 2>/dev/null || echo pure)
  echo "python binding: $python_core"
fi
if has jvm; then jvm/gradlew -p bench/speed/jvm --quiet classes; fi
if has zig; then zig build --build-file bench/speed/zig/build.zig; fi

for round in $(seq 1 "$rounds"); do
  if has typescript; then step "round $round of $rounds: typescript"; bench speed --sources "$sources" ${ts_quick:+"$ts_quick"}; fi
  if has rust; then step "round $round of $rounds: rust"; cargo bench --manifest-path bench/speed/rust/Cargo.toml; fi
  if has go; then step "round $round of $rounds: go"; go -C bench/speed/go run ./cmd/speed; fi
  if has python; then step "round $round of $rounds: python"; uv run --directory bench/speed/py --frozen --no-sync python -m haus_bench_speed; fi
  if has jvm; then step "round $round of $rounds: jvm"; jvm/gradlew -p bench/speed/jvm --quiet run; fi
  if has zig; then step "round $round of $rounds: zig"; zig build --build-file bench/speed/zig/build.zig run; fi
  bench report --sources "$sources"
  out=$dest/round-$round
  for name in $(echo "$sources" | tr , ' '); do
    mkdir -p "$out/$name"
    cp "$HAUS_BENCH_OUT/$name"/speed-*.json "$out/$name/"
  done
  cp "$HAUS_BENCH_OUT/results.md" "$out/results.md"
done

step "run.json"
RUN_COMMIT=$commit RUN_STARTED=$started RUN_MACHINE=$machine RUN_SOURCES=$sources RUN_ROUNDS=$rounds RUN_QUICK=$quick RUN_PYTHON_CORE=${python_core:-} \
  node - "$dest/run.json" <<'EOF'
const { writeFileSync } = require("node:fs")
const { execSync } = require("node:child_process")
const sh = (c) => { try { return execSync(c, { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim() } catch { return null } }
const env = process.env
writeFileSync(process.argv[2], JSON.stringify({
  commit: env.RUN_COMMIT,
  started: env.RUN_STARTED,
  finished: new Date().toISOString().replace(/\.\d+Z$/, "Z"),
  machine: env.RUN_MACHINE,
  sources: env.RUN_SOURCES.split(","),
  rounds: Number(env.RUN_ROUNDS),
  quick: env.RUN_QUICK !== "",
  cpu: sh("lscpu") ?? sh("sysctl -n machdep.cpu.brand_string"),
  cpus: sh("nproc") ?? sh("sysctl -n hw.ncpu"),
  memory: sh("grep MemTotal /proc/meminfo") ?? sh("sysctl -n hw.memsize"),
  kernel: sh("uname -sr"),
  toolchains: {
    node: process.version,
    pnpm: sh("pnpm --version"),
    java: sh("java -version 2>&1 | head -1"),
    zig: sh("zig version"),
    rustc: sh("rustc --version"),
    go: sh("go version"),
    uv: sh("uv --version"),
    python: sh("uv run --no-project python --version"),
    python_core: env.RUN_PYTHON_CORE || null,
  },
}, null, 2) + "\n")
EOF
step "done: $dest"
