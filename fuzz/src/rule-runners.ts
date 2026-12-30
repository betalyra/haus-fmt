/**
 * The rule-language runners of the batch format (test-suite/rules/formats.md, Appendix A)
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
  // Rust's load side (rule_compile) and Roc's engine, both built by fuzz/build.sh's roc part. Not
  // roc/scripts/rule-runner.sh, which asks cargo first whether the load side is up to date.
  roc: (root) => ["sh", "-c", '"$0" "$2" "$3" | "$1" "$2" "$3"', join(root, "rust/target/release/examples/rule_compile"), join(root, "fuzz/.build/roc-rules-runner")],
  // From jvm/haus/build's class directories (fuzz/build.sh's jvm part builds them: `./gradlew :haus:testClasses`).
  jvm: (root) => ["sh", join(root, "jvm/scripts/rule-runner.sh")],
  // The clean-room OCaml engine: `dune build fuzz/rule_runner.exe` in ocaml/ (fuzz/build.sh's ocaml part builds it).
  ocaml: (root) => [join(root, "ocaml/_build/default/fuzz/rule_runner.exe")],
  // Blood rule engine: `sh fuzz/build.sh blood` builds fuzz/.build/blood-runner (supports `--rules`).
  blood: (root) => [join(root, "fuzz/.build/blood-runner"), "--rules"],
}

const LINE = /^\d{5} (?:skip|load (?:ok|skip|err [a-z][a-z0-9-]*)|\d+ (?:ok|skip|no [0-9a-f]*|at \S+ [0-9a-f]*|err [a-z][a-z0-9-]*))$/

/** What is wrong with a runner's output, if anything: a line that isn't the format's, or two for one case. */
export function strayLine(lines: readonly string[]): string | undefined {
  const seen = new Set<string>()
  for (const line of lines) {
    if (!LINE.test(line)) return `a line that isn't the format's: ${line.slice(0, 200)}`
    const place = line.split(" ", 2).join(" ")
    if (seen.has(place)) return `two lines for one case: ${line.slice(0, 200)}`
    seen.add(place)
  }
  return undefined
}
