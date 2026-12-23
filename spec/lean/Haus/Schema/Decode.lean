import Haus.Schema.Float
import Haus.Time.Check
import Haus.Uuid.Check
import Haus.Canonical

/-!
# The reference decoder and encoder (spec §15)

`decode env t v` decodes the value `v` with the type `t`: a `Typed` value or
the first error, with its place (`$.items[2].price`). `encode` writes a
decoded value back. Both follow §15 rule by rule.

Decoding recurses on the value, so it always terminates: references and
secrets are unfolded first (`whnf`), and every other step goes into a part
of the value. A reference that comes up again before any input is consumed
is an error (§9.9), so even a schema that §14 rejects (`type A = B`,
`type B = A`) can't make it loop.
-/

namespace Haus.Schema
open Haus

/--
A decoded value. What a binding's host type would hold: integers as
integers, floats as floats, records with the fields the type lists.
-/
inductive Typed where
  | int (n : Int)
  | float (k : FloatType) (x : Flt)
  /-- A `Decimal`: its normalized literal, scale and exponent included. -/
  | decimal (literal : String)
  | str (s : String)
  | bytes (bs : List UInt8)
  | time (k : Time.TimeType) (s : String)
  | uuid (s : String)
  /-- An `Any`: the value as parsed. -/
  | any (v : Value)
  /-- A `Secret`: a host type that hides what it holds. -/
  | secret (x : Typed)
  | arr (xs : List Typed)
  | map (fs : List (String × Typed))
  /-- The fields the type lists, in the order of the input. -/
  | record (fs : List (String × Typed))
  /-- A listed case of a variant, with its decoded arguments. -/
  | case (tag : String) (args : List Typed)
  /-- An unknown value: a tag an open variant doesn't list, with its arguments as parsed. -/
  | unknown (tag : String) (args : List Value)
  deriving Repr, Inhabited

/-- `x` inside `s` secrets. -/
def Typed.hide : Nat → Typed → Typed
  | 0, x => x
  | s + 1, x => .secret (hide s x)

/-! ## Encoding -/

/-- An integer's literal: `-` and its digits, so `-0` is written `0`. -/
def intLit (n : Int) : String := String.ofList (intText (n < 0) n.natAbs)

def encodeFloat (k : FloatType) : Flt → Value
  | .nan => .variant "NaN" []
  | .inf false => .variant "Infinity" []
  | .inf true => .variant "NegInfinity" []
  | x => .num (spell k x)

mutual
/-- **Encoding** (§15): the value a decoded value is written as. It needs no type. -/
def encode : Typed → Value
  | .int n => .num (intLit n)
  | .float k x => encodeFloat k x
  | .decimal l => .num l
  | .str s => .str s
  | .bytes bs => .bytes bs
  | .time k s => .variant k.name [.str s]
  | .uuid s => .variant "Uuid" [.str s]
  | .any v => v
  | .secret x => encode x
  | .arr xs => .arr (encodeList xs)
  | .map fs => .record (encodeFields fs)
  | .record fs => .record (encodeFields fs)
  | .case tag xs => .variant tag (encodeList xs)
  | .unknown tag vs => .variant tag vs

def encodeList : List Typed → List Value
  | [] => []
  | x :: xs => encode x :: encodeList xs

def encodeFields : List (String × Typed) → List (String × Value)
  | [] => []
  | (k, x) :: fs => (k, encode x) :: encodeFields fs
end

/-! ## Errors -/

/-- A step into a value: a record's field, an array's element, a variant's argument. -/
inductive Seg
  | key (k : String)
  | index (i : Nat)
  | arg (tag : String) (i : Nat)
  deriving Repr, DecidableEq

/--
An error: the place of the failing value, from the outside in, and why. The
code (spec §17) names the mistake; decoding and schema-based JSON
(`Haus.Json.SchemaBased`) give every error one.
-/
structure Error where
  path : List Seg
  reason : String
  code : Option Code := none
  deriving Repr

/-- One step of a place (§15, "General rules"). -/
def Seg.text : Seg → String
  | .key k => if Canonical.isIdent k then "." ++ k else "[" ++ String.ofList (Canonical.string k) ++ "]"
  | .index i => s!"[{i}]"
  | .arg _ i => s!"[{i}]"

/--
The place as §15 writes it: `$`, then `.key` for an identifier key and
`["…"]` for any other (the key as a canonical string), `[i]` for an item of
an array and for an argument of a variant (`$[0]` for `Date("2026-02-30")`).
The fields of a record case are steps from the case itself (`$.shape.r`).
-/
def Error.place (e : Error) : String :=
  e.path.foldl (fun s seg => s ++ seg.text) "$"

/-- An error from inside a part of the value. -/
def under {α : Type} (s : Seg) : Except Error α → Except Error α
  | .error e => .error { e with path := s :: e.path }
  | .ok x => .ok x

def fail {α : Type} (reason : String) (code : Option Code := none) : Except Error α := .error { path := [], reason, code }

/-- `fail` with a code (spec §17). -/
abbrev reject {α : Type} (code : Code) (reason : String) : Except Error α := fail reason (some code)

/-- The code of an error of `whnf`: a name that isn't defined, or a cycle of names. -/
def whnfCode (reason : String) : Code :=
  if reason.startsWith "unknown type" then .unknownType else .unguardedRecursion

/-! ## Unfolding references -/

/-- `Secret`s around a type: how many, and the type inside. -/
def peel : Ty → Nat × Ty
  | .secret t => let p := peel t; (p.1 + 1, p.2)
  | t => (0, t)

/--
Follows references and secrets to a type that consumes input: the number of
secrets on the way, and that type. A `Secret` guards nothing (§9.9). Out of
fuel means some reference came up twice, since `Env.fuel` is one more than
the number of names.
-/
def whnf (env : Env) : Nat → Ty → Except String (Nat × Ty)
  | fuel, t =>
    match peel t with
    | (s, .ref n) =>
      match fuel with
      | 0 => .error s!"type {msgText n} refers to itself without a record, array or variant in between"
      | fuel + 1 =>
        match env.lookup n with
        | some t => (whnf env fuel t).map fun (s', c) => (s + s', c)
        | none => .error s!"unknown type {msgText n}"
    | r => .ok r

/-- The field of a record type with this key. -/
def fieldOf? (fields : List Field) (k : String) : Option Field := fields.find? (·.key == k)

/--
The record a type is, through references (not through `Secret`): `{ … }`
itself, or a name (an alias, or an applied generic's instance) whose chain of
definitions ends in one. `fuel` bounds the chain; a cycle of names is none.
-/
def recordOf? (env : Env) : Nat → Ty → Option (Bool × List Field)
  | _, .record closed fields => some (closed, fields)
  | f + 1, .ref n =>
    match env.lookup n with
    | some t => recordOf? env f t
    | none => none
  | _, _ => none

/--
**Record cases** (§15): a case with one argument whose type is a record is a
record case, however the record is written. `Tag T` (`Case.named`) is the
record case of `T`'s record when there is one, else a case of one positional
argument. The other cases are what they are written as.
-/
def Case.resolve (env : Env) : Case → Case
  | .named tag t =>
    match recordOf? env env.fuel t with
    | some (cl, fields) => .record tag cl fields
    | none => .positional tag [t]
  | c => c

/--
The case of a variant type with this tag, resolved (`Case.resolve`): found by
lookup, never by trying cases (§9.8).
-/
def caseOf? (env : Env) (cases : List Case) (tag : String) : Option Case :=
  (cases.find? (·.tag == tag)).map (Case.resolve env)

/-- A field without `?` that the record doesn't have. -/
def missing? (fields : List Field) (fs : List (String × Value)) : Option String :=
  (fields.find? fun f => !f.optional && !fs.any (·.1 == f.key)).map (·.key)

/-- The error for a value a `Secret` doesn't accept: its type, nothing of the value. -/
def secretError (c : Ty) : Error :=
  { path := [], reason := s!"not a valid {c.name} (in a Secret, so the value is not shown)", code := some .invalidSecret }

/--
The result inside `s` secrets. An error inside one names its place and the
type, never the value or any part of it (§15, "Secrets").
-/
def hidden (s : Nat) (c : Ty) (r : Except Error Typed) : Except Error Typed :=
  match s, r with
  | 0, r => r
  | _, .ok x => .ok (Typed.hide s x)
  | _, .error _ => .error (secretError c)

/-- The float a tag stands for: `NaN`, `Infinity`, `NegInfinity`. -/
def floatTag? : String → Option Flt
  | "NaN" => some .nan
  | "Infinity" => some (.inf false)
  | "NegInfinity" => some (.inf true)
  | _ => none

/--
A whole number by spelling (§15): digits with an optional `-`, no fraction,
no exponent. `-0` is 0. Normalized literals have no leading zeros.
-/
def wholeDigits (ds : Text) : Bool := ds != [] && ds.all isDigit && (ds.head? != some '0' || ds == ['0'])

def wholeLit : Text → Option Int
  | '-' :: ds => if wholeDigits ds then some (-(digitsValue 10 ds : Int)) else none
  | ds => if wholeDigits ds then some (digitsValue 10 ds : Int) else none

/-! ## Decoding -/

mutual
/-- **Decoding** (§15): the value `v` with the type `t`. -/
def decode (env : Env) (t : Ty) (v : Value) : Except Error Typed :=
  match whnf env env.fuel t with
  | .error r => reject (whnfCode r) r
  | .ok (s, c) => hidden s c <|
    match c, v with
    | .string, .str x => .ok (.str x)
    | .bytes, .bytes bs => .ok (.bytes bs)
    | .int k, .num a =>
      match wholeLit a.toList with
      | some n => if k.inRange n then .ok (.int n) else reject .outOfRange s!"out of range for {k.name}"
      | none => reject .notAnInteger s!"expected {k.name}: a whole number, without a fraction or an exponent"
    | .float k, .num a =>
      match roundLit k a with
      | some x => .ok (.float k x)
      | none => reject .outOfRange s!"too large for {k.name}"
    | .float k, .variant tag [] =>
      match floatTag? tag with
      | some x => .ok (.float k x)
      | none => reject .typeMismatch s!"expected {k.name}"
    | .decimal, .num a => .ok (.decimal a)
    | .any, v => .ok (.any v)
    | .time k, .variant tag [.str x] =>
      if tag == k.name && Time.check k x.toList then .ok (.time k x)
      -- Text the std/time rule rejects: at the string, `Date("…")`'s argument.
      else if tag == k.name then under (.arg tag 0) (reject .invalidTime s!"not a valid {k.name}")
      else reject .typeMismatch s!"expected {k.name}"
    | .uuid, .variant tag args =>
      if tag != "Uuid" then reject .unknownTag s!"unknown tag {msgText tag}"
      else match args with
      | [.str x] =>
        if Uuid.check x then .ok (.uuid x)
        else reject .ruleRejected "not a UUID: 8-4-4-4-12 lowercase hexadecimal digits"
      | [_] => under (.arg tag 0) (reject .typeMismatch "expected String")
      | _ => reject .wrongPayload "Uuid takes 1 argument"
    | .array t, .arr xs => (decodeItems env t 0 xs).map .arr
    | .map t, .record fs => (decodeEntries env t fs).map .map
    | .record closed fields, .record fs =>
      match missing? fields fs with
      | some k => reject .missingField s!"missing field {msgText k}"
      | none => (decodeFields env closed fields fs).map .record
    | .variant closed cases, .variant tag args =>
      match caseOf? env cases tag, args with
      | some (.bare _), [] => .ok (.case tag [])
      -- One argument that is a record: anything else, `Circle(1.5)` too, is the wrong payload.
      -- Its fields are steps from the case itself, without a step for the payload (§15).
      | some (.record _ cl fields), [.record fs] =>
        (decode env (.record cl fields) (.record fs)).map fun x => .case tag [x]
      | some (.positional _ ts), args =>
        if args.length = ts.length then (decodeArgs env tag 0 ts args).map (.case tag)
        else reject .wrongPayload s!"{msgText tag} takes {ts.length} arguments"
      | some (.bare _), _ => reject .wrongPayload s!"{msgText tag} takes no arguments"
      | some (.record _ _ _), _ => reject .wrongPayload s!"{msgText tag} takes one argument, a record"
      -- `caseOf?` resolves every `Tag T` to one of the forms above.
      | some (.named _ _), _ => reject .wrongPayload s!"{msgText tag} takes one argument"
      | none, args => if closed then reject .unknownTag s!"unknown tag {msgText tag}" else .ok (.unknown tag args)
    | c, _ => reject .typeMismatch s!"expected {c.name}"

def decodeItems (env : Env) (t : Ty) (i : Nat) : List Value → Except Error (List Typed)
  | [] => .ok []
  | x :: xs => do
    let y ← under (.index i) (decode env t x)
    let ys ← decodeItems env t (i + 1) xs
    return y :: ys

def decodeEntries (env : Env) (t : Ty) : List (String × Value) → Except Error (List (String × Typed))
  | [] => .ok []
  | (k, x) :: fs => do
    let y ← under (.key k) (decode env t x)
    let ys ← decodeEntries env t fs
    return (k, y) :: ys

/-- A record's fields: each one the type lists, decoded; the others ignored, or an error if closed. -/
def decodeFields (env : Env) (closed : Bool) (fields : List Field) :
    List (String × Value) → Except Error (List (String × Typed))
  | [] => .ok []
  | (k, x) :: fs =>
    match fieldOf? fields k with
    | some f => do
      let y ← under (.key k) (decode env f.ty x)
      let ys ← decodeFields env closed fields fs
      return (k, y) :: ys
    | none =>
      if closed then .error { path := [.key k], reason := "not a field of this closed record", code := some .unknownField }
      else decodeFields env closed fields fs

def decodeArgs (env : Env) (tag : String) (i : Nat) : List Ty → List Value → Except Error (List Typed)
  | t :: ts, x :: xs => do
    let y ← under (.arg tag i) (decode env t x)
    let ys ← decodeArgs env tag (i + 1) ts xs
    return y :: ys
  | _, _ => .ok []
end

/--
**A stream** (§6, §15): each item decoded with the type, in order; the first
error, its place starting with the item's index (`$[3].price`,
`decodeStream_error`).
-/
def decodeStream (env : Env) (t : Ty) (items : List Value) : Except Error (List Typed) :=
  decodeItems env t 0 items

/-- The schema's attributes are not read: decoding is the same without them (§15). -/
theorem Schema.decode_erase (s : Schema) : decode s.erase.env = decode s.env := rfl

end Haus.Schema
