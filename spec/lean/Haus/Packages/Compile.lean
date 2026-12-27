import Haus.Packages.Resolve
import Haus.Packages.Official
import Haus.Compiled.Report

/-!
# Compiling with packages (packages.md §3, §4, §6)

`compile tree config root` is what a binding's compile does with the packages
it is given, on top of the resolver (`resolveIn`, which is not changed, so its
proofs hold as they are):

1. **The packages given** (§3, `checkGiven`), before any schema file is
   opened: two with one name must be byte for byte the same, `package.haus`
   and `schema.haus`, else `duplicate-package`, whether a schema imports the
   name or not. The built-in official packages are part of every compile
   (`withOfficial` writes them into the tree and gives them by their
   directory), so a package given with the name of one must be that one.
2. **Resolution**: the packages the schema reaches, or the first error.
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

/--
Step 3: every package reached has no field `rules` in its manifest, and the
whole schema loads: its types, its rules and its imports, with one budget
(`Haus.Compiled.load`). The resolver has checked the limits of the files.
-/
def loadAll (tree : Tree) (base : Path) (o : Outcome) : Except Err Compiled.Schema := do
  for c in o.classes.list do
    if hasRulesField c.manifest then
      throw ⟨.packageManifest, s!"the package.haus of {c.owner} has the field rules, which packages 0.3 doesn't have: \
        a package's rules are written in its schema.haus"⟩
  let units ← schemaUnits tree base o
  match Compiled.load Compiled.stdRules units with
  | .ok S => return S
  | .error e => throw ⟨e.code, s!"in {(units[e.unit]?.map (·.id)).getD "the schema"}: {e.reason}"⟩

/-! ## The official packages -/

/-- The configuration of a compile: the built-in packages first, given by their directory; their texts and directories count nothing. (Their parent `.built-in` is an entry of the tree's root here.) -/
def Config.withOfficial (config : Config) : Config :=
  { config with builtIn := isBuiltInDir, mode := { config.mode with packages := official.map (·.path) ++ config.mode.packages } }

/-! ## The packages given -/

/--
The `schema.haus` of a package given, read as any file of a package is: a
regular file within its own limit, counted with the texts of the build.
`none` if it can't be read; over the limit of all texts, it ends the build.
-/
def givenSchema (g : Given) : M (Option (List UInt8)) := do
  let limit := (← cfg).limits.schemaFile
  tryCatch (openPackageFile g.dir "schema.haus" limit .fileTooLarge s!"{g.name} ({g.shown})") fun e => do
    endIfRefused e
    pure none

/-- Whether two packages given are copies of one: both files can be read, and are the same bytes. -/
def sameFiles (a b : Given) : M Bool := do
  if a.dir == b.dir then return true
  let some ma ← manifestOf a.dir a.shown | return false
  let some mb ← manifestOf b.dir b.shown | return false
  if ma.bytes != mb.bytes then return false
  match ← givenSchema a, ← givenSchema b with
  | some sa, some sb => return sa == sb
  | _, _ => return false

/--
Step 1 (`packages.md` §3, "One package per name"): the packages given to a
compile, compared before a schema file is opened. A package given by its
directory replaces any copy in a folder (§2) and is no duplicate of it; one
with an official package's name must be the built-in one, wherever it is.

The files of a name are the same bytes when this succeeds, so its copies'
imports reach the same packages too: every import finds its package by name.
-/
def checkGiven : M Unit := do
  let (given, _) ← givenPackages
  for g in given do
    if let some b := official.find? (·.name == g.name) then
      let m ← manifestOf g.dir g.shown
      if m.map (·.bytes) != some b.manifest.toUTF8.toList || (← givenSchema g) != some b.schema.toUTF8.toList then
        fail .duplicatePackage s!"{g.shown} is a copy of {b.name} that differs from the one built in; an official package can't be replaced"
  for name in (given.map (·.name)).eraseDups do
    let all := given.filter (·.name == name)
    let byDir := all.filter (·.byDir)
    match if byDir.isEmpty then all else byDir with
    | [] => pure ()
    | g :: rest =>
      for g' in rest do
        if !(← sameFiles g g') then
          fail .duplicatePackage s!"two packages named {msgText name}: {← versionOf g} in {g.shown} and {← versionOf g'} in {g'.shown}"
where
  versionOf (g : Given) : M String := do return msgText (((← manifestOf g.dir g.shown).map (·.version)).getD "")

/-! ## A compile -/

/-- The bytes of the texts that a run read and counted, but for those in `other`. -/
def textsBut (counted other : List (Counted × Nat)) : Nat :=
  (counted.filter fun c => c.1 matches .text _ && !(other.map (·.1)).contains c.1).map (·.2) |>.sum

/-- The resolver's run, with its last state: what it counted. -/
def resolveRun (tree : Tree) (config : Config) (root : Path) (w : Walk) : Except Err Unit × St :=
  (((main root w).run { tree, config }).run).run {}

/-- Its outcome is `resolveIn`'s, which the resolver's proofs are about. -/
theorem outcome_resolveRun (tree : Tree) (config : Config) (root : Path) (w : Walk) :
    Outcome.of (resolveRun tree config root w) = resolveIn tree config root w := rfl

/--
A compile with packages (steps 1–3): on success the packages reached, as
`name@version`, sorted, the built-in ones among them when reached. The texts
read by step 1 and by resolution count together, each once.
-/
def compile (tree : Tree) (config : Config) (root : Path) (w : Walk := .file) : Outcome :=
  match ((checkGiven.run { tree, config }).run).run {} with
  | (.error e, s) => { result := .error e, reads := s.reads, classes := .empty }
  | (.ok _, s) =>
    let t := withOfficial tree
    let run := resolveRun t config.withOfficial root w
    let o := Outcome.of run
    let all := { o with reads := o.reads ++ s.reads.filter (· ∉ o.reads) }
    match o.result with
    | .error _ => all
    | .ok _ =>
      if textsBut s.counted [] + textsBut run.2.counted s.counted > config.limits.texts then
        { all with result := .error ⟨.tooManyFiles, s!"the files of this build have more than {config.limits.texts} bytes together"⟩ }
      else match loadAll t (rootOf t config root) o with
        | .error e => { all with result := .error e }
        | .ok _ => all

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

-- The packages given are compared before anything else (packages.md §3).
private def pkg (dir version schema : String) : List (Path × Entry) :=
  [([dir, "package.haus"], .file s!"\{ name: \"@acme/a\", version: \"{version}\" }".toUTF8.toList),
    ([dir, "schema.haus"], .file schema.toUTF8.toList)]

private def codeWith (limits : Limits) (mode : Mode) (main : String) (packages : List (Path × Entry)) : Option Code :=
  let dirs := (packages.map (·.1.dropLast)).eraseDups.map fun d => (d, Entry.dir)
  let tree : Tree := ⟨(["main.schema.haus"], .file main.toUTF8.toList) :: dirs ++ packages⟩
  match (compile tree { mode, limits } ["main.schema.haus"]).result with
  | .error e => some e.code
  | .ok _ => none

private def two : Mode := { packages := [["a"], ["b"]] }

-- Two packages with one name, imported or not, and before an error in the schema.
#guard codeWith {} two "type T = Int" (pkg "a" "1.0.0" "type A = Int" ++ pkg "b" "1.0.0" "type A = String") == some .duplicatePackage
#guard codeWith {} two "import @acme/none (X)\ntype T = X" (pkg "a" "1.0.0" "type A = Int" ++ pkg "b" "1.1.0" "type A = Int") == some .duplicatePackage
#guard codeWith {} two "import @acme/a (A)\ntype T = A" (pkg "a" "1.0.0" "type A = Int" ++ pkg "b" "1.0.0" "type A = Int") == none
-- Two packages without a schema.haus are no copies of one.
#guard codeWith {} two "type T = Int" ((pkg "a" "1.0.0" "").take 1 ++ (pkg "b" "1.0.0" "").take 1) == some .duplicatePackage
-- What is compared counts with the texts of the build, each file once.
#guard codeWith { texts := 109 } two "type T = Int" (pkg "a" "1.0.0" "type A = Int" ++ pkg "b" "1.0.0" "type A = Int") == some .tooManyFiles
#guard codeWith { texts := 110 } two "type T = Int" (pkg "a" "1.0.0" "type A = Int" ++ pkg "b" "1.0.0" "type A = Int") == none

end Examples

end Haus.Packages
