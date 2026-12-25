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

/-- The steps that a clause takes itself, by the type and the place of the argument: for binders that lead to it. -/
abbrev Own := Std.HashMap (Nat × List Nat) Nat

/-- The steps of the string of `std/uuid`'s `Uuid` in its own rule. -/
def uuidSteps (std : Thunk StdRules) : Nat := match std.get.uuid with
  | some r => r.args.foldl (fun n a => max n a.steps) 0
  | none => 0

def stepsOk (T : Types) (own : Own) (uuid : Nat) (r : TRule) (off : Nat) : RM Unit := do
  for a in r.args do
    tick (a.through.length + 1)
    if totalSteps own uuid a > maxSteps then
      tooLarge T.defs[r.d]!.unit off s!"more than {maxSteps} steps for each character of an argument, all the rules that read it together"

/--
The rules of the file `u`: its definitions in source order, each in its
steps (rules.md §8.2), then the functions nothing calls (§8.1). `ids` gives
the definition of each type of the file by its place.
-/
def loadRules (T : Types) (std : Thunk StdRules) (u : Nat) (file : File) (skip : Std.HashSet Nat)
    (ids : Std.HashMap Nat Nat) (own : Own) : RM (Array TRule × Array (String × Use) × Own) := do
  -- What is defined so far; each is held once, so that adding to it copies nothing.
  let mut names : Std.HashMap String Entry := {}
  let mut fns : Std.HashMap String Nat := {}
  let mut defs : Array PDef := #[]
  let mut taken : Std.HashSet String := {}
  let mut rules : Array TRule := #[]
  let mut pats : Array (String × Use) := #[]
  let mut own := own
  for h : k in [0:file.defs.size] do
    tick
    let name := match file.defs[k] with
      | .chars n off _ | .fn n off _ _ | .pat n off _ _ => some (n, off)
      | .type _ => none
    if let some (n, off) := name then
      let twice := taken.contains n
      taken := taken.insert n
      need (!twice) u off s!"{n} is defined twice"
    match file.defs[k] with
    | .chars n off items =>
      let s ← loadChars { unit := u, names, fns, pats := defs } items off
      names := names.insert n (charsEntry s)
    | .fn n off params body =>
      let i ← loadFn { unit := u, names, fns, pats := defs } n off params body
      fns := fns.insert n i
    | .pat n off body conds =>
      let (P, use) ← loadPat { unit := u, names, fns, pats := defs } off body conds
      pats := pats.push (n, use)
      names := names.insert n (.pat defs.size)
      defs := defs.push P
    | .type d =>
      if skip.contains k then
        if d.rule.isSome || (file.defs[:k].any fun | .type e => e.name == d.name | _ => false) then
          badRule u d.off s!"the type {msgText d.name} is defined twice, or reaches a type the file doesn't define"
      let some r := d.rule | continue
      let some id := ids.get? k | badRule u d.off "the type isn't resolved"
      let R ← loadRule { unit := u, names, fns, pats := defs } T id d r
      for a in R.args do if a.steps > 0 then own := own.insert (id, a.path) a.steps
      stepsOk T own (if R.args.any (·.through.contains none) then uuidSteps std else 0) R r.off
      -- 6. The examples are values of the type's shape; they aren't run (rules.md §4.4, §10).
      let closed := T.closed[id]!
      for e in r.examples do
        tick
        match decode T {} ⟨T.defs[id]!.root, closed - 1⟩ e.value {} with
        | .ok _ _ => pure ()
        | .error x _ => badRule u e.off s!"an example that is no value of the type: {x.reason} at {x.place}"
      rules := rules.push { R with sets := #[] }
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
  let mut pats : Array (Array (String × Use)) := #[]
  let mut own : Own := {}
  for h : u in [0:units.size] do
    let unit := units[u]
    let (rs, ps, own') ← Prod.fst <$> building {} (loadRules T std u unit.file unit.skip ids[u]! own)
    own := own'
    pats := pats.push ps
    for r in rs do rules := rules.insert r.d r
  -- Every reader counts, also of a type defined after the one that binds it, or in another file.
  let _ ← building {} (do
    for (_, r) in rules do
      stepsOk T own (if r.args.any (·.through.contains none) then uuidSteps std else 0) r T.defs[r.d]!.off
      : RM Unit)
  let summed := rules.map fun _ r => { r with args := r.args.map fun a =>
    if a.steps == 0 then a
    else { a with steps := totalSteps own (if a.through.contains none then uuidSteps std else 0) a } }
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

/-- A schema given as text, without a file name: its types' ids start with `./schema` (core §13.3). -/
def loadTextWith (std : Thunk StdRules) (text : Text) (id : String := "./schema") : Except Err Schema := do
  let file ← parse text
  let imports ← file.imports.mapM stdImport
  load std #[{ id, file, imports }]

/-! ## The standard modules -/

/-- `std/time` and `std/uuid`, their schemas read as they are published. -/
def stdRulesOf : StdRules :=
  let rulesOf (id text : String) : Std.HashMap String TRule :=
    match loadTextWith (Thunk.pure {}) text.toList id with
    | .ok S => S.rules.fold (fun m d r => m.insert S.types.defs[d]!.name r) {}
    | .error _ => {}
  { time := rulesOf "std/time" (include_str "../../../std/time.schema.haus")
    uuid := (rulesOf "std/uuid" (include_str "../../../std/uuid.schema.haus")).get? "Uuid" }

def stdRules : Thunk StdRules := Thunk.mk fun _ => stdRulesOf

/-- **A schema given as one text** (core §14). -/
def loadText (text : Text) : Except Err Schema := loadTextWith stdRules text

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
