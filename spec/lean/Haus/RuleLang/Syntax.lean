import Haus.Value

/-!
# The rule language: syntax (design draft 3, "The language")

A rules file as written: classes, named patterns, functions and types with
their rules. This is what the parser (`Haus.RuleLang.Parse`) returns and
what the load checks (`Haus.RuleLang.Load`) read. Nothing here is resolved:
names are strings, counts and ranges are as written, and a type's shape is
the core schema term with just enough structure for the binders and the
examples (`Ty`).

Kept as written because the limits count it: groups and parentheses (they
are nesting levels), sequences and alternatives as lists (one node each),
and counts `p*n..m` unexpanded (their size is computed, never expanded
before the limits pass).
-/

namespace Haus.RuleLang
open Haus

/-! ## Errors of loading -/

/-- The codes a rules file is rejected with (draft, "Compiling a schema with rules"). -/
inductive ErrCode where
  | syntax
  | invalid
  | tooLarge
  /-- A number of the rule language of more than 1000 characters (rules.md §3.2): read with the syntax. -/
  | numberTooLong
  deriving Repr, DecidableEq, Inhabited

def ErrCode.name : ErrCode → String
  | .syntax => "schema-syntax"
  | .invalid => "rule-invalid"
  | .tooLarge => "rule-too-large"
  | .numberTooLong => "number-too-long"

structure LoadError where
  code : ErrCode
  reason : String
  deriving Repr, Inhabited

/-- A step of loading: a result or the first error. -/
abbrev Load := Except LoadError

def invalid {α : Type} (reason : String) : Load α := .error ⟨.invalid, reason⟩
def tooLarge {α : Type} (reason : String) : Load α := .error ⟨.tooLarge, reason⟩

/-! ## Reserved words -/

/-- The words of the rule language. -/
def keywords : List String :=
  ["type", "fn", "pattern", "chars", "where", "is", "otherwise", "in", "by", "ok", "bad", "tag",
   "if", "then", "else", "and", "or", "not", "div", "mod", "has", "len"]

/-- The built-in classes. -/
def classNames : List String := ["digit", "upper", "lower", "alpha", "alnum"]

/--
A word that can't name a pattern, function, class, parameter or capture:
the words, `import`, and the built-in classes (rules.md §3.1).
-/
def reserved (w : String) : Bool := keywords.contains w || w == "import" || classNames.contains w

/-! ## Character sets -/

/-- A set of code points, as inclusive ranges. -/
abbrev CharSet := List (Nat × Nat)

def CharSet.mem (s : CharSet) (c : Char) : Bool := s.any fun (lo, hi) => lo ≤ c.toNat && c.toNat ≤ hi

/-- Whether two sets share a code point. -/
def CharSet.meets (s t : CharSet) : Bool :=
  s.any fun (a, b) => t.any fun (c, d) => a ≤ d && c ≤ b

/-- Whether every code point of `s` is in `t`. -/
def CharSet.within (s t : CharSet) : Bool :=
  -- `t` is a union of ranges; a range of `s` is inside it when each of its code
  -- points is. The sets here are small, so the ranges of `s` are split on `t`'s ends.
  s.all fun (a, b) =>
    let ends := (a :: b :: t.flatMap fun (c, d) => [c, d + 1]).filter fun x => a ≤ x && x ≤ b
    ends.all fun x => t.any fun (c, d) => c ≤ x && x ≤ d

def digitSet : CharSet := [(48, 57)]
def upperSet : CharSet := [(65, 90)]
def lowerSet : CharSet := [(97, 122)]

/-- A built-in class (ASCII). -/
def builtinClass? : String → Option CharSet
  | "digit" => some digitSet
  | "upper" => some upperSet
  | "lower" => some lowerSet
  | "alpha" => some (upperSet ++ lowerSet)
  | "alnum" => some (digitSet ++ upperSet ++ lowerSet)
  | _ => none

/-! ## Expressions -/

/-- A literal of a set or a default: a number (possibly negative) or a text. -/
inductive Lit where
  | num (n : Int)
  | str (s : String)
  deriving Repr, DecidableEq, Inhabited

inductive BinOp where
  | add | sub | mul | div | mod
  deriving Repr, DecidableEq, Inhabited

inductive CmpOp where
  | eq | ne | lt | le | gt | ge
  deriving Repr, DecidableEq, Inhabited

/-- An expression or condition, as written (grammar `expr`). -/
inductive Expr where
  | num (n : Nat)
  | str (s : String)
  | var (x : String)
  /-- `f(a, …)`; also `len(…)` and `has(…)`, whose arity is checked on load. -/
  | call (f : String) (args : List Expr)
  /-- `x ?? d` -/
  | dflt (x : String) (d : Lit)
  | paren (e : Expr)
  | neg (e : Expr)
  | bin (op : BinOp) (a b : Expr)
  | cmp (op : CmpOp) (a b : Expr)
  /-- `a in lo..hi` -/
  | range (a lo hi : Expr)
  /-- `a in { l, … }` -/
  | set (a : Expr) (ls : List Lit)
  | not (e : Expr)
  | and (a b : Expr)
  | or (a b : Expr)
  | ite (c a b : Expr)
  deriving Repr, Inhabited

/-! ## Patterns -/

/-- A pattern, as written (grammar `pattern`). -/
inductive Pat where
  /-- `"text"`, code point by code point; `""` is the empty text. -/
  | lit (s : String)
  /-- `"a".."f"`, the ends as written. -/
  | range (lo hi : String)
  /-- A class (built-in or defined) or a named pattern. -/
  | name (n : String)
  /-- `( p )` -/
  | group (p : Pat)
  /-- `p q …`, two or more. -/
  | seq (ps : List Pat)
  /-- `p | q | …`, two or more. -/
  | alt (ps : List Pat)
  | opt (p : Pat)
  | star (p : Pat)
  /-- `p*n` (`hi = some n`), `p*n..m` (`hi = some m`), `p*n..` (`hi = none`). -/
  | count (p : Pat) (lo : Nat) (hi : Option Nat)
  /-- `{x: p}` or `{x: p in lo..hi}`. -/
  | cap (x : String) (p : Pat) (range : Option (Expr × Expr))
  deriving Repr, Inhabited

/-! ## Conditions, binders, clauses -/

inductive CondBody where
  /-- `s is p` -/
  | is (x : String) (p : Pat)
  | expr (e : Expr)
  deriving Repr, Inhabited

structure Cond where
  body : CondBody
  msg : Option String
  deriving Repr, Inhabited

mutual
/-- `Tag` or `Tag(sub, …)`. -/
inductive Binder where
  | mk (tag : String) (subs : List Sub)
/-- `_`, a name, or a nested binder. -/
inductive Sub where
  | skip
  | name (x : String)
  | bind (b : Binder)
end

instance : Inhabited Binder := ⟨.mk "" []⟩

def Binder.tag : Binder → String
  | .mk t _ => t

def Binder.subs : Binder → List Sub
  | .mk _ ss => ss

inductive Clause where
  /-- `where Tag(…): cond, …` -/
  | case (b : Binder) (conds : List Cond)
  /-- `where tag is p [otherwise "…"]` -/
  | tag (p : Pat) (msg : Option String)
  deriving Inhabited

/-! ## Shapes (the core schema's types, as far as rules need them) -/

/-- A member of a record: `key: T`, `key?: T` (its type is the next kid), or `...Name`. -/
inductive Member where
  | field (key : String) (optional : Bool)
  | spread (name : String)
  deriving Repr, DecidableEq, Inhabited

/-- An alternative of a variant: `Tag T1 … Tn` (the next `n` kids), or `...Name`. -/
inductive Alt where
  | case (tag : String) (arity : Nat)
  | spread (name : String)
  deriving Repr, DecidableEq, Inhabited

/-- A type as written. -/
inductive Ty where
  | var (p : String)
  | ref (name : String) (args : List Ty)
  | record (closed : Bool) (members : List Member) (kids : List Ty)
  | variant (closed : Bool) (alts : List Alt) (kids : List Ty)
  /-- `( T )`: kept, since a rule stands only on a variant written directly. -/
  | paren (t : Ty)
  deriving Repr, Inhabited

/-- A variant's cases with their argument types. -/
def caseArgs : List Alt → List Ty → List (String × List Ty)
  | [], _ => []
  | .case t n :: as, ks => (t, ks.take n) :: caseArgs as (ks.drop n)
  | .spread _ :: as, ks => caseArgs as ks

/-! ## Definitions -/

/-- An item of a class: one character, a range, or a class. -/
inductive CItem where
  | char (s : String)
  | range (lo hi : String)
  | name (n : String)
  deriving Repr, Inhabited

/-- One example: one value of an `ok` or `bad` list (`ok A, B` gives two). -/
structure Example where
  ok : Bool
  value : Value
  deriving Inhabited

structure Rule where
  source : String
  clauses : List Clause
  examples : List Example
  deriving Inhabited

inductive Def where
  | cls (name : String) (items : List CItem)
  | pat (name : String) (body : Pat) (conds : List Cond)
  | fn (name : String) (params : List String) (body : Expr)
  | type (name : String) (params : List String) (body : Ty) (rule : Option Rule)
  | imp
  deriving Inhabited

end Haus.RuleLang
