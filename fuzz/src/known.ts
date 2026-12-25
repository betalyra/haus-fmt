/**
 * The cells of the scaling matrix, and the streams of --flat (`flat/…`), that
 * fail today, by their cause. A cell that fails and isn't here fails the run;
 * one that is here and passes is reported, and fails a --strict run, so that
 * the list only gets shorter.
 */
export interface Known {
  /** Why it fails, in a few words. */
  readonly finding: string
  readonly bindings: readonly string[]
  /** The cells' whole names (`construct/shape/op`, and the variant). */
  readonly cells: readonly string[]
  /** It takes the sizes or the time of the full form to fail: --quick may pass. */
  readonly fullOnly?: true
  /** So near the threshold that it fails in some runs and passes in others: neither counts. */
  readonly unsteady?: true
  /** A commit, on a branch of its own today, whose changes should fix it: check it when that is merged. */
  readonly until?: string
}

/** Where a runner of rule-diff.ts is known to disagree today: counted there, not a failure. */
export interface KnownRules {
  readonly finding: string
  readonly runners: readonly string[]
  /** On the hostile files of a category (rule-hostile.ts), a crash included. */
  readonly category?: string
  /** On whether a file loads, where one side says `rule-too-large` or `schema-too-large`. */
  readonly limits?: true
}

export const KNOWN_RULES: readonly KnownRules[] = [
  { finding: '`"""` in a rule taken for a block string: what follows is not checked, and deep parentheses overflow the stack', runners: ["roc"], category: "quotes" },
]

export const KNOWN: readonly Known[] = [
  { finding: "one string read again by the rules of every nested binder", bindings: ["lean"], cells: ["binder/chain/check"], unsteady: true },
  { finding: "parameters limited only after the work", bindings: ["lean"], cells: ["function/wide/rule-load"] },
  { finding: "a text compared again by each condition", bindings: ["go"], cells: ["clause/wide/check/texts"], unsteady: true },
  { finding: "a shared type expanded for each definition", bindings: ["ocaml"], cells: ["spread/diamond/schema-load/shared"], unsteady: true },
  { finding: "a scan of the definitions or items for each one", bindings: ["go"], cells: ["chars/chain/rule-load"], unsteady: true },
  { finding: "a directory listed, or a file read, for each import", bindings: ["typescript"], cells: ["import/wide/schema-load/files"], fullOnly: true },
  { finding: "a pattern with every position live", bindings: ["lean"], cells: ["is/wide/check"] },
  { finding: "operations not limited for one value", bindings: ["roc"], cells: ["function/diamond/check"], unsteady: true },
  { finding: "found by the matrix", bindings: ["lean"], cells: ["binder/wide/rule-load"] },
  { finding: "found by the matrix", bindings: ["lean"], cells: ["field/deep/format"] },
  { finding: "found by the matrix", bindings: ["typescript"], cells: ["import/wide/schema-load/directory"], unsteady: true },
  { finding: "found by the matrix", bindings: ["lean"], cells: ["chars/wide/check", "field/wide/decode"], unsteady: true },
  { finding: "a binder of n names, as in binder/wide/rule-load", bindings: ["lean"], cells: ["binder/wide/rule-load/conditions"] },
  { finding: "captures limited only after the work", bindings: ["lean"], cells: ["pattern/wide/rule-load/captures"], fullOnly: true },
  { finding: "loading a pattern of n positions takes n² steps, which its load cost pays for: in pure Python they are most of the time", bindings: ["python"], cells: ["is/wide/check"] },
  { finding: "the test helper for whole values (rust/haus-build/examples/rule_compile.rs) writes out the arguments and names of each copied case", bindings: ["roc"], cells: ["spread/fan/decode/arguments", "spread/fan/decode/names"] },
  { finding: "a jump of about a second at some size, once, in the memory allocator of macOS; linear below and above it", bindings: ["roc"], cells: ["field/deep/decode"], unsteady: true },
  { finding: "a body copied for each instance, which the load cost pays for: in pure Python a slow machine meets the time limit of --quick before the budget", bindings: ["python"], cells: ["generic/fan/schema-load"], unsteady: true },
  { finding: "spreads copied, which the load cost of the new model pays for up to its budget", bindings: ["lean"], cells: ["spread/diamond/schema-load/shared"], unsteady: true },
]
