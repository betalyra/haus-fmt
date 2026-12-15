#!/usr/bin/env bash
# The speed benchmark of one machine: TypeScript, Rust, Go and Python, each
# against its language's JSON library, on a few sources. Meant for the image of
# bench/Dockerfile (bench/remote.sh runs it on a Hetzner server), but runs
# anywhere with the same toolchains:
#
#   bench/run.sh                                   # writes bench/results/<date>-<commit>/
#   BENCH_ROUNDS=2 bench/run.sh                    # every language twice: the spread between rounds is the noise
#   BENCH_QUICK=1 bench/run.sh                     # each harness's quick mode, to check the script (bench/.out/run-quick/)
#
# Environment: BENCH_SOURCES (default github-rest,kubernetes,geojson),
# BENCH_ROUNDS (default 1), BENCH_QUICK, BENCH_COMMIT (the commit the checkout
# is; git rev-parse HEAD when it is a git checkout), BENCH_MACHINE (what the
# machine is, e.g. "hetzner ccx23 fsn1").
set -euo pipefail
cd "$(dirname "$0")/.."

sources=${BENCH_SOURCES:-github-rest,kubernetes,geojson}
rounds=${BENCH_ROUNDS:-1}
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
step "build (Go types, Rust, Python environment)"
go -C bench/speed/go generate
cargo bench --manifest-path bench/speed/rust/Cargo.toml --no-run
uv sync --directory bench/speed/py --frozen

for round in $(seq 1 "$rounds"); do
  step "round $round of $rounds: typescript"
  bench speed --sources "$sources" ${ts_quick:+"$ts_quick"}
  step "round $round of $rounds: rust"
  cargo bench --manifest-path bench/speed/rust/Cargo.toml
  step "round $round of $rounds: go"
  go -C bench/speed/go run ./cmd/speed
  step "round $round of $rounds: python"
  uv run --directory bench/speed/py --frozen python -m haus_bench_speed
  bench report --sources "$sources"
  out=$dest/round-$round
  for name in $(echo "$sources" | tr , ' '); do
    mkdir -p "$out/$name"
    cp "$HAUS_BENCH_OUT/$name"/speed-*.json "$out/$name/"
  done
  cp "$HAUS_BENCH_OUT/results.md" "$out/results.md"
done

step "run.json"
RUN_COMMIT=$commit RUN_STARTED=$started RUN_MACHINE=$machine RUN_SOURCES=$sources RUN_ROUNDS=$rounds RUN_QUICK=$quick \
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
    rustc: sh("rustc --version"),
    go: sh("go version"),
    uv: sh("uv --version"),
    python: sh("uv run --no-project python --version"),
  },
}, null, 2) + "\n")
EOF
step "done: $dest"
