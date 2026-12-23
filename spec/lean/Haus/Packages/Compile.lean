import Haus.Packages.Resolve
import Haus.Packages.Official
import Haus.Time.Check

/-!
# Compiling with packages (packages.md §3, §4, §6)

`compile tree config root` is what a binding's compile does with the packages
it is given, on top of the resolver (`resolveIn`, which is not changed, so its
proofs hold as they are):

1. **The built-in official packages** (§3) are part of every compile:
   `withOfficial` writes them into the tree and gives them by their
   directory. A package given to the compile (by its directory, or in a
   folder) whose name is an official package's must be byte for byte the
   built-in one, its `package.haus` and `schema.haus`, else
   `duplicate-package` (`officialCopies`), whether a schema imports it or not.
2. **Resolution**, as before: the packages the schema reaches, or the first
   error.
3. **Every package the schema reaches** (`checkPackage`), in the order they
   were made:
   * its manifest has no field `rules` (§4: that was packages.md 0.2's way
     of naming rules), else `package-manifest`;
   * the rules in its `schema.haus` load (§6, `rules.md` §10): the rule
     engine loads the file, else the compile fails with the engine's code
     (`rule-invalid`, `rule-too-large`, `schema-syntax`), naming the package.
     The engine sees the file's own types and those of the packages and
     standard modules it imports, through their imports (`importedTypes`).
     Loading checks a rule's examples against the type's shape and doesn't
     run them (`rules.md` §10).
   * one load budget for the whole schema (`rules.md` §7.8, D2 revised):
     the standard modules reached, the application's schema files read, then
     each package, each file once, are loaded on top of the cost so far (`checkPackages`,
     `loadWithFrom`); the use that passes 2²⁴ is `rule-too-large`.

   A package the schema doesn't reach isn't looked at: an error in it is
   reported at the import that reaches it, and there is none.

The checks of 3 run after resolution has succeeded: with one mistake in a
case, the order doesn't matter, and the resolver and its proofs stay as they
are. A binding reports them during its compile. The application's own schema
files are read by the resolver only for their imports: whether their rules
load is the schema-file checker's matter, outside this model.
-/

namespace Haus.Packages

/-- The standard modules' schemas (core §13.2), with their rules. -/
def stdSchemas : List (String × String) :=
  [("time", Time.schemaText), ("uuid", include_str "../../../std/uuid.schema.haus")]

/-- How a reached package is shown in messages: its name, and its directory unless it is built in. -/
def Class.owner (c : Class) : String :=
  if isBuiltInDir c.dir then s!"{c.name} (built in)" else s!"{c.name} ({showPath c.dir})"

/-- Whether a manifest's text has the field `rules` (packages.md 0.2). The resolver has read it as a manifest. -/
def hasRulesField (manifest : List UInt8) : Bool :=
  match utf8 manifest with
  | some t => match Parser.parse {} t with
    | .ok [.record fs] => fs.any (·.1 == "rules")
    | _ => false
  | none => false

/-! ## The types a schema file imports -/

/-- A module whose text a compile has: a package by its name (one per name), or a standard module. -/
def Module.key : Module → Option String
  | .std m => some s!"std/{m}"
  | .pkg n _ => some n
  | .file _ => none

/-- The text of the module with the key `k`: a reached package's `schema.haus`, or a standard module's schema. -/
def moduleText (classes : List Class) (k : String) : Option Text :=
  if k.startsWith "std/" then (stdSchemas.lookup (k.drop 4).toString).map (·.toList)
  else (classes.find? (·.name == k)).bind (utf8 ·.schema)

/-- The keys of the modules a schema file imports, in order. -/
def importKeys (t : Text) : List String :=
  match scan t with
  | .ok s => s.imports.filterMap (·.module.key)
  | .error _ => []

/-- The type definitions of a schema file, as the rule engine reads them. -/
def typesOf (t : Text) : RuleLang.Types :=
  match RuleLang.parseFile t with
  | .ok ds => ds.filterMap fun
    | .type n ps body _ => some (n, ps, body)
    | _ => none
  | .error _ => []

/--
The types of the modules the schema file `t` imports, and of those they
import, and so on, in the order they are first reached. Each round reads at
least one module not read before, or ends, and there are no more modules
than the reached packages and the standard modules.
-/
def importedTypes (classes : List Class) (t : Text) : RuleLang.Types := Id.run do
  let mut seen : List String := []
  let mut todo := importKeys t
  let mut types : RuleLang.Types := []
  for _ in [0:classes.length + stdSchemas.length + 1] do
    let fresh := todo.eraseDups.filter (· ∉ seen)
    if fresh.isEmpty then break
    seen := seen ++ fresh
    todo := []
    for k in fresh do
      if let some u := moduleText classes k then
        types := types ++ typesOf u
        todo := todo ++ importKeys u
  return types

/--
The rule engine's `load` (`Haus.RuleLang.load`), with the types `extra`
known after the file's own: a type of the file shadows one of `extra`. With
no `extra` it is `load`.
-/
def loadWith (extra : RuleLang.Types) (input : Text) : RuleLang.Load RuleLang.Rules := do
  let ds ← RuleLang.parseFile input
  RuleLang.checkTexts ds
  let own : RuleLang.Types := ds.filterMap fun
    | .type n ps body _ => some (n, ps, body)
    | _ => none
  let fuel := 4 * input.length + 64
  let (env, ts) ← RuleLang.loadDefs (own ++ extra) fuel [] [] [] [] 0 ds
  RuleLang.checkCalled ds
  return ⟨env.fns, ts, fuel⟩

/--
`loadWith` with the schema's load cost so far (rules.md §7.8: one budget
per schema, shared by every file it loads, each file once): the file's uses
are checked against the budget on top of `spent`, and the cost after the
file is returned.
-/
def loadWithFrom (spent : Nat) (extra : RuleLang.Types) (input : Text) :
    RuleLang.Load (RuleLang.Rules × Nat) := do
  let ds ← RuleLang.parseFile input
  RuleLang.checkTexts ds
  let own : RuleLang.Types := ds.filterMap fun
    | .type n ps body _ => some (n, ps, body)
    | _ => none
  let fuel := 4 * input.length + 64
  let (env, ts) ← RuleLang.loadDefs (own ++ extra) fuel [] [] [] [] spent ds
  RuleLang.checkCalled ds
  return (⟨env.fns, ts, fuel⟩, spent + RuleLang.defsCost env ds)

/-- The code of a load error (spec §17). -/
def loadCode : RuleLang.ErrCode → Code
  | .syntax => .schemaSyntax
  | .invalid => .ruleInvalid
  | .tooLarge => .ruleTooLarge
  | .numberTooLong => .numberTooLong

/-- Step 3 for one reached package: the error, if any. -/
def checkPackage (classes : List Class) (c : Class) : Option Err :=
  if hasRulesField c.manifest then
    some ⟨.packageManifest, s!"the package.haus of {c.owner} has the field rules, which packages 0.3 doesn't have: \
      a package's rules are written in its schema.haus"⟩
  else match utf8 c.schema with
    | none => none  -- the resolver has read it as UTF-8
    | some t => match loadWith (importedTypes classes t) t with
      | .ok _ => none
      | .error e => some ⟨loadCode e.code, s!"the rules in the schema.haus of {c.owner} don't load: {e.reason}"⟩

/-- `checkPackage` with the schema's load cost so far: the error, or the cost after the package's `schema.haus`. -/
def checkPackageFrom (classes : List Class) (spent : Nat) (c : Class) : Except Err Nat :=
  if hasRulesField c.manifest then
    .error ⟨.packageManifest, s!"the package.haus of {c.owner} has the field rules, which packages 0.3 doesn't have: \
      a package's rules are written in its schema.haus"⟩
  else match utf8 c.schema with
    | none => .ok spent
    | some t => match loadWithFrom spent (importedTypes classes t) t with
      | .ok (_, spent') => .ok spent'
      | .error e => .error ⟨loadCode e.code, s!"the rules in the schema.haus of {c.owner} don't load: {e.reason}"⟩

/-- The load cost of a standard module's schema, loaded alone. -/
def stdCost (k : String) : Nat :=
  match stdSchemas.lookup (k.drop 4).toString with
  | some s => match loadWithFrom 0 [] s.toList with
    | .ok (_, c) => c
    | .error _ => 0
  | none => 0

/--
The application's own schema files the run read (the entry and the files it
imports by path), each once: the `.schema.haus` files read outside every
reached package's directory.
-/
def appFiles (tree : Tree) (classes : List Class) (reads : List Path) : List Text :=
  (reads.eraseDups.filter fun p =>
      (p.getLast?.any (·.endsWith ".schema.haus")) && !classes.any (fun c => c.dir.isPrefixOf p)).filterMap
    fun p => match tree.at? p with
      | some (.file bs) => utf8 bs
      | _ => none

/-- The standard modules the files `ts` import, each once (rules.md §7.8: they count like any file). -/
def stdReached (ts : List Text) : List String :=
  (ts.flatMap fun t => (importKeys t).filter (·.startsWith "std/")).eraseDups

/--
An application file's load cost on top of `spent` (rules.md §7.8): its
rules are the schema-file checker's matter, outside this model, so only
`rule-too-large` from the budget is reported here; a file whose rules don't
load for another reason adds nothing (the checker rejects it anyway).
-/
def appCostFrom (classes : List Class) (spent : Nat) (t : Text) : Except Err Nat :=
  match loadWithFrom spent (importedTypes classes t) t with
  | .ok (_, spent') => .ok spent'
  | .error e => if e.code == .tooLarge && (loadWithFrom 0 (importedTypes classes t) t).toOption.isSome then
      .error ⟨.ruleTooLarge, s!"the patterns of this schema cost more than the load budget of {RuleLang.loadBudget}"⟩
    else .ok spent

/--
Step 3 with one budget for the schema (rules.md §7.8): the standard modules
reached first, then the application's schema files, then every reached
package in order, each file once, each loaded on top of the cost so far.
-/
def checkPackages (tree : Tree) (classes : List Class) (reads : List Path) : Option Err :=
  let apps := appFiles tree classes reads
  let start := ((stdReached (apps ++ classes.filterMap (utf8 ·.schema))).map stdCost).sum
  if start > RuleLang.loadBudget then
    some ⟨.ruleTooLarge, s!"the standard modules this schema loads cost more than the load budget of {RuleLang.loadBudget}"⟩
  else match apps.foldlM (appCostFrom classes) start >>= classes.foldlM (checkPackageFrom classes) with
    | .ok _ => none
    | .error e => some e

/-! ## The official packages -/

/--
Step 1: a package given to the compile whose name is an official package's
must be byte for byte the built-in one. Reads the given packages as the
resolver does (`givenPackages`); an error there is left to the resolver.
-/
def officialCopies (tree : Tree) (config : Config) : Option Err :=
  match (((givenPackages.run { tree, config }).run).run {}).1 with
  | .error _ => none
  | .ok (given, _) => given.findSome? fun g =>
    match official.find? (·.name == g.name) with
    | none => none
    | some b =>
      let same (file text : String) := tree.at? (g.dir ++ [file]) == some (.file text.toUTF8.toList)
      if same "package.haus" b.manifest && same "schema.haus" b.schema then none
      else some ⟨.duplicatePackage, s!"{g.shown} is a copy of {b.name} that differs from the one built in; an official package can't be replaced"⟩

/-- The configuration of a compile: the built-in packages first, given by their directory. -/
def Config.withOfficial (config : Config) : Config :=
  { config with mode := { config.mode with packages := official.map (·.path) ++ config.mode.packages } }

-- The official packages and the standard modules load with their rules.
#guard official.all fun b => (loadWith [] b.schema.toList).toOption.isSome
#guard stdSchemas.all fun (_, s) => (loadWith [] s.toList).toOption.isSome
-- With no extra types, `loadWith` is `load`.
#guard (official.map (·.schema) ++ stdSchemas.map (·.2)).all fun s =>
  (loadWith [] s.toList).toOption.map (·.types.map (·.name)) == (RuleLang.load s.toList).toOption.map (·.types.map (·.name))

/-! ## A compile -/

/--
Two non-official packages given to the compile with the same name must be
byte for byte the same in `package.haus` and `schema.haus`, whether a schema
imports the name or not (`packages.md` §3, "One package per name"). A package
given by its directory replaces any copy in a folder (§2) and is no duplicate
of it.
-/
def givenDuplicates (tree : Tree) (config : Config) : Option Err :=
  match (((givenPackages.run { tree, config }).run).run {}).1 with
  | .error _ => none
  | .ok (given, _) =>
    let nonOfficial := given.filter fun g => !official.any (·.name == g.name)
    let names := (nonOfficial.map (·.name)).eraseDups
    names.findSome? fun name =>
      let all := nonOfficial.filter (·.name == name)
      let byDir := all.filter (·.byDir)
      let active := if byDir.isEmpty then all else byDir
      match active with
      | [] | [_] => none
      | g0 :: rest =>
        let sameAs (g : Given) : Bool :=
          tree.at? (g.dir ++ ["package.haus"]) == tree.at? (g0.dir ++ ["package.haus"]) &&
          tree.at? (g.dir ++ ["schema.haus"]) == tree.at? (g0.dir ++ ["schema.haus"])
        rest.findSome? fun g =>
          if sameAs g then none
          else some ⟨.duplicatePackage, s!"two packages named {msgText name}: in {g0.shown} and in {g.shown}"⟩

/--
A compile with packages (steps 1–3): on success the packages reached, as
`name@version`, sorted, the built-in ones among them when reached.
-/
def compile (tree : Tree) (config : Config) (root : Path) (w : Walk := .file) : Outcome :=
  match officialCopies tree config with
  | some e => { result := .error e, reads := [], classes := .empty }
  | none =>
    let o := resolveIn (withOfficial tree) config.withOfficial root w
    match o.result with
    | .error _ => o
    | .ok _ =>
      match givenDuplicates tree config with
      | some e => { o with result := .error e }
      | none =>
        match checkPackages (withOfficial tree) o.classes.list o.reads with
        | some e => { o with result := .error e }
        | none => o

section Examples

private def pkgClass (name schema : String) : Class :=
  { name, version := "1.0.0", manifest := "{ name: \"x\", version: \"1.0.0\" }".toUTF8.toList,
    schema := schema.toUTF8.toList, imports := [], types := [], dir := ["vendor", name] }

private def codes : Class := pkgClass "@acme/codes" "type Code = closed < Code String >"
private def orders : Class := pkgClass "@acme/orders"
  "import @acme/codes@1 (Code)\ntype Order = closed < Order Code >\n  by \"t\"\n  where Order(Code(s)): s is upper*3\n  ok Order(Code(\"ABC\"))\n  bad Order(Code(\"Abc\"))"

private def ordersText : Text := (utf8 orders.schema).getD []

-- A rule may take apart a type its file imports: the engine knows the imported package's types.
#guard (importedTypes [codes, orders] ordersText).map (·.1) == ["Code"]
#guard (checkPackage [codes, orders] orders).isNone
-- Without them it would reach a type the file doesn't define.
#guard (loadWith [] ordersText).toOption.isNone
-- Through a standard module too.
#guard (importedTypes [] "import std/uuid (Uuid)\ntype A = Uuid".toList).map (·.1) == ["Uuid"]
-- Load costs (rules.md §7.8): the standard modules and an official package, as the spec states them.
#guard stdCost "std/time" == 75543
#guard stdCost "std/uuid" == 3790
#guard (official.find? (·.name == "@haus-fmt/money")).map (fun b => (loadWithFrom 0 [] b.schema.toList).toOption.map (·.2)) ==
  some (some 22)
#guard (official.find? (·.name == "@haus-fmt/net")).map (fun b => (loadWithFrom 0 [] b.schema.toList).toOption.map (·.2)) ==
  some (some 1743425)
#guard stdReached [ordersText] == []
-- The cost so far carries over: a package loaded on top of a cost near the budget is over it.
#guard (checkPackageFrom [codes, orders] 0 orders).toOption.isSome
#guard (checkPackageFrom [codes, orders] RuleLang.loadBudget orders).toOption.isNone
-- A manifest with the field rules, of any value.
#guard (checkPackage [] { codes with manifest := "{ name: \"x\", version: \"1.0.0\", rules: {} }".toUTF8.toList }).map (·.code) ==
  some .packageManifest

end Examples

end Haus.Packages
