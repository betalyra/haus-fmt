#!/bin/sh
# The batch runner of the rule language (test-suite/rules/formats.md, Appendix A) on the
# Roc rule engine, as one command:
#
#   node test-suite/rules/check.ts -- sh roc/scripts/rule-runner.sh
#   node fuzz/src/main.ts rule-files --runners roc   # the fuzzer runs the two programs itself
#
# Roc loads no schema at run time (haus-gen compiles rules when it generates
# a module), so the load side is Rust's: rule_compile (rust/haus-build/
# examples) runs the load checks of §8 on each rules file and writes the
# compiled rules, and the Roc runner (roc/rules-runner) reads them on its
# standard input and checks every case with haus.Rules. Both are built when
# out of date: cargo in rust/, and `roc build` in roc/rules-runner into
# fuzz/.build when a module of roc/package or roc/rules-runner is newer.
set -e
root=$(cd "$(dirname "$0")/../.." && pwd)
compile=$root/rust/target/release/examples/rule_compile
runner=$root/fuzz/.build/roc-rules-runner
cargo build -q --release --manifest-path "$root/rust/Cargo.toml" -p haus-fmt-build --example rule_compile >&2
if [ ! -x "$runner" ] || [ -n "$(find "$root/roc/package" "$root/roc/rules-runner" -name '*.roc' -newer "$runner")" ]; then
  mkdir -p "$root/fuzz/.build"
  (cd "$root/roc/rules-runner" && roc build --output="$runner" main.roc >&2)
fi
"$compile" "$1" "$2" | "$runner" "$1" "$2"
