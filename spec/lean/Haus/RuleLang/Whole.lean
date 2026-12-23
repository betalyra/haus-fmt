import Haus.RuleLang.Check
import Haus.SchemaFile.Instances

/-!
# Whole values (rules.md Appendix A, "Whole values"; §9.1, §9.5)

A value of any type of a rules file, decoded as a schema binding decodes it:
the file's types resolved as a schema file's are (`Haus.SchemaFile`), the
text read as one document (`Parser.parseDocument`, default limits), and the
value decoded with the type, the rule of every part checked when the part is
decoded, inside out, and the type's own rule last (§9.1). The first error a
decoder stopping at its first error reports is the answer (`checkWhole`).

The decoder (`decodeR`) is the reference decoder `Haus.Schema.decode`, case
for case, with one addition: a named type with a rule checks its rule on the
value its body decoded (`Layer.rule`). A rejection is a `Failure.rule` at the
type's place (§9.5); inside a `Secret` it is `invalid-secret`, as every
error there is. Codecs don't exist here.

A rule sees the decoded value (§2.3): a float as its value, a `Decimal` as
its exact number, an `Int` or `UInt64` as its integer (`Num`); a nested
binder's argument as its case and arguments (`Arg.case`).

The runner resolves no import (Appendix A): the file's types are its own,
and a type that names any other is `unknown-type`, as in a schema file
without its imports.
-/

namespace Haus.RuleLang
open Haus

/-! ## A rules file's types as a schema file's -/

/-- Record members as a schema file has them: a spread `...Name` is a member and the kid `Name`. -/
def membersTm : List Member → List SchemaFile.Tm → List SchemaFile.Member × List SchemaFile.Tm
  | [], _ => ([], [])
  | .field k o :: ms, t :: ks => let (a, b) := membersTm ms ks; (.field k o :: a, t :: b)
  | .field _ _ :: _, [] => ([], [])
  | .spread n :: ms, ks => let (a, b) := membersTm ms ks; (.spread :: a, .ref n [] :: b)

/-- Variant alternatives as a schema file has them: a spread `...Name` is an alternative and the kid `Name`. -/
def altsTm : List Alt → List SchemaFile.Tm → List SchemaFile.Alt × List SchemaFile.Tm
  | [], _ => ([], [])
  | .case tag n :: as, ks => let (a, b) := altsTm as (ks.drop n); (.case tag n :: a, ks.take n ++ b)
  | .spread n :: as, ks => let (a, b) := altsTm as ks; (.spread :: a, .ref n [] :: b)

mutual
/-- A type as a schema file writes it; parentheses are only grouping there. -/
def tyTm : Ty → SchemaFile.Tm
  | .var p => .var p
  | .ref n as => .ref n (tysTm as)
  | .paren t => tyTm t
  | .record c ms ks => let (ms', ks') := membersTm ms (tysTm ks); .node (.record c ms') ks'
  | .variant c as ks => let (as', ks') := altsTm as (tysTm ks); .node (.variant c as') ks'

def tysTm : List Ty → List SchemaFile.Tm
  | [] => []
  | t :: ts => tyTm t :: tysTm ts
end

/-- The type definitions of a rules file as a schema file's (`type E = Stream T` a stream). -/
def schemaDefs (ds : List Def) : List SchemaFile.Def :=
  ds.filterMap fun
    | .type n ps (.ref "Stream" [t]) _ => some { name := n, params := ps, body := tyTm t, stream := true }
    | .type n ps body _ => some { name := n, params := ps, body := tyTm body }
    | _ => none

/--
The environment decoding reads, from a rules file's definitions: what
`Haus.SchemaFile.load` does after parsing (declared, checked, instances
resolved, guarded recursion), with no import.
-/
def shapeEnv (ds : List Def) : SchemaFile.C Schema.Env := do
  let F ← SchemaFile.declare { imports := [], defs := schemaDefs ds }
  SchemaFile.check F
  let S ← F.instancesC F.roots
  let env ← F.envOf S
  SchemaFile.closedEnv env
  SchemaFile.guarded env
  SchemaFile.guarded (← F.envOf (← F.instancesC F.templates))
  return env

/-! ## What a rule sees -/

open Schema in
/-- A float's value: exact when finite (`m · 2^q`), `-0` as 0. -/
def Num.ofFlt : Flt → Num
  | .nan => .nan
  | .inf neg => .inf neg
  | .fin neg m q =>
    let n : Int := if neg then -(m : Int) else m
    if 0 ≤ q then .rat (n * 2 ^ q.toNat) 1 else .rat n (2 ^ (-q).toNat)

/-- A `Decimal`'s exact value, from its normalized literal (`19.90` and `19.9` are one number). -/
def Num.ofDecimal (lit : String) : Num :=
  match Schema.decimal? lit.toList with
  | some (neg, m, e) =>
    let (a, b) := Schema.fraction m e
    .rat (if neg then -(a : Int) else a) b
  | none => .rat 0 1

open Schema in
/--
A decoded argument as a binder sees it, by its type: a text, bytes by their
length, an integer of a type up to 32 bits (and `Int64`) as an integer, the
compared-only numbers as `Num`, a case of a one-case variant (a nested
binder's) as its arguments. Anything else only `_` skips.
-/
def toArg (env : Schema.Env) : Nat → Schema.Ty → Typed → Arg
  | 0, _, _ => .val .other
  | n + 1, t, x =>
    match x with
    | .str s => .val (.text s)
    | .bytes bs => .val (.bytes bs.length)
    | .int k =>
      match t with
      | .int .int | .int (.unsigned 64) => .val (.num (.rat k 1))
      | _ => .val (.int k)
    | .float _ f => .val (.num (Num.ofFlt f))
    | .decimal l => .val (.num (Num.ofDecimal l))
    | .case tag xs =>
      match whnf env env.fuel t with
      | .ok (0, .variant _ cases) =>
        match caseOf? env cases tag with
        | some (.positional _ ts) => .case ((ts.zip xs).map fun (u, y) => toArg env n u y)
        | _ => .case (xs.map fun _ => .val .other)
      | _ => .case (xs.map fun _ => .val .other)
    | _ => .val .other

open Schema in
/--
The rule of the type `n` on the value its body decoded: the tag clause, if
any (an unknown value of an open variant too), then the clause of the
value's case (§9.1). A value of a record case has one argument, which only
`_` skips.
-/
def ruleOf (R : Rules) (env : Schema.Env) (n : String) : Typed → Option String
  | .case tag xs =>
    let ts : List Schema.Ty := match env.lookup n with
      | some (.variant _ cases) =>
        match caseOf? env cases tag with
        | some (.positional _ ts) => ts
        | _ => []
      | _ => []
    let args := if ts.length == xs.length then (ts.zip xs).map fun (t, x) => toArg env R.fuel t x
      else xs.map fun _ => .val .other
    checkValue R n tag args
  | .unknown tag vs => checkValue R n tag (vs.map fun _ => .val .other)
  | _ => none

/-- Whether the type `n` of the file has a rule. -/
def hasRule (R : Rules) (n : String) : Bool :=
  (R.types.find? (·.name == n)).any fun t => t.tagRule.isSome || !t.cases.isEmpty

/-! ## Decoding with rules -/

open Schema

/-- An error of decoding with rules: the decoder's, or a rule's rejection at a place, with the type whose rule it is. -/
inductive Failure where
  | shape (e : Error)
  | rule (path : List Seg) (type : String) (message : String)
  deriving Inhabited

/-- An error from inside a part of the value. -/
def underR {α : Type} (s : Seg) : Except Failure α → Except Failure α
  | .error (.shape e) => .error (.shape { e with path := s :: e.path })
  | .error (.rule p n m) => .error (.rule (s :: p) n m)
  | .ok x => .ok x

/-- `reject`, as a `Failure`. -/
def rejectR {α : Type} (code : Code) (reason : String) : Except Failure α := .error (.shape { path := [], reason, code := some code })

/-- What a decoder passes on its way through names to a type that consumes input: a `Secret`, or a named type with a rule. -/
inductive Layer where
  | secret
  | rule (n : String)

/--
`Schema.whnf`, keeping the layers it passes, outermost first: the secrets,
and each named type with a rule (`ruled`).
-/
def unfold (env : Schema.Env) (ruled : String → Bool) : Nat → Schema.Ty → Except String (List Layer × Schema.Ty)
  | fuel, t =>
    match peel t with
    | (s, .ref n) =>
      match fuel with
      | 0 => .error s!"type {msgText n} refers to itself without a record, array or variant in between"
      | fuel + 1 =>
        match env.lookup n with
        | some u => (unfold env ruled fuel u).map fun (ls, c) =>
            (List.replicate s .secret ++ (if ruled n then [Layer.rule n] else []) ++ ls, c)
        | none => .error s!"unknown type {msgText n}"
    | (s, c) => .ok (List.replicate s .secret, c)

/--
The layers around a value decoded with the type `c`, innermost first: a rule
checks the value (`rule-rejected` at this place, §9.5); a `Secret` hides it,
and any error inside it is `invalid-secret` (as `Schema.hidden`).
-/
def applyLayers (check : String → Typed → Option String) (c : Schema.Ty) : List Layer → Except Failure Typed → Except Failure Typed
  | [], r => r
  | .secret :: ls, r =>
    match applyLayers check c ls r with
    | .ok x => .ok (.secret x)
    | .error _ => .error (.shape (secretError c))
  | .rule n :: ls, r =>
    match applyLayers check c ls r with
    | .ok x => match check n x with
      | some m => .error (.rule [] n m)
      | none => .ok x
    | e => e

mutual
/-- **Decoding with rules**: `Schema.decode`, each named type with a rule checking it on what its body decoded. -/
def decodeR (env : Schema.Env) (ruled : String → Bool) (check : String → Typed → Option String) (t : Schema.Ty) (v : Value) :
    Except Failure Typed :=
  match unfold env ruled env.fuel t with
  | .error r => rejectR (whnfCode r) r
  | .ok (ls, c) => applyLayers check c ls <|
    match c, v with
    | .string, .str x => .ok (.str x)
    | .bytes, .bytes bs => .ok (.bytes bs)
    | .int k, .num a =>
      match Schema.wholeLit a.toList with
      | some n => if k.inRange n then .ok (.int n) else rejectR .outOfRange s!"out of range for {k.name}"
      | none => rejectR .notAnInteger s!"expected {k.name}: a whole number, without a fraction or an exponent"
    | .float k, .num a =>
      match roundLit k a with
      | some x => .ok (.float k x)
      | none => rejectR .outOfRange s!"too large for {k.name}"
    | .float k, .variant tag [] =>
      match floatTag? tag with
      | some x => .ok (.float k x)
      | none => rejectR .typeMismatch s!"expected {k.name}"
    | .decimal, .num a => .ok (.decimal a)
    | .any, v => .ok (.any v)
    | .time k, .variant tag [.str x] =>
      if tag == k.name && Time.check k x.toList then .ok (.time k x)
      else if tag == k.name then underR (.arg tag 0) (rejectR .invalidTime s!"not a valid {k.name}")
      else rejectR .typeMismatch s!"expected {k.name}"
    | .uuid, .variant tag args =>
      if tag != "Uuid" then rejectR .unknownTag s!"unknown tag {msgText tag}"
      else match args with
      | [.str x] =>
        if Uuid.check x then .ok (.uuid x)
        else rejectR .ruleRejected "not a UUID: 8-4-4-4-12 lowercase hexadecimal digits"
      | [_] => underR (.arg tag 0) (rejectR .typeMismatch "expected String")
      | _ => rejectR .wrongPayload "Uuid takes 1 argument"
    | .array t, .arr xs => (decodeItemsR env ruled check t 0 xs).map .arr
    | .map t, .record fs => (decodeEntriesR env ruled check t fs).map .map
    | .record closed fields, .record fs =>
      match missing? fields fs with
      | some k => rejectR .missingField s!"missing field {msgText k}"
      | none => (decodeFieldsR env ruled check closed fields fs).map .record
    | .variant closed cases, .variant tag args =>
      match caseOf? env cases tag, args with
      | some (.bare _), [] => .ok (.case tag [])
      | some (.record _ cl fields), [.record fs] =>
        (decodeR env ruled check (.record cl fields) (.record fs)).map fun x => .case tag [x]
      | some (.positional _ ts), args =>
        if args.length = ts.length then (decodeArgsR env ruled check tag 0 ts args).map (.case tag)
        else rejectR .wrongPayload s!"{msgText tag} takes {ts.length} arguments"
      | some (.bare _), _ => rejectR .wrongPayload s!"{msgText tag} takes no arguments"
      | some (.record _ _ _), _ => rejectR .wrongPayload s!"{msgText tag} takes one argument, a record"
      | some (.named _ _), _ => rejectR .wrongPayload s!"{msgText tag} takes one argument"
      | none, args => if closed then rejectR .unknownTag s!"unknown tag {msgText tag}" else .ok (.unknown tag args)
    | c, _ => rejectR .typeMismatch s!"expected {c.name}"

def decodeItemsR (env : Schema.Env) (ruled : String → Bool) (check : String → Typed → Option String) (t : Schema.Ty) (i : Nat) :
    List Value → Except Failure (List Typed)
  | [] => .ok []
  | x :: xs => do
    let y ← underR (.index i) (decodeR env ruled check t x)
    let ys ← decodeItemsR env ruled check t (i + 1) xs
    return y :: ys

def decodeEntriesR (env : Schema.Env) (ruled : String → Bool) (check : String → Typed → Option String) (t : Schema.Ty) :
    List (String × Value) → Except Failure (List (String × Typed))
  | [] => .ok []
  | (k, x) :: fs => do
    let y ← underR (.key k) (decodeR env ruled check t x)
    let ys ← decodeEntriesR env ruled check t fs
    return (k, y) :: ys

def decodeFieldsR (env : Schema.Env) (ruled : String → Bool) (check : String → Typed → Option String) (closed : Bool)
    (fields : List Field) : List (String × Value) → Except Failure (List (String × Typed))
  | [] => .ok []
  | (k, x) :: fs =>
    match fieldOf? fields k with
    | some f => do
      let y ← underR (.key k) (decodeR env ruled check f.ty x)
      let ys ← decodeFieldsR env ruled check closed fields fs
      return (k, y) :: ys
    | none =>
      if closed then .error (.shape { path := [.key k], reason := "not a field of this closed record", code := some .unknownField })
      else decodeFieldsR env ruled check closed fields fs

def decodeArgsR (env : Schema.Env) (ruled : String → Bool) (check : String → Typed → Option String) (tag : String) (i : Nat) :
    List Schema.Ty → List Value → Except Failure (List Typed)
  | t :: ts, x :: xs => do
    let y ← underR (.arg tag i) (decodeR env ruled check t x)
    let ys ← decodeArgsR env ruled check tag (i + 1) ts xs
    return y :: ys
  | _, _ => .ok []
end

/-! ## The answer of an `=TYPE` line -/

/-- What an `=TYPE HEX` line gives (Appendix A): the first error, or none. -/
inductive Whole where
  /-- The value decodes, every rule included. -/
  | ok
  /-- The type's own rule rejects it, at `$`, with this message. -/
  | no (message : String)
  /-- The rule of a part (or of a type the type names, at `$`) rejects it, at this place. -/
  | at (place : String) (message : String)
  /-- Any other error, by its code. -/
  | err (code : String)
  deriving Repr, DecidableEq, Inhabited

/-- The value `v` decoded with the type `type` in the environment `env`, every rule of `R` included. -/
def decodeWhole (R : Rules) (env : Schema.Env) (type : String) (v : Value) : Whole :=
  match decodeR env (hasRule R) (ruleOf R env) (.ref type) v with
  | .ok _ => .ok
  | .error (.shape e) => .err ((e.code.map Code.name).getD "type-mismatch")
  | .error (.rule [] n m) => if n == type then .no m else .at "$" m
  | .error (.rule p _ m) => .at ({ path := p, reason := "" } : Error).place m

/--
**A whole value**: the text `text` read as one haus document and decoded
with the type `type` of the rules file whose definitions are `ds` and whose
rules are `R` (rules.md Appendix A, "Whole values").
-/
def checkWhole (R : Rules) (ds : List Def) (type : String) (text : String) : Whole :=
  match shapeEnv ds with
  | .error e => .err e.code.name
  | .ok env =>
    match Parser.parseDocument {} text.toList with
    | .error e => .err e.code.name
    | .ok v => decodeWhole R env type v

/-- A value already read, decoded as `checkWhole` decodes its text: a rule's example, say. -/
def checkValueWhole (R : Rules) (ds : List Def) (type : String) (v : Value) : Whole :=
  match shapeEnv ds with
  | .error e => .err e.code.name
  | .ok env => decodeWhole R env type v

end Haus.RuleLang
