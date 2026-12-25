import Haus.Compiled.Meter
import Haus.Compiled.Parse
import Haus.Schema.Types

/-!
# The compiled schema: types (core §14)

`compileTypes` builds the graph of core §14 from the type definitions of a
schema's files:

* **Type nodes.** Every written type expression is one node (`Node`), in one
  array for the whole schema (`Types.nodes`); a definition is a range of it.
  Parentheses are none, a spread is no node.
* **Members.** The members of a record and the cases of a variant, after its
  spreads (`Types.shapes`), one list per written node. A spread copies
  entries, one level deep; an entry refers to the node of its type.
* **Instances.** `Inst` is a definition with its arguments. A place in the
  compiled schema (`Pos`) is a node with the instance it is read in: a
  parameter in it stands for the instance's argument. So the nodes of a
  definition are written once, and each instance adds the table of what its
  names stand for, which is what its entries pay for. Arguments are terms
  (`TermKey`) that are the same number when they are the same type: a term
  names its parts by their numbers, so no type is ever written out.
* **Names.** Each definition without parameters is an instance too, and
  keeps its identity; where a chain of names ends is worked out once per
  instance (`Inst.head`).

References between definitions are never followed on the call stack: chains
of names, spreads, instances and the strongly connected components of the
graphs are loops over arrays (core §14, "The work of loading").

The steps, in order: names and arities (`resolve`); recursion that no
record, array or payload guards, and nested `Secret`s (`follow`); parameters
that grow along a cycle (core §9.10); types that spread themselves; the
size of every definition, by arithmetic; the budget; then the instances,
each counted before it is made; and only then are members copied.
-/

namespace Haus.Compiled
open Haus

/-! ## What the graph holds -/

/-- The prelude's types without arguments, and those of the standard modules. -/
inductive Prim where
  | string | bytes | bool | decimal | any
  | int (k : Schema.IntType)
  | float (k : Schema.FloatType)
  | time (k : Time.TimeType)
  | uuid
  deriving Repr, DecidableEq

instance : Inhabited Prim := ⟨.any⟩

def Prim.hash : Prim → UInt64
  | .string => 1 | .bytes => 2 | .bool => 3 | .decimal => 4 | .any => 5 | .uuid => 6
  | .int .int => 7 | .int (.signed n) => mixHash 8 n.toUInt64 | .int (.unsigned n) => mixHash 9 n.toUInt64
  | .float .f32 => 10 | .float .f64 => 11
  | .time k => mixHash 12 (Hashable.hash k.name)
instance : Hashable Prim := ⟨Prim.hash⟩

/-- The prelude's types with one argument. -/
inductive Wrap where
  | array | map | maybe | secret
  deriving Repr, DecidableEq, Inhabited, Hashable

/-- A member as written: a field or a case, or a spread of the definition `d`. -/
inductive Member where
  | field (sym : Nat) (key : String) (optional : Bool) (ty : Nat) (deprecated : Bool)
  | case (sym : Nat) (tag : String) (args : Array Nat) (deprecated : Bool)
  | spread (d : Nat) (off : Nat)
  deriving Repr, Inhabited

/-- The nodes of the types written in a member. -/
def Member.parts : Member → List Nat
  | .field _ _ _ ty _ => [ty]
  | .case _ _ args _ => args.toList
  | .spread _ _ => []

/-- What a member takes to go through: itself and its arguments. -/
def Member.width : Member → Nat
  | .case _ _ args _ => 1 + args.size
  | _ => 1

/-- A type node; its parts, and what a name stands for, are numbers. -/
inductive Node where
  | param (i : Nat)
  | prim (p : Prim)
  | wrap (k : Wrap) (a : Nat)
  | result (e a : Nat)
  | named (d : Nat) (args : Array Nat)
  | record (closed : Bool) (ms : Array Member)
  | variant (closed : Bool) (ms : Array Member)
  deriving Repr, Inhabited

/-- The nodes of the types written in a node: its arguments, its fields' types, the arguments of its cases. -/
def Node.parts : Node → List Nat
  | .param _ | .prim _ => []
  | .wrap _ a => [a]
  | .result e a => [e, a]
  | .named _ args => args.toList
  | .record _ ms | .variant _ ms => ms.toList.flatMap Member.parts

/-- What a node takes to go through, beside itself: its arguments, or its members and theirs. -/
def Node.width : Node → Nat
  | .named _ args => args.size
  | .record _ ms | .variant _ ms => (ms.toList.map Member.width).sum
  | _ => 2

/-- A type definition of the schema: its nodes are `base … base + count - 1`, a contiguous range. -/
structure TDef where
  unit : Nat
  /-- Its place among the definitions of its file. -/
  index : Nat
  name : String
  id : String
  off : Nat
  arity : Nat
  /-- The number of its first parameter among the parameters of all definitions. -/
  paramBase : Nat := 0
  stream : Bool := false
  deprecated : Bool := false
  hasRule : Bool := false
  direct : Bool := true
  base : Nat := 0
  count : Nat := 0
  /-- The node of its type; for a `Stream`, of an item. -/
  root : Nat := 0
  /-- Its entries: its type nodes and the members of its records and variants after their spreads. -/
  size : Nat := 0
  deriving Repr, Inhabited

/-- A place in the compiled schema: a node, read in an instance. -/
structure Pos where
  node : Nat
  inst : Nat
  deriving Repr, DecidableEq, Inhabited, Hashable

/-- What a type argument is, its parts by their numbers (core §14, "Instances"). -/
inductive TermKey where
  | prim (p : Prim)
  | wrap (k : Wrap) (a : Nat)
  | result (e a : Nat)
  /-- A named type: an instance, or a definition without parameters. -/
  | inst (i : Nat)
  /-- A record or variant written as an argument: its place, and what its parameters stand for. -/
  | inline (node : Nat) (args : Array Nat)
  deriving DecidableEq, Inhabited, Hashable

/-- A term: where it was first written, and how many `Secret`s stand directly around one another at its top. -/
structure Term where
  pos : Pos
  secrets : Nat
  deriving Repr, Inhabited

/-- An instance: a definition and its arguments (terms); a definition without parameters is one, with none. -/
structure Inst where
  d : Nat
  args : Array Nat := #[]
  /-- Per node of the definition: 1 + the instance a name stands for there, 0 for other nodes. -/
  refs : Array Nat := #[]
  /-- Where its chain of names ends: a node that is no name and no parameter. -/
  head : Pos := default
  deriving Repr, Inhabited

/-- A field of a record after its spreads. `env`: the instance its type is read in, if it isn't the record's own. -/
structure CField where
  sym : Nat
  key : String
  optional : Bool
  ty : Nat
  env : Option Nat
  deprecated : Bool
  deriving Repr, Inhabited

/-- A case of a variant after its spreads. -/
structure CCase where
  sym : Nat
  tag : String
  args : Array Nat
  env : Option Nat
  /-- One argument that stands for a record (core §15, "record case"). -/
  recordCase : Bool
  deprecated : Bool
  deriving Repr, Inhabited

/-- What a record or variant node holds, by key or tag. -/
inductive Shape where
  | none
  | record (closed : Bool) (fields : Array CField) (index : Std.HashMap Nat Nat) (required : Nat)
  | variant (closed : Bool) (cases : Array CCase) (index : Std.HashMap Nat Nat)
  deriving Inhabited

/-- The compiled types of a schema. -/
structure Types where
  defs : Array TDef := #[]
  nodes : Array Node := #[]
  /-- The definition of each node. -/
  owner : Array Nat := #[]
  shapes : Array Shape := #[]
  insts : Array Inst := #[]
  terms : Array Term := #[]
  /-- Per definition without parameters, 1 + its instance; 0 for a generic one. -/
  closed : Array Nat := #[]
  /-- The number of each key and tag of the schema. -/
  syms : Std.HashMap String Nat := {}
  deriving Inhabited

/-! ## The files of a schema -/

/-- What a module of an import is, once found. -/
inductive Target where
  | time
  | uuid
  | unit (k : Nat)
  deriving Repr, Inhabited, BEq

/-- A file of a schema: the part of its types' ids before `#`, and what its imports are, in order. -/
structure SUnit where
  id : String
  file : File
  imports : Array Target
  /-- Definitions left out, by their places: only a runner of rules.md Appendix A does that, for types that don't resolve. -/
  skip : Std.HashSet Nat := {}
  /-- Definitions whose types that runner takes as `Any`, as they are wrong in another way. -/
  stub : Std.HashSet Nat := {}
  deriving Inhabited

/-- What a name stands for in a file. -/
inductive Named where
  | prim (p : Prim)
  | wrap (k : Wrap)
  | result
  | stream
  | defn (d : Nat)
  deriving Repr, Inhabited

/-- The prelude (core §13): in the scope of every file, and never defined again. -/
def prelude : List (String × Named) :=
  [("String", .prim .string), ("Bytes", .prim .bytes), ("Bool", .prim .bool), ("Decimal", .prim .decimal),
   ("Any", .prim .any), ("Int", .prim (.int .int)),
   ("Int8", .prim (.int (.signed 8))), ("Int16", .prim (.int (.signed 16))),
   ("Int32", .prim (.int (.signed 32))), ("Int64", .prim (.int (.signed 64))),
   ("UInt8", .prim (.int (.unsigned 8))), ("UInt16", .prim (.int (.unsigned 16))),
   ("UInt32", .prim (.int (.unsigned 32))), ("UInt64", .prim (.int (.unsigned 64))),
   ("Float32", .prim (.float .f32)), ("Float64", .prim (.float .f64)),
   ("Array", .wrap .array), ("Map", .wrap .map), ("Maybe", .wrap .maybe), ("Secret", .wrap .secret),
   ("Result", .result), ("Stream", .stream)]

def preludeScope : Std.HashMap String Named := Std.HashMap.ofList prelude

/-- The types of the standard modules (core §13.2). -/
def stdNamed (t : Target) (n : String) : Option Named :=
  match t with
  | .time => (Time.TimeType.all.find? (·.name == n)).map fun k => .prim (.time k)
  | .uuid => if n == "Uuid" then some (.prim .uuid) else none
  | .unit _ => none

/-! ## The state of the building -/

structure TSt where
  insts : Array Inst := #[]
  instMap : Std.HashMap (Nat × Array Nat) Nat := {}
  terms : Array Term := #[]
  termMap : Std.HashMap TermKey Nat := {}
  deriving Inhabited

abbrev TM := M TSt

def errAt {σ α : Type} (code : Code) (reason : String) (d : TDef) : M σ α :=
  throw { code, reason, unit := d.unit, off := d.off, defn := some d.index }

/-! ## Names (step 1) -/

/-- What `declare` has of one file so far: the definitions, the names of the file, and the number of parameters. -/
structure DeclSt where
  defs : Array TDef
  names : Std.HashMap String Named
  paramBase : Nat

/-- That no parameter appears twice. -/
def checkParams {σ : Type} (u k off : Nat) : List String → Std.HashSet String → M σ Unit
  | [], _ => return ()
  | p :: ps, seen => do
    tick
    if seen.contains p then throw { code := .invalidParameter, reason := s!"parameter {msgText p} appears twice", unit := u, off, defn := some k }
    else checkParams u k off ps (seen.insert p)

/-- One type definition more, the `k`-th definition of the file `u`. -/
def declareType {σ : Type} (u k : Nat) (id : String) (d : TypeDef) (st : DeclSt) : M σ DeclSt := do
  if st.names.contains d.name then
    throw { code := .duplicateType, reason := s!"type {msgText d.name} is defined twice", unit := u, off := d.off, defn := some k }
  else if preludeScope.contains d.name then
    throw { code := .redefinePrelude, reason := s!"{msgText d.name} is a prelude type and can't be redefined", unit := u, off := d.off, defn := some k }
  else
    checkParams u k d.off d.params.toList {}
    let { defs, names, paramBase } := st
    let names := names.insert d.name (.defn defs.size)
    return { names
             defs := defs.push { unit := u, index := k, name := d.name, id := s!"{id}#{d.name}", off := d.off,
                                 arity := d.params.size, paramBase, deprecated := d.deprecated, hasRule := d.rule.isSome,
                                 direct := d.direct }
             paramBase := paramBase + d.params.size }

/-- The type definitions of the file `u` from its `k`-th definition on. -/
def declareDefs {σ : Type} (u : Nat) (unit : SUnit) : List Def → Nat → DeclSt → M σ DeclSt
  | [], _, st => return st
  | d :: ds, k, st => do
    tick
    if unit.skip.contains k then declareDefs u unit ds (k + 1) st
    else match d with
      | .type d => do
        let st ← declareType u k unit.id d st
        declareDefs u unit ds (k + 1) st
      | _ => declareDefs u unit ds (k + 1) st

/-- The names that an import brings into the file `u`; `own` has the types of each file, `seen` the names imported so far. -/
def importNames {σ : Type} (u : Nat) (own : Array (Std.HashMap String Named)) (module : String) (t : Target) :
    List (String × Nat) → Std.HashMap String Named → Std.HashSet String → M σ (Std.HashMap String Named × Std.HashSet String)
  | [], scope, seen => return (scope, seen)
  | (n, off) :: ns, scope, seen => do
    tick
    if seen.contains n then throw { code := .duplicateImport, reason := s!"{msgText n} is imported twice", unit := u, off }
    else if scope.contains n then throw { code := .duplicateType, reason := s!"type {msgText n} is already imported", unit := u, off }
    else match (match t with
        | .unit k => own[k]!.get? n
        | t => stdNamed t n) with
      | some x => importNames u own module t ns (scope.insert n x) (seen.insert n)
      | none => throw { code := .unknownImport, reason := s!"{msgText module} has no type {msgText n}", unit := u, off }

/-- The names in scope in the file `u`: its own, and those it imports. -/
def scopeOf {σ : Type} (u : Nat) (own : Array (Std.HashMap String Named)) :
    List (Import × Target) → Std.HashMap String Named → Std.HashSet String → M σ (Std.HashMap String Named)
  | [], scope, _ => return scope
  | (i, t) :: is, scope, seen => do
    tick
    let (scope, seen) ← importNames u own i.module t i.names.toList scope seen
    scopeOf u own is scope seen

/-- The definitions of the files, in order, and each file's own types by name. -/
def declareUnits {σ : Type} : List SUnit → Nat → Array TDef → Nat → Array (Std.HashMap String Named) → M σ (Array TDef × Array (Std.HashMap String Named))
  | [], _, defs, _, own => return (defs, own)
  | unit :: us, u, defs, paramBase, own => do
    tick
    let { defs, names, paramBase } ← declareDefs u unit unit.file.defs.toList 0 { defs, names := {}, paramBase }
    declareUnits us (u + 1) defs paramBase (own.push names)

/-- Each file's scope. -/
def scopesOf {σ : Type} (own : Array (Std.HashMap String Named)) : List SUnit → Nat → Array (Std.HashMap String Named) → M σ (Array (Std.HashMap String Named))
  | [], _, out => return out
  | unit :: us, u, out => do
    tick
    let scope ← scopeOf u own (unit.file.imports.zip unit.imports).toList own[u]! {}
    scopesOf own us (u + 1) (out.push scope)

/-- The definitions of the files, in order, and each file's scope. -/
def declare {σ : Type} (units : Array SUnit) : M σ (Array TDef × Array (Std.HashMap String Named)) := do
  let (defs, own) ← declareUnits units.toList 0 #[] 0 #[]
  let scopes ← scopesOf own units.toList 0 #[]
  return (defs, scopes)

abbrev Syms := Std.HashMap String Nat

/-- What `resolve` gives: the definitions with their ranges, the nodes, their definitions, and the numbers of keys and tags. -/
structure Resolved where
  defs : Array TDef
  nodes : Array Node := #[]
  owner : Array Nat := #[]
  syms : Syms := {}

/-- The type definition that `d` was made of. -/
def sourceOf (units : Array SUnit) (d : TDef) : Option TypeDef :=
  match units[d.unit]!.file.defs[d.index]! with
  | .type td => some td
  | _ => none

/-- Whether the type of a definition is a `Stream`. -/
def isStream (units : Array SUnit) (d : TDef) : Bool :=
  match sourceOf units d with
  | some td => match td.body.back? with
    | some (.app "Stream" _ _) => true
    | _ => false
  | none => false

/-- What the nodes of the definition `d` are read with: its nodes start at `base`, and are `count`. -/
structure Ctx where
  units : Array SUnit
  defs : Array TDef
  scope : Std.HashMap String Named
  params : Std.HashMap String Nat
  d : TDef
  base : Nat
  count : Nat
  lenient : Bool

def Ctx.bad {σ α : Type} (C : Ctx) (code : Code) (reason : String) (off : Nat) : M σ α :=
  throw { code, reason, unit := C.d.unit, off, defn := some C.d.index }

/-- What a name written in the definition stands for. -/
def Ctx.named (C : Ctx) (n : String) : Option Named := C.scope.get? n <|> preludeScope.get? n

def Ctx.arity {σ : Type} (C : Ctx) (n : String) (off : Nat) (args : Array Nat) (k : Nat) : M σ Unit :=
  if args.size != k then C.bad .wrongArity s!"{msgText n} needs {k} argument{if k == 1 then "" else "s"}, got {args.size}" off
  else pure ()

/-- The node of a name with its arguments (their nodes); for a `Stream`, also the node of its items. -/
def Ctx.app {σ : Type} (C : Ctx) (last : Bool) (n : String) (off : Nat) (args : Array Nat) : M σ (Node × Option Nat) :=
  match C.named n with
  | none => C.bad .unknownType s!"unknown type {msgText n}" off
  | some (.prim p) => do C.arity n off args 0; return (.prim p, none)
  | some (.wrap w) => do C.arity n off args 1; return (.wrap w args[0]!, none)
  | some .result => do C.arity n off args 2; return (.result args[0]! args[1]!, none)
  | some .stream => do
    C.arity n off args 1
    if !last then C.bad .misplacedStream "Stream can only be the whole type of a definition: type Events = Stream Event" off
    -- Its own node stays, for its entry; nothing refers to it.
    else return (.wrap .array args[0]!, some args[0]!)
  | some (.defn e) => do
    C.arity n off args C.defs[e]!.arity
    if isStream C.units C.defs[e]! then
      C.bad .misplacedStream s!"{msgText n} is a Stream; a stream can only be the whole file, not part of a type" off
    else
      if C.defs[e]!.deprecated then warn { code := .deprecated, unit := C.d.unit, off, message := s!"{msgText n} is deprecated" }
      return (.named e args, none)

def Ctx.spread {σ : Type} (C : Ctx) (n : String) (off : Nat) : M σ Member :=
  match C.named n with
  | none => C.bad .unknownType s!"unknown type {msgText n}" off
  | some (.defn e) => do
    if C.defs[e]!.arity != 0 then C.bad .invalidSpread s!"{msgText n} has parameters; only a type without parameters can be spread" off
    else if isStream C.units C.defs[e]! then C.bad .invalidSpread s!"{msgText n} is a Stream and can't be spread" off
    else
      if C.defs[e]!.deprecated then warn { code := .deprecated, unit := C.d.unit, off, message := s!"{msgText n} is deprecated" }
      return .spread e off
  | some _ => C.bad .invalidSpread s!"{msgText n} is a type of the prelude or a standard module, so it can't be spread" off

/-- The members of a record. A key's or a tag's number: it is read and hashed here, once. -/
def Ctx.fields {σ : Type} (C : Ctx) : List Mem → Array Member → Syms → M σ (Array Member × Syms)
  | [], out, syms => return (out, syms)
  | .field key optional ty dep :: ms, out, syms => do
    tick
    let sym := syms.getD key syms.size
    C.fields ms (out.push (.field sym key optional (C.base + ty) dep)) (syms.insertIfNew key sym)
  | .spread n off :: ms, out, syms => do
    tick
    let m ← C.spread n off
    C.fields ms (out.push m) syms

/-- The cases of a variant. -/
def Ctx.cases {σ : Type} (C : Ctx) : List Alt → Array Member → Syms → M σ (Array Member × Syms)
  | [], out, syms => return (out, syms)
  | .case tag args dep :: as, out, syms => do
    tick (1 + args.size)
    let sym := syms.getD tag syms.size
    C.cases as (out.push (.case sym tag (args.map (C.base + ·)) dep)) (syms.insertIfNew tag sym)
  | .spread n off :: as, out, syms => do
    tick
    let m ← C.spread n off
    C.cases as (out.push m) syms

/-- The node of one written type expression; for a `Stream`, also that of its items. -/
def Ctx.node {σ : Type} (C : Ctx) (last : Bool) (t : TNode) (syms : Syms) : M σ (Node × Option Nat × Syms) :=
  match t with
  | .param p off => match C.params.get? p with
    | some i => return (.param i, none, syms)
    | none => C.bad .unknownParameter s!"unknown type parameter {msgText p}" off
  | .app n off args => do
    tick args.size
    let (node, item) ← C.app last n off (args.map (C.base + ·))
    return (node, item, syms)
  | .record closed ms => do
    let (ms, syms) ← C.fields ms.toList #[] syms
    return (.record closed ms, none, syms)
  | .variant closed as off => do
    if closed && as.isEmpty then
      if C.lenient then
        modify fun s => { s with noted := s.noted <|> some { code := .closedEmptyVariant, reason := "a closed variant needs at least one tag", unit := C.d.unit, off } }
        return (.variant closed #[], none, syms)
      else C.bad .closedEmptyVariant "a closed variant needs at least one tag" off
    else
      let (ms, syms) ← C.cases as.toList #[] syms
      return (.variant closed ms, none, syms)

/-- The nodes of all definitions so far. `item`: the node of the items, if the definition being read is a `Stream`. -/
structure NodesSt where
  nodes : Array Node
  owner : Array Nat
  syms : Syms
  item : Option Nat

/-- The nodes of the definition `k`, from the one with `j` before it on. -/
def Ctx.nodes {σ : Type} (C : Ctx) (k : Nat) : List TNode → Nat → NodesSt → M σ NodesSt
  | [], _, st => return st
  | t :: ts, j, { nodes, owner, syms, item } => do
    tick
    let (node, item', syms) ← C.node (j + 1 == C.count) t syms
    C.nodes k ts (j + 1) { nodes := nodes.push node, owner := owner.push k, syms, item := item' <|> item }

/-- The numbers of a definition's parameters. -/
def numbered {σ : Type} : List String → Nat → Std.HashMap String Nat → M σ (Std.HashMap String Nat)
  | [], _, out => return out
  | p :: ps, i, out => do
    tick
    numbered ps (i + 1) (out.insert p i)

/-- What is read as the type of `d`: `Any` for one that the runner of rules.md Appendix A takes so. -/
def bodyOf (units : Array SUnit) (d : TDef) (td : TypeDef) : Array TNode :=
  if units[d.unit]!.stub.contains d.index then #[.app "Any" td.off #[]] else td.body

/-- The definitions from the `k`-th on. -/
def resolveFrom {σ : Type} (units : Array SUnit) (defs : Array TDef) (scopes : Array (Std.HashMap String Named)) (lenient : Bool) :
    List TDef → Nat → Resolved → M σ Resolved
  | [], _, R => return R
  | d :: ds, k, { defs := out, nodes, owner, syms } => do
    tick
    match sourceOf units d with
    | none => resolveFrom units defs scopes lenient ds (k + 1) { defs := out.push d, nodes, owner, syms }
    | some td => do
      let body := bodyOf units d td
      let params ← numbered td.params.toList 0 {}
      let base := nodes.size
      let C : Ctx := { units, defs, scope := scopes[d.unit]!, params, d, base, count := body.size, lenient }
      let { nodes, owner, syms, item } ← C.nodes k body.toList 0 { nodes, owner, syms, item := none }
      let d := { d with base, count := body.size, root := item.getD (base + body.size - 1), stream := item.isSome }
      resolveFrom units defs scopes lenient ds (k + 1) { defs := out.push d, nodes, owner, syms }

/--
Every written type expression as a node: names defined, with as many
arguments as they take, parameters known, streams and spreads where they may
stand (core §14, "Implementations MUST reject").
-/
def resolve {σ : Type} (units : Array SUnit) (defs : Array TDef) (scopes : Array (Std.HashMap String Named))
    (lenient : Bool) : M σ Resolved :=
  resolveFrom units defs scopes lenient defs.toList 0 { defs := #[] }

/-! ## Following names (steps 2 to 4) -/

/--
Where the names from a node end: a node that is no name, or a parameter of
the node's definition; and the `Secret`s passed on the way, if they are
followed.
-/
structure Follow where
  node : Nat
  param : Option Nat := none
  secrets : Nat := 0
  deriving Repr, Inhabited

/-- What `follow` knows so far: the answers, and per node 0: not looked at, 1: being followed, 2: done. -/
structure FollowSt where
  out : Array Follow
  state : Array Nat

/-- What a node needs first, or its answer. -/
def FollowSt.look (R : Resolved) (thru : Bool) (s : FollowSt) (v : Nat) : Except Nat Follow :=
  match R.nodes[v]! with
  | .param i => .ok { node := v, param := some i }
  | .named d args =>
    let r := R.defs[d]!.root
    if s.state[r]! != 2 then .error r
    else
      let f := s.out[r]!
      match f.param with
      | none => .ok f
      | some i =>
        let a := args[i]!
        if s.state[a]! != 2 then .error a
        else let g := s.out[a]!; .ok { g with secrets := sat (g.secrets + f.secrets) }
  | .wrap .secret a =>
    if !thru then .ok { node := v }
    else if s.state[a]! != 2 then .error a
    else let g := s.out[a]!; .ok { g with secrets := sat (g.secrets + 1) }
  | _ => .ok { node := v }

/-- The rounds of `follow`: each answers the node on top of the stack, or puts the one it needs first there. -/
def followLoop {σ : Type} (R : Resolved) (thru : Bool) : Nat → List Nat → FollowSt → M σ FollowSt
  | _, [], s => return s
  | 0, _ :: _, _ => throw { code := .outOfFuel, reason := "names" }
  | m + 1, v :: stack, s => do
    tick
    match s.look R thru v with
    | .ok ans => followLoop R thru m stack { out := s.out.set! v ans, state := s.state.set! v 2 }
    | .error need =>
      if s.state[need]! == 1 then
        errAt .unguardedRecursion s!"{msgText R.defs[R.owner[need]!]!.name} refers to itself without a record, array or variant in between"
          R.defs[R.owner[need]!]!
      else followLoop R thru m (need :: v :: stack) { out := s.out, state := s.state.set! need 1 }

/-- `follow` from each of the nodes `vs` that isn't done. -/
def followAll {σ : Type} (R : Resolved) (thru : Bool) : List Nat → FollowSt → M σ FollowSt
  | [], s => return s
  | v :: vs, s => do
    tick
    if s.state[v]! != 0 then followAll R thru vs s
    else
      let { out, state } := s
      let s ← followLoop R thru (2 * R.nodes.size) [v] { out, state := state.set! v 1 }
      followAll R thru vs s

/--
`Follow` for every node: a name's is that of its definition's type, or, when
that is a parameter, that of the argument given for it. With `thru`, a
`Secret` is followed too. A node that leads back to itself is recursion
that consumes no input (`unguarded-recursion`, core §9.9): `type Q a = Q a`,
used or not. Each node is answered once, whatever chain it stands in, and put
on the stack once: `Proofs/Follow.lean`.
-/
def follow {σ : Type} (R : Resolved) (thru : Bool) : M σ (Array Follow) := do
  let n := R.nodes.size
  let s ← followAll R thru (List.range n) { out := Array.replicate n default, state := Array.replicate n 0 }
  return s.out

/-- The least first node of the expressions `as`, or `s`. -/
def leastOf (first : Array Nat) (as : List Nat) (s : Nat) : Nat := as.foldl (fun s a => min s first[a]!) s

/-- `starts`, for the nodes that are left. -/
def startsFrom {σ : Type} : List Node → Array Nat → M σ (Array Nat)
  | [], out => return out
  | node :: nodes, out => do
    tick (1 + node.width)
    startsFrom nodes (out.push (leastOf out node.parts out.size))

/-- The first node of the expression that ends at each node: an expression is a contiguous range. -/
def starts {σ : Type} (R : Resolved) : M σ (Array Nat) := startsFrom R.nodes.toList (Array.mkEmpty R.nodes.size)

/-- The edges of core §9.10 found so far: from a parameter to those it is passed to, and of the expanding ones the ends and the node. -/
structure Growth where
  adj : Array (Array Nat)
  growing : Array (Nat × Nat × Nat) := #[]

/-- The parameters among `count` nodes from `v` on, and how many stand before each of the nodes. -/
def paramsAt {σ : Type} (R : Resolved) : Nat → Nat → Array Nat → Array Nat → M σ (Array Nat × Array Nat)
  | 0, _, at_, before => let n := at_.size; return (at_, before.push n)
  | m + 1, v, at_, before => do
    tick
    let n := at_.size
    paramsAt R m (v + 1) (if (match R.nodes[v]! with | .param _ => true | _ => false) then at_.push v else at_) (before.push n)

/-- The edges to the parameter `to` from those written in the argument `a` of the node `v`: the `m` in `at_` from `p` on. -/
def argEdges {σ : Type} (R : Resolved) (at_ : Array Nat) (paramBase to a v : Nat) : Nat → Nat → Growth → M σ Growth
  | 0, _, G => return G
  | m + 1, p, G => do
    tick
    let u := at_[p]!
    let G := match R.nodes[u]! with
      | .param q =>
        let { adj, growing } := G
        { adj := adj.modify (paramBase + q) (·.push to), growing := if u == a then growing else growing.push (paramBase + q, to, v) }
      | _ => G
    argEdges R at_ paramBase to a v m (p + 1) G

/-- The edges of the arguments `as` of the node `v` of `d`, the first of them for the parameter `to`. -/
def nodeEdges {σ : Type} (R : Resolved) (first : Array Nat) (d : TDef) (at_ before : Array Nat) (v : Nat) : List Nat → Nat → Growth → M σ Growth
  | [], _, G => return G
  | a :: as, to, G => do
    tick
    let lo := before[first[a]! - d.base]!
    let G ← argEdges R at_ d.paramBase to a v (before[a - d.base + 1]! - lo) lo G
    nodeEdges R first d at_ before v as (to + 1) G

/-- The edges of the `m` nodes of `d` from `v` on. -/
def defEdges {σ : Type} (R : Resolved) (first : Array Nat) (d : TDef) (at_ before : Array Nat) : Nat → Nat → Growth → M σ Growth
  | 0, _, G => return G
  | m + 1, v, G => do
    tick
    match R.nodes[v]! with
    | .named e args => do
      let G ← nodeEdges R first d at_ before v args.toList R.defs[e]!.paramBase G
      defEdges R first d at_ before m (v + 1) G
    | _ => defEdges R first d at_ before m (v + 1) G

/-- The edges of all definitions. -/
def growthEdges {σ : Type} (R : Resolved) (first : Array Nat) : List TDef → Growth → M σ Growth
  | [], G => return G
  | d :: ds, G => do
    tick
    if d.arity == 0 then growthEdges R first ds G
    else
      let (at_, before) ← paramsAt R d.count d.base #[] (Array.mkEmpty (d.count + 1))
      let G ← defEdges R first d at_ before d.count d.base G
      growthEdges R first ds G

/-- How many parameters all definitions have. -/
def Resolved.params (R : Resolved) : Nat := match R.defs.back? with
  | some d => d.paramBase + d.arity
  | none => 0

/-- That no expanding edge lies in a component. -/
def noGrowth {σ : Type} (R : Resolved) (comp : Array Nat) : List (Nat × Nat × Nat) → M σ Unit
  | [] => return ()
  | (a, b, v) :: es => do
    tick
    if comp[a]! == comp[b]! then
      let d := R.defs[R.owner[v]!]!
      errAt .growingRecursion s!"{msgText d.name} passes a parameter inside a bigger type along a cycle of references: instances could grow without bound" d
    else noGrowth R comp es

/--
Core §9.10: for each application `B t₁ … tₙ` in the body of `A`, an edge
from each parameter of `A` in `tᵢ` to the i-th parameter of `B`, expanding
when `tᵢ` is more than the parameter. An expanding edge on a cycle is
`growing-recursion`. A parameter is looked at once for each argument it
stands in, at most 128, as types nest.
-/
def checkGrowth {σ : Type} (R : Resolved) (first : Array Nat) : M σ Unit := do
  let total := R.params
  if total == 0 then return
  else
    tick total
    let { adj, growing } ← growthEdges R first R.defs.toList { adj := Array.replicate total #[] }
    let comp ← scc adj
    noGrowth R comp growing.toList

/-- The definitions that the members `ms` spread. -/
def spreadsOf : List Member → List Nat
  | [] => []
  | .spread e _ :: ms => e :: spreadsOf ms
  | _ :: ms => spreadsOf ms

/-- The members of a record or variant, as written. -/
def Node.members : Node → List Member
  | .record _ ms | .variant _ ms => ms.toList
  | _ => []

/-- The definitions that the `m` nodes from `v` on spread. -/
def spreadEdges {σ : Type} (R : Resolved) : Nat → Nat → Array Nat → M σ (Array Nat)
  | 0, _, out => return out
  | m + 1, v, out => do
    tick (1 + R.nodes[v]!.width)
    spreadEdges R m (v + 1) (out ++ spreadsOf R.nodes[v]!.members)

/-- The names that the node `v` stands for: its own, then, through a parameter, those of the argument given for it. -/
def nameEdges {σ : Type} (R : Resolved) (heads : Array Follow) : Nat → Nat → Array Nat → M σ (Array Nat)
  | 0, _, out => return out
  | m + 1, v, out => do
    tick
    match R.nodes[v]! with
    | .named e args => match heads[R.defs[e]!.root]!.param with
      | some i => nameEdges R heads m args[i]! (out.push e)
      | none => return out.push e
    | _ => return out

/-- For each definition, those it needs built first. -/
def needsOf {σ : Type} (R : Resolved) (heads : Array Follow) : List TDef → Array (Array Nat) → M σ (Array (Array Nat))
  | [], adj => return adj
  | d :: ds, adj => do
    tick
    let out ← spreadEdges R d.count d.base #[]
    let out ← nameEdges R heads d.count d.root out
    needsOf R heads ds (adj.push out)

/-- The place of each definition in the order: its component, which is of it alone. `at_` has 1 + the definition at each place. -/
def placed {σ : Type} (R : Resolved) (adj : Array (Array Nat)) (comp members : Array Nat) : List TDef → Nat → Array Nat → M σ (Array Nat)
  | [], _, order => return order
  | d :: ds, k, order => do
    tick (1 + adj[k]!.size)
    if members[comp[k]!]! > 1 || adj[k]!.contains k then
      errAt .spreadCycle s!"type {msgText d.name} spreads itself (directly or through another type)" d
    else placed R adj comp members ds (k + 1) (order.set! comp[k]! k)

/-- How many of `n` vertices each component has. -/
def sizesOf {σ : Type} (n : Nat) (comp : Array Nat) : M σ (Array Nat) := do
  tick comp.size
  return comp.foldl (fun out c => out.modify c (· + 1)) (Array.replicate n 0)

/--
The definitions in an order in which each comes after those it spreads and
the names it stands for. A definition that needs itself to be built through
spreads, at any depth and through any names, is `spread-cycle`.
-/
def spreadOrder {σ : Type} (R : Resolved) (heads : Array Follow) : M σ (Array Nat) := do
  let n := R.defs.size
  let adj ← needsOf R heads R.defs.toList (Array.mkEmpty n)
  let comp ← scc adj
  let members ← sizesOf n comp
  -- Every component is one definition, so its number is its place in the order; `n`, which is none, until it is known.
  placed R adj comp members R.defs.toList 0 (Array.replicate n n)

/-! ## Sizes (step 5) -/

/-- The members of a node after its spreads; `count` has them for the nodes done before. -/
def membersOf (R : Resolved) (heads : Array Follow) (count : Array Nat) (ms : List Member) : Nat :=
  ms.foldl (fun n m => match m with
    | .spread e _ => sat (n + count[heads[R.defs[e]!.root]!.node]!)
    | _ => n + 1) 0

/-- That the spreads among `ms` name records, or variants. -/
def spreadKinds {σ : Type} (R : Resolved) (heads : Array Follow) (d : TDef) (record : Bool) : List Member → M σ Unit
  | [] => return ()
  | .spread e off :: ms => do
    tick
    let ok := match R.nodes[heads[R.defs[e]!.root]!.node]! with
      | .record _ _ => record
      | .variant _ _ => !record
      | _ => false
    if !ok then
      throw { code := .invalidSpread, unit := d.unit, off, defn := some d.index,
              reason := s!"{msgText R.defs[e]!.name} is not a {if record then "record" else "variant"}, so it can't be spread here" }
    else spreadKinds R heads d record ms
  | _ :: ms => do
    tick
    spreadKinds R heads d record ms

/-- The sizes of the `m` nodes of `d` from `v` on: the members of each after its spreads, and `size` with all of them. -/
def nodeSizes {σ : Type} (R : Resolved) (heads : Array Follow) (d : TDef) : Nat → Nat → Array Nat → Nat → M σ (Array Nat × Nat)
  | 0, _, count, size => return (count, size)
  | m + 1, v, count, size => do
    tick
    match R.nodes[v]! with
    | .record _ ms => do
      spreadKinds R heads d true ms.toList
      let n := membersOf R heads count ms.toList
      nodeSizes R heads d m (v + 1) (count.set! v n) (sat (size + n))
    | .variant _ ms => do
      spreadKinds R heads d false ms.toList
      let n := membersOf R heads count ms.toList
      nodeSizes R heads d m (v + 1) (count.set! v n) (sat (size + n))
    | _ => nodeSizes R heads d m (v + 1) count size

/-- The sizes of the definitions `order`, those they spread done. -/
def sizesFrom {σ : Type} (R : Resolved) (heads : Array Follow) : List Nat → Array Nat → Array Nat → M σ (Array Nat)
  | [], _, out => return out
  | k :: ks, count, out => do
    tick
    let d := R.defs[k]!
    let (count, size) ← nodeSizes R heads d d.count d.base count d.count
    sizesFrom R heads ks count (out.set! k size)

/-- The definitions `ds` with these sizes. -/
def sized {σ : Type} (sizes : Array Nat) : List TDef → Array TDef → M σ (Array TDef)
  | [], out => return out
  | d :: ds, out => do
    tick
    sized sizes ds (out.push { d with size := sizes[out.size]! })

/--
The entries of each definition: its nodes, and for each record and variant
in it the members it has after its spreads. By arithmetic, before anything
is copied; the names of a spread must stand for a record (in a record) or a
variant (in a variant), `invalid-spread` otherwise.
-/
def sizes {σ : Type} (R : Resolved) (heads : Array Follow) (order : Array Nat) : M σ (Array TDef) := do
  let sizes ← sizesFrom R heads order.toList (Array.replicate R.nodes.size 0) (Array.replicate R.defs.size 0)
  sized sizes R.defs.toList (Array.mkEmpty R.defs.size)

/-- Every definition costs its size once, used or not, before anything is copied. -/
def chargeAll {σ : Type} : List TDef → M σ Unit
  | [] => return ()
  | d :: ds => do
    tick
    charge d.size d.unit d.off
    chargeAll ds

/-! ## Instances (step 6) -/

/-- The instance of `d` with these arguments, at least one: the one there is, or a new one, whose entries are charged first. -/
def instOf (defs : Array TDef) (d : Nat) (args : Array Nat) (unit off : Nat) : TM Nat := do
  match (← get).data.instMap.get? (d, args) with
  | some i => return i
  | none =>
    charge defs[d]!.size unit off
    modifyGet fun s =>
      let i := s.data.insts.size
      (i, { s with data := { s.data with insts := s.data.insts.push { d, args }, instMap := s.data.instMap.insert (d, args) i } })

/-- The number of a term; `pos` is where it is written, if it is new. -/
def termOf (key : TermKey) (pos : Pos) (secrets : Nat) : TM Nat := do
  match (← get).data.termMap.get? key with
  | some t => return t
  | none => modifyGet fun s =>
    let t := s.data.terms.size
    (t, { s with data := { s.data with terms := s.data.terms.push { pos, secrets }, termMap := s.data.termMap.insert key t } })

/-- What the instances need of the nodes, worked out once per node. -/
structure Facts where
  /-- Whether the node stands inside an argument of a definition, not below a record or variant there. -/
  inArg : Array Bool
  /-- For a record or variant in an argument: the parameters written in it, each once. -/
  occurs : Array (Array Nat)
  /-- The `Secret`s from the node, and where they lead. -/
  secrets : Array Follow

/-- The parts of a node that stand in an argument, if the node does or not. -/
def Node.argParts (inArg : Bool) : Node → List Nat
  | .named _ args => args.toList
  | .wrap _ a => if inArg then [a] else []
  | .result e a => if inArg then [e, a] else []
  | _ => []

/-- `Facts.inArg`, for the nodes before `v`, from the last on: those after them say whether they stand in an argument. -/
def inArgs {σ : Type} (R : Resolved) : Nat → Array Bool → M σ (Array Bool)
  | 0, out => return out
  | v + 1, out => do
    let ps := R.nodes[v]!.argParts out[v]!
    tick (1 + ps.length)
    inArgs R v (ps.foldl (fun out a => out.set! a true) out)

/-- The parameters written in the `m` nodes from `v` on, each once. -/
def paramsIn {σ : Type} (R : Resolved) : Nat → Nat → Std.HashSet Nat → Array Nat → M σ (Array Nat)
  | 0, _, _, out => return out
  | m + 1, v, seen, out => do
    tick
    match R.nodes[v]! with
    | .param i => if seen.contains i then paramsIn R m (v + 1) seen out else paramsIn R m (v + 1) (seen.insert i) (out.push i)
    | _ => paramsIn R m (v + 1) seen out

/-- `Facts.occurs`, for the `m` nodes from `v` on. -/
def occursFrom {σ : Type} (R : Resolved) (first : Array Nat) (inArg : Array Bool) : Nat → Nat → Array (Array Nat) → M σ (Array (Array Nat))
  | 0, _, out => return out
  | m + 1, v, out => do
    tick
    if inArg[v]! && (match R.nodes[v]! with | .record _ _ | .variant _ _ => true | _ => false) && R.defs[R.owner[v]!]!.arity != 0 then
      let ps ← paramsIn R (v - first[v]!) first[v]! {} #[]
      occursFrom R first inArg m (v + 1) (out.push ps)
    else occursFrom R first inArg m (v + 1) (out.push #[])

def facts {σ : Type} (R : Resolved) (first : Array Nat) (secrets : Array Follow) : M σ Facts := do
  let n := R.nodes.size
  let inArg ← inArgs R n (Array.replicate n false)
  let occurs ← occursFrom R first inArg n 0 (Array.mkEmpty n)
  return { inArg, occurs, secrets }

/-- More `Secret`s than this directly around one another is `type-too-deep` (core §14). -/
def maxSecrets : Nat := 128

/-- What an instance is made with: its number, its definition and its arguments; and per definition without parameters 1 + its instance. -/
structure Making where
  R : Resolved
  defs : Array TDef
  F : Facts
  closed : Array Nat
  i : Nat
  d : TDef
  args : Array Nat

/-- The term of the node `a` of the definition, among those of its nodes so far. -/
def Making.part (K : Making) (terms : Array Nat) (a : Nat) : Nat := terms[a - K.d.base]!

/-- The `Secret`s directly around the node `v`, through names and arguments (core §14): at most `maxSecrets`. -/
def Making.secrets (K : Making) (v : Nat) : TM Nat := do
  let f := K.F.secrets[v]!
  let s ← get
  let more := match f.param with
    | some p => s.data.terms[K.args[p]!]!.secrets
    | none => 0
  if f.secrets + more > maxSecrets then
    errAt .typeTooDeep s!"more than {maxSecrets} Secrets directly around one another" K.d
  else return f.secrets + more

/-- The term of the node `v`, if it stands in an argument; `key` is made only then. -/
def Making.term (K : Making) (v secrets : Nat) (key : Unit → TermKey) : TM Nat :=
  if K.F.inArg[v]! then termOf (key ()) ⟨v, K.i⟩ secrets else return 0

/-- The term of the node `v`, if it stands in an argument, and 1 + the instance it stands for, if it is a name; both 0 otherwise. -/
def Making.node (K : Making) (terms : Array Nat) (v : Nat) : TM (Nat × Nat) := do
  let secrets ← K.secrets v
  match K.R.nodes[v]! with
  | .named e args => do
    let k ← if args.isEmpty then pure (K.closed[e]! - 1) else do
      tick args.size
      instOf K.defs e (args.map (K.part terms)) K.d.unit K.d.off
    let t ← K.term v secrets fun _ => .inst k
    return (t, k + 1)
  | .param p => return (K.args[p]!, 0)
  | .prim p => return (← K.term v secrets fun _ => .prim p, 0)
  | .wrap w a => return (← K.term v secrets fun _ => .wrap w (K.part terms a), 0)
  | .result e a => return (← K.term v secrets fun _ => .result (K.part terms e) (K.part terms a), 0)
  | .record _ _ | .variant _ _ => do
    tick K.F.occurs[v]!.size
    return (← K.term v secrets fun _ => .inline v (K.F.occurs[v]!.map fun p => K.args[p]!), 0)

/-- The terms and names of the `m` nodes from `v` on. -/
def Making.nodes (K : Making) : Nat → Nat → Array Nat → Array Nat → TM (Array Nat)
  | 0, _, _, refs => return refs
  | m + 1, v, terms, refs => do
    tick
    let (term, ref) ← K.node terms v
    K.nodes m (v + 1) (terms.push term) (refs.push ref)

/--
An instance's names: for each node of its definition, in order, the instance
a name stands for there, and the terms of the nodes that stand in arguments.
Every instance it applies is made here, if it is new, its entries charged
before. The work is in proportion to the definition's nodes, which are part
of the instance's own entries.
-/
def expand (R : Resolved) (defs : Array TDef) (F : Facts) (closed : Array Nat) (i : Nat) : TM Unit := do
  let inst := (← get).data.insts[i]!
  let d := defs[inst.d]!
  let K : Making := { R, defs, F, closed, i, d, args := inst.args }
  let refs ← K.nodes d.count d.base (Array.mkEmpty d.count) (Array.mkEmpty d.count)
  modify fun s => { s with data := { s.data with insts := s.data.insts.modify i fun x => { x with refs } } }

/-- An instance for each definition without parameters: 1 + its number, 0 for a generic one. -/
def closedInsts : List TDef → Nat → Array Nat → TM (Array Nat)
  | [], _, closed => return closed
  | d :: ds, k, closed => do
    tick
    if d.arity == 0 then
      let i ← modifyGet fun s => (s.data.insts.size, { s with data := { s.data with insts := s.data.insts.push { d := k } } })
      closedInsts ds (k + 1) (closed.push (i + 1))
    else closedInsts ds (k + 1) (closed.push 0)

/-- The instances from the `i`-th on are made. -/
def expandFrom (R : Resolved) (defs : Array TDef) (F : Facts) (closed : Array Nat) : Nat → Nat → TM Unit
  | 0, _ => throw { code := .outOfFuel, reason := "instances" }
  | m + 1, i => do
    tick
    if i ≥ (← get).data.insts.size then return ()
    else
      expand R defs F closed i
      expandFrom R defs F closed m (i + 1)

/--
All the instances of the schema: those of the definitions without
parameters, and those reached from them (core §14, "Instances"). Every
round makes one instance's names, and every instance was charged at least
one entry, so the budget ends it.
-/
def instances (R : Resolved) (defs : Array TDef) (F : Facts) : TM (Array Nat) := do
  let closed ← closedInsts defs.toList 0 (Array.mkEmpty defs.size)
  expandFrom R defs F closed (defs.size + loadBudget + 1) 0
  return closed

/-- The place a name or a parameter stands for, one step on: a name's is the type of its instance's definition. -/
def nextPos (R : Resolved) (defs : Array TDef) (s : TSt) (p : Pos) : Option (Pos × Option Nat) :=
  match R.nodes[p.node]! with
  | .param q => some (s.terms[s.insts[p.inst]!.args[q]!]!.pos, none)
  | .named _ _ =>
    let inst := s.insts[p.inst]!
    let k := inst.refs[p.node - defs[inst.d]!.base]! - 1
    some (⟨defs[s.insts[k]!.d]!.root, k⟩, some k)
  | _ => none

/-- Follows the chain of names from `cur`: the instances it goes through, and the place where it ends, that of an instance done before if it reaches one. -/
def chain {σ : Type} (R : Resolved) (defs : Array TDef) (s : TSt) (heads : Array (Option Pos)) : Nat → Array Nat → Pos → M σ (Array Nat × Pos)
  | 0, _, _ => throw { code := .outOfFuel, reason := "a chain of names" }
  | m + 1, path, cur => do
    tick
    match nextPos R defs s cur with
    | none => return (path, cur)
    | some (next, none) => chain R defs s heads m path next
    | some (next, some k) => match heads[k]! with
      | some p => return (path, p)
      | none => chain R defs s heads m (path.push k) next

/-- The ends of the chains of the instances from the `i`-th on, `m` of them. -/
def headsFrom {σ : Type} (R : Resolved) (defs : Array TDef) (s : TSt) : Nat → Nat → Array (Option Pos) → M σ (Array (Option Pos))
  | 0, _, heads => return heads
  | m + 1, i, heads => do
    tick
    if heads[i]!.isSome then headsFrom R defs s m (i + 1) heads
    else
      -- At most a hop to each instance, and one step to an argument after each.
      let (path, head) ← chain R defs s heads (2 * s.insts.size + 2) #[i] ⟨defs[s.insts[i]!.d]!.root, i⟩
      tick path.size
      headsFrom R defs s m (i + 1) (path.foldl (fun heads k => heads.set! k (some head)) heads)

/-- Where the chain of names of every instance ends, each hop taken once (core §15: decoding goes through none). -/
def instHeads (R : Resolved) (defs : Array TDef) : TM Unit := do
  let s := (← get).data
  let n := s.insts.size
  let heads ← headsFrom R defs s n 0 (Array.replicate n none)
  tick n
  modify fun s => { s with data := { s.data with insts := s.data.insts.mapIdx fun i x => { x with head := (heads[i]!).getD default } } }

/-! ## Members (step 7) -/

/-- What the members are copied with. -/
structure Copying where
  R : Resolved
  defs : Array TDef
  heads : Array Follow
  insts : Array Inst
  closed : Array Nat

/-- Where the names of the definition `e`, which has no parameters, end. -/
def Copying.head (K : Copying) (e : Nat) : Pos := K.insts[K.closed[e]! - 1]!.head

/-- The fields that a member of a record of `d` stands for, and where it is written: itself, or those of the record it spreads. -/
def Copying.fields (K : Copying) (d : TDef) (shapes : Array Shape) : Member → Array CField × Nat
  | .field sym key optional ty deprecated => (#[{ sym, key, optional, ty, env := none, deprecated }], d.off)
  | .spread e off => match shapes[(K.head e).node]! with
    | .record _ fs _ _ => (fs.map fun f => { f with env := some (f.env.getD (K.head e).inst) }, off)
    | _ => (#[], off)
  | .case _ _ _ _ => (#[], d.off)

/-- The cases that a member of a variant of `d` stands for, and where it is written. -/
def Copying.cases (K : Copying) (d : TDef) (shapes : Array Shape) : Member → Array CCase × Nat
  | .case sym tag args deprecated =>
    let recordCase := args.size == 1 &&
      (let h := K.heads[args[0]!]!
       h.param.isNone && (K.R.nodes[h.node]! matches .record _ _))
    (#[{ sym, tag, args, env := none, recordCase, deprecated }], d.off)
  | .spread e off => match shapes[(K.head e).node]! with
    | .variant _ cs _ => (cs.map fun c => { c with env := some (c.env.getD (K.head e).inst) }, off)
    | _ => (#[], off)
  | .field _ _ _ _ _ => (#[], d.off)

/-- A spread of a type with a rule, also through an alias, drops the rule: a warning (core §14, "Spreads"). -/
def Copying.dropped {σ : Type} (K : Copying) (d : TDef) : Member → M σ Unit
  | .spread e off =>
    let t := K.defs[K.insts[(K.head e).inst]!.d]!
    if t.hasRule && t.root == (K.head e).node then
      warn { code := .spreadDropsRule, unit := d.unit, off,
             message := s!"{msgText K.defs[e]!.name} has a rule, which a spread doesn't copy: values the rule rejects are accepted here" }
    else return ()
  | _ => return ()

/-- What a record holds so far: its fields, their places by key, and how many aren't optional. -/
structure Fields where
  fields : Array CField := #[]
  index : Std.HashMap Nat Nat := {}
  required : Nat := 0

def addFields {σ : Type} (d : TDef) (off : Nat) : List CField → Fields → M σ Fields
  | [], st => return st
  | f :: fs, { fields, index, required } => do
    tick
    if index.contains f.sym then
      throw { code := .duplicateField, unit := d.unit, off, defn := some d.index, reason := s!"field {msgText f.key} appears twice" }
    else
      let index := index.insert f.sym fields.size
      addFields d off fs { index, required := if f.optional then required else required + 1, fields := fields.push f }

def Copying.record {σ : Type} (K : Copying) (d : TDef) (shapes : Array Shape) : List Member → Fields → M σ Fields
  | [], st => return st
  | m :: ms, st => do
    tick
    let (new, off) := K.fields d shapes m
    let st ← addFields d off new.toList st
    K.dropped d m
    K.record d shapes ms st

/-- What a variant holds so far: its cases, and their places by tag. -/
structure Cases where
  cases : Array CCase := #[]
  index : Std.HashMap Nat Nat := {}

def addCases {σ : Type} (d : TDef) (off : Nat) : List CCase → Cases → M σ Cases
  | [], st => return st
  | c :: cs, { cases, index } => do
    tick
    if index.contains c.sym then
      throw { code := .duplicateTag, unit := d.unit, off, defn := some d.index, reason := s!"tag {msgText c.tag} appears twice" }
    else
      let index := index.insert c.sym cases.size
      addCases d off cs { index, cases := cases.push c }

def Copying.variant {σ : Type} (K : Copying) (d : TDef) (shapes : Array Shape) : List Member → Cases → M σ Cases
  | [], st => return st
  | m :: ms, st => do
    tick
    let (new, off) := K.cases d shapes m
    let st ← addCases d off new.toList st
    K.dropped d m
    K.variant d shapes ms st

/-- What the `m` nodes of `d` from `v` on hold. -/
def Copying.nodes {σ : Type} (K : Copying) (d : TDef) : Nat → Nat → Array Shape → M σ (Array Shape)
  | 0, _, shapes => return shapes
  | m + 1, v, shapes => do
    tick
    match K.R.nodes[v]! with
    | .record cl ms => do
      let st ← K.record d shapes ms.toList {}
      K.nodes d m (v + 1) (shapes.set! v (.record cl st.fields st.index st.required))
    | .variant cl ms => do
      let st ← K.variant d shapes ms.toList {}
      K.nodes d m (v + 1) (shapes.set! v (.variant cl st.cases st.index))
    | _ => K.nodes d m (v + 1) shapes

/-- What the nodes of the definitions `ks` hold, those they spread done. -/
def Copying.defsOf {σ : Type} (K : Copying) : List Nat → Array Shape → M σ (Array Shape)
  | [], shapes => return shapes
  | k :: ks, shapes => do
    tick
    let shapes ← K.nodes K.defs[k]! K.defs[k]!.count K.defs[k]!.base shapes
    K.defsOf ks shapes

/--
The members of every record and variant after its spreads, one entry each,
charged before (`sizes`); a key or tag twice, one copied in included, is
`duplicate-field` or `duplicate-tag`. A copied entry keeps the node of its
type and the instance it was written in.
-/
def members (R : Resolved) (defs : Array TDef) (heads : Array Follow) (closed order : Array Nat) : TM (Array Shape) := do
  let insts := (← get).data.insts
  Copying.defsOf { R, defs, heads, insts, closed } order.toList (Array.replicate R.nodes.size .none)

/-! ## Types without a value (core §14) -/

/-- The first place of each instance: a place is the number `base[inst] + (node - the definition's first)`. -/
def basesOf {σ : Type} (defs : Array TDef) : List Inst → Nat → Array Nat → M σ (Array Nat × Nat)
  | [], total, base => return (base, total)
  | i :: is, total, base => do
    tick
    basesOf defs is (total + defs[i.d]!.count) (base.push total)

/--
The places of a schema and what each waits for a value of. After the places
of the instances, each case with arguments that is written in a variant is
one, which needs a value of every argument; the copies of a case share it,
as they share its arguments (core §14, "Members").
-/
structure Waits where
  /-- The places that wait for a value of each. -/
  users : Array (Array Nat)
  /-- The places each leads to. -/
  next : Array (Array Nat)
  /-- How many more values each waits for. -/
  need : Array Nat
  ready : List Nat := []
  /-- The places of the cases, by the node of their first argument and the instance they are written in. -/
  cases : Std.HashMap (Nat × Nat) Nat := {}

/-- `p` waits for a value of `t`, too. -/
def Waits.waitFor (W : Waits) (p t : Nat) : Waits :=
  let { users, next, need, ready, cases } := W
  { users := users.modify t (·.push p), next := next.modify p (·.push t), need := need.modify p (· + 1), ready, cases }

/-- `p` leads to `t`, but needs no value of it. -/
def Waits.leadTo (W : Waits) (p t : Nat) : Waits :=
  let { users, next, need, ready, cases } := W
  { users, next := next.modify p (·.push t), need, ready, cases }

/-- `p` has a value. -/
def Waits.isReady (W : Waits) (p : Nat) : Waits := { W with ready := p :: W.ready }

/-- The number of a place. -/
def Types.placeOf (T : Types) (base : Array Nat) (p : Pos) : Nat := base[p.inst]! + (p.node - T.defs[T.insts[p.inst]!.d]!.base)

def waitArgs {σ : Type} (T : Types) (base : Array Nat) (i q : Nat) : List Nat → Waits → M σ Waits
  | [], W => return W
  | a :: as, W => do
    tick
    waitArgs T base i q as (W.waitFor q (T.placeOf base ⟨a, i⟩))

/-- A place for each case with arguments among `cs` that is written in the instance `i`. -/
def ownCases {σ : Type} (T : Types) (base : Array Nat) (i : Nat) : List CCase → Waits → M σ Waits
  | [], W => return W
  | c :: cs, W => do
    tick
    if c.env.isSome || c.args.isEmpty then ownCases T base i cs W
    else
      let { users, next, need, ready, cases } := W
      let q := users.size
      let cases := cases.insert (c.args[0]!, i) q
      let W ← waitArgs T base i q c.args.toList
        { users := users.push #[], next := next.push #[], need := need.push 0, ready, cases }
      ownCases T base i cs W

/-- The places of the cases written in the `m` nodes from `v` on of the instance `i`. -/
def casesAt {σ : Type} (T : Types) (base : Array Nat) (i : Nat) : Nat → Nat → Waits → M σ Waits
  | 0, _, W => return W
  | m + 1, v, W => do
    tick
    match T.shapes[v]! with
    | .variant _ cs _ => do
      let W ← ownCases T base i cs.toList W
      casesAt T base i m (v + 1) W
    | _ => casesAt T base i m (v + 1) W

def allCases {σ : Type} (T : Types) (base : Array Nat) : List Inst → Nat → Waits → M σ Waits
  | [], _, W => return W
  | inst :: is, i, W => do
    tick
    let d := T.defs[inst.d]!
    let W ← casesAt T base i d.count d.base W
    allCases T base is (i + 1) W

/-- A record waits for a value of each field that isn't optional. -/
def fieldWaits {σ : Type} (T : Types) (base : Array Nat) (i p : Nat) : List CField → Waits → M σ Waits
  | [], W => return W
  | f :: fs, W => do
    tick
    let t := T.placeOf base ⟨f.ty, f.env.getD i⟩
    fieldWaits T base i p fs (if f.optional then W.leadTo p t else W.waitFor p t)

/-- A variant has a value when one of its cases does. -/
def caseWaits {σ : Type} (i p : Nat) (closed : Bool) : List CCase → Waits → M σ Waits
  | [], W => return W
  | c :: cs, W => do
    tick
    if c.args.isEmpty then caseWaits i p closed cs (W.isReady p)
    else
      let q := W.cases.getD (c.args[0]!, c.env.getD i) 0
      let { users, next, need, ready, cases } := W
      caseWaits i p closed cs { users := users.modify q (·.push p), next := next.modify p (·.push q), need, ready, cases }

/-- What the place `p` waits for: the node `v` in the instance `i`. -/
def placeWaits {σ : Type} (T : Types) (base : Array Nat) (inst : Inst) (i p v : Nat) (W : Waits) : M σ Waits :=
  match T.nodes[v]! with
  | .prim _ => return W.isReady p
  | .param q => return W.waitFor p (T.placeOf base T.terms[inst.args[q]!]!.pos)
  | .named _ _ =>
    let k := inst.refs[v - T.defs[inst.d]!.base]! - 1
    return W.waitFor p (T.placeOf base ⟨T.defs[T.insts[k]!.d]!.root, k⟩)
  | .wrap .secret a => return W.waitFor p (T.placeOf base ⟨a, i⟩)
  | .wrap _ a => return (W.leadTo p (T.placeOf base ⟨a, i⟩)).isReady p
  | .result e a => do
    -- One of the two is enough.
    let W := W.waitFor p (T.placeOf base ⟨e, i⟩)
    let W := W.waitFor p (T.placeOf base ⟨a, i⟩)
    return { W with need := W.need.set! p 1 }
  | .record _ _ => match T.shapes[v]! with
    | .record _ fs _ required => do
      let W ← fieldWaits T base i p fs.toList W
      return if required == 0 then W.isReady p else W
    | _ => return W
  | .variant _ _ => match T.shapes[v]! with
    | .variant cl cs _ => do
      let W ← caseWaits i p cl cs.toList W
      let W := { W with need := W.need.set! p 1 }
      return if cl then W else W.isReady p
    | _ => return W

/-- The `m` places from the node `v` of the instance `i` on, the first of them `p`. -/
def instWaits {σ : Type} (T : Types) (base : Array Nat) (inst : Inst) (i : Nat) : Nat → Nat → Nat → Waits → M σ Waits
  | 0, _, _, W => return W
  | m + 1, p, v, W => do
    tick
    let W ← placeWaits T base inst i p v W
    instWaits T base inst i m (p + 1) (v + 1) W

def allWaits {σ : Type} (T : Types) (base : Array Nat) : List Inst → Nat → Waits → M σ Waits
  | [], _, W => return W
  | inst :: is, i, W => do
    tick
    let d := T.defs[inst.d]!
    let W ← instWaits T base inst i d.count base[i]! d.base W
    allWaits T base is (i + 1) W

/-- The places `qs` wait for one value less: those that wait for none now are ready. -/
def serve {σ : Type} : List Nat → Array Nat → List Nat → M σ (Array Nat × List Nat)
  | [], need, ready => return (need, ready)
  | q :: qs, need, ready => do
    tick
    match need[q]! with
    | 0 => serve qs need ready
    | n + 1 => serve qs (need.set! q n) (if n == 0 then q :: ready else ready)

/-- The least fixpoint: which places have a value. Each is taken once when it has one, and is ready at most twice. -/
def settle {σ : Type} (users : Array (Array Nat)) : Nat → List Nat → Array Nat → Array Bool → M σ (Array Bool)
  | _, [], _, has => return has
  | 0, _ :: _, _, _ => throw { code := .outOfFuel, reason := "types without a value" }
  | m + 1, p :: ready, need, has => do
    tick
    if has[p]! then settle users m ready need has
    else
      let (need, ready) ← serve users[p]!.toList need ready
      settle users m ready need (has.set! p true)

/-- The instances from the `i`-th on whose type has no value: their definitions and the places of their types. -/
def emptyInsts {σ : Type} (T : Types) (base : Array Nat) (has : Array Bool) : List Inst → Nat → Array (Nat × Nat) → M σ (Array (Nat × Nat))
  | [], _, out => return out
  | inst :: is, i, out => do
    tick
    let r := T.placeOf base ⟨T.defs[inst.d]!.root, i⟩
    emptyInsts T base has is (i + 1) (if has[r]! then out else out.push (inst.d, r))

/-- A warning for each definition among `es` whose place leads back to itself, once. -/
def tellEmpty {σ : Type} (T : Types) (next : Array (Array Nat)) (comp sizes : Array Nat) : List (Nat × Nat) → Std.HashSet Nat → M σ Unit
  | [], _ => return ()
  | (d, r) :: es, told => do
    tick (1 + next[r]!.size)
    if !told.contains d && (sizes[comp[r]!]! > 1 || next[r]!.contains r) then
      let D := T.defs[d]!
      warn { code := .uninhabitedType, unit := D.unit, off := D.off,
             message := s!"no value has the type {msgText D.name}: each would hold another one, without end" }
      tellEmpty T next comp sizes es (told.insert d)
    else tellEmpty T next comp sizes es told

/--
The definitions that no finite value has and that lead back to themselves,
looked at in the definitions without parameters and the instances, reported
once each (`uninhabited-type`). A least fixpoint over the nodes of all
instances: each node counts what it still needs a value of, and is taken
once when it has one.
-/
def uninhabited {σ : Type} (T : Types) : M σ Unit := do
  let (base, total) ← basesOf T.defs T.insts.toList 0 (Array.mkEmpty T.insts.size)
  tick total
  let W ← allCases T base T.insts.toList 0
    { users := Array.replicate total #[], next := Array.replicate total #[], need := Array.replicate total 0 }
  let { users, next, need, ready, .. } ← allWaits T base T.insts.toList 0 W
  let n := users.size
  tick (n + ready.length)
  let has ← settle users (n + ready.length) ready need (Array.replicate n false)
  -- Those without a value whose definition leads back to itself.
  let empty ← emptyInsts T base has T.insts.toList 0 #[]
  if empty.isEmpty then return ()
  else
    let comp ← scc next
    let sizes ← sizesOf n comp
    tellEmpty T next comp sizes empty.toList {}

/-! ## What decoding relies on -/

/-- Where the names from a place end: at most one step to an argument and one to the end of its chain. -/
def Types.whnf (T : Types) (p : Pos) : Pos :=
  let p := match T.nodes[p.node]! with
    | .param i => T.terms[T.insts[p.inst]!.args[i]!]!.pos
    | _ => p
  match T.nodes[p.node]! with
  | .named _ _ =>
    let i := T.insts[p.inst]!
    T.insts[i.refs[p.node - T.defs[i.d]!.base]! - 1]!.head
  | _ => p

/-- A place that is there: a node of the definition whose instance it is read in. -/
def Types.isAt (T : Types) (p : Pos) : Bool :=
  let d := T.defs[T.insts[p.inst]!.d]!
  p.inst < T.insts.size && d.base ≤ p.node && p.node < d.base + d.count

/-- The `Secret`s directly around the type at a place, as `follow` found them for its node (`F`) and `expand` for the argument they lead to. -/
def Types.secretsAt (T : Types) (F : Array Follow) (p : Pos) : Nat :=
  let f := F[p.node]!
  f.secrets + match f.param with
    | some q => T.terms[T.insts[p.inst]!.args[q]!]!.secrets
    | none => 0

/--
The place `p` leads to places that are there: a name to where its chain
ends (`whnf`), the whole type of its definition if that is a variant
written there; the fields of a record are found by their numbers; a record
case has one argument; and it has
at most `maxSecrets` `Secret`s directly around it, one more than the place
in it.
-/
def Types.placeOk (T : Types) (F : Array Follow) (p : Pos) : Bool :=
  let s := T.secretsAt F p
  s ≤ maxSecrets && (match T.nodes[p.node]! with
    | .param _ => let q := T.whnf p; T.isAt q && T.secretsAt F q ≤ s
    | .named e args => let q := T.whnf p; T.isAt q && T.secretsAt F q ≤ s &&
        (!args.isEmpty || !(T.nodes[T.defs[e]!.root]! matches .variant _ _) || q.node == T.defs[e]!.root && T.insts[q.inst]!.d == e)
    | .wrap .secret a => T.isAt ⟨a, p.inst⟩ && T.secretsAt F ⟨a, p.inst⟩ + 1 ≤ s
    | .wrap _ a => T.isAt ⟨a, p.inst⟩
    | .result e a => T.isAt ⟨e, p.inst⟩ && T.isAt ⟨a, p.inst⟩
    | _ => true) &&
  match T.shapes[p.node]! with
  | .record _ fs index _ => (fs.all fun f => T.isAt ⟨f.ty, f.env.getD p.inst⟩) && index.toList.all fun x => x.2 < fs.size
  | .variant _ cs _ => cs.all fun c => (!c.recordCase || c.args.size == 1) && c.args.all fun a => T.isAt ⟨a, c.env.getD p.inst⟩
  | .none => true

/-- Every place of every instance is as decoding relies on it, and every definition without parameters has one. -/
def Types.sound (T : Types) (F : Array Follow) : Bool :=
  ((List.range T.insts.size).all fun i =>
    let d := T.defs[T.insts[i]!.d]!
    (List.range d.count).all fun j => T.placeOk F ⟨d.base + j, i⟩) &&
  (List.range T.defs.size).all fun k => T.closed[k]! == 0 || T.isAt ⟨T.defs[k]!.root, T.closed[k]! - 1⟩

/-! ## All of them -/

/-- A warning for each attribute of a file that this version doesn't define. -/
def tellAttrs {σ : Type} (u : Nat) : List Attr → M σ Unit
  | [] => return ()
  | a :: as => do
    tick
    warn { code := .unknownAttribute, unit := u, off := a.off, message := s!"@{msgText a.name} is not an attribute of this version" }
    tellAttrs u as

def tellUnits {σ : Type} : List SUnit → Nat → M σ Unit
  | [], _ => return ()
  | unit :: us, u => do
    tick
    tellAttrs u unit.file.unknownAttrs.toList
    tellUnits us (u + 1)

/-- The types of a schema, without their warnings; and the `Secret`s from each node, for `Types.sound`. -/
def buildTypes (units : Array SUnit) (lenient : Bool := false) : TM (Types × Array Follow) := do
  let (defs, scopes) ← declare units
  let R ← resolve units defs scopes lenient
  let secrets ← follow R true
  let heads ← follow R false
  let first ← starts R
  checkGrowth R first
  let order ← spreadOrder R heads
  let defs ← sizes R heads order
  chargeAll defs.toList
  let F ← facts R first secrets
  let closed ← instances R defs F
  instHeads R defs
  let shapes ← members R defs heads closed order
  let s := (← get).data
  return ({ defs, nodes := R.nodes, owner := R.owner, shapes, insts := s.insts, terms := s.terms, closed, syms := R.syms }, secrets)

/--
**The compiled types of a schema** (core §14), and the entries they add to
its load cost, or the first error. `lenient` is for the runner of rules.md
Appendix A, which loads a file with `closed < >`. Every place leads to
places that are there, which decoding relies on: `buildTypes_runs`
(`Proofs/Building.lean`).
-/
def compileTypes (units : Array SUnit) (lenient : Bool := false) : TM Types := do
  let (T, _) ← buildTypes units lenient
  uninhabited T
  tellUnits units.toList 0
  return T

end Haus.Compiled
