import Haus.Packages.Resolve
import Haus.Packages.Official
import Haus.Compiled.Report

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
   * its texts, the other packages' and the application's files are one
     schema, which loads (`loadAll`, `Haus.Compiled.load`): types, rules and
     imports together, one load budget for all of them (core §14).

   A package the schema doesn't reach isn't looked at: an error in it is
   reported at the import that reaches it, and there is none.

The checks of 3 run after resolution has succeeded: with one mistake in a
case, the order doesn't matter, and the resolver and its proofs stay as they
are. A binding reports them during its compile.
-/

namespace Haus.Packages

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

/-! ## The files of a schema, for `Haus.Compiled.load` -/

/-- The part of a type's id before `#` for a file outside a package (core §13.3, "Identity"). -/
def fileId (base p : Path) : String :=
  let name := showPath (p.drop base.length)
  "./" ++ (if name.endsWith ".schema.haus" then (name.dropEnd ".schema.haus".length).toString else name)

/-- The same for a package: `@org/name@1`. -/
def Class.typeId (c : Class) : String := s!"{c.name}@{majorOf c.version}"

/--
The files a run read as one schema: the application's (the entry first, then
the others it imports by path), each once, then every package reached. Their
imports are looked up again as the resolver found them: a path from the
importing file, a package by its name.
-/
def schemaUnits (tree : Tree) (base : Path) (o : Outcome) : Except Err (Array Compiled.SUnit) := do
  let classes := o.classes.list
  let apps := o.reads.eraseDups.filter fun p =>
    p.getLast?.any (·.endsWith ".schema.haus") && !classes.any fun c => c.dir.isPrefixOf p
  -- An entry file whose name doesn't end in `.schema.haus` is read before every other.
  let apps := match o.reads.find? fun p => !(p.getLast?.any fun n => n == "package.haus" || n == "package.json") with
    | some p => if classes.any (fun c => c.dir.isPrefixOf p) then apps else p :: apps.filter (· != p)
    | none => apps
  let number (m : Module) (importer : Option Path) : Compiled.Target :=
    match m with
    | .std n => if n == "uuid" then .uuid else .time
    | .pkg n _ => .unit (apps.length + (classes.findIdx? (·.name == n)).getD 0)
    | .file path => match importer.map fun p => fileTarget tree base p path with
      | some (.ok p) => .unit ((apps.idxOf? p).getD 0)
      | _ => .unit 0
  let unit (id : String) (bytes : List UInt8) (importer : Option Path) : Except Err Compiled.SUnit := do
    let some t := utf8 bytes | throw ⟨.invalidUtf8, s!"{id} is not valid UTF-8"⟩
    match Compiled.parse t with
    | .error e => throw ⟨e.code, s!"in {id}: {e.reason}"⟩
    | .ok file =>
      let imports ← file.imports.mapM fun i => return number (← (Scan.module i.module)) importer
      return { id, file, imports }
  let ofApps ← apps.mapM fun p => match tree.at? p with
    | some (.file bs) => unit (fileId base p) bs (some p)
    | _ => throw ⟨.importNotFound, s!"{showPath p} isn't a file"⟩
  let ofPackages ← classes.mapM fun c => unit c.typeId c.schema none
  -- A package's `schema.haus` given as the entry file comes first.
  let all := ofApps ++ ofPackages
  return all.toArray

/-- The root of a build whose resolution has succeeded, so that it has one. -/
def rootOf (tree : Tree) (config : Config) (root : Path) : Path :=
  match tree.realPath root with
  | .ok real => ((baseRes tree config.root root real).toOption).getD []
  | .error _ => []

/-- All the texts of one build together have at most this many bytes (core §13.3). -/
def maxBuildBytes : Nat := 16 * 1024 * 1024

/--
Step 3: every package reached has no field `rules` in its manifest, the
build's texts are within 16 MiB together (those built in don't count), and
the whole schema loads: its types, its rules and its imports, with one
budget (`Haus.Compiled.load`).
-/
def loadAll (tree : Tree) (base : Path) (o : Outcome) : Except Err Compiled.Schema := do
  for c in o.classes.list do
    if hasRulesField c.manifest then
      throw ⟨.packageManifest, s!"the package.haus of {c.owner} has the field rules, which packages 0.3 doesn't have: \
        a package's rules are written in its schema.haus"⟩
  let bytes := (o.reads.eraseDups.filter fun p => !(official.any fun b => b.path.isPrefixOf p)).foldl (fun n p =>
    n + match tree.at? p with | some (.file bs) => bs.length | _ => 0) 0
  if bytes > maxBuildBytes then
    throw ⟨.tooManyFiles, s!"the files of this build have {bytes} bytes together, more than {maxBuildBytes}"⟩
  let units ← schemaUnits tree base o
  match Compiled.load Compiled.stdRules units with
  | .ok S => return S
  | .error e => throw ⟨e.code, s!"in {(units[e.unit]?.map (·.id)).getD "the schema"}: {e.reason}"⟩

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
        let t := withOfficial tree
        match loadAll t (rootOf t config root) o with
        | .error e => { o with result := .error e }
        | .ok _ => o

/-- The compile report (rules.md Appendix B) of the schema `root` with everything it imports, or its error. -/
def compileReport (tree : Tree) (config : Config) (root : Path) : List String :=
  let o := compile tree config root
  match o.result with
  | .error e => [s!"error {e.code.name}"]
  | .ok _ =>
    let t := withOfficial tree
    match loadAll t (rootOf t config root) o with
    | .error e => [s!"error {e.code.name}"]
    | .ok S => (Compiled.reportLines S).toList

section Examples

private def report (files : List (String × String)) : List String :=
  compileReport ⟨files.map fun (n, s) => ([n], .file s.toUTF8.toList)⟩ { mode := {} } ["main.schema.haus"]

private def cost (files : List (String × String)) : Option String := (report files).find? fun l => l.startsWith "cost" || l.startsWith "error"

-- A `p*0` counts like `p*1` (rules.md §7.3): 605 nodes and 201 positions; its automaton has one, so the width is 1.
#guard report [("main.schema.haus", "type T = closed < T String > by \"t\" where T(s): s is (\"a\"*0..200)*0 \"x\" ok T(\"x\") bad T(\"y\")")] ==
  ["argument ./main#T T $[0] 2", "cost 100290 609 80802", "type ./main#T 3 1", "use ./main#T 0 605 201 201 1"]

-- One budget over the files of a schema; a standard module adds nothing (core §14).
#guard cost [("main.schema.haus", "import std/time (Date)\ntype A = { at: Date }")] == some "cost 96 3 0"
#guard cost [("main.schema.haus", "import ./b (B)\ntype A = { b: B }"), ("b.schema.haus", "type B = { x: Int }")] == some "cost 192 6 0"
#guard cost [("main.schema.haus", "import @haus-fmt/money (Money)\ntype A = Money")] == some "cost 338 10 18"
#guard cost [("main.schema.haus", "import @haus-fmt/net (Ip)\ntype A = Ip")] == some "cost 1865849 3945 1739609"
-- A rule may take apart a type its file imports, and its steps are summed through the files.
#guard report [("main.schema.haus", "import ./b (B)\ntype A = closed < A B >\n  by \"t\"\n  where A(B(s)): s != \"x\"\n  ok A(B(\"a\"))\n  bad A(B(\"x\"))"),
    ("b.schema.haus", "type B = closed < B String >\n  by \"t\"\n  where B(s): s is lower*\n  ok B(\"a\")\n  bad B(\"A\")")] ==
  ["argument ./b#B B $[0] 2", "argument ./main#A A $[0][0] 3", "cost 386 12 2", "type ./b#B 3 1", "type ./main#A 3 2", "use ./b#B 0 2 1 1 1"]

end Examples

end Haus.Packages
