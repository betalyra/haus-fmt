/-!
# Intervals for the 64-bit check (draft, "Meaning"; "Compiling", step 5)

Every integer expression of a rule is evaluated exactly, and the load
check proves, by interval arithmetic over the bounds of each capture and
argument type, that every intermediate value lies within a signed 64-bit
integer. These are the interval operations; each is meant to be sound:
when `x ∈ a` and `y ∈ b`, the exact result lies in the result interval
(`Iv.mem`). The phase-2 proofs state that once per operation.

`mod` gives `0..k-1` and `len` `0..16 Mi` (core §7), whatever their
operand: the draft fixes these intervals, not tighter ones, so that every
binding rejects the same rules.
-/

namespace Haus.RuleLang

/-- A closed interval of integers. -/
structure Iv where
  lo : Int
  hi : Int
  deriving Repr, DecidableEq, Inhabited

namespace Iv

def mem (a : Iv) (x : Int) : Prop := a.lo ≤ x ∧ x ≤ a.hi

def point (n : Int) : Iv := ⟨n, n⟩

/-- The signed 64-bit integers. -/
def i64 : Iv := ⟨-(2 ^ 63), 2 ^ 63 - 1⟩

/-- Whether every value of `a` fits 64 bits. -/
def fits (a : Iv) : Bool := i64.lo ≤ a.lo && a.hi ≤ i64.hi

def hull (a b : Iv) : Iv := ⟨min a.lo b.lo, max a.hi b.hi⟩

def neg (a : Iv) : Iv := ⟨-a.hi, -a.lo⟩

def add (a b : Iv) : Iv := ⟨a.lo + b.lo, a.hi + b.hi⟩

def sub (a b : Iv) : Iv := ⟨a.lo - b.hi, a.hi - b.lo⟩

/-- Multiplication by a constant `k`. -/
def scale (a : Iv) (k : Int) : Iv :=
  if 0 ≤ k then ⟨a.lo * k, a.hi * k⟩ else ⟨a.hi * k, a.lo * k⟩

/-- Division by a positive constant `k`, rounding down. -/
def fdiv (a : Iv) (k : Int) : Iv := ⟨a.lo.fdiv k, a.hi.fdiv k⟩

/-- The remainder by a positive constant `k`: `0..k-1`. -/
def fmod (k : Int) : Iv := ⟨0, k - 1⟩

/-- `len(x)`: at most the string limit of core §7. -/
def len : Iv := ⟨0, 16 * 1024 * 1024⟩

/-- The integer types' ranges (`Int8`…`Int64`, `UInt8`…`UInt32`): the integer kinds of arguments. -/
def ofType? : String → Option Iv
  | "Int8" => some ⟨-(2 ^ 7), 2 ^ 7 - 1⟩
  | "Int16" => some ⟨-(2 ^ 15), 2 ^ 15 - 1⟩
  | "Int32" => some ⟨-(2 ^ 31), 2 ^ 31 - 1⟩
  | "Int64" => some ⟨-(2 ^ 63), 2 ^ 63 - 1⟩
  | "UInt8" => some ⟨0, 2 ^ 8 - 1⟩
  | "UInt16" => some ⟨0, 2 ^ 16 - 1⟩
  | "UInt32" => some ⟨0, 2 ^ 32 - 1⟩
  | _ => none

theorem add_mem {a b : Iv} {x y : Int} (hx : a.mem x) (hy : b.mem y) : (add a b).mem (x + y) := by
  simp only [mem, add] at *; omega

theorem sub_mem {a b : Iv} {x y : Int} (hx : a.mem x) (hy : b.mem y) : (sub a b).mem (x - y) := by
  simp only [mem, sub] at *; omega

theorem neg_mem {a : Iv} {x : Int} (hx : a.mem x) : (neg a).mem (-x) := by
  simp only [mem, neg] at *; omega

theorem hull_mem_left {a b : Iv} {x : Int} (hx : a.mem x) : (hull a b).mem x := by
  simp only [mem, hull] at *; omega

theorem hull_mem_right {a b : Iv} {x : Int} (hx : b.mem x) : (hull a b).mem x := by
  simp only [mem, hull] at *; omega

end Iv

end Haus.RuleLang
