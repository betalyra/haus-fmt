import Haus.Packages.Suite

/-!
# Order of imports (R3, security review F4): what is and isn't proven

**Proven** (R3, `Haus.Packages.Walk`): the result doesn't depend on the
order in which the imports of each file are walked (`Walk`, a permutation of
a file's imports; `Walk.file` is the order of the file). `resolveIn_walk`:
if a run succeeds, a run in any other order succeeds with the same packages;
`resolveIn_walk_error`: if it fails, every other order fails. The spec
doesn't fix *which* error is reported when a schema has two mistakes, and
the resolver reports the first one it meets, so the error code does depend
on the order (`twoMistakes` below), as intended. The proof builds on
`Haus.Packages.Closed`: in every state of every run, a class imports only
classes made before it (`classes_topo`).

What R2 proves already holds in every order: one package per name, and a
copy is unified with another only when its files and its imports' packages
are the same (`addClass_same`), which is the fix of F4.

**Reads** (R4): `openFile` never opens a path twice (`reads_nodup`), even
when a file is reached by more than one import path (`diamondReads`) or
when a package's `schema.haus` is both the entry file and given in a
folder (`entryPackageReads`).
-/

namespace Haus.Packages.Order

open Haus Haus.Packages Haus.Packages.Suite

private def file (p text : String) : Value := .variant "File" [.str p, .str text]
private def pkg (dir name version schema : String) : Value := .variant "Package" [.str dir, .str name, .str version, .str schema]

private def run (files : List Value) (root : String) (mode : Mode) : Outcome :=
  match files.foldlM addFile [] with
  | .ok es => resolveIn ⟨es⟩ { mode } (splitPath root)
  | .error e => ⟨.error ⟨.outOfFuel, e⟩, [], .empty⟩

private def code (o : Outcome) : String :=
  match o.result with
  | .ok ps => s!"ok {ps}"
  | .error e => e.code.name

/-- Two mistakes in one file: a missing file and an import above the root. Each order reports its first. -/
private def twoMistakes (first second : String) : Outcome :=
  run [file "app/a.schema.haus" s!"{first}\n{second}\ntype R = X"] "app/a.schema.haus" {}

#guard code (twoMistakes "import ./missing (X)" "import ../outside/x (Y)") == "import-not-found"
#guard code (twoMistakes "import ../outside/x (Y)" "import ./missing (X)") == "import-outside-root"

/-- A schema file reached through two import paths: opened once. -/
private def diamondReads : Outcome :=
  run [file "app/a.schema.haus" "import ./b (B)\nimport ./c (C)\ntype R = { b: B, c: C }",
    file "app/b.schema.haus" "import ./x (X)\ntype B = X",
    file "app/c.schema.haus" "import ./x (X)\ntype C = X",
    file "app/x.schema.haus" "type X = Int"] "app/a.schema.haus" {}

#guard code diamondReads == "ok []"
#guard diamondReads.reads.count ["app", "x.schema.haus"] == 1

/-- A package's `schema.haus` as the entry file, also present in a folder: each of its files is opened once. -/
private def entryPackageReads : Outcome :=
  run [pkg "vendor/c" "@acme/c" "1.0.0" "type C = Int",
    .variant "Npm" [.str "vendor/c", .record [("version", .str "1.0.0")]]]
    "vendor/c/schema.haus" { folders := [["vendor"]] }

#guard code entryPackageReads == "ok [@acme/c@1.0.0]"
#guard entryPackageReads.reads.count ["vendor", "c", "package.haus"] == 1
#guard entryPackageReads.reads.count ["vendor", "c", "package.json"] == 1
#guard entryPackageReads.reads.count ["vendor", "c", "schema.haus"] == 1

end Haus.Packages.Order
