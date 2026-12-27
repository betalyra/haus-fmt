import Haus.Compiled.Rules
import Haus.Schema.Decode

/-!
# Decoding with the compiled schema (core §15, rules.md §9)

`decode` reads a value with a place of the compiled schema and checks every
rule: the parts' first, then the type's own (rules.md §9.1). It gives what
`Haus.Schema.decode` gives (`Typed`), but goes through the graph: a name is
where its chain of names ends (one lookup, however long the chain), a field
or a tag is a lookup by its number, and a missing field is found by counting
(core §15, "The cost of decoding").

It is metered as core §9 item 8 asks: `spend` counts the steps of core §15
as they are taken, `meet` the values and characters of the input, and more
than 101 steps for each value and 65 for each character is `step-budget`.
The function that is counted is the function that runs.
`Compiled/Proofs/Checking.lean` proves that no schema that loads needs more.
-/

namespace Haus.Compiled
open Haus Haus.Schema

/-- An error of decoding: its place, and the definition whose rule rejected, for `rule-rejected`. -/
structure DErr where
  path : List Seg := []
  code : Code
  reason : String
  rule : Option Nat := none
  deriving Repr, Inhabited

/-! ## The meter -/

/-- The values and characters met so far, and the steps taken. -/
structure Met where
  values : Nat := 0
  chars : Nat := 0
  steps : Nat := 0
  deriving Repr, Inhabited

/-- What no schema that loads needs more than (core §9 item 8). -/
def Met.bound (m : Met) : Nat := 101 * m.values + 65 * m.chars

-- One step to meet a value, its `Secret`s and the operations of its rule; one to meet a character, and those of all rules that read it.
#guard 101 == 1 + maxSecrets + maxCaseOps && 65 == 1 + maxSteps

abbrev DM := EStateM DErr Met

def spend (n : Nat) : DM Unit := do
  let m ← get
  if m.steps + n > m.bound then throw { code := .stepBudget, reason := "more steps than any schema that loads can need" }
  else set { m with steps := m.steps + n }

/-- Counts values and characters of the input met for the first time, each a step. -/
def meet (values chars : Nat) : DM Unit := do
  modify fun m => { m with values := m.values + values, chars := m.chars + chars }
  spend (values + chars)

def reject {α : Type} (code : Code) (reason : String) : DM α := throw { code, reason }

def under {α : Type} (s : Seg) (x : DM α) : DM α := fun m =>
  match x m with
  | .error e m => .error { e with path := s :: e.path } m
  | r => r

/-! ## Rules -/

/-- A float's exact value (rules.md §6.6); `-0` is 0. -/
def fltNum : Flt → RuleLang.Num
  | .nan => .nan
  | .inf neg => .inf neg
  | .fin neg m q =>
    let n : Int := if neg then -(m : Int) else m
    if 0 ≤ q then .rat (n * 2 ^ q.toNat) 1 else .rat n (2 ^ (-q).toNat)

/-- An `Int` as the digits it is compared by. -/
def DNum.ofInt (n : Int) : DNum := .make (n < 0) (Nat.toDigits 10 n.natAbs) 0

/--
What a condition reads of a decoded value; `reads` says that it reads its
characters (rules.md §7.5): of a text, and of an `Int`, a `UInt64` or a
`Decimal`, which are compared digit by digit (§9.6). The other integers fit
64 bits with a sign.
-/
def ofTyped (reads : Bool) (x : Typed) : V :=
  match reads, x with
  | true, .str s => .text s s.length
  | true, .int n => .dec (.ofInt n)
  | true, .decimal l => .dec (.ofLiteral l)
  | false, .bytes bs => .size bs.length
  | false, .int n => .int n
  | false, .float _ x => .flt (fltNum x)
  | false, .arr xs => .size xs.length
  | false, .map fs => .size fs.length
  | _, _ => .absent

/--
The arguments a binder takes, put in their places; one taken from the type
`Uuid` is its string. `Takes.nests` counts its steps. (A value's arguments are
a list in this model. A binder writes them all, so the array made of them here
is as long as the binder that is written, and as the values it reaches.)
-/
def fill : Takes → Array Typed → Array V → Array V
  | .nil, _, vs => vs
  | .cons i (.name dst reads) rest, xs, vs => fill rest xs (vs.set! dst (ofTyped reads (xs.getD i default)))
  | .cons i (.nest t) rest, xs, vs =>
    let inner : Array Typed := match xs.getD i default with
      | .case _ ys => ys.toArray
      | .uuid s => #[.str s]
      | _ => #[]
    fill rest xs (fill t inner vs)

mutual
/-- The nested binders of what a binder takes: reaching the value of each is an operation (rules.md §7.4), a step of `fill`. -/
def Take.nests : Take → Nat
  | .name _ _ => 0
  | .nest t => t.nests + 1
def Takes.nests : Takes → Nat
  | .nil => 0
  | .cons _ t rest => t.nests + rest.nests
end

/-- The characters of a value: those of a text, the digits of an `Int` or a `Decimal`. A literal of the schema has none of the value's. -/
def V.chars : V → Nat
  | .text _ n => n
  | .dec d => d.digits.length
  | _ => 0

/--
The characters of the value an operation reads (rules.md §7.5): `Op.perChar`
steps for each. The `len` of an argument counts those of a text.
-/
def Op.chars (get : Nat → V) (o : Op) : Nat :=
  match o with
  | .cmp _ _ _ _ | .range _ _ _ _ | .set _ _ _ | .len _ true => o.operands.foldl (fun n a => max n (get a).chars) 0
  | _ => 0

/-- An operation done, its steps added up. -/
def ROp.run (sets : Array PSet) (st : Array V × Nat) (o : ROp) : Array V × Nat :=
  let (vs, n) := st
  let n := n + (o.op.weight + o.op.perChar * o.op.chars fun a => vs[a]!)
  let v := o.op.run sets fun a => vs[a]!
  (vs.set! o.dst v, n)

/-- A condition: its operations in order, each once; whether it holds. -/
def RCond.run (c : RCond) (sets : Array PSet) (vs : Array V) : DM (Bool × Array V) := do
  let (vs, n) := c.ops.foldl (ROp.run sets) (vs, 0)
  spend (n + c.floats.size)
  let nan := c.floats.any fun a => vs[a]! == .flt .nan
  return (!nan && (vs[c.root]!).isTrue, vs)

def noMatch : String := "does not match"
def outOfRange : String := "a capture is out of its range"
def doesNotHold : String := "a condition does not hold"

/-- The text or the integer a capture took, or `absent`. -/
def capVal (w : Array Char) (at_ : Array (Option Nat)) (tag : Nat) (int : Bool) : V :=
  match at_.getD (2 * tag) none, at_.getD (2 * tag + 1) none with
  | some a, some b =>
    let cs := (w.extract a b).toList
    if int then .int (digitsValue 10 cs) else .text (String.ofList cs) cs.length
  | _, _ => .absent

/-- What the captures took, put in their places. -/
def putCaps (w : Array Char) (at_ : Array (Option Nat)) (caps : Array RCap) (vs : Array V) : Array V :=
  caps.foldl (fun vs x => vs.set! x.dst (capVal w at_ x.tag x.int)) vs

/-- Conditions in order: the message of the first that fails, `dflt` where it has none. -/
def runConds (sets : Array PSet) (dflt : String) : List RCond → Array V → DM (Option String × Array V)
  | [], vs => return (none, vs)
  | c :: cs, vs => do
    let (ok, vs) ← c.run sets vs
    if ok then runConds sets dflt cs vs else return (some (c.msg.getD dflt), vs)

/-- Whether an integer capture that took part is out of its range (rules.md §9.2). -/
def rangeFails (lo hi : Int) : V → Bool
  | .int v => !(lo ≤ v && v ≤ hi)
  | _ => false

/-- What is checked after the match of an `is` with the message `msg`, in post-order: the message of the first that fails. -/
def runChecks (sets : Array PSet) (msg : Option String) (w : Array Char) (at_ : Array (Option Nat)) :
    List RCheck → Array V → DM (Option String × Array V)
  | [], vs => return (none, vs)
  | .range t lo hi :: chs, vs => do
    spend 1
    if rangeFails lo hi (capVal w at_ t true) then return (some (msg.getD outOfRange), vs) else runChecks sets msg w at_ chs vs
  | .conds t caps conds :: chs, vs => do
    spend 1
    if (at_.getD (2 * t) none).isNone then runChecks sets msg w at_ chs vs
    else
      spend caps.size
      let (r, vs) ← runConds sets (msg.getD doesNotHold) conds.toList (putCaps w at_ caps vs)
      if r.isSome then return (r, vs) else runChecks sets msg w at_ chs vs

/-- `s is p` (rules.md §9.2): length first, the match, then the checks in post-order. The message of the first that fails. -/
def RIs.run (c : RIs) (sets : Array PSet) (vs : Array V) : DM (Option String × Array V) := do
  let .text s len := vs[c.arg]! | return (some (c.msg.getD noMatch), vs)
  spend 1
  if c.bound.any (len > ·) then return (some s!"longer than {c.bound.getD 0} characters", vs)
  let w := s.toList
  let (at_, n) := c.matcher.run w
  spend n
  match at_ with
  | none => return (some (c.msg.getD noMatch), vs)
  | some at_ =>
    let w := w.toArray
    let (r, vs) ← runChecks sets c.msg w at_ c.checks.toList vs
    if r.isSome then return (r, vs)
    spend c.caps.size
    return (none, putCaps w at_ c.caps vs)

/-- The conditions of a clause in source order: the message of the first that fails. -/
def runItems (sets : Array PSet) : List RItem → Array V → DM (Option String)
  | [], _ => return none
  | .expr e :: its, vs => do
    let (ok, vs) ← e.run sets vs
    if ok then runItems sets its vs else return some (e.msg.getD doesNotHold)
  | .is i :: its, vs => do
    let (r, vs) ← i.run sets vs
    if r.isSome then return r else runItems sets its vs

/-- A clause on the values its binder took. -/
def RClause.run (c : RClause) (sets : Array PSet) (vs : Array V) : DM (Option String) := runItems sets c.items.toList vs

/--
A case clause on the arguments of a value. What `fill` does is counted before
it runs: a step for each nested binder. A name that it puts in its place takes
none (rules.md §7.4): it is there only if an operation reads it, which is
counted. (A clause that binds names on a value without arguments doesn't come
from decoding, which has counted the arguments; it is rejected.)
-/
def RClause.check (c : RClause) (sets : Array PSet) (args : List Typed) : DM (Option String) :=
  if args.isEmpty then if c.names != 0 then return some noMatch else c.run sets c.init
  else do
    spend c.takes.nests
    c.run sets (fill c.takes args.toArray c.init)

/-- A tag clause on a value without payload (rules.md §4.3): as `is` checks a string, without length first. -/
def TRule.checkTag (r : TRule) (tag : String) : DM (Option String) :=
  match r.tag with
  | none => return none
  | some c => c.run r.sets (c.init.set! 0 (.text tag tag.length))

/--
**A type's rule on a value** whose tag is `tag` and arguments `args` (rules.md
§9.1): the message it is rejected with. A value has the operations of one
clause (§7.4): a tag clause passes a value without payload only, and the case
clause that may follow then binds no name, so that its conditions rest on
literals alone and were worked out when the schema was loaded.
-/
def TRule.check (r : TRule) (tag : String) (args : List Typed) : DM (Option String) := do
  if let some c := r.tag then
    if !args.isEmpty then
      return some ((c.items[0]?.bind fun | RItem.is i => i.msg | _ => none).getD noMatch)
    if let some m ← r.checkTag tag then return some m
  match r.cases.get? tag with
  | none => return none
  | some c => c.check r.sets args

/-! ## Decoding -/

/-- The `Secret`s directly around the type at a place, at most 4 (core §14), and the type in them. -/
def Types.secrets (T : Types) : Nat → Pos → Nat × Pos
  | 0, p => (0, p)
  | n + 1, p =>
    let p := T.whnf p
    match T.nodes[p.node]! with
    | .wrap .secret a => let r := T.secrets n ⟨a, p.inst⟩; (r.1 + 1, r.2)
    | _ => (0, p)

/-- The definition whose whole type stands at a place, if any: whose rule applies. -/
def Types.defAt (T : Types) (p : Pos) : Option Nat :=
  let d := T.insts[p.inst]!.d
  if T.defs[d]!.root == p.node then some d else none

/-- A short name of the type at a place, for messages: from the schema, never from data. -/
def Types.show (T : Types) (p : Pos) : String :=
  match T.nodes[p.node]! with
  | .prim p => match p with
    | .string => "String" | .bytes => "Bytes" | .bool => "Bool" | .decimal => "Decimal" | .any => "Any" | .uuid => "Uuid"
    | .int k => k.name | .float k => k.name | .time k => k.name
  | .wrap k _ => match k with | .array => "an array" | .map => "a Map" | .maybe => "Maybe" | .secret => "Secret"
  | .result _ _ => "Result"
  | .record _ _ => "a record"
  | .variant _ _ => "a variant"
  | _ => "a type"

mutual
/-- The values and characters of a value that is kept as it is. -/
def measure : Value → Nat × Nat
  | .num s | .str s => (1, s.length)
  | .bytes bs => (1, 2 * bs.length)
  | .arr xs => let (v, c) := measureList xs; (v + 1, c)
  | .record fs => let (v, c) := measureFields fs; (v + 1, c)
  | .variant t xs => let (v, c) := measureList xs; (v + 1, c + t.length)
def measureList : List Value → Nat × Nat
  | [] => (0, 0)
  | x :: xs => let (v, c) := measure x; let (v', c') := measureList xs; (v + v', c + c')
def measureFields : List (String × Value) → Nat × Nat
  | [] => (0, 0)
  | (k, x) :: fs => let (v, c) := measure x; let (v', c') := measureFields fs; (v + v', c + c' + k.length)
end

/-- The rules the decoder checks: each definition's, and the standard modules'. None at all to decode the shape alone. -/
structure Ruled where
  rule : Nat → Option TRule := fun _ => none
  time : String → Option TRule := fun _ => none
  uuid : Option TRule := none

/-- The rule of the type at a place on the value its shape decoded. -/
def ruleAt (T : Types) (R : Ruled) (p : Pos) (x : Typed) : DM Unit := do
  let some d := T.defAt p | return
  let some r := R.rule d | return
  let m ← match x with
    | .case tag xs => r.check tag xs
    | .unknown tag vs => r.check tag (vs.map fun _ => .unknown "" [])
    | _ => return
  if let some m := m then throw { code := .ruleRejected, reason := m, rule := some d }

/-- The required fields of a type that are there: a lookup for each field of the data. -/
def countRequired (T : Types) (fields : Array CField) (index : Std.HashMap Nat Nat) : List (String × Value) → Nat → Nat
  | [], n => n
  | (k, _) :: fs, n =>
    match (T.syms.get? k).bind (index.get? ·) with
    | some i => countRequired T fields index fs (if fields[i]!.optional then n else n + 1)
    | none => countRequired T fields index fs n

/-- Every required field is there, found by counting; which one is missing is worked out only for the error. -/
def allThere (T : Types) (fields : Array CField) (index : Std.HashMap Nat Nat) (required : Nat) (fs : List (String × Value)) :
    DM Unit :=
  if countRequired T fields index fs 0 == required then pure ()
  else
    let there := Std.HashSet.ofList (fs.map (·.1))
    let k := ((fields.find? fun f => !f.optional && !there.contains f.key).map (·.key)).getD ""
    reject .missingField s!"missing field {msgText k}"

mutual
/-- **Decoding** (core §15): the value `v` with the type at the place `p`, its rules checked inside out. -/
def decode (T : Types) (R : Ruled) (p : Pos) (v : Value) : DM Typed := do
  let (s, p) := T.secrets (maxSecrets + 1) p
  meet 1 0
  spend s
  let r : DM Typed := do
    let x ← shape T R p v
    ruleAt T R p x
    return x
  if s == 0 then r
  else fun m => match r m with
    | .ok x m => .ok (Typed.hide s x) m
    | .error e m =>
      if e.code == .stepBudget then .error e m
      else .error { code := .invalidSecret, reason := s!"not a valid {T.show p} (in a Secret, so the value is not shown)" } m
termination_by (sizeOf v, 1)

/-- The value `v` with the type at `p`, which is no name and no `Secret`. -/
def shape (T : Types) (R : Ruled) (p : Pos) (v : Value) : DM Typed := do
  let mismatch : DM Typed := reject .typeMismatch s!"expected {T.show p}"
  let payload (tag : String) (n : Nat) : DM Typed :=
    reject .wrongPayload (if n == 0 then s!"{msgText tag} takes no arguments" else s!"{msgText tag} takes {n} argument{if n == 1 then "" else "s"}")
  let unknown (tag : String) : DM Typed := reject .unknownTag s!"unknown tag {msgText tag}"
  match T.nodes[p.node]!, v with
  | .prim .string, .str x => meet 0 x.length; return .str x
  | .prim .bytes, .bytes bs => meet 0 (2 * bs.length); return .bytes bs
  | .prim (.int k), .num a =>
    meet 0 a.length
    match wholeLit a.toList with
    | some n => if k.inRange n then return .int n else reject .outOfRange s!"out of range for {k.name}"
    | none => reject .notAnInteger s!"expected {k.name}: a whole number, without a fraction or an exponent"
  | .prim (.float k), .num a =>
    meet 0 a.length
    match roundLit k a with
    | some x => return .float k x
    | none => reject .outOfRange s!"too large for {k.name}"
  | .prim (.float k), .variant tag [] =>
    meet 0 tag.length
    match floatTag? tag with
    | some x => return .float k x
    | none => mismatch
  | .prim .decimal, .num a => meet 0 a.length; return .decimal a
  | .prim .any, v =>
    let (n, c) := measure v
    meet (n - 1) c
    return .any v
  | .prim (.time k), .variant tag [.str x] =>
    meet 1 (tag.length + x.length)
    if tag != k.name then mismatch
    else
      let m ← match R.time tag with
        | some r => r.check tag [.str x]
        | none => pure none
      if m.isSome then under (.arg tag 0) (reject .invalidTime s!"not a valid {k.name}") else return .time k x
  | .prim .uuid, .variant tag args =>
    meet args.length tag.length
    if tag != "Uuid" then unknown tag
    else match args with
    | [.str x] =>
      meet 0 x.length
      let m ← match R.uuid with
        | some r => r.check tag [.str x]
        | none => pure none
      match m with
      | some m => reject .ruleRejected m
      | none => return .uuid x
    | [_] => under (.arg tag 0) (reject .typeMismatch "expected String")
    | _ => payload tag 1
  | .prim .bool, .variant tag args =>
    meet 0 tag.length
    if tag != "True" && tag != "False" then unknown tag
    else if !args.isEmpty then payload tag 0
    else return .case tag []
  | .wrap .array a, .arr xs => return .arr (← items T R ⟨a, p.inst⟩ 0 xs)
  | .wrap .map a, .record fs => return .map (← entries T R ⟨a, p.inst⟩ fs)
  | .wrap .maybe a, .variant tag args =>
    meet 0 tag.length
    if tag == "None" then if args.isEmpty then return .case tag [] else payload tag 0
    else if tag == "Some" then match args with
      | [x] => return .case tag [← under (.arg tag 0) (decode T R ⟨a, p.inst⟩ x)]
      | _ => payload tag 1
    else unknown tag
  | .result e a, .variant tag args =>
    meet 0 tag.length
    if tag != "Err" && tag != "Ok" then unknown tag
    else match args with
    | [x] => return .case tag [← under (.arg tag 0) (decode T R ⟨if tag == "Err" then e else a, p.inst⟩ x)]
    | _ => payload tag 1
  | .record _ _, .record fs =>
    let .record closed fields index required := T.shapes[p.node]! | mismatch
    allThere T fields index required fs
    return .record (← recordFields T R p.inst closed fields index fs)
  | .variant _ _, .variant tag args =>
    meet 0 tag.length
    let .variant closed cases index := T.shapes[p.node]! | mismatch
    match (T.syms.get? tag).bind (index.get? ·) with
    | none =>
      if closed then unknown tag
      else
        let (n, c) := measureList args
        meet n c
        return .unknown tag args
    | some i =>
      let c := cases[i]!
      let inst := c.env.getD p.inst
      if c.recordCase then
        match args with
        | [.record fs] =>
          -- Its fields are steps from the case itself (core §15).
          let q := T.whnf ⟨c.args[0]!, inst⟩
          let .record closed fields index required := T.shapes[q.node]! | mismatch
          meet 1 0
          allThere T fields index required fs
          return .case tag [.record (← recordFields T R q.inst closed fields index fs)]
        | _ => reject .wrongPayload s!"{msgText tag} takes one argument, a record"
      else if args.length != c.args.size then payload tag c.args.size
      else return .case tag (← arguments T R tag c.args inst 0 args)
  | _, _ => mismatch
termination_by (sizeOf v, 0)
decreasing_by all_goals first | decreasing_tactic | (apply Prod.Lex.left; simp only [wfParam]; simp; try omega)

def items (T : Types) (R : Ruled) (p : Pos) (i : Nat) : List Value → DM (List Typed)
  | [] => return []
  | x :: xs => do
    let y ← under (.index i) (decode T R p x)
    let ys ← items T R p (i + 1) xs
    return y :: ys
termination_by xs => (sizeOf xs, 0)

def entries (T : Types) (R : Ruled) (p : Pos) : List (String × Value) → DM (List (String × Typed))
  | [] => return []
  | (k, x) :: fs => do
    meet 0 k.length
    let y ← under (.key k) (decode T R p x)
    let ys ← entries T R p fs
    return (k, y) :: ys
termination_by fs => (sizeOf fs, 0)

/-- A record's fields: each one the type lists, decoded; the others ignored, or an error if it is closed. -/
def recordFields (T : Types) (R : Ruled) (inst : Nat) (closed : Bool) (fields : Array CField) (index : Std.HashMap Nat Nat) :
    List (String × Value) → DM (List (String × Typed))
  | [] => return []
  | (k, x) :: fs => do
    meet 0 k.length
    match (T.syms.get? k).bind (index.get? ·) with
    | some i =>
      let f := fields[i]!
      let y ← under (.key k) (decode T R ⟨f.ty, f.env.getD inst⟩ x)
      let ys ← recordFields T R inst closed fields index fs
      return (k, y) :: ys
    | none =>
      if closed then throw { path := [.key k], code := .unknownField, reason := "not a field of this closed record" }
      recordFields T R inst closed fields index fs
termination_by fs => (sizeOf fs, 0)

def arguments (T : Types) (R : Ruled) (tag : String) (types : Array Nat) (inst : Nat) (i : Nat) : List Value → DM (List Typed)
  | [] => return []
  | x :: xs => do
    let y ← under (.arg tag i) (decode T R ⟨types[i]!, inst⟩ x)
    let ys ← arguments T R tag types inst (i + 1) xs
    return y :: ys
termination_by xs => (sizeOf xs, 0)
end

/-- The place as core §15 writes it, `$.items[2].price`. -/
def DErr.place (e : DErr) : String := ({ path := e.path, reason := "" } : Error).place

end Haus.Compiled
