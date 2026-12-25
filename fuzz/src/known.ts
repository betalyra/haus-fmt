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
  { finding: "the reference has the limits of the new cost model (rules.md §7), the bindings the old ones", runners: ["lean"], limits: true },
  // Roc's rules are loaded by Rust's reader.
  { finding: '`"""` in a rule taken for a block string: what follows is not checked, and deep parentheses overflow the stack', runners: ["rust", "roc"], category: "quotes" },
]

export const KNOWN: readonly Known[] = [
  { finding: "one string read again by the rules of every nested binder", bindings: ["rust", "typescript", "python", "go", "zig", "swift", "ocaml", "roc"], cells: ["binder/chain/check"] },
  { finding: "one string read again by the rules of every nested binder", bindings: ["jvm", "lean"], cells: ["binder/chain/check"], unsteady: true },
  { finding: "nested binders limited only after the work", bindings: ["zig"], cells: ["binder/deep/rule-load"] },
  { finding: "nested binders limited only after the work", bindings: ["swift"], cells: ["binder/deep/rule-load"], fullOnly: true },
  { finding: "nested binders limited only after the work", bindings: ["python", "jvm"], cells: ["binder/deep/rule-load"], unsteady: true },
  { finding: "declarations write a shared type out at each use", bindings: ["typescript"], cells: ["spread/diamond/declarations"] },
  { finding: "instances with growing arguments copied", bindings: ["python"], cells: ["generic/diamond/schema-load"] },
  { finding: "parameters limited only after the work", bindings: ["rust", "zig", "ocaml", "lean"], cells: ["function/wide/rule-load"] },
  { finding: "indented output of deeply nested values", bindings: ["typescript", "ocaml"], cells: ["field/deep/format"], fullOnly: true },
  { finding: "a text compared again by each condition", bindings: ["jvm", "swift", "roc"], cells: ["clause/wide/check/texts"] },
  { finding: "a text compared again by each condition", bindings: ["rust", "go", "zig"], cells: ["clause/wide/check/texts"], unsteady: true },
  { finding: "spreads expanded for each path, or too few nodes allowed", bindings: ["rust"], cells: ["spread/diamond/schema-load", "spread/diamond/schema-load/variant"] },
  { finding: "spreads expanded for each path, or too few nodes allowed", bindings: ["rust", "typescript", "python", "go", "zig", "jvm", "swift", "ocaml"], cells: ["field/wide/schema-load"], fullOnly: true },
  { finding: "references followed on the call stack", bindings: ["typescript", "python"], cells: ["alias/chain/schema-load/root-first", "generic/chain/schema-load"] },
  { finding: "references followed on the call stack", bindings: ["typescript", "python", "swift"], cells: ["field/chain/schema-load", "field/chain/schema-load/cycle"] },
  { finding: "references followed on the call stack", bindings: ["python"], cells: ["generic/chain/decode"] },
  { finding: "references followed on the call stack", bindings: ["swift"], cells: ["field/chain/schema-load/bottom-up"] },
  { finding: "imports followed on the call stack: about 240 files", bindings: ["python"], cells: ["import/chain/schema-load", "import/chain/schema-load/small-stack"] },
  { finding: "spreads copied without being paid for", bindings: ["rust", "typescript", "python", "go", "zig", "swift", "ocaml"], cells: ["spread/chain/schema-load", "spread/chain/schema-load/variant"] },
  { finding: "spreads copied without being paid for", bindings: ["rust", "typescript", "python", "go", "zig", "swift", "ocaml"], cells: ["spread/fan/schema-load"] },
  { finding: "spreads copied without being paid for", bindings: ["jvm"], cells: ["spread/chain/schema-load", "spread/chain/schema-load/variant", "spread/fan/schema-load"], fullOnly: true },
  { finding: "a shared type expanded for each definition", bindings: ["rust", "typescript", "python", "go", "zig", "jvm", "swift", "ocaml"], cells: ["spread/diamond/schema-load/shared"] },
  { finding: "conditions cost nothing to load", bindings: ["rust", "typescript", "python", "go", "jvm", "swift", "ocaml"], cells: ["function/fan/rule-load"] },
  { finding: "a chain of aliases followed again for each use", bindings: ["rust", "typescript", "python", "go", "swift"], cells: ["alias/chain/schema-load"] },
  { finding: "a chain of aliases followed again for each use", bindings: ["rust", "go", "swift"], cells: ["alias/chain/schema-load/root-first"] },
  { finding: "a chain of aliases followed again for each use", bindings: ["rust", "go", "zig", "jvm", "ocaml", "roc"], cells: ["alias/chain/decode"] },
  { finding: "a chain of aliases followed again for each use", bindings: ["rust", "go", "swift"], cells: ["generic/chain/schema-load"] },
  { finding: "a chain of aliases followed again for each use", bindings: ["rust", "go", "zig", "jvm", "swift", "ocaml", "roc"], cells: ["generic/chain/decode"] },
  { finding: "a chain of aliases followed again for each use", bindings: ["go", "zig", "jvm", "swift"], cells: ["alias/chain/json"] },
  { finding: "a chain of aliases followed again for each use", bindings: ["jvm"], cells: ["alias/chain/schema-load", "alias/chain/schema-load/root-first"], fullOnly: true },
  { finding: "a chain of aliases followed again for each use", bindings: ["python", "swift"], cells: ["alias/chain/decode"], unsteady: true },
  { finding: "a chain of aliases followed again for each use", bindings: ["jvm"], cells: ["generic/chain/schema-load"], unsteady: true },
  { finding: "a whole body copied for each instance", bindings: ["rust", "typescript", "python", "go", "jvm", "swift"], cells: ["generic/fan/schema-load"] },
  { finding: "no portable limit of instances", bindings: ["rust", "typescript", "go", "jvm", "swift"], cells: ["generic/diamond/schema-load"] },
  { finding: "a scan of the definitions or items for each one", bindings: ["rust", "python", "go", "zig", "ocaml"], cells: ["chars/fan/rule-load"] },
  { finding: "a scan of the definitions or items for each one", bindings: ["rust", "go", "zig", "swift"], cells: ["attribute/fan/schema-load"] },
  { finding: "a scan of the definitions or items for each one", bindings: ["rust", "zig", "jvm", "swift"], cells: ["attribute/wide/schema-load"] },
  { finding: "a scan of the definitions or items for each one", bindings: ["python", "swift", "ocaml"], cells: ["chars/chain/rule-load"] },
  { finding: "a scan of the definitions or items for each one", bindings: ["swift"], cells: ["field/fan/schema-load"] },
  { finding: "a scan of the definitions or items for each one", bindings: ["go"], cells: ["attribute/wide/schema-load"], fullOnly: true },
  { finding: "a scan of the definitions or items for each one", bindings: ["jvm"], cells: ["attribute/fan/schema-load"], fullOnly: true },
  { finding: "a scan of the definitions or items for each one", bindings: ["typescript", "go", "zig"], cells: ["chars/chain/rule-load"], unsteady: true },
  { finding: "a scan of the definitions or items for each one", bindings: ["swift"], cells: ["chars/fan/rule-load"], unsteady: true },
  { finding: "a directory listed, or a file read, for each import", bindings: ["typescript"], cells: ["import/wide/schema-load/files"], fullOnly: true },
  { finding: "a pattern with every position live", bindings: ["rust", "typescript", "go", "zig", "swift", "ocaml", "roc", "lean"], cells: ["is/wide/check"] },
  { finding: "a pattern with every position live", bindings: ["jvm"], cells: ["is/wide/check"], unsteady: true },
  { finding: "many `is` on one text", bindings: ["rust", "python", "go", "jvm", "swift", "ocaml", "roc"], cells: ["is/fan/check"] },
  { finding: "many `is` on one text", bindings: ["rust", "python", "go", "zig", "jvm", "swift", "ocaml", "roc"], cells: ["is/fan/check/captures"] },
  { finding: "many `is` on one text", bindings: ["typescript"], cells: ["is/fan/check/captures"], unsteady: true },
  { finding: "many `is` on one text", bindings: ["zig"], cells: ["is/fan/check"], unsteady: true },
  { finding: "operations not limited for one value", bindings: ["rust", "typescript", "python", "go", "jvm", "swift"], cells: ["function/diamond/check"] },
  { finding: "operations not limited for one value", bindings: ["ocaml", "roc"], cells: ["function/diamond/check"], unsteady: true },
  { finding: "every optional field looked up in each record", bindings: ["typescript", "go", "zig"], cells: ["field/wide/all-errors"] },
  { finding: "every optional field looked up in each record", bindings: ["typescript", "zig"], cells: ["field/wide/json"] },
  { finding: "every optional field looked up in each record", bindings: ["python", "zig", "swift", "roc"], cells: ["field/wide/decode"] },
  { finding: "every optional field looked up in each record", bindings: ["swift"], cells: ["field/wide/json"], unsteady: true },
  { finding: "found by the matrix", bindings: ["rust", "ocaml", "lean"], cells: ["binder/wide/rule-load"] },
  { finding: "found by the matrix", bindings: ["rust", "zig", "ocaml", "roc"], cells: ["clause/wide/check"] },
  { finding: "found by the matrix", bindings: ["zig", "ocaml"], cells: ["clause/wide/rule-load"] },
  { finding: "found by the matrix", bindings: ["swift"], cells: ["alias/fan/schema-load", "spread/wide/schema-load", "generic/wide/schema-load", "field/diamond/schema-load"] },
  { finding: "found by the matrix", bindings: ["swift"], cells: ["import/wide/schema-load/same-file", "import/wide/schema-load/directory", "pattern/fan/rule-load", "binder/fan/rule-load", "clause/fan/rule-load"] },
  { finding: "found by the matrix", bindings: ["roc"], cells: ["field/wide/decode/variant"] },
  { finding: "found by the matrix", bindings: ["lean"], cells: ["field/deep/format"] },
  { finding: "found by the matrix", bindings: ["typescript"], cells: ["import/wide/schema-load/directory"], unsteady: true },
  { finding: "found by the matrix", bindings: ["rust", "swift"], cells: ["generic/chain/schema-load/wrapped", "clause/wide/rule-load"], unsteady: true },
  { finding: "found by the matrix", bindings: ["lean"], cells: ["chars/wide/check", "field/wide/decode"], unsteady: true },
  { finding: "the place of each warning counted from the start of the file or the line, also past the 200 that are reported", bindings: ["rust", "go", "zig", "swift"], cells: ["field/wide/schema-load/no-json-form"] },
  { finding: "the place of each warning counted from the start of the file or the line, also past the 200 that are reported", bindings: ["swift"], cells: ["spread/fan/rule-load/warnings"] },
  { finding: "n records or variants written inside one type", bindings: ["ocaml"], cells: ["field/wide/schema-load/no-json-form"] },
  { finding: "found by the matrix", bindings: ["swift"], cells: ["field/fan/schema-load/uninhabited", "pattern/fan/rule-load/messages"] },
  { finding: "the length of a text counted again by each condition", bindings: ["rust", "typescript", "go", "zig", "swift", "roc"], cells: ["clause/wide/check/lengths"] },
  { finding: "a binder of n names, as in binder/wide/rule-load", bindings: ["ocaml", "lean"], cells: ["binder/wide/rule-load/conditions"] },
  { finding: '`"""` in a rule taken for a block string: what follows is not checked, and deep parentheses overflow the stack', bindings: ["rust"], cells: ["pattern/deep/rule-load/quotes"] },
  { finding: "a binder of n names, as in binder/wide/rule-load", bindings: ["rust"], cells: ["binder/wide/rule-load/conditions"], fullOnly: true },
  { finding: "the place of each warning counted from the start of the file or the line, also past the 200 that are reported", bindings: ["go"], cells: ["spread/fan/rule-load/warnings"], fullOnly: true },
  { finding: "a pattern's conditions copied for each use", bindings: ["typescript"], cells: ["pattern/fan/rule-load/messages"], fullOnly: true },
  { finding: "captures limited only after the work", bindings: ["zig", "ocaml", "lean"], cells: ["pattern/wide/rule-load/captures"], fullOnly: true },
  { finding: "spreads copied, which the load cost of the new model pays for up to its budget", bindings: ["lean"], cells: ["spread/diamond/schema-load/shared"], unsteady: true },
]
