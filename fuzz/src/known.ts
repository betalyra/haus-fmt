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

export const KNOWN: readonly Known[] = [
  { finding: "one string read again by the rules of every nested binder", bindings: ["rust", "typescript", "python", "go", "zig", "swift", "ocaml", "roc", "lean"], cells: ["binder/chain/check"] },
  { finding: "one string read again by the rules of every nested binder", bindings: ["jvm"], cells: ["binder/chain/check"], unsteady: true },
  { finding: "nested binders limited only after the work", bindings: ["zig"], cells: ["binder/deep/rule-load"] },
  { finding: "nested binders limited only after the work", bindings: ["swift"], cells: ["binder/deep/rule-load"], fullOnly: true },
  { finding: "nested binders limited only after the work", bindings: ["python", "jvm"], cells: ["binder/deep/rule-load"], unsteady: true },
  { finding: "declarations write a shared type out at each use", bindings: ["typescript"], cells: ["spread/diamond/declarations"] },
  { finding: "instances with growing arguments copied", bindings: ["python", "lean"], cells: ["generic/diamond/schema-load"] },
  { finding: "parameters limited only after the work", bindings: ["rust", "zig", "ocaml", "lean"], cells: ["function/wide/rule-load"] },
  { finding: "a stream holds bytes that are no UTF-8", bindings: ["rust"], cells: ["flat/continuation", "flat/continuation-in-string"], until: "f9f9330d" },
  { finding: "a stream holds bytes that are no UTF-8", bindings: ["go"], cells: ["flat/continuation", "flat/continuation-in-string"], until: "2382232b" },
  { finding: "a stream holds bytes that are no UTF-8", bindings: ["swift"], cells: ["flat/continuation", "flat/continuation-in-string"], until: "20e13121" },
  { finding: "a stream holds bytes that are no UTF-8", bindings: ["jvm"], cells: ["flat/continuation", "flat/continuation-in-string"], until: "e2bc8068" },
  { finding: "a stream holds bytes that are no UTF-8", bindings: ["roc"], cells: ["flat/continuation", "flat/continuation-in-string"], until: "6827c82c" },
  { finding: "plain values: a scan of the tags for each value", bindings: ["typescript"], cells: ["field/wide/plain"], until: "e5956cf9" },
  { finding: "a long hex number converted before the limit", bindings: ["roc"], cells: ["literal/wide/json"], until: "6827c82c" },
  { finding: "indented output of deeply nested values", bindings: ["typescript", "ocaml"], cells: ["field/deep/format"], fullOnly: true },
  { finding: "a type written out in full in an error", bindings: ["typescript"], cells: ["generic/diamond/all-errors"], until: "e5956cf9" },
  { finding: "files read past the limit of imports", bindings: ["python"], cells: ["import/wide/schema-load/files"], until: "bd3da960" },
  { finding: "files read past the limit of imports", bindings: ["jvm"], cells: ["import/wide/schema-load/files"], until: "e2bc8068" },
  { finding: "files read past the limit of imports", bindings: ["swift"], cells: ["import/wide/schema-load/files"], until: "20e13121" },
  { finding: "files read past the limit of imports", bindings: ["python"], cells: ["import/chain/schema-load"], fullOnly: true, until: "bd3da960" },
  { finding: "comments after a record payload searched again", bindings: ["zig"], cells: ["comment/wide/format"], until: "d9bec8cb" },
  { finding: "a text compared again by each condition", bindings: ["jvm", "swift", "roc"], cells: ["clause/wide/check/texts"] },
  { finding: "a text compared again by each condition", bindings: ["rust", "go", "zig"], cells: ["clause/wide/check/texts"], unsteady: true },
  { finding: "spreads expanded for each path, or too few nodes allowed", bindings: ["rust", "lean"], cells: ["spread/diamond/schema-load", "spread/diamond/schema-load/variant"] },
  { finding: "spreads expanded for each path, or too few nodes allowed", bindings: ["rust", "typescript", "python", "go", "zig", "jvm", "swift", "ocaml"], cells: ["field/wide/schema-load"], fullOnly: true },
  { finding: "references followed on the call stack", bindings: ["typescript", "python"], cells: ["alias/chain/schema-load/root-first", "generic/chain/schema-load"] },
  { finding: "references followed on the call stack", bindings: ["typescript", "python", "swift"], cells: ["field/chain/schema-load", "field/chain/schema-load/cycle"] },
  { finding: "references followed on the call stack", bindings: ["python"], cells: ["generic/chain/decode"] },
  { finding: "references followed on the call stack", bindings: ["swift"], cells: ["field/chain/schema-load/bottom-up"] },
  { finding: "spreads copied without being paid for", bindings: ["rust", "typescript", "python", "go", "zig", "swift", "ocaml", "lean"], cells: ["spread/chain/schema-load", "spread/chain/schema-load/variant"] },
  { finding: "spreads copied without being paid for", bindings: ["rust", "typescript", "python", "go", "zig", "jvm", "swift", "ocaml", "lean"], cells: ["spread/fan/schema-load"] },
  { finding: "spreads copied without being paid for", bindings: ["jvm"], cells: ["spread/chain/schema-load", "spread/chain/schema-load/variant"], fullOnly: true },
  { finding: "a shared type expanded for each definition", bindings: ["rust", "typescript", "python", "go", "zig", "jvm", "swift", "ocaml", "lean"], cells: ["spread/diamond/schema-load/shared"] },
  { finding: "conditions cost nothing to load", bindings: ["rust", "typescript", "python", "go", "jvm", "swift", "ocaml", "lean"], cells: ["function/fan/rule-load"] },
  { finding: "a chain of aliases followed again for each use", bindings: ["rust", "typescript", "python", "go", "swift", "lean"], cells: ["alias/chain/schema-load"] },
  { finding: "a chain of aliases followed again for each use", bindings: ["rust", "go", "swift", "lean"], cells: ["alias/chain/schema-load/root-first"] },
  { finding: "a chain of aliases followed again for each use", bindings: ["rust", "go", "zig", "jvm", "ocaml", "roc", "lean"], cells: ["alias/chain/decode"] },
  { finding: "a chain of aliases followed again for each use", bindings: ["rust", "go", "swift"], cells: ["generic/chain/schema-load"] },
  { finding: "a chain of aliases followed again for each use", bindings: ["rust", "go", "zig", "jvm", "swift", "ocaml", "roc"], cells: ["generic/chain/decode"] },
  { finding: "a chain of aliases followed again for each use", bindings: ["go", "zig", "jvm", "swift"], cells: ["alias/chain/json"] },
  { finding: "a chain of aliases followed again for each use", bindings: ["jvm"], cells: ["alias/chain/schema-load", "alias/chain/schema-load/root-first"], fullOnly: true },
  { finding: "a chain of aliases followed again for each use", bindings: ["python", "swift"], cells: ["alias/chain/decode"], unsteady: true },
  { finding: "a chain of aliases followed again for each use", bindings: ["jvm"], cells: ["generic/chain/schema-load"], unsteady: true },
  { finding: "a whole body copied for each instance", bindings: ["rust", "typescript", "python", "go", "jvm", "swift", "lean"], cells: ["generic/fan/schema-load"] },
  { finding: "no portable limit of instances", bindings: ["rust", "typescript", "go", "jvm", "swift"], cells: ["generic/diamond/schema-load"] },
  { finding: "a scan of the definitions or items for each one", bindings: ["rust", "python", "go", "zig", "ocaml", "lean"], cells: ["chars/fan/rule-load"] },
  { finding: "a scan of the definitions or items for each one", bindings: ["rust", "go", "zig", "swift", "lean"], cells: ["attribute/fan/schema-load"] },
  { finding: "a scan of the definitions or items for each one", bindings: ["rust", "zig", "jvm", "swift", "lean"], cells: ["attribute/wide/schema-load"] },
  { finding: "a scan of the definitions or items for each one", bindings: ["typescript", "python", "swift", "ocaml", "lean"], cells: ["chars/chain/rule-load"] },
  { finding: "a scan of the definitions or items for each one", bindings: ["swift"], cells: ["field/fan/schema-load"] },
  { finding: "a scan of the definitions or items for each one", bindings: ["lean"], cells: ["field/wide/schema-load"] },
  { finding: "a scan of the definitions or items for each one", bindings: ["typescript"], cells: ["attribute/fan/schema-load", "attribute/wide/schema-load"], until: "e5956cf9" },
  { finding: "a scan of the definitions or items for each one", bindings: ["python"], cells: ["attribute/fan/schema-load"], fullOnly: true, until: "bd3da960" },
  { finding: "a scan of the definitions or items for each one", bindings: ["go"], cells: ["attribute/wide/schema-load"], fullOnly: true },
  { finding: "a scan of the definitions or items for each one", bindings: ["jvm"], cells: ["attribute/fan/schema-load"], fullOnly: true },
  { finding: "a scan of the definitions or items for each one", bindings: ["python"], cells: ["attribute/wide/schema-load"], unsteady: true, until: "bd3da960" },
  { finding: "a scan of the definitions or items for each one", bindings: ["go", "zig"], cells: ["chars/chain/rule-load"], unsteady: true },
  { finding: "a scan of the definitions or items for each one", bindings: ["swift"], cells: ["chars/fan/rule-load"], unsteady: true },
  { finding: "a directory listed, or a file read, for each import", bindings: ["rust"], cells: ["import/wide/schema-load/directory", "import/wide/schema-load/files"], until: "f9f9330d" },
  { finding: "a directory listed, or a file read, for each import", bindings: ["go"], cells: ["import/wide/schema-load/directory"], until: "2382232b" },
  { finding: "a directory listed, or a file read, for each import", bindings: ["go"], cells: ["import/wide/schema-load/files"], unsteady: true, until: "2382232b" },
  { finding: "a directory listed, or a file read, for each import", bindings: ["zig"], cells: ["import/wide/schema-load/same-file"], until: "d9bec8cb" },
  { finding: "a directory listed, or a file read, for each import", bindings: ["typescript"], cells: ["import/wide/schema-load/files"], fullOnly: true },
  { finding: "a directory listed, or a file read, for each import", bindings: ["zig"], cells: ["import/wide/schema-load/directory"], fullOnly: true, until: "d9bec8cb" },
  { finding: "a pattern with every position live", bindings: ["rust", "typescript", "go", "zig", "swift", "ocaml", "roc", "lean"], cells: ["is/wide/check"] },
  { finding: "a pattern with every position live", bindings: ["jvm"], cells: ["is/wide/check"], unsteady: true },
  { finding: "many `is` on one text", bindings: ["rust", "python", "go", "jvm", "swift", "ocaml", "roc", "lean"], cells: ["is/fan/check"] },
  { finding: "many `is` on one text", bindings: ["rust", "python", "go", "zig", "jvm", "swift", "ocaml", "roc", "lean"], cells: ["is/fan/check/captures"] },
  { finding: "many `is` on one text", bindings: ["typescript"], cells: ["is/fan/check/captures"], unsteady: true },
  { finding: "many `is` on one text", bindings: ["zig"], cells: ["is/fan/check"], unsteady: true },
  { finding: "operations not limited for one value", bindings: ["rust", "typescript", "python", "go", "jvm", "swift", "lean"], cells: ["function/diamond/check"] },
  { finding: "operations not limited for one value", bindings: ["ocaml", "roc"], cells: ["function/diamond/check"], unsteady: true },
  { finding: "every optional field looked up in each record", bindings: ["typescript", "go", "zig"], cells: ["field/wide/all-errors"] },
  { finding: "every optional field looked up in each record", bindings: ["typescript", "zig"], cells: ["field/wide/json"] },
  { finding: "every optional field looked up in each record", bindings: ["python", "zig", "swift", "roc"], cells: ["field/wide/decode"] },
  { finding: "every optional field looked up in each record", bindings: ["swift"], cells: ["field/wide/json"], unsteady: true },
  { finding: "found by the matrix", bindings: ["rust", "ocaml", "lean"], cells: ["binder/wide/rule-load"] },
  { finding: "found by the matrix", bindings: ["rust", "zig", "ocaml", "roc", "lean"], cells: ["clause/wide/check"] },
  { finding: "found by the matrix", bindings: ["zig", "ocaml", "lean"], cells: ["clause/wide/rule-load"] },
  { finding: "found by the matrix", bindings: ["swift", "lean"], cells: ["alias/fan/schema-load", "spread/wide/schema-load", "generic/wide/schema-load", "field/diamond/schema-load"] },
  { finding: "found by the matrix", bindings: ["swift"], cells: ["import/wide/schema-load/same-file", "pattern/fan/rule-load", "binder/fan/rule-load", "clause/fan/rule-load"] },
  { finding: "found by the matrix", bindings: ["roc", "lean"], cells: ["field/wide/decode/variant"] },
  { finding: "found by the matrix", bindings: ["lean"], cells: ["generic/chain/schema-load", "generic/chain/schema-load/wrapped", "generic/chain/decode", "pattern/wide/rule-load", "field/chain/schema-load", "field/chain/schema-load/bottom-up", "field/chain/schema-load/cycle", "field/fan/schema-load", "field/wide/schema-load/variant", "field/deep/format"] },
  { finding: "found by the matrix", bindings: ["swift"], cells: ["import/wide/schema-load/directory"], until: "20e13121" },
  { finding: "found by the matrix", bindings: ["typescript"], cells: ["import/wide/schema-load/directory"], fullOnly: true },
  { finding: "found by the matrix", bindings: ["rust", "swift"], cells: ["generic/chain/schema-load/wrapped", "clause/wide/rule-load"], unsteady: true },
  { finding: "found by the matrix", bindings: ["lean"], cells: ["chars/wide/check", "field/wide/decode"], unsteady: true },
]
