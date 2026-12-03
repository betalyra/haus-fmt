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

`Val.other` stands for what this model doesn't evaluate: the compared-only
numbers (`Int`, `UInt64`, `Decimal`, `Float32`, `Float64`), which the batch
format never passes to a rule. A comparison on them is false here.
-/

namespace Haus.RuleLang

/-- A value a condition reads or computes. -/
inductive Val where
  | int (n : Int)
  | text (s : String)
  | bool (b : Bool)
  /-- A `Bytes` argument, by its length (all `len` can read). -/
  | bytes (n : Nat)
  /-- A capture that took no part in the match. -/
  | absent
  /-- A value this model doesn't evaluate (compared-only numbers). -/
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
      | _, _ => .bool false
    | .range a lo hi => match ev a, ev lo, ev hi with
      | .int x, .int l, .int h => .bool (l ≤ x && x ≤ h)
      | _, _, _ => .bool false
    | .set a ls => match ev a with
      | .int x => .bool (ls.contains (.num x))
      | .text s => .bool (ls.contains (.str s))
      | _ => .bool false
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
