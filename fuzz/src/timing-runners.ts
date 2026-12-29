/**
 * The runners of the timing suite, the scaling matrix and `--flat` by name,
 * where fuzz/build.sh puts them. (Not from runners.ts: it loads the TypeScript
 * package, which a run without TypeScript needn't build.)
 */
import { join } from "node:path"

export type Mode = "parse" | "canonical" | "stream"
export const MODES: readonly Mode[] = ["parse", "canonical", "stream"]

export interface Binding {
  readonly name: string
  readonly program: string
  /** Arguments before the mode's. */
  readonly prefix?: readonly string[]
  /** Each mode's arguments; a mode the runner hasn't is left out. */
  readonly modes: Partial<Record<Mode, readonly string[]>>
  /** Whether the runner has `--stream-stdin`, one stream from standard input (`--flat`). */
  readonly stdin?: boolean
}

const standard = { parse: [], canonical: ["--canonical"], stream: ["--stream"] } as const
/** The runners of the checkout at `root`. */
export const bindings = (root: string): readonly Binding[] => [
  { name: "rust", program: join(root, "rust/target/release/examples/fuzz_runner"), modes: standard, stdin: true },
  { name: "typescript", program: process.execPath, prefix: [join(root, "fuzz/src/ts-runner.ts")], modes: standard, stdin: true },
  { name: "python", program: join(root, "python/.venv/bin/python"), prefix: [join(root, "python/fuzz/runner.py")], modes: standard, stdin: true },
  { name: "go", program: join(root, "fuzz/.build/go-runner"), modes: standard, stdin: true },
  { name: "zig", program: join(root, "zig/zig-out/bin/zig-runner"), modes: standard, stdin: true },
  { name: "jvm", program: join(root, "fuzz/.build/jvm-runner/bin/jvm-runner"), modes: standard, stdin: true },
  { name: "swift", program: join(root, "fuzz/.build/swift-runner"), modes: standard, stdin: true },
  { name: "ocaml", program: join(root, "ocaml/_build/default/fuzz/runner.exe"), modes: standard, stdin: true },
  { name: "blood", program: join(root, "fuzz/.build/blood-runner"), modes: standard, stdin: true },
  { name: "roc", program: join(root, "fuzz/.build/roc-runner"), modes: standard, stdin: true },
  { name: "lean", program: join(root, "spec/lean/.lake/build/bin/haus-ref"), modes: { parse: ["--batch"], canonical: ["--canonical-batch"] } },
]
