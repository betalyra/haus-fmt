import Haus.ErrorCode
import Haus.RuleLang.Syntax

/-!
# A schema file as written: types, rules and imports together (core §14, rules.md §3)

What `Haus.Compiled.parse` returns and the compiled schema is built from.
Types, expressions and patterns are **flat**: an array of nodes in the order
in which they end, so that a node's parts stand before it and the whole is
the last node. Every pass over them is a loop over an array, never a
recursion as deep as a chain of operators is long (`rules.md` §7.6: a
binding reads and evaluates a chain of any length without recursing for
each), and an induction over them is an induction on an index.

Places (`Nat`) are offsets in characters from the start of the text, a byte
order mark included.
-/

namespace Haus.Compiled
open Haus

/-- An error of a schema: its code (spec §17), a message, and where: the file (by its number) and the offset in it. -/
structure Err where
  code : Code
  reason : String
  unit : Nat := 0
  off : Nat := 0
  /-- The definition it is in, by its place among those of its file, where that is known. -/
  defn : Option Nat := none
  deriving Repr, Inhabited

/-! ## Numbers of the rule language (rules.md §3.2) -/

/-- A number literal, possibly negated: `digits · 10^(-scale)`. `scale = 0` for one without a fraction. -/
structure Dec where
  neg : Bool := false
  digits : Nat
  scale : Nat := 0
  deriving Repr, DecidableEq, Inhabited, Hashable

/-- Whether a literal is written with a fraction (`0.25`, also `1.0`). -/
def Dec.frac (d : Dec) : Bool := d.scale != 0

/-- The integer of a literal without a fraction. -/
def Dec.int (d : Dec) : Int := if d.neg then -(d.digits : Int) else d.digits

/-! ## Expressions (rules.md §3.3 `expr`) -/

/-- A literal of a set or a default. -/
inductive ELit where
  | num (d : Dec)
  | str (s : String)
  deriving Repr, DecidableEq, Inhabited, Hashable

/-- A node of an expression; its parts are earlier nodes. -/
inductive ENode where
  | num (d : Dec)
  | str (s : String)
  | var (x : String)
  /-- `x ?? d` -/
  | dflt (x : String) (d : ELit)
  /-- `len(…)`, as written: one argument is checked on load. -/
  | len (args : Array Nat)
  /-- `has(…)`, as written. -/
  | has (args : Array Nat)
  | call (f : String) (args : Array Nat)
  | paren (a : Nat)
  /-- A unary minus whose operand isn't a number literal itself. -/
  | neg (a : Nat)
  | not (a : Nat)
  | bin (op : RuleLang.BinOp) (a b : Nat)
  | cmp (op : RuleLang.CmpOp) (a b : Nat)
  | range (a lo hi : Nat)
  | set (a : Nat) (ls : Array ELit)
  | and (a b : Nat)
  | or (a b : Nat)
  | ite (c a b : Nat)
  deriving Repr, Inhabited

/-- An expression: its nodes, the last one the whole. -/
abbrev Exp := Array ENode

/-! ## Patterns (rules.md §3.3 `pattern`) -/

inductive PNode where
  | lit (s : String)
  | range (lo hi : String)
  | name (n : String)
  | group (p : Nat)
  | seq (ps : Array Nat)
  | alt (ps : Array Nat)
  | opt (p : Nat)
  | star (p : Nat)
  /-- `p*n` (`hi = some n`), `p*n..m`, `p*n..` (`hi = none`). -/
  | count (p : Nat) (lo : Nat) (hi : Option Nat)
  | cap (x : String) (p : Nat) (range : Option (Exp × Exp))
  deriving Repr, Inhabited

abbrev Pat := Array PNode

/-! ## Rules -/

inductive CondBody where
  | is (x : String) (p : Pat)
  | expr (e : Exp)
  deriving Repr, Inhabited

structure Cond where
  body : CondBody
  msg : Option String
  off : Nat
  deriving Repr, Inhabited

mutual
/-- `Tag` or `Tag(sub, …)`; nested at most 128 deep, checked when it is read. -/
inductive Binder where
  | mk (tag : String) (subs : List Sub)
inductive Sub where
  | skip
  | name (x : String)
  | bind (b : Binder)
end

instance : Inhabited Binder := ⟨.mk "" []⟩
def Binder.tag : Binder → String | .mk t _ => t
def Binder.subs : Binder → List Sub | .mk _ ss => ss

inductive Clause where
  | case (b : Binder) (conds : Array Cond) (off : Nat)
  | tag (p : Pat) (msg : Option String) (off : Nat)
  deriving Inhabited

structure Example where
  ok : Bool
  value : Value
  off : Nat
  deriving Inhabited

structure Rule where
  source : String
  off : Nat
  clauses : Array Clause
  examples : Array Example
  deriving Inhabited

/-! ## Types -/

/-- `@name(…)`: its name, its place, and whether it is `@deprecated` as this version defines it. -/
structure Attr where
  name : String
  off : Nat
  deriving Repr, Inhabited

/-- A member of a record: a field, whose type is an earlier node, or `...Name`. -/
inductive Mem where
  | field (key : String) (optional : Bool) (ty : Nat) (deprecated : Bool)
  | spread (name : String) (off : Nat)
  deriving Repr, Inhabited

/-- An alternative of a variant: a case and its arguments' types, or `...Name`. -/
inductive Alt where
  | case (tag : String) (args : Array Nat) (deprecated : Bool)
  | spread (name : String) (off : Nat)
  deriving Repr, Inhabited

/-- A type expression; parentheses are none (core §14). -/
inductive TNode where
  | param (p : String) (off : Nat)
  /-- A name with its arguments, `Int` and `Array Int`. -/
  | app (name : String) (off : Nat) (args : Array Nat)
  | record (closed : Bool) (ms : Array Mem)
  | variant (closed : Bool) (as : Array Alt) (off : Nat)
  deriving Repr, Inhabited

/-! ## Definitions -/

inductive CItem where
  | char (s : String)
  | range (lo hi : String)
  | name (n : String)
  deriving Repr, Inhabited

structure TypeDef where
  name : String
  off : Nat
  params : Array String
  /-- The nodes of its type, the whole last. -/
  body : Array TNode
  /-- Whether the type is written directly, not in parentheses (rules.md §2.2). -/
  direct : Bool
  rule : Option Rule
  deprecated : Bool
  deriving Inhabited

inductive Def where
  | type (d : TypeDef)
  | chars (name : String) (off : Nat) (items : Array CItem)
  | fn (name : String) (off : Nat) (params : Array String) (body : Exp)
  | pat (name : String) (off : Nat) (body : Pat) (conds : Array Cond)
  deriving Inhabited

structure Import where
  module : String
  off : Nat
  names : Array (String × Nat)
  deriving Repr, Inhabited

/-- A schema file: its imports, its definitions in order, and every attribute this version doesn't define. -/
structure File where
  imports : Array Import := #[]
  defs : Array Def := #[]
  unknownAttrs : Array Attr := #[]
  deriving Inhabited

end Haus.Compiled
