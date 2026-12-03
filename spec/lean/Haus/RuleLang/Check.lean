import Haus.RuleLang.Load

/-!
# Checking a value (draft, "Checking a value")

For a value of a rule type, after its shape: the clause's names are bound
to the arguments, and its conditions are checked in source order. An
`s is p` is one unit at its place: **length first** (a text longer than
the pattern's bound is rejected before matching, with the fixed message
"longer than N characters"), then the **match** (one pass, `Auto.run`),
then, still inside the `is` and in post-order, each capture's range and
each named pattern's conditions, for the parts that took part in the
match. The first condition that fails gives the message: its own
`otherwise`, or the `is` condition's for a failed match, capture range or
a named pattern's condition without its own, or a fixed text.

`checkCase` returns `none` when the value is accepted, or the message;
`checkTag` does the same for a value without payload and its tag clause.
-/

namespace Haus.RuleLang
open Haus

/-! The fixed texts of a condition without `otherwise` (draft, "Conditions"). -/

def noMatch : String := "does not match"
def outOfRange : String := "a capture is out of its range"
def doesNotHold : String := "a condition does not hold"

/-- Whether the capture or marker `k` took part in the match. -/
def tookPart (caps : Caps) (k : Nat) : Bool := (caps.getD (2 * k) none).isSome

/-- A capture's value: the text it matched (an integer for an integer capture), or absent. -/
def capVal (w : List Char) (caps : Caps) (c : CapInfo) : Val :=
  match caps.getD (2 * c.tag) none, caps.getD (2 * c.tag + 1) none with
  | some o, some e =>
    let s := (w.drop o).take (e - o)
    if c.int then .int (digitsValue 10 s) else .text (String.ofList s)
  | _, _ => .absent

/--
The checks after the match, in post-order: the first that fails gives its
message, else the `is` condition's (`msg`), else a fixed text.
-/
def postChecks (R : Rules) (w : List Char) (caps : Caps) (msg : Option String) : List PostCheck → Option String
  | [] => none
  | .range k lo hi :: rest =>
    if tookPart caps k then
      match capVal w caps ⟨"", k, true⟩ with
      | .int v => if lo ≤ v && v ≤ hi then postChecks R w caps msg rest else some (msg.getD outOfRange)
      | _ => some (msg.getD outOfRange)
    else postChecks R w caps msg rest
  | .conds k scope cs :: rest =>
    if tookPart caps k then
      let env := scope.map fun c => (c.name, capVal w caps c)
      match cs.find? fun (e, _) => !(evalExpr R.fns R.fuel env e).isTrue with
      | some (_, m) => some (m.getD (msg.getD doesNotHold))
      | none => postChecks R w caps msg rest
    else postChecks R w caps msg rest

/-- `s is p`: the captures it adds to the names, or the message it rejects with. -/
def runIs (R : Rules) (env : List (String × Val)) (c : IsC) : Except String (List (String × Val)) :=
  match env.lookup c.arg with
  | some (.text s) =>
    let w := s.toList
    match c.bound with
    | some n => if w.length > n then .error s!"longer than {n} characters" else matchIt w
    | none => matchIt w
  | _ => .error (c.msg.getD noMatch)
where
  matchIt (w : List Char) : Except String (List (String × Val)) :=
    match c.auto.run c.tags w with
    | none => .error (c.msg.getD noMatch)
    | some caps =>
      match postChecks R w caps c.msg c.checks with
      | some m => .error m
      | none => .ok (env ++ c.caps.map fun ci => (ci.name, capVal w caps ci))

/-- A clause's conditions, in order. -/
def runConds (R : Rules) : List (String × Val) → List CCond → Option String
  | _, [] => none
  | env, .expr e m :: rest =>
    if (evalExpr R.fns R.fuel env e).isTrue then runConds R env rest else some (m.getD doesNotHold)
  | env, .is c :: rest =>
    match runIs R env c with
    | .ok env' => runConds R env' rest
    | .error m => some m

/-- The names a binder binds to the arguments (scalars only: nested binders take no string). -/
def bindArgs : List Sub → List Val → List (String × Val)
  | .name x :: ss, v :: vs => (x, v) :: bindArgs ss vs
  | _ :: ss, _ :: vs => bindArgs ss vs
  | _, _ => []

/--
A tag clause (rules.md §4.3): the tag is checked as `s is p` checks a
string, without length first: the match, then the capture ranges and the
named patterns' conditions of the parts that took part, with the messages
of an `is` (§9.3).
-/
def runTag (R : Rules) (c : IsC) (tag : String) : Option String :=
  match runIs.matchIt R [] c tag.toList with
  | .ok _ => none
  | .error m => some m

/--
**Checking `TYPE(args)`**: the case whose tag is the type's name, with every
clause on that case applied. A tag pattern accepts tags without a payload,
so it rejects a case with arguments (draft: `CHF(1)` is `rule-rejected`).
-/
def checkCase (R : Rules) (type : String) (args : List Val) : Option String :=
  match R.types.find? (·.name == type) with
  | none => some "not a type of these rules"
  | some t =>
    match t.tagRule with
    | some c =>
      if !args.isEmpty then some (c.msg.getD noMatch)
      else match runTag R c type with
        | some m => some m
        | none => clauses t
    | none => clauses t
where
  clauses (t : CType) : Option String :=
    match t.cases.find? (·.1.tag == type) with
    | some (b, conds) => runConds R (bindArgs b.subs args) conds
    | none => none

/--
**Checking the value without payload whose tag is `tag`** against `type`'s
tag clause only (rules.md Appendix A, `@TYPE` lines): as §9 checks it, the
pattern, then its capture ranges and named patterns' conditions, without
length first. A type without a tag clause accepts every tag.
-/
def checkTag (R : Rules) (type : String) (tag : String) : Option String :=
  match R.types.find? (·.name == type) with
  | none => some "not a type of these rules"
  | some t =>
    match t.tagRule with
    | some c => runTag R c tag
    | none => none

end Haus.RuleLang
