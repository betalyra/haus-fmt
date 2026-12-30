# haus vs JSON: benchmarks

A first, small benchmark of haus against JSON:

1. **Size, tokens and compression**: bytes, LLM tokens and compressed bytes of the same documents as JSON and as haus. These depend only on the text, which is the same in every binding (canonical form and layouts are fuzzed byte for byte against the Lean reference), so they are measured once, in TypeScript (`size/`).
2. **Speed**: parsing and writing with each binding against its language's JSON library, per language (`speed/<lang>/`): TypeScript against `JSON.parse` and `JSON.stringify`, and haus's typed parse and write against JSON with a validator or writer built from the same schema (Zod, Ajv, TypeBox, fast-json-stringify; `speed/ts/`), Rust against `serde_json` (`speed/rust/`), Go against `encoding/json` and goccy/go-json, into `any` and into Go types generated from the same schema (`speed/go/`), Python against `json` and orjson, and its typed parse and write against pydantic and msgspec models generated from the same schema (`speed/py/`), the JVM against Jackson (`speed/jvm/`), Zig against `std.json` (`speed/zig/`), Swift against Foundation's `JSONSerialization` (`speed/swift/`), OCaml against Yojson (`../ocaml/bench/`), and Roc alone, as it has no JSON library that reads any JSON (`speed/roc/`). Every language reads the same documents, which `convert` exports as plain files.

```
bench/
  sources.haus            the manifest (one, shared)
  package.json, main.*.ts the TypeScript program (one Effect CLI, entries per runtime) and its dependencies
  size/                   TypeScript: fetch, convert, tokens, compress, report (src/)
  speed/
    ts/                   TypeScript speed: tinybench (speed.ts, the `speed` command of the same CLI)
    rust/                 Rust speed: criterion (its own Cargo crate, outside the rust/ workspace)
    go/                   Go speed: testing.B (its own Go module, outside go/'s)
    py/                   Python speed: its own uv project, outside python/ (json, orjson, pydantic, msgspec)
    jvm/                  JVM speed: JMH (its own Gradle build, outside jvm/'s)
    zig/                  Zig speed: its own timer (its own Zig package, outside zig/'s; std.json)
    swift/                Swift speed: its own timer (its own Swift package, outside swift/; Foundation's JSONSerialization)
    roc/                  Roc speed: its own timer (its own app, outside roc/; gen.ts generates the decoders)
    machine.sh            the machine, as the results of the last three record it
  .data/                  downloads (git-ignored)
  .out/<source>/          results (git-ignored); corpus/ is the exported corpus every language's speed benchmark reads
  results/                the results that are kept (committed), as haus files
  results.schema.haus     their schema; results.ts reads and writes them, to-haus.ts makes them of the programs' JSON
```

The data is real, from seven sources in five categories, each measured and reported on its own (never averaged together, not even within a category):

| Category | Source | Documents | Schema |
|---|---|---|---|
| API responses | **`github-rest`** | every example response in GitHub's REST API description ([github/rest-api-description](https://github.com/github/rest-api-description), MIT) | generated from GitHub's OpenAPI 3.1 description |
| API responses | **`stripe`** | the example objects of Stripe's fixtures file ([stripe/openapi](https://github.com/stripe/openapi), MIT) | generated from Stripe's OpenAPI 3.0 description |
| Configuration | **`vega-lite`** | every example specification of [Vega-Lite](https://github.com/vega/vega-lite) (BSD-3-Clause) | generated from Vega-Lite's JSON Schema (draft-07) |
| Configuration | **`kubernetes`** | every YAML manifest of [kubernetes/examples](https://github.com/kubernetes/examples) (Apache-2.0), one document per YAML document | generated from the OpenAPI v3 description of Kubernetes v1.37.2 (Apache-2.0) |
| Events and logs | **`gh-archive`** | ~2,000 public GitHub events of one hour of [GH Archive](https://www.gharchive.org), stratified by event type; also measured as one stream (JSON Lines against a haus stream) | the event schemas of GitHub's OpenAPI description |
| Geo (number-heavy) | **`geojson`** | the 177 country features of Natural Earth's 1:110m admin-0 countries ([nvkelso/natural-earth-vector](https://github.com/nvkelso/natural-earth-vector), public domain) | the GeoJSON Feature JSON Schema ([geojson/schema](https://github.com/geojson/schema), MIT) |

The plan behind it is in the maintainers' benchmark notes (§4.1, §4.2, §6, §11).

## Running it

From a fresh checkout, with Node 26 (TypeScript run by Node's type stripping) and pnpm, the versions CI uses:

```sh
cd typescript
pnpm install                          # the bench package is part of the workspace
pnpm --filter haus-bench all          # every TypeScript step below, in order (about 25 minutes, most of it tokens)
pnpm --filter haus-bench speed-rust   # the Rust speed benchmark (cargo bench, about 7 minutes), after convert
pnpm --filter haus-bench speed-go     # the Go speed benchmark (go generate, then go run ./cmd/speed: about 10 minutes), after convert
pnpm --filter haus-bench speed-py     # the Python speed benchmark (uv run, about 15 minutes), after convert
pnpm --filter haus-bench speed-jvm    # the JVM speed benchmark (JMH through jvm/'s Gradle wrapper, about 20 minutes), after convert
pnpm --filter haus-bench report       # the report again, with Rust's, Go's, Python's and the JVM's speed beside TypeScript's
```

Or step by step:

| Step | Command (from `typescript/`) | Takes (M1 Max) | Writes |
|---|---|---|---|
| build the bindings | `pnpm --filter haus-bench prepare-haus` | ~10 s | `typescript/packages/{haus,effect}/dist/` |
| download | `pnpm --filter haus-bench fetch` | ~1 min (~140 MB, once) | `bench/.data/` |
| convert | `pnpm --filter haus-bench convert` | ~15 s | `bench/.out/<source>/corpus.json`, `<source>.schema.haus`, `<source>-strings.schema.haus`, `<source>.haus`; the exported corpus `bench/.out/<source>/corpus/` ([below](#the-exported-corpus)), with the schema as a JSON Schema too |
| tokens | `pnpm --filter haus-bench tokens` | ~15 min (4 tokenizers × the sources; gh-archive is most of it) | `bench/.out/<source>/tokens.json` |
| compress | `pnpm --filter haus-bench compress` | ~3 min (brotli 11 is most of it) | `bench/.out/<source>/compression.json` |
| speed (TypeScript) | `pnpm --filter haus-bench speed` | ~8 min (21 tasks × 2.5 s × 7 sources, and building the JSON validators and writers and the checks before timing: fast-json-stringify takes ~25 s for Stripe's 173 types; `--quick` alone takes ~3 min) | `bench/.out/<source>/speed-typescript.json` |
| speed (Rust) | `pnpm --filter haus-bench speed-rust`, or `cargo bench` in `bench/speed/rust/` | ~7 min (11 tasks × ~4.5 s × 7 sources, and the first build) | `bench/.out/<source>/speed-rust.json` |
| speed (Go) | `pnpm --filter haus-bench speed-go`, or `go generate` then `go run ./cmd/speed` in `bench/speed/go/` | ~10 min (20 tasks × ~4 s × 7 sources; generating the Go types a few seconds) | `bench/speed/go/jsontypes/gen/`, `jsontypes_gen.go` (the Go types, git-ignored); `bench/.out/<source>/speed-go.json` |
| speed (Python) | `pnpm --filter haus-bench speed-py`, or `uv run python -m haus_bench_speed` in `bench/speed/py/` | ~15 min (19 tasks × ~3.5 s × 7 sources, and building and checking the models) | `bench/.out/<source>/speed-python.json` |
| speed (JVM) | `pnpm --filter haus-bench speed-jvm`, or `../../../jvm/gradlew run` in `bench/speed/jvm/` | ~20 min (14 tasks × 7 sources, a fork of ~12 s each: start, reading the corpus, 2 s of warm-up, 3 s measured, a collection between iterations; `HAUS_BENCH_ROUNDS=3` ~1 hour); `HAUS_BENCH_QUICK=1` ~10 min | `bench/.out/<source>/speed-jvm.json` |
| speed (Zig) | `pnpm --filter haus-bench speed-zig`, or `zig build run` in `bench/speed/zig/` | ~5 min (12 tasks × 4 s × 6 sources, and the first build; gh-archive not measured) | `bench/.out/<source>/speed-zig.json` |
| speed (Swift) | `pnpm --filter haus-bench speed-swift`, or `node gen.ts` then `swift run -c release` in `bench/speed/swift/` | ~7 min (16 tasks × 4 s × 6 sources), and ~3 min for the build with the Swift types; gh-archive not measured | `bench/speed/swift/Sources/haus-bench-speed/gen/` (the Swift types, git-ignored); `bench/.out/<source>/speed-swift.json` |
| speed (OCaml) | `pnpm --filter haus-bench speed-ocaml`, or as [below](#running-it) (the program is `ocaml/bench/`) | ~5 min (12 tasks × 4 s × 6 sources, and the first build); gh-archive not measured | `bench/.out/<source>/speed-ocaml.json` |
| speed (Roc) | `pnpm --filter haus-bench speed-roc`, or as [below](#running-it) in `bench/speed/roc/` | ~3 min (at most 8 tasks × 4 s × 6 sources), and ~2 min for the build with the decoders of `kubernetes` and `geojson`; gh-archive not measured | `bench/speed/roc/gen/` (the decoders, git-ignored); `bench/.out/<source>/speed-roc.json` |
| report | `pnpm --filter haus-bench report` | < 1 s | prints the tables (every language's speed results that are there); `bench/.out/results.md`, `bench/.out/results.haus` (one section, one record per source) |

`convert` and `speed` build `@haus-fmt/haus` and `@haus-fmt/effect` first: they measure the built `dist/`, which git ignores, so after switching branches an old build would otherwise be measured. When running `main.node.ts` directly (Bun, Deno), run `prepare-haus` first.

`pnpm --filter haus-bench smoke` runs the whole pipeline on a sample (40 documents per source, one tokenizer, a 50 ms time budget per speed task) in a few seconds: it checks that every step works, and its numbers are not for publishing.

Options (`pnpm --filter haus-bench convert --limit 40`; `--help` on any command lists them):

- `--sources vega-lite` (convert, tokens, speed, report, all, smoke): only these sources (names from `sources.haus`, comma-separated).
- `convert --limit N`: a fixed sample of N documents per source (every k-th), instead of all.
- `tokens --tokenizers o200k,gemma4`: only these tokenizers (names from `sources.haus`).
- `speed --quick`: a 50 ms budget per task, to check the harness.
- `--data-dir DIR`, `--out-dir DIR` (or `HAUS_BENCH_DATA`, `HAUS_BENCH_OUT`): where downloads and results go (default `bench/.data/`, `bench/.out/`); `fetch --data-dir $TMPDIR/scratch` downloads everything from scratch.

Nothing large is committed: `bench/.data/` (downloads) and `bench/.out/` (results) are git-ignored. `fetch` downloads what `sources.haus` pins and checks every file's SHA-256; files already there with the right hash are kept.

`all` and `smoke` run the TypeScript steps only. The Rust benchmark needs only `convert`'s export (and Rust 1.99, the version `rust/` uses):

```sh
cd bench/speed/rust
cargo bench                                       # every source in sources.haus; criterion, release build
HAUS_BENCH_SOURCES=vega-lite,geojson cargo bench  # only these sources
HAUS_BENCH_QUICK=1 cargo bench                    # 10 samples in 0.3 s per task: checks the harness, not for publishing
HAUS_BENCH_OUT=/elsewhere cargo bench             # the results directory convert wrote to (default bench/.out)
cargo bench -- --test                             # runs every task once (no results written)
```

Options go in the environment, since criterion owns the command line (its own flags, such as `--save-baseline` or a name filter, still work; a source whose tasks a filter leaves out gets no results file). Then `pnpm --filter haus-bench report` shows both languages.

The Go benchmark, the same way (Go 1.26 or later, the version `go/` asks for):

```sh
cd bench/speed/go
go generate                                          # the Go types of the typed JSON baselines, from convert's JSON Schemas (again after each convert)
go run ./cmd/speed                                   # every source in sources.haus; writes speed-go.json
HAUS_BENCH_SOURCES=vega-lite,geojson go run ./cmd/speed
HAUS_BENCH_QUICK=1 go run ./cmd/speed                # 5 samples of 30 ms per task: checks the harness, not for publishing
go test -bench . -benchmem -count 10 > new.txt       # the same tasks as go test benchmarks (BenchmarkSpeed/<source>/<task>), for benchstat
```

`cmd/speed` prints every sample in `go test -bench`'s format too, so its output also feeds [benchstat](https://pkg.go.dev/golang.org/x/perf/cmd/benchstat) (`go install golang.org/x/perf/cmd/benchstat@latest`; a tool for comparing two runs, not a dependency of anything here).

The Python benchmark, the same way ([uv](https://docs.astral.sh/uv/) and CPython 3.14; the haus binding is `python/`, installed editable):

```sh
cd bench/speed/py
uv run python -m haus_bench_speed                                  # every source in sources.haus; writes speed-python.json
HAUS_BENCH_SOURCES=vega-lite,geojson uv run python -m haus_bench_speed
HAUS_BENCH_QUICK=1 uv run python -m haus_bench_speed               # 3 samples in 0.3 s per task: checks the harness, not for publishing
HAUS_BENCH_TASKS=parse-doc-haus,typed-doc-haus uv run python -m haus_bench_speed   # only these tasks; no results written
```

The JVM benchmark, the same way (a JDK 17 or later; JDK 25 is what it was run with), through `jvm/`'s Gradle wrapper:

```sh
cd bench/speed/jvm
../../../jvm/gradlew run                                       # every source in sources.haus; writes speed-jvm.json
HAUS_BENCH_SOURCES=vega-lite,geojson ../../../jvm/gradlew run
HAUS_BENCH_QUICK=1 ../../../jvm/gradlew run                    # 3 iterations of 100 ms per task: checks the harness, not for publishing
HAUS_BENCH_TASKS=parse-doc-json,parse-doc-haus HAUS_BENCH_PROFILERS=stack ../../../jvm/gradlew run   # a profile of some tasks (no results written)
```

`HAUS_BENCH_ROUNDS` sets the number of rounds (default 1; 3 rounds take three times as long and give each haus task's ratio to its baseline in three forks). `HAUS_BENCH_TASKS`, `HAUS_BENCH_PROFILERS` (JMH's profilers with their options as on its command line: `stack:lines=4`, `gc`, …) and `HAUS_BENCH_JVM_ARGS` (more options for the forks, such as `-XX:StartFlightRecording=settings=profile,filename=fork-%p.jfr` for a Flight Recorder profile per fork, read with `jfr view hot-methods`) are for looking closer; a run with any of them writes no results file.

The Zig benchmark, the same way (Zig 0.17.1, the version `zig/` asks for; `pnpm --filter haus-bench speed-zig` runs the first line):

```sh
cd bench/speed/zig
zig build run                                                   # every source but gh-archive; writes speed-zig.json (ReleaseFast)
HAUS_BENCH_SOURCES=vega-lite,geojson zig build run
HAUS_BENCH_QUICK=1 zig build run                                # 10 samples in 0.3 s per task: checks the harness, not for publishing
HAUS_BENCH_TASKS=parse-doc-json,parse-doc-haus zig build run    # only these tasks; no results written
HAUS_BENCH_TIME_MS=1000 HAUS_BENCH_WARMUP_MS=300 HAUS_BENCH_TAG=after ./zig-out/bin/haus-bench-speed   # shorter settings; results as speed-zig.after.json (for comparing two builds; the report reads speed-zig.json only)
```

Swift, OCaml, Roc and Blood, with the same `HAUS_BENCH_*` settings as Zig (`OUT`, `SOURCES`, `QUICK`, `TASKS`, `TIME_MS`, `WARMUP_MS`, `TAG`). Roc's program is run in its own directory, OCaml's in `bench/speed/`:

```sh
cd bench/speed/swift      # Swift 6.4, and Node for gen.ts
node gen.ts               # the Swift types of the sources with an exported corpus (again after each convert)
swift run -c release      # writes speed-swift.json

cd ocaml                  # OCaml 5.4: opam install dune digestif yojson
dune build --profile release bench/speed.exe
cd ../bench/speed && ../../ocaml/_build/default/bench/speed.exe    # (dune's default profile doesn't inline across modules)

cd bench/speed/roc        # Roc 0.1.0, and Rust for haus-gen
node gen.ts               # the decoders of the sources with an exported corpus (again after each convert)
mkdir -p build && roc build --output=build/speed main.roc && ./build/speed

mkdir -p bench/speed/blood/build     # Blood 0.0.23, from the repository root; the program is blood/bench
(cd blood && blood build bench --release -o ../bench/speed/blood/build/speed)
HAUS_BENCH_MACHINE=$(sh bench/speed/machine.sh) HAUS_BENCH_OUT=$PWD/bench/.out bench/speed/blood/build/speed
```

Blood's program has no `TASKS`, `TIME_MS` or `WARMUP_MS`. It is compared with Blood's `std.json`, read into its `Value`.

### On a server

`bench/remote.sh` rents a server, builds `bench/Dockerfile` there and runs `bench/run.sh` (the speed of every language) and, with `--worst`, `bench/worst.sh` (the dearest inputs). `--langs` picks languages: `typescript,rust,go,python,jvm,zig,swift,ocaml,roc,blood`, which is also the default. A language that can't be built or whose benchmark fails doesn't stop the others: the report says "Not measured" with the reason, and `run.json` has it in `failed`. To add a language, give `run.sh` a `build_<lang>` and a `measure_<lang>`, `worst.sh` a case, and the report its name (`LANGS` in `size/src/results.ts`, `LANG_NAMES` in `size/src/steps/report.ts`, `LANGS` in `summary.ts`).

```sh
op run --env-file=bench/remote.env -- bench/remote.sh --quick --worst --langs swift,ocaml,roc   # only checks that these three work
```

#### Swift, OCaml and Roc in the image

Swift, Roc and Blood are archives that are only unpacked if they have the SHA-256 given in `bench/Dockerfile` (`SWIFT_SHA256_AMD64`, `ROC_SHA256_AMD64`, `BLOOD_SHA256_AMD64`, and `_ARM64` for an ARM server). Without one the language is left out of the image, and `remote.sh` stops before it rents a server for it. To fill them in, or for a new version:

```sh
# Swift publishes no SHA-256, but signs its archives: check the signature, then take the sum.
base=https://download.swift.org/swift-6.4.2-release/debian12/swift-6.4.2-RELEASE/swift-6.4.2-RELEASE-debian12.tar.gz   # arm64: debian12-aarch64, twice
curl -fLO "$base" && curl -fLO "$base.sig"
curl -fsSL https://swift.org/keys/all-keys.asc | gpg --import
gpg --verify swift-6.4.2-RELEASE-debian12.tar.gz.sig && shasum -a 256 swift-6.4.2-RELEASE-debian12.tar.gz

# Roc: GitHub shows the SHA-256 of each file of a release.
gh api repos/roc-lang/roc/releases/tags/0.1.0 --jq '.assets[] | .name + " " + .digest'
```

OCaml comes through Debian's `opam`, which checks each package against the checksum in opam's repository; the versions (`OCAML_VERSION`, `DUNE_VERSION`, `DIGESTIF_VERSION`, `YOJSON_VERSION`) are pinned in the Dockerfile.

### Node, Bun and Deno

One program, one thin entry per runtime; everything else is runtime-neutral (`size/src/`, `speed/ts/`). The pnpm scripts use Node. From `bench/`, after `pnpm install` and `prepare-haus`:

| Runtime | Command | Platform layer |
|---|---|---|
| Node 26 | `node --use-env-proxy --expose-gc main.node.ts <command>` | `@effect/platform-node` (`NodeServices`, `NodeRuntime`) |
| Bun 1.4 | `bun main.bun.ts <command>` | `@effect/platform-bun` (`BunServices`, `BunRuntime`); garbage collection with `Bun.gc` |
| Deno 2.9 | `deno run -A --v8-flags=--expose-gc main.node.ts <command>` | the Node layer, through Deno's Node compatibility (no Deno-specific entry is needed) |

`<command>` is `fetch`, `convert`, `tokens`, `compress`, `speed`, `report`, `all` or `smoke` (`all` and `smoke` run `compress` after `tokens`). Downloads use Effect's fetch-based `HttpClient` on every runtime; `--use-env-proxy` makes Node's fetch use `HTTPS_PROXY` (Bun's and Deno's always do). `--expose-gc` lets the speed step collect garbage before each task (Bun always can). All three give the same conversions and token counts (checked on the smoke sample); compressed sizes differ a little, since each runtime has its own zlib, brotli and zstd builds (gzip by up to 2%, the others by less than 0.5%), so `compression.json` records the runtime; speed differs by engine (V8 for Node and Deno, JavaScriptCore for Bun), and the runtime is recorded in the results.

### The result files

`bench/results/` keeps results as haus files, checked against `results.schema.haus`, which describes every field:

| File | Type | What it holds |
|---|---|---|
| `<date>-<commit>/run.haus` | `Run` | a speed run: the commit, the machine, `lscpu`, the toolchain versions, the languages that couldn't be measured |
| `<date>-<commit>/round-N/speed.haus` | `Round` | one round: by source, the documents and each language's rows |
| `<date>-<commit>/round-N/results.md` | | the round's tables |
| `size-<date>-<commit>/size.haus` | `Sizes` | by source: bytes and compressed bytes of each form, and each document's tokens |
| `worst-<date>-<commit>/worst.haus` | `Worst` | by kind of input: time, memory and steps of each language |

The programs write JSON into `bench/.out/`: they measure JSON libraries, and each language writes its own file. At the end of `run.sh`, `size.sh` and `worst.sh`, `to-haus.ts` turns that JSON into these files; if a round's JSON doesn't fit the schema, `run.sh` keeps it and says how to convert it later. Programs read the files through `results.ts` (`summary.ts`, the website's Performance and Size pages). After a change of the schema:

```sh
node bench/to-haus.ts types                                                       # results.types.ts, the schema's types in TypeScript
haus check --schema bench/results.schema.haus#Round bench/results/<run>/round-1/speed.haus
```

`results.ts` and `to-haus.ts` import the built `@haus-fmt/haus` (`pnpm --filter haus-bench prepare-haus`).

### On a quiet machine

Numbers from a laptop vary with what else runs on it. The published speed numbers come from a Hetzner Cloud server with dedicated vCPUs, one run of TypeScript, Rust, Go and Python on the same machine, with the same toolchains every time:

| File | What it does |
|---|---|
| `Dockerfile` | the toolchains, pinned (Node, pnpm, Rust, Go, uv and CPython); no source is copied in |
| `run.sh` | in a checkout: install, fetch, convert, build, then each language's speed benchmark and the report, per round; writes `bench/results/<date>-<commit>/` ([the files](#the-result-files)) |
| `size.sh` | in a checkout, on any machine: bytes, compressed bytes and tokens; writes `bench/results/size-<date>-<commit>/` |
| `remote.sh` | on your machine: creates the server (`hcloud`, `cloud-init.yaml` installs Docker), ships the commit (`git archive`), builds the image, runs `run.sh` in it, copies `bench/results/` back and deletes the server, also on failure or Ctrl-C |
| `worst.sh` | in a checkout: the dearest inputs that the limits allow (`fuzz/src/plain/worst.ts`): the time for a step of the spec's cost model and the memory for a character, for each language of the image; writes `bench/results/worst-<date>-<commit>/` |
| `remote.env` | not committed (git-ignored): your own, one line with the 1Password reference of the Hetzner API token (Read & Write, made in the project's Security → API tokens), `HCLOUD_TOKEN="op://<vault>/<item>/<field>"`, for `op run` |

```sh
op run --env-file=bench/remote.env -- bench/remote.sh             # one round, about 40 minutes
op run --env-file=bench/remote.env -- bench/remote.sh --rounds 2  # twice: the difference between rounds is the noise
op run --env-file=bench/remote.env -- bench/remote.sh --before COMMIT --worst   # COMMIT, then HEAD, then the dearest inputs, on one server
BENCH_QUICK=1 bench/run.sh                                        # locally, each harness's quick mode: checks the script (bench/.out/run-quick/)
docker build -t haus-bench - < bench/Dockerfile                   # the image alone
```

`run.sh` measures three sources by default (`github-rest`, `kubernetes`, `geojson`; `BENCH_SOURCES` or `--sources` for others) and keeps its results apart from the other steps' (`bench/.out/run/`). `remote.sh` measures the commit HEAD points to, not uncommitted changes. Its servers and SSH keys carry the label `bench=haus`, and it deletes any it finds before it starts, so a run that was killed leaves nothing behind for longer than until the next one; `--keep` leaves the server running to look at it. Options: `--type` (default `ccx23`, 4 dedicated vCPUs), `--location` (`fsn1`), `--image`, `--rounds`, `--sources`, `--quick` (each harness's quick mode on the server, about 15 minutes: checks the whole pipeline before a real run; results in `bench/.out/remote-quick/`). The SSH key it uses is made once, in `bench/.remote/` (git-ignored).

## Code

The steps are [Effect](https://effect.website) programs (Effect 4): services and layers for what they need, tagged errors for what can fail, Effect Schemas for the manifest and the results files. The conversion, the statistics and the tables are pure functions; Effect is at the edges (files, git, HTTP, the command line, errors).

| File | |
|---|---|
| `sources.haus` | the manifest: the corpus sources (repository, commit, license, category, the pinned files: a single file, or a whole directory or tree by the SHA-256 of its listing; a second repository for a schema kept apart, a file downloaded over HTTPS, a file of an npm package; and the converter rules a source turns on) and the tokenizers (Hub repository, revision, files and SHA-256s). Adding a tokenizer is one entry. Read with the haus Effect binding (`@haus-fmt/effect`) into an Effect Schema; the Rust benchmark reads its source names with `haus::parse`. |
| `results.schema.haus`, `results.ts`, `results.types.ts`, `to-haus.ts` | the committed results: their schema, its readers and writers, its types in TypeScript (generated), and the step from the programs' JSON |
| `summary.ts` | the tables of `docs/benchmarks.md`, from a run's haus files |
| `main.node.ts`, `main.bun.ts` | the entries: the CLI with the runtime's platform layer |
| `size/src/cli.ts` | the commands and their flags (`effect/cli`) |
| `size/src/steps/fetch.ts` | downloads into `bench/.data/` and checks hashes: git (child process) for the corpora, `HttpClient` for GH Archive and the tokenizers (a few at a time), and the hash of the npm package file GeoJSON's schema comes from |
| `size/src/steps/convert.ts` | every document → haus (three forms), with the round trip checked |
| `size/src/export.ts` | the exported corpus (`<source>/corpus/`): written by convert, read by the TypeScript speed step (the Rust benchmark has its own reader, `speed/rust/src/corpus.rs`) |
| `size/src/jsonschema.ts` | the converter's types → a JSON Schema (draft-07) of the documents' JSON, through convert's JSON mapping: what the JSON baselines of the typed tasks are built from |
| `size/src/steps/tokens.ts` | token counts with tokenizers.js, per document and of all documents as one stream |
| `size/src/steps/compress.ts`, `size/src/compress.ts` | compressed sizes: gzip, brotli, zstd (node:zlib), per document and as one stream |
| `size/src/steps/report.ts` | the tables, as markdown and as `results.haus`, with every language's speed results |
| `size/src/openapi.ts` | OpenAPI 3.0/3.1 / JSON Schema → haus schema types, and the JSON ↔ haus mapping for those types |
| `size/src/corpus.ts` | the documents of each source (YAML 1.1 → JSON for Kubernetes, with `yaml` 2.9.1) |
| `size/src/manifest.ts`, `size/src/results.ts` | the manifest and results files, as Effect Schemas (the speed results' shape is shared by every language); the `Manifest` and `Results` services |
| `size/src/paths.ts`, `size/src/host.ts`, `size/src/sources.ts`, `size/src/listing.ts`, `size/src/stats.ts`, `size/src/errors.ts` | directories (`BenchPaths`), the machine and its garbage collector (`Host`), source selection, directory listings, statistics and tables, errors |
| `speed/ts/speed.ts` | TypeScript speed, tinybench: haus parse/decode/stringify against `JSON.parse`/`JSON.stringify`, and the typed tasks against JSON with validation (the CLI's `speed` command) |
| `speed/ts/validators.ts`, `speed/ts/mutate.ts` | the JSON baselines of the typed tasks, built from the source's JSON Schema: Zod (a translation), Ajv, TypeBox, fast-json-stringify; the mutated documents they must reject |
| `speed/go/` | Go speed, testing.B: `tasks.go` (the tasks and checks), `typed.go` (the typed JSON baselines and their round trip), `mutate.go` (the mutated documents), `corpus.go` (reads the export and the manifest), `results.go` (the samples → `speed-go.json`), `machine*.go`, `speed_test.go` (`BenchmarkSpeed`), `cmd/speed` (the runner), `cmd/jsontypes` (the Go types from the JSON Schema, `go generate`), `jsontypes/` (their registry; reads the JSON Schema) |
| `speed/py/` | Python speed (`src/haus_bench_speed/`): `tasks.py` (the tasks and checks), `models.py` (the JSON Schema → pydantic models and msgspec Structs, as generated Python source), `mutate.py` (the mutated documents they must reject, as TypeScript's `mutate.ts`), `corpus.py` (reads the export and the manifest), `harness.py` (the timing, and the rows of `speed-python.json`), `machine.py`, `__main__.py` (the runner) |
| `speed/jvm/` | JVM speed, JMH: `Inputs.java` (the tasks and checks), `Corpus.java` (reads the export and the manifest), `SpeedBenchmark.java` (the JMH benchmark: one task of one source per fork), `Speed.java` (the runner: rounds of JMH runs → `speed-jvm.json`), `Results.java`, `Machine.java`, `Settings.java` |
| `speed/rust/` | Rust speed, criterion: `benches/speed.rs` (the tasks and checks), `src/corpus.rs` (reads the export and the manifest), `src/results.rs` (criterion's samples → `speed-rust.json`), `src/machine.rs` |

Services: `BenchPaths` (from `--data-dir`/`--out-dir`), `Manifest` (reads `sources.haus`), `Results` (reads and writes the results files, checked with their schemas), `Host` (provided by each entry); from the platform: `FileSystem`, `Path`, `Crypto` (SHA-256), `ChildProcessSpawner` (git), `HttpClient`. tinybench stays the timing engine: the timed functions are the plain library calls, built before the run, with no Effect inside them.

`pnpm --filter haus-bench typecheck` and `pnpm --filter haus-bench lint` (the Effect language service, `@effect/tsgo`) check the code.

## The corpora

### `github-rest`: GitHub's REST API examples

`descriptions-next/api.github.com/api.github.com.2026-03-10.json` (the OpenAPI 3.1 description, API version 2026-03-10) at commit `c9c95fe34ced05fe076001f5c55704742bc8e7f8` (2026-11-17).

Every example of a response with a JSON media type is one document: the examples under `content.<type>.examples`, inline or referenced from `components.examples`. Of 714 examples, 45 are not an object or array (empty or non-JSON bodies) and 50 repeat another example's JSON, which leaves **619 documents, 1.25 MB of minified JSON**.

### `vega-lite`: Vega-Lite's example specifications

`examples/specs/*.vl.json` (633 files, not the subdirectories) and `build/vega-lite-schema.json` at commit `e415f441845e198629f2049b46849ddcfdbf6596` (v6.5.0, 2026-10-08). Each file is one document, of the schema's root type (`TopLevelSpec`); 5 repeat another file's JSON, which leaves **628 documents, 0.40 MB of minified JSON**. The 633 files are pinned together by one SHA-256, of the listing `<name>\t<SHA-256 of the file>\n` sorted by name (written beside them as `specs.listing`).

### `kubernetes`: Kubernetes example manifests

Every `.yaml` and `.yml` file of [kubernetes/examples](https://github.com/kubernetes/examples) at commit `22934a040acbb0c0aa103023ccbd871507bf17f6` (2026-10-27), in every directory, `_archived/` included: 250 files, pinned together by the SHA-256 of their listing (paths below the repository's root). The schema is Kubernetes' own OpenAPI v3 description, `api/openapi-spec/v3/*_openapi.json` (65 files, one per API group and version) of [kubernetes/kubernetes](https://github.com/kubernetes/kubernetes) at tag **v1.37.2** (`c50e5395f1ae2d4a2c05f28fdcc38c0916cc1a32`, 2026-10-27), also pinned by a listing; the files are merged into one description (862 schemas; a schema in several files is the same in each but for its `x-kubernetes-group-version-kind` list).

YAML is read with [`yaml`](https://eemeli.org/yaml/) 2.9.1 (2026-09-11) as **YAML 1.1**, the way Kubernetes reads manifests (sigs.k8s.io/yaml, go-yaml): `0644` is octal (420), `yes` is a boolean. Each YAML document of a file is one JSON document (numbers as JavaScript writes them). Of 279 YAML documents, **240 documents, 0.09 MB of minified JSON**, are left; out:

| Left out | Documents |
|---|---:|
| an API version Kubernetes v1.37 doesn't serve any more (`extensions/v1beta1` DaemonSet, `policy/v1beta1` PodSecurityPolicy and PodDisruptionBudget, `storage.k8s.io/v1beta1` StorageClass, `admissionregistration.k8s.io/v1alpha1` InitializerConfiguration) | 12 |
| the same JSON as another document | 11 |
| a template, not YAML data (a map key `{{ x }}`) | 5 |
| a YAML error (a key twice in a map) | 5 |
| a custom resource without a schema (`monitoring.coreos.com/v1` ServiceMonitor ×3, PrometheusRule) | 4 |
| not a Kubernetes object (no `apiVersion` and `kind`: Cassandra's own config files) | 2 |

### `stripe`: Stripe's fixtures

`openapi/fixtures3.json` and `openapi/spec3.json` (the OpenAPI 3.0.0 description, 1,538 schemas) of [stripe/openapi](https://github.com/stripe/openapi) at tag v2590 (`af2d19d63ea42049abecf784482898c654ab42d5`, 2026-10-23). The fixtures file holds one example object per resource, `{ resources: { <component name>: object } }`; each is one document, of the component of its name (`customer` → `#/components/schemas/customer`). Of 181 fixtures, 6 have no component of that name (`reserve.hold`, `billing.alert_triggered`, …) and 2 repeat another's JSON: **173 documents, 0.12 MB of minified JSON**.

### `gh-archive`: GitHub events

One hour of [GH Archive](https://www.gharchive.org): `https://data.gharchive.org/2026-11-02-15.json.gz` (Monday 2 November 2026, 15:00–16:00 UTC; 4,994,332 bytes, pinned by SHA-256), 4,630 public events of 12 types (none of them `PushEvent` in this hour). GH Archive states no license for its files; the events are GitHub's public data, under GitHub's terms. The sample is **stratified by event type** with a seeded generator (mulberry32, seed 20261102): each type's share of 2,000, at least 20 (or all) of each, which gives **2,027 events, 9.8 MB of minified JSON** (PullRequestEvent 790, IssueCommentEvent 359, IssuesEvent 313, WatchEvent 135, ReleaseEvent 119, PullRequestReviewEvent 113, ForkEvent 22, MemberEvent 18, GollumEvent 12, CommitCommentEvent 11, DiscussionEvent 5, PublicEvent 4).

The schema is GitHub's `event` schema from the same description as `github-rest` (fetched again, into the source's own directory): the root is a closed variant by `type` (the tag is the event type, `IssuesEvent { … }`, and in JSON the member `type`), each case the event's fields with `payload` the description's component of that type (`IssuesEvent` → `issues-event`; the description has one for all 12 types). The documents are measured one by one and **as one stream**: JSON Lines against a haus stream (`type GhEvents = Stream GhEvent`, spec §6).

### `geojson`: Natural Earth countries

`geojson/ne_110m_admin_0_countries.geojson` of [nvkelso/natural-earth-vector](https://github.com/nvkelso/natural-earth-vector) at commit `ca96624a56bd078437bca8184e78163e5039ad19` (2022-06-02; Natural Earth is public domain): one document per feature, **177 documents, 0.84 MB of minified JSON**, almost all of it coordinates. The schema is the GeoJSON Feature JSON Schema of [geojson/schema](https://github.com/geojson/schema) (MIT) at tag 1.0.5. That repository holds only the JavaScript modules the JSON Schemas are built from (which this benchmark doesn't run), so the built `Feature.json` comes from the npm package `geojson-schema` 1.0.5, the same release: a dependency of `bench/` pinned exactly, its file also pinned by SHA-256 in `sources.haus`.

All repositories are fetched with git from github.com: a shallow, blob-less fetch of the pinned commit, then the files' blobs (for a directory, all of them in one request). The usual archive and raw URLs (`codeload.github.com`, `raw.githubusercontent.com`) were not reachable from the sandbox this benchmark was built in; git over github.com gives the same bytes, checked by the SHA-256s in the manifest. GH Archive's file comes over HTTPS from `data.gharchive.org`.

## From JSON to haus

Each document is measured in three haus forms, next to JSON minified (`JSON.stringify(v)`) and pretty (`JSON.stringify(v, null, 2)`), with numbers exactly as written in the source:

- **idiomatic** (the main form, "typed"): read with a schema generated from the source's own schema (an OpenAPI description, a JSON Schema), enums as tags;
- **enums as strings**: the same schema with every enum a `String`, so enums map exactly as spec §16.3 says;
- **plain**: the JSON import of spec §16.1, without a schema (keys unquoted where they can be, `null` → `None`, `true` → `True`).

Each is written minimised (spec §11, `{a:1,b:[1,2]}`, the counterpart of minified JSON), compact (`{ a: 1, b: [1, 2] }`) and pretty (2 spaces, the counterpart of pretty JSON).

### The schema: OpenAPI → haus (`size/src/openapi.ts`)

The generated schema is `bench/.out/github-rest/github-rest.schema.haus` (enums as tags) and `github-rest-strings.schema.haus` (enums as strings). Rules, with how often each applied on the GitHub corpus (types reachable from the 619 documents' response types, each type once):

| OpenAPI / JSON Schema | haus | Count |
|---|---|---:|
| `components/schemas/<name>` | `type <PascalName> = …` (`pull-request-simple` → `PullRequestSimple`); a response's inline schema is named after its operation and status (`ReposGetContent200`) | |
| `$ref` | a reference to that name | |
| `properties` | a record; `field` if `required`, else `field?` | 1100 |
| members the description doesn't list | **kept**: records are open (haus's default), an unlisted member is the imported JSON (§16.1) and decoding ignores it. Closed records would reject 388 members in the examples. | 388 members |
| `additionalProperties` without `properties` | `Map v` (`Map Any` for a free-form object) | 33 (16 free-form) |
| `type: [T, "null"]`, `nullable`, an `anyOf`/`oneOf` branch `{type: null}` | `Maybe T` | 863 |
| string `enum` | a closed variant of tags, by a naming convention: `open` → `Open`, `in_progress` → `InProgress`, `read-only` → `ReadOnly`, `+1` → `Plus1`; a value that is already a tag stays (`OWNER`, `Bot`). Each enum keeps its tag → value map. An enum whose values would give the same tag twice stays `String` (none on this corpus). | 659 |
| `integer` / `number` / `boolean` / `string` | `Int` / `Float64` / `Bool` / `String` | 762 / 77 / 729 / 2933 |
| `format: date-time` / `date` | `Instant` / `Date` (std/time), or `String` where an example value at that type isn't valid RFC 3339 (none on this corpus) | 345 / 12 |
| `allOf` | a record; a referenced record is spread (`...Name`) when its fields are copied unchanged, merged otherwise; one branch alone is that branch | 5 records, 4 spreads |
| `oneOf`/`anyOf` with a `discriminator` | a closed variant: the discriminator's value is the tag (same convention), the branch's other fields its record payload | 3 |
| `oneOf`/`anyOf` without one (other than `T | null`) | `Any` | 32 + 17 |
| several types, no type, an `allOf` of non-records, a discriminated case that isn't a record | `Any` | 3 + 1 + 1 |
| | **`Any` in total** (reachable) | 70 |

### The schema: JSON Schema → haus (Vega-Lite)

The same rules, with `definitions/<name>` for `components/schemas/<name>` (`ConditionalValueDef<(number|ExprRef)>` → `ConditionalValueDefNumberExprRef`), and one more, for unions without an OpenAPI `discriminator`: a `oneOf`/`anyOf` of records with a property that every branch requires and gives one value (`const`, or a one-value `enum`), a different value in each branch, is a closed variant: that value is the tag (same naming convention and tag → value map as enums), the branch's other fields its record payload, and in JSON the tag is that property (`"type": "boxplot"`). The rule is off for GitHub, so its numbers stay those it was first measured with; turned on, it makes 3 more of GitHub's reachable unions variants (haus minimised 56 bytes smaller, the same 532 documents round-trip).

The const rule alone finds almost nothing to type in Vega-Lite (3 unions in the whole schema: `type: boxplot | errorbar | errorband`, the GeoJSON geometries, gradients). Its unions are mostly a value or an expression (`number | ExprRef`), or **records told apart by which keys they have**: the view compositions, the transforms, the data sources. The documents' root type, `TopLevelSpec`, is one of those (`anyOf` of unit, facet, layer, repeat, concat, vconcat and hconcat specs, told apart by keys like `layer` or `facet`). Without a rule for them, every Vega-Lite document was `Any`, its idiomatic form its plain form. So there is a second rule.

### Unions of records told apart by required keys

On for the JSON Schema sources and the new ones (`vega-lite`, `kubernetes`, `stripe`, `gh-archive`, `geojson`; `rules` in `sources.haus`), off for `github-rest`, like the const rule, so GitHub's numbers stay those it was first measured with.

- **When:** a `oneOf`/`anyOf` without a discriminator (and not told apart by a const) whose branches are all records once `$ref`s are followed, where each branch has a required key that no other branch declares, or else a set of required keys (all of its required keys) that no other branch declares all of. A branch that is itself a union of records is flattened into its records when that tells them all apart; otherwise it is one case, picked by the keys all its records require, with that union's type as its payload (Vega-Lite's `TopLevelRepeatSpec`, two repeat specs with the same keys, is such a case: `Repeat` with an `Any` payload).
- **Then:** a closed variant whose cases are the branches. The tag is the branch's definition name in PascalCase with the words every branch's name starts and ends with left out (`TopLevelUnitSpec`, `TopLevelLayerSpec`, … → `Unit`, `Layer`, …; `LookupData`, `LookupSelection` → `Data`, `Selection`), at least one word kept; an inline branch is named after its identifying key (`layer` → `Layer`). Where trimming makes two tags the same the full names are the tags; where those collide too, the union stays `Any` and is counted (none in Vega-Lite, 1 in GitHub's description).
- **In haus** the tag is written (`Layer { layer: [...] }`); **in JSON** it isn't: the round trip reads a JSON object as the one case whose identifying keys it has (none or several is a mismatch, and the document is excluded), and writes the case's payload alone, as the enum's tag → value map does for enums.
- **Otherwise `Any`, counted by what the union mixes:** records and other types (`string | ExprRef`: a value or an expression, the most common in Vega-Lite), only non-records (`string | number`), or records the keys don't tell apart.

| Unions without a discriminator | Vega-Lite, reachable | Vega-Lite, whole schema |
|---|---:|---:|
| **variant, told apart by required keys** | **8** | **39** |
| variant, told apart by a const property | 0 | 3 |
| `Any`: records and other types (`number \| ExprRef`) | 1,041 | 1,375 |
| `Any`: only non-records (`string \| number`) | 51 | 82 |
| `Any`: records not told apart by required keys | 30 | 40 |

(Reachable: each union converted once on the way from the documents' root type; whole schema: every definition converted. Converting a union's branches now reaches inline unions that an `Any` union used to hide, so these totals are larger than the old 1,506.)

The 8 reachable variants are `TopLevelSpec` (Unit 430 documents, Layer 114, VConcat 28, Repeat 20, HConcat 18, Facet 9, Concat 6), `Transform` (19 transforms by their key: `Aggregate { aggregate: … }`, `Calculate { calculate: …, as: … }`, `Filter { filter: … }`, …), `Spec` (the specs inside a composition), the layers of a layer spec (`LayerSpec`, `GenericUnitSpecEncodingAnyMark`: no common words to trim, so long tags), a facet's `spec`, and a lookup's `from` (`Data`, `Selection`). The data sources stay `Any`: `NamedData` requires only `name`, which the other sources declare too, so no key picks it.

**625 of 628 Vega-Lite documents round-trip; 3 are excluded** (`facet_*_future.vl.json`: their `spec` has none of the keys any spec case requires, specs for a future version of the schema).

**Typed or plain, for Vega-Lite:** see [Results](#results-typed-against-plain). The tags cost bytes and tokens (`Unit`, `Calculate`, `GenericUnitSpecEncodingAnyMark`), so does `Some(…)` for every present nullable field (190 `Maybe` types reachable; `data: Some { … }` in almost every document), and little is saved: enums as tags (`mark` is a `string | MarkDef` union, so `Any`, and stays `"bar"`).

**With the rule on, GitHub would change** (not measured that way; numbers from a run with the rule turned on): 13 more reachable unions become variants (29 in the whole description), 4 more documents are excluded (a now-typed user or team case misses its required `type`: 528 documents round-trip instead of 532), and on the 528 documents both runs measure, haus minimised is 494 bytes larger (783,529 against 783,035, +0.06%). With the const rule on too: 3 more variants, 438 bytes larger than measured.

### The other sources' schemas

- **Kubernetes.** A document's type is the schema whose `x-kubernetes-group-version-kind` names its `apiVersion` and `kind`. The root type is `Manifest`, a closed variant by `kind`: the tag is the kind (`Deployment { apiVersion: "apps/v1", metadata: { … }, spec: { … } }`), and in JSON the member `kind`, as a discriminator; `apiVersion` stays a field. It has one case per kind the documents use (21: Service 52, Pod 54, ReplicationController 34, Deployment 19, PersistentVolumeClaim 18, StorageClass 17, …; no kind comes in two API versions here, which would have been a skip, counted). Type names are the last part of the schema's name where that is unique (`io.k8s.api.apps.v1.Deployment` → `Deployment`, `ObjectMeta`), else with the group and version (`RbacV1Subject`; `MetaV1Time`, because `Time` is std/time's). **int-or-string** (`IntOrString`: `oneOf [integer, string]`, `format: int-or-string`) is `type IntOrString = Any`: haus has no untagged union, and `Any` keeps the value as written (`targetPort: 8080`, `targetPort: "http"`), where a tagged variant (`Port(8080)`, `Name("http")`) would add a tag to every port. **Quantity** (`oneOf [string, number]`) is `type Quantity = Any` for the same reason (`memory: "1Gi"`, `cpu: 1`; a `String` would reject the numbers YAML gives for `cpu: 1`). `Time` (date-time) is `Instant`. **239 of 240 documents round-trip**; 1 is excluded (`fc.lun: "0"`, a string where the schema says int32).
- **Stripe.** OpenAPI 3.0: `nullable: true` is `Maybe` (2,703 reachable `Maybe` types: Stripe writes `null` for most absent values, and each present one becomes `Some(…)`). Expandable fields, `anyOf [an id string, the object]`, are `Any` (321 unions mixing records and other types). The const rule finds 5 reachable variants (7 in the whole description) by the one-value enum `object` Stripe gives each resource; 74 unions of records stay `Any` (records whose keys don't tell them apart). **173 of 173 documents round-trip.**
- **GH Archive.** `event` with its typed payloads, as described above; with the rules on, 1 more union is a variant (by required keys) and 2 are `Any`. **1,901 of 2,027 events round-trip; 126 are excluded** because GitHub's description doesn't match the events: `payload.review.body` is `null` where the description says string (119), `payload.label` or `payload.assignee` is `null` where it says object (7).
- **GeoJSON.** `Feature.json` is the root (inline, so the type is named `Feature`): `type` is a one-tag enum (`type: Feature`), `geometry` a closed variant by `type` (the const rule: `Polygon { coordinates: … }`, `MultiPolygon { … }`, `GeometryCollection { geometries: … }`) inside `Maybe`, as `null` is allowed; coordinates are `Array Float64` nested 1 to 4 deep; `properties` is `Maybe (Map Any)` (`oneOf [null, object]`); `id` is `Any` (number or string). **177 of 177 documents round-trip**, every coordinate's digits as written.

### The JSON mapping and the round trip

GitHub's JSON is not schema-based JSON (§16.3), so the conversion uses §16.3 with the reader options the plan names: an enum is its JSON string (by the tag → value map), integers are JSON numbers (§16.3 quotes `Int`), a discriminated union's tag is its discriminator member (`"user_view_type": "public"`) instead of `"_tag"`, and unlisted members are kept. `Any` maps as the import (§16.1) and back. With enums as strings, the enum part is exactly §16.3.

Every document must round-trip, in every form: the minimised, compact and pretty texts parse to the same haus value; it decodes with the compiled schema (`h.decode`); written back to JSON it **equals the original** (`equalsJson`: member order ignored, numbers compared by their exact text, strings exactly); the plain form maps back to the same JSON too. A document that fails is excluded from every number, and counted. One exception to "exact text": haus keeps a number's digits and scale but writes its exponent one way (spec §3: `1e-09` → `1e-9`, `1E5` → `1e5`), so numbers are compared in that normalized spelling where the exact text differs.

**532 of 619 GitHub documents round-trip; 87 are excluded**, because the example doesn't match GitHub's own schema for that response:

| Reason | Documents |
|---|---:|
| a `required` field is missing from the example | 63 |
| a value of another type than the schema says (string, number, object, array) | 16 |
| an `integer` written with a fraction (`budget_amount: 100.0`) | 3 |
| a discriminator value the union doesn't list | 3 |
| an enum value the schema doesn't list | 2 |

Excluding them keeps the comparison to documents that are valid against their schema; the lift rate (benchmarks plan §4.2) is 86%.

## Results: typed against plain

The full tables are in `bench/.out/results.md` after a run; this is the headline per source, from the run this README was written with (Node 26, M1 Max). Ratios are haus / JSON (below 1: haus is smaller); tokens are the average of the four tokenizers' total ratios; "typed / plain" is idiomatic haus against plain haus, what the schema's types cost (above 1) or save. Minimised haus against minified JSON; compressed: all documents as one stream, brotli 11 and gzip 6. Each source is its own population: the rows are not to be averaged.

| Category | Source | Documents | Bytes typed / JSON | Bytes plain / JSON | Tokens typed / JSON | Tokens plain / JSON | Tokens typed / plain | brotli 11 stream, typed / JSON | gzip 6 stream, typed / JSON |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| API responses | `github-rest` | 532 | 0.973 | 0.958 | 1.004 | 0.988 | 1.016 | 1.022 | 1.015 |
| API responses | `stripe` | 173 | 0.937 | 0.913 | 1.018 | 0.979 | 1.040 | 1.052 | 1.036 |
| Configuration | `vega-lite` | 625 | 0.945 | 0.890 | 1.024 | 0.978 | 1.047 | 1.016 | 1.006 |
| Configuration | `kubernetes` | 239 | 0.882 | 0.902 | 0.970 | 0.996 | 0.974 | 0.988 | 0.980 |
| Events and logs | `gh-archive` (stream) | 1,901 | 0.976 | 0.963 | 1.003 | 0.991 | 1.012 | 1.001 | 1.001 |
| Geo | `geojson` | 177 | 0.997 | 0.997 | 1.001 | 1.000 | 1.001 | 1.001 | 1.000 |

What this says, source by source:

- **Vega-Lite, typed: it hurts.** With `TopLevelSpec`, the transforms and the specs typed, idiomatic haus is 5.5% smaller than JSON in bytes but **2.4% more tokens** (o200k 121,788 against 119,823; Gemma 4 +2.9%, Qwen 3.8 +3.9%, DeepSeek V4 +1.2%), where plain haus is 11% smaller in bytes and 2.2% fewer tokens. Typed against plain: +6.1% bytes, **+4.7% tokens**. The tags (`Unit`, `Layer`, `Calculate`, the long `GenericUnitSpecEncodingAnyMark`) and `Some(…)` around nullable fields (`data: Some { … }`) are what JSON doesn't write; the enums the schema types save little, since most of Vega-Lite's values are `Any` unions. Typing helps a reader (a decoder knows a `Layer` from a `Unit` by its tag), not the size.
- **Kubernetes, typed: it helps.** The root variant writes the kind as a tag and drops the member: `Deployment { apiVersion: "apps/v1", … }` against `{"apiVersion":"apps/v1","kind":"Deployment",…}`. Typed haus is 11.8% smaller in bytes, 3.0% fewer tokens than JSON, 2.6% fewer than plain haus; the only case here where the typed form wins on every measure, compressed too.
- **Stripe: the nullable fields cost.** 2,703 `Maybe` types: every present nullable value is `Some(…)`. Typed haus is 6% smaller in bytes but 1.8% more tokens than JSON; plain haus 2.1% fewer. Compressed, typed haus is 3.6% (gzip) to 5.2% (brotli 11) larger than JSON.
- **GH Archive, as a stream:** JSON Lines against a haus stream: typed +0.3% tokens, plain −0.9%; bytes −2.4% typed, −3.7% plain; compressed, the same as JSON within 0.5%. The `type` member becomes the tag (saved), but `created_at` is `Maybe Instant` (`Some(Instant("…"))` on every event) and the payload types bring more `Maybe`s.
- **GeoJSON, the expected worst case:** coordinates are numbers in both formats, written the same way; the only difference is the few keys and the geometry's `type`. Typed and plain are both within 0.3% of JSON in bytes and 0.1% in tokens, minified and compressed; pretty haus is worse: both put each coordinate on its own line, haus adds a comma after every last item, and typed haus nests the geometry one level deeper (`geometry: Some(\n    Polygon { … })`), so +0.6% bytes plain and +6.5% typed (tokens +0.6% typed).
- **GitHub** is unchanged from its first measurement: bytes and every tokenizer's counts are identical to before this rule and these sources were added.

Compression shrinks every difference: the stream ratios are all within about ±5% of JSON, the per-document ones within ±8%. haus's savings come from what a compressor removes anyway (quotes, repeated keys); its costs (tags, `Some`) are new bytes, which survive.

## Results: speed per language

The first Rust run (criterion, `rustc 1.99.0`, M1 Max), per document, haus against serde_json into `serde_json::Value`: MB/s of each format's own text, and haus's time relative to serde_json's for the same task (typed: relative to serde_json's parse). The corpus input (one text) gives the same picture. The full tables of both languages, with TypeScript's beside, are in `bench/.out/results.md`.

| Source | parse: haus / serde_json MB/s | haus time | typed (parse + `Schema::decode`) MB/s | haus time | write minimised: haus / serde_json MB/s | haus time |
|---|---:|---:|---:|---:|---:|---:|
| `github-rest` | 124 / 243 | 1.9× | 64 | 3.7× | 92 / 766 | 8.1× |
| `vega-lite` | 60 / 119 | 1.9× | 25 | 4.5× | 44 / 424 | 9.1× |
| `kubernetes` | 68 / 136 | 1.8× | 33 | 3.6× | 46 / 502 | 9.6× |
| `stripe` | 66 / 137 | 2.0× | 33 | 3.9× | 51 / 512 | 9.4× |
| `gh-archive` | 131 / 324 | 2.4× | 77 | 4.1× | 106 / 841 | 7.8× |
| `geojson` | 74 / 134 | 1.8× | 27 | 5.0× | 70 / 544 | 7.7× |

- **Parsing** is 1.8–2.4× serde_json's time, within the plan's guess (1.5–3× to `Value`), though not yet near its throughput guess (150–300 MB/s). On GeoJSON, where serde_json converts every coordinate to `f64` and haus keeps the text, haus is still 1.8× slower.
- **Writing** is the weak spot: 7–10× serde_json's time, and slower than the TypeScript binding (whose writers were sped up 5–7.5× recently; the Rust binding hasn't had that pass).
- **The Rust binding is slower than the TypeScript one** in MB/s on every source (per document, same files, same machine): TypeScript parses at 74–173 MB/s and writes minimised at 88–250 MB/s, Rust at 60–131 and 44–106 MB/s. Against its own language's JSON library, Rust's parse ratio is about TypeScript's (1.7–2.5× both), its write ratio worse (7–10× against 1.4–10×).
- A first profile (macOS `sample`): parse time goes to `Parser::basic_string` (a byte-at-a-time loop with a bounds-checked `peek`, a full `char` decode for every non-ASCII character, a `String` grown by `push_str`), to `malloc`/`free` (a `String` per key and per string), and to the duplicate-key check (a `HashSet<String>` per record: SipHash, cloned keys, rehashing), about 8%. Writing goes to `ser::quote` (per-character escaping), to `Value::clone` (`Encoder::value` checks the value, then clones the whole tree before writing it) and `malloc`/`free`, and to `unique_keys`. Not optimised here: this benchmark measures.

### Go

The Go benchmark (`testing.Benchmark`, Go 1.27.4, M1 Max, shared with other work while it ran), per document: the median of three full runs, each ratio taken within its run (haus's time over the JSON task's on the same documents), the runs' spread in parentheses where they differ by more than 0.1×. MB/s is each format's own bytes. Two JSON libraries, encoding/json and goccy/go-json 0.12.0, each into `any` (generic, like haus's untyped parse) and into Go types generated from the source's JSON Schema ([the typed baselines](#the-go-types-of-the-typed-tasks), which check less than haus's schema: not required members, not enum values).

Reading (parse: text → generic value; typed: text → checked typed value):

| Source | haus parse MB/s | encoding/json into `any` | go-json into `any` | haus typed MB/s | encoding/json into the Go types | go-json into the Go types |
|---|---:|---:|---:|---:|---:|---:|
| `github-rest` | 263 | 2.6× faster (104 MB/s; 2.46–2.67) | 1.41× slower (381 MB/s; 1.11–1.42) | 217 | 1.37× faster (162 MB/s) | 1.96× slower (444 MB/s; 1.81–2.01) |
| `vega-lite` | 132 | 3.1× faster (45) | 1.06× faster (133) | 115 | 4.2× faster (29) | 1.42× faster (85) |
| `kubernetes` | 148 | 3.4× faster (49; 3.35–3.48) | 1.21× faster (139) | 114 | 2.9× faster (45; 2.60–2.88) | ≈ equal (124) |
| `stripe` | 150 | 2.6× faster (62; 2.51–2.65) | 1.16× slower (186) | 110 | 1.14× faster (105) | 2.8× slower (324; 2.68–3.02) |
| `gh-archive` | 320 | 2.9× faster (114; 2.79–2.96) | 1.32× slower (444) | 263 | 3.0× faster (92) | 1.36× slower (364) |
| `geojson` | 140 | 2.8× faster (50) | 1.68× slower (231) | 79 | 1.51× faster (52) | 2.5× slower (198; 2.48–2.59) |

Writing (minimised; typed: haus's `Type.Format` of the decoded value, against `Marshal` of the Go types' values):

| Source | haus write MB/s | encoding/json of `any` | go-json of `any` | haus typed write MB/s | encoding/json of the Go types | go-json of the Go types |
|---|---:|---:|---:|---:|---:|---:|
| `github-rest` | 574 | 3.0× faster (194 MB/s; 2.40–3.04) | 1.23× faster (473 MB/s; 1.02–1.27) | 451 | 1.53× faster (305 MB/s) | 1.51× slower (717 MB/s; 1.35–1.55) |
| `vega-lite` | 320 | 3.2× faster (105) | 2.0× faster (164; 1.99–2.10) | 152 | 2.4× faster (67) | 1.36× faster (115) |
| `kubernetes` | 296 | 2.8× faster (120; 2.72–2.83) | 1.68× faster (201; 1.59–1.70) | 248 | 2.9× faster (97; 2.64–2.92) | 1.98× faster (142; 1.81–1.98) |
| `stripe` | 402 | 3.7× faster (117; 3.59–3.80) | 1.63× faster (260) | 296 | 1.12× faster (224) | 2.3× slower (572; 2.23–2.42) |
| `gh-archive` | 605 | 2.4× faster (261) | 1.26× faster (506; 1.21–1.32) | 496 | 2.3× faster (230; 2.21–2.34) | 1.21× faster (425; 1.19–1.29) |
| `geojson` | 449 | 3.9× faster (113; 3.91–4.06) | 2.5× faster (180) | 118 | 1.50× faster (80; 1.39–1.52) | 1.52× slower (181; 1.49–1.60) |

- **encoding/json into `any` flatters haus.** It is slow (reflection, a `map[string]any` per object, every number parsed to `float64`; Go 1.27's v1 API runs on json/v2), so haus parses 2.6–3.4× faster than it. Against go-json into `any`, haus's parse is between 1.21× faster (Kubernetes) and 1.68× slower (GeoJSON).
- **Typed, against the Go types:** haus's typed parse (`Type.Parse`, which checks every rule of the schema) is 1.14× (Stripe) to 4.2× (Vega-Lite) faster than encoding/json into the generated structs, most where the schema has unions (Vega-Lite's specs, Kubernetes' manifests, GH Archive's events: each variant reads its object again with encoding/json); go-json into the same structs is 1.36–2.8× faster than haus, but equal on Kubernetes and 1.42× slower on Vega-Lite. Stripe is haus's worst case: 2,703 nullable fields, which haus decodes as `Some(…)` values and the Go types as pointers. Most of haus's typed parse is the parse itself (a `haus.Value` tree: a box per value) and the garbage collector; the decoding walk is a quarter of it on Stripe.
- **Writing:** haus's untyped writers are faster than both libraries' writers of `any` (1.23–3.9×). The typed write (`Type.Format` checks the value against the type as it writes it, one pass) is 1.12× (Stripe) to 2.9× (Kubernetes) faster than encoding/json writing the Go types, and against go-json between 1.98× faster (Kubernetes) and 2.3× slower (Stripe); go-json writes what the structs hold without any check.
- **Spread:** the machine was shared with other work, more than for the earlier runs: every task's MB/s is 10–25% lower than in those, haus's untyped tasks as much as the JSON libraries' (their code is unchanged), so compare the ratios, which are each run's own. The runs agree within a few percent but where the parentheses say otherwise (GitHub's untyped JSON tasks moved most).

Earlier optimisations of the Go binding, measured against encoding/json into `any`:

- **Writing** was the weak spot before (1.05–2.1× slower than `json.Marshal`): the compact and minimised writers built the pretty layout's syntax tree, a node and an item per value. They now write as they check (`go/lines.go`), with the same checks in the same order as the pretty layout's builder (so the same errors), into a pooled buffer: 3.4–6.5× faster per document, and 1.65–3.7× faster than `json.Marshal`, which sorts every object's keys.
- **Parsing** builds each container's entries on a scratch stack and copies them out at their exact length, with the parsers (and their stacks) pooled: about 1.1× faster per document, 15–38% fewer bytes allocated.
- **Typed parse and write** (this round): `Type.Format` writes the value as it checks it, in one pass, through the decoder's walk (every check of `Type.Encode` in its order, the writer's checks of `FormatValue` too; on any error it starts again in two passes, which give the exact error, so the errors are the same by construction); a field's written key is kept with the schema. The walk itself: no box per unchanged record or float (the input value is returned), a record's required fields counted as they are decoded (a record lacking one fails with missing-field first, as before), the field lookup tried at the next schema field first, no copy of a record's fields to drop one, a shorter way for scalars kept as they are (strings, enum tags, `None`, integers), pooled walkers, and a float's one spelling written into a stack buffer (`floats.Append`) and compared without allocating. `Type.Parse` is `haus.Parse` + `Type.Decode` without checking an `Any`'s parts again. Against encoding/json's time (the measure the shared machine left comparable), typed writing is 1.2–2.4× faster than before (Stripe most) and typed parsing 1.16–1.42×.
- **Floats and strings** (after the round above; old and new binaries interleaved, 8 runs each, medians): a float that is a plain decimal of at most 15 significant digits (float32: 6), with no zero at the end of its fraction and a magnitude written without an exponent, is already its one spelling (no two such decimals read as the same float), so it is no longer parsed and written back to compare (`floats.IsShortest`, checked against `Append(Parse(…))` on random and, for float32, all such literals); GeoJSON's typed parse takes 21% less time, its typed write 38%. Strings are scanned eight bytes at a time over plain ASCII, as the Rust binding does: GitHub's parse 8–9% less time, its typed parse 5%. The other tasks are unchanged within the noise.
- Tried and left out (no clear gain on this machine): one shared value for `None`, `True` and `False`, and in this round a parser cache that boxes recurring strings, numbers and tags once (21% fewer allocations on Stripe, no faster); a pooled set for the duplicate-key check of large records (slower). Not tried: a parser that decodes as it reads (it would save the walk, about a quarter of Stripe's typed parse, with a second decoder to keep in step).

### Python

The Python benchmark (CPython 3.14.10, M1 Max, shared with builds and fuzzers of other work while it ran), per document, after the optimisations below: haus (pure Python, no dependencies) against `json` and orjson, and its typed parse and write against pydantic 2.14 (strict) and msgspec 0.22 models generated from the same schema. "before" is the binding before this round, from a run paired with the one after it. haus's write is the canonical form (the binding has no compact or minimised writer yet).

| Source | parse: haus / json.loads / orjson MB/s | haus vs json.loads | vs orjson | before: vs json.loads | write: haus.canonical / json.dumps / orjson MB/s | haus vs json.dumps | vs orjson | before: vs json.dumps |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `github-rest` | 30.7 / 195 / 438 | 6.2× slower | 13.9× slower | 14.8× slower | 63.8 / 183 / 1847 | 2.8× slower | 28.2× slower | 4.1× slower |
| `vega-lite` | 9.8 / 69 / 112 | 6.6× slower | 10.8× slower | 14.3× slower | 24.2 / 87 / 743 | 3.4× slower | 29.1× slower | 5.1× slower |
| `kubernetes` | 12.4 / 84 / 175 | 5.9× slower | 12.4× slower | 12.0× slower | 25.0 / 83 / 886 | 2.9× slower | 31.2× slower | 4.0× slower |
| `stripe` | 13.5 / 115 / 277 | 7.9× slower | 19.2× slower | 17.4× slower | 27.2 / 117 / 857 | 4.0× slower | 29.5× slower | 5.3× slower |
| `gh-archive` | 20.5 / 206 / 485 | 9.8× slower | 23.0× slower | 15.1× slower | 69.3 / 203 / 2054 | 2.9× slower | 28.9× slower | 4.3× slower |
| `geojson` | 12.5 / 88 / 204 | 7.0× slower | 16.2× slower | 18.8× slower | 54.7 / 81 / 844 | 1.47× slower | 15.4× slower | 3.9× slower |

| Source | typed: haus / pydantic / msgspec MB/s | haus vs pydantic | vs msgspec | before: vs pydantic | typed write: haus / pydantic / msgspec MB/s | haus vs pydantic | vs msgspec | before: vs pydantic |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `github-rest` | 23.3 / 187 / 512 | 7.8× slower | 21.4× slower | 16.7× slower | 28.6 / 343 / 1018 | 11.6× slower | 34.6× slower | 14.0× slower |
| `vega-lite` | 7.7 / 25 / 48 | 3.1× slower | 5.8× slower | 6.2× slower | 8.7 / 53 / 406 | 5.8× slower | 44.1× slower | 6.7× slower |
| `kubernetes` | 8.4 / 40 / 159 | 4.2× slower | 16.7× slower | 8.0× slower | 9.6 / 50 / 586 | 4.6× slower | 53.8× slower | 5.1× slower |
| `stripe` | 8.9 / 73 / 359 | 7.7× slower | 38.0× slower | 18.0× slower | 12.7 / 153 / 642 | 11.3× slower | 47.4× slower | 12.7× slower |
| `gh-archive` | 22.7 / 99 / 604 | 4.2× slower | 25.9× slower | 9.6× slower | 33.3 / 301 / 1556 | 8.8× slower | 45.7× slower | 10.6× slower |
| `geojson` | 10.7 / 124 / 182 | 11.6× slower | 16.9× slower | 34.0× slower | 11.0 / 233 / 553 | 21.0× slower | 49.9× slower | 30.9× slower |

- **haus is pure Python, the baselines are not**: `json`'s scanner and `dumps` are C, orjson and msgspec C (Rust for orjson), pydantic-core Rust. haus parses 5–10× slower than `json.loads` (before: 8–19×), writes 1.5–4× slower than `json.dumps` (before: 4–5×), and its typed parse, which checks every rule of the schema, is 2.2–12× pydantic's time (before: 4.5–34×) and 6–38× msgspec's. The typed write (`SchemaType.canonical`: encode to a `haus.Value`, then write it) stays the slowest task.
- **Parsing** is 1.4–2.7× faster (paired A/B runs of haus alone, 3 rounds, medians: up to 3.2× GeoJSON): valid text is read in one loop without recursion, the common forms in one regular-expression match each (a plain string, a plain decimal, a bare or plain quoted key, a `key: scalar,` field, an `item,` of an array, a whole array of plain decimals), and the recursive parser, unchanged, reads anything else again from the start, for the exact error.
- **Decoding** is 1.7–2.2× faster: a scalar field is decoded without making its place (`_Node.quick`: the place is made, and the full decode run, only for anything else or an error), the step budget's count walks the value level by level instead of value by value, and each record calls its fields' bound methods directly.
- **The canonical form** is 1.3–2.6× faster: scalars written where they are met, an array of numbers joined at once, `key:` texts reused across records.
- Tried and left out: letting a run of items close its container (2%, within the noise).

### JVM

The JVM benchmark (JMH 1.37, Temurin 25.0.5, M1 Max, shared with builds and fuzzers of other work while it ran), haus's time against Jackson 2.20's for the same task and input (below 1: haus is faster; typed against Jackson's plain parse, typed write and canonical against its plain write), before → after the optimisations below, from one full run of each with the default settings (one fork per task, 2 s of warm-up, 3 s measured); MB/s is haus's, after.

| Source | parse corpus | parse doc | typed doc | write corpus | write doc | typed write doc | canonical doc |
|---|---:|---:|---:|---:|---:|---:|---:|
| `github-rest` | 1.75 → 1.51 (313) | 1.66 → 1.09 (438) | 2.52 → 1.65 (289) | 2.87 → 1.27 (483) | 2.26 → 1.49 (459) | 3.83 → 2.16 (306) | 2.05 → 1.82 (376) |
| `vega-lite` | 1.26 → 1.27 (166) | 1.17 → 0.99 (193) | 1.78 → 1.63 (117) | 1.88 → 1.29 (271) | 1.93 → 1.23 (308) | 3.07 → 2.32 (164) | 1.84 → 1.66 (229) |
| `kubernetes` | 1.20 → 1.05 (242) | 1.09 → 0.89 (254) | 1.54 → 1.36 (166) | 2.12 → 1.08 (401) | 1.91 → 1.28 (320) | 3.23 → 1.94 (210) | 2.04 → 1.32 (309) |
| `stripe` | 1.83 → 1.57 (195) | 1.85 → 1.62 (181) | 3.27 → 2.35 (125) | 2.11 → 1.01 (561) | 2.12 → 1.02 (484) | 4.06 → 2.17 (223) | 1.96 → 1.16 (425) |
| `gh-archive` | 1.66 → 1.22 (508) | 1.55 → 1.20 (489) | 2.30 → 1.74 (337) | 2.12 → 1.09 (575) | 2.23 → 1.14 (587) | 3.62 → 1.87 (354) | 1.83 → 1.38 (487) |
| `geojson` | 1.26 → 0.84 (239) | 1.28 → 0.84 (231) | 2.72 → 1.46 (132) | 0.78 → 0.72 (353) | 0.78 → 0.55 (291) | 3.18 → 2.04 (78) | 1.27 → 0.66 (240) |

A single fork per task is cheap, not stable: rows with a wide p75–p99 spread are worth a second run (`HAUS_BENCH_ROUNDS=3`).

- **Writing** was 1.3–2.9× Jackson's time (GeoJSON aside, where Jackson writes doubles): every string was scanned twice, once for unpaired surrogates (`Quoting.hasLoneSurrogate`, about a third of the time) and once to quote it, and every key was looked at to see whether it is an identifier. The surrogate check is now part of quoting (the same error at the same place), printable ASCII is told apart by a table and written in one piece, a record whose keys the parser read as identifiers knows it (`bareKeys`) so its keys are appended as they are, and the writers test a value's class instead of calling `kind()`. Writing is now 0.6–1.5× Jackson's time.
- **Parsing**: the UTF-8 check was a pass of its own over the whole text; it is now done in strings and comments as they are read (the only places bytes beyond ASCII can stand), and over the whole text only when something else is wrong, so invalid UTF-8 is still the error wherever it is. The duplicate-key table of large records hashed every key with a polynomial modulo a prime at a random point (a division per character); it now starts with `String.hashCode` and rebuilds itself with the polynomial (reduced without a division) once any key lands more than 24 slots from its own, so crafted keys still cost linear time. Each value's depth is worked out while reading rather than asked of its items, strings known to be ASCII are made without a UTF-8 decode, the integers 0–99 are shared values, and the scratch stacks aren't cleared (the parser lives for one text). Parsing is now 0.8–1.6× Jackson's tree.
- **Decoding**: a record looks up each key's field once (it looked up every required field among the keys, which is quadratic in small records) and keeps the key table when only values change; integer ranges are checked with `long`s instead of `BigInteger`s; a float literal that is already the one spelling of its float (at most 15 significant digits, no exponent, between 10⁻⁶ and 10²¹) is kept without rounding and printing it, checked against the rounding in `SchemaFloatsTest`. The typed parse is 1.4–2.4× Jackson's untyped parse, the typed write 1.9–2.3× its plain write.
- **The canonical form** sorts a record's keys by insertion up to 24 keys (no boxing) and skips the identifier check for bare keys.
- Tried and left out: a table of the keys and tags read, so a repeated key is one string (Jackson does this): 12% slower on GitHub's and Stripe's documents, the same on GH Archive; starting the writer's buffer at 16 KiB (GH Archive per document 1.49× instead of 1.59×, GitHub 1.12× instead of ≈ equal).

### Zig

The Zig benchmark ([below](#speed-zig), Zig 0.17.1 ReleaseFast, M1 Max, shared with builds of other work while it ran), haus's time against `std.json`'s for the same task and input (below 1: haus is faster; typed against std.json's plain parse, typed write against its plain write), before → after the optimisations below: the two builds run alternately twice (A B A B) with short settings (1 s per task after 0.3 s of warm-up), each cell the geometric mean of its two runs. `gh-archive` isn't measured in Zig (personal data).

| Source | parse corpus | parse doc | typed doc | write corpus | write doc | typed write doc |
|---|---:|---:|---:|---:|---:|---:|
| `github-rest` | 1.36 → 0.56 | 1.43 → 0.64 | 1.86 → 0.92 | 3.19 → 1.14 | 3.45 → 1.15 | 6.34 → 2.21 |
| `vega-lite` | 0.89 → 0.62 | 0.98 → 0.68 | 1.38 → 1.00 | 2.84 → 1.21 | 2.54 → 1.14 | 6.02 → 2.71 |
| `kubernetes` | 0.87 → 0.56 | 0.99 → 0.64 | 1.42 → 1.01 | 2.42 → 1.02 | 2.24 → 1.14 | 5.43 → 2.64 |
| `stripe` | 0.99 → 0.64 | 1.14 → 0.73 | 1.89 → 1.32 | 2.48 → 1.32 | 2.39 → 1.36 | 6.52 → 3.63 |
| `geojson`* | 1.10 → 0.92 | 0.94 → 0.72 | 1.35 → 0.96 | 2.28 → 1.18 | 2.25 → 1.56 | 6.13 → 4.19 |

\* GeoJSON's two after runs differ by up to 1.7× (machine noise); read its row as a range.

- **Parsing**: the duplicate-key trie had a node per key byte and was about half the parse time; it is now a radix trie (edges labelled with parts of the record's keys, at most two nodes per key, still linear in the worst case: spec §7). Strings are checked sixteen printable ASCII bytes at a time and copied in one piece unless they have escapes; number literals already in their normalized spelling are kept as they are; the UTF-8 check of the text skips ASCII runs after the first non-ASCII character too.
- **Writing**: the compact and minimised layouts were written through the pretty layout's tree (a node per value, widths of every string); they are now written straight from the values, with the same checks of values built in code in the same order. A record's keys are checked for duplicates pairwise up to 16 keys (a sorted copy beyond, and for the error), strings are copied in runs that need no escape, and the limits of numbers and strings are only counted where the length can break them.
- **Typed**: encoding checked the value by writing its canonical form (sorting every record) into a buffer it threw away; it now walks the value with the same checks (and writes the canonical form only to report a mistake), and `encode` and `decodeText` skip the decoder's depth walk where the depth limit was just checked the same way. A record looks up each key's field once.
- std.json keeps strings without escapes as slices of the input and writes a `Value` without checking it; haus copies every string and checks every value it writes (spec §11).

### TypeScript: typed against JSON with validation

haus's typed parse reads and checks in one pass; the fair JSON counterpart is `JSON.parse` followed by a validator of the same schema, and for writing, a JSON writer compiled from the same schema ([the baselines](#the-json-baselines-of-the-typed-tasks)). Per document, Node 26 (M1 Max, shared with other benchmarks while it ran): the median of three full runs, the range of the three in parentheses where it matters. Ratios are haus's time over the JSON task's time on the same documents (below 1: haus is faster); MB/s is each format's own bytes.

| Source | haus `h.parse` MB/s | `JSON.parse` MB/s | + Zod | + Ajv | + TypeBox | haus / `JSON.parse` | haus / + Zod | haus / + Ajv | haus / + TypeBox |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `github-rest` | 142 | 405 | 143 | 290 | 239 | 2.8× | 1.03× | 2.0× | 1.65× |
| `vega-lite` | 57 | 151 | 18 | 65 | 57 | 2.5× | **0.29×** | 1.11× | 0.99× |
| `kubernetes` | 66 | 148 | 36 | 81 | 71 | 2.0× | **0.45×** | 1.02× | 0.96× |
| `stripe` | 70 | 233 | 57 | 168 | 170 | 3.3× | **0.76×** | 2.3× | 2.2× |
| `gh-archive` | 148 | 495 | 237 | 419 | 372 | 2.8× | 1.87× (1.2–2.1) | 2.3× | 2.3× |
| `geojson` | 73 | 100 | 37 | 103 | 118 | 1.4× (1.2–2.0) | **0.87×** (0.4–1.0) | 1.7× | 2.1× |

| Source | haus `h.stringify` (typed) MB/s | `JSON.stringify` MB/s | fast-json-stringify MB/s | haus / `JSON.stringify` | haus / fast-json-stringify |
|---|---:|---:|---:|---:|---:|
| `github-rest` | 233 | 988 | 308 | 4.0× | 1.28× |
| `vega-lite` | 56 | 517 | 557 | 8.8× | 8.7× (fast-json-stringify writes its specs as `JSON.stringify` does: it can't build them) |
| `kubernetes` | 107 | 629 | 57 | 5.2× | **0.47×** |
| `stripe` | 170 | 772 | 139 | 4.5× | **0.85×** |
| `gh-archive` | 253 | 814 | 312 | 3.1× | 1.20× |
| `geojson` | 98 | 102 | 118 | 1.9× (1.0–2.6) | 1.30× |

- **Against `JSON.parse` + Zod, haus's typed parse is as fast or faster on 6 of 7 sources** (0.29–1.03× Zod's time: 3.4× faster on Vega-Lite, 2.2× on Kubernetes, likely because Zod's `z.union` tries the cases of the unions told apart by keys one after the other), and slower on GH Archive (1.9×; its events carry 3,178 members the schema doesn't list, which haus still reads as text and Zod never looks at).
- **Against `JSON.parse` + Ajv or TypeBox** (compiled validators that only check, building nothing), haus is at par on Vega-Lite and Kubernetes (0.96–1.11×) and 1.4–2.3× their time elsewhere, against 1.4–3.3× `JSON.parse` alone. Checking what haus checks closes part of the gap to `JSON.parse` (all of it on Vega-Lite and Kubernetes, about a fifth on GitHub and Stripe, with Ajv); the rest is haus's reader, slower than the engine's native `JSON.parse`.
- **Writing:** haus's typed write (which checks the value as it writes) is 0.47–1.42× fast-json-stringify's time, Vega-Lite aside (faster on Kubernetes and Stripe, where fast-json-stringify picks branches of unions and nullable references with Ajv at run time), and 1.9–8.8× `JSON.stringify`'s, which knows no schema.
- **The corpus input** (one text, all documents) is slower for haus's typed parse (3.1–6.4× `JSON.parse`; 0.53–3.1× Zod's time): it takes the generic path (`parseAll`, then `h.decode` each value), not the compiled reader `h.parse` uses per document. The full tables, with the corpus input, are in `bench/.out/results.md`.
- **Spread:** the machine was shared, and single tasks moved by up to 2× between runs (GeoJSON's `JSON.parse`, GH Archive's corpus tasks); the ratios above are each run's own, then the median. Bun 1.4 and Deno 2.9 ran the same tasks and checks in quick mode (harness checks, not measurements): every validator accepts every document and rejects the mutated ones there too.

## Measurements

### Size and tokens

Per document and form: UTF-8 bytes, and tokens with [tokenizers.js](https://github.com/huggingface/tokenizers.js) (`@huggingface/tokenizers` 0.2.0) without special tokens. The report gives, for each comparison (haus form / JSON form) and tokenizer, the ratio of the totals (large documents weigh more), the median and geometric mean of the per-document ratios (each document weighs the same), the share of documents where haus is larger, and the average over the tokenizers.

| Name | Stands for | Hub repository | Revision | Vocabulary |
|---|---|---|---|---:|
| `o200k` | OpenAI GPT-4o and GPT-5.x (`o200k_base`; `o200k_harmony` only adds special tokens) | `Xenova/gpt-4o` | `7956d98f2a83b2751a98ea7136fdf7fe6cf54e69` | 200,000 |
| `gemma4` | Google Gemma 4, the closest public proxy for Gemini (whose tokenizer isn't published) | `google/gemma-4-31B-it` (same `tokenizer.json` as `gemma-4-26B-A4B-it`) | `842da3794eaa0b77d5f08bae87a17459d91ff475` | 262,144 |
| `qwen3.8` | Alibaba Qwen 3.8, the newest Qwen on the Hub with a `tokenizer.json` | `Qwen/Qwen3.8-27B` | `37561816e66b5b9153b1b64c10968c18c1e6f4a0` | 248,077 |
| `deepseek-v4` | DeepSeek V4 (same `tokenizer.json` as `DeepSeek-V4-Flash`) | `deepseek-ai/DeepSeek-V4-Pro-0813` | `72e1d3230f6c080a530b0a1d46f8eb4602340597` | 129,280 |

Not included:

- **Anthropic (Claude)**: Claude's tokenizer isn't public. The old Claude 1/2 tokenizer is not Claude's current one and is not used as a stand-in. Claude counts need Anthropic's token counting API: a later step, on a seeded sample.
- **Meta Llama 4, Mistral (Tekken), Moonshot Kimi**: left out of this first run to keep it small. Notes for adding them: `meta-llama/*` is gated (a login and accepted license), so it would need a faithful ungated copy such as `unsloth/Llama-4-Maverick-17B-128E-Instruct` (not verified against Meta's file, which can't be read without a login); `mistralai/Mistral-Large-4-1T-A52B` has a `tokenizer.json`; `moonshotai/Kimi-K3.1-Pro` ships only `tiktoken.model`, which tokenizers.js doesn't read.

### The documents as one stream

Every source is also measured as one file of all its documents: **JSON Lines** (minified JSON, a line feed after each) against a **haus stream** (minimised, each item followed by `,` and a line feed: spec §6, §11), and the plain haus stream. Bytes, and tokens of the whole text with every tokenizer (a stream tokenizes a little differently from its documents one by one, at the separators). For `gh-archive` this is the main comparison: events travel and are stored as streams.

### Compressed

Over the wire, JSON is usually compressed. `compress` (`size/src/compress.ts`) measures, for minified JSON, minimised haus and plain haus (and the pretty forms), the bytes after **gzip** (levels 6 and 9), **brotli** (quality 4, as for dynamic responses, and 11, as for static files) and **zstd** (level 3), with the runtime's `node:zlib` (Node 26; Bun and Deno have the same functions): each document compressed alone (the sum over documents: small documents compress badly) and all documents as one stream (JSON Lines, a haus stream), since a large stream compresses very differently. Ratios are haus / JSON.

### The exported corpus

Size and tokens are measured on the texts convert writes; speed is measured per language, and every language must read exactly the same documents. So `convert` exports each source's measured documents (only those that round-trip) as plain files, in convert's order (`size/src/export.ts`):

```
bench/.out/<source>/corpus/
  index.haus             { source, schema, documents: [{ id, root, file }] }, in order
  <source>.schema.haus   the schema (enums as tags); each document's `root` is a type of it
  <source>.schema.json   the same types as a JSON Schema of the documents' JSON (definitions/<root>), for JSON validators
  NNNN.haus              document NNNN, idiomatic haus, minimised (the wire form)
  NNNN.pretty.haus       the same, pretty
  NNNN.json              the same document, minified JSON (numbers as written in the source)
  all.haus               every document as one haus stream, minimised (each item followed by `,` and a line feed)
  all.json               every document as one JSON array, minified
```

Each file holds exactly the measured text (no newline added); `NNNN` is the document's position, so the names sort in index order. A later convert removes the files an earlier one wrote that it doesn't (a `--limit` run after a full one). The TypeScript speed step reads these files too, not `corpus.json`.

### Speed (TypeScript)

[tinybench](https://github.com/tinylibs/tinybench) 6.2.3, garbage collected before each task (Node and Deno with `--expose-gc`, Bun with `Bun.gc`), warm-up on, 2 s per task after 0.5 s of warm-up, each source on its own. Inputs are the wire forms, minified JSON and minimised haus (idiomatic):

| Task | JSON | haus |
|---|---|---|
| parse | `JSON.parse` | `parse` / `parseAll`: text → `Value` tree, no schema |
| typed | `JSON.parse`, then a validator of the same schema: Zod, Ajv, TypeBox ([below](#the-json-baselines-of-the-typed-tasks)) | `h.parse(schema, text)`: parse and decode with the document's schema (the corpus: `parseAll`, then `h.decode` each) |
| write | `JSON.stringify` of the parsed JS value | `stringify` / `format` of the `Value` tree, minimised and compact |
| write, typed | fast-json-stringify, compiled from the same schema, of the parsed JS value | `h.stringify(schema, value)` of the decoded value, minimised |

Each runs on the **corpus** (one text: a JSON array, a haus stream) and **per document** (every document on its own; the time is for all of them). The typed writers have no one call for a corpus of several types (GitHub's and Stripe's documents each have their own), so their corpus task writes each document and joins them (`[a,b]`, a haus stream). The report gives MB/s (against each format's own bytes: bytes read, or bytes written), µs per document, ops/s, mean, p75 and p99, how much faster or slower haus is than the plain JSON task of the same input ("2.8× slower", "1.4× faster", "≈ equal" within 5%; against `JSON.parse` for parse and typed, `JSON.stringify` for write; the results files keep the times), and a table of haus's typed tasks against each JSON task that checks or writes with the same schema.

Before timing, each pair is checked once: the haus text parses to a value that writes back to the same text, the typed decode succeeds, the haus stream reads as the same values as the documents (and is their minimised stream; `all.json` is their array), and `JSON.parse` → `JSON.stringify` gives the same text (where it doesn't, because a number can't be held exactly in a JS number, the count is reported). The JSON baselines: every validator accepts every document; each rejects every mutated document ([below](#the-json-baselines-of-the-typed-tasks)); fast-json-stringify's text is JSON of the value Zod gives (the members the schema lists); the typed haus write reads back as the same values. Every output is consumed into a checksum that is recorded. The machine, OS and runtime version are recorded in the results (`speed-typescript.json`, with the baselines' versions and checks under `typedBaselines`).

#### The JSON baselines of the typed tasks

haus's typed parse checks the document against its schema while it reads it. `JSON.parse` checks nothing but the syntax, so the fair JSON counterpart is `JSON.parse` followed by a validator of the same schema. The validators are built from **the same types** the haus schema is generated from: convert writes them as a JSON Schema (draft-07) of the documents' JSON, `corpus/<source>.schema.json` (`size/src/jsonschema.ts`), through the JSON mapping convert reads each source with (enums as their JSON strings, `null` for `Maybe`, a discriminated union's tag as its member, the unions told apart by keys, the per-source rules of `sources.haus`):

| haus (as convert maps it from JSON) | JSON Schema | Zod 4 |
|---|---|---|
| `String`, `Bool`, `Float64` | `type: string`, `boolean`, `number` | `z.string()`, `z.boolean()`, `z.number()` |
| `Int` | `type: integer` | `z.int()` |
| `Instant`, `Date` (std/time) | `type: string`, `format: date-time`, `date` | `z.iso.datetime({ offset: true })`, `z.iso.date()` |
| an enum | `enum` of the JSON strings | `z.enum` |
| `Maybe T` | `T` or `null` (`type: [t, "null"]`, or `anyOf [null, T]`) | `.nullable()` |
| `Array T`, `Map V` | `items`, `additionalProperties` | `z.array`, `z.record(z.string(), …)` |
| a record (open, as haus's are here), `field?` | `properties`, `required`; other members allowed | `z.object` (other members allowed and dropped, as haus's decoder drops them), `.optional()` |
| a variant by a member (`kind`, `type`, an OpenAPI discriminator) | `oneOf`, the member a `const` in each branch, and Ajv's `discriminator` keyword | `z.discriminatedUnion` |
| a variant by required keys (Vega-Lite's specs, …) | `oneOf [{ required: keys }…]` (exactly one case's keys, as convert's reader asks) and `allOf [{ if: { required: keys }, then: case }…]` | `z.union` of the cases, each requiring its keys, and a check that exactly one case's keys are there |
| `Any` | `{}` | `z.unknown()` |

- **Zod** 4.6.7: the JSON Schema translated to Zod (`speed/ts/validators.ts`, which reads exactly the subset `jsonschema.ts` writes); `schema.parse(value)`, which builds a new value (members the schema doesn't list dropped).
- **Ajv** 8.20.0 with **ajv-formats** 3.0.1 (`date-time`, `date`, full mode): the JSON Schema as it is, one compiled validator per document type, `discriminator: true`; it only checks (no new value).
- **TypeBox** 1.4.4 (`typebox/schema`, `Schema.Compile`): the JSON Schema as it is, with its own formats; it only checks. It doesn't know Ajv's `discriminator`, so it evaluates the `oneOf` of a discriminated variant as JSON Schema says (every branch, exactly one must match).
- **fast-json-stringify** 7.3.1: compiled from the JSON Schema, for writing: records write the members they list (other members are dropped, as in the decoded value haus writes), in the schema's order; a variant by keys is an `anyOf` of its cases. For `anyOf`/`oneOf` (nullable references, unions) it picks the branch at run time with Ajv, part of its cost. It can't build Vega-Lite's root type (its unions told apart by keys refer back to themselves, and building recurses without end: "Maximum call stack size exceeded"), so for `TopLevelSpec` every union told apart by keys is written as `{}`: JSON.stringify of that value, all its members (recorded as `jsonWriterKeyedAsAny`).

All five are dependencies of `bench/` pinned exactly (in `bench/package.json` and `typescript/pnpm-lock.yaml`), each published at least two weeks before it was added.

**The spot check.** Before timing, mutated documents are made from the corpus (`speed/ts/mutate.ts`), up to 5 of each kind, at places the JSON Schema types, where convert's reader (`toHaus`) rejects them too, so haus's typed parse would: a typed value of another JSON type (a string replaced by `12345`, a number, boolean, object or array by `"x"`), a required member removed, an enum value the enum doesn't list, a date-time or date that isn't one. Zod, Ajv and TypeBox must reject every one (the counts are in `typedBaselines.rejected`; a source without enums or dates has none of that kind).

**What they don't check the same way** (none of these occur in the corpora: every validator accepts every document, and haus decodes every one):

| | haus (`h.parse`) | JSON.parse + validator |
|---|---|---|
| a key twice in an object | rejected | `JSON.parse` keeps the last; the validator never sees the first |
| `Int` | any size (a `bigint`); `1.0` and `1e3` rejected | a JS number: Ajv's and TypeBox's `integer` accept `1.0`, `1e3` and integers beyond 2⁵³ (rounded); `z.int()` accepts `1.0` and `1e3`, rejects integers beyond 2⁵³ |
| `Instant` (`date-time`) | `T` and `Z` upper case, seconds required, 1–9 fraction digits, no leap second (`:60`), not `-00:00`, the day must exist | ajv-formats: also `t`, `z`, a space for `T`, `:60`, `-00:00`, any number of fraction digits; TypeBox: the same but the space; Zod: also `-00:00` and any number of fraction digits |
| what comes out | typed values: `bigint`s, `Maybe` as `{ _tag }`, maps as `ReadonlyMap`, variants with `_tag` | Zod: a new plain object, members not listed dropped; Ajv, TypeBox: nothing (the parsed value, checked), less work |
| limits | depth, sizes, number lengths (haus's defaults) | none |

On the writing side, `h.stringify` checks the value against the schema while it writes it; fast-json-stringify doesn't (it writes what it is given, and truncates a non-integer where the schema says `integer`). `JSON.stringify` writes every member; the typed writers only the schema's, so their text is another (counted: `typedWriteOtherText`, `jsonWriterOtherText`; member order is the schema's), and MB/s is of the bytes each writes.

### Speed (Rust)

`bench/speed/rust/`, a crate of its own (`haus-bench-speed`, `publish = false`, its own `[workspace]`, so the `rust/` workspace and its CI don't build it), with path dependencies on `rust/haus` and `rust/haus-schema`. [criterion](https://github.com/criterion-rs/criterion.rs) 0.8.2 and `serde_json` 1.0.154, pinned exactly; `cargo bench` builds with the release profile. The same tasks as TypeScript, on the same files:

| Task | JSON | haus |
|---|---|---|
| parse | `serde_json::from_str::<serde_json::Value>` | `haus::parse`: text → `haus::Value`, no schema |
| typed | | `haus::parse` + `haus_schema::Schema::decode(root, &value)`: the runtime decoder (spec §15) with the document's type |
| write | `serde_json::to_string(&Value)` | `haus::to_string_minimised` (a stream: each value's, followed by `,` and a line feed) and `haus::to_string` (compact) |

Each on the corpus and per document, as in TypeScript; bytes are the same as TypeScript's. Criterion: flat sampling (equal batches: the corpus tasks take tens of milliseconds, too long for its linear sampling), 50 samples, 3 s per task after 1 s of warm-up; the mean is criterion's estimate, p75 and p99 are over the samples (each the mean time of a batch of calls, not of one call as in tinybench, so they are narrower). Criterion keeps its samples in `bench/speed/rust/target/criterion/`, and its console output compares a run with the one before.

Why criterion, not divan: its samples are saved as files (`sample.json`, `estimates.json`), which turn into the shared results format without parsing console output; divan (0.1) prints its results only. Divan counts allocations, which this benchmark doesn't report yet. Both work with CodSpeed, if that is used for regression tracking later.

The checks before timing are TypeScript's, in Rust: every haus document parses to a value that `to_string_minimised` writes back as the same text, its pretty text reads as the same value, it decodes with its type, `all.haus` reads as the documents' values and is what `to_string_minimised` writes for them, and serde_json reads every JSON document and `all.json`. serde_json's `Value` (default features) sorts members and holds numbers as `f64`/`i64`/`u64`; the results count the documents it writes back as another document by haus's equality (exact numbers, member order aside), where TypeScript counts the texts `JSON.stringify` changes. Results: `speed-rust.json`, the same shape as `speed-typescript.json` (`lang`, `harness`, `machine` with the compiler version, `options`, `rows`).

`typed` uses the runtime decoder (`haus_schema`), a `Value` → `Value` decode that checks every rule of the schema. It has no JSON counterpart here: serde_json into typed structs would need Rust types for the seven schemas (and serde attributes for each source's JSON mapping: enum strings, discriminators, the keyed unions). Types generated by `haus-fmt-build` against serde-derived structs are still to do.

### Speed (Go)

`bench/speed/go/`, a module of its own (`github.com/betalyra/haus-fmt/bench/speed/go`, `go 1.26`, a `replace` to `../../../go`, so `go/`'s module and its CI don't build it). Its dependencies besides `go/`: [goccy/go-json](https://github.com/goccy/go-json) **v0.12.0** (2026-10-29), pinned in `go.mod` and `go.sum`, for the benchmark only (`go/` stays standard library only). The same tasks as TypeScript and Rust, on the same files, with two JSON libraries: encoding/json (Go 1.27's, whose v1 API runs on json/v2's implementation) and goccy/go-json, the most established fast drop-in replacement that builds with Go 1.27 (sonic is faster on amd64 but tracks each Go release's runtime; `encoding/json/v2` is what encoding/json already runs on):

| Task | JSON | haus |
|---|---|---|
| parse | `Unmarshal` into `any`: encoding/json (the baseline of "vs JSON"), go-json | `haus.Parse` (per document), `haus.ParseAll` (the corpus): text → `haus.Value`, no schema |
| typed | `Unmarshal` into the document's root type, Go types generated from the source's JSON Schema ([below](#the-go-types-of-the-typed-tasks)): encoding/json, go-json (per document) | `schema.Type.Parse` with the document's type (looked up once): `haus.Parse` and the runtime decoder (spec §15), `Type.Decode`; the corpus: `haus.ParseAll` + `Type.Decode` |
| write | `Marshal` of the `any` value: encoding/json (the baseline), go-json | `haus.FormatValue` minimised and compact, `haus.FormatValues` minimised (the corpus as a stream) |
| write, typed | `Marshal` of the Go types' values: encoding/json, go-json (per document) | `schema.Type.Format` minimised, of the decoded value (per document): `Type.Encode` (checks the value against the type) + `haus.FormatValue`, in one pass |

Each on the corpus and per document (the typed JSON tasks per document only: GitHub's and Stripe's corpora mix root types). Bytes are those of the text read, as in the other languages, or written: `FormatValue` writes a file, so each document's text and a line feed; `Marshal` escapes `<`, `>` and `&` and sorts a map's members, so its text is other than `all.json`; the Go types write the members the schema lists, in its order. The tasks are `testing.B` benchmarks (`b.Loop`), `BenchmarkSpeed/<source>/<task>`: `go test -bench .` runs them, with `-benchmem` and `-count` for benchstat. `cmd/speed` runs each with `testing.Benchmark`: once untimed (for the checksum), 1 s of warm-up, then 20 runs of 150 ms, each run one sample (the mean of its calls, as criterion's samples are); the mean is over all calls of all samples, p75 and p99 over the samples. `testing` collects garbage before each run (`gc: true`) and counts allocations, which the results keep (`allocs`, `alloc_bytes` per iteration) and the report shows per document.

The checks before timing, in Go: every haus document parses to a value that `FormatValue` (minimised) writes back as the same text (and a line feed), its pretty text reads as a value written the same way, it decodes with its type, `all.haus` reads as the documents' values and is what `FormatValues` writes for them, and encoding/json and go-json read every JSON document and `all.json`. `jsonNotStable` counts the documents encoding/json writes back through `any` as another document by haus's equality (numbers become `float64`; it sorts members, which isn't counted). The typed tasks: the typed haus write reads back as the same values; **both libraries decode every document into the Go types** (no document of any source is rejected), and their typed round trip (decode, encode) gives the members the schema lists with the same values, compared by the schema (numbers by value, a date-time by its instant), counting what the Go types change: numbers float64 rounds (none), date-times time.Time respells (`+00:00` → `Z`, trailing zeros of a fraction: 4 GitHub documents, 5 GH Archive events), optional members that are null and so left out (below). Then the mutated documents of TypeScript's spot check (`mutate.go`, the same four kinds as `speed/ts/mutate.ts`, up to 5 of each), each of which haus's typed parse rejects: the results count those every Go baseline rejects. Results: `speed-go.json`, the shape of the others (`lang: "go"`, the Go version as `machine.runtime`), with `typedBaselines` (versions, `mutated` and `rejected` by kind, `roundTrip` per library).

#### The Go types of the typed tasks

`cmd/jsontypes` (`go generate` in `bench/speed/go/`, after convert) writes Go types from `corpus/<source>.schema.json`, the JSON Schema TypeScript's validators are built from, as a Go code generator for JSON Schema would: one package per source and library under `jsontypes/gen/` (git-ignored, a few seconds; GitHub's and Stripe's are about 0.5 MB of Go each), whose `init` registers the root types; `jsontypes_gen.go` (git-ignored) imports them, and `cmd/speed` stops with a message when they are missing or were generated from another schema (by its SHA-256).

| haus (as convert maps it from JSON) | JSON Schema | Go type |
|---|---|---|
| `String`, `Bool`, `Float64` | `type: string`, `boolean`, `number` | `string`, `bool`, `float64` |
| `Int` | `type: integer` | `int64` |
| `Instant`, `Date` (std/time) | `format: date-time`, `date` | `time.Time` (its `UnmarshalJSON` checks RFC 3339); `date`, a string checked with `time.Parse(time.DateOnly)` |
| an enum | `enum` of the JSON strings | a string type (the values aren't checked) |
| `Maybe T` | `T` or `null` | `*T`, or `T` where nil is its null (a slice, a map, `any`) |
| `Array T`, `Map V` | `items`, `additionalProperties` | `[]T`, `map[string]V` |
| a record, `field?` | `properties`, `required` | a struct, members by tag; an optional member `*T` (or `T` where nil is its null) with `omitzero`; members it doesn't list ignored |
| a variant by a member (`kind`, `type`, an OpenAPI discriminator) | `oneOf` with a `const` member, `discriminator` | a struct holding one of its case structs (an interface), with `UnmarshalJSON` (`Unmarshal` into a struct of the member alone, then into the case) and `MarshalJSON` (the case) |
| a variant by required keys (Vega-Lite's specs, …) | `oneOf [{ required }…]`, `allOf [{ if, then }…]` | the same, the case picked by which of the keys are there (exactly one case's, as convert's reader asks; a probe struct of `seen` fields); a case struct embeds its payload's type, so its members are the case's |
| `Any` | `{}` | `any` (`map[string]any`, `float64`, …) |

A struct that would hold itself by value gets a pointer there. The variants' methods call their package's library (so go-json's types never fall back to encoding/json), and each level of a variant reads its object twice more (the probe, then the case), what any Go code pays for a union with these libraries; Vega-Lite's nested specs, GH Archive's events and Kubernetes' manifests are variants.

**What they don't check the same way.** The spot check counts, per kind, the mutated documents every Go baseline rejects (the two libraries reject the same ones); haus's typed parse rejects all of them:

| Source | type | missing | enum | format |
|---|---:|---:|---:|---:|
| `github-rest` | 5 of 5 | 0 of 5 | 0 of 5 | 5 of 5 |
| `vega-lite` | 5 of 5 | 1 of 5 | 0 of 5 | |
| `kubernetes` | 5 of 5 | 5 of 5 | | |
| `stripe` | 5 of 5 | 0 of 5 | 0 of 5 | |
| `gh-archive` | 5 of 5 | 5 of 5 | 0 of 5 | 5 of 5 |
| `geojson` | 5 of 5 | 0 of 5 | 0 of 5 | |

(A missing member is rejected only where it is a variant's member or one of its keys: Kubernetes' `kind`, GH Archive's `type`.)

| | haus (`Type.Parse`: `Parse` + `Type.Decode`) | encoding/json, go-json into the Go types |
|---|---|---|
| a required member missing | rejected | accepted, the field's zero value (written back as `0`, `""`, `null`), but where it tells a variant's case |
| an enum value the enum doesn't list | rejected | accepted (a string) |
| a key twice in an object | rejected | accepted, the last one wins |
| a member's name | exactly | `"ID"` fills the field of `id` too (both match names without case where no field has the exact name) |
| `Int` | any size; `1.0` and `1e3` rejected | `int64`: `1.0`, `1e3` and integers beyond ±2⁶³ rejected |
| `Float64` | the number as written | `float64` (no document's number is rounded here) |
| `Instant` (`date-time`) | `T` and `Z` upper case, seconds required, 1–9 fraction digits, no leap second (`:60`), not `-00:00`, the day must exist | `time.Time`: the same, but `-00:00` and more than 9 fraction digits (truncated) accepted |
| `Maybe` in an optional member (`field?: Maybe T`) | absent and `None` are two values | both are nil: a `null` member is left out when written back (54 GitHub documents, 35 Vega-Lite, 112 Stripe, 720 GH Archive) |
| invalid UTF-8 in a string | rejected | replaced by U+FFFD |
| what comes out | a `haus.Value` tree, checked, numbers as their text (the Go binding has no generated types: a program maps it to its own) | Go structs of the schema's types, ready to use; `any` for `Any` (`float64` numbers) |
| limits | depth, sizes, number lengths (haus's defaults) | a depth limit (encoding/json: 10,000) |

On the writing side, `Type.Format` checks the value against the type (and for cycles, invalid UTF-8, shared nodes) as it writes it, the checks of `Type.Encode` and `FormatValue`; `Marshal` writes what the structs hold, checking nothing of the schema.

### Speed (Python)

`bench/speed/py/`, a uv project of its own (`haus-bench-speed`, CPython 3.14, outside `python/`, so the binding's checks and CI don't see it), with the binding `python/` as an editable path dependency and the baselines pinned exactly, each released at least two weeks before it was added (`exclude-newer` in `pyproject.toml`): **orjson** 3.13.0, **pydantic** 2.14.3 (pydantic-core 2.50.4), **msgspec** 0.22.0. The binding itself still has no dependencies. The same tasks as the other languages, on the same files, and the typed tasks against JSON with a schema as in TypeScript:

| Task | JSON | haus |
|---|---|---|
| parse | `json.loads`, `orjson.loads` (into `dict`, `list`, …) | `haus.parse` (per document), `haus.parse_all` (the corpus): text → `haus.Value`, no schema |
| typed | pydantic `TypeAdapter(T).validate_json(text, strict=True)`, msgspec `msgspec.json.Decoder(T).decode` (per document) | `SchemaType.parse` (per document; the corpus: `parse_all`, then `SchemaType.decode` each) |
| write | `json.dumps` (minified, characters as they are), `orjson.dumps` of the parsed value | `haus.canonical` of the parsed value; the corpus as a stream (each followed by `,` and a line feed) |
| write, typed | pydantic `dump_json(by_alias=True, exclude_unset=True)`, msgspec `Encoder.encode` of the values they decoded | `SchemaType.canonical` of the decoded value |

**The Python binding has no compact or minimised writer yet** (its README: the formatter is on its way), so haus's write is the canonical form (spec §12): minimised, with keys sorted and numbers normalized. That is a little more work than minimised (sorting), and the report labels it `write canonical`.

The JSON libraries read bytes (`json.loads` decodes them itself), haus reads `str` (its API: `haus.parse_bytes` decodes first); bytes are those of each format's text. Timing (`harness.py`): each task runs once untimed (its output's size goes into the checksum), garbage collected, then 0.5 s of warm-up and 10 samples in 3 s, each sample one batch of equal size (at least one call), the mean of its calls, as Go's and criterion's samples are; the mean is over all calls, p75 and p99 over the samples. GC stays on while timing.

**The typed baselines** (`models.py`) are generated from `corpus/<source>.schema.json`, the JSON Schema TypeScript builds Zod and Ajv from, as Python source run as a module of its own (recursive types are plain forward references):

| JSON Schema (jsonschema.ts's subset) | pydantic v2 | msgspec |
|---|---|---|
| `string`, `integer`, `number`, `boolean` | `str`, `int`, `float`, `bool`, validated with `strict=True` (no `"1"` for an `int`, no `1.0` either) | the same (msgspec is strict by default) |
| `format: date-time`, `date` | `AwareDatetime`, `date` | `datetime` with `Meta(tz=True)`, `date` |
| `enum` | `Literal[…]` | `Literal[…]` |
| `T` or `null` | `T \| None` | `T \| None` |
| `items`, `additionalProperties` | `list[T]`, `dict[str, T]` | the same |
| a record (open) | a `BaseModel` (members it doesn't list ignored); `field?` defaults to `None` and is written with `exclude_unset` | a `Struct` (unknown members ignored); `field?` defaults to `UNSET`, never written |
| a variant by a member | `Annotated[A \| B, Field(discriminator=member)]`, the member a `Literal` in each case | tagged Structs (`tag_field` the member) |
| a variant by keys | `Annotated[Union[…], Discriminator(f)]`: `f` picks the one case whose keys are all there | msgspec has no such unions: a wrapper type that `dec_hook` builds with `msgspec.convert` of the one case whose keys are all there (its subtree is read as plain JSON first) |
| `{}` | `Any` | `Any` |

Before timing, the checks of the other languages (every haus document decodes, its pretty text reads as the same value, `all.haus` reads as the documents), and of the baselines: pydantic and msgspec accept every document, their typed writes read back as the same values, and both reject every mutated document (`mutate.py`, TypeScript's mutations: a typed value of another JSON type, a required member removed, an enum value the enum doesn't list, a date that isn't one); the counts are in `typedBaselines`. Where they differ from haus's typed parse (none of it occurs in the corpora):

| | haus (`SchemaType.parse`) | pydantic (strict) | msgspec |
|---|---|---|---|
| a key twice in an object | rejected | the last one wins | the last one wins |
| `Int` | any size; `1.0` and `1e3` rejected | the same | the same |
| `Instant` (`date-time`) | `T` and `Z` upper case, seconds required, 1–9 fraction digits, no leap second (`:60`), not `-00:00` | also a space or `t` for `T`, `z`, `-00:00`, any number of fraction digits, no seconds | the same as pydantic, but seconds required |
| a variant by a member with one case | the member is required | the member is required (a `Literal`) | the tag may be missing (a tagged Struct read alone) |
| what comes out | dicts, tuples, `Tagged`, `Some`, the numbers' exact text for `Decimal` | model instances | Struct instances (the variants by keys inside a wrapper) |
| limits | depth, sizes, number lengths, a step budget (haus's defaults) | none | none |

### Speed (JVM)

`bench/speed/jvm/`, a Gradle build of its own (`haus-bench-speed-jvm`, outside `jvm/`, so `jvm/`'s build and its CI don't build it), with the binding from the checkout through a composite build (`includeBuild("../../../jvm")`: `org.haus-fmt:haus` is `jvm/`'s `:haus`). [JMH](https://github.com/openjdk/jmh) 1.37 (`jmh-core` and its annotation processor, no Gradle plugin) and [Jackson](https://github.com/FasterXML/jackson-databind) 2.20.1 (`jackson-databind`), pinned exactly and used only here; the bench code is Java 17. The same tasks as the other languages, on the same files, and the canonical form:

| Task | JSON | haus |
|---|---|---|
| parse | `ObjectMapper.readTree` (a `JsonNode` tree) | `Haus.parse` (per document), `Haus.parseAll` (the corpus): bytes → `Value`, no schema |
| typed | (the plain parse) | `Haus.parse` + `SchemaType.decode` with the document's type (per document), `Haus.parseAll` + `SchemaType.decode` of each (the corpus) |
| write | `ObjectMapper.writeValueAsString` of the tree | `Haus.write` minimised and compact, `Haus.writeAll` minimised (the corpus as a stream) |
| write, typed | | `SchemaType.encode` of the decoded value (the check of a value built in code) + `Haus.write` minimised (per document) |
| write, canonical | `writeValueAsString` with `JsonNodeFeature.WRITE_PROPERTIES_SORTED` (every object's members sorted by name) | `Haus.canonical` (spec §12; per document) |

Parse and write on the corpus and per document, the others per document. The typed tasks have no JSON counterpart, as in Go and Rust: Jackson's databind would need Java types for the seven schemas, so their baseline is the plain parse (and write); `SchemaType.decode` returns a `Value`, as Go's `Type.Decode` does (the JVM's typed codecs, `HausCodec`, build records on top of it). The canonical form is in the write group, as in Python: its baseline is the plain write, and Jackson's sorted writer is a JSON row beside it. Both read the files' bytes and write a `String`; bytes are those of the text read, or the UTF-8 size of the text written (`Haus.write` writes a file: each document's text and a line feed). Jackson is used as it comes (`new ObjectMapper()`): numbers with a fraction or exponent become `double`, integers `int`, `long` or `BigInteger`. JSON has no canonical form of its own; the nearest counterpart is Jackson writing members sorted, which is less work than haus's canonical form: it sorts by UTF-16 code units (haus by UTF-8 bytes: the same order, except between characters beyond U+FFFF and those from U+E000 to U+FFFF) and writes numbers as it holds them, where haus normalizes every number's text.

Timing: JMH, average time, a fork per task with a fixed heap (`-Xms2g -Xmx2g`, the default collector), garbage collected between iterations (`gc: true`), the outputs consumed by JMH's `Blackhole`. A run is one round by default (`HAUS_BENCH_ROUNDS` for more); each round runs every task in order, a JSON task and then its haus counterparts, each in a fork of its own, so the pairs follow each other closely. A fork warms up for 4 iterations of 500 ms and measures 6 of 500 ms (5 s of timing per task, about the other languages' budget); every measured iteration is one sample (the mean of its calls), so a row has 6 per round. The mean is JMH's score over all of them, p75 and p99 are over the samples, and bytes allocated per iteration come from JMH's gc profiler (`gc.alloc.rate.norm`; the number of allocations isn't counted). Besides the results file, the terminal shows each haus task against its baseline: with several rounds, the median of the rounds' time ratios and their range. Most of a fork's time is starting it and reading the corpus (each task's bytes are only computed by the runner, not in the forks).

The checks before timing, in Java: every haus document parses to a value that `Haus.write` (minimised) writes back as the same text (and a line feed), its pretty text reads as a value written the same way, its canonical form reads back as the same value and the same form, it decodes with its type (`<source>.schema.haus`, the document's root) and the typed write reads back as the decoded value, which decodes to itself, `all.haus` reads as the documents' values and is what `Haus.writeAll` writes for them; Jackson reads every JSON document and `all.json` (an array of the same trees), and its sorted writer writes the same tree with every object's members in order. `jsonNotStable` counts the documents Jackson writes back through its tree as another document by haus's equality (`HausJson.importJson` of both texts: exact numbers, member order aside). Each task runs once untimed, and its output's size goes into the checksum. Results: `speed-jvm.json`, the shape of the others (`lang: "jvm"`, the JDK as `machine.runtime`).

### Speed (Zig)

`bench/speed/zig/`, a Zig package of its own (`haus_bench_speed`, outside `zig/`'s build, so `zig/`'s CI doesn't build it), with the binding as a path dependency (`.haus = .{ .path = "../../../zig" }`). No dependencies besides the binding: the JSON baseline is the standard library's `std.json` (Zig 0.17.1), and the harness is a timer of its own (Zig has no benchmark library in its standard library). `zig build run` builds it with `-Doptimize=fast` (ReleaseFast) unless asked otherwise. The same tasks as the other languages, on the same files:

| Task | JSON | haus |
|---|---|---|
| parse | `std.json.parseFromSlice(std.json.Value, …)` | `haus.parse` (per document), `haus.parseAll` (the corpus): text → `haus.Value`, no schema |
| typed | (the plain parse) | `haus.decoding.decodeText` with the document's type (parse and decode, per document), `haus.parseAll` + `haus.decoding.decode` of each (the corpus) |
| write | `std.json.Stringify.valueAlloc` of the `std.json.Value` | `haus.stringify` minimised and compact, `haus.stringifyAll` minimised (the corpus as a stream) |
| write, typed | | `haus.decoding.encode` of the decoded value (the check of a value built in code) + `haus.stringify` minimised (per document) |

Parse and write on the corpus and per document, the typed tasks as listed. The typed tasks have no JSON counterpart, as in Rust and on the JVM: `std.json` into Zig structs would need Zig types for the six schemas (and the sources' JSON mappings: enum strings, discriminators, the keyed unions), so their baseline is the plain parse (and write). Both libraries allocate with `std.heap.smp_allocator`; each parse goes into an arena that is freed before the next call (`std.json`'s `Parsed`, haus's `Parsed`; the typed tasks an arena per document). `std.json` keeps strings without escapes as slices of the input and numbers as `i64`/`f64` (others as text); haus copies every string into its arena (a `Value` doesn't refer to the text it was read from) and keeps every number's text. `std.json`'s writer writes a `Value` as it is; haus's writers check the value first (spec §11, "Values built in code": numbers normalized, strings UTF-8, tags, duplicate keys, every limit).

Timing: per task, warm-up for `warmup_ms`, then 30 samples (10 with `HAUS_BENCH_QUICK`), each a batch of equal size, sized from the warm-up so that all samples take about `time_ms`; the mean is the total time over the total calls, p75 and p99 are over the samples (each the mean of its batch). Every output's size goes through `std.mem.doNotOptimizeAway` and, once untimed, into the checksum. The checks before timing are Rust's, in Zig: every haus document parses to a value that `stringify` (minimised) writes back as the same text, its pretty text reads as the same value (`haus.equals`), it decodes with its type and the typed write reads back and decodes, `all.haus` reads as the documents' values and is what `stringifyAll` writes for them; `std.json` reads every JSON document and `all.json`. `jsonNotStable` counts the documents `std.json` writes back through its `Value` as another document by haus's equality (`haus.json.importJson` of both texts: exact numbers, member order aside). Results: `speed-zig.json`, the shape of the others (`lang: "zig"`, `zig 0.17.1 (fast)` as `machine.runtime`).

**`gh-archive` is not measured in Zig**: its documents are public GitHub events with user names in them, and the benchmark's corpora are to have an open-source licence and no personal data. The runner leaves it out of the default sources and refuses it in `HAUS_BENCH_SOURCES`.

### Speed (Swift)

`bench/speed/swift/`, a package of its own, which takes the binding through the repository's root `Package.swift`, as SwiftPM users do. No other dependencies: the JSON baseline is Foundation, the timer `ContinuousClock`. The checks before the timing, the tasks and the samples are [Zig's](#speed-zig):

| Task | JSON | haus |
|---|---|---|
| parse | `JSONSerialization.jsonObject(with: Data)` | `parse` (per document), `parseAll` (the corpus): `String` → `HausValue`, no schema |
| typed | (the plain parse) | `parse` + `SchemaType.decode` with the document's type (per document), `parseAll` + `SchemaType.decode` of each (the corpus): a `DecodedValue` |
| typed, Swift types | `JSONDecoder.decode` (per document) | `parse` + `SchemaType.decode(T.self, from:)` into the same types (per document) |
| write | `JSONSerialization.data(withJSONObject:)`, with `/` as it is | `stringify` minimised and compact, `stringifyAll` minimised (the corpus as a stream) |
| write, typed | | `SchemaType.encode` of the decoded value + `stringify` minimised (per document) |
| write, Swift types | `JSONEncoder.encode`, with `/` as it is (per document) | `SchemaType.stringify` minimised of the same types (per document) |

Most Swift programs read JSON with `Codable`, into types of their own, so the rows with the Swift types are the comparison for them; `JSONSerialization` is the one for values without a type. In the report, "vs JSON" of every row is against `JSONSerialization`: compare the Swift types' rows with each other. `JSONSerialization` gives `NSNumber`s (a number with a fraction is a `Double`), where haus keeps every number's text. Foundation on Linux (swift-foundation) isn't macOS's: compare the two systems' numbers with care (`machine.runtime` says which one it was).

#### The Swift types

`gen.ts` writes them from `corpus/<source>.schema.json`, the JSON Schema that Go's and Python's types are generated from (git-ignored, under `Sources/haus-bench-speed/gen/`; GitHub's are 0.8 MB of Swift). One set of types reads and writes both formats:

| haus (as convert maps it from JSON) | JSON Schema | Swift type |
|---|---|---|
| `String`, `Bool`, `Float64`, `Int` | `type: string`, `boolean`, `number`, `integer` | `String`, `Bool`, `Double`, `Int` |
| `Instant`, `Date` (std/time) | `format: date-time`, `date` | the text: `HausInstant`, `HausDate` from haus, a `String` from JSON. JSONDecoder's date strategies aren't used, which is less work for it: it doesn't check the text |
| an enum | `enum` of the JSON strings | an enum with the JSON strings as raw values; where a tag is spelled otherwise (`in_progress`, `InProgress`), haus's side reads the tags |
| `Maybe T`, `field?` | `T` or `null`, not in `required` | `T?` |
| `Array T`, `Map V`, a record | `items`, `additionalProperties`, `properties` | `[T]`, `[String: V]`, a struct with Swift's own `Codable` conformance |
| a variant by a member | `oneOf` with a `const` member | an enum of the cases' structs. From haus it is read as Swift's own conformance does; from JSON the member first, then the object again as the case's struct, as Swift programs do it |
| `Any` | `{}` | a `HausValue` from haus. Foundation has no such type: from JSON the usual recursive enum, which tries the types in turn |

The conformances that differ tell the formats apart by whether the coder's `userInfo` is empty (haus's is). One `JSONDecoder` and one `JSONEncoder` serve every document, without a date, data or key strategy. GeoJSON's properties are `Map Any`, so its typed rows measure that enum as much as its numbers. A union told apart by its keys (Vega-Lite's specs) has no Swift type here: such a source is measured without these rows, and `gen.ts` prints why.

Before timing, every document is read into the Swift types from both formats. The two values are the same, and the document's own (what the schema decodes without Swift types), and what each side writes reads back as the same value. They are compared as the haus values the schema makes of them, numbers by their `Double`. An optional field that is `null` (`None`) is nil, as a missing one is, and is left out when written (54 GitHub documents, as in Go). JSONEncoder leaves out a required field that is nil too, where haus writes `None`.

JSONDecoder checks the types, required members and enum values. It doesn't check dates and doesn't reject a key that is there twice, both of which haus does.

### Speed (OCaml)

`ocaml/bench/`, in the binding's dune project, since dune only builds what is below its root (and follows no links out of it). `dune build` leaves it out: only `dune build bench/speed.exe` needs Yojson. The JSON baseline is [Yojson](https://github.com/ocaml-community/yojson) (`Yojson.Safe`), a dependency of the benchmark only. The checks, the tasks and the samples are [Zig's](#speed-zig):

| Task | JSON | haus |
|---|---|---|
| parse | `Yojson.Safe.from_string` | `Parser.parse` (per document), `Parser.parse_all` (the corpus) |
| typed | (the plain parse) | `Parser.parse` + `Decode.decode_value` with the document's type (per document), `Parser.parse_all` + `Decode.decode_value` of each (the corpus) |
| write | `Yojson.Safe.to_string` | `Layout.write` minimised and compact, `Layout.write_all` minimised (the corpus as a stream) |
| write, typed | | `Decode.encode` of the decoded value + `Layout.write` minimised (per document) |

There is no typed JSON task: `ppx_deriving_yojson` would need OCaml types for each schema. The heap is compacted before each task, and the collector runs as it does while timing. The binding reads no JSON, so `jsonNotStable` compares Yojson's texts as haus values built from `Yojson.Raw`, which keeps each number's text.

### Speed (Roc)

`bench/speed/roc/`, an app of its own on basic-cli. Roc's builtin `Json` reads JSON into the types of a program and has no type for any JSON, so there is nothing fair to compare `Value.parse` with: the haus tasks stand alone, in MB/s and µs per document (the package's own `JsonValue` isn't used as a baseline, as it is haus code too).

| Task | haus |
|---|---|
| parse | `Value.parse` (per document), `Value.parse_all` (the corpus) |
| typed | `Decode.one` with the type's generated decoder (per document), `Value.parse_all` + the decoder of each (the corpus) |
| write | `Encode.minimised` and `Encode.to_str` (compact), `Encode.stream_minimised` (the corpus) |
| write, typed | the type's generated encoder + `Encode.minimised` (per document) |

Roc loads no schema at run time. `gen.ts` generates the decoders of each source's schema with `haus-gen roc` before the build, and a module that picks one by the number of the document's type. The typed tasks give Roc records and tags, as Rust's generated types would, not a generic decoded value. **`github-rest` has no typed tasks**: `haus-gen roc` refuses its schema (two types would get the same Roc name). The other sources that the server measures, `kubernetes` and `geojson`, have one type each.

**`gh-archive` is not measured** in these three languages, for the reason given for Zig.

## Caveats

- **Examples, not traffic.** GitHub's and Stripe's documents are hand-written examples, small (a few hundred bytes to a few KB) and heavy in URLs and ids, which neither format can shorten; Vega-Lite's and Kubernetes' are examples too. Only `gh-archive` is traffic, and one hour of it. Tabular data is still to come (plan §4.1).
- **Six sources, from 173 to 2,027 documents**, each reported on its own, never averaged together, not even within a category: enough for a first number per category, not "on average".
- **The schema decides the haus form.** A nullable field is `Maybe T`, so every present value is written `Some(…)` (in GitHub's corpus 1,110 times, about 6.7 KB; Stripe has 2,703 nullable types), dates are `Instant("…")` (703 times in GitHub's), and a union of records told apart by keys writes a tag JSON doesn't (Vega-Lite). These are what a schema author following the source's description writes; they cost bytes and tokens that the plain form doesn't pay, which is why plain haus is often smaller than idiomatic haus. Where the schema removes something JSON writes (Kubernetes' `kind`, GH Archive's `type`, enums' quotes), typed haus is smaller.
- **Minimised vs compact.** Compact haus keeps a space after `:` and `,` and is larger than minified JSON; the like-for-like comparison is minimised haus against minified JSON.
- **Unlisted members** (388 in GitHub's corpus) are kept as imported JSON, so the haus text holds all of the document's data; a strict reader with a closed schema would reject these documents.
- **Speed**: in TypeScript, pure-JS haus against the engine's native `JSON.parse`/`JSON.stringify`; in Rust, against serde_json into its generic `Value` (which converts numbers to `f64`/`i64`/`u64`, where haus keeps their text: on number-heavy data such as GeoJSON, that is work serde_json does and haus doesn't); in Go, encoding/json into `any` is slow (reflection, a map per object) and flatters haus: the typed rows and go-json are the fairer comparison, and Go types check less than haus's schema ([above](#the-go-types-of-the-typed-tasks)); in Python, pure-Python haus (no C extension, no dependencies) against C (json's scanner, orjson and msgspec, pydantic-core in Rust); on the JVM, against Jackson's `JsonNode` tree, which converts numbers the same way. One machine, wall-clock. Ratios measured in the same run are more stable than absolute numbers. The quick modes (`--quick`, used by `smoke`; `HAUS_BENCH_QUICK=1`) are harness checks only.
- **Tokenizers are proxies** for what each provider bills, and tokenizers.js reproduces each tokenizer's regex closely but not perfectly in every edge case (see its README).
