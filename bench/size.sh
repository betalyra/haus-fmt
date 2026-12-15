#!/usr/bin/env bash
# The size benchmark: bytes, compressed bytes (gzip, brotli, zstd) and LLM tokens
# of the same documents as JSON and as haus. These depend only on the text, which
# every binding writes byte for byte the same, so any machine gives the same
# numbers (compressed sizes can differ a little with the runtime's compressor
# builds, which compression.json records):
#
#   bench/size.sh                  # writes bench/results/size-<date>-<commit>/
#
# Environment: BENCH_SOURCES (default github-rest,vega-lite,kubernetes,stripe,geojson:
# every source but gh-archive, which holds people's names, and bfcl, whose live
# categories are user-contributed queries: left out until that is settled), BENCH_COMMIT.
set -euo pipefail
cd "$(dirname "$0")/.."

sources=${BENCH_SOURCES:-github-rest,vega-lite,kubernetes,stripe,geojson}
commit=${BENCH_COMMIT:-$(git rev-parse HEAD 2>/dev/null || echo unknown)}
started=$(date -u +%Y-%m-%dT%H:%M:%SZ)
dest=bench/results/size-$(date -u +%Y-%m-%dT%H%MZ)-$(printf %.12s "$commit")
export HAUS_BENCH_OUT=$PWD/bench/.out/size

step() { printf '\n== %s (%s)\n' "$*" "$(date -u +%H:%M:%S)"; }
# `run`: pnpm has commands of its own named like some scripts (`pnpm fetch`), and they win.
bench() { pnpm --dir typescript --filter haus-bench run "$@"; }

step "install and build the bindings"
pnpm --dir typescript install --frozen-lockfile --filter 'haus-bench...'
bench prepare-haus
step "fetch (every source and tokenizer, SHA-256 checked)"
bench fetch
step "convert $sources"
bench convert --sources "$sources"
step "tokens"
bench tokens --sources "$sources"
step "compress"
bench compress --sources "$sources"
bench report --sources "$sources"

for name in $(echo "$sources" | tr , ' '); do
  mkdir -p "$dest/$name"
  cp "$HAUS_BENCH_OUT/$name/tokens.json" "$HAUS_BENCH_OUT/$name/compression.json" "$dest/$name/"
done
cp "$HAUS_BENCH_OUT/results.md" "$dest/results.md"
RUN_COMMIT=$commit RUN_STARTED=$started RUN_SOURCES=$sources node - "$dest/run.json" <<'EOF'
const { writeFileSync } = require("node:fs")
const env = process.env
writeFileSync(process.argv[2], JSON.stringify({
  kind: "size",
  commit: env.RUN_COMMIT,
  started: env.RUN_STARTED,
  finished: new Date().toISOString().replace(/\.\d+Z$/, "Z"),
  sources: env.RUN_SOURCES.split(","),
  node: process.version,
}, null, 2) + "\n")
EOF
step "done: $dest"
