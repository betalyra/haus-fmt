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

/-- The definitions of the files, in order, and each file's scope. -/
def declare {σ : Type} (units : Array SUnit) : M σ (Array TDef × Array (Std.HashMap String Named)) := do
  let mut defs : Array TDef := #[]
  -- Per file: its own types by name.
  let mut own : Array (Std.HashMap String Named) := #[]
  let mut paramBase := 0
  for h : u in [0:units.size] do
    let unit := units[u]
    let mut names : Std.HashMap String Named := {}
    for h : k in [0:unit.file.defs.size] do
      tick
      if unit.skip.contains k then continue
      if let .type d := unit.file.defs[k] then
        let bad {α : Type} (code : Code) (reason : String) : M σ α :=
          throw { code, reason, unit := u, off := d.off, defn := some k }
        if names.contains d.name then bad .duplicateType s!"type {msgText d.name} is defined twice"
        if preludeScope.contains d.name then bad .redefinePrelude s!"{msgText d.name} is a prelude type and can't be redefined"
        let mut ps : Std.HashSet String := {}
        for p in d.params do
          tick
          if ps.contains p then bad .invalidParameter s!"parameter {msgText p} appears twice"
          ps := ps.insert p
        names := names.insert d.name (.defn defs.size)
        defs := defs.push { unit := u, index := k, name := d.name, id := s!"{unit.id}#{d.name}", off := d.off,
                            arity := d.params.size, paramBase, deprecated := d.deprecated, hasRule := d.rule.isSome,
                            direct := d.direct }
        paramBase := paramBase + d.params.size
    own := own.push names
  let mut scopes : Array (Std.HashMap String Named) := #[]
  for h : u in [0:units.size] do
    let unit := units[u]
    let mut scope := own[u]!
    let mut imported : Std.HashSet String := {}
    for (i, t) in unit.file.imports.zip unit.imports do
      for (n, off) in i.names do
        tick
        let bad {α : Type} (code : Code) (reason : String) : M σ α := throw { code, reason, unit := u, off }
        if imported.contains n then bad .duplicateImport s!"{msgText n} is imported twice"
        if scope.contains n then bad .duplicateType s!"type {msgText n} is already imported"
        let x := match t with
          | .unit k => own[k]!.get? n
          | t => stdNamed t n
        match x with
        | some x => scope := scope.insert n x; imported := imported.insert n
        | none => bad .unknownImport s!"{msgText i.module} has no type {msgText n}"
    scopes := scopes.push scope
  return (defs, scopes)

/-- What `resolve` gives: the definitions with their ranges, the nodes, their definitions, and the numbers of keys and tags. -/
structure Resolved where
  defs : Array TDef
  nodes : Array Node := #[]
  owner : Array Nat := #[]
  syms : Std.HashMap String Nat := {}

/--
Every written type expression as a node: names defined, with as many
arguments as they take, parameters known, streams and spreads where they may
stand (core §14, "Implementations MUST reject").
-/
def resolve {σ : Type} (units : Array SUnit) (defs : Array TDef) (scopes : Array (Std.HashMap String Named))
    (lenient : Bool) : M σ Resolved := do
  let mut R : Resolved := { defs }
  for h : k in [0:defs.size] do
    let d := defs[k]
    let .type td := units[d.unit]!.file.defs[d.index]! | continue
    let td := if units[d.unit]!.stub.contains d.index then { td with body := #[.app "Any" td.off #[]] } else td
    let scope := scopes[d.unit]!
    let bad {α : Type} (code : Code) (reason : String) (off : Nat) : M σ α :=
      throw { code, reason, unit := d.unit, off, defn := some d.index }
    let base := R.nodes.size
    let mut params : Std.HashMap String Nat := {}
    for h : i in [0:td.params.size] do params := params.insert td.params[i] i
    let mut root := base + td.body.size - 1
    let mut stream := false
    -- A key's or a tag's number: it is read and hashed here, once.
    let mut syms := R.syms
    R := { R with syms := {} }
    for h : j in [0:td.body.size] do
      tick
      let node ← match td.body[j] with
        | .param p off => match params.get? p with
          | some i => pure (Node.param i)
          | none => bad .unknownParameter s!"unknown type parameter {msgText p}" off
        | .app n off args => do
          let args := args.map (base + ·)
          tick args.size
          let arity (k : Nat) : M σ Unit :=
            if args.size != k then bad .wrongArity s!"{msgText n} needs {k} argument{if k == 1 then "" else "s"}, got {args.size}" off
            else pure ()
          match scope.get? n <|> preludeScope.get? n with
          | none => bad .unknownType s!"unknown type {msgText n}" off
          | some (.prim p) => arity 0; pure (.prim p)
          | some (.wrap w) => arity 1; pure (.wrap w args[0]!)
          | some .result => arity 2; pure (.result args[0]! args[1]!)
          | some .stream =>
            arity 1
            if j + 1 != td.body.size then
              bad .misplacedStream "Stream can only be the whole type of a definition: type Events = Stream Event" off
            stream := true
            root := args[0]!
            -- Its own node stays, for its entry; nothing refers to it.
            pure (.wrap .array args[0]!)
          | some (.defn e) =>
            let e' := defs[e]!
            arity e'.arity
            if isStream units e' then
              bad .misplacedStream s!"{msgText n} is a Stream; a stream can only be the whole file, not part of a type" off
            if e'.deprecated then warn { code := .deprecated, unit := d.unit, off, message := s!"{msgText n} is deprecated" }
            pure (.named e args)
        | .record closed ms => do
          let mut out : Array Member := #[]
          for m in ms do
            tick
            match m with
            | .field key optional ty dep =>
              let sym := syms.getD key syms.size
              syms := syms.insertIfNew key sym
              out := out.push (.field sym key optional (base + ty) dep)
            | .spread n off => out := out.push (← spread scope d n off)
          pure (.record closed out)
        | .variant closed as off => do
          if closed && as.isEmpty then
            if lenient then
              modify fun s => { s with noted := s.noted <|> some { code := .closedEmptyVariant, reason := "a closed variant needs at least one tag", unit := d.unit, off } }
            else bad .closedEmptyVariant "a closed variant needs at least one tag" off
          let mut out : Array Member := #[]
          for a in as do
            tick
            match a with
            | .case tag args dep =>
              let sym := syms.getD tag syms.size
              syms := syms.insertIfNew tag sym
              out := out.push (.case sym tag (args.map (base + ·)) dep)
            | .spread n off => out := out.push (← spread scope d n off)
          pure (.variant closed out)
      R := { R with nodes := R.nodes.push node, owner := R.owner.push k }
    R := { R with syms, defs := R.defs.set! k { d with base, count := td.body.size, root, stream } }
  return R
where
  isStream (units : Array SUnit) (d : TDef) : Bool :=
    match units[d.unit]!.file.defs[d.index]! with
    | .type td => match td.body.back? with
      | some (.app "Stream" _ _) => true
      | _ => false
    | _ => false
  spread (scope : Std.HashMap String Named) (d : TDef) (n : String) (off : Nat) : M σ Member := do
    let unit := d.unit
    let bad {α : Type} (code : Code) (reason : String) : M σ α := throw { code, reason, unit, off, defn := some d.index }
    match scope.get? n <|> preludeScope.get? n with
    | none => bad .unknownType s!"unknown type {msgText n}"
    | some (.defn e) =>
      let e' := defs[e]!
      if e'.arity != 0 then bad .invalidSpread s!"{msgText n} has parameters; only a type without parameters can be spread"
      if isStream units e' then bad .invalidSpread s!"{msgText n} is a Stream and can't be spread"
      if e'.deprecated then warn { code := .deprecated, unit, off, message := s!"{msgText n} is deprecated" }
      return .spread e off
    | some _ => bad .invalidSpread s!"{msgText n} is a type of the prelude or a standard module, so it can't be spread"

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

/-- The first node of the expression that ends at each node: an expression is a contiguous range. -/
def starts {σ : Type} (R : Resolved) : M σ (Array Nat) := do
  let mut out : Array Nat := Array.mkEmpty R.nodes.size
  for h : v in [0:R.nodes.size] do
    tick
    let least (as : Array Nat) (s : Nat) : Nat := as.foldl (fun s a => min s (out[a]!)) s
    let s := match R.nodes[v] with
      | .param _ | .prim _ => v
      | .wrap _ a => out[a]!
      | .result e a => min (out[e]!) (out[a]!)
      | .named _ args => least args v
      | .record _ ms | .variant _ ms => ms.foldl (fun s m => match m with
        | .field _ _ _ t _ => min s (out[t]!)
        | .case _ _ as _ => least as s
        | .spread _ _ => s) v
    out := out.push s
  return out

/--
Core §9.10: for each application `B t₁ … tₙ` in the body of `A`, an edge
from each parameter of `A` in `tᵢ` to the i-th parameter of `B`, expanding
when `tᵢ` is more than the parameter. An expanding edge on a cycle is
`growing-recursion`. A parameter is looked at once for each argument it
stands in, at most 128, as types nest.
-/
def checkGrowth {σ : Type} (R : Resolved) (first : Array Nat) : M σ Unit := do
  let total := match R.defs.back? with
    | some d => d.paramBase + d.arity
    | none => 0
  if total == 0 then return
  let mut adj : Array (Array Nat) := Array.replicate total #[]
  let mut growing : Array (Nat × Nat × Nat) := #[]
  for d in R.defs do
    if d.arity == 0 then continue
    -- The parameters written in it, in order.
    let mut at_ : Array Nat := #[]
    -- How many stand before each node.
    let mut before : Array Nat := Array.mkEmpty (d.count + 1)
    for j in [0:d.count] do
      tick
      before := before.push at_.size
      if let .param _ := R.nodes[d.base + j]! then at_ := at_.push (d.base + j)
    before := before.push at_.size
    for j in [0:d.count] do
      if let .named e args := R.nodes[d.base + j]! then
        let e := R.defs[e]!
        for h : i in [0:args.size] do
          let a := args[i]
          let lo := before[first[a]! - d.base]!
          let hi := before[a - d.base + 1]!
          for p in [lo:hi] do
            tick
            let v := at_[p]!
            if let .param q := R.nodes[v]! then
              adj := adj.modify (d.paramBase + q) (·.push (e.paramBase + i))
              if v != a then growing := growing.push (d.paramBase + q, e.paramBase + i, d.base + j)
  let comp := scc adj
  tick (total + adj.foldl (· + ·.size) 0)
  for (a, b, v) in growing do
    if comp[a]! == comp[b]! then
      let d := R.defs[R.owner[v]!]!
      errAt .growingRecursion s!"{msgText d.name} passes a parameter inside a bigger type along a cycle of references: instances could grow without bound" d

/--
The definitions in an order in which each comes after those it spreads and
the names it stands for. A definition that needs itself to be built through
spreads, at any depth and through any names, is `spread-cycle`.
-/
def spreadOrder {σ : Type} (R : Resolved) (heads : Array Follow) : M σ (Array Nat) := do
  let n := R.defs.size
  let mut adj : Array (Array Nat) := Array.replicate n #[]
  for h : k in [0:R.defs.size] do
    let d := R.defs[k]
    let mut out : Array Nat := #[]
    for j in [d.base : d.base + d.count] do
      tick
      match R.nodes[j]! with
      | .record _ ms | .variant _ ms => for m in ms do
          tick
          if let .spread e _ := m then out := out.push e
      | _ => pure ()
    -- The names it stands for: its type's, then, through a parameter, those of the argument given for it.
    let mut v := d.root
    for _ in [0:d.count] do
      tick
      let .named e args := R.nodes[v]! | break
      out := out.push e
      match heads[R.defs[e]!.root]!.param with
      | some i => v := args[i]!
      | none => break
    adj := adj.set! k out
  let comp := scc adj
  tick (n + adj.foldl (· + ·.size) 0)
  let mut members : Array Nat := Array.replicate n 0
  for c in comp do members := members.modify c (· + 1)
  for h : k in [0:R.defs.size] do
    if members[comp[k]!]! > 1 || (adj[k]!).contains k then
      errAt .spreadCycle s!"type {msgText R.defs[k].name} spreads itself (directly or through another type)" R.defs[k]
  -- Every component is one definition, so its number is its place in the order.
  let mut order : Array Nat := Array.replicate n 0
  for h : k in [0:n] do order := order.set! comp[k]! k
  return order

/-! ## Sizes (step 5) -/

/--
The entries of each definition: its nodes, and for each record and variant
in it the members it has after its spreads. By arithmetic, before anything
is copied; the names of a spread must stand for a record (in a record) or a
variant (in a variant), `invalid-spread` otherwise.
-/
def sizes {σ : Type} (R : Resolved) (heads : Array Follow) (order : Array Nat) : M σ (Array TDef) := do
  let mut defs := R.defs
  -- Per record and variant node: its members after spreads.
  let mut count : Array Nat := Array.replicate R.nodes.size 0
  for k in order do
    let d := defs[k]!
    let mut size := d.count
    for j in [d.base : d.base + d.count] do
      tick
      let (ms, want) ← match R.nodes[j]! with
        | .record _ ms => pure (ms, true)
        | .variant _ ms => pure (ms, false)
        | _ => continue
      let mut n := 0
      for m in ms do
        tick
        match m with
        | .spread e off =>
          let t := heads[defs[e]!.root]!.node
          let ok := match R.nodes[t]! with
            | .record _ _ => want
            | .variant _ _ => !want
            | _ => false
          if !ok then
            throw { code := .invalidSpread, unit := d.unit, off, defn := some d.index,
                    reason := s!"{msgText defs[e]!.name} is not a {if want then "record" else "variant"}, so it can't be spread here" }
          n := sat (n + count[t]!)
        | _ => n := n + 1
      count := count.set! j n
      size := sat (size + n)
    defs := defs.set! k { d with size }
  return defs

/-! ## Instances (step 6) -/

/-- The instance of `d` with these arguments: the one there is, or a new one, whose entries are charged first. -/
def instOf (defs : Array TDef) (d : Nat) (args : Array Nat) (unit off : Nat) : TM Nat := do
  match (← get).data.instMap.get? (d, args) with
  | some i => return i
  | none =>
    if !args.isEmpty then charge defs[d]!.size unit off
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

def facts {σ : Type} (R : Resolved) (first : Array Nat) (secrets : Array Follow) : M σ Facts := do
  let n := R.nodes.size
  let mut inArg : Array Bool := Array.replicate n false
  for k in [0:n] do
    let v := n - 1 - k
    tick
    match R.nodes[v]! with
    | .named _ args => for a in args do inArg := inArg.set! a true
    | .wrap _ a => if inArg[v]! then inArg := inArg.set! a true
    | .result e a => if inArg[v]! then inArg := (inArg.set! e true).set! a true
    | _ => pure ()
  let mut occurs : Array (Array Nat) := Array.replicate n #[]
  for v in [0:n] do
    if !inArg[v]! then continue
    match R.nodes[v]! with
    | .record _ _ | .variant _ _ =>
      if R.defs[R.owner[v]!]!.arity == 0 then continue
      let mut ps : Std.HashSet Nat := {}
      let mut out : Array Nat := #[]
      for w in [first[v]! : v] do
        tick
        if let .param i := R.nodes[w]! then
          if !ps.contains i then ps := ps.insert i; out := out.push i
      occurs := occurs.set! v out
    | _ => pure ()
  return { inArg, occurs, secrets }

/-- More `Secret`s than this directly around one another is `type-too-deep` (core §14). -/
def maxSecrets : Nat := 128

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
  let mut terms : Array Nat := Array.mkEmpty d.count
  let mut refs : Array Nat := Array.mkEmpty d.count
  for j in [0:d.count] do
    tick
    let v := d.base + j
    let pos : Pos := ⟨v, i⟩
    let part (a : Nat) : Nat := terms[a - d.base]!
    -- `Secret`s directly around one another, through names and arguments (core §14).
    let f := F.secrets[v]!
    if f.secrets > 0 then
      let more ← match f.param with
        | some p => do pure (← get).data.terms[inst.args[p]!]!.secrets
        | none => pure 0
      if f.secrets + more > maxSecrets then
        errAt .typeTooDeep s!"more than {maxSecrets} Secrets directly around one another" d
    let secrets : TM Nat := do match f.param with
      | some p => return sat (f.secrets + (← get).data.terms[inst.args[p]!]!.secrets)
      | none => return f.secrets
    let (term, ref) ← match R.nodes[v]! with
      | .named e args =>
        let k ← if args.isEmpty then pure (closed[e]! - 1) else do
          tick args.size
          instOf defs e (args.map part) d.unit d.off
        let t ← if F.inArg[v]! then termOf (.inst k) pos (← secrets) else pure 0
        pure (t, k + 1)
      | .param p => pure (inst.args[p]!, 0)
      | node =>
        if !F.inArg[v]! then pure (0, 0)
        else do
          let key : TermKey := match node with
            | .prim p => .prim p
            | .wrap w a => .wrap w (part a)
            | .result e a => .result (part e) (part a)
            | _ => .inline v (F.occurs[v]!.map fun p => inst.args[p]!)
          pure (← termOf key pos (← secrets), 0)
    terms := terms.push term
    refs := refs.push ref
  modify fun s => { s with data := { s.data with insts := s.data.insts.modify i fun x => { x with refs } } }

/--
All the instances of the schema: those of the definitions without
parameters, and those reached from them (core §14, "Instances"). Every
round makes one instance's names, and every instance was charged at least
one entry, so the budget ends it.
-/
def instances (R : Resolved) (defs : Array TDef) (F : Facts) : TM (Array Nat) := do
  let mut closed : Array Nat := Array.replicate defs.size 0
  for h : k in [0:defs.size] do
    tick
    if defs[k].arity == 0 then
      let i ← instOf defs k #[] 0 0
      closed := closed.set! k (i + 1)
  for i in [0 : defs.size + loadBudget] do
    if i ≥ (← get).data.insts.size then break
    expand R defs F closed i
  return closed

/-- Where the chain of names of every instance ends, each hop taken once (core §15: decoding goes through none). -/
def instHeads (R : Resolved) (defs : Array TDef) : TM Unit := do
  let n := (← get).data.insts.size
  let mut done : Array Bool := Array.replicate n false
  for start in [0:n] do
    if done[start]! then continue
    let mut path : Array Nat := #[start]
    let mut cur : Pos := ⟨defs[(← get).data.insts[start]!.d]!.root, start⟩
    -- At most a hop to each instance, and one step to an argument after each.
    for _ in [0 : 2 * n + 2] do
      tick
      let s := (← get).data
      match R.nodes[cur.node]! with
      | .param p => cur := s.terms[s.insts[cur.inst]!.args[p]!]!.pos
      | .named _ _ =>
        let inst := s.insts[cur.inst]!
        let k := inst.refs[cur.node - defs[inst.d]!.base]! - 1
        if done[k]! then cur := s.insts[k]!.head; break
        path := path.push k
        cur := ⟨defs[s.insts[k]!.d]!.root, k⟩
      | _ => break
    let head := cur
    for k in path do
      tick
      done := done.set! k true
      modify fun s => { s with data := { s.data with insts := s.data.insts.modify k fun x => { x with head } } }

/-! ## Members (step 7) -/

/--
The members of every record and variant after its spreads, one entry each,
charged before (`sizes`); a key or tag twice, one copied in included, is
`duplicate-field` or `duplicate-tag`. A copied entry keeps the node of its
type and the instance it was written in.
-/
def members (R : Resolved) (defs : Array TDef) (heads : Array Follow) (closed order : Array Nat) : TM (Array Shape) := do
  let mut shapes : Array Shape := Array.replicate R.nodes.size .none
  let insts := (← get).data.insts
  for k in order do
    let d := defs[k]!
    for j in [d.base : d.base + d.count] do
      tick
      match R.nodes[j]! with
      | .record cl ms =>
        let mut fields : Array CField := #[]
        let mut index : Std.HashMap Nat Nat := {}
        let mut required := 0
        for m in ms do
          let (new, off) : Array CField × Nat := match m with
            | .field sym key optional ty deprecated => (#[{ sym, key, optional, ty, env := none, deprecated }], d.off)
            | .spread e off =>
              let h := insts[closed[e]! - 1]!.head
              match shapes[h.node]! with
              | .record _ fs _ _ => (fs.map fun f => { f with env := some (f.env.getD h.inst) }, off)
              | _ => (#[], off)
            | .case _ _ _ _ => (#[], d.off)
          for f in new do
            tick
            if index.contains f.sym then
              throw { code := .duplicateField, unit := d.unit, off, defn := some d.index, reason := s!"field {msgText f.key} appears twice" }
            index := index.insert f.sym fields.size
            if !f.optional then required := required + 1
            fields := fields.push f
          dropped defs insts closed d m
        shapes := shapes.set! j (.record cl fields index required)
      | .variant cl ms =>
        let mut cases : Array CCase := #[]
        let mut index : Std.HashMap Nat Nat := {}
        for m in ms do
          let (new, off) : Array CCase × Nat := match m with
            | .case sym tag args deprecated =>
              let recordCase := args.size == 1 &&
                (let h := heads[args[0]!]!
                 h.param.isNone && (R.nodes[h.node]! matches .record _ _))
              (#[{ sym, tag, args, env := none, recordCase, deprecated }], d.off)
            | .spread e off =>
              let h := insts[closed[e]! - 1]!.head
              match shapes[h.node]! with
              | .variant _ cs _ => (cs.map fun c => { c with env := some (c.env.getD h.inst) }, off)
              | _ => (#[], off)
            | .field _ _ _ _ _ => (#[], d.off)
          for c in new do
            tick
            if index.contains c.sym then
              throw { code := .duplicateTag, unit := d.unit, off, defn := some d.index, reason := s!"tag {msgText c.tag} appears twice" }
            index := index.insert c.sym cases.size
            cases := cases.push c
          dropped defs insts closed d m
        shapes := shapes.set! j (.variant cl cases index)
      | _ => pure ()
  return shapes
where
  /-- A spread of a type with a rule, also through an alias, drops the rule: a warning (core §14, "Spreads"). -/
  dropped (defs : Array TDef) (insts : Array Inst) (closed : Array Nat) (d : TDef) (m : Member) : TM Unit := do
    if let .spread e off := m then
      let h := insts[closed[e]! - 1]!.head
      let t := defs[insts[h.inst]!.d]!
      if t.hasRule && t.root == h.node then
        warn { code := .spreadDropsRule, unit := d.unit, off,
               message := s!"{msgText defs[e]!.name} has a rule, which a spread doesn't copy: values the rule rejects are accepted here" }

/-! ## Types without a value (core §14) -/

/--
The definitions that no finite value has and that lead back to themselves,
looked at in the definitions without parameters and the instances, reported
once each (`uninhabited-type`). A least fixpoint over the nodes of all
instances: each node counts what it still needs a value of, and is taken
once when it has one.
-/
def uninhabited (T : Types) : TM Unit := do
  -- A place is the number `base[inst] + (node - the definition's first)`.
  let mut base : Array Nat := Array.mkEmpty T.insts.size
  let mut total := 0
  for i in T.insts do
    tick
    base := base.push total
    total := total + T.defs[i.d]!.count
  let place (p : Pos) : Nat := base[p.inst]! + (p.node - T.defs[T.insts[p.inst]!.d]!.base)
  -- `users[p]`: the places that wait for a value of `p`; `need[p]`: how many more it waits for.
  let mut users : Array (Array Nat) := Array.replicate total #[]
  let mut next : Array (Array Nat) := Array.replicate total #[]
  let mut need : Array Nat := Array.replicate total 0
  let mut ready : Array Nat := #[]
  -- Cases with more than one argument, or a variant with several cases, need places of their own.
  let mut extra : Array (Nat × Nat) := #[]
  for h : i in [0:T.insts.size] do
    let inst := T.insts[i]
    let d := T.defs[inst.d]!
    for j in [0:d.count] do
      tick
      let v := d.base + j
      let p := base[i]! + j
      let inOwn (ty : Nat) (env : Option Nat) : Nat := place ⟨ty, env.getD i⟩
      match T.nodes[v]! with
      | .prim _ => ready := ready.push p
      | .param q =>
        let t := place T.terms[inst.args[q]!]!.pos
        need := need.set! p 1; users := users.modify t (·.push p); next := next.modify p (·.push t)
      | .named _ _ =>
        let k := inst.refs[j]! - 1
        let t := place ⟨T.defs[T.insts[k]!.d]!.root, k⟩
        need := need.set! p 1; users := users.modify t (·.push p); next := next.modify p (·.push t)
      | .wrap .secret a =>
        let t := p + a - v
        need := need.set! p 1; users := users.modify t (·.push p); next := next.modify p (·.push t)
      | .wrap _ a => ready := ready.push p; next := next.modify p (·.push (p + a - v))
      | .result e a =>
        need := need.set! p 1
        for x in [e, a] do users := users.modify (p + x - v) (·.push p); next := next.modify p (·.push (p + x - v))
      | .record _ _ =>
        let .record _ fs _ _ := T.shapes[v]! | continue
        let mut n := 0
        for f in fs do
          tick
          let t := inOwn f.ty f.env
          next := next.modify p (·.push t)
          if !f.optional then n := n + 1; users := users.modify t (·.push p)
        need := need.set! p n
        if n == 0 then ready := ready.push p
      | .variant _ _ =>
        let .variant cl cs _ := T.shapes[v]! | continue
        if !cl then ready := ready.push p
        need := need.set! p 1
        for c in cs do
          tick
          if c.args.isEmpty then if cl then ready := ready.push p
          -- A place for the case, which needs a value of each argument.
          let q := users.size
          users := users.push #[p]
          next := next.push #[]
          need := need.push c.args.size
          extra := extra.push (p, q)
          for a in c.args do
            tick
            let t := inOwn a c.env
            users := users.modify t (·.push q)
            next := next.modify p (·.push t)
  let n := users.size
  let mut has : Array Bool := Array.replicate n false
  for _ in [0 : 2 * n + users.foldl (· + ·.size) 0 + 1] do
    let some p := ready.back? | break
    ready := ready.pop
    tick
    if has[p]! then continue
    has := has.set! p true
    for q in users[p]! do
      tick
      if has[q]! then continue
      let m := need[q]! - 1
      need := need.set! q m
      if m == 0 then ready := ready.push q
  -- Those without a value whose definition leads back to itself.
  let mut empty : Array (Nat × Nat) := #[]
  for h : i in [0:T.insts.size] do
    let d := T.defs[T.insts[i].d]!
    let r := place ⟨d.root, i⟩
    if !has[r]! then empty := empty.push (T.insts[i].d, r)
  if empty.isEmpty then return
  let comp := scc next
  tick (n + next.foldl (· + ·.size) 0)
  let mut sizes : Array Nat := Array.replicate n 0
  for c in comp do sizes := sizes.modify c (· + 1)
  let mut told : Std.HashSet Nat := {}
  for (d, r) in empty do
    if told.contains d then continue
    if sizes[comp[r]!]! > 1 || next[r]!.contains r then
      told := told.insert d
      let d := T.defs[d]!
      warn { code := .uninhabitedType, unit := d.unit, off := d.off,
             message := s!"no value has the type {msgText d.name}: each would hold another one, without end" }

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

/--
**The compiled types of a schema** (core §14), and the entries they add to
its load cost, or the first error. `lenient` is for the runner of rules.md
Appendix A, which loads a file with `closed < >`. That every place leads to
places that are there, which the theorems about decoding ask for, is checked
here, in time linear in the entries; `outOfFuel` would say that one doesn't.
No schema is known that gives it; that none does isn't proven (`PLAN.md`, C5).
-/
def compileTypes (units : Array SUnit) (lenient : Bool := false) : TM Types := do
  let (defs, scopes) ← declare units
  let R ← resolve units defs scopes lenient
  let secrets ← follow R true
  let heads ← follow R false
  let first ← starts R
  checkGrowth R first
  let order ← spreadOrder R heads
  let defs ← sizes R heads order
  -- Every definition costs its size once, used or not, before anything is copied.
  for d in defs do charge d.size d.unit d.off
  let F ← facts R first secrets
  let closed ← instances R defs F
  instHeads R defs
  let shapes ← members R defs heads closed order
  let s := (← get).data
  let T : Types := { defs, nodes := R.nodes, owner := R.owner, shapes, insts := s.insts, terms := s.terms, closed, syms := R.syms }
  tick (T.insts.foldl (fun n i => n + T.defs[i.d]!.size) 0)
  if !T.sound secrets then throw { code := .outOfFuel, reason := "a place that leads nowhere" }
  uninhabited T
  for h : u in [0:units.size] do
    for a in units[u].file.unknownAttrs do
      warn { code := .unknownAttribute, unit := u, off := a.off, message := s!"@{msgText a.name} is not an attribute of this version" }
  return T

end Haus.Compiled
