#!/bin/sh
# Build the parsers, std/time checkers, rule engines, schema decoders, schema-file checkers, JSON converters and formatters under test (fuzz/README.md).
# Needs a JDK 17 or later (JAVA_HOME) for the JVM runner.
#
#   sh fuzz/build.sh              everything but blood
#   sh fuzz/build.sh lean swift   only those parts (CI builds each part on its own runner)
#
# Parts: lean, rust, typescript, python, go, zig, swift, jvm, roc, ocaml; and blood, only when named (it needs the
# Blood toolchain).
set -e
cd "$(dirname "$0")/.."

lean() { (cd spec/lean && lake build haus-ref haus-rulelang); }

rust() {
  (cd rust && cargo build -q --release -p haus-fmt --example fuzz_runner --example time_runner)
  (cd rust && cargo build -q --release -p haus-fmt-schema --example rule_runner)
  (cd fuzz/schema-rust && cargo build -q --release)
}

typescript() {
  (cd typescript && pnpm --filter ./packages/haus build >/dev/null && pnpm --filter ./packages/effect build >/dev/null && pnpm --filter ./packages/import build >/dev/null)
  (cd typescript && pnpm --filter ../extensions/money --filter ../extensions/geo build >/dev/null)
}

python() { (cd python && uv sync -q); }

go() {
  mkdir -p fuzz/.build
  (cd fuzz/go && command go build -o ../.build/go-runner .)
  # The rule language's batch runner (src/rule-diff.ts).
  (cd go && command go build -o ../fuzz/.build/go-rule-runner ./internal/cmd/haus-rule-runner)
}

# The Zig runner (zig/test/fuzz_runner.zig): zig/zig-out/bin/zig-runner, and the
# rule language's batch runner (src/rule-diff.ts): zig/zig-out/bin/haus-rule-runner.
# For the baseline CPU, not the build machine's (Zig's default): in CI the
# fuzz jobs run on other machines, and a newer instruction there is SIGILL.
zig() { (cd zig && command zig build fuzz-runner rule-runner -Doptimize=ReleaseSafe -Dcpu=baseline); }

# The Swift runner (fuzz/swift-runner): fuzz/.build/swift-runner, and the rule
# language's batch runner (src/rule-diff.ts, src/rules.ts), the haus-rule-runner
# product of swift/: fuzz/.build/swift-rule-runner.
swift() {
  mkdir -p fuzz/.build
  # On Linux the Swift runners link Swift's standard library in, so the fuzz jobs run them without Swift.
  swift_static=""; [ "$(uname)" = Linux ] && swift_static="--static-swift-stdlib"
  (cd fuzz/swift-runner && command swift build -q -c release $swift_static && cp "$(command swift build -c release --show-bin-path)/swift-runner" ../.build/swift-runner)
  (cd swift && command swift build -q -c release --product haus-rule-runner $swift_static && cp "$(command swift build -c release --show-bin-path)/haus-rule-runner" ../fuzz/.build/swift-rule-runner)
}

# The JVM runner (fuzz/jvm): Gradle installs it into fuzz/.build/jvm-runner; and the
# rule language's batch runner (src/rule-diff.ts), jvm/scripts/rule-runner.sh, which
# runs from jvm/haus/build's class directories.
jvm() { (cd jvm && ./gradlew -q --no-daemon :fuzz-runner:installDist :haus:testClasses); }

# The schema and JSON runners' modules are generated with haus-gen, so this part needs Rust (cargo) too.
roc() {
  mkdir -p fuzz/.build
  (cd roc/fuzz && command roc build --output=../../fuzz/.build/roc-runner runner.roc >/dev/null)
  (cd roc/fuzz && command roc build --output=../../fuzz/.build/roc-time-runner time_runner.roc >/dev/null)
  (cd fuzz/roc && command roc build --output=../.build/roc-rule-runner rule_runner.roc >/dev/null)
  (cd roc/rules-runner && command roc build --output=../../fuzz/.build/roc-rules-runner main.roc >/dev/null)
  cargo build -q --release --manifest-path rust/Cargo.toml -p haus-fmt-build --example rule_compile
  node fuzz/roc/gen_schemas.ts >/dev/null
  (cd fuzz/roc && command roc build --output=../.build/roc-schema-runner schema_runner.roc >/dev/null)
  node fuzz/roc/gen_json_schemas.ts >/dev/null
  (cd fuzz/roc && command roc build --output=../.build/roc-json-runner json_runner.roc >/dev/null)
}

# The OCaml runner (ocaml/fuzz/runner.ml, a clean-room test implementation):
# ocaml/_build/default/fuzz/runner.exe, and the rule language's batch runner
# (src/rule-diff.ts): ocaml/_build/default/fuzz/rule_runner.exe. Needs OCaml 5 with dune and digestif.
ocaml() { (cd ocaml && command dune build fuzz/runner.exe fuzz/rule_runner.exe); }

# The Blood runner (blood/fuzz): fuzz/.build/blood-runner.
# Default BLOOD_CPU=generic so CI-built binaries run across different runner CPUs.
blood() {
  mkdir -p fuzz/.build
  (cd blood && BLOOD_CPU="${BLOOD_CPU:-generic}" command blood build haus.fuzz.main -o ../fuzz/.build/blood-runner)
}

parts=${*:-lean rust typescript python go zig swift jvm roc ocaml}
for part in $parts; do
  case $part in
    lean | rust | typescript | python | go | zig | swift | jvm | roc | ocaml | blood) $part ;;
    *) echo "fuzz/build.sh: unknown part '$part'" >&2; exit 2 ;;
  esac
done
echo "built: $parts"
