#!/usr/bin/env bash
# The speed benchmark of one machine: TypeScript, Rust, Go, Python, the JVM, Zig,
# Swift, OCaml and Roc, each against its language's JSON libraries (Roc has none for
# any JSON: haus alone), on a few sources. A language that can't be built or fails is
# left out, and its place in the report says why. Meant for the image of
# bench/Dockerfile (bench/remote.sh runs it on a Hetzner server), but runs
# anywhere with the same toolchains:
#
#   bench/run.sh                                   # writes bench/results/<date>-<commit>/
#   BENCH_ROUNDS=2 bench/run.sh                    # every language twice: the spread between rounds is the noise
#   BENCH_QUICK=1 bench/run.sh                     # each harness's quick mode, to check the script (bench/.out/run-quick/)
#
# Environment: BENCH_SOURCES (default github-rest,kubernetes,geojson),
# BENCH_LANGS (default typescript,rust,go,python,jvm,zig,swift,ocaml,roc,blood), BENCH_ROUNDS (default 1), BENCH_QUICK, BENCH_COMMIT (the commit the checkout
# is; git rev-parse HEAD when it is a git checkout), BENCH_MACHINE (what the
# machine is, e.g. "hetzner ccx23 fsn1").
set -euo pipefail
cd "$(dirname "$0")/.."

sources=${BENCH_SOURCES:-github-rest,kubernetes,geojson}
rounds=${BENCH_ROUNDS:-1}
langs=${BENCH_LANGS:-typescript,rust,go,python,jvm,zig,swift,ocaml,roc,blood}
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

# ── one function to build and one to measure each language ───
# Each runs in a subshell of its own: its cd stays there, and its first error ends it.
build_typescript() { :; }
measure_typescript() { bench speed --sources "$sources" ${ts_quick:+"$ts_quick"}; }

build_rust() { cargo bench --manifest-path bench/speed/rust/Cargo.toml --no-run; }
measure_rust() { cargo bench --manifest-path bench/speed/rust/Cargo.toml; }

build_go() { go -C bench/speed/go generate; }
measure_go() { go -C bench/speed/go run ./cmd/speed; }

build_python() {
  uv sync --directory bench/speed/py --frozen
  # The binding's native core (python/native, Rust via PyO3), where the checkout has one: built
  # into the benchmark's environment, so the run measures what users install from a wheel.
  if [ -d python/native ]; then
    cd python
    VIRTUAL_ENV="$OLDPWD/bench/speed/py/.venv" uvx --from 'maturin>=1.9,<2' maturin develop --release --uv
  fi
}
measure_python() { uv run --directory bench/speed/py --frozen --no-sync python -m haus_bench_speed; }

build_jvm() { jvm/gradlew -p bench/speed/jvm --quiet classes; }
measure_jvm() { jvm/gradlew -p bench/speed/jvm --quiet run; }

build_zig() { zig build --build-file bench/speed/zig/build.zig; }
measure_zig() { zig build --build-file bench/speed/zig/build.zig run; }

build_swift() { node bench/speed/swift/gen.ts && swift build -c release --package-path bench/speed/swift; }
measure_swift() { swift run -c release --skip-build --package-path bench/speed/swift haus-bench-speed; }

build_ocaml() { cd ocaml && dune build --profile release bench/speed.exe; }
measure_ocaml() { cd bench/speed && ../../ocaml/_build/default/bench/speed.exe; }

build_blood() { mkdir -p bench/speed/blood/build && (cd blood && blood build bench --release -o ../bench/speed/blood/build/speed); }
measure_blood() { HAUS_BENCH_MACHINE=$(sh bench/speed/machine.sh) bench/speed/blood/build/speed; }

# Roc loads no schema at run time: its decoders are generated from the corpus's (with Rust's haus-gen).
build_roc() {
  cd bench/speed/roc
  node gen.ts
  mkdir -p build
  roc build --output=build/speed main.roc
}
measure_roc() { cd bench/speed/roc && ./build/speed; }

# The languages still measured, and those that aren't: a JSON object of the reasons.
left=
failed='{}'
drop() {
  printf '\n!! %s is not measured: %s\n' "$1" "$2" >&2
  failed=$(node -p 'JSON.stringify({ ...JSON.parse(process.argv[1]), [process.argv[2]]: process.argv[3] })' "$failed" "$1" "$2")
}
# attempt LANG FUNCTION REASON: the language stays in `left` if the function succeeds;
# if not, the end of what it printed is kept beside the results, in failed-LANG.txt.
# (Not `if ( … )`: bash ignores `set -e` inside a condition.)
attempt() {
  local status log=bench/.out/attempt.log
  mkdir -p bench/.out "$dest"
  set +e
  ( set -e; "$2" ) 2>&1 | tee "$log"
  status=${PIPESTATUS[0]}
  set -e
  if [ "$status" -eq 0 ]; then left="$left $1"; else tail -n 200 "$log" > "$dest/failed-$1.txt"; drop "$1" "$3"; fi
}

for lang in $(echo "$langs" | tr , ' '); do
  step "build: $lang"
  if [ "$(type -t "build_$lang")" = function ]; then attempt "$lang" "build_$lang" "its build failed"; else drop "$lang" "bench/run.sh doesn't know it"; fi
done
case " $left " in *" python "*)
  python_core=$(uv run --directory bench/speed/py --frozen --no-sync python -c "import haus, haus._accel as a; print('native' if getattr(a, 'native', None) else 'pure')" 2>/dev/null || echo pure)
  echo "python binding: $python_core" ;;
esac

for round in $(seq 1 "$rounds"); do
  todo=$left
  left=
  for lang in $todo; do
    step "round $round of $rounds: $lang"
    attempt "$lang" "measure_$lang" "its benchmark failed in round $round"
  done
  for name in $(echo "$sources" | tr , ' '); do echo "$failed" > "$HAUS_BENCH_OUT/$name/speed-failed.json"; done
  bench report --sources "$sources"
  out=$dest/round-$round
  mkdir -p "$out"
  # Only this run's languages: the directory can hold files of earlier runs.
  if ! node bench/to-haus.ts round "$HAUS_BENCH_OUT" "$out/speed.haus" --sources "$sources" --langs "$(echo $left | tr ' ' ,)"; then
    echo "!! round $round is kept as JSON: node bench/to-haus.ts round $out $out/speed.haus" >&2
    for name in $(echo "$sources" | tr , ' '); do
      mkdir -p "$out/$name"
      for lang in $left; do cp "$HAUS_BENCH_OUT/$name/speed-$lang.json" "$out/$name/"; done
    done
  fi
  cp "$HAUS_BENCH_OUT/results.md" "$out/results.md"
done

step "run.haus"
RUN_COMMIT=$commit RUN_STARTED=$started RUN_MACHINE=$machine RUN_SOURCES=$sources RUN_ROUNDS=$rounds RUN_QUICK=$quick RUN_PYTHON_CORE=${python_core:-} RUN_FAILED=$failed \
  node - "$HAUS_BENCH_OUT/run.json" <<'EOF'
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
    swift: sh("swiftc --version 2>/dev/null")?.match(/version (\S+)/)?.[1] ?? null,
    ocaml: sh("ocamlopt -version"),
    yojson: sh("opam list --switch=haus --installed --short --columns=version yojson"),
    roc: sh("roc version")?.split(" ").at(-1) ?? null,
    blood: sh("blood --version")?.split(" ")[1] ?? null,
    rustc: sh("rustc --version"),
    go: sh("go version"),
    uv: sh("uv --version"),
    python: sh("uv run --no-project python --version"),
    python_core: env.RUN_PYTHON_CORE || null,
  },
  failed: JSON.parse(env.RUN_FAILED),
}, null, 2) + "\n")
EOF
node bench/to-haus.ts run "$HAUS_BENCH_OUT/run.json" "$dest/run.haus" || cp "$HAUS_BENCH_OUT/run.json" "$dest/"
step "done: $dest"
[ "$failed" = '{}' ] || echo "not measured: $failed"
