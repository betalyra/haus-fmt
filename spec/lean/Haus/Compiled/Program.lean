import Haus.Compiled.Pattern
import Haus.RuleLang.Eval
import Haus.RuleLang.Interval

/-!
# Conditions as programs (rules.md §6, §7.2, §7.4, §7.5)

Three passes, each a loop over nodes in the order in which they end, with a
stack of its own for calls, so that no chain of functions is followed on the
call stack (rules.md §7.6):

* `resolveExp`: names to numbers. A condition's names are **slots**, a
  function's parameters are its slots, a call names a function defined
  before, a string literal is a number of the file's table of strings (two
  equal strings are one, found once: rules.md §7.2, "Literals of the schema").
* `kindOf`: the kinds of §6.1. A function's body is checked at its first
  call, once; every later call compares its arguments' kinds with the first's.
* `valueOf`: the **program**. Every value of a clause is a number, and two
  expressions with the same operator on the same operands are one number
  (`Prog.keys`). A call is its body, compiled once for each distinct call
  in one set of conditions, its nodes charged before. With a value comes its
  interval (§6.5: equal operations on equal operands have equal intervals, so
  one check for each is the check of every call), the argument whose
  characters it reads (§7.5), and its value when all its operands are
  literals: that is worked out here, so checking a value never does it again.

What a condition needs of the values is what its result reaches (`segment`):
an argument whose parameter the body doesn't use is checked, and adds no
operation.
-/

namespace Haus.Compiled
open Haus
open Haus.RuleLang (BinOp CmpOp Iv)

/-! ## Compared-only numbers (rules.md §6.6) -/

/--
A decimal number taken apart: `0.d₁d₂… × 10^top`, `d₁` and the last digit
not 0 (no digits: zero). Two compare by sign, by `top`, then digit by digit:
in time linear in their digits, never by a power of ten (rules.md §9.6).
-/
structure DNum where
  neg : Bool
  top : Int
  digits : String
  deriving Repr, DecidableEq, Inhabited, Hashable

def DNum.zero : DNum := ⟨false, 0, ""⟩

/-- `ds · 10^e`, `ds` decimal digits. -/
def DNum.make (neg : Bool) (ds : List Char) (e : Int) : DNum :=
  let ds := ds.dropWhile (· == '0')
  let top := (ds.length : Int) + e
  let ds := (ds.reverse.dropWhile (· == '0')).reverse
  if ds.isEmpty then .zero else ⟨neg, top, String.ofList ds⟩

/-- The digits of a normalized number literal (core §2), its point and exponent taken apart. -/
def DNum.ofLiteral (s : String) : DNum :=
  let (neg, t) := match s.toList with
    | '-' :: t => (true, t)
    | t => (false, t)
  let mant := t.takeWhile (· != 'e')
  let e : Int := match t.dropWhile (· != 'e') with
    | _ :: '-' :: ds => -(digitsValue 10 ds : Int)
    | _ :: ds => digitsValue 10 ds
    | [] => 0
  let whole := mant.takeWhile (· != '.')
  let frac := (mant.dropWhile (· != '.')).drop 1
  DNum.make neg (whole ++ frac) (e - frac.length)

def DNum.compare (a b : DNum) : Ordering :=
  let mag (a b : DNum) : Ordering :=
    if a.digits.isEmpty then (if b.digits.isEmpty then .eq else .lt)
    else if b.digits.isEmpty then .gt
    else (Ord.compare a.top b.top).then (Ord.compare a.digits b.digits)
  match a.neg, b.neg with
  | false, false => mag a b
  | true, true => mag b a
  | true, false => .lt
  | false, true => .gt

def Dec.dnum (d : Dec) : DNum := DNum.make d.neg (Nat.toDigits 10 d.digits) (-(d.scale : Int))

#guard (DNum.ofLiteral "19.90") == (DNum.ofLiteral "19.9")
#guard (DNum.ofLiteral "1.5e3") == (DNum.ofLiteral "1500")
#guard (DNum.ofLiteral "-0.0e7") == .zero
#guard (DNum.ofLiteral "-273.15").compare (Dec.dnum ⟨true, 27315, 2⟩) == .eq
#guard (DNum.ofLiteral "0.25").compare (DNum.ofLiteral "0.3") == .lt
#guard (DNum.ofLiteral "-2").compare (DNum.ofLiteral "-10") == .gt
#guard (DNum.ofLiteral "1e6144").compare (DNum.ofLiteral "1e-6144") == .gt

/-! ## Values of a condition -/

/-- A value a program computes with. -/
inductive V where
  | int (n : Int)
  /-- A number literal of the schema, taken apart when it is loaded: as an integer, and as a decimal. -/
  | lit (n : Int) (d : DNum)
  /-- A text, with its length. -/
  | text (s : String) (len : Nat)
  /-- A string literal of the schema: its number, for comparing two of them (rules.md §7.2). -/
  | tlit (id : Nat) (s : String) (len : Nat)
  | bool (b : Bool)
  /-- Bytes or a collection, by their length: all a rule can read of them. -/
  | size (n : Nat)
  /-- A `Decimal`. -/
  | dec (d : DNum)
  /-- A `Float32` or `Float64`. -/
  | flt (x : RuleLang.Num)
  /-- A capture that took no part. -/
  | absent
  deriving Repr, Inhabited, BEq

/-- An `in { … }` made ready when the schema is loaded: a lookup, never a scan (rules.md §7.4). -/
structure PSet where
  ints : Std.HashSet Int := {}
  decs : Std.HashSet DNum := {}
  strs : Std.HashSet String := {}
  /-- The numbers of its strings. -/
  ids : Std.HashSet Nat := {}
  deriving Inhabited

deriving instance Hashable for RuleLang.BinOp, RuleLang.CmpOp

/-- The operations of a program (rules.md §7.4), on the values of these numbers. -/
inductive Op where
  | has (a : Nat)
  | dflt (a d : Nat)
  | len (a : Nat)
  | neg (a : Nat)
  | not (a : Nat)
  | bin (op : BinOp) (a b : Nat)
  | cmp (op : CmpOp) (a b : Nat)
  | and (a b : Nat)
  | or (a b : Nat)
  | range (a lo hi : Nat)
  /-- `a in { … }`, the set by its number. -/
  | set (a s : Nat)
  | ite (c a b : Nat)
  deriving Repr, DecidableEq, Inhabited, Hashable


def Op.operands : Op → List Nat
  | .has a | .len a | .neg a | .not a | .set a _ => [a]
  | .dflt a b | .bin _ a b | .cmp _ a b | .and a b | .or a b => [a, b]
  | .range a b c | .ite a b c => [a, b, c]

/-- The operands of an operation renumbered. -/
def Op.map (f : Nat → Nat) : Op → Op
  | .has a => .has (f a) | .len a => .len (f a) | .neg a => .neg (f a) | .not a => .not (f a) | .set a s => .set (f a) s
  | .dflt a b => .dflt (f a) (f b) | .bin o a b => .bin o (f a) (f b) | .cmp o a b => .cmp o (f a) (f b)
  | .and a b => .and (f a) (f b) | .or a b => .or (f a) (f b)
  | .range a b c => .range (f a) (f b) (f c) | .ite a b c => .ite (f a) (f b) (f c)

def V.isTrue : V → Bool
  | .bool b => b
  | _ => false

def V.int? : V → Option Int
  | .int n | .lit n _ => some n
  | _ => none

/-- A float against an integer, exactly. -/
def fltCompare (x : RuleLang.Num) (y : V) : Option Ordering :=
  match y with
  | .flt y => x.compare y
  | .int n | .lit n _ => x.compare (.rat n 1)
  | _ => none

/-- The order of two compared numbers; none for a NaN. -/
def V.compare (a b : V) : Option Ordering :=
  match a, b with
  | .dec x, .dec y => some (x.compare y)
  | .dec x, .lit _ y => some (x.compare y)
  | .lit _ x, .dec y => some (x.compare y)
  | .flt x, y => fltCompare x y
  | x, .flt y => (fltCompare y x).map Ordering.swap
  | x, y => match x.int?, y.int? with
    | some x, some y => some (Ord.compare x y)
    | _, _ => none

/--
Whether two texts are equal, none if one is no text: two literals of the
schema by which ones they are, any others by their lengths first, so that
it takes no longer than the value's text is (rules.md §7.2).
-/
def textEq (a b : V) : Option Bool :=
  match a, b with
  | .tlit i _ _, .tlit j _ _ => some (i == j)
  | .text s n, .text t m | .text s n, .tlit _ t m | .tlit _ s n, .text t m => some (n == m && s == t)
  | _, _ => none

/--
**One operation** (rules.md §6.2, §9.4): total on every value. It takes
constant time, apart from the characters of a text or number of the value
that it compares (rules.md §7.5).
-/
def Op.run (sets : Array PSet) (get : Nat → V) : Op → V
  | .has a => .bool (match get a with | .absent => false | _ => true)
  | .dflt a d => match get a with | .absent => get d | v => v
  | .len a => match get a with
    | .text _ n | .tlit _ _ n | .size n => .int n
    | _ => .absent
  | .neg a => match (get a).int? with | some x => .int (-x) | none => .absent
  | .not a => .bool !(get a).isTrue
  | .bin op a b => match (get a).int?, (get b).int? with
    | some x, some y => .int (op.int x y)
    | _, _ => .absent
  | .cmp op a b => match textEq (get a) (get b) with
    | some e => .bool (match op with | .eq => e | .ne => !e | _ => false)
    | none => .bool (op.ord ((get a).compare (get b)))
  | .and a b => .bool ((get a).isTrue && (get b).isTrue)
  | .or a b => .bool ((get a).isTrue || (get b).isTrue)
  | .range a lo hi => .bool (CmpOp.le.ord ((get lo).compare (get a)) && CmpOp.le.ord ((get a).compare (get hi)))
  | .set a s => .bool (match sets[s]?, get a with
    | some S, .text t _ => S.strs.contains t
    | some S, .tlit id _ _ => S.ids.contains id
    | some S, .dec d => S.decs.contains d
    -- The literals compared with a float are integers it holds exactly (§6.6).
    | some S, .flt (.rat n d) => n % d == 0 && S.ints.contains (n / d)
    | some S, v => match v.int? with | some n => S.ints.contains n | none => false
    | none, _ => false)
  | .ite c a b => if (get c).isTrue then get a else get b

/-! ## Resolved expressions -/

/-- A node with its names resolved. -/
inductive RNode where
  | num (d : Dec)
  /-- A string literal, by its number in the file's table. -/
  | str (id : Nat)
  | slot (i : Nat)
  | dflt (i : Nat) (d : ELit) (str : Nat)
  | has (i : Nat)
  | len (a : Nat)
  | call (f : Nat) (args : Array Nat)
  | paren (a : Nat)
  | neg (a : Nat)
  | not (a : Nat)
  | bin (op : BinOp) (a b : Nat)
  | cmp (op : CmpOp) (a b : Nat)
  /-- `a in { … }`, the set by its number in the file's table. -/
  | set (a : Nat) (s : Nat)
  | range (a lo hi : Nat)
  | and (a b : Nat)
  | or (a b : Nat)
  | ite (c a b : Nat)
  deriving Repr, Inhabited

/-- What a number is compared with, if it takes no arithmetic (rules.md §6.6). -/
inductive CmpTy where
  | int | uint64 | decimal | f32 | f64
  deriving Repr, DecidableEq, Inhabited

/-- The kinds of rules.md §6.1. -/
inductive Kind where
  | int
  | cmp (t : CmpTy)
  | text
  | bytes
  | coll
  /-- A number literal with a fraction. -/
  | frac
  | bool
  deriving Repr, DecidableEq, Inhabited

/-- What a name of a condition is: an argument, a capture or a parameter. -/
structure Slot where
  name : String
  kind : Kind
  capture : Bool := false
  /-- A capture on every reading of its pattern. -/
  present : Bool := true
  deriving Repr, Inhabited

/-- A function (rules.md §6.4). Its kinds are none until its first call. -/
structure Fn where
  name : String
  off : Nat
  arity : Nat
  body : Array RNode
  /-- The nodes of its body as written (rules.md §7.2). -/
  weight : Nat
  /-- Per node of the body, whether it is a literal compared with a compared-only number: of any size. -/
  free : Array Bool := #[]
  kinds : Option (Array Kind × Kind) := none
  called : Bool := false
  deriving Repr, Inhabited

/-- What the rules of one file share: its functions, strings and sets. -/
structure FileSt where
  fns : Array Fn := #[]
  strs : Array (String × Nat) := #[]
  strIds : Std.HashMap String Nat := {}
  sets : Array (Array ELit) := #[]
  /-- Each set by its elements: numbers by their value, strings by their number. -/
  setIds : Std.HashMap (Array (Bool × DNum × Nat)) Nat := {}
  psets : Array PSet := #[]
  deriving Inhabited

abbrev RM := M FileSt

def badRule {σ α : Type} (unit off : Nat) (reason : String) : M σ α := throw { code := .ruleInvalid, reason, unit, off }
def need {σ : Type} (b : Bool) (unit off : Nat) (reason : String) : M σ Unit := if b then pure () else badRule unit off reason

/-- The number of a string literal: read and hashed once, where it is written. -/
def strId (s : String) : RM Nat := do
  match (← get).data.strIds.get? s with
  | some i => return i
  | none => modifyGet fun st =>
    let i := st.data.strs.size
    (i, { st with data := { st.data with strs := st.data.strs.push (s, s.length), strIds := st.data.strIds.insert s i } })

/-- The number of a set, made ready for lookups (rules.md §7.2, §7.4). -/
def setId (ls : Array ELit) : RM Nat := do
  tick ls.size
  let mut key : Array (Bool × DNum × Nat) := Array.mkEmpty ls.size
  let mut ids : Std.HashSet Nat := {}
  for l in ls do
    match l with
    | .num d => key := key.push (true, d.dnum, 0)
    | .str s =>
      let i ← strId s
      ids := ids.insert i
      key := key.push (false, .zero, i)
  match (← get).data.setIds.get? key with
  | some i => return i
  | none =>
    let mut ints : Std.HashSet Int := {}
    let mut decs : Std.HashSet DNum := {}
    let mut strs : Std.HashSet String := {}
    for l in ls do
      match l with
      | .num d =>
        decs := decs.insert d.dnum
        if !d.frac then ints := ints.insert d.int
      | .str s => strs := strs.insert s
    let p : PSet := { ints, decs, strs, ids }
    modifyGet fun st =>
      let i := st.data.sets.size
      (i, { st with data := { st.data with sets := st.data.sets.push ls, setIds := st.data.setIds.insert key i, psets := st.data.psets.push p } })

/-- What `resolveExp` looks names up in. -/
structure Scope where
  slots : Std.HashMap String Nat
  /-- The functions defined before. -/
  fns : Std.HashMap String Nat
  /-- In a function's body: only parameters, no `has` or `??` (rules.md §6.4). -/
  inFn : Bool := false

/--
The nodes of an expression, its names resolved, and how many nodes it has as
it is written (rules.md §7.2). Scope only: kinds come after. What a
function's body may hold is checked where it is defined (§6.4).
-/
def resolveExp (sc : Scope) (e : Exp) (unit off : Nat) : RM (Array RNode × Nat) := do
  let mut out : Array RNode := Array.mkEmpty e.size
  -- Whether a node is counted: the name in `has(x)` isn't, apart from it.
  let mut weight := 0
  for h : i in [0:e.size] do
    tick
    let bad {α : Type} (reason : String) : RM α := badRule unit off reason
    let isNum (a : Nat) : Bool := match e[a]! with | .num d => !d.frac | _ => false
    let slotOf (x : String) : RM Nat := match sc.slots.get? x with
      | some i => pure i
      | none => bad (if sc.inFn then s!"{x} is not a parameter" else s!"{x} is not defined here")
    let (n, w) ← match e[i] with
      | .num d => pure (RNode.num d, 1)
      | .str s => pure (.str (← strId s), 1)
      | .var x => pure (.slot (← slotOf x), 1)
      | .dflt x d => do
        if sc.inFn then bad "?? applies to captures only"
        let k ← slotOf x
        let s ← match d with | .str s => strId s | .num _ => pure 0
        pure (.dflt k d s, 1)
      | .has as => do
        if sc.inFn then bad "has(…) applies to captures only"
        let #[a] := as | bad "has(…) takes one capture"
        let .var x := e[a]! | bad "has(…) takes a capture"
        -- Its name was counted as a node of its own; as one it says nothing.
        out := out.set! a (.num { digits := 0 })
        pure (.has (← slotOf x), 0)
      | .len as => do
        let #[a] := as | bad "len(…) takes one argument"
        pure (.len a, 1)
      | .call f as => do
        tick as.size
        match sc.fns.get? f with
        | none => bad s!"{f} is not a function defined before"
        | some k =>
          let F := (← get).data.fns[k]!
          if as.size != F.arity then bad s!"{f} takes {F.arity} arguments"
          if !F.called then
            modify fun s => { s with data := { s.data with fns := s.data.fns.modify k fun F => { F with called := true } } }
          pure (.call k as, 1)
      | .paren a => pure (.paren a, 0)
      | .neg a => pure (.neg a, 1)
      | .not a => pure (.not a, 1)
      | .bin op a b => do
        match op with
        | .mul => if !(isNum a || isNum b) then bad "* by a number literal only"
        | .div | .mod =>
          let ok := match e[b]! with | .num d => !d.frac && !d.neg && d.digits > 0 | _ => false
          if !ok then bad "div and mod by a positive number literal only"
        | _ => pure ()
        pure (.bin op a b, 1)
      | .cmp op a b => pure (.cmp op a b, 1)
      | .set a ls => pure (.set a (← setId ls), 1 + ls.size)
      | .range a lo hi => pure (.range a lo hi, 1)
      | .and a b => pure (.and a b, 1)
      | .or a b => pure (.or a b, 1)
      | .ite c a b => pure (.ite c a b, 1)
    out := out.push n
    weight := weight + w
  return (out, weight)

/-! ## Kinds (rules.md §6) -/

/-- Whether a literal can be compared with a number of this type (rules.md §6.6). -/
def litFits (t : CmpTy) (d : Dec) : Bool :=
  match t with
  | .decimal => true
  | .int | .uint64 => !d.frac
  | .f64 => !d.frac && d.digits ≤ 2 ^ 53
  | .f32 => !d.frac && d.digits ≤ 2 ^ 24

/-- An expression whose kinds are being found: its place in the loop, and what is known so far. -/
structure KFrame where
  fn : Option Nat
  body : Array RNode
  slots : Array Slot
  at_ : Nat := 0
  kinds : Array Kind := #[]
  free : Array Bool := #[]
  deriving Inhabited

/--
The kind of an expression, and which of its literals are compared with a
compared-only number. A function's body is checked at its first call, after
the call's arguments (rules.md §6.4): its frame goes on the stack, and the
call is looked at again when it is done.
-/
def kindOf (body : Array RNode) (slots : Array Slot) (unit off : Nat) : RM (Kind × Array Bool) := do
  let bad {α : Type} (reason : String) : RM α := badRule unit off reason
  let forbid (b : Bool) (reason : String) : RM Unit := if b then bad reason else pure ()
  let mut stack : Array KFrame := #[{ fn := none, body, slots, free := Array.replicate body.size false }]
  -- Every round is a node of the expression or of a body checked for the first time, a call taken twice.
  let bound := 2 * ((← get).data.fns.foldl (fun n F => n + F.body.size + 1) 0 + body.size + 1)
  for _ in [0:bound] do
    let some fr := stack.back? | break
    stack := stack.pop
    tick
    if h : fr.at_ < fr.body.size then
      let k (a : Nat) : Kind := fr.kinds[a]!
      let lit (a : Nat) : Option Dec := match fr.body[a]! with | .num d => some d | _ => none
      let done (kd : Kind) (free : List Nat := []) : KFrame :=
        { fr with at_ := fr.at_ + 1, kinds := fr.kinds.push kd, free := free.foldl (fun f a => f.set! a true) fr.free }
      let next ← match fr.body[fr.at_] with
        | .num d => pure (done (if d.frac then .frac else .int))
        | .str _ => pure (done .text)
        | .slot i =>
          let s := fr.slots[i]!
          if s.capture && !s.present then bad s!"the capture {s.name} may be absent: write has({s.name}) or {s.name} ?? …"
          pure (done s.kind)
        | .has i =>
          forbid (!fr.slots[i]!.capture) "has(…) takes a capture"
          pure (done .bool)
        | .dflt i d _ =>
          let s := fr.slots[i]!
          let ok := s.capture && match d, s.kind with
            | .num d, .int => !d.frac
            | .str _, .text => true
            | _, _ => false
          if !ok then bad s!"{s.name} ?? … needs a capture and a default of its kind"
          pure (done s.kind)
        | .len a =>
          forbid (!(k a == .text || k a == .bytes || k a == .coll)) "len(…) of a text, bytes, an array or a map"
          pure (done .int)
        | .paren a => pure (done (k a))
        | .neg a => forbid (k a != .int) "- on a non-integer"; pure (done .int)
        | .not a => forbid (k a != .bool) "not on a non-condition"; pure (done .bool)
        | .bin _ a b => forbid (!(k a == .int && k b == .int)) "arithmetic on integers only"; pure (done .int)
        | .and a b | .or a b => forbid (!(k a == .bool && k b == .bool)) "and/or on a non-condition"; pure (done .bool)
        | .ite c a b =>
          forbid (k c != .bool) "if on a non-condition"
          forbid (!(k a == k b && (k a == .int || k a == .bool))) "if chooses between two integers or two conditions"
          pure (done (k a))
        | .cmp op a b =>
          let order := !(op == .eq || op == .ne)
          match k a, k b with
          | .int, .int => pure (done .bool)
          | .text, .text => forbid (order) "texts are compared by == and != only"; pure (done .bool)
          | .cmp t, .cmp t' => forbid (t != t') "a comparison of two different kinds"; pure (done .bool)
          | .cmp t, _ => forbid (!(lit b).any (litFits t)) "a comparison of two different kinds"; pure (done .bool [b])
          | _, .cmp t => forbid (!(lit a).any (litFits t)) "a comparison of two different kinds"; pure (done .bool [a])
          | _, _ => bad "a comparison of two different kinds"
        | .range a lo hi =>
          match k a with
          | .int => forbid (!(k lo == .int && k hi == .int)) "a range of integers needs integer ends"; pure (done .bool)
          | .cmp t =>
            forbid (!((lit lo).any (litFits t) && (lit hi).any (litFits t))) "a range on a compared-only number has literal ends"
            pure (done .bool [lo, hi])
          | _ => bad "in a..b on a non-number"
        | .set a s =>
          let ls := (← get).data.sets[s]!
          tick ls.size
          let ok := match k a with
            | .int => ls.all fun | .num d => !d.frac | _ => false
            | .text => ls.all fun | .str _ => true | _ => false
            | .cmp t => ls.all fun | .num d => litFits t d | _ => false
            | _ => false
          forbid (!ok) "a set of literals of another kind"
          pure (done .bool)
        | .call f as =>
          tick as.size
          let F := (← get).data.fns[f]!
          let ks := as.map k
          match F.kinds with
          | some (ps, r) =>
            if ps != ks then bad s!"{F.name} was called before with arguments of other kinds"
            pure (done r)
          | none =>
            stack := stack.push fr
            pure { fn := some f, body := F.body, slots := ks.map fun kind => { name := "", kind },
                   free := Array.replicate F.body.size false }
      stack := stack.push next
    else
      let r := fr.kinds.back!
      match fr.fn with
      | none => return (r, fr.free)
      | some f =>
        let ps := fr.slots.map (·.kind)
        modify fun s => { s with data := { s.data with fns := s.data.fns.modify f fun F =>
          { F with kinds := some (ps, r), free := fr.free } } }
  throw { code := .outOfFuel, reason := "kinds", unit, off }

/-! ## The program (rules.md §7.2) -/

/-- What a value is. -/
inductive Key where
  | arg (i : Nat)
  | cap (i : Nat)
  | num (d : DNum)
  | str (id : Nat)
  | op (o : Op)
  deriving Repr, DecidableEq, Inhabited, Hashable

/-- What is known of a value when the schema is loaded. -/
structure VInfo where
  key : Key
  /-- An integer's interval (rules.md §6.5). -/
  iv : Option Iv := none
  /-- The argument whose characters it is, or a text capture of it (rules.md §7.5). -/
  origin : Option Nat := none
  /-- Its value, when everything it is made of is a literal. -/
  const : Option V := none
  deriving Repr, Inhabited

/-- The values of one clause, or of one end of a capture's range. -/
structure Prog where
  vals : Array VInfo := #[]
  ids : Std.HashMap Key Nat := {}
  /-- The first integer that may not fit 64 bits: reported after the sizes (rules.md §8.2). -/
  unfit : Option String := none
  deriving Inhabited

def Prog.add (P : Prog) (v : VInfo) : Nat × Prog :=
  match P.ids.get? v.key with
  | some i => (i, P)
  | none => (P.vals.size, { P with ids := P.ids.insert v.key P.vals.size, vals := P.vals.push v })

/-- The interval of an operation from its operands' (rules.md §6.5): none for one that is no integer. -/
def Op.interval (iv : Nat → Option Iv) (lit : Nat → Option Int) : Op → Option Iv
  | .neg a => (iv a).map Iv.neg
  | .len _ => some Iv.len
  | .dflt a d => match iv a, iv d with | some x, some y => some (x.hull y) | _, _ => none
  | .ite _ a b => match iv a, iv b with | some x, some y => some (x.hull y) | _, _ => none
  | .bin .add a b => match iv a, iv b with | some x, some y => some (x.add y) | _, _ => none
  | .bin .sub a b => match iv a, iv b with | some x, some y => some (x.sub y) | _, _ => none
  | .bin .mul a b => match lit b, lit a, iv a, iv b with
    | some k, _, some x, _ => some (x.scale k)
    | none, some k, _, some y => some (y.scale k)
    | _, _, _, _ => none
  | .bin .div a b => match lit b, iv a with | some k, some x => some (x.fdiv k) | _, _ => none
  | .bin .mod _ b => (lit b).map Iv.fmod
  | _ => none

/-- A program with one operation more, or the same if it has it; its interval is checked. -/
def Prog.op (P : Prog) (psets : Array PSet) (o : Op) : Nat × Prog :=
  match P.ids.get? (.op o) with
  | some i => (i, P)
  | none =>
    let info (a : Nat) : VInfo := P.vals.getD a default
    let lit (a : Nat) : Option Int := match (info a).key, (info a).const with
      | .num _, some (.lit n _) => some n
      | _, _ => none
    let iv := o.interval (fun a => (info a).iv) lit
    let const := if o.operands.all fun a => (info a).const.isSome then
        some (o.run psets fun a => (info a).const.getD .absent) else none
    let origin := match o with
      | .dflt a _ => (info a).origin
      | _ => none
    let P := match iv with
      | some x => if x.fits || P.unfit.isSome then P else { P with unfit := some "an integer expression may not fit 64 bits" }
      | none => P
    P.add { key := .op o, iv, origin, const }

def Prog.num (P : Prog) (d : Dec) (free : Bool) : Nat × Prog :=
  let iv := if d.frac then none else some (Iv.point d.int)
  -- A literal must fit itself, before a minus; one compared with a compared-only number, whatever it is.
  let P := if free || d.frac || P.unfit.isSome || (Iv.point d.digits).fits then P
    else { P with unfit := some "a number literal that doesn't fit 64 bits" }
  let dn := d.dnum
  P.add { key := .num dn, iv, const := some (.lit (if d.frac then 0 else d.int) dn) }

def Prog.str (P : Prog) (id : Nat) (s : String × Nat) : Nat × Prog :=
  P.add { key := .str id, const := some (.tlit id s.1 s.2) }

/-- An expression being compiled: a condition, or the body of a call. -/
structure VFrame where
  /-- The call it is: the function and its arguments' values. -/
  call : Option (Nat × Array Nat)
  body : Array RNode
  free : Array Bool
  slots : Array Nat
  at_ : Nat := 0
  vals : Array Nat := #[]
  deriving Inhabited

/-- The results of the calls of one set of conditions: the distinct calls (rules.md §7.2). -/
abbrev Calls := Std.HashMap (Nat × Array Nat) Nat

/--
The value of an expression in the program `P`, its slots being the values
`slots`. A call is looked up in `calls`; a new one is its body, whose nodes
are charged before it is compiled (`counted := false` for the conditions of
a named pattern used again, whose entries the use has paid for already).
-/
def valueOf (P : Prog) (calls : Calls) (body : Array RNode) (free : Array Bool) (slots : Array Nat) (unit off : Nat)
    (counted : Bool := true) : RM (Nat × Prog × Calls) := do
  let mut P := P
  let mut calls := calls
  let mut stack : Array VFrame := #[{ call := none, body, free, slots }]
  -- Every round is a node of the expression or of a call's body, a call taken twice, and every body was charged.
  for _ in [0 : 2 * body.size + 4 * loadBudget] do
    let some fr := stack.back? | break
    stack := stack.pop
    tick
    if h : fr.at_ < fr.body.size then
      let v (a : Nat) : Nat := fr.vals[a]!
      let mut more : Option VFrame := none
      let mut r := 0
      match fr.body[fr.at_] with
      | .num d => (r, P) := P.num d (fr.free.getD fr.at_ false)
      | .str id => (r, P) := P.str id (← get).data.strs[id]!
      | .slot i => r := fr.slots[i]!
      | .paren a => r := v a
      | .has i => (r, P) := P.op (← get).data.psets (.has fr.slots[i]!)
      | .dflt i d id =>
        let lit := (← get).data.strs[id]?
        let (dv, P') := match d with
          | .num d => P.num d false
          | .str _ => P.str id (lit.getD default)
        (r, P) := P'.op (← get).data.psets (.dflt fr.slots[i]! dv)
      | .len a => (r, P) := P.op (← get).data.psets (.len (v a))
      | .neg a => (r, P) := P.op (← get).data.psets (.neg (v a))
      | .not a => (r, P) := P.op (← get).data.psets (.not (v a))
      | .bin o a b => (r, P) := P.op (← get).data.psets (.bin o (v a) (v b))
      | .cmp o a b => (r, P) := P.op (← get).data.psets (.cmp o (v a) (v b))
      | .set a s => (r, P) := P.op (← get).data.psets (.set (v a) s)
      | .range a lo hi => (r, P) := P.op (← get).data.psets (.range (v a) (v lo) (v hi))
      | .and a b => (r, P) := P.op (← get).data.psets (.and (v a) (v b))
      | .or a b => (r, P) := P.op (← get).data.psets (.or (v a) (v b))
      | .ite c a b => (r, P) := P.op (← get).data.psets (.ite (v c) (v a) (v b))
      | .call f as =>
        tick as.size
        let args := as.map v
        match calls.get? (f, args) with
        | some x => r := x
        | none =>
          let F := (← get).data.fns[f]!
          if counted then charge F.weight unit off
          more := some { call := some (f, args), body := F.body, free := F.free, slots := args }
      match more with
      | some callee => stack := (stack.push fr).push callee
      | none => stack := stack.push { fr with at_ := fr.at_ + 1, vals := fr.vals.push r }
    else
      let r := fr.vals.back!
      match fr.call with
      | none => return (r, P, calls)
      | some c => calls := calls.insert c r
  throw { code := .outOfFuel, reason := "program", unit, off }

/-- A constant integer expression, an end of a capture's range (rules.md §5.4): its value, its entries charged. -/
def constant (body : Array RNode) (free : Array Bool) (weight unit off : Nat) : RM (Option Int × Option String) := do
  charge weight unit off
  let (r, P, _) ← valueOf {} {} body free #[] unit off
  return ((P.vals[r]!.const.bind V.int?), P.unfit)

/-! ## What a condition's result needs -/

/--
The operations the value `root` needs that aren't in `seen` yet, in an order
in which each comes after its operands; and `seen` with them.
-/
def segment {σ : Type} (P : Prog) (seen : Array Bool) (root : Nat) : M σ (Array Nat × Array Bool) := do
  let mut seen := seen
  let mut found : Array Nat := #[]
  let mut todo : Array Nat := #[root]
  for _ in [0 : 3 * P.vals.size + 1] do
    let some v := todo.back? | break
    todo := todo.pop
    tick
    if seen[v]! then continue
    match P.vals[v]!.key with
    | .op o =>
      seen := seen.set! v true
      found := found.push v
      for a in o.operands do if !seen[a]! then todo := todo.push a
    | _ => pure ()
  -- A value's operands were made before it, so the order of the numbers will do.
  return ((found.toList.mergeSort (· ≤ ·)).toArray, seen)

/-- The arguments whose characters an operation reads, each once (rules.md §7.5): a comparison, a range or a set. -/
def Op.reads (origin : Nat → Option Nat) (o : Op) : List Nat :=
  match o with
  | .cmp _ _ _ | .range _ _ _ | .set _ _ => (o.operands.filterMap origin).eraseDups
  | _ => []

end Haus.Compiled
