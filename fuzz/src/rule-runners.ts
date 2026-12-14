/**
 * The rule-language runners of the batch format (spec/rules.md Appendix A)
 * by name, where fuzz/build.sh puts them: each the command to run, without
 * its `DIR N`, for the repository at `root`. Used by rule-diff.ts and
 * rules.ts (`--runners`); TypeScript's (rule-runner-ts.ts) is always run.
 */
import { join } from "node:path"

export const RULE_RUNNERS: Readonly<Record<string, (root: string) => readonly string[]>> = {
  lean: (root) => [join(root, "spec/lean/.lake/build/bin/haus-rulelang")],
  rust: (root) => [join(root, "rust/target/release/examples/rule_runner")],
  python: (root) => [join(root, "python/.venv/bin/python"), join(root, "python/fuzz/rule_runner.py")],
  go: (root) => [join(root, "fuzz/.build/go-rule-runner")],
  zig: (root) => [join(root, "zig/zig-out/bin/haus-rule-runner")],
  // fuzz/build.sh's swift part builds it (`swift build -c release --product haus-rule-runner` in swift/) and copies it here.
  swift: (root) => [join(root, "fuzz/.build/swift-rule-runner")],
  // Roc's engine with Rust's load side: the script builds both when missing.
  roc: (root) => ["sh", join(root, "roc/scripts/rule-runner.sh")],
  // From jvm/haus/build's class directories (fuzz/build.sh's jvm part builds them: `./gradlew :haus:testClasses`).
  jvm: (root) => ["sh", join(root, "jvm/scripts/rule-runner.sh")],
  // The clean-room OCaml engine: `dune build fuzz/rule_runner.exe` in ocaml/ (fuzz/build.sh's ocaml part builds it).
  ocaml: (root) => [join(root, "ocaml/_build/default/fuzz/rule_runner.exe")],
}
