import Haus.Compiled.Decode
import Haus.SchemaFile.Check

/-!
# One `load` for a schema (core §14, rules.md §8)

`load` takes the files of a schema, read (`Haus.Compiled.parse`) and with
their imports found, and gives the compiled schema: its types
(`compileTypes`), then the rules of each file in order. The load cost is one
sum over all of them. `loadText` loads a schema given as one text, which can
import the standard modules only; `Haus.Compiled.Files` loads one from a
tree of files. The standard modules' own rules are loaded by the same
function, apart: they add nothing to a schema's cost (core §14).
-/

namespace Haus.Compiled
open Haus

/-- The rules of the standard modules (rules.md §9.6: with the rule engine, like any other). -/
structure StdRules where
  time : Std.HashMap String TRule := {}
  uuid : Option TRule := none
  deriving Inhabited

/-- A schema that has loaded. -/
structure Schema where
  /-- Per file, the part of its types' ids before `#`. -/
  units : Array String := #[]
  types : Types := {}
  /-- Per definition with a rule, its rule. -/
  rules : Std.HashMap Nat TRule := {}
  /-- Per file, the uses of its named patterns' definitions. -/
  pats : Array (Array (String × Use)) := #[]
  std : Thunk StdRules := Thunk.pure {}
  entries : Nat := 0
  pairs : Nat := 0
  work : Nat := 0
  warnings : Array Warning := #[]
  warned : Nat := 0
  /-- The first error of core §14 in a file that a runner loads all the same (rules.md Appendix A). -/
  noted : Option Err := none
  deriving Inhabited

/-- The load cost of a schema that has loaded. -/
def Schema.cost (S : Schema) : Nat := entryWeight * S.entries + S.pairs

/-- A part of loading that builds something of its own: the counts go on, what it built is given back. -/
def building {σ τ α : Type} (d : τ) (x : M τ α) : M σ (α × τ) := fun s =>
  let old := s.data
  match x { entries := s.entries, pairs := s.pairs, work := s.work, warnings := s.warnings, warned := s.warned, noted := s.noted, data := d } with
  | .ok a t => .ok (a, t.data) { entries := t.entries, pairs := t.pairs, work := t.work, warnings := t.warnings, warned := t.warned, noted := t.noted, data := old }
  | .error e t => .error e { entries := t.entries, pairs := t.pairs, work := t.work, warnings := t.warnings, warned := t.warned, noted := t.noted, data := old }

/-- The steps that the clauses of a type take themselves, added up, by the type and the place of the argument: for binders that lead to it. -/
abbrev Own := Std.HashMap (Nat × List Nat) Nat

/-- The steps of the string of `std/uuid`'s `Uuid` in its own rule. -/
def uuidSteps (std : Thunk StdRules) : Nat := match std.get.uuid with
  | some r => r.args.foldl (fun n a => max n a.steps) 0
  | none => 0

/--
Whether all the rules that read an argument of `r` together keep to the steps
for each character, those of the types inside that its nested binders lead to
added to its own. A clause that goes over is reported at its place.
-/
def stepsOk (T : Types) (own : Own) (uuid : Nat) (r : TRule) (off : Nat) : RM Unit := do
  for a in r.args do
    tick (a.through.length + 1)
    if totalSteps own uuid a > maxSteps then
      tooLarge T.defs[r.d]!.unit (r.offs.getD a.tag off) s!"more than {maxSteps} steps for each character of an argument, all the rules that read it together"

/-- What the definitions of a file have given so far. Each part is held once, so that adding to it copies nothing. -/
structure Defined where
  names : Std.HashMap String Entry := {}
  fns : Std.HashMap String Nat := {}
  defs : Array PDef := #[]
  taken : Std.HashSet String := {}
  rules : Array TRule := #[]
  pats : Array (String × Use) := #[]
  own : Own := {}

/-- The name of a definition that isn't a type, and its place. -/
def Def.named : Def → Option (String × Nat)
  | .chars n off _ | .fn n off _ _ | .pat n off _ _ => some (n, off)
  | .type _ => none

/-- The steps that decoding took, whether it accepted the value or not. -/
def decodeSteps {α : Type} : EStateM.Result DErr Met α → Nat
  | .ok _ m | .error _ m => m.steps

/-- A type of the file `u`, its `k`-th definition: its rule, if it has one, checked and loaded. -/
def loadTypeRule (T : Types) (u : Nat) (file : File) (skip : Std.HashSet Nat)
    (ids : Std.HashMap Nat Nat) (k : Nat) (d : TypeDef) (st : Defined) : RM Defined := do
  if skip.contains k then
    if d.rule.isSome || (file.defs[:k].any fun | .type e => e.name == d.name | _ => false) then
      badRule u d.off s!"the type {msgText d.name} is defined twice, or reaches a type the file doesn't define"
  match d.rule with
  | none => return st
  | some r =>
    let some id := ids.get? k | badRule u d.off "the type isn't resolved"
    let { names, fns, defs, taken, rules, pats, own } := st
    let R ← loadRule { unit := u, names, fns, pats := defs } T id d r
    let own := R.args.foldl (fun (own : Own) a => if a.steps > 0 then own.insert (id, a.path) (own.getD (id, a.path) 0 + a.steps) else own) own
    -- 7. The examples are values of the type's shape; they aren't run (rules.md §4.4, §10).
    let closed := T.closed[id]!
    for e in r.examples do
      let got := decode T {} ⟨T.defs[id]!.root, closed - 1⟩ e.value {}
      tick (1 + decodeSteps got)
      match got with
      | .ok _ _ => pure ()
      | .error x _ => badRule u e.off s!"an example that is no value of the type: {x.reason} at {x.place}"
    return { names, fns, defs, taken, rules := rules.push { R with sets := #[] }, pats, own }

/-- One definition of the file `u`, its `k`-th, in its steps (rules.md §8.2). -/
def loadDef (T : Types) (u : Nat) (file : File) (skip : Std.HashSet Nat)
    (ids : Std.HashMap Nat Nat) (k : Nat) (d : Def) (st : Defined) : RM Defined := do
  match d with
  | .chars n off items =>
    let { names, fns, defs, taken, rules, pats, own } := st
    let s ← loadChars { unit := u, names, fns, pats := defs } items off
    return { names := names.insert n (charsEntry s), fns, defs, taken, rules, pats, own }
  | .fn n off params body =>
    let { names, fns, defs, taken, rules, pats, own } := st
    let i ← loadFn { unit := u, names, fns, pats := defs } n off params body
    return { names, fns := fns.insert n i, defs, taken, rules, pats, own }
  | .pat n off body conds =>
    let { names, fns, defs, taken, rules, pats, own } := st
    let (P, use) ← loadPat { unit := u, names, fns, pats := defs } off body conds
    return { names := names.insert n (.pat defs.size), fns, defs := defs.push P, taken, rules, pats := pats.push (n, use), own }
  | .type d => loadTypeRule T u file skip ids k d st

/-- The definitions of the file `u` from the `k`-th on, in source order. -/
def loadDefs (T : Types) (u : Nat) (file : File) (skip : Std.HashSet Nat)
    (ids : Std.HashMap Nat Nat) : List Def → Nat → Defined → RM Defined
  | [], _, st => return st
  | d :: ds, k, st => do
    tick
    let { names, fns, defs, taken, rules, pats, own } := st
    let (twice, taken) := match d.named with
      | some (n, _) => (taken.contains n, taken.insert n)
      | none => (false, taken)
    if let some (n, off) := d.named then need (!twice) u off s!"{n} is defined twice"
    let st ← loadDef T u file skip ids k d { names, fns, defs, taken, rules, pats, own }
    loadDefs T u file skip ids ds (k + 1) st

/--
The rules of the file `u`: its definitions in source order, each in its
steps (rules.md §8.2), then the functions nothing calls (§8.1). `ids` gives
the definition of each type of the file by its place.
-/
def loadRules (T : Types) (u : Nat) (file : File) (skip : Std.HashSet Nat)
    (ids : Std.HashMap Nat Nat) (own : Own) : RM (Array TRule × Array (String × Use) × Own) := do
  let { rules, pats, own, .. } ← loadDefs T u file skip ids file.defs.toList 0 { own }
  let st := (← get).data
  for F in st.fns do
    if !F.called then badRule u F.off s!"the function {F.name} is never called"
  -- The sets are known now that every definition is read.
  return (rules.map fun r => { r with sets := st.psets }, pats, own)

/-- **Loading a schema**: its files, the first the entry, the imports of each found. -/
def loadUnits (std : Thunk StdRules) (units : Array SUnit) (lenient : Bool) : M Unit Schema := do
  let (T, _) ← building {} (compileTypes units lenient)
  let mut ids : Array (Std.HashMap Nat Nat) := Array.replicate units.size {}
  for h : i in [0:T.defs.size] do
    tick
    ids := ids.modify T.defs[i].unit (·.insert T.defs[i].index i)
  let mut rules : Std.HashMap Nat TRule := {}
  -- In the order of the files and their definitions.
  let mut all : Array TRule := #[]
  let mut pats : Array (Array (String × Use)) := #[]
  let mut own : Own := {}
  for (unit, u) in units.zipIdx do
    let (rs, ps, own') ← Prod.fst <$> building {} (loadRules T u unit.file unit.skip ids[u]! own)
    own := own'
    pats := pats.push ps
    for r in rs do rules := rules.insert r.d r
    all := all ++ rs
  -- Every reader counts, also of a type defined after the one that binds it, or in another file: so this comes after
  -- every error of a definition, the first clause that goes over by its place (rules.md §8.2, step 5).
  let _ ← building {} (do
    for r in all do
      stepsOk T own (if r.args.any (·.through.contains none) then uuidSteps std else 0) r T.defs[r.d]!.off
      : RM Unit)
  let summed := rules.map fun _ r => { r with args := r.args.map fun a =>
    if a.steps == 0 then a
    else { a with total := totalSteps own (if a.through.contains none then uuidSteps std else 0) a } }
  let s ← get
  return { units := units.map (·.id), types := T, rules := summed, pats, std, entries := s.entries, pairs := s.pairs, work := s.work,
           warnings := s.warnings, warned := s.warned, noted := s.noted }

def load (std : Thunk StdRules) (units : Array SUnit) (lenient : Bool := false) : Except Err Schema :=
  match loadUnits std units lenient { data := () } with
  | .ok S _ => .ok S
  | .error e _ => .error e

/-- What an import of a schema given as text is: a standard module, or the error of core §13.3. -/
def stdImport (i : Import) : Except Err Target :=
  if i.module == "std/time" then .ok .time
  else if i.module == "std/uuid" then .ok .uuid
  else if i.module.startsWith "std/" then
    .error { code := .unknownModule, off := i.off, reason := s!"unknown module {msgText i.module}: the standard modules are std/time and std/uuid" }
  else match SchemaFile.checkModule i.module with
    | .error e => .error { code := e.code, reason := e.message, off := i.off }
    | .ok () => .error { code := .importUnavailable, off := i.off, reason := s!"can't import {msgText i.module}" }

/-- The most bytes of UTF-8 that a schema's text may have, as a schema file (core §13.3). -/
def maxSchemaBytes : Nat := 1024 * 1024

/-- The bytes of a text as UTF-8. -/
def utf8Size (text : Text) : Nat := text.foldl (fun n c => n + c.utf8Size) 0

/-- A schema's text read: one over the limit is refused before it is parsed. -/
def readText (text : Text) : Except Err File :=
  if utf8Size text > maxSchemaBytes then .error { code := .fileTooLarge, reason := "the schema is larger than 1 MiB" }
  else parse text

/-- What is read is within the limit, and is what `parse` gives. -/
theorem readText_ok {text : Text} {file : File} (h : readText text = .ok file) : utf8Size text ≤ maxSchemaBytes ∧ parse text = .ok file := by
  unfold readText at h
  split at h
  · cases h
  · exact ⟨by omega, h⟩

/-- A schema given as text, without a file name: its types' ids start with `./schema` (core §13.3). -/
def loadTextWith (std : Thunk StdRules) (text : Text) (id : String := "./schema") : Except Err Schema := do
  let file ← readText text
  let imports ← file.imports.mapM stdImport
  load std #[{ id, file, imports }]

/-! ## The standard modules -/

/-- The rules of a schema given as text, by the names of their types. -/
def rulesByName (id text : String) : Std.HashMap String TRule :=
  match loadTextWith (Thunk.pure {}) text.toList id with
  | .ok S => S.rules.fold (fun m d r => m.insert S.types.defs[d]!.name r) {}
  | .error _ => {}

@[irreducible] def stdTimeText : String := include_str "../../../std/time.schema.haus"
@[irreducible] def stdUuidText : String := include_str "../../../std/uuid.schema.haus"

/-- `std/time` and `std/uuid`, their schemas read as they are published. -/
def stdRulesOf : StdRules :=
  { time := rulesByName "std/time" stdTimeText
    uuid := (rulesByName "std/uuid" stdUuidText).get? "Uuid" }

def stdRules : Thunk StdRules := Thunk.mk fun _ => stdRulesOf

-- Both files load: a file that didn't would leave its types without rules.
#guard Time.TimeType.all.all fun k => stdRulesOf.time.contains k.name
#guard stdRulesOf.uuid.isSome

/-- **A schema given as one text** (core §14). -/
def loadText (text : Text) : Except Err Schema := loadTextWith stdRules text

/-- **A schema's text over the limit is `file-too-large`** (core §13.3), whatever is in it. -/
theorem loadText_too_large {text : Text} (h : utf8Size text > maxSchemaBytes) :
    loadText text = .error { code := .fileTooLarge, reason := "the schema is larger than 1 MiB" } := by
  simp [loadText, loadTextWith, readText, h, bind, Except.bind]

-- The limit counts bytes, not characters: 1 MiB is 349,525 times `€` and one more byte.
#guard utf8Size ('a' :: List.replicate 349525 '€') == maxSchemaBytes
#guard match loadText ('a' :: 'a' :: List.replicate 349525 '€') with | .error e => e.code == .fileTooLarge | .ok _ => false

/-! ## Decoding with it -/

def Schema.ruled (S : Schema) : Ruled :=
  { rule := S.rules.get?, time := fun n => S.std.get.time.get? n, uuid := S.std.get.uuid }

/-- The place of a type of the entry file, by its name, if it has no parameters; and whether it is a `Stream`. -/
def Schema.typeOf (S : Schema) (name : String) : Option (Pos × Bool) :=
  (S.types.defs.findIdx? fun d => d.unit == 0 && d.name == name).bind fun i =>
    let d := S.types.defs[i]!
    if S.types.closed[i]! == 0 then none else some (⟨d.root, S.types.closed[i]! - 1⟩, d.stream)

/-- A value decoded with a type of the schema, every rule checked, with what the meter counted. -/
def Schema.decode (S : Schema) (p : Pos) (v : Value) : Except DErr Schema.Typed × Met :=
  match Compiled.decode S.types S.ruled p v {} with
  | .ok x m => (.ok x, m)
  | .error e m => (.error e, m)

end Haus.Compiled
