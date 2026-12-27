import Haus.Packages.Compile
import Haus.Canonical

/-!
# The package suite (`test-suite/packages/cases.haus`, `rules.haus`)

Each `Case` (format in `test-suite/README.md`, "Package suite") becomes a
`Tree`, with no real file system: `File`, `Package`, `Npm`, `Link`, `Fifo`
(an `Entry.other`) and `Large` (a file of spaces) map to entries (parent
directories made as needed), the tree's root being the adapter's empty
temporary directory. The tree has no permissions: a case with a `Mode` entry
is marked `unmodelled`, and `haus-ref --packages` skips it. The case's
`rootDir` is the build's `root` option, its mode is `Explicit`, and its
`ecosystem` is `core` or `cargo`.
`Package(dir, name, version, schema)`
writes `dir/package.haus` as the record `{ name, version }` in canonical
form, and `Npm(dir, {…})` writes `dir/package.json` with each dependency
list as an object from the names to `"*"`.

`check` compiles a case (`Haus.Packages.compile`: the built-in official
packages, the resolver, and for every package reached, no `rules` field in
its manifest and the rules of its `schema.haus` loaded) and compares it with
`expect`: the packages on `Ok`; on `Err`, the code, and the message must
contain each of `mentions` and none of `hides`. It also checks two things the
suite can't see: every file read is a `package.haus`, `schema.haus`,
`package.json` or a file whose real path ends in `.schema.haus` (R7's read
set), and no file is read twice (§13.3).
-/

namespace Haus.Packages.Suite

open Haus

inductive Expect where
  | ok (packages : List String)
  | err (code : String) (mentions hides : List String)
  deriving Repr, Inhabited

structure Case where
  name : String
  tree : Tree
  root : Path
  mode : Mode
  should : Bool
  expect : Expect
  /-- The build's `root` option (`rootDir`), if given. -/
  rootDir : Option Path := none
  /-- `core` or `cargo`: which implementations run the case. -/
  ecosystem : String := "core"
  /-- Why the reference doesn't run the case (`unmodelled`), if it doesn't: it has a `Mode` entry. -/
  unmodelled : Option String := none
  deriving Inhabited

abbrev D := Except String

def field (fs : List (String × Value)) (k : String) : Option Value := fs.lookup k

def str : Value → D String
  | .str s => .ok s
  | v => .error s!"expected a string, found {repr v}"

def strs : Option Value → D (List String)
  | none => .ok []
  | some (.arr vs) => vs.mapM str
  | some v => .error s!"expected a list of strings, found {repr v}"

def bytesOf (s : String) : List UInt8 := s.toUTF8.toList

/-- Adds `e` at `p`, with its parent directories. Fails if a parent is not a directory. -/
def put (es : List (Path × Entry)) (p : Path) (e : Entry) : D (List (Path × Entry)) := do
  let mut es := es
  for i in [1:p.length] do
    let q := p.take i
    match es.lookup q with
    | none => es := es ++ [(q, .dir)]
    | some .dir => pure ()
    | some _ => throw s!"{showPath q} is not a directory"
  return (es.filter (·.1 != p)) ++ [(p, e)]

def packageJson (fs : List (String × Value)) : D String := do
  let mut ms : List (String × JSON) := []
  for (k, v) in fs do
    if k == "name" || k == "version" then ms := ms ++ [(k, .str (← str v))]
    else ms := ms ++ [(k, .obj ((← strs (some v)).map fun n => (n, .str "*")))]
  return String.ofList (JSON.write (.obj ms))

def addFile (es : List (Path × Entry)) : Value → D (List (Path × Entry))
  | .variant "File" [.str p, .str text] => put es (splitPath p) (.file (bytesOf text))
  | .variant "Link" [.str p, .str target] => put es (splitPath p) (.link target)
  | .variant "Package" [.str dir, .str name, .str version, .str schema] => do
    let manifest := String.ofList (Canonical.canonical (.record [("name", .str name), ("version", .str version)]))
    let es ← put es (splitPath dir ++ ["package.haus"]) (.file (bytesOf manifest))
    put es (splitPath dir ++ ["schema.haus"]) (.file (bytesOf schema))
  | .variant "Npm" [.str dir, .record fs] => do
    put es (splitPath dir ++ ["package.json"]) (.file (bytesOf (← packageJson fs)))
  -- A FIFO: neither a directory, a regular file nor a link (`Entry.other`).
  | .variant "Fifo" [.str p] => put es (splitPath p) .other
  -- A file of `n` spaces.
  | .variant "Large" [.str p, .num n] =>
    match n.toNat? with
    | some k => put es (splitPath p) (.file (List.replicate k 32))
    | none => .error s!"Large: not a size: {n}"
  -- Permissions, which the model doesn't have: a case with one is `unmodelled` (checked in `decode`).
  | .variant "Mode" [.str _, .str _] => pure es
  | v => .error s!"not a file: {repr v}"

/-- Whether a list of files has a `Mode` entry. -/
def hasMode (files : List Value) : Bool := files.any fun | .variant "Mode" _ => true | _ => false

/-- A case's mode: `Explicit` only (packages.md §2: no implementation searches `node_modules`). -/
def mode : Value → D Mode
  | .variant "Explicit" [.record fs] => do
    pure { packages := (← strs (field fs "packages")).map splitPath,
           folders := (← strs (field fs "folders")).map splitPath }
  | v => .error s!"not a mode: {repr v}"

def expect : Value → D Expect
  | .variant "Ok" [.record fs] => do pure (.ok (← strs (field fs "packages")))
  | .variant "Err" [.record fs] => do
    let some code := field fs "code" | .error "Err without a code"
    pure (.err (← str code) (← strs (field fs "mentions")) (← strs (field fs "hides")))
  | v => .error s!"not an expected result: {repr v}"

def decode : Value → D Case
  | .variant "Case" [.record fs] => do
    let some (.str name) := field fs "name" | .error "a case without a name"
    let some (.arr files) := field fs "files" | .error s!"{name}: no files"
    let some (.str root) := field fs "root" | .error s!"{name}: no root"
    let some m := field fs "mode" | .error s!"{name}: no mode"
    let some e := field fs "expect" | .error s!"{name}: no expect"
    let tree ← files.foldlM addFile []
    let mode ← mode m
    let some (.str ecosystem) := field fs "ecosystem" | .error s!"{name}: no ecosystem"
    if ecosystem ∉ ["core", "cargo"] then .error s!"{name}: ecosystem {ecosystem}, not core or cargo"
    let os ← match field fs "os" with
      | none => pure none
      | some (.str "unix") => pure (some "unix")
      | some v => .error s!"{name}: os {repr v}, not \"unix\""
    let unmodelled ← match field fs "unmodelled" with
      | none => pure none
      | some (.str why) => pure (some why)
      | some v => .error s!"{name}: unmodelled {repr v}, not a string"
    if hasMode files && (unmodelled.isNone || os.isNone) then
      .error s!"{name}: a Mode entry needs os: \"unix\" and unmodelled"
    if files.any (fun | .variant "Fifo" _ => true | _ => false) && os.isNone then
      .error s!"{name}: a Fifo entry needs os: \"unix\""
    let rootDir ← match field fs "rootDir" with
      | none => pure none
      | some (.str d) => pure (some (splitPath d))
      | some v => .error s!"{name}: rootDir {repr v}, not a string"
    pure { name, tree := ⟨tree⟩, root := splitPath root, mode,
           should := field fs "should" == some (.variant "True" []),
           expect := ← expect e, rootDir, ecosystem, unmodelled }
  | v => .error s!"not a case: {repr v}"

def contains (s part : String) : Bool := (s.splitOn part).length > 1

def showResult : Except Err (List String) → String
  | .ok ps => s!"Ok {ps}"
  | .error e => s!"Err {e.code}: {e.message}"

/-- A read the resolver may make (R7): a package's three files, or a schema file. -/
def allowedRead (p : Path) : Bool :=
  match p.getLast? with
  | some n => n == "package.haus" || n == "schema.haus" || n == "package.json" || n.endsWith ".schema.haus"
  | none => false

/-- Runs a case: `none` if it passes, else why not. Also the outcome, for printing. -/
def check (c : Case) : Option String × Outcome :=
  let o := compile c.tree { mode := c.mode, root := c.rootDir } c.root
  let bad := o.reads.filter (!allowedRead ·)
  let twice := o.reads.filter fun p => o.reads.count p > 1
  let verdict :=
    if !bad.isEmpty then some s!"read {bad.map showPath}"
    else if !twice.isEmpty then some s!"read twice: {twice.map showPath}"
    else match c.expect, o.result with
    | .ok want, .ok got => if want == got then none else some s!"expected Ok {want}, got Ok {got}"
    | .err code mentions hides, .error e =>
      if e.code.name != code then some s!"expected {code}, got {showResult o.result}"
      else match mentions.filter (!contains e.message ·), hides.filter (contains e.message ·) with
        | [], [] => none
        | missing, [] => some s!"the message doesn't mention {missing}: {e.message}"
        | _, shown => some s!"the message shows {shown}: {e.message}"
    | .ok want, .error _ => some s!"expected Ok {want}, got {showResult o.result}"
    | .err code _ _, .ok got => some s!"expected Err {code}, got Ok {got}"
  (verdict, o)

/-! ## What the suite can't express

FIFOs, cycles of links, the limits, and two checks that need no package. -/

section Examples

private def f (p : String) (text : String) : Value := .variant "File" [.str p, .str text]
private def pkg (dir name version schema : String) : Value := .variant "Package" [.str dir, .str name, .str version, .str schema]
private def lnk (p target : String) : Value := .variant "Link" [.str p, .str target]

/-- The code of the result of resolving `app/app.schema.haus` in the tree of `files` plus `extra`. -/
private def codeOf (files : List Value) (extra : List (Path × Entry) := []) (mode : Mode := { packages := [["vendor", "common"]] })
    (limits : Limits := {}) (root : Option Path := none) : String :=
  match files.foldlM addFile [] with
  | .error e => s!"bad tree: {e}"
  | .ok es =>
    match (resolveIn ⟨es ++ extra⟩ { mode, limits, root } ["app", "app.schema.haus"]).result with
    | .ok ps => s!"ok {ps}"
    | .error e => e.code.name

private def app (text : String) : Value := f "app/app.schema.haus" text
private def common : Value := pkg "vendor/common" "@acme/common" "1.0.0" "type Address = { city: String }"

-- A FIFO as schema.haus is not opened (it would block).
#guard codeOf [app "import @acme/common@1 (Address)\ntype Root = Address",
  f "vendor/common/package.haus" "{ name: \"@acme/common\", version: \"1.0.0\" }"]
  [(["vendor", "common", "schema.haus"], .other)] == "package-path"
-- A FIFO named like a schema file, imported by an application file.
#guard codeOf [app "import ./x (X)\ntype Root = X"] [(["app", "x.schema.haus"], .other)] (mode := {}) == "import-not-found"
#guard codeOf [app "import ./x (X)\ntype Root = X", f "app/x.schema.haus" "type X = Int"] (mode := {}) == "ok []"
-- An application file importing itself through a link: a relative import follows no link.
#guard codeOf [app "import ./self (Root)", lnk "app/self.schema.haus" "app.schema.haus"] (mode := {}) == "import-not-found"
-- A link in the middle of a relative import's path, to a directory inside the root: not followed.
#guard codeOf [app "import ./lib/x (X)\ntype Root = X", lnk "app/lib" "shared", f "app/shared/x.schema.haus" "type X = Int"]
  (mode := {}) == "import-not-found"
#guard codeOf [app "import ./shared/x (X)\ntype Root = X", lnk "app/lib" "shared", f "app/shared/x.schema.haus" "type X = Int"]
  (mode := {}) == "ok []"
-- An imported type the package doesn't define.
#guard codeOf [app "import @acme/common@1 (Adress)\ntype Root = Adress", common] == "unknown-import"
-- The limits: schema files, their size, entries in a folder.
#guard codeOf [app "import @acme/common@1 (Address)\ntype Root = Address", common] (limits := { files := 1 }) == "too-many-files"
#guard codeOf [app "import @acme/common@1 (Address)\ntype Root = Address", common] (limits := { files := 2 }) == "ok [@acme/common@1.0.0]"
#guard codeOf [app "import @acme/common@1 (Address)\ntype Root = Address", common] (limits := { schemaFile := 20 }) == "file-too-large"
#guard codeOf [app "import @acme/common@1 (Address)\ntype Root = Address", common, f "vendor/README.md" ""]
  (mode := { folders := [["vendor"]] }) (limits := { folderEntries := 1 }) == "too-many-files"
-- A manifest of more than 64 KiB.
#guard codeOf [app "import @acme/common@1 (Address)\ntype Root = Address", common] (limits := { manifest := 10 }) == "package-manifest"
-- A standard module is none of the files.
#guard codeOf [app "import std/time (Date)\nimport std/uuid (Uuid)\ntype Root = { at: Date, id: Uuid }"] (mode := {}) (limits := { files := 1 }) == "ok []"

/-- `codeOf` for `app/app.schema.haus`, which imports `./sub/x`, in a tree where every text is ASCII; with the files opened. -/
private def twoFiles (x : List UInt8) (limits : Limits) (extra : List (Path × Entry) := []) : String × Nat :=
  let es := [(["app"], .dir), (["app", "app.schema.haus"], .file (bytesOf twoFilesApp)), (["app", "sub"], .dir), (["app", "sub", "x.schema.haus"], .file x)]
  let o := resolveIn ⟨es ++ extra⟩ { mode := {}, limits } ["app", "app.schema.haus"]
  (match o.result with | .ok ps => s!"ok {ps}" | .error e => e.code.name, o.reads.length)
where twoFilesApp : String := "import ./sub/x (X)\ntype Root = X"

private def x : List UInt8 := bytesOf "type X = Int"
/-- Not UTF-8: a file that is read is `invalid-utf8`. -/
private def notText : List UInt8 := List.replicate x.length 255

-- One schema file too many is not opened, and one text too many is not read: the code shows it.
#guard twoFiles notText {} == ("invalid-utf8", 2)
#guard twoFiles notText { files := 1 } == ("too-many-files", 1)
#guard twoFiles x { texts := 32 + 12 } == ("ok []", 2) && twoFiles notText { texts := 32 + 11 } == ("too-many-files", 2)
-- A file over both limits is too large itself.
#guard (twoFiles (List.replicate 33 32) { schemaFile := 32, texts := 32 }).1 == "file-too-large"
-- The entries of the directories listed, `app` (2) and `app/sub` (1), each once: the walk lists both, then the check for a package again.
#guard (twoFiles x { dirEntries := 3 }).1 == "ok []" && twoFiles notText { dirEntries := 2 } == ("too-many-files", 1)
#guard (twoFiles x { dirEntries := 3 } [(["app", "sub", "y"], .other)]).1 == "too-many-files"

/-- `app` importing `@acme/common` from the folder `vendor`, where its `package.json` gives another version: the code, and what is over the limit. -/
private def inFolder (limits : Limits) (over : String := "") : String :=
  match [app "import @acme/common@1 (Address)\ntype Root = Address", common,
      .variant "Npm" [.str "vendor/common", .record [("version", .str "2.0.0")]]].foldlM addFile [] with
  | .error e => e
  | .ok es => match (resolveIn ⟨es⟩ { mode := { folders := [["vendor"]] }, limits } ["app", "app.schema.haus"]).result with
    | .ok ps => s!"ok {ps}"
    | .error e => if over.isEmpty || contains e.message over then e.code.name else e.message

-- No lenient step goes on over a limit of the whole build: the manifest (37 bytes) and its `package.json` (19) end it, as the entry file does.
#guard inFolder {} == "import-not-found"
#guard inFolder { texts := 36 } "with vendor/common/package.haus" == "too-many-files"
#guard inFolder { texts := 37 + 18 } "with vendor/common/package.json" == "too-many-files"
#guard inFolder { texts := 37 + 19 } "with app/app.schema.haus" == "too-many-files"
-- The folder has its own limit; its subdirectory, of three entries, counts.
#guard inFolder { dirEntries := 3 } == "import-not-found" && inFolder { dirEntries := 2 } "with vendor/common" == "too-many-files"
-- What is built in counts nothing.
#guard match (compile ⟨[(["a.schema.haus"], .file (bytesOf "import @haus-fmt/net (Ip)\ntype A = Ip"))]⟩ { mode := {}, limits := { texts := 37, dirEntries := 0 } } ["a.schema.haus"]).result with
  | .ok ps => ps.length == 1
  | .error _ => false

-- A relative import of a file next to a package directory, whose name starts like it: not in the package.
#guard codeOf [app "import ../vendor/common-extra/x (X)\ntype Root = X", common, f "vendor/common-extra/x.schema.haus" "type X = Int"] (root := some []) == "ok []"
-- The root (§13.3): by default the entry file's directory; `..` above it is rejected before anything is looked at.
#guard codeOf [app "import ../vendor/common-extra/x (X)\ntype Root = X", common, f "vendor/common-extra/x.schema.haus" "type X = Int"] == "import-outside-root"
#guard codeOf [app "import ../nowhere/x (X)\ntype Root = X"] (mode := {}) == "import-outside-root"
-- A root option that doesn't contain the entry file.
#guard codeOf [app "type Root = Int", common] (root := some ["vendor"]) == "import-outside-root"

/-- Resolving the entry file `root` in the tree of `files`: the packages, or the error's code and message. -/
private def runAt (files : List Value) (root : String) (mode : Mode := {}) (rootOpt : Option Path := none) :
    String :=
  match files.foldlM addFile [] with
  | .error e => s!"bad tree: {e}"
  | .ok es =>
    match (resolveIn ⟨es⟩ { mode, root := rootOpt } (splitPath root)).result with
    | .ok ps => s!"ok {ps}"
    | .error e => s!"{e.code.name}: {e.message}"

private def orders (dir version schema : String) : Value := pkg dir "@acme/orders" version schema

-- A package's schema.haus as the entry file, and a copy given by its directory that is byte for byte the same: one package.
#guard runAt [orders "vendor/orders" "1.0.0" "type Order = Int", orders "other/orders" "1.0.0" "type Order = Int"]
  "vendor/orders/schema.haus" { packages := [["other", "orders"]] } == "ok [@acme/orders@1.0.0]"
-- The same version with another schema.haus: a second package, named by the entry's directory from the root's parent.
private def twoOrders : String :=
  runAt [orders "vendor/orders" "1.0.0" "type Order = Int", orders "other/orders" "1.0.0" "type Order = String"]
    "vendor/orders/schema.haus" { packages := [["other", "orders"]] }
#guard twoOrders.startsWith "duplicate-package" && contains twoOrders "in orders, the schema file's" &&
  contains twoOrders "with other files"
-- The entry's package is named by its directory's path from the root's parent: proj/vendor/orders with the root proj.
#guard contains (runAt [f "proj/vendor/orders/package.haus" "{ name: \"orders\", version: \"1.0.0\" }",
    f "proj/vendor/orders/schema.haus" "type Order = Int"] "proj/vendor/orders/schema.haus" (rootOpt := some ["proj"]))
  "the package.haus of proj/vendor/orders"
-- A schema.haus whose directory has no package.haus is a file, with no package.
#guard runAt [f "x/schema.haus" "type Root = Int"] "x/schema.haus" == "ok []"
-- The names on the entry's path are checked after the root option: a root that doesn't contain the entry comes first.
#guard (runAt [f "a b/app.schema.haus" "type Root = Int", f "lib/x.schema.haus" "type X = Int"] "a b/app.schema.haus"
  (rootOpt := some ["lib"])).startsWith "import-outside-root"
#guard (runAt [f "a b/app.schema.haus" "type Root = Int"] "a b/app.schema.haus" (rootOpt := some [])).startsWith
  "import-not-found"
-- Names above the root are not on the entry's path from the root.
#guard runAt [f "a b/app.schema.haus" "type Root = Int"] "a b/app.schema.haus" == "ok []"
-- An import above the root: its path from the root, computed on the text, starts with `..`.
#guard contains (runAt [f "proj/app/a.schema.haus" "import ../../elsewhere/s (S)\ntype Root = S"] "proj/app/a.schema.haus")
  "(../../elsewhere/s.schema.haus from the root)"
#guard contains (runAt [f "proj/app/a.schema.haus" "import ../../elsewhere/s (S)\ntype Root = S"] "proj/app/a.schema.haus"
  (rootOpt := some ["proj"])) "(../elsewhere/s.schema.haus from the root)"

end Examples

end Haus.Packages.Suite
