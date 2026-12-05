import Haus.RuleLang.Syntax

/-!
# Evaluating expressions (draft, "Conditions"; "Meaning")

Integers are exact (`Int`), and every operation is total: `div` and `mod`
are by a positive literal (the load checks), so `div` rounds down and `mod`
gives `0..k-1` (`Int.fdiv`, `Int.fmod`). `and` and `or` evaluate both
sides: no operation can fail, so the order doesn't matter.

A function call is evaluated by evaluating its arguments and then its body
with the parameters bound to them, as if inlined (draft, "Functions"). The
recursion is bounded by fuel: a function only calls functions defined before
it, so the depth is at most the number of functions plus the depth of the
expressions, which the load checks bound by 128 (the fuel given is the
file's length, far more).

The compared-only numbers (`Int`, `UInt64`, `Decimal`, `Float32`,
`Float64`, rules.md §6.6) are `Val.num`: their exact value, or a float's
NaN or infinity. They compare by value with one another and with number
literals; a comparison with a NaN is false (and the condition fails anyway,
`Haus.RuleLang.Check`). `Val.other` stands for what a condition can't read.
-/

namespace Haus.RuleLang

/--
A compared-only number's value (rules.md §6.6): an exact rational `n / d`
(`d > 0`; a float's finite value, a `Decimal`'s, an `Int`'s), an infinity,
or NaN. `-0` is the rational 0.
-/
inductive Num where
  | nan
  | inf (neg : Bool)
  | rat (n : Int) (d : Nat)
  deriving Repr, DecidableEq, Inhabited

/-- The order of two numbers by value; none when either is NaN. -/
def Num.compare : Num → Num → Option Ordering
  | .nan, _ | _, .nan => none
  | .inf a, .inf b => some (if a == b then .eq else if a then .lt else .gt)
  | .inf a, .rat _ _ => some (if a then .lt else .gt)
  | .rat _ _, .inf b => some (if b then .gt else .lt)
  | .rat n d, .rat m e => some (Ord.compare (n * e) (m * d))

/-- A value a condition reads or computes. -/
inductive Val where
  | int (n : Int)
  | text (s : String)
  | bool (b : Bool)
  /-- A `Bytes` argument, by its length (all `len` can read). -/
  | bytes (n : Nat)
  /-- A compared-only number (`Int`, `UInt64`, `Decimal`, `Float32`, `Float64`). -/
  | num (x : Num)
  /-- A capture that took no part in the match. -/
  | absent
  /-- A value a condition can't read. -/
  | other
  deriving Repr, DecidableEq, Inhabited

/-- The functions of a file: name, parameters, body. -/
abbrev Fns := List (String × List String × Expr)

def Lit.val : Lit → Val
  | .num n => .int n
  | .str s => .text s

def CmpOp.int (op : CmpOp) (x y : Int) : Bool :=
  match op with
  | .eq => x == y
  | .ne => x != y
  | .lt => x < y
  | .le => x ≤ y
  | .gt => x > y
  | .ge => x ≥ y

def BinOp.int (op : BinOp) (x y : Int) : Int :=
  match op with
  | .add => x + y
  | .sub => x - y
  | .mul => x * y
  | .div => x.fdiv y
  | .mod => x.fmod y

def Val.isTrue : Val → Bool
  | .bool b => b
  | _ => false

/-- A value as a compared-only number: a number, or an integer (a literal it is compared with). -/
def Val.num? : Val → Option Num
  | .num x => some x
  | .int k => some (.rat k 1)
  | _ => none

/-- `op` on an order; false without one (a NaN). -/
def CmpOp.ord (op : CmpOp) : Option Ordering → Bool
  | none => false
  | some o =>
    match op with
    | .eq => o == .eq
    | .ne => o != .eq
    | .lt => o == .lt
    | .le => o != .gt
    | .gt => o == .gt
    | .ge => o != .lt

/-- A comparison of compared-only numbers (rules.md §6.6), each side a number or a literal. -/
def cmpNums (op : CmpOp) (a b : Val) : Bool :=
  match a.num?, b.num? with
  | some x, some y => op.ord (x.compare y)
  | _, _ => false

/-- `a in lo..hi` on compared-only numbers: both ends included. -/
def inNums (a lo hi : Val) : Bool := cmpNums .le lo a && cmpNums .le a hi

/-- `a in { l, … }` on a compared-only number: equal by value to one of the literals. -/
def inNumSet (a : Val) (ls : List Lit) : Bool :=
  match a with
  | .num _ => ls.any fun | .num k => cmpNums .eq a (.int k) | .str _ => false
  | _ => false

/-- The value of `e` with the names `env` (arguments, captures, parameters). -/
def evalExpr (fns : Fns) : Nat → List (String × Val) → Expr → Val
  | 0, _, _ => .other
  | n + 1, env, e =>
    let ev := evalExpr fns n env
    match e with
    | .num k => .int k
    | .str s => .text s
    | .var x => (env.lookup x).getD .other
    | .paren a => ev a
    | .neg a => match ev a with
      | .int x => .int (-x)
      | _ => .other
    | .bin op a b => match ev a, ev b with
      | .int x, .int y => .int (op.int x y)
      | _, _ => .other
    | .cmp op a b => match ev a, ev b with
      | .int x, .int y => .bool (op.int x y)
      | .text x, .text y => .bool (match op with | .eq => x == y | .ne => x != y | _ => false)
      | x, y => .bool (cmpNums op x y)
    | .range a lo hi => match ev a, ev lo, ev hi with
      | .int x, .int l, .int h => .bool (l ≤ x && x ≤ h)
      | x, l, h => .bool (inNums x l h)
    | .set a ls => match ev a with
      | .int x => .bool (ls.contains (.num x))
      | .text s => .bool (ls.contains (.str s))
      | x => .bool (inNumSet x ls)
    | .not a => .bool !(ev a).isTrue
    | .and a b => .bool ((ev a).isTrue && (ev b).isTrue)
    | .or a b => .bool ((ev a).isTrue || (ev b).isTrue)
    | .ite c a b => if (ev c).isTrue then ev a else ev b
    | .dflt x d => match env.lookup x with
      | some .absent | none => d.val
      | some v => v
    | .call "has" [.var x] => .bool (match env.lookup x with | some .absent | none => false | _ => true)
    | .call "len" [a] => match ev a with
      | .text s => .int s.length
      | .bytes k => .int k
      | _ => .other
    | .call f as => match fns.lookup f with
      | some (ps, body) => evalExpr fns n (ps.zip (as.map ev)) body
      | none => .other

/-- A constant expression's integer value (draft: capture ranges, evaluated at load). -/
def evalConst (fns : Fns) (fuel : Nat) (e : Expr) : Option Int :=
  match evalExpr fns fuel [] e with
  | .int n => some n
  | _ => none

end Haus.RuleLang
