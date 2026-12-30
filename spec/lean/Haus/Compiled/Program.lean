import Haus.Compiled.Pattern
import Haus.Compiled.Lookup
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

/--
An order for looking one up in a set (`Sorted`), not that of the numbers: by
sign, power and digits. It takes no longer than `compare`.
-/
instance : Ord DNum where
  compare a b := (Ord.compare a.neg b.neg).then ((Ord.compare a.top b.top).then (Ord.compare a.digits b.digits))

theorem DNum.compare_def (a b : DNum) :
    Ord.compare a b = (Ord.compare a.neg b.neg).then ((Ord.compare a.top b.top).then (Ord.compare a.digits b.digits)) := rfl

instance : Std.LawfulEqOrd DNum where
  compare_self {a} := by simp [DNum.compare_def, Ordering.then]
  eq_of_compare {a b} h := by
    rw [DNum.compare_def, Ordering.then_eq_eq, Ordering.then_eq_eq] at h
    cases a; cases b
    simp only [DNum.mk.injEq]
    exact ⟨Std.LawfulEqOrd.eq_of_compare h.1, Std.LawfulEqOrd.eq_of_compare h.2.1, Std.LawfulEqOrd.eq_of_compare h.2.2⟩

instance : Std.TransOrd DNum :=
  inferInstanceAs (Std.TransCmp (compareLex (compareOn DNum.neg) (compareLex (compareOn DNum.top) (compareOn DNum.digits))))

/-- The integer a number is, if it is one: of `1.0` as of `1`, whatever its spelling was. -/
def DNum.int? (d : DNum) : Option Int :=
  if (d.digits.length : Int) ≤ d.top then
    let n : Nat := digitsValue 10 d.digits.toList * 10 ^ (d.top - d.digits.length).toNat
    some (if d.neg then -(n : Int) else n)
  else none

def Dec.dnum (d : Dec) : DNum := DNum.make d.neg (Nat.toDigits 10 d.digits) (-(d.scale : Int))

#guard (DNum.ofLiteral "19.90") == (DNum.ofLiteral "19.9")
#guard (DNum.ofLiteral "1.5e3") == (DNum.ofLiteral "1500")
#guard (DNum.ofLiteral "-0.0e7") == .zero
#guard (DNum.ofLiteral "-273.15").compare (Dec.dnum ⟨true, 27315, 2⟩) == .eq
#guard (DNum.ofLiteral "0.25").compare (DNum.ofLiteral "0.3") == .lt
#guard (DNum.ofLiteral "-2").compare (DNum.ofLiteral "-10") == .gt
#guard (Dec.dnum ⟨true, 1200, 2⟩).int? == some (-12)
#guard (Dec.dnum ⟨false, 1200, 0⟩).int? == some 1200
#guard (Dec.dnum ⟨true, 0, 1⟩).int? == some 0
#guard (Dec.dnum ⟨false, 125, 1⟩).int? == none
#guard (DNum.ofLiteral "1e6144").compare (DNum.ofLiteral "1e-6144") == .gt

/-! ## Values of a condition -/

/-- A value a program computes with. -/
inductive V where
  | int (n : Int)
  /-- A number literal of the schema, taken apart when it is loaded: the integer it is, if it is one, and as a decimal. -/
  | lit (n : Option Int) (d : DNum)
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

/-- An `in { … }` made ready when the schema is loaded: sorted, for a lookup, never a scan (rules.md §7.4). -/
structure PSet where
  ints : Sorted Int := {}
  decs : Sorted DNum := {}
  strs : Sorted String := {}
  /-- The numbers of its strings. -/
  ids : Sorted Nat := {}
  /-- Every whole number in it lies within 64 bits: asked when an integer is looked up in it (rules.md §6.5). -/
  fits : Bool := true
  deriving Inhabited

deriving instance Hashable for RuleLang.BinOp, RuleLang.CmpOp

/-- The operations of a program (rules.md §7.4), on the values of these numbers. -/
inductive Op where
  | has (a : Nat)
  | dflt (a d : Nat)
  /--
  `len`; `arg` says that `a` is an argument of the clause: the length of a
  text is then found by counting its characters. That of a capture comes with
  its match, and that of a literal is found when the schema is loaded.
  -/
  | len (a : Nat) (arg : Bool)
  | neg (a : Nat)
  | not (a : Nat)
  | bin (op : BinOp) (a b : Nat)
  /-- A comparison; `u64` says that it is of a `UInt64`, which compares as one number of 64 bits: no step for its characters. -/
  | cmp (op : CmpOp) (a b : Nat) (u64 : Bool)
  | and (a b : Nat)
  | or (a b : Nat)
  /-- `a in lo..hi`; `u64` as for a comparison. -/
  | range (a lo hi : Nat) (u64 : Bool)
  /-- `a in { … }`, the set by its number, of `k` elements as written. -/
  | set (a s k : Nat)
  | ite (c a b : Nat)
  deriving Repr, DecidableEq, Inhabited, Hashable


def Op.operands : Op → List Nat
  | .has a | .len a _ | .neg a | .not a | .set a _ _ => [a]
  | .dflt a b | .bin _ a b | .cmp _ a b _ | .and a b | .or a b => [a, b]
  | .range a b c _ | .ite a b c => [a, b, c]

/-- How many operations it counts as (rules.md §7.4): the rounds of the lookup for a set, 1 for any other. -/
def Op.weight : Op → Nat
  | .set _ _ k => lookupSteps k
  | _ => 1

/--
How many steps it counts for each character it reads (rules.md §7.5): the
rounds of the lookup for a set, as each may compare them all; none for the
comparison of a `UInt64`.
-/
def Op.perChar : Op → Nat
  | .set _ _ k => lookupSteps k
  | .cmp _ _ _ u64 | .range _ _ _ u64 => if u64 then 0 else 1
  | _ => 1

/-- The operands of an operation renumbered. -/
def Op.map (f : Nat → Nat) : Op → Op
  | .has a => .has (f a) | .len a g => .len (f a) g | .neg a => .neg (f a) | .not a => .not (f a) | .set a s k => .set (f a) s k
  | .dflt a b => .dflt (f a) (f b) | .bin o a b => .bin o (f a) (f b) | .cmp o a b u => .cmp o (f a) (f b) u
  | .and a b => .and (f a) (f b) | .or a b => .or (f a) (f b)
  | .range a b c u => .range (f a) (f b) (f c) u | .ite a b c => .ite (f a) (f b) (f c)

def V.isTrue : V → Bool
  | .bool b => b
  | _ => false

def V.int? : V → Option Int
  | .int n => some n
  | .lit n _ => n
  | _ => none

/-- A float against an integer, exactly. -/
def fltCompare (x : RuleLang.Num) (y : V) : Option Ordering :=
  match y with
  | .flt y => x.compare y
  | .int n | .lit (some n) _ => x.compare (.rat n 1)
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
  | .len a _ => match get a with
    | .text _ n | .tlit _ _ n | .size n => .int n
    | _ => .absent
  | .neg a => match (get a).int? with | some x => .int (-x) | none => .absent
  | .not a => .bool !(get a).isTrue
  | .bin op a b => match (get a).int?, (get b).int? with
    | some x, some y => .int (op.int x y)
    | _, _ => .absent
  | .cmp op a b _ => match textEq (get a) (get b) with
    | some e => .bool (match op with | .eq => e | .ne => !e | _ => false)
    | none => .bool (op.ord ((get a).compare (get b)))
  | .and a b => .bool ((get a).isTrue && (get b).isTrue)
  | .or a b => .bool ((get a).isTrue || (get b).isTrue)
  | .range a lo hi _ => .bool (CmpOp.le.ord ((get lo).compare (get a)) && CmpOp.le.ord ((get a).compare (get hi)))
  | .set a s k => .bool (match sets[s]?, get a with
    | some S, .text t _ => S.strs.has (lookupSteps k) t
    | some S, .tlit id _ _ => S.ids.has (lookupSteps k) id
    | some S, .dec d => S.decs.has (lookupSteps k) d
    -- The literals compared with a float are integers it holds exactly (§6.6).
    | some S, .flt (.rat n d) => n % d == 0 && S.ints.has (lookupSteps k) (n / d)
    | some S, v => match v.int? with | some n => S.ints.has (lookupSteps k) n | none => false
    | none, _ => false)
  | .ite c a b => if (get c).isTrue then get a else get b

/-! ## Resolved expressions -/

/-- A node with its names resolved. -/
inductive RNode where
  | num (d : Dec)
  /-- A string literal, by its number in the file's table. -/
  | str (id : Nat)
  | slot (i : Nat)
  /-- The name in `has(x)`: the slot, which may be absent there. -/
  | name (i : Nat)
  | dflt (i : Nat) (d : ELit) (str : Nat)
  | has (i : Nat)
  | len (a : Nat)
  | call (f : Nat) (args : Array Nat)
  | paren (a : Nat)
  | neg (a : Nat)
  | not (a : Nat)
  | bin (op : BinOp) (a b : Nat)
  | cmp (op : CmpOp) (a b : Nat)
  /-- `a in { … }`: its literals as written, for their kinds, and the set by its number in the file's table. -/
  | set (a : Nat) (ls : Array ELit) (s : Nat)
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
  /-- The steps of going through all their bodies (`RNode.steps`), and one more for each. -/
  fnNodes : Nat := 0
  strs : Array (String × Nat) := #[]
  strIds : Std.HashMap String Nat := {}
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

/-- A literal of a set as its key has it: a number by its value, a string by its number. -/
def litKeys : List ELit → Array (Bool × DNum × Nat) → RM (Array (Bool × DNum × Nat))
  | [], key => return key
  | .num d :: ls, key => litKeys ls (key.push (true, d.dnum, 0))
  | .str s :: ls, key => do
    let i ← strId s
    litKeys ls (key.push (false, .zero, i))

/-- The numbers of a set by their value, however they are written, and its strings with their numbers. -/
def setNums (ls : List ELit) : List DNum := ls.filterMap fun | .num d => some d.dnum | _ => none
def setStrs (ls : List ELit) : List String := ls.filterMap fun | .str s => some s | _ => none
def setStrIds (key : List (Bool × DNum × Nat)) : List Nat := key.filterMap fun (num, _, i) => if num then none else some i

/-- The literals `ls` of a set, whose key is `key`, sorted. -/
def PSet.of (ls : List ELit) (key : List (Bool × DNum × Nat)) : PSet :=
  let nums := setNums ls
  let ints := nums.filterMap DNum.int?
  { ints := .of ints, decs := .of nums, strs := .of (setStrs ls), ids := .of (setStrIds key), fits := ints.all fun n => (Iv.point n).fits }

/-- The number of a set, made ready for lookups (rules.md §7.2, §7.4). -/
def setId (ls : Array ELit) : RM Nat := do
  -- Sorting takes a logarithm more than the elements.
  tick (ls.size * lookupSteps ls.size)
  let key ← litKeys ls.toList (Array.mkEmpty ls.size)
  match (← get).data.setIds.get? key with
  | some i => return i
  | none =>
    let p := PSet.of ls.toList key.toList
    modifyGet fun st =>
      let i := st.data.psets.size
      (i, { st with data := { st.data with setIds := st.data.setIds.insert key i, psets := st.data.psets.push p } })

/-- What `resolveExp` looks names up in. -/
structure Scope where
  slots : Std.HashMap String Nat
  /-- The functions defined before. -/
  fns : Std.HashMap String Nat
  /-- In a function's body: only parameters, no `has` or `??` (rules.md §6.4). -/
  inFn : Bool := false

/-- The parts of a node. -/
def RNode.kids : RNode → List Nat
  | .num _ | .str _ | .slot _ | .name _ | .dflt _ _ _ | .has _ => []
  | .call _ as => as.toList
  | .len a | .paren a | .neg a | .not a | .set a _ _ => [a]
  | .bin _ a b | .cmp _ a b | .and a b | .or a b => [a, b]
  | .range a b c | .ite a b c => [a, b, c]

def RNode.isName : RNode → Bool
  | .name _ => true
  | _ => false

/-- The function a node calls, and its arguments. -/
def RNode.call? : RNode → Option (Nat × Array Nat)
  | .call f as => some (f, as)
  | _ => none

/-- The literals of the set a node looks up in. -/
def RNode.literals : RNode → Nat
  | .set _ ls _ => ls.size
  | _ => 0

/-- Marks the nodes `as` as parts of a node; false when one was a part already. -/
def markKids (st : Array Bool × Bool) (as : List Nat) : Array Bool × Bool :=
  -- Looked at before it is marked, so that nothing else holds the array then.
  as.foldl (fun (u, ok) a => let was := u[a]!; let ok := ok && !was; (u.set! a true, ok)) st

/--
Whether the nodes are a tree, as the reader writes one: the parts of each are
before it, and every node but the last is a part of one other, or the name in
a `has(x)`, which is a part of none.
-/
def bodyOk (body : Array RNode) : Bool :=
  let (used, once) := body.foldl (fun st n => markKids st n.kids) (Array.replicate body.size false, true)
  0 < body.size && once && !body.back!.isName &&
    (body.mapIdx fun i n => n.kids.all fun a => a < i && !body[a]!.isName).all id &&
    (body.mapIdx fun i n => used[i]! || n.isName || i + 1 == body.size).all id

/-- What a node takes to go through: itself, and the arguments of a call or the literals of a set, twice at most. -/
def RNode.steps : RNode → Nat
  | .call _ as => 2 + 2 * as.size
  | .set _ ls _ => 1 + ls.size
  | _ => 1

/-- What the nodes of a body take to go through once. -/
def bodySteps (body : Array RNode) : Nat := body.foldl (fun k n => k + n.steps) 0

/-- At most this many steps for each node that a body counts. -/
def stepsPerNode : Nat := 300

/--
A node of the expression `e` with its names resolved, and how many nodes it
counts as; `out` are the nodes before it. What a function's body may hold is
checked where it is defined (rules.md §6.4).
-/
def resolveNode (sc : Scope) (e : Exp) (unit off : Nat) (out : Array RNode) (n : ENode) : RM (Array RNode × RNode × Nat) := do
  let bad {α : Type} (reason : String) : RM α := badRule unit off reason
  let isNum (a : Nat) : Bool := match e[a]! with | .num d => !d.frac | _ => false
  let slotOf (x : String) : RM Nat := match sc.slots.get? x with
    | some i => pure i
    | none => bad (if sc.inFn then s!"{x} is not a parameter" else s!"{x} is not defined here")
  match n with
  | .num d => return (out, .num d, 1)
  | .str s => return (out, .str (← strId s), 1)
  | .var x => return (out, .slot (← slotOf x), 1)
  | .dflt x d =>
    if sc.inFn then bad "?? applies to captures only"
    let k ← slotOf x
    let s ← match d with | .str s => strId s | .num _ => pure 0
    return (out, .dflt k d s, 1)
  | .has as =>
    if sc.inFn then bad "has(…) applies to captures only"
    let [a] := as.toList | bad "has(…) takes one capture"
    let .var x := e[a]! | bad "has(…) takes a capture"
    let k ← slotOf x
    -- Its name was counted as a node of its own; here it may be absent.
    return (out.set! a (.name k), .has k, 0)
  | .len as =>
    let [a] := as.toList | bad "len(…) takes one argument"
    return (out, .len a, 1)
  | .call f as =>
    tick as.size
    match sc.fns.get? f with
    | none => bad s!"{f} is not a function defined before"
    | some k =>
      let F := (← get).data.fns[k]!
      if as.size != F.arity then bad s!"{f} takes {F.arity} arguments"
      if !F.called then
        modify fun s => { s with data := { s.data with fns := s.data.fns.modify k fun F => { F with called := true } } }
      return (out, .call k as, 1)
  | .paren a => return (out, .paren a, 0)
  | .neg a => return (out, .neg a, 1)
  | .not a => return (out, .not a, 1)
  | .bin op a b =>
    match op with
    | .mul => if !(isNum a || isNum b) then bad "* by a number literal only"
    | .div | .mod =>
      let ok := match e[b]! with | .num d => !d.frac && !d.neg && d.digits > 0 | _ => false
      if !ok then bad "div and mod by a positive number literal only"
    | _ => pure ()
    return (out, .bin op a b, 1)
  | .cmp op a b => return (out, .cmp op a b, 1)
  | .set a ls => return (out, .set a ls (← setId ls), 1 + ls.size)
  | .range a lo hi => return (out, .range a lo hi, 1)
  | .and a b => return (out, .and a b, 1)
  | .or a b => return (out, .or a b, 1)
  | .ite c a b => return (out, .ite c a b, 1)

/-- The nodes `ns` of the expression `e` resolved, after the nodes `out`, which count as `weight`. -/
def resolveNodes (sc : Scope) (e : Exp) (unit off : Nat) : List ENode → Array RNode → Nat → RM (Array RNode × Nat)
  | [], out, weight => return (out, weight)
  | n :: ns, out, weight => do
    tick
    let (out, r, w) ← resolveNode sc e unit off out n
    resolveNodes sc e unit off ns (out.push r) (weight + w)

/--
The nodes of an expression, its names resolved, and how many nodes it has as
it is written (rules.md §7.2). Scope only: kinds come after. That the nodes
are a tree, which the theorems about programs ask for, is checked here, in
linear time; `outOfFuel`, which never comes, would say that they aren't. So is
that they are few for what they count: only parentheses and `has(…)` count
nothing themselves, and at most 128 stand around another node.
-/
def resolveExp (sc : Scope) (e : Exp) (unit off : Nat) : RM (Array RNode × Nat) := do
  let (body, weight) ← resolveNodes sc e unit off e.toList (Array.mkEmpty e.size) 0
  if bodyOk body && bodySteps body ≤ stepsPerNode * weight then return (body, weight)
  else throw { code := .outOfFuel, reason := "an expression that is no tree", unit, off }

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

/-- Whether an operand of this kind is looked up in this set of literals. -/
def setKindOk (ls : Array ELit) : Kind → Bool
  | .int => ls.all fun | .num d => !d.frac | _ => false
  | .text => ls.all fun | .str _ => true | _ => false
  | .cmp t => ls.all fun | .num d => litFits t d | _ => false
  | _ => false

/--
The kind of a node (rules.md §6.1, §6.2) from the kinds `ks` of the nodes
before it, and which of those are literals compared with a compared-only
number. `call` is the kind of a call, whose arguments are checked apart.
-/
def nodeKind (slots : Array Slot) (body : Array RNode) (ks : Array Kind) (call : Kind) (n : RNode) :
    Except String (Kind × List Nat) :=
  let k (a : Nat) : Kind := ks[a]!
  let lit (a : Nat) : Option Dec := match body[a]! with | .num d => some d | _ => none
  let given (b : Bool) (reason : String) (r : Kind) (free : List Nat := []) : Except String (Kind × List Nat) :=
    if b then .ok (r, free) else .error reason
  match n with
  | .num d => .ok (if d.frac then .frac else .int, [])
  | .str _ => .ok (.text, [])
  | .slot i =>
    let s := slots[i]!
    given (!(s.capture && !s.present)) s!"the capture {s.name} may be absent: write has({s.name}) or {s.name} ?? …" s.kind
  | .name i => .ok (slots[i]!.kind, [])
  | .has i => given slots[i]!.capture "has(…) takes a capture" .bool
  | .dflt i d _ =>
    let s := slots[i]!
    given (s.capture && match d, s.kind with
        | .num d, .int => !d.frac
        | .str _, .text => true
        | _, _ => false) s!"{s.name} ?? … needs a capture and a default of its kind" s.kind
  | .len a => given (k a == .text || k a == .bytes || k a == .coll) "len(…) of a text, bytes, an array or a map" .int
  | .paren a => .ok (k a, [])
  | .neg a => given (k a == .int) "- on a non-integer" .int
  | .not a => given (k a == .bool) "not on a non-condition" .bool
  | .bin _ a b => given (k a == .int && k b == .int) "arithmetic on integers only" .int
  | .and a b | .or a b => given (k a == .bool && k b == .bool) "and/or on a non-condition" .bool
  | .ite c a b =>
    if k c != .bool then .error "if on a non-condition"
    else given (k a == k b && (k a == .int || k a == .bool)) "if chooses between two integers or two conditions" (k a)
  | .cmp op a b =>
    let mixed := "a comparison of two different kinds"
    match k a, k b with
    | .int, .int => .ok (.bool, [])
    | .text, .text => given (op == .eq || op == .ne) "texts are compared by == and != only" .bool
    | .cmp t, .cmp t' => given (t == t') mixed .bool
    | .cmp t, _ => given ((lit b).any (litFits t)) mixed .bool [b]
    | _, .cmp t => given ((lit a).any (litFits t)) mixed .bool [a]
    | _, _ => .error mixed
  | .range a lo hi =>
    match k a with
    | .int => given (k lo == .int && k hi == .int) "a range of integers needs integer ends" .bool
    | .cmp t => given ((lit lo).any (litFits t) && (lit hi).any (litFits t)) "a range on a compared-only number has literal ends" .bool [lo, hi]
    | _ => .error "in a..b on a non-number"
  | .set a ls _ => given (setKindOk ls (k a)) "a set of literals of another kind" .bool
  -- A fraction is only compared with a compared-only number, never passed on (rules.md §6.6).
  | .call _ as => given (as.all (k · != .frac)) "a fraction as a function's argument" call

/-- A frame with one node more. -/
def KFrame.next (fr : KFrame) (unit off : Nat) (call : Kind) (n : RNode) : RM KFrame :=
  let { fn, body, slots, at_, kinds, free } := fr
  match nodeKind slots body kinds call n with
  | .error reason => badRule unit off reason
  | .ok (k, fs) => return { fn, body, slots, at_ := at_ + 1, kinds := kinds.push k, free := fs.foldl (fun f a => f.set! a true) free }

/--
The rounds of `kindOf`: each is a node of the frame on top, or its end. A
function's body is checked at its first call, after the call's arguments
(rules.md §6.4): its frame goes on the stack, and the call is looked at
again when it is done.
-/
def kindLoop (unit off : Nat) : Nat → List KFrame → RM (Kind × Array Bool)
  | 0, _ | _, [] => throw { code := .outOfFuel, reason := "kinds", unit, off }
  | m + 1, fr :: rest => do
    tick
    if h : fr.at_ < fr.body.size then
      match fr.body[fr.at_].call? with
      | some (f, as) =>
        tick as.size
        let F := (← get).data.fns[f]!
        let ks := as.map fun a => fr.kinds[a]!
        match F.kinds with
        | some (ps, r) =>
          if ps != ks then badRule unit off s!"{F.name} was called before with arguments of other kinds"
          let fr ← fr.next unit off r fr.body[fr.at_]
          kindLoop unit off m (fr :: rest)
        | none =>
          kindLoop unit off m ({ fn := some f, body := F.body, slots := ks.map fun kind => { name := "", kind },
                                 free := Array.replicate F.body.size false } :: fr :: rest)
      | none =>
        tick fr.body[fr.at_].literals
        let fr ← fr.next unit off .bool fr.body[fr.at_]
        kindLoop unit off m (fr :: rest)
    else
      let r := fr.kinds.back!
      match fr.fn with
      | none => return (r, fr.free)
      | some f =>
        let ps := fr.slots.map (·.kind)
        modify fun s => { s with data := { s.data with fns := s.data.fns.modify f fun F =>
          { F with kinds := some (ps, r), free := fr.free } } }
        kindLoop unit off m rest

/-- The kind of an expression, and which of its literals are compared with a compared-only number. -/
def kindOf (body : Array RNode) (slots : Array Slot) (unit off : Nat) : RM (Kind × Array Bool) := do
  -- Every round is a step, of the expression or of a body checked for the first time: `kindOf_ends`.
  let bound := 2 * ((← get).data.fnNodes + bodySteps body + 1)
  kindLoop unit off bound [{ fn := none, body, slots, free := Array.replicate body.size false }]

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
  /-- Whether it is a `UInt64` argument: comparing it reads no characters (rules.md §7.5). -/
  u64 : Bool := false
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
  | .len _ _ => some Iv.len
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

/-- The argument whose characters the value of an operation is: that of the capture in `x ?? d`. -/
def Op.origin (origin : Nat → Option Nat) : Op → Option Nat
  | .dflt a _ => origin a
  | _ => none

/-- What is known of an operation from its operands. Apart from `Prog.op`, so that nothing holds the program while a value is added to it. -/
@[noinline] def Prog.info (P : Prog) (psets : Array PSet) (o : Op) : VInfo :=
  let info (a : Nat) : VInfo := P.vals.getD a default
  let lit (a : Nat) : Option Int := match (info a).key, (info a).const with
    | .num _, some (.lit n _) => n
    | _, _ => none
  { key := .op o
    iv := o.interval (fun a => (info a).iv) lit
    origin := o.origin fun a => (info a).origin
    const := if o.operands.all fun a => (info a).const.isSome then
      some (o.run psets fun a => (info a).const.getD .absent) else none }

/-- A program with one operation more, or the same if it has it; its interval is checked. -/
def Prog.op (P : Prog) (psets : Array PSet) (o : Op) : Nat × Prog :=
  match P.ids.get? (.op o) with
  | some i => (i, P)
  | none =>
    let v := P.info psets o
    let P := match v.iv with
      | some x => if x.fits || P.unfit.isSome then P else { P with unfit := some "an integer expression may not fit 64 bits" }
      | none => P
    P.add v

/--
The value of a number literal. Literals of equal value are one (rules.md
§7.2), so what is known of it comes from its value: an integer and its
interval for `1.0` as for `1`, whichever is written first.
-/
def Prog.num (P : Prog) (d : Dec) (free : Bool) : Nat × Prog :=
  -- A literal must fit itself, before a minus; one compared with a compared-only number, whatever it is.
  let P := if free || d.frac || P.unfit.isSome || (Iv.point d.digits).fits then P
    else { P with unfit := some "a number literal that doesn't fit 64 bits" }
  let dn := d.dnum
  let n := dn.int?
  P.add { key := .num dn, iv := n.map Iv.point, const := some (.lit n dn) }

def Prog.str (P : Prog) (id : Nat) (s : String × Nat) : Nat × Prog :=
  P.add { key := .str id, const := some (.tlit id s.1 s.2) }

/-- The check of `x in { … }`: the literals fit 64 bits when `x`, the value `v`, is an integer, which an interval says (rules.md §6.5). -/
def Prog.checkSet (P : Prog) (v : Nat) (S : Option PSet) : Prog :=
  if P.unfit.isSome || (P.vals.getD v default).iv.isNone || S.all (·.fits) then P
  else { P with unfit := some "a set's number doesn't fit 64 bits" }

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

/-- The value of a default. -/
def litValue (strs : Array (String × Nat)) (P : Prog) (id : Nat) : ELit → Nat × Prog
  | .num d => P.num d false
  | .str _ => P.str id (strs[id]?.getD default)

/-- Whether a value is an argument of the clause, or the tag. -/
def Prog.isArg (P : Prog) (v : Nat) : Bool := match P.vals[v]!.key with | .arg _ => true | _ => false

/-- Whether a value is an argument of type `UInt64`. -/
def Prog.isU64 (P : Prog) (v : Nat) : Bool := P.vals[v]!.u64

/-- The value of a node, from those of the slots and of the nodes before it. A call has a frame of its own (`valueLoop`). -/
def nodeValue (psets : Array PSet) (strs : Array (String × Nat)) (P : Prog) (slots vals : Array Nat) (free : Bool) :
    RNode → Nat × Prog
  | .num d => P.num d free
  | .str id => P.str id strs[id]!
  | .slot i | .name i => (slots[i]!, P)
  | .paren a => (vals[a]!, P)
  | .has i => P.op psets (.has slots[i]!)
  | .dflt i d id =>
    let (dv, P) := litValue strs P id d
    P.op psets (.dflt slots[i]! dv)
  | .len a => P.op psets (.len vals[a]! (P.isArg vals[a]!))
  | .neg a => P.op psets (.neg vals[a]!)
  | .not a => P.op psets (.not vals[a]!)
  | .bin o a b => P.op psets (.bin o vals[a]! vals[b]!)
  | .cmp o a b => P.op psets (.cmp o vals[a]! vals[b]! (P.isU64 vals[a]! || P.isU64 vals[b]!))
  | .set a ls s => (P.checkSet vals[a]! psets[s]?).op psets (.set vals[a]! s ls.size)
  | .range a lo hi => P.op psets (.range vals[a]! vals[lo]! vals[hi]! (P.isU64 vals[a]!))
  | .and a b => P.op psets (.and vals[a]! vals[b]!)
  | .or a b => P.op psets (.or vals[a]! vals[b]!)
  | .ite c a b => P.op psets (.ite vals[c]! vals[a]! vals[b]!)
  | .call _ _ => (0, P)

/-- A frame with the value of one node more. -/
def VFrame.next (fr : VFrame) (r : Nat) : VFrame :=
  let { call, body, free, slots, at_, vals } := fr
  { call, body, free, slots, at_ := at_ + 1, vals := vals.push r }

/-- The rounds of `valueOf`: each is a node of the frame on top, or its end. -/
def valueLoop (unit off : Nat) (counted : Bool) : Nat → List VFrame → Prog → Calls → RM (Nat × Prog × Calls)
  | 0, _, _, _ | _, [], _, _ => throw { code := .outOfFuel, reason := "program", unit, off }
  | m + 1, fr :: rest, P, calls => do
    tick
    if h : fr.at_ < fr.body.size then
      let data := (← get).data
      match fr.body[fr.at_].call? with
      | some (f, as) =>
        tick as.size
        let args := as.map fun a => fr.vals[a]!
        match calls.get? (f, args) with
        | some r => valueLoop unit off counted m (fr.next r :: rest) P calls
        | none =>
          let F := data.fns[f]!
          if counted then charge F.weight unit off
          valueLoop unit off counted m ({ call := some (f, args), body := F.body, free := F.free, slots := args } :: fr :: rest) P calls
      | none =>
        let (r, P) := nodeValue data.psets data.strs P fr.slots fr.vals fr.free[fr.at_]! fr.body[fr.at_]
        valueLoop unit off counted m (fr.next r :: rest) P calls
    else
      let r := fr.vals.back!
      match fr.call with
      | none => return (r, P, calls)
      | some c => valueLoop unit off counted m rest P (calls.insert c r)

/--
The value of an expression in the program `P`, its slots being the values
`slots`. A call is looked up in `calls`; a new one is its body, whose nodes
are charged before it is compiled (`counted := false` for the conditions of
a named pattern used again, whose entries the use has paid for already).
-/
def valueOf (P : Prog) (calls : Calls) (body : Array RNode) (free : Array Bool) (slots : Array Nat) (unit off : Nat)
    (counted : Bool := true) : RM (Nat × Prog × Calls) :=
  -- Every round is a step, of the expression or of a call's body, and every body was charged: `valueOf_ends`.
  valueLoop unit off counted (bodySteps body + 2 + 1000 * loadBudget) [{ call := none, body, free, slots }] P calls

/-- A constant integer expression, an end of a capture's range (rules.md §5.4): its value, its entries charged. -/
def constant (body : Array RNode) (free : Array Bool) (weight unit off : Nat) : RM (Option Int × Option String) := do
  charge weight unit off
  let (r, P, _) ← valueOf {} {} body free #[] unit off
  return ((P.vals[r]!.const.bind V.int?), P.unfit)

/-! ## What a condition's result needs -/

/-- The rounds of `segment`: `todo` are the values still to look at, `found` the operations found. -/
def segmentLoop {σ : Type} (P : Prog) : Nat → List Nat → Array Nat → Array Bool → M σ (Array Nat × Array Bool)
  | _, [], found, seen => return (found, seen)
  | 0, _ :: _, _, _ => throw { code := .outOfFuel, reason := "needs" }
  | n + 1, v :: todo, found, seen => do
    tick
    if seen[v]! then segmentLoop P n todo found seen
    else match P.vals[v]!.key with
      | .op o => segmentLoop P n ((o.operands.filter fun a => !seen[a]!).reverse ++ todo) (found.push v) (seen.set! v true)
      | _ => segmentLoop P n todo found seen

/--
The operations the value `root` needs that aren't in `seen` yet, in an order
in which each comes after its operands; and `seen` with them.
-/
def segment {σ : Type} (P : Prog) (seen : Array Bool) (root : Nat) : M σ (Array Nat × Array Bool) := do
  -- Every round takes a value, and each operation found adds at most three: `segment_ends`.
  let (found, seen) ← segmentLoop P (4 * P.vals.size + 2) [root] #[] seen
  -- Sorting takes a logarithm more than the operations found.
  tick (found.size * lookupSteps found.size)
  -- A value's operands were made before it, so the order of the numbers will do.
  return ((found.toList.mergeSort (· ≤ ·)).toArray, seen)

/-- The operation that a value is; for a value that is none, one that is never run. -/
def opAt (vals : Array VInfo) (v : Nat) : Op := match vals[v]!.key with | .op o => o | _ => .not 0

/-- The arguments whose characters an operation reads, each once (rules.md §7.5): a comparison, a range, a set, or the `len` of an argument. -/
def Op.reads (origin : Nat → Option Nat) (o : Op) : List Nat :=
  match o with
  | .cmp _ _ _ _ | .range _ _ _ _ | .set _ _ _ | .len _ true => (o.operands.filterMap origin).eraseDups
  | _ => []

end Haus.Compiled
