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
  // Not built by fuzz/build.sh: `swift build -c release --product haus-rule-runner` in swift/.
  swift: (root) => [join(root, "swift/.build/release/haus-rule-runner")],
  // Roc's engine with Rust's load side: the script builds both when missing.
  roc: (root) => ["sh", join(root, "roc/scripts/rule-runner.sh")],
}
