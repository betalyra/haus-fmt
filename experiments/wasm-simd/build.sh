#!/bin/sh
# Build the three WebAssembly modules of the experiment into dist/:
#
#   dist/scalar.wasm    no simd128: the scanners are rust/haus's SWAR ones (8 bytes in a u64)
#   dist/autovec.wasm   +simd128, the same code: only what LLVM vectorizes on its own
#   dist/simd.wasm      +simd128 and --features explicit-simd: the scanners of src/scan.rs, 16 bytes at a time
#   dist/simd-digits.wasm   the same, and the digit runs of numbers 16 bytes at a time too (--features simd-digits)
#
# Each in its own target directory (RUSTFLAGS differ, so they would rebuild each other).
set -eu
cd "$(dirname "$0")"
mkdir -p dist
out=wasm32-unknown-unknown/release/haus_wasm_simd_experiment.wasm

RUSTFLAGS="" cargo build --release --target wasm32-unknown-unknown --target-dir target/scalar
cp "target/scalar/$out" dist/scalar.wasm

RUSTFLAGS="-C target-feature=+simd128" cargo build --release --target wasm32-unknown-unknown --target-dir target/autovec
cp "target/autovec/$out" dist/autovec.wasm

RUSTFLAGS="-C target-feature=+simd128" cargo build --release --target wasm32-unknown-unknown --target-dir target/simd --features explicit-simd
cp "target/simd/$out" dist/simd.wasm

RUSTFLAGS="-C target-feature=+simd128" cargo build --release --target wasm32-unknown-unknown --target-dir target/simd-digits --features simd-digits
cp "target/simd-digits/$out" dist/simd-digits.wasm

ls -l dist/*.wasm
