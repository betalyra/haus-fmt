#!/bin/sh
# The batch runner of the rule language (spec/rules.md, Appendix A) on the
# Roc rule engine, as one command:
#
#   node test-suite/rules/check.ts -- sh roc/scripts/rule-runner.sh
#   node fuzz/src/rule-diff.ts --runner roc="sh roc/scripts/rule-runner.sh" …
#
# Roc loads no schema at run time (haus-gen compiles rules when it generates
# a module), so the load side is Rust's: rule_compile (rust/haus-schema/
# examples) runs the load checks of §8 on each rules file and writes the
# compiled rules, and the Roc runner (roc/rules-runner) reads them on its
# standard input and checks every case with haus.Rules. Both are built when
# missing: `cargo build --release` in rust/, `roc build` in roc/rules-runner,
# into fuzz/.build (set HAUS_REBUILD=1 to build them again).
set -e
root=$(cd "$(dirname "$0")/../.." && pwd)
compile=$root/rust/target/release/examples/rule_compile
runner=$root/fuzz/.build/roc-rules-runner
if [ -n "$HAUS_REBUILD" ] || [ ! -x "$compile" ]; then
  cargo build -q --release --manifest-path "$root/rust/Cargo.toml" -p haus-fmt-schema --example rule_compile >&2
fi
if [ -n "$HAUS_REBUILD" ] || [ ! -x "$runner" ]; then
  mkdir -p "$root/fuzz/.build"
  (cd "$root/roc/rules-runner" && roc build --output="$runner" main.roc >&2)
fi
"$compile" "$1" "$2" | "$runner" "$1" "$2"
