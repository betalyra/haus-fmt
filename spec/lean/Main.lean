import Haus.Stream.Bytes
import Haus.Canonical
import Haus.Built
import Haus.Layout.Pretty
import Haus.Layout.Format
import Haus.Json.SchemaBased
import Haus.Schema.Secrets
import Haus.Packages.Suite
import Haus.Stream.Limited
import Haus.SchemaFile.Instances
import Lean.Data.Json

/-!
`haus-ref`: the reference parser on the command line.

    haus-ref FILE          print FILE's values as self-describing JSON Lines (spec §16.2):
                           one envelope per value
    haus-ref --suite DIR   run the conformance suite in DIR (valid/ and invalid/)
    haus-ref --batch DIR N for DIR/00000.haus … DIR/{N-1}.haus, one line each:
                           `ok <values>` (in the encoding fuzz/ compares parsers in)
                           or `err <line> <column> <code> <reason>` (fuzz/; the code of spec §17)
    haus-ref --canonical FILE     the canonical form of each value in FILE, one per line (spec §12)
    haus-ref --canonical-batch DIR N  like --batch, printing `ok ["<canonical>", …]` (fuzz/)
    haus-ref --compact FILE       FILE's values in the compact layout from values (spec §11,
                                  `Layout.compactAll`): one per line, a comma after each when
                                  there is more than one; numbers normalized, keys in source order
    haus-ref --minimised FILE     the same in the minimised layout (`Layout.minimisedAll`)
    haus-ref --pretty FILE [INDENT WIDTH]  the same in the pretty layout without comments
                                  (`Layout.prettyAll`; default indent 2, width 80)
    haus-ref --write-batch LAYOUT [--stream] DIR N  like --batch, writing each file's values
                                  in LAYOUT (`compact`, `minimised`, or `pretty [INDENT WIDTH]`):
                                  `ok {"values": [<each value alone>, …], "file": <the
                                  file>}`; with `--stream`, the file written as a stream, a
                                  comma after a single value too (fuzz/, the value writers)
    haus-ref --time TYPE TEXT     whether TEXT is a valid std/time TYPE (exit 0 or 1)
    haus-ref --time-batch FILE    for each line `TYPE HEX` of FILE (the text as hex-encoded
                                  UTF-8): `ok` or `no` (fuzz/)
    haus-ref --schema-suite DIR [TYPES]  run the schema suite in DIR (spec §14, §15): each
                                  NAME.schema.haus read by the Lean schema-file checker,
                                  invalid/ rejected with its codes, and the cases again with
                                  the types in TYPES (default schema-suite.haus, written by
                                  scripts/schema-types.ts --haus; a TYPES file whose name
                                  ends in .json is the same as JSON, here and below)
    haus-ref --schema-batch TYPES FILE   for each line `SUITE TYPE HEX` of FILE (a value's haus
                                  text as hex-encoded UTF-8): `ok <canonical form of the
                                  encoded result>` or `err <place> <code> <reason>` (fuzz/;
                                  `-` for an error without a code). The batches encode and
                                  write with revealSecrets (spec §15)
    haus-ref --json-suite DIR [TYPES]    run the JSON suite in DIR (spec §16) with the resolved
                                  types in TYPES (default json-suite.haus); the
                                  self-describing cases include every DIR/../valid/NAME.jsonl
    haus-ref --json-batch TYPES FILE     schema-based JSON (spec §16.3): for each line
                                  `SUITE TYPE HEX` (a value's haus text): decode, write:
                                  `ok <JSON>` or `err <place> <code> <reason>`
    haus-ref --json-read-batch TYPES FILE  for each line `SUITE TYPE HEX` (JSON text): read with
                                  the type: `ok <canonical form of the encoded result>` or
                                  `err <place> <code> <reason>` (an error in the text at `$`)
    haus-ref --haus-json-batch FILE      self-describing JSON (spec §16.2): for each line `HEX`
                                  (a haus value): `ok <JSON>` (the envelope) or `err $ - <reason>`
    haus-ref --haus-json-read-batch FILE  for each line `HEX` (JSON text, an envelope):
                                  `ok <canonical form>` or `err $ <code> <reason>`
    haus-ref --import-batch FILE         the same for the JSON import (spec §16.1)
    haus-ref --limits-batch FILE         each line `DEPTH NUMBERLENGTH EXPONENT TEXTLENGTH KIND HEX`
                                  with limits of its own (spec §7; fuzz/README.md, "Limits"): KIND is
                                  `parse` (one value), `stream`, `json-read`, `json-import`,
                                  `json-lines`, or `write` (parsed with the default limits, then
                                  built with the case's): `ok <canonical forms>`, a comma between
                                  two, or `err <place> <code> <reason>`, the place being
                                  `<line>:<column>` for `parse` and `stream`, else a path in the
                                  JSON, and for an error in its text `:<line>:<column>` after it
    haus-ref --packages FILE [CASE]      run the package suite FILE (test-suite/packages/cases.haus,
                                  spec §13.3) with the reference resolver, or only the case
                                  CASE, printing its result and the files it read
    haus-ref --packages-batch FILE       the import fuzzer: each case of FILE (that format, `expect`
                                  ignored) as `ok [packages]`, `err <code>` or `skip <why>`
    haus-ref --stream-suite DIR          run the stream suite DIR/limits.cases.haus (spec §6, §7)
                                  with the reference stream reader, each case whole, one
                                  character at a time and split at every position, and
                                  `whole` by parsing the text whole; then DIR/typed.cases.haus
                                  with DIR/typed.schema.haus (spec §15, "Streams"); then
                                  DIR/document.cases.haus, each text as a single document
    haus-ref --positions FILE            the error positions FILE (test-suite/positions/cases.haus,
                                  spec §8): code, line and column of each text parsed whole,
                                  or as a single document where the case says `document: True`
    haus-ref --equality FILE             equals and compare (test-suite/equality/cases.haus, spec
                                  §2, §12) in both directions; compare from the canonical forms
    haus-ref --format-options FILE       the pretty layout's options (test-suite/format/
                                  options.cases.haus, spec §11) with `Layout.prettyAll`
    haus-ref --format-batch STYLE INDENT WIDTH [--stream] DIR N  like --batch, reformatting
                                  each file with the standard formatter (`Format.format`, spec
                                  §11: comments, blank lines and spellings kept) in STYLE
                                  (`pretty`, `compact`, `minimised`; `--stream`: the files are
                                  streams): `ok <the text as a JSON string>`, the parser's
                                  `err <line> <column> <code> <reason>`, or `crash <reason>`
                                  for a bug of the model (fuzz/, the formatters)
    haus-ref --format-suite DIR          run the format suite DIR (test-suite/format) with
                                  `Format.format`: every check of its README, for cases/,
                                  examples/ and valid/, and options.cases.haus

std/time (`--time`, `--time-batch`) is checked by the rule engine on
`spec/std/time.schema.haus` (`Haus.Time.check`). The rule language's own
batch runner is the second executable, `haus-rulelang` (`RuleLang.lean`).
-/

open Haus Lean

/--
The encoding the fuzzer compares parsers in (`suiteJson` in
fuzz/README.md, "The line formats"): self-describing JSON's forms (spec §16.2) without the
underscores and without the envelope.
-/
partial def toJson : Value → Json
  | .num t => Json.mkObj [("num", Json.str t)]
  | .str s => Json.str s
  | .bytes bs => Json.mkObj [("bytes", Json.str (String.join (bs.map hex)))]
  | .arr xs => Json.arr (xs.map toJson).toArray
  | .record fs => Json.mkObj [("rec", Json.mkObj (fs.map fun (k, v) => (k, toJson v)))]
  | .variant t [] => Json.mkObj [("tag", Json.str t)]
  | .variant t xs => Json.mkObj [("tag", Json.str t), ("args", Json.arr (xs.map toJson).toArray)]
where
  hex (b : UInt8) : String :=
    let d := Nat.toDigits 16 b.toNat
    String.ofList (if d.length < 2 then '0' :: d else d)

/-- Line and column (1-based, in characters) of an error. -/
def position (input : Text) (e : Parser.Error) : Nat × Nat :=
  JSON.lineColumn input e.remaining

/-- One result of `--batch`. -/
def batchLine (bytes : ByteArray) : String :=
  match String.fromUTF8? bytes with
  | none => s!"err 0 0 {Code.invalidUtf8} invalid UTF-8"
  | some s =>
      let t := s.toList
      match Parser.parseText {} t with
      | .ok vs => s!"ok {(Json.arr (vs.map toJson).toArray).compress}"
      | .error e =>
          let (l, c) := position t e
          -- One line per case: line breaks in the reason (from a quoted key, say) as \n.
          s!"err {l} {c} {e.code} {(e.reason.replace "\r" "\\r").replace "\n" "\\n"}"

/-- One result of `--canonical-batch`: the canonical form of each value, as JSON strings. -/
def canonicalLine (bytes : ByteArray) : String :=
  match String.fromUTF8? bytes with
  | none => s!"err 0 0 {Code.invalidUtf8} invalid UTF-8"
  | some s =>
      match Parser.parseText {} s.toList with
      | .ok vs => s!"ok {(Json.arr (vs.map fun v => Json.str (String.ofList (Canonical.canonical v))).toArray).compress}"
      | .error _ => batchLine bytes

/--
One result of `--write-batch`: the values written in a layout from values
(spec §11), each on its own (`value` with no line break after it) and the
whole file (`compactAll`, `minimisedAll`, `prettyAll`), as JSON strings:
`ok {"values": […], "file": …}` (with `--stream`, the file written as a
stream: a comma after a single value too).
-/
def writeLine (value : Value → Text) (file : List Value → Text) (bytes : ByteArray) : String :=
  match String.fromUTF8? bytes with
  | none => batchLine bytes
  | some s =>
      match Parser.parseText {} s.toList with
      | .ok vs =>
          let values := Json.arr (vs.map fun v => Json.str (String.ofList (value v))).toArray
          s!"ok {(Json.mkObj [("values", values), ("file", Json.str (String.ofList (file vs)))]).compress}"
      | .error _ => batchLine bytes

def writeUsage := "usage: haus-ref --write-batch (compact | minimised | pretty [INDENT WIDTH]) [--stream] DIR N"

/--
The layout `--write-batch` writes: compact, minimised, or pretty with the
options, and whether the values are written as a stream (`--stream`, §11).
-/
def writeLayout (args : List String) : Option ((Value → Text) × (List Value → Text)) :=
  let stream := args.contains "--stream"
  match args.filter (· != "--stream") with
  | ["compact"] => some (Layout.compact, (Layout.compactAll · stream))
  | ["minimised"] => some (Layout.minimised, (Layout.minimisedAll · stream))
  | ["pretty"] => some (Layout.pretty {} [] 0, Layout.prettyAll { stream })
  | ["pretty", indent, width] => do
      let o ← Layout.Options.make? (← indent.toNat?) (← width.toNat?) stream
      some (Layout.pretty o [] 0, Layout.prettyAll o)
  | _ => none

def runBatch (line : ByteArray → String) (dir : System.FilePath) (n : Nat) : IO UInt32 := do
  let out ← IO.getStdout
  for i in [0:n] do
    let name := String.ofList (List.replicate (5 - (toString i).length) '0') ++ toString i
    out.putStrLn (line (← IO.FS.readBinFile (dir / s!"{name}.haus")))
  return 0

/-- Decode UTF-8 and parse: the values, or the error's code (spec §17) and its message. -/
def parseCoded (bytes : ByteArray) (L : Limits := {}) : Except (Code × String) (List Value) :=
  match String.fromUTF8? bytes with
  | none => .error (.invalidUtf8, "invalid UTF-8")
  | some s =>
      let t := s.toList
      match Parser.parseText L t with
      | .ok vs => .ok vs
      | .error e => let (l, c) := position t e; .error (e.code, s!"{e.reason} at {l}:{c}")

/-- Decode UTF-8 and parse. -/
def parseBytes (bytes : ByteArray) (L : Limits := {}) : Except String (List Value) :=
  (parseCoded bytes L).mapError fun (code, message) => s!"{message} [{code}]"

instance : ToString JSON.Error := ⟨fun e => s!"{e.reason} [{e.code}]"⟩

def jsonText (j : Haus.JSON) : String := String.ofList (Haus.JSON.write j)

def canonicalText (v : Value) : String := String.ofList (Canonical.canonical v)

/-- Two lists of values, equal pairwise (§2). -/
def valuesEquiv (got want : List Value) : Bool :=
  got.length == want.length && (got.zip want).all fun (a, b) => Value.equiv a b

/--
`valid/NAME.jsonl`: the file's values as self-describing JSON Lines (spec
§16.2), one envelope per value. Each line must be, as data, what writing the
value gives, and reading the lines must give the values back.
-/
def validJsonLines (text : String) (vs : List Value) : Option String :=
  match Haus.JSON.parseLines {} text.toList with
  | .error e => some s!"not JSON Lines: {e}"
  | .ok js =>
    if js.length != vs.length then some s!"{js.length} lines for {vs.length} values" else
    match (js.zip vs).findSome? fun (j, v) =>
      if Haus.JSON.equiv (Haus.JSON.hausJson v) j then none else some s!"wrote {jsonText (Haus.JSON.hausJson v)}" with
    | some e => some e
    | none =>
      match Haus.JSON.readHausJsonLines {} text.toList with
      | .error e => some s!"rejected: {e}"
      | .ok ws =>
        if ws.length == vs.length && (ws.zip vs).all fun (w, v) => Value.equiv w v then none
        else some s!"read {ws.map canonicalText}"

def runSuite (dir : System.FilePath) : IO UInt32 := do
  let mut failures : Array String := #[]
  let mut count := 0
  for entry in (← (dir / "valid").readDir).qsort (·.fileName < ·.fileName) do
    let some name := entry.fileName.dropSuffix? ".haus" | continue
    count := count + 1
    -- valid/NAME.jsonl: the expected values, as self-describing JSON Lines.
    let expected ← IO.FS.readFile (dir / "valid" / s!"{name}.jsonl")
    match parseBytes (← IO.FS.readBinFile entry.path) with
    | .ok vs =>
        if let some e := validJsonLines expected vs then failures := failures.push s!"valid/{name}: {e}"
        -- The canonical form of each value, one per line (spec §12).
        let file := dir / "valid" / s!"{name}.canonical"
        if ← file.pathExists then
          let canonical := String.join (vs.map fun v => String.ofList (Canonical.canonical v) ++ "\n")
          if canonical != (← IO.FS.readFile file) then
            failures := failures.push s!"valid/{name}.canonical: got {canonical}"
    | .error e => failures := failures.push s!"valid/{name}: rejected: {e}"
  for entry in (← (dir / "invalid").readDir).qsort (·.fileName < ·.fileName) do
    let some name := entry.fileName.dropSuffix? ".haus" | continue
    count := count + 1
    -- invalid/NAME.error: the code it must be rejected with (spec §17).
    let want := (← IO.FS.readFile (dir / "invalid" / s!"{name}.error")).trimAscii.toString
    match parseCoded (← IO.FS.readBinFile entry.path) with
    | .ok vs => failures := failures.push s!"invalid/{name}: accepted: {(Json.arr (vs.map toJson).toArray).compress}"
    | .error (code, message) =>
      if code.name != want then failures := failures.push s!"invalid/{name}: {code} instead of {want}: {message}"
  for f in failures do IO.println f
  IO.println s!"{count - failures.size}/{count} passed"
  return if failures.isEmpty then 0 else 1

def timeType? (name : String) : Option Time.TimeType :=
  Time.TimeType.all.find? (·.name == name)

/-- The bytes of hex text. -/
def unhex (hex : String) : ByteArray :=
  let digit (c : Char) : Nat := if c.isDigit then c.toNat - '0'.toNat else c.toNat - 'a'.toNat + 10
  let cs := hex.toList.toArray
  ⟨(Array.range (cs.size / 2)).map fun i => UInt8.ofNat (digit cs[2 * i]! * 16 + digit cs[2 * i + 1]!)⟩

/-- One line of `--time-batch`: `TYPE HEX`. -/
def timeLine (line : String) : String :=
  match line.splitOn " " with
  | [ty, hex] =>
      match timeType? ty, String.fromUTF8? (unhex hex) with
      | some t, some text => if Time.check t text.toList then "ok" else "no"
      | none, _ => s!"err unknown type {ty}"
      | _, none => "err invalid UTF-8"
  | _ => "err bad line"

def runTimeBatch (file : System.FilePath) : IO UInt32 := do
  let out ← IO.getStdout
  for line in (← IO.FS.lines file) do
    if !line.isEmpty then out.putStrLn (timeLine line)
  return 0

/-! ## Schema decoding (spec §15) -/

/-- Converting types: the definitions made for the prelude's `Maybe` so far. -/
abbrev TyM := StateT (List (String × Schema.Ty)) (Except String)

/-- The fields of a record that `scripts/schema-types.ts` writes: `closed`, `optional` and `uuid` are `Bool`s, the rest strings, arrays and records. -/
def at? (k : String) : Value → Option Value
  | .record fs => fs.lookup k
  | _ => none

def valueAt (k : String) (v : Value) : Except String Value :=
  match at? k v with
  | some x => .ok x
  | none => .error s!"no {k}: {canonicalText v}"

def textOf : Value → Except String String
  | .str s => .ok s
  | v => .error s!"not a string: {canonicalText v}"

def boolOf : Value → Except String Bool
  | .variant "True" [] => .ok true
  | .variant "False" [] => .ok false
  | v => .error s!"not a Bool: {canonicalText v}"

def listOf : Value → Except String (List Value)
  | .arr xs => .ok xs
  | v => .error s!"not an array: {canonicalText v}"

/--
A type as `scripts/schema-types.ts` writes it. With `prelude`, the
prelude's `Bool` and `Maybe` are kept apart from a schema's own variants of
the same shape (spec §16.3): `Bool` is the name `Bool` (defined by
`readSuites`), and each use of `Maybe` a definition of its own, named
`Maybe#k` (`Schema.preludeMaybe`), so that it also keeps the place it is
written in.
-/
partial def tyOfM (prelude : Bool) (v : Value) : TyM Schema.Ty := do
  let go := tyOfM prelude
  if let some name := at? "builtin" v then
    let name ← textOf name
    if prelude && name == "Bool" then return .ref "Bool"
    return ← builtin name
  if let some name := at? "time" v then
    let name ← textOf name
    let some k := Time.TimeType.all.find? (·.name == name) | throw s!"unknown std/time type {name}"
    return .time k
  if (at? "uuid" v).isSome then return .uuid
  if let some name := at? "ref" v then return .ref (← textOf name)
  if let some t := at? "array" v then return .array (← go t)
  if let some t := at? "map" v then return .map (← go t)
  if let some t := at? "maybe" v then
    let a ← go t
    if !prelude then return .maybe a
    let n := s!"Maybe#{(← get).length}"
    modify (· ++ [(n, .maybe a)])
    return .ref n
  if let some t := at? "secret" v then return .secret (← go t)
  if let some r := at? "record" v then
    let (closed, fields) ← record r
    return .record closed fields
  if let some x := at? "variant" v then
    let cases ← (← listOf (← valueAt "cases" x)).mapM fun c => do
      let tag ← textOf (← valueAt "tag" c)
      let p ← valueAt "payload" c
      if p == .str "none" then return Schema.Case.bare tag
      -- A record case written by name: the model finds the record itself (`Case.resolve`).
      if let some t := at? "named" p then return .named tag (← go t)
      if let some r := at? "record" p then
        let (cl, fields) ← record r
        return .record tag cl fields
      return .positional tag (← (← listOf (← valueAt "positional" p)).mapM go)
    return .variant (← boolOf (← valueAt "closed" x)) cases
  throw s!"not a type: {canonicalText v}"
where
  builtin : String → Except String Schema.Ty
    | "String" => pure .string | "Bytes" => pure .bytes | "Bool" => pure .bool
    | "Int" => pure (.int .int) | "Decimal" => pure .decimal | "Any" => pure .any
    | "Float32" => pure (.float .f32) | "Float64" => pure (.float .f64)
    | "Int8" => pure (.int (.signed 8)) | "Int16" => pure (.int (.signed 16))
    | "Int32" => pure (.int (.signed 32)) | "Int64" => pure (.int (.signed 64))
    | "UInt8" => pure (.int (.unsigned 8)) | "UInt16" => pure (.int (.unsigned 16))
    | "UInt32" => pure (.int (.unsigned 32)) | "UInt64" => pure (.int (.unsigned 64))
    | name => throw s!"unknown built-in type {name}"
  record (r : Value) : TyM (Bool × List Schema.Field) := do
    let fields ← (← listOf (← valueAt "fields" r)).mapM fun f => do
      return Schema.Field.mk (← textOf (← valueAt "key" f)) (← boolOf (← valueAt "optional" f)) (← tyOfM prelude (← valueAt "type" f))
    return (← boolOf (← valueAt "closed" r), fields)

/--
A TYPES file: one haus value, or, when its name ends in `.json`, the same as
JSON (the fuzzers', `scripts/schema-types.ts` without `--haus`), read by the
model's JSON import (spec §16.1). A type written out can nest deeper than the
default 256 levels, so both are read with the 512 that the script writes.
-/
def readTypes (file : System.FilePath) : IO Value := do
  let bytes ← IO.FS.readBinFile file
  let L : Limits := { maxDepth := 512 }
  let bad {α : Type} (why : String) : IO α := throw (IO.userError s!"{file}: {why}")
  if file.extension == some "json" then
    let some text := String.fromUTF8? bytes | bad "invalid UTF-8"
    match Haus.JSON.readImport L text.toList with
    | .ok v => return v
    | .error e => bad s!"{e}"
  else match parseBytes bytes L with
    | .ok [v] => return v
    | .ok vs => bad s!"{vs.length} values, not one"
    | .error e => bad s!"{e}"

/--
Each suite of a TYPES file: its environment, or why its schema file was
rejected. With `prelude`, the prelude's `Bool` and `Maybe` are kept apart
by name (`tyOfM`), for the JSON mappings.
-/
def readSuites (file : System.FilePath) (prelude : Bool := false) :
    IO (List (String × Except String Schema.Env)) := do
  let suites ← IO.ofExcept (valueAt "suites" (← readTypes file) >>= listOf)
  suites.mapM fun s => IO.ofExcept do
    let name ← textOf (← valueAt "name" s)
    if let some e := at? "error" s then return (name, .error (← textOf e))
    let convert (d : Value) : TyM (String × Schema.Ty) := do
      let [k, t] ← listOf d | throw s!"not a definition: {canonicalText d}"
      return (← textOf k, ← tyOfM prelude t)
    let (defs, made) ← ((← listOf (← valueAt "defs" s)).mapM convert).run []
    -- The prelude's `Bool` and each use of its `Maybe`, by name.
    let defs := if prelude then defs ++ made ++ [("Bool", Schema.Ty.bool)] else defs
    return (name, .ok ⟨defs⟩)

/--
Decode with a named type, then encode with `revealSecrets` (spec §15,
"Encoding a secret"): the canonical form of the result (spec §12).
-/
def decodeCanonical (env : Schema.Env) (type : String) (v : Value) : Except Schema.Error String :=
  (Schema.decode env (.ref type) v).map fun x => String.ofList (Canonical.canonical (Schema.encode x))

/-- The strings of a case's field `secrets`: the places of its secrets (§15). -/
def secretsField (fs : List (String × Value)) : List String :=
  match fs.lookup "secrets" with
  | some (.arr xs) => xs.filterMap fun | .str s => some s | _ => none
  | _ => []

/--
A case of `NAME.cases.haus`: `Ok { type, input, output?, secrets? }` or
`Err { type, input, code, path }`; for `Err`, the code (spec §17) and the
place (spec §15); for `Ok`, the places of the secrets.
-/
def schemaCase : Value → Option (Bool × String × Value × Value × String × String × List String)
  | .variant tag [.record fs] => do
    let ok ← if tag == "Ok" then some true else if tag == "Err" then some false else none
    let .str type ← fs.lookup "type" | none
    let input ← fs.lookup "input"
    let (code, path) ← match ok, fs.lookup "code", fs.lookup "path" with
      | true, _, _ => some ("", "")
      | false, some (.str c), some (.str p) => some (c, p)
      | false, _, _ => none
    return (ok, type, input, (fs.lookup "output").getD input, code, path, secretsField fs)
  | _ => none

/-- An error's code as the batch runners print it: `-` for none. -/
def codeText : Option Code → String
  | some c => c.name
  | none => "-"

/--
Encoding without `revealSecrets` (spec §15, "Encoding a secret"): with
`secrets`, the places of the case's secrets, it must fail with
`cannot-encode` at one of them; without, it must succeed. `none` when it
does as the case says. `write` encodes the decoded value without the option.
-/
def secretVerdict (secrets : List String) : Except Schema.Error α → Option String
  | .ok _ => if secrets.isEmpty then none else some s!"written without revealSecrets, expected cannot-encode at one of {secrets}"
  | .error e =>
    if secrets.isEmpty then some s!"without revealSecrets: {e.place}: {e.reason} [{codeText e.code}]"
    else if e.code == some .cannotEncode && secrets.contains e.place then none
    else some s!"without revealSecrets: {codeText e.code} at {e.place}, expected cannot-encode at one of {secrets}"

/-- `secretVerdict` for encoding to a haus value. -/
def secretCheck (env : Schema.Env) (type : String) (v : Value) (secrets : List String) : Option String :=
  match Schema.decode env (.ref type) v with
  | .error _ => none
  | .ok x => secretVerdict secrets (Schema.encodeWith env (.ref type) false x)

/-- A decoder of values by the name of a type, and the check of its secrets. -/
structure Decoding where
  decode : String → Value → Except Schema.Error Schema.Typed
  secrets : String → Value → List String → Option String := fun _ _ _ => none

def Decoding.ofEnv (env : Schema.Env) : Decoding :=
  { decode := fun type v => Schema.decode env (.ref type) v, secrets := secretCheck env }

/-- Decoding with a compiled schema (`Haus.Compiled`), its errors in the decoder's form. -/
def Decoding.ofSchema (S : Compiled.Schema) : Decoding :=
  { decode := fun type v => match S.typeOf type with
      | none => .error { path := [], reason := s!"no type {type}", code := some .unknownType }
      | some (p, _) => (S.decode p v).1.mapError fun e => { path := e.path, reason := e.reason, code := some e.code } }

/-- The cases of a suite with a decoder: the failures. -/
def schemaCases (name : String) (D : Decoding) (cases : List Value) : Array String := Id.run do
  let canonical (type : String) (v : Value) : Except Schema.Error String :=
    (D.decode type v).map fun x => String.ofList (Canonical.canonical (Schema.encode x))
  let mut failures : Array String := #[]
  for c in cases do
    let shown := String.ofList (Canonical.canonical c)
    match schemaCase c with
    | none => failures := failures.push s!"{name}: not a case: {shown}"
    | some (true, type, input, output, _, _, secrets) =>
      match canonical type input with
      | .ok got =>
        let want := String.ofList (Canonical.canonical output)
        if got != want then failures := failures.push s!"{name}: {shown}: got {got}"
      | .error e => failures := failures.push s!"{name}: {shown}: {e.place}: {e.reason}"
      if let some f := D.secrets type input secrets then failures := failures.push s!"{name}: {shown}: {f}"
    | some (false, type, input, _, code, path, _) =>
      match canonical type input with
      | .ok got => failures := failures.push s!"{name}: {shown}: accepted as {got}"
      | .error e =>
        if codeText e.code != code then
          failures := failures.push s!"{name}: {shown}: {codeText e.code} instead of {code} ({e.place}: {e.reason})"
        else if e.place != path then
          failures := failures.push s!"{name}: {shown}: at {e.place} instead of {path} ({e.reason})"
  return failures

/-- `NAME.cases.haus` in `dir`: its values. -/
def readCases (dir : System.FilePath) (name : String) : IO (List Value) := do
  match parseBytes (← IO.FS.readBinFile (dir / s!"{name}.cases.haus")) with
  | .ok vs => pure vs
  | .error e => throw (IO.userError s!"{name}.cases.haus: {e}")

/-- The files in `dir` ending in `ext`, without it, sorted. -/
def namesIn (dir : System.FilePath) (ext : String) : IO (List String) := do
  if !(← dir.isDir) then return []
  let names := (← dir.readDir).toList.filterMap fun e =>
    if e.fileName.endsWith ext then some (e.fileName.dropEnd ext.length).toString else none
  return names.mergeSort (· ≤ ·)

/--
A schema file's bytes read by the reference's schema-file checker
(`Haus.SchemaFile.load`): decoded as UTF-8 first, with `invalid-utf8` as in
data (spec §14 shares data's text rules).
-/
def loadSchemaFile (file : System.FilePath) : IO (Except Compiled.Err Compiled.Schema) := do
  match String.fromUTF8? (← IO.FS.readBinFile file) with
  | none => return .error { code := .invalidUtf8, reason := "invalid UTF-8" }
  | some text => return Compiled.loadText text.toList

/--
The schema suite in `dir`: each `NAME.schema.haus` read by the reference's
own `load` (`Haus.Compiled.loadText`) and its `NAME.cases.haus`
decoded with it; each `invalid/NAME.schema.haus` rejected with the code in
`invalid/NAME.error`; and the cases again with the types the TypeScript
binding resolved (`types`, from `scripts/schema-types.ts`), so that both
resolutions are compared on every case.
-/
def runSchemaSuite (dir types : System.FilePath) : IO UInt32 := do
  let mut failures : Array String := #[]
  let mut skipped : Array String := #[]
  -- The schema files, read here.
  let mut count := 0
  let mut bad := 0
  for name in ← namesIn dir ".cases.haus" do
    let cases ← readCases dir name
    count := count + cases.length
    match ← loadSchemaFile (dir / s!"{name}.schema.haus") with
    | .error e =>
      bad := bad + cases.length
      failures := failures.push s!"{name}.schema.haus: rejected: {e.reason} [{e.code.name}]"
    | .ok S =>
      let fs := schemaCases name (.ofSchema S) cases
      bad := bad + fs.size
      failures := failures ++ fs
  -- Schema files the checker must reject, with their code.
  let mut invalid := 0
  let mut invalidBad := 0
  for name in ← namesIn (dir / "invalid") ".schema.haus" do
    invalid := invalid + 1
    let want := (← IO.FS.readFile (dir / "invalid" / s!"{name}.error")).trimAscii.toString
    match ← loadSchemaFile (dir / "invalid" / s!"{name}.schema.haus") with
    | .ok _ =>
      invalidBad := invalidBad + 1
      failures := failures.push s!"invalid/{name}.schema.haus: accepted, expected {want}"
    | .error e =>
      if e.code.name != want then
        invalidBad := invalidBad + 1
        failures := failures.push s!"invalid/{name}.schema.haus: {e.code.name} instead of {want} ({e.reason})"
  -- The same cases with the types of TYPES.
  let mut typed := 0
  let mut typedBad := 0
  for (name, env) in ← readSuites types do
    let cases ← readCases dir name
    match env with
    | .error e => skipped := skipped.push s!"{types}: {name}: {cases.length} cases skipped, the schema file is rejected: {e}"
    | .ok env =>
      let fs := schemaCases name (.ofEnv env) cases
      typed := typed + cases.length
      typedBad := typedBad + fs.size
      failures := failures ++ fs.map (s!"{types}: " ++ ·)
  for f in failures do IO.println f
  for s in skipped do IO.println s
  IO.println s!"{count - bad}/{count} passed, schema files read by the Lean checker"
  IO.println s!"{invalid - invalidBad}/{invalid} invalid schema files rejected with their code"
  IO.println s!"{typed - typedBad}/{typed} passed with the types of {types}"
  return if failures.isEmpty then 0 else 1

/-- One line of `--schema-batch`: `SUITE TYPE HEX`. -/
def schemaLine (suites : List (String × Except String Schema.Env)) (line : String) : String :=
  match line.splitOn " " with
  | [suite, type, hex] =>
    match suites.lookup suite, parseBytes (unhex hex) with
    | some (.ok env), .ok [v] =>
      match decodeCanonical env type v with
      | .ok got => s!"ok {got}"
      | .error e => s!"err {e.place} {codeText e.code} {(e.reason.replace "\r" "\\r").replace "\n" "\\n"}"
    | some (.ok _), _ => "err $ - not a single value"
    | some (.error _), _ => "err $ - schema rejected"
    | none, _ => s!"err $ - unknown suite {suite}"
  | _ => "err $ - bad line"

def runSchemaBatch (types file : System.FilePath) : IO UInt32 := do
  let suites ← readSuites types
  let out ← IO.getStdout
  for line in (← IO.FS.lines file) do
    if !line.isEmpty then out.putStrLn (schemaLine suites line)
  return 0

/-! ## JSON (spec §16) -/

/-- A JSON reader's or writer's error with its place and code, as the suites show it. -/
def schemaErrorText (e : Schema.Error) : String := s!"{e.place}: {e.reason} [{codeText e.code}]"

/-- A case of a JSON suite: its tag and fields. -/
def jsonCase : Value → Option (String × List (String × Value))
  | .variant tag [.record fs] => some (tag, fs)
  | _ => none

def strField (fs : List (String × Value)) (k : String) : Option String :=
  match fs.lookup k with
  | some (.str s) => some s
  | _ => none

/-- Read schema-based JSON text with a type and encode the result: its canonical form. -/
def readJsonCanonical (env : Schema.Env) (type : String) (json : String) : Except Schema.Error String :=
  (Schema.readJson {} env (.ref type) json.toList).map fun x => canonicalText (Schema.encode x)

/-- Decode a haus value with a type and write it as schema-based JSON, with `revealSecrets` (spec §15). -/
def writeSchemaBased (env : Schema.Env) (type : String) (v : Value) : Except String Haus.JSON := do
  let x ← (Schema.decode env (.ref type) v).mapError schemaErrorText
  (Schema.toJsonRevealed env (.ref type) x).mapError schemaErrorText

/-- The same without `revealSecrets`: a secret is refused, `cannot-encode` at its place (spec §15, §16.3). -/
def writeSchemaBasedHiding (env : Schema.Env) (type : String) (v : Value) : Except Schema.Error Haus.JSON := do
  let x ← Schema.decode env (.ref type) v
  match Schema.secretAt env (.ref type) x with
  | some p => .error (Schema.secretRefused p)
  | none => Schema.toJson env (.ref type) x

def runSchemaBasedCases (env : Schema.Env) (cases : List Value) : Array String := Id.run do
  let mut failures : Array String := #[]
  for c in cases do
    let shown := canonicalText c
    let some (tag, fs) := jsonCase c | failures := failures.push s!"schema-based: not a case: {shown}"
    let some type := strField fs "type" | failures := failures.push s!"schema-based: no type: {shown}"
    if tag == "Err" && (fs.lookup "json").isNone then
      -- `input` decodes, and writing it (with `revealSecrets`) fails with `code`, at `path` in the haus value.
      let some input := fs.lookup "input" | failures := failures.push s!"schema-based: no json and no input: {shown}"
      let some want := (strField fs "code").bind fun c => (strField fs "path").map fun p => s!"{c} at {p}"
        | failures := failures.push s!"schema-based: no code or no path: {shown}"
      match Schema.decode env (.ref type) input with
      | .error e => failures := failures.push s!"schema-based: {shown}: decoding failed: {schemaErrorText e}"
      | .ok x =>
        match Schema.toJsonRevealed env (.ref type) x with
        | .ok got => failures := failures.push s!"schema-based: {shown}: wrote {jsonText got}"
        | .error e =>
          let got := s!"{codeText e.code} at {e.place}"
          if got != want then failures := failures.push s!"schema-based: {shown}: {got} instead of {want}"
      continue
    let some json := strField fs "json" | failures := failures.push s!"schema-based: no json: {shown}"
    match tag with
    | "Ok" =>
      let some input := fs.lookup "input" | failures := failures.push s!"schema-based: no input: {shown}"
      let want := canonicalText ((fs.lookup "output").getD input)
      match writeSchemaBased env type input, Haus.JSON.parse {} json.toList with
      | .ok got, .ok exp =>
        if !Haus.JSON.equiv got exp then failures := failures.push s!"schema-based: {shown}: wrote {jsonText got}"
      | .error e, _ => failures := failures.push s!"schema-based: {shown}: writing failed: {e}"
      | _, .error e => failures := failures.push s!"schema-based: {shown}: the case's JSON: {e}"
      if let some f := secretVerdict (secretsField fs) (writeSchemaBasedHiding env type input) then
        failures := failures.push s!"schema-based: {shown}: {f}"
      match readJsonCanonical env type json with
      | .ok got => if got != want then failures := failures.push s!"schema-based: {shown}: read {got}"
      | .error e => failures := failures.push s!"schema-based: {shown}: reading failed: {schemaErrorText e}"
    | "Read" =>
      let some output := fs.lookup "output" | failures := failures.push s!"schema-based: no output: {shown}"
      match readJsonCanonical env type json with
      | .ok got => if got != canonicalText output then failures := failures.push s!"schema-based: {shown}: read {got}"
      | .error e => failures := failures.push s!"schema-based: {shown}: reading failed: {schemaErrorText e}"
    | "Err" =>
      -- `code`: the error code (spec §17) reading must fail with; `path`, if given, its place in the JSON.
      let some code := strField fs "code" | failures := failures.push s!"schema-based: no code: {shown}"
      match readJsonCanonical env type json with
      | .ok got => failures := failures.push s!"schema-based: {shown}: accepted as {got}"
      | .error e =>
        if codeText e.code != code then
          failures := failures.push s!"schema-based: {shown}: {codeText e.code} instead of {code} ({schemaErrorText e})"
        else if let some path := strField fs "path" then
          if e.place != path then failures := failures.push s!"schema-based: {shown}: at {e.place} instead of {path}"
    | _ => failures := failures.push s!"schema-based: not a case: {shown}"
  return failures

def runSelfDescribingCases (cases : List Value) : Array String := Id.run do
  let mut failures : Array String := #[]
  for c in cases do
    let shown := canonicalText c
    let some (tag, fs) := jsonCase c | failures := failures.push s!"self-describing: not a case: {shown}"
    let some json := strField fs "json" | failures := failures.push s!"self-describing: no json: {shown}"
    let read := Haus.JSON.readHausJson {} json.toList
    match tag with
    | "Ok" =>
      let some input := fs.lookup "input" | failures := failures.push s!"self-describing: no input: {shown}"
      match Haus.JSON.parseDepth {} (Haus.JSON.hausJsonDepth {}) json.toList with
      | .ok exp =>
        if !Haus.JSON.equiv (Haus.JSON.hausJson input) exp then
          failures := failures.push s!"self-describing: {shown}: wrote {jsonText (Haus.JSON.hausJson input)}"
      | .error e => failures := failures.push s!"self-describing: {shown}: the case's JSON: {e}"
      match read with
      | .ok v => if !Value.equiv v input then failures := failures.push s!"self-describing: {shown}: read {canonicalText v}"
      | .error e => failures := failures.push s!"self-describing: {shown}: reading failed: {e}"
    | "Err" =>
      let some code := strField fs "code" | failures := failures.push s!"self-describing: no code: {shown}"
      match Haus.JSON.readHausJsonAt {} json.toList with
      | .ok v => failures := failures.push s!"self-describing: {shown}: accepted as {canonicalText v}"
      | .error (p, e) =>
        if e.code.name != code then failures := failures.push s!"self-describing: {shown}: {e.code} instead of {code} ({e.reason})"
        else if let some path := strField fs "path" then
          let place := Haus.JSON.placeText p
          if place != path then failures := failures.push s!"self-describing: {shown}: at {place} instead of {path}"
    | _ => failures := failures.push s!"self-describing: not a case: {shown}"
  return failures

def runImportCases (cases : List Value) : Array String := Id.run do
  let mut failures : Array String := #[]
  for c in cases do
    let shown := canonicalText c
    let some (tag, fs) := jsonCase c | failures := failures.push s!"import: not a case: {shown}"
    let some json := strField fs "json" | failures := failures.push s!"import: no json: {shown}"
    let read := Haus.JSON.readImport {} json.toList
    match tag with
    | "Read" =>
      let some output := fs.lookup "output" | failures := failures.push s!"import: no output: {shown}"
      match read with
      | .ok v => if !Value.equiv v output then failures := failures.push s!"import: {shown}: read {canonicalText v}"
      | .error e => failures := failures.push s!"import: {shown}: reading failed: {e}"
    | "Err" =>
      let some code := strField fs "code" | failures := failures.push s!"import: no code: {shown}"
      match read with
      | .ok v => failures := failures.push s!"import: {shown}: accepted as {canonicalText v}"
      | .error e =>
        if e.code.name != code then failures := failures.push s!"import: {shown}: {e.code} instead of {code} ({e.reason})"
        -- The import's errors are errors in the text (§16.1): they have no place in a value.
        else if (strField fs "path").isSome then failures := failures.push s!"import: {shown}: no place to compare"
    | _ => failures := failures.push s!"import: not a case: {shown}"
  return failures

/--
`lines.cases.haus`: JSON Lines of self-describing JSON read as a stream
(`readHausJsonLines`, spec §16 "Streams"): `Ok { json, output }`, the values
read; `Err { json, code, path? }`, the error and its place
(`readHausJsonLinesAt`): from the line's index for what the JSON says, `$` for
an error in the text.
-/
def runLinesCases (cases : List Value) : Array String := Id.run do
  let mut failures : Array String := #[]
  for c in cases do
    let shown := canonicalText c
    let some (tag, fs) := jsonCase c | failures := failures.push s!"lines: not a case: {shown}"
    let some json := strField fs "json" | failures := failures.push s!"lines: no json: {shown}"
    let L : Limits := match fs.lookup "maxTextLength" with | some (.num n) => { maxTextLength := n.toNat?.getD 0 } | _ => {}
    match tag with
    | "Ok" =>
      let some (.arr output) := fs.lookup "output" | failures := failures.push s!"lines: no output: {shown}"
      match Haus.JSON.readHausJsonLines L json.toList with
      | .ok vs => if !valuesEquiv vs output then failures := failures.push s!"lines: {shown}: read {vs.map canonicalText}"
      | .error e => failures := failures.push s!"lines: {shown}: reading failed: {e}"
    | "Err" =>
      let some code := strField fs "code" | failures := failures.push s!"lines: no code: {shown}"
      match Haus.JSON.readHausJsonLinesAt L json.toList with
      | .ok vs => failures := failures.push s!"lines: {shown}: accepted as {vs.map canonicalText}"
      | .error (p, e) =>
        if e.code.name != code then failures := failures.push s!"lines: {shown}: {e.code} instead of {code} ({e.reason})"
        else if let some path := strField fs "path" then
          let place := Haus.JSON.placeText p
          if place != path then failures := failures.push s!"lines: {shown}: at {place} instead of {path}"
    | _ => failures := failures.push s!"lines: not a case: {shown}"
  return failures

def runJsonSuite (dir types : System.FilePath) : IO UInt32 := do
  let cases (name : String) : IO (List Value) := do
    match parseBytes (← IO.FS.readBinFile (dir / s!"{name}.cases.haus")) with
    | .ok vs => pure vs
    | .error e => throw (IO.userError s!"{name}.cases.haus: {e}")
  let mut failures : Array String := #[]
  let mut count := 0
  for (name, env) in ← readSuites types (prelude := true) do
    let cs ← cases name
    count := count + cs.length
    match env with
    | .error e => failures := failures.push s!"{name}: the schema file is rejected: {e}"
    | .ok env => failures := failures ++ runSchemaBasedCases env cs
  let selfDescribing ← cases "self-describing"
  count := count + selfDescribing.length
  failures := failures ++ runSelfDescribingCases selfDescribing
  let imports ← cases "import"
  count := count + imports.length
  failures := failures ++ runImportCases imports
  let lines ← cases "lines"
  count := count + lines.length
  failures := failures ++ runLinesCases lines
  -- Every valid/NAME.jsonl is a self-describing case too: one envelope per value of NAME.haus.
  let valid := dir / ".." / "valid"
  for entry in (← valid.readDir).qsort (·.fileName < ·.fileName) do
    let some name := entry.fileName.dropSuffix? ".haus" | continue
    count := count + 1
    match parseBytes (← IO.FS.readBinFile entry.path) with
    | .error e => failures := failures.push s!"valid/{name}: rejected: {e}"
    | .ok vs =>
      if let some e := validJsonLines (← IO.FS.readFile (valid / s!"{name}.jsonl")) vs then
        failures := failures.push s!"valid/{name}.jsonl: {e}"
  for f in failures do IO.println f
  IO.println s!"{count - failures.size}/{count} passed"
  return if failures.isEmpty then 0 else 1

def oneLine (s : String) : String := (s.replace "\r" "\\r").replace "\n" "\\n"

/-- An error as the JSON batch modes print it: `err <place> <code> <reason>` (`-` for no code). -/
def errLine (e : Schema.Error) : String := s!"err {e.place} {codeText e.code} {oneLine e.reason}"

/-- One line of `--json-batch` (`write`) or `--json-read-batch`: `SUITE TYPE HEX`. -/
def jsonLine (write : Bool) (suites : List (String × Except String Schema.Env)) (line : String) : String :=
  match line.splitOn " " with
  | [suite, type, hex] =>
    match suites.lookup suite with
    | some (.ok env) =>
      if write then
        match parseBytes (unhex hex) with
        | .ok [v] =>
          match Schema.decode env (.ref type) v with
          | .error e => errLine e
          | .ok x =>
            match Schema.toJsonRevealed env (.ref type) x with
            | .ok j => s!"ok {jsonText j}"
            | .error e => errLine e
        | _ => "err $ - not a single value"
      else
        match String.fromUTF8? (unhex hex) with
        | none => "err $ invalid-utf8 invalid UTF-8"
        | some text =>
          match Schema.readJson {} env (.ref type) text.toList with
          | .error e => errLine e
          | .ok x => s!"ok {canonicalText (Schema.encode x)}"
    | some (.error _) => "err $ - schema rejected"
    | none => s!"err $ - unknown suite {suite}"
  | _ => "err $ - bad line"

def runJsonBatch (write : Bool) (types file : System.FilePath) : IO UInt32 := do
  let suites ← readSuites types (prelude := true)
  let out ← IO.getStdout
  for line in (← IO.FS.lines file) do
    if !line.isEmpty then out.putStrLn (jsonLine write suites line)
  return 0

/-- One line of `--haus-json-batch`: a haus value as self-describing JSON, in its envelope. -/
def hausJsonLine (line : String) : String :=
  match parseBytes (unhex line) with
  | .ok [v] => s!"ok {jsonText (Haus.JSON.hausJson v)}"
  | .ok _ => "err $ - not a single value"
  | .error e => s!"err $ - {oneLine e}"

/-- One line of `--haus-json-read-batch` or `--import-batch`: JSON text read as a haus value, an error with its place. -/
def readLine (read : Text → Except (List JSON.Step × JSON.Error) Value) (line : String) : String :=
  match String.fromUTF8? (unhex line) with
  | none => "err $ invalid-utf8 invalid UTF-8"
  | some text =>
    match read text.toList with
    | .ok v => s!"ok {canonicalText v}"
    | .error (p, e) => s!"err {JSON.placeText p} {e.code} {oneLine e.reason}"

def runLineBatch (f : String → String) (file : System.FilePath) : IO UInt32 := do
  let out ← IO.getStdout
  for line in (← IO.FS.lines file) do
    if !line.isEmpty then out.putStrLn (f line)
  return 0

/-- A value built again with limits `L` by the constructors (spec §7.2, §11), its parts first. -/
partial def builtWith (L : Limits) : Value → Except Code Built
  | .num t => Built.num L t
  | .str s => Built.str L s
  | .bytes bs => Built.bytes L bs
  | .arr xs => do Built.arr L (← xs.mapM (builtWith L))
  | .record fs => do Built.record L (← fs.mapM fun (k, v) => return (k, ← builtWith L v))
  | .variant t xs => do Built.variant L t (← xs.mapM (builtWith L))

/--
The characters before the first byte that is no UTF-8, or `none` if there is
no such byte: more of them than the text limit come before `invalid-utf8` (spec §7.2).
-/
def beforeInvalid (bytes : ByteArray) : Option Text :=
  let rec go : List UInt8 → Option Haus.Stream.Bytes.Partial → Text → Option Text
    | [], none, _ => none
    | [], some _, read => some read.reverse
    | b :: bs, part, read =>
      match Haus.Stream.Bytes.decode1 part b with
      | .char c => go bs none (c :: read)
      | .more p => go bs (some p) read
      | .bad => some read.reverse
  go bytes.toList none []

/-- One line of `--limits-batch`: `DEPTH NUMBERLENGTH EXPONENT TEXTLENGTH KIND HEX`. -/
def limitsLine (line : String) : String :=
  let forms (vs : List Value) : String := s!"ok {",".intercalate (vs.map canonicalText)}"
  let parsed (t : Text) : Except Parser.Error Value → String
    | .ok v => forms [v]
    | .error e => let (l, c) := position t e; s!"err {l}:{c} {e.code} {oneLine e.reason}"
  -- An error in JSON text (spec §8) with its line and column after the path: `$:1:4`.
  let placed (text : Text) : Except (List JSON.Step × JSON.Error) (List Value) → String
    | .ok vs => forms vs
    | .error (p, e) =>
      let place := match e.place text with | some (l, c) => s!":{l}:{c}" | none => ""
      s!"err {JSON.placeText p}{place} {e.code} {oneLine e.reason}"
  match line.splitOn " " with
  | [depth, number, exponent, length, kind, hex] =>
    -- No literal of the case, nor its decimal form, is longer than this: a larger number limit means
    -- the same, and the model would work out a power of ten of that size (`maxHexDigits`).
    let longest := 8 * hex.length + 8
    let L : Limits :=
      { maxDepth := depth.toNat!, maxNumberLength := min number.toNat! longest, maxExponent := exponent.toNat!
        maxTextLength := length.toNat! }
    let bytes := unhex hex
    -- The stream reader takes bytes; the others text, so what they are given is decoded first.
    if kind == "stream" then
      match Haus.Stream.Bytes.read { limits := L, maxText := L.maxTextLength } [bytes.toList] with
      | (vs, none) => forms vs.toList
      | (_, some e) => s!"err {e.line}:{e.column} {e.code} {oneLine e.reason}"
    else match String.fromUTF8? bytes with
    | none =>
      let bom := (beforeInvalid bytes).any (·.head? == some '\uFEFF')
      let start := if bom then "1:2" else "1:1"
      let place := if kind == "parse" then start else s!"$:{start}"
      let over := ((beforeInvalid bytes).getD []).length - (if bom then 1 else 0) > L.maxTextLength
      if kind == "json-lines" then "skip the lines of a text that isn't UTF-8"
      else if over then s!"err {place} {Code.textTooLong} a text of more than {L.maxTextLength} characters"
      else s!"err {if kind == "parse" then "0:0" else "$"} {Code.invalidUtf8} invalid UTF-8"
    | some s =>
      let t := s.toList
      match kind with
      | "parse" => parsed t (Parser.parseTextDocument L t)
      | "json-read" => placed t ((Haus.JSON.readHausJsonAt L t).map ([·]))
      | "json-import" => placed t (((Haus.JSON.readImport L t).map ([·])).mapError (([], ·)))
      | "json-lines" => placed t (Haus.JSON.readHausJsonLinesAt L t)
      | "write" =>
        match Parser.parseTextDocument {} t with
        | .error e => parsed t (.error e)
        | .ok v => match builtWith L v with
          | .ok b => forms [b.value]
          | .error c => s!"err $ {c} a value built over a limit"
      | _ => s!"crash unknown kind {kind}"
  | _ => "crash bad line"

/--
One line of `--schema-check-batch`: `HEX`, a schema file's bytes, read by the
reference's schema-file checker as `loadSchemaFile` reads a file: `ok`, or
`err <code> <message>`.
-/
def schemaCheckLine (line : String) : String :=
  match String.fromUTF8? (unhex line) with
  | none => "err invalid-utf8 invalid UTF-8"
  | some text =>
    match Compiled.loadText text.toList with
    | .ok _ => "ok"
    | .error e => s!"err {e.code.name} {oneLine e.reason}"

/-! ## Package resolution (spec §13.3) -/

/--
`--packages FILE [NAME]`: every case of the package suite in FILE
(`test-suite/packages/cases.haus` or `rules.haus`), or only the case NAME,
with its message and the files read, compiled with the built-in official
packages, each reached package's manifest and rules checked
(`Packages.compile`).
Every case is run, but for one marked `unmodelled` (permissions, which the
model's file tree doesn't have), which is skipped and named.
-/
def runPackages (file : System.FilePath) (only : Option String) : IO UInt32 := do
  let vs ← match parseBytes (← IO.FS.readBinFile file) with
    | .ok vs => pure vs
    | .error e => IO.eprintln s!"{file}: {e}"; return 2
  let mut failed := 0
  let mut count := 0
  for v in vs do
    match Packages.Suite.decode v with
    | .error e => IO.println s!"FAIL (case not read): {e}"; failed := failed + 1; count := count + 1
    | .ok c =>
      if only.any (· != c.name) then continue
      if let some why := c.unmodelled then
        IO.println s!"skip {c.name}: {why}"
        continue
      count := count + 1
      let (verdict, o) := Packages.Suite.check c
      match verdict with
      | none => IO.println s!"ok   {c.name}"
      | some why => failed := failed + 1; IO.println s!"FAIL {c.name}: {why}"
      if only.isSome then
        IO.println s!"     {Packages.Suite.showResult o.result}"
        IO.println s!"     read: {o.reads.map Packages.showPath}"
  IO.println s!"{count - failed}/{count} passed"
  return if failed == 0 then 0 else 1

/--
`--packages-batch FILE`: the import fuzzer (fuzz/README.md, "Relative imports"). FILE holds
cases in the package suite's format (their `expect` is ignored); for each
one line: `ok` and the packages reached, `err CODE`, `skip` and why the
reference can't run it, or `bad` and why the case can't be read.
-/
def runPackagesBatch (file : System.FilePath) : IO UInt32 := do
  let vs ← match parseBytes (← IO.FS.readBinFile file) with
    | .ok vs => pure vs
    | .error e => IO.eprintln s!"{file}: {e}"; return 2
  let out ← IO.getStdout
  for v in vs do
    match Packages.Suite.decode v with
    | .error e => out.putStrLn s!"bad {(e.replace "\n" " ")}"
    | .ok c =>
      if let some why := c.unmodelled then out.putStrLn s!"skip {why}"
      else match (Packages.compile c.tree { mode := c.mode, root := c.rootDir } c.root).result with
        | .ok ps => out.putStrLn s!"ok {ps}"
        | .error e => out.putStrLn s!"err {e.code.name}"
  return 0

/--
`--packages-report FILE`: the compile report (`rules.md` Appendix B) of each
case of the package suite in FILE, with everything it imports, after a line
`== NAME`; a case the reference can't run is left out.
-/
def runPackagesReport (file : System.FilePath) : IO UInt32 := do
  let vs ← match parseBytes (← IO.FS.readBinFile file) with
    | .ok vs => pure vs
    | .error e => IO.eprintln s!"{file}: {e}"; return 2
  for v in vs do
    if let .ok c := Packages.Suite.decode v then
      if c.unmodelled.isNone then
        IO.println s!"== {c.name}"
        for l in Packages.compileReport c.tree { mode := c.mode, root := c.rootDir } c.root do IO.println l
  return 0

/-! ## Streams (spec §6, §7) -/

/-- A text of a case, as the bytes that are read: a string, or a byte string, which may be no UTF-8. -/
def bytesField (fs : List (String × Value)) (k : String) : Option (List UInt8) :=
  match fs.lookup k with
  | some (.str s) => some s.toUTF8.toList
  | some (.bytes bs) => some bs
  | _ => none

/-- Bytes read as a text given whole: the error's code when they are no UTF-8. -/
def decodedText (bs : List UInt8) : Except String Text :=
  match String.fromUTF8? ⟨bs.toArray⟩ with
  | some s => .ok s.toList
  | none => .error Code.invalidUtf8.name

/--
A case of the stream suite: the text, the reader's options, the values or the
error code, and `whole`, where given: the values or the error code of parsing the whole text
instead (with the default limits; the value limit is a stream reader's only).
An error case may give its `line` and `column` (both, 1-based, as the positions
suite counts them), which every split must report.
-/
def streamCase : Value → Option (List UInt8 × Haus.Stream.Options × Except String (List Value) × Option (Except String (List Value)) × Option (Nat × Nat))
  | .record fs => do
    let text ← bytesField fs "text"
    let .num n ← fs.lookup "maxValueLength" | none
    let max ← n.toNat?
    let strict := match fs.lookup "strict" with
      | some (.variant "True" []) => true
      | _ => false
    let result ← match fs.lookup "result" with
      | some (.variant "Ok" [.arr vs]) => some (.ok vs)
      | some (.variant "Err" [.str code]) => some (.error code)
      | _ => none
    let whole ← match fs.lookup "whole" with
      | none => some none
      | some (.variant "Ok" [.arr vs]) => some (some (.ok vs))
      | some (.variant "Err" [.str code]) => some (some (.error code))
      | some _ => none
    let place ← match fs.lookup "line", fs.lookup "column" with
      | none, none => some none
      | some (.num l), some (.num c) => do some (some (← l.toNat?, ← c.toNat?))
      | _, _ => none
    return (text, { maxValueLength := max, strict }, result, whole, place)
  | _ => none


/-- The text whole, one character at a time, and in two pieces split at every character. -/
def streamSplits {α : Type} (t : List α) : List (String × List (List α)) :=
  ("whole", [t]) :: ("by character", t.map ([·])) ::
    (List.range t.length).map fun k => (s!"split at {k}", [t.take k, t.drop k])

/--
A case of `typed.cases.haus`: `Ok { type, text, output }` (the output
`.ok`) or `Err { type, text, code, path }` (the code and the place `.error`).
-/
def typedCase : Value → Option (String × List UInt8 × Except (String × String) Value)
  | .variant tag [.record fs] => do
    let type ← strField fs "type"
    let text ← bytesField fs "text"
    match tag with
    | "Ok" => return (type, text, .ok (← fs.lookup "output"))
    | "Err" => return (type, text, .error (← strField fs "code", ← strField fs "path"))
    | _ => none
  | _ => none

/-- The verdict on a case: passed, failed (why), or not run (why). -/
inductive Verdict
  | right
  | wrong (why : String)
  | skip (why : String)

/--
A typed case (`typedCase`) decoded: a `Stream a` type (one of `streams`) by
the model's stream decoding, any other type's one value by `Schema.decode`.
-/
def typedCheck (S : Compiled.Schema) (type : String) (text : List UInt8)
    (want : Except (String × String) Value) : Verdict :=
  let D := Decoding.ofSchema S
  let items (vs : List Value) : Except Schema.Error (List Schema.Typed) :=
    vs.zipIdx.mapM fun (v, i) => (D.decode type v).mapError fun e => { e with path := .index i :: e.path }
  let isStream := (S.typeOf type).any (·.2)
  -- A stream is read item by item (spec §15 "Streams"): the items before a syntax error are
  -- decoded first, so an item's error comes before a later item's syntax error.
  if isStream then
    let (vs, err) := Haus.Stream.Bytes.read {} [text]
    let vs := vs.toList
    match items vs, err, want with
    | .error e, _, .error (code, path) =>
      if codeText e.code != code then .wrong s!"{codeText e.code} instead of {code} ({schemaErrorText e})"
      else if e.place != path then .wrong s!"at {e.place} instead of {path} ({e.reason})"
      else .right
    | .error e, _, .ok _ => .wrong s!"rejected: {schemaErrorText e}"
    | .ok _, some e, _ =>
      .wrong s!"the text: {e.code} at {e.line}:{e.column}"
    | .ok xs, none, .ok w =>
      let got := Value.arr (xs.map Schema.encode)
      if Value.equiv got w then .right else .wrong s!"got {canonicalText got}"
    | .ok xs, none, .error _ => .wrong s!"accepted as {canonicalText (Value.arr (xs.map Schema.encode))}"
  else
  match decodedText text with
  | .error code => match want with
    | .error (c, _) => if c == code then .right else .wrong s!"the text: {code}"
    | .ok _ => .wrong s!"the text: {code}"
  | .ok text =>
  match Parser.parseText {} text with
  | .error e =>
    let (l, c) := position text e
    .wrong s!"the text: {e.code} at {l}:{c}"
  | .ok vs =>
    -- A type that isn't a stream reads its text as a single document
    -- (`Parser.parseDocument`): anything but one value is `not-one-value`,
    -- placed at the root (`$`).
    let decoded : Option (Except Schema.Error Value) :=
      if isStream then
        some ((items vs).map fun xs => .arr (xs.map Schema.encode))
      else match vs with
        | [v] => some ((D.decode type v).map Schema.encode)
        | _ => none
    match want, decoded with
    | .error (code, path), none =>
      if code != Code.notOneValue.name then .wrong s!"not-one-value instead of {code} ({vs.length} values)"
      else if path != "$" then .wrong s!"not-one-value at $ instead of {path}"
      else .right
    | .ok _, none => .wrong s!"not-one-value: {vs.length} values for {type}, not a stream"
    | .ok w, some (.ok got) => if Value.equiv got w then .right else .wrong s!"got {canonicalText got}"
    | .ok _, some (.error e) => .wrong s!"rejected: {schemaErrorText e}"
    | .error _, some (.ok got) => .wrong s!"accepted as {canonicalText got}"
    | .error (code, path), some (.error e) =>
      if codeText e.code != code then .wrong s!"{codeText e.code} instead of {code} ({schemaErrorText e})"
      else if e.place != path then .wrong s!"at {e.place} instead of {path} ({e.reason})"
      else .right

/--
The typed stream cases of DIR (`typed.schema.haus`, `typed.cases.haus`; spec
§15, "Streams"): the schema read by the reference's schema-file checker, a
`Stream a` definition's text read by the stream reader (`Stream.read`) and
the items before any syntax error decoded by the model's stream decoding (`Schema.decodeStream`, which puts the item's index
in the place), and any other type's text as a single document: its one value
by `Schema.decode`, anything else `not-one-value` at `$` (spec §6).
The results: (passed, failed, skipped) and a line per case.
-/
def runTypedStreams (dir : System.FilePath) : IO (Nat × Nat × Nat) := do
  let schemaFile := dir / "typed.schema.haus"
  let cases ← readCases dir "typed"
  let S ← match ← loadSchemaFile schemaFile with
    | .ok S => pure S
    | .error e => throw (IO.userError s!"{schemaFile}: rejected: {e.reason} [{e.code.name}]")
  let mut passed := 0
  let mut failed := 0
  let mut skipped := 0
  for c in cases do
    let shown := oneLine (canonicalText c)
    let some (type, text, want) := typedCase c
      | failed := failed + 1; IO.println s!"FAIL typed (not a case): {shown}"
    match typedCheck S type text want with
    | .skip why => skipped := skipped + 1; IO.println s!"skip typed {shown}: {why}"
    | .wrong why => failed := failed + 1; IO.println s!"FAIL typed {shown}: {why}"
    | .right => passed := passed + 1; IO.println s!"ok   typed {shown}"
  return (passed, failed, skipped)

/-- A single-document case: `text` and `Ok(value)` or `Err("code")`. -/
def documentCase : Value → Option (List UInt8 × Except String Value)
  | .record fs => do
    let text ← bytesField fs "text"
    match fs.lookup "result" with
    | some (.variant "Ok" [v]) => return (text, .ok v)
    | some (.variant "Err" [.str code]) => return (text, .error code)
    | _ => none
  | _ => none

/--
The single documents of DIR/document.cases.haus (spec §6): each text read by
the reference's single-document reader (`Parser.parseDocument`, default
limits), its value compared as a value (§2), or its error code.
The results: (passed, failed) and a line per case.
-/
def runDocuments (dir : System.FilePath) : IO (Nat × Nat) := do
  let mut passed := 0
  let mut failed := 0
  for c in ← readCases dir "document" do
    let shown := oneLine (canonicalText c)
    let some (text, want) := documentCase c
      | failed := failed + 1; IO.println s!"FAIL document (not a case): {shown}"
    let got : Except String Value := (decodedText text).bind fun t => (Parser.parseTextDocument {} t).mapError (·.code.name)
    let wrong : Option String := match want, got with
      | .ok w, .ok got => if Value.equiv got w then none else some s!"got {canonicalText got}"
      | .ok _, .error e => some s!"rejected: {e}"
      | .error _, .ok got => some s!"accepted as {canonicalText got}"
      | .error code, .error e => if e == code then none else some s!"{e} instead of {code}"
    match wrong with
    | none => passed := passed + 1; IO.println s!"ok   document {shown}"
    | some why => failed := failed + 1; IO.println s!"FAIL document {shown}: {why}"
  return (passed, failed)

/--
`--stream-suite DIR`: every case of DIR/limits.cases.haus (test-suite/stream)
read by the reference stream reader (`Stream.readWith`) whole, one character at
a time, and split at every position, and a case's `whole` values by parsing the
whole text (`Parser.parse`, default limits); then the typed streams of
`runTypedStreams`; then DIR/document.cases.haus, each text read as a single
document (`Parser.parseDocument`, spec §6, `runDocuments`).
-/
def runStreamSuite (dir : System.FilePath) : IO UInt32 := do
  let file := dir / "limits.cases.haus"
  let vs ← match parseBytes (← IO.FS.readBinFile file) with
    | .ok vs => pure vs
    | .error e => IO.eprintln s!"{file}: {e}"; return 2
  let mut failed := 0
  let mut wholes := 0
  let mut wholeFailed := 0
  for v in vs do
    let shown := oneLine (canonicalText v)
    let some (text, o, want, whole, place) := streamCase v
      | failed := failed + 1; IO.println s!"FAIL (not a case): {shown}"
    let wrong := (streamSplits text).filterMap fun (how, chunks) =>
      let (got, err) := Haus.Stream.Bytes.read { maxText := o.maxValueLength, strict := o.strict } chunks
      let got := got.toList
      let same := match want, err with
        | .ok ws, none => valuesEquiv got ws
        | .error code, some e => e.code.name == code && place.all ((e.line, e.column) == ·)
        | _, _ => false
      if same then none
      else some s!"{how}: {match err with | some e => s!"{e.code.name} at {(e.line, e.column)}" | none => toString (got.map canonicalText)}"
    match wrong with
    | [] => IO.println s!"ok   {shown}"
    | w :: _ => failed := failed + 1; IO.println s!"FAIL {shown}: {wrong.length} ways, {w}"
    -- `whole`: the text parsed whole, where the value limit doesn't apply.
    if let some ws := whole then
      wholes := wholes + 1
      match (decodedText text).bind fun t => (Parser.parseText {} t).mapError (·.code.name) with
      | .ok got =>
        if ws.toOption.any (valuesEquiv got) then IO.println s!"ok   parsed whole: {shown}"
        else
          wholeFailed := wholeFailed + 1
          IO.println s!"FAIL parsed whole: {shown}: got {got.map canonicalText}"
      | .error e =>
        if (match ws with | .error code => code == e | .ok _ => false) then IO.println s!"ok   parsed whole: {shown}" else
        wholeFailed := wholeFailed + 1
        IO.println s!"FAIL parsed whole: {shown}: {e}"
  let (typedOk, typedFailed, typedSkipped) ← runTypedStreams dir
  let (docOk, docFailed) ← runDocuments dir
  IO.println s!"{vs.length - failed}/{vs.length} passed"
  IO.println s!"{wholes - wholeFailed}/{wholes} parsed whole as `whole` says"
  IO.println s!"{typedOk}/{typedOk + typedFailed} typed cases passed, {typedSkipped} skipped"
  IO.println s!"{docOk}/{docOk + docFailed} single documents passed"
  return if failed == 0 && wholeFailed == 0 && typedFailed == 0 && docFailed == 0 then 0 else 1

/-! ## Error positions, equality and order, layout options -/

/-- A whole number field: `none` when missing; `some none` when it is no natural number (a negative one). -/
def natField? (fs : List (String × Value)) (k : String) : Option (Option Nat) :=
  match fs.lookup k with
  | some (.num n) => some n.toNat?
  | _ => none

/-- The options of a case, the defaults for those not given: none for a negative one or an indent above the maximum (spec §11). -/
def givenOptions (indent width : Option (Option Nat)) (stream : Bool) : Option Layout.Options := do
  Layout.Options.make? (← indent.getD (some 2)) (← width.getD (some 80)) stream

/-- A file of cases: its values, or the reason it can't be read. -/
def readCaseFile (file : System.FilePath) : IO (List Value) := do
  match parseBytes (← IO.FS.readBinFile file) with
  | .ok vs => pure vs
  | .error e => throw (IO.userError s!"{file}: {e}")

/-- The cases of FILE judged by `check`: a line each, then the counts. -/
def runCases (file : System.FilePath) (check : Value → Verdict) : IO UInt32 := do
  let vs ← readCaseFile file
  let mut failed := 0
  let mut skipped := 0
  for v in vs do
    let shown := oneLine (canonicalText v)
    match check v with
    | .right => IO.println s!"ok   {shown}"
    | .wrong why => failed := failed + 1; IO.println s!"FAIL {shown}: {why}"
    | .skip why => skipped := skipped + 1; IO.println s!"skip {shown}: {why}"
  IO.println s!"{vs.length - failed - skipped}/{vs.length - skipped} passed{if skipped == 0 then "" else s!", {skipped} skipped"}"
  return if failed == 0 && vs.length > 0 then 0 else 1

/--
A case of `positions/cases.haus` (spec §8): `text`, with one mistake, parsed
whole (`Parser.parse`, as `parseAll`), or as a single document
(`Parser.parseDocument`, as `parse`) when the case says `document: True`,
must be rejected with `code` at `line` and `column` (1-based, columns in code
points: `position`).
-/
def positionCase : Value → Verdict
  | .record fs =>
    let document := fs.lookup "document" == some (.variant "True" [])
    let parsed : Text → Except Parser.Error (List Value) := fun t => if document then (Parser.parseTextDocument {} t).map ([·]) else Parser.parseText {} t
    match strField fs "text", strField fs "code", natField? fs "line", natField? fs "column" with
    | some text, some code, some (some line), some (some column) =>
      match parsed text.toList with
      | .ok vs => .wrong s!"accepted: {vs.map canonicalText}"
      | .error e =>
        let (l, c) := position text.toList e
        if e.code.name != code || l != line || c != column then
          .wrong s!"{e.code} at {l}:{c} instead of {code} at {line}:{column} ({e.reason})"
        else .right
    | _, _, _, _ => .wrong "not a case"
  | _ => .wrong "not a case"

/-- The order of two byte strings: -1, 0 or 1, a prefix first. -/
def bytesOrder : List UInt8 → List UInt8 → Int
  | [], [] => 0
  | [], _ :: _ => -1
  | _ :: _, [] => 1
  | x :: xs, y :: ys => if x < y then -1 else if y < x then 1 else bytesOrder xs ys

/-- `compare` (spec §12): the order of the UTF-8 bytes of the canonical forms. -/
def compareValues (a b : Value) : Int :=
  bytesOrder (canonicalText a).toUTF8.toList (canonicalText b).toUTF8.toList

/--
A case of `equality/cases.haus` (spec §2, §12): `equals` (`Value.equiv`) and
`compare` (`compareValues`, from the model's canonical writer) in both
directions.
-/
def equalityCase : Value → Verdict
  | .record fs =>
    let equal := match fs.lookup "equal" with
      | some (.variant "True" []) => some true
      | some (.variant "False" []) => some false
      | _ => none
    let order := match fs.lookup "order" with
      | some (.num n) => n.toInt?
      | _ => none
    match fs.lookup "a", fs.lookup "b", equal, order with
    | some a, some b, some equal, some order =>
      let got := (Value.equiv a b, Value.equiv b a, compareValues a b, compareValues b a)
      if got == (equal, equal, order, -order) then .right
      else .wrong s!"equals {got.1}/{got.2.1}, compare {got.2.2.1}/{got.2.2.2} instead of {equal}, {order}/{-order}"
    | _, _, _, _ => .wrong "not a case"
  | _ => .wrong "not a case"

/--
A case of `format/options.cases.haus` (spec §11): `input` in the pretty
layout (`Layout.prettyAll`; the input has no comments) with `indent` and
`width` where given, the defaults otherwise, and as a stream with
`stream: True`; `maxTextLength`, where given, is the text limit
(`Layout.writePretty`), and `TooLong` the error `text-too-long`. Options that
can't be made (`givenOptions`) are what `Rejected` expects.
-/
def optionsCase : Value → Verdict
  | .record fs =>
    let indent := natField? fs "indent"
    let width := natField? fs "width"
    match strField fs "input", fs.lookup "result" with
    | some input, some result =>
      match givenOptions indent width (fs.lookup "stream" == some (.variant "True" [])) with
      | none =>
        match result with
        | .variant "Rejected" [] => .right
        | _ => .wrong "a negative option, or an indent above the maximum"
      | some o =>
        let L : Limits := match natField? fs "maxTextLength" with | some (some n) => { maxTextLength := n } | _ => {}
        match Parser.parseText {} input.toList, result with
        | .error e, _ => .wrong s!"the input: {e.code}"
        | .ok vs, .variant "TooLong" [] => match Layout.writePretty L o vs with
          | .ok t => .wrong s!"written: {oneLine (String.ofList t)}"
          | .error e => if e.code == .textTooLong then .right else .wrong s!"{e.code}"
        | .ok vs, .variant "Ok" [.str want] =>
          let got := String.ofList (((Layout.writePretty L o vs).toOption).getD "text-too-long".toList)
          if got == want then .right else .wrong s!"got {oneLine got}"
        | .ok vs, .variant "Rejected" [] => .wrong s!"not rejected: {oneLine (String.ofList (Layout.prettyAll o vs))}"
        | .ok _, _ => .wrong "not a case"
    | _, _ => .wrong "not a case"
  | _ => .wrong "not a case"

/-! ## The standard formatter (spec §11) -/

/-- The standard formatter on text: the result, or the parser's error. -/
def formatText (style : Format.Style) (o : Layout.Options) (s : String) : Except String String :=
  match Format.format {} style o s.toList with
  | .ok t => .ok (String.ofList t)
  | .error e => .error s!"{e.reason} [{e.code}]"

/--
One result of `--format-batch`: `ok` and the formatted text as a JSON
string, the parser's error as `--batch` prints it, or `crash` when the
model's tree disagrees with the parser (a bug of the model).
-/
def formatLine (style : Format.Style) (o : Layout.Options) (bytes : ByteArray) : String :=
  match String.fromUTF8? bytes with
  | none => batchLine bytes
  | some s =>
    match Parser.parseText {} s.toList with
    | .error _ => batchLine bytes
    | .ok _ =>
      match Format.format {} style o s.toList with
      | .ok t => s!"ok {(Json.str (String.ofList t)).compress}"
      | .error e => s!"crash {oneLine e.reason}"

def formatUsage := "usage: haus-ref --format-batch (pretty | compact | minimised) INDENT WIDTH [--stream] DIR N"

/-- The values of a text, or none when it isn't haus. -/
def valuesOf (s : String) : Option (List Value) := (Parser.parseText {} s.toList).toOption

/--
Which characters of a haus text are inside a comment: a scan that skips
strings, block strings and byte strings (whose text may look like a
comment) and marks `//` to the end of its line and `/* … */`, nested.
-/
def commentMask : Nat → Text → List Bool
  | 0, _ => []
  | _ + 1, [] => []
  | fuel + 1, t@('/' :: '/' :: r) =>
    let n := 2 + (r.takeWhile fun c => c != '\n' && c != '\r').length
    List.replicate n true ++ commentMask fuel (t.drop n)
  | fuel + 1, t@('/' :: '*' :: r) =>
    let n := match Parser.blockComment t 1 r with
      | .ok rest => t.length - rest.length
      | .error _ => t.length
    List.replicate n true ++ commentMask fuel (t.drop n)
  | fuel + 1, t@('"' :: '"' :: '"' :: r) =>
    let n := match Parser.findClose r with
      | some (_, rest) => t.length - rest.length
      | none => t.length
    List.replicate n false ++ commentMask fuel (t.drop n)
  | fuel + 1, t@('"' :: r) =>
    let n := 1 + Format.quotedLength r
    List.replicate n false ++ commentMask fuel (t.drop n)
  | fuel + 1, _ :: r => false :: commentMask fuel r

/-- The offsets of the lines' last characters that are a space or a tab outside a comment. -/
def trailingBlanks (s : String) : List Nat :=
  let t := s.toList
  let mask := commentMask (t.length + 1) t
  let next := (t.drop 1).map some ++ [none]
  ((t.zip next).zip mask).zipIdx.filterMap fun (((c, n), inComment), i) =>
    if isBlank c && (n == none || n == some '\n') && !inComment then some i else none

/-- What an editor that trims trailing whitespace makes of a text. -/
def trimLines (s : String) : String :=
  "\n".intercalate ((s.splitOn "\n").map fun l => String.ofList (Pretty.trimEnd l.toList))

-- A blank at the end of a line outside a comment (and none inside a string or comment that looks like one).
#guard trailingBlanks "[1, \n  // b \n  /* c\n */ \"x // \", \"\"\"\n  // \n  \"\"\" \n]\t" == [3, 41, 48, 51]
#guard trimLines "a \n\t\nb\t " == "a\n\nb"

def withoutBlankLines (s : String) : String :=
  "\n".intercalate ((s.splitOn "\n").filter (· != ""))

/--
`NAME.options`: `{ indent: 4, width: 40 }` or `{ stream: True }`, for every
layout; the default for an option not given.
-/
def readFormatOptions (file : System.FilePath) : IO Layout.Options := do
  if !(← file.pathExists) then return {}
  match ← readCaseFile file with
  | [.record fs] =>
    let get (k : String) (d : Nat) := ((natField? fs k).join).getD d
    match Layout.Options.make? (get "indent" 2) (get "width" 80) (fs.lookup "stream" == some (.variant "True" [])) with
    | some o => return o
    | none => throw (IO.userError s!"{file}: an indent above {Layout.maxIndent}")
  | _ => throw (IO.userError s!"{file}: expected a record")

def styleName : Format.Style → String
  | .pretty => "pretty"
  | .compact => "compact"
  | .minimised => "minimised"

/--
The checks of `test-suite/format/README.md` for one input: the three
layouts give the expected files; formatting each result again changes
nothing, and it has the input's values; the minimised result formatted as
pretty is the compact one formatted as pretty, and the pretty file without
its comments (the input formatted without them, F15), blank lines aside;
no line of the pretty result ends in a blank outside a comment, and it has
the same values with its lines trimmed. The failures.
-/
def formatChecks (name input : String) (o : Layout.Options) (expected : Format.Style → IO String) :
    IO (Array String) := do
  let mut failures : Array String := #[]
  let some values := valuesOf input | return #[s!"{name}: the input isn't haus"]
  let mut outs : List (Format.Style × String) := []
  for style in [Format.Style.pretty, .compact, .minimised] do
    let label := s!"{name} ({styleName style})"
    match formatText style o input with
    | .error e => failures := failures.push s!"{label}: rejected: {e}"
    | .ok out =>
      outs := outs ++ [(style, out)]
      let want ← expected style
      if out != want then failures := failures.push s!"{label}:\n  got  {oneLine out}\n  want {oneLine want}"
      if out.contains '\r' then failures := failures.push s!"{label}: a carriage return"
      match formatText style o out with
      | .ok again => if again != out then failures := failures.push s!"{label}: formatted again: {oneLine again}"
      | .error e => failures := failures.push s!"{label}: the output is rejected: {e}"
      if valuesOf out != some values then failures := failures.push s!"{label}: other values"
      if style != .pretty && out.any isLineSep then failures := failures.push s!"{label}: a raw U+2028 or U+2029"
  match outs.lookup .pretty, outs.lookup .compact, outs.lookup .minimised with
  | some pretty, some compact, some minimised =>
    let fromMinimised := (formatText .pretty o minimised).toOption
    if fromMinimised != (formatText .pretty o compact).toOption then
      failures := failures.push s!"{name}: minimised and compact formatted as pretty differ"
    let bare := (Format.read {} input.toList).toOption.map fun f => String.ofList (Format.prettyFile o f.dropComments)
    if fromMinimised.map withoutBlankLines != bare.map withoutBlankLines then
      failures := failures.push s!"{name}: minimised formatted as pretty isn't the pretty file without comments: {oneLine (fromMinimised.getD "")}"
    let blanks := trailingBlanks pretty
    if !blanks.isEmpty then failures := failures.push s!"{name} (pretty): lines ending in a blank, at {blanks}"
    if valuesOf (trimLines pretty) != some values then failures := failures.push s!"{name} (pretty): trimming the lines changes the values"
  | _, _, _ => pure ()
  return failures

/--
A case of `format/options.cases.haus` with the standard formatter, as
`optionsCase` (`--format-options`) checks it with `Layout.prettyAll`.
-/
def formatOptionsCase : Value → Verdict
  | .record fs =>
    let indent := natField? fs "indent"
    let width := natField? fs "width"
    match strField fs "input", fs.lookup "result" with
    | some input, some result =>
      match givenOptions indent width (fs.lookup "stream" == some (.variant "True" [])) with
      | none =>
        match result with
        | .variant "Rejected" [] => .right
        | _ => .wrong "a negative option, or an indent above the maximum"
      | some o =>
        let L : Limits := match natField? fs "maxTextLength" with | some (some n) => { maxTextLength := n } | _ => {}
        match (Format.format L .pretty o input.toList).map String.ofList, result with
        | .error e, .variant "TooLong" [] => if e.code == .textTooLong then .right else .wrong s!"{e.code}"
        | .error e, _ => .wrong s!"the input: {e.reason} [{e.code}]"
        | .ok got, .variant "Ok" [.str want] => if got == want then .right else .wrong s!"got {oneLine got}"
        | .ok got, .variant "Rejected" [] | .ok got, .variant "TooLong" [] => .wrong s!"not rejected: {oneLine got}"
        | .ok _, _ => .wrong "not a case"
    | _, _ => .wrong "not a case"
  | _ => .wrong "not a case"

/--
`--format-suite DIR`: the format suite (`test-suite/format/README.md`) with
the standard formatter: `DIR/cases` and `DIR/examples` (inputs and expected
files side by side), the conformance suite's `DIR/../valid` (expected files
in `DIR/valid`), then `DIR/options.cases.haus`.
-/
def runFormatSuite (dir : System.FilePath) : IO UInt32 := do
  let mut failures : Array String := #[]
  let mut failed := 0
  let mut count := 0
  let groups : List (String × System.FilePath × System.FilePath) :=
    [("cases", dir / "cases", dir / "cases"), ("examples", dir / "examples", dir / "examples"),
     ("valid", dir / ".." / "valid", dir / "valid")]
  for (group, inputs, outputs) in groups do
    for name in ← namesIn inputs ".haus" do
      count := count + 1
      let label := s!"{group}/{name}"
      let some input := String.fromUTF8? (← IO.FS.readBinFile (inputs / s!"{name}.haus"))
        | failures := failures.push s!"{label}: invalid UTF-8"; failed := failed + 1; continue
      let o ← readFormatOptions (outputs / s!"{name}.options")
      let expected (s : Format.Style) : IO String := do
        let file := outputs / s!"{name}.{styleName s}"
        if ← file.pathExists then IO.FS.readFile file else return s!"({file} is missing)"
      let found ← formatChecks label input o expected
      if !found.isEmpty then failed := failed + 1
      failures := failures ++ found
  for f in failures do IO.println s!"FAIL {f}"
  IO.println s!"{count - failed}/{count} inputs passed every check"
  IO.println "options.cases.haus:"
  let options ← runCases (dir / "options.cases.haus") formatOptionsCase
  return if failures.isEmpty && options == 0 then 0 else 1

/-- `--compact`, `--minimised`, `--pretty`: FILE's values written in a layout, from values. -/
def runLayout (write : List Value → Except Parser.Error Text) (file : System.FilePath) : IO UInt32 := do
  match (parseBytes (← IO.FS.readBinFile file)).bind fun vs => (write vs).mapError fun e => s!"{e.reason} [{e.code}]" with
  | .ok t => IO.print (String.ofList t); return 0
  | .error e => IO.eprintln s!"error: {e}"; return 1

def main : List String → IO UInt32
  | ["--positions", file] => runCases file positionCase
  | ["--equality", file] => runCases file equalityCase
  | ["--format-options", file] => runCases file optionsCase
  | ["--format-suite", dir] => runFormatSuite dir
  | "--format-batch" :: style :: indent :: width :: rest =>
      -- `--stream` before DIR: the files are streams (§11).
      let (stream, rest) := match rest with
        | "--stream" :: rest => (true, rest)
        | rest => (false, rest)
      match Format.Style.ofString? style, (do Layout.Options.make? (← indent.toNat?) (← width.toNat?) stream), rest with
      | some style, some o, [dir, n] => runBatch (formatLine style o) dir n.toNat!
      | _, _, _ => do IO.eprintln formatUsage; return 2
  | ["--stream-suite", dir] => runStreamSuite dir
  | ["--packages", file] => runPackages file none
  | ["--packages", file, name] => runPackages file (some name)
  | ["--packages-report", file] => runPackagesReport file
  | ["--packages-batch", file] => runPackagesBatch file
  | ["--suite", dir] => runSuite dir
  | ["--batch", dir, n] => runBatch batchLine dir n.toNat!
  | ["--canonical-batch", dir, n] => runBatch canonicalLine dir n.toNat!
  | "--write-batch" :: args =>
      match args.reverse with
      | n :: dir :: layout =>
          match writeLayout layout.reverse with
          | some (value, file) => runBatch (writeLine value file) dir n.toNat!
          | none => do IO.eprintln writeUsage; return 2
      | _ => do IO.eprintln writeUsage; return 2
  | ["--canonical", file] => do
      match parseBytes (← IO.FS.readBinFile file) with
      | .ok vs => for v in vs do IO.println (String.ofList (Canonical.canonical v))
                  return 0
      | .error e => IO.eprintln s!"error: {e}"; return 1
  | ["--document", file] => do
      match String.fromUTF8? (← IO.FS.readBinFile file) with
      | none => IO.eprintln s!"error: invalid UTF-8 [{Code.invalidUtf8}]"; return 1
      | some s =>
          let t := s.toList
          match Parser.parseTextDocument {} t with
          | .ok v => IO.println (jsonText (Haus.JSON.hausJson v)); return 0
          | .error e =>
              let (l, c) := position t e
              IO.eprintln s!"error: {e.reason} at {l}:{c} [{e.code}]"; return 1
  | ["--compact", file] => runLayout (.ok ∘ (Layout.compactAll ·)) file
  | ["--minimised", file] => runLayout (.ok ∘ (Layout.minimisedAll ·)) file
  | ["--pretty", file] => runLayout (Layout.writePretty {} {}) file
  | ["--pretty", file, indent, width] =>
      match (do Layout.Options.make? (← indent.toNat?) (← width.toNat?)) with
      | some o => runLayout (Layout.writePretty {} o) file
      | none => do IO.eprintln s!"the indent and the width are whole numbers, the indent at most {Layout.maxIndent}"; return 2
  | ["--time", ty, text] =>
      match timeType? ty with
      | some t => do
          let ok := Time.check t text.toList
          IO.println (if ok then "ok" else "invalid"); return if ok then 0 else 1
      | none => do IO.eprintln s!"{ty} is not a std/time type"; return 2
  | ["--time-batch", file] => runTimeBatch file
  | ["--schema-suite", dir] => runSchemaSuite dir "schema-suite.haus"
  | ["--schema-suite", dir, types] => runSchemaSuite dir types
  | ["--schema-batch", types, file] => runSchemaBatch types file
  | ["--json-suite", dir] => runJsonSuite dir "json-suite.haus"
  | ["--json-suite", dir, types] => runJsonSuite dir types
  | ["--json-batch", types, file] => runJsonBatch true types file
  | ["--json-read-batch", types, file] => runJsonBatch false types file
  | ["--haus-json-batch", file] => runLineBatch hausJsonLine file
  | ["--haus-json-read-batch", file] => runLineBatch (readLine (Haus.JSON.readHausJsonAt {})) file
  -- The import's errors are errors in the text (§16.1), at `$`.
  | ["--import-batch", file] => runLineBatch (readLine fun t => (Haus.JSON.readImport {} t).mapError (([], ·))) file
  | ["--limits-batch", file] => runLineBatch limitsLine file
  | ["--schema-check-batch", file] => runLineBatch schemaCheckLine file
  | [file] => do
      match parseBytes (← IO.FS.readBinFile file) with
      | .ok vs => IO.print (String.ofList (Haus.JSON.writeHausJsonLines vs)); return 0
      | .error e => IO.eprintln s!"error: {e}"; return 1
  | _ => do IO.eprintln "usage: haus-ref FILE | --document FILE | --suite DIR | --batch DIR N | --canonical FILE | --compact FILE | --minimised FILE | --pretty FILE [INDENT WIDTH] | --canonical-batch DIR N | --write-batch LAYOUT DIR N | --time TYPE TEXT | --time-batch FILE | --schema-suite DIR [TYPES] | --schema-batch TYPES FILE | --json-suite DIR [TYPES] | --json-batch TYPES FILE | --json-read-batch TYPES FILE | --haus-json-batch FILE | --haus-json-read-batch FILE | --import-batch FILE | --limits-batch FILE | --schema-check-batch FILE | --packages FILE [CASE] | --packages-batch FILE | --packages-report FILE | --stream-suite DIR | --positions FILE | --equality FILE | --format-options FILE | --format-suite DIR | --format-batch STYLE INDENT WIDTH DIR N"; return 2
