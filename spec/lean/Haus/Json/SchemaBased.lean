import Haus.Json.SelfDescribing
import Haus.Schema.Listed

/-!
# Schema-based JSON (spec §16.3)

`toJson env t x` writes a decoded value (§15) of the type `t` as the JSON a
JSON consumer expects; `fromJson env t j` reads it back. Both follow the
table of §16.3 row by row.

**`null`.** A `Maybe a` writes `None` as `null` and `Some(x)` as the JSON of
`x` when `a`'s JSON can't be `null`; otherwise it uses the tagged form. The
`Maybe`s a value passes through form a chain (`maybeChain`): each one's
argument, through named types and `Secret`s, is the next, until a type that
isn't a `Maybe`, or until the chain comes round to a `Maybe` it has passed
(`type T = Maybe T`), which uses the tagged form (§16.3). A `Maybe` is
identified by the definition it is written in (`origin`) and its type, so
with `type D = Maybe T` the `Maybe` of `D` is not the one of `T`. Going back from
there, every other `Maybe` uses `null` (`chainNull`). The chain is followed
for at most `nullFuel` steps, the number of types in the environment and in
`t`; from `env.fuel` steps on, the result is the same (`Haus.Json.NullFuel`).
Whatever `chainNull` computes, `usesNull` writes `null` only where the inner
JSON can't be `null`, so the round trip doesn't depend on it.

**`Bool`** is the prelude's only (§16.3): a type that is the name `Bool`
(through named types and `Secret`s) whose definition is `closed < False |
True >`. A schema's own `closed < False | True >` is a closed enum.
**`Maybe`** is the prelude's only, by name too (`preludeMaybe`): a schema's
own `closed < None | Some a >` is a variant like any other.

**Record cases** (§15): a case with one argument whose type is a record
writes the record's fields beside `_tag`, however the record is written:
`caseOf?` resolves `Tag T` (`Case.named`) to the record case when `T` is a
record through names (`Case.resolve`). A type parameter is applied as a
positional argument, so `Ok a` writes `value` even where `a` is a record.
`Haus.Json.RecordCases` proves that naming a record changes nothing.

**`Any`** is its self-describing form (§16.2) without the envelope, and so
are an unknown value's arguments, in `_args`; the self-describing value is
read as it is inside schema-based JSON, raw DEL, C1 and bidi controls
accepted.

**Errors.** A record payload with a field named `_tag` or `_args` has no
schema-based form (§16.3, `hasReservedField`): writing it is an error, and
so is reading with such a case. Errors
inside a `Secret` show nothing of the value, as when decoding (§15). Every
error has a code (spec §17): the JSON category's for the form of the JSON
(`missing-member`, `invalid-base64`, …), the decoder's where reading decodes
(`out-of-range`, `missing-field`, …).

**Reading strictly.** Where §16.3 leaves a choice, the reader is strict: an
integer string is spelled like a JSON integer (`-?(0|[1-9][0-9]*)`), a
`Decimal` string is a JSON number, a payload without a record accepts no
members but `_tag` and `value`/`values`, and base64 must be canonical. An
unlisted tag in an open variant reads as an unknown value: without other
members as bare, with only `_args` (not empty) as self-describing values,
otherwise its other members as a record payload, by the import (§16.1): so a
newer writer's `{"_tag": "Run", "args": [1, 2]}` is `Run { args: [1, 2] }`.
-/

namespace Haus.Schema
open Haus

/-! ## Which types write `null` -/

mutual
/-- The number of type nodes in a type. -/
def Ty.size : Ty → Nat
  | .secret t => t.size + 1
  | .array t => t.size + 1
  | .map t => t.size + 1
  | .record _ fields => Ty.fieldsSize fields + 1
  | .variant _ cases => Ty.casesSize cases + 1
  | _ => 1

def Ty.fieldsSize : List Field → Nat
  | [] => 0
  | .mk _ _ t :: fs => t.size + Ty.fieldsSize fs

def Ty.casesSize : List Case → Nat
  | [] => 0
  | .bare _ :: cs => 1 + Ty.casesSize cs
  | .record _ _ fields :: cs => Ty.fieldsSize fields + 1 + Ty.casesSize cs
  | .positional _ ts :: cs => Ty.listSize ts + 1 + Ty.casesSize cs
  | .named _ t :: cs => t.size + 1 + Ty.casesSize cs

def Ty.listSize : List Ty → Nat
  | [] => 0
  | t :: ts => t.size + Ty.listSize ts
end

def Env.size (env : Env) : Nat := (env.defs.map fun d => d.2.size).sum

/--
Fuel for `canNull`: every type a chain of `Maybe` arguments from `t` meets is
part of `t` or of a definition, so a chain that doesn't repeat is shorter.
-/
def nullFuel (env : Env) (t : Ty) : Nat := t.size + env.size + 1

/-!
Types are compared structurally (`Ty.beq`), as `chainEnd` does to find a
`Maybe` the chain comes back to. Not a derived `BEq`: for a nested type that
is a `partial` function, which nothing can be proven about; this one is
lawful (`Ty.beq_eq`, `Ty.beq_refl`), and computes the same.
-/

mutual
/-- Structural equality of types. -/
def Ty.beq : Ty → Ty → Bool
  | .string, .string | .bytes, .bytes | .decimal, .decimal | .any, .any | .uuid, .uuid => true
  | .int k, .int k' => decide (k = k')
  | .float k, .float k' => decide (k = k')
  | .time k, .time k' => decide (k = k')
  | .secret t, .secret t' | .array t, .array t' | .map t, .map t' => Ty.beq t t'
  | .record c fs, .record c' fs' => c == c' && Field.beqs fs fs'
  | .variant c cs, .variant c' cs' => c == c' && Case.beqs cs cs'
  | .ref n, .ref n' => n == n'
  | _, _ => false

def Field.beq : Field → Field → Bool
  | .mk k o t, .mk k' o' t' => k == k' && o == o' && Ty.beq t t'

def Field.beqs : List Field → List Field → Bool
  | [], [] => true
  | f :: fs, f' :: fs' => Field.beq f f' && Field.beqs fs fs'
  | _, _ => false

def Case.beq : Case → Case → Bool
  | .bare t, .bare t' => t == t'
  | .record t c fs, .record t' c' fs' => t == t' && c == c' && Field.beqs fs fs'
  | .positional t ts, .positional t' ts' => t == t' && Ty.beqs ts ts'
  | .named t a, .named t' a' => t == t' && Ty.beq a a'
  | _, _ => false

def Case.beqs : List Case → List Case → Bool
  | [], [] => true
  | c :: cs, c' :: cs' => Case.beq c c' && Case.beqs cs cs'
  | _, _ => false

def Ty.beqs : List Ty → List Ty → Bool
  | [], [] => true
  | t :: ts, t' :: ts' => Ty.beq t t' && Ty.beqs ts ts'
  | _, _ => false
end

mutual
theorem Ty.beq_eq : ∀ a b : Ty, Ty.beq a b = true → a = b
  | .string, b, h | .bytes, b, h | .decimal, b, h | .any, b, h | .int _, b, h | .float _, b, h | .time _, b, h | .uuid, b, h
  | .ref _, b, h => by cases b <;> simp_all [Ty.beq]
  | .secret t, b, h => by cases b <;> simp [Ty.beq] at h; rw [Ty.beq_eq _ _ h]
  | .array t, b, h => by cases b <;> simp [Ty.beq] at h; rw [Ty.beq_eq _ _ h]
  | .map t, b, h => by cases b <;> simp [Ty.beq] at h; rw [Ty.beq_eq _ _ h]
  | .record c fs, b, h => by cases b <;> simp [Ty.beq] at h; rw [h.1, Field.beqs_eq _ _ h.2]
  | .variant c cs, b, h => by cases b <;> simp [Ty.beq] at h; rw [h.1, Case.beqs_eq _ _ h.2]

theorem Field.beqs_eq : ∀ a b : List Field, Field.beqs a b = true → a = b
  | [], b, h => by cases b <;> simp_all [Field.beqs]
  | .mk k o t :: fs, b, h => by
    cases b with
    | nil => simp [Field.beqs] at h
    | cons f' fs' =>
      cases f' with
      | mk k' o' t' =>
        simp only [Field.beqs, Field.beq, Bool.and_eq_true, beq_iff_eq] at h
        rw [h.1.1.1, h.1.1.2, Ty.beq_eq _ _ h.1.2, Field.beqs_eq _ _ h.2]

theorem Case.beq_eq : ∀ a b : Case, Case.beq a b = true → a = b
  | .bare t, b, h => by cases b <;> simp_all [Case.beq]
  | .record t c fs, b, h => by cases b <;> simp [Case.beq] at h; rw [h.1.1, h.1.2, Field.beqs_eq _ _ h.2]
  | .positional t ts, b, h => by cases b <;> simp [Case.beq] at h; rw [h.1, Ty.beqs_eq _ _ h.2]
  | .named t a, b, h => by cases b <;> simp [Case.beq] at h; rw [h.1, Ty.beq_eq _ _ h.2]

theorem Case.beqs_eq : ∀ a b : List Case, Case.beqs a b = true → a = b
  | [], b, h => by cases b <;> simp_all [Case.beqs]
  | c :: cs, b, h => by
    cases b <;> simp [Case.beqs] at h; rw [Case.beq_eq _ _ h.1, Case.beqs_eq _ _ h.2]

theorem Ty.beqs_eq : ∀ a b : List Ty, Ty.beqs a b = true → a = b
  | [], b, h => by cases b <;> simp_all [Ty.beqs]
  | t :: ts, b, h => by
    cases b <;> simp [Ty.beqs] at h; rw [Ty.beq_eq _ _ h.1, Ty.beqs_eq _ _ h.2]
end

mutual
theorem Ty.beq_refl : ∀ a : Ty, Ty.beq a a = true
  | .string | .bytes | .decimal | .any | .int _ | .float _ | .time _ | .uuid | .ref _ => by simp [Ty.beq]
  | .secret t | .array t | .map t => by simp only [Ty.beq]; exact Ty.beq_refl t
  | .record c fs => by simp only [Ty.beq, beq_self_eq_true, Bool.true_and]; exact Field.beqs_refl fs
  | .variant c cs => by simp only [Ty.beq, beq_self_eq_true, Bool.true_and]; exact Case.beqs_refl cs

theorem Field.beqs_refl : ∀ a : List Field, Field.beqs a a = true
  | [] => by simp [Field.beqs]
  | .mk k o t :: fs => by simp [Field.beqs, Field.beq, Ty.beq_refl t, Field.beqs_refl fs]

theorem Case.beqs_refl : ∀ a : List Case, Case.beqs a a = true
  | [] => by simp [Case.beqs]
  | .bare t :: cs => by simp [Case.beqs, Case.beq, Case.beqs_refl cs]
  | .record t c fs :: cs => by simp [Case.beqs, Case.beq, Field.beqs_refl fs, Case.beqs_refl cs]
  | .positional t ts :: cs => by simp [Case.beqs, Case.beq, Ty.beqs_refl ts, Case.beqs_refl cs]
  | .named t a :: cs => by simp [Case.beqs, Case.beq, Ty.beq_refl a, Case.beqs_refl cs]

theorem Ty.beqs_refl : ∀ a : List Ty, Ty.beqs a a = true
  | [] => by simp [Ty.beqs]
  | t :: ts => by simp [Ty.beqs, Ty.beq_refl t, Ty.beqs_refl ts]
end

instance : BEq Ty := ⟨Ty.beq⟩

instance : LawfulBEq Ty where
  eq_of_beq h := Ty.beq_eq _ _ h
  rfl := Ty.beq_refl _

/-- The prelude's `Maybe a = closed < None | Some a >`: its argument. -/
def maybeOf? : Ty → Option Ty
  | .variant true [.bare "None", .positional "Some" [a]] => some a
  | _ => none

/--
The last named type `whnf` goes through to reach `t`'s type: the definition
it is written in. `none` when `t` itself is written out (no reference).
-/
def lastRef (env : Env) : Nat → Ty → Option String
  | 0, _ => none
  | f + 1, t =>
    match peel t with
    | (_, .ref n) =>
      match env.lookup n with
      | some t' => some ((lastRef env f t').getD n)
      | none => none
    | _ => none

/--
**The prelude's `Maybe`** (§16.3), by name: `haus-ref` writes each use of it
as a reference to a definition of its own, named `Maybe#…`, so it is told
apart from a schema's own `closed < None | Some a >` and each `Maybe` keeps
the place it is written.
-/
def preludeMaybe (o : String) : Bool := o.startsWith "Maybe#"

/-- Where a type written in place inside a type written in `o` is written: `o`, but `""` inside a `Maybe#…`. -/
def inPlace (o : String) : String := if preludeMaybe o then "" else o

/--
Where the type of `t` is written: the definition `whnf` ends in, or, for a
type written out in place, `o`, where the type around it is written. Inside
the argument of the prelude's `Maybe` (`o` a `Maybe#…`), a type written in
place is the schema's own, never the prelude's `Maybe`: it gets `""`. So the
inner variant of `Maybe (closed < None | Some Int >)` is a variant like any
other (§16.3): `Some(None)` is `{"_tag": "None"}`.
-/
def origin (env : Env) (o : String) (t : Ty) : String := (lastRef env env.fuel t).getD (inPlace o)

/-- The argument of `c`, if `c`, written in `o`, is the prelude's `Maybe`. -/
def maybeAt? (o : String) (c : Ty) : Option Ty := if preludeMaybe o then maybeOf? c else none

/--
The next link of a chain of `Maybe`s: the argument of the `Maybe` `c`
(written in `o`), through references and secrets, and where it is written.
A `Maybe` is identified by where it is written and its type.
-/
def nextMaybe (env : Env) (oc : String × Ty) : Option (String × Ty) :=
  match maybeAt? oc.1 oc.2 with
  | some a =>
    match whnf env env.fuel a with
    | .ok (_, c') => some (origin env oc.1 a, c')
    | .error _ => none
  | none => none

/-- The chain from `c`: `c`, its next link, …, at most `n + 1` links. -/
def maybeChain (env : Env) : Nat → String × Ty → List (String × Ty)
  | 0, oc => [oc]
  | n + 1, oc =>
    oc :: match nextMaybe env oc with
      | some oc' => maybeChain env n oc'
      | none => []

/--
The position of the first link whose JSON can't be `null` by itself: a type
that isn't a `Maybe`, or a `Maybe` the chain comes back to (or the end).
-/
def chainEnd : List (String × Ty) → Nat
  | [] => 0
  | oc :: cs => if (maybeAt? oc.1 oc.2).isNone || cs.contains oc || cs.isEmpty then 0 else chainEnd cs + 1

/--
Does the `Maybe` `c`, written in `o`, use `null` (§16.3)? The link at
`chainEnd` can't be `null`; going back from it, every other `Maybe` uses
`null`. A `Maybe` that reaches itself is such a link: it uses the tagged form.
-/
def chainNull (env : Env) (F : Nat) (o : String) (c : Ty) : Bool :=
  let k := chainEnd (maybeChain env F (o, c))
  k % 2 == 1

/--
`chainNull`, and never where the next `Maybe` uses `null` too: so the JSON of
a `Maybe` that writes `None` as `null` is never `null` for `Some(x)`.
-/
def usesNull (env : Env) (F : Nat) (o : String) (c : Ty) : Bool :=
  chainNull env F o c &&
    !(match nextMaybe env (o, c) with
      | some (o', c') => (maybeAt? o' c').isSome && chainNull env F o' c'
      | none => false)

/-- The argument of a `Maybe`, written in `o`, that writes `None` as `null`. -/
def nullArg? (env : Env) (F : Nat) (o : String) (c : Ty) : Option Ty :=
  match maybeAt? o c with
  | some a => if usesNull env F o c then some a else none
  | none => none

/-- The shape of the prelude's `Bool = closed < False | True >`. -/
def isBool : Ty → Bool
  | .variant true [.bare "False", .bare "True"] => true
  | _ => false

/-- Does `t` name `Bool`, through named types and secrets? -/
def reachesBool (env : Env) : Nat → Ty → Bool
  | 0, t =>
    match peel t with
    | (_, .ref n) => n == "Bool"
    | _ => false
  | f + 1, t =>
    match peel t with
    | (_, .ref n) =>
      n == "Bool" ||
        match env.lookup n with
        | some t' => reachesBool env f t'
        | none => false
    | _ => false

/-- **The prelude's `Bool`** (§16.3): the name `Bool`, defined as `closed < False | True >`. -/
def boolTy (env : Env) (t : Ty) : Bool :=
  reachesBool env env.fuel t &&
    match whnf env env.fuel t with
    | .ok (_, c) => isBool c
    | .error _ => false

def Case.isBare : Case → Bool
  | .bare _ => true
  | _ => false

/-- A closed variant whose tags have no payload: written as a string. -/
def isEnum : Ty → Bool
  | .variant true cases => cases.all Case.isBare
  | _ => false

/--
A record payload with a field named `_tag` or `_args`: it has no schema-based
form (§16.3). `_tag` would be the tag, and `_args` is what a reader that
doesn't know the case reads as an unknown value's arguments.
-/
def hasReservedField (fields : List Field) : Bool := fields.any fun f => f.key == "_tag" || f.key == "_args"

/-! ## Writing -/

def reservedFieldReason : String := "a record payload with a field named _tag or _args has no schema-based JSON form"

/-- `Int`, `Int64`, `UInt64` (more than 32 bits) are written as strings. -/
def IntType.asString : IntType → Bool
  | .int => true
  | .signed b => 32 < b
  | .unsigned b => 32 < b

def intJson (k : IntType) (n : Int) : JSON := if k.asString then .str (intLit n) else .num (intLit n)

def floatJson (k : FloatType) : Flt → JSON
  | .nan => .str "NaN"
  | .inf false => .str "Infinity"
  | .inf true => .str "-Infinity"
  | x => .num (spell k x)

/-- `{"_tag": T}`, with `"_args"` the arguments' self-describing forms (without the envelope) if there are any. -/
def unknownJson (tag : String) (vs : List Value) : JSON :=
  .obj (("_tag", .str tag) :: if vs.isEmpty then [] else [("_args", .arr (JSON.selfDescribingList vs))])

def mismatch {α : Type} (c : Ty) : Except Error α := reject .typeMismatch s!"not a value of {c.name}"

/-- The first member of a tagged form's object (§16.3) besides `_tag` and `name`. -/
def extraMember? (name : String) (ms : List (String × JSON)) : Option String :=
  (ms.find? fun m => m.1 != "_tag" && m.1 != name).map (·.1)

/--
The error of an object of a tagged form (§16.3) whose members aren't `_tag`
and `name`: a member it doesn't have (`unexpected-member`), at that member
as an unknown field is (§16.3 "Places"), or else `name` is missing
(`missing-member`), at the object.
-/
def memberError {α : Type} (name : String) (ms : List (String × JSON)) (reason : String) : Except Error α :=
  match extraMember? name ms with
  | some k => .error ⟨[.key k], reason, some .unexpectedMember⟩
  | none => reject .missingMember reason

/-- An `unexpected-member` error at the object itself moved to the member it is about. -/
def atExtra {α : Type} (name : String) (ms : List (String × JSON)) : Except Error α → Except Error α
  | .error e =>
    if e.code = some .unexpectedMember ∧ e.path = [] then
      .error { e with path := ((extraMember? name ms).map fun k => [Seg.key k]).getD [] }
    else .error e
  | .ok x => .ok x

mutual
/--
**Writing schema-based JSON** (§16.3) of a decoded value, with the type it has
after references and secrets (`whnf`). `F` is the fuel for the chains of
`Maybe`s, `b` says the type is the prelude's `Bool`.
-/
def toJsonC (env : Env) (F : Nat) (b : Bool) (o : String) (c : Ty) : Typed → Except Error JSON
  | .secret x => toJsonC env F b o c x
  | .str s => match c with
    | .string => .ok (.str s)
    | c => mismatch c
  | .bytes bs => match c with
    | .bytes => .ok (.str (String.ofList (Bytes.base64 bs)))
    | c => mismatch c
  | .int n => match c with
    | .int k => .ok (intJson k n)
    | c => mismatch c
  | .float _ f => match c with
    | .float k => .ok (floatJson k f)
    | c => mismatch c
  | .decimal l => match c with
    | .decimal => .ok (.str l)
    | c => mismatch c
  | .time _ s => match c with
    | .time _ => .ok (.str s)
    | c => mismatch c
  | .uuid s => match c with
    | .uuid => .ok (.str s)
    | c => mismatch c
  | .any v => match c with
    | .any => .ok (JSON.selfDescribing v)
    | c => mismatch c
  | .arr xs => match c with
    | .array t => (toJsonItems env F o t 0 xs).map .arr
    | c => mismatch c
  | .map fs => match c with
    | .map t => (toJsonEntries env F o t fs).map .obj
    | c => mismatch c
  | .record fs => match c with
    | .record _ fields => (toJsonFields env F o fields fs).map .obj
    | c => mismatch c
  | .unknown tag vs => match c with
    | .variant _ _ => .ok (unknownJson tag vs)
    | c => mismatch c
  | .case tag args => match c with
    | .variant closed cases =>
      if b then .ok (.bool (tag == "True")) else
      match nullArg? env F o (.variant closed cases), args with
      | some _, [] => .ok .null
      | some a, [y] =>
        under (.arg tag 0) (match whnf env env.fuel a with
          | .ok (_, c') => toJsonC env F (boolTy env a) (origin env o a) c' y
          | .error r => fail r (whnfCode r))
      | some _, _ => mismatch c
      | none, args =>
        if isEnum (.variant closed cases) then .ok (.str tag) else
        match caseOf? env cases tag, args with
        | some (.bare _), _ => .ok (.obj [("_tag", .str tag)])
        | some (.record _ _ fields), [.record fs] =>
          -- The case itself, and its fields as steps from it (§15): no step for the payload.
          if hasReservedField fields then reject .noJsonForm reservedFieldReason
          else (toJsonFields env F o fields fs).map fun ms => .obj (("_tag", .str tag) :: ms)
        | some (.positional _ []), _ => .ok (.obj [("_tag", .str tag)])
        | some (.positional _ [t1]), [y] =>
          (under (.arg tag 0) (match whnf env env.fuel t1 with
            | .ok (_, c') => toJsonC env F (boolTy env t1) (origin env o t1) c' y
            | .error r => fail r (whnfCode r))).map fun j => .obj [("_tag", .str tag), ("value", j)]
        | some (.positional _ ts), args =>
          (toJsonArgs env F o tag 0 ts args).map fun js => .obj [("_tag", .str tag), ("values", .arr js)]
        | _, _ => mismatch c
    | c => mismatch c

def toJsonItems (env : Env) (F : Nat) (o : String) (t : Ty) (i : Nat) : List Typed → Except Error (List JSON)
  | [] => .ok []
  | x :: xs => do
    let j ← under (.index i) (match whnf env env.fuel t with
      | .ok (_, c) => toJsonC env F (boolTy env t) (origin env o t) c x
      | .error r => fail r (whnfCode r))
    let js ← toJsonItems env F o t (i + 1) xs
    return j :: js

def toJsonEntries (env : Env) (F : Nat) (o : String) (t : Ty) :
    List (String × Typed) → Except Error (List (String × JSON))
  | [] => .ok []
  | (k, x) :: fs => do
    let j ← under (.key k) (match whnf env env.fuel t with
      | .ok (_, c) => toJsonC env F (boolTy env t) (origin env o t) c x
      | .error r => fail r (whnfCode r))
    let js ← toJsonEntries env F o t fs
    return (k, j) :: js

def toJsonFields (env : Env) (F : Nat) (o : String) (fields : List Field) :
    List (String × Typed) → Except Error (List (String × JSON))
  | [] => .ok []
  | (k, x) :: fs =>
    match fieldOf? fields k with
    | some f => do
      let j ← under (.key k) (match whnf env env.fuel f.ty with
        | .ok (_, c) => toJsonC env F (boolTy env f.ty) (origin env o f.ty) c x
        | .error r => fail r (whnfCode r))
      let js ← toJsonFields env F o fields fs
      return (k, j) :: js
    | none => .error ⟨[.key k], "not a field of this record", some .unknownField⟩

def toJsonArgs (env : Env) (F : Nat) (o : String) (tag : String) (i : Nat) :
    List Ty → List Typed → Except Error (List JSON)
  | t :: ts, x :: xs => do
    let j ← under (.arg tag i) (match whnf env env.fuel t with
      | .ok (_, c) => toJsonC env F (boolTy env t) (origin env o t) c x
      | .error r => fail r (whnfCode r))
    let js ← toJsonArgs env F o tag (i + 1) ts xs
    return j :: js
  | _, _ => .ok []
end

/-- Writing with a type `t` (written in `o`): through references and secrets, then `toJsonC`. -/
def toJsonF (env : Env) (F : Nat) (o : String) (t : Ty) (x : Typed) : Except Error JSON :=
  match whnf env env.fuel t with
  | .ok (_, c) => toJsonC env F (boolTy env t) (origin env o t) c x
  | .error r => fail r (whnfCode r)

/--
**Schema-based JSON** (§16.3) of a value of the type `t`: of the fields the
type lists (`listed`). One that a closed record doesn't list is an error, as in
encoding to haus (§15), and one that an open record doesn't list is left out.
-/
def toJson (env : Env) (t : Ty) (x : Typed) : Except Error JSON :=
  match listed env t x with
  | .ok y => toJsonF env (nullFuel env t) "" t y
  | .error e => .error e

/-- A decoded value has only fields its type lists. -/
theorem toJson_decoded {env : Env} {t : Ty} {v : Value} {x : Typed} (h : decode env t v = .ok x) :
    toJson env t x = toJsonF env (nullFuel env t) "" t x := by
  simp only [toJson, decode_listed h]

/-! ## Reading -/

/-- A JSON number as a literal `roundLit` reads: `E` as `e`, no `+`. -/
def jsonToLit (t : Text) : Text :=
  t.filterMap fun c => if c = '+' then none else if c = 'E' then some 'e' else some c

def intOfJson (k : IntType) (j : JSON) : Except Error Typed :=
  let lit? : Option String :=
    if k.asString then (match j with | .str s => some s | _ => none)
    else (match j with | .num t => some t | _ => none)
  match lit? with
  | none =>
    reject .typeMismatch (if k.asString then s!"expected {k.name}: a string holding a whole number" else s!"expected {k.name}: a number")
  | some a =>
    match wholeLit a.toList with
    | some n => if k.inRange n then .ok (.int n) else reject .outOfRange s!"out of range for {k.name}"
    | none =>
      -- A string that isn't a JSON number at all is `invalid-number`, one that is (`"1.5"`) not an integer.
      reject (if isJsonNumber a.toList then .notAnInteger else .invalidNumber)
        s!"expected {k.name}: a whole number, without a fraction or an exponent"

def floatOfJson (k : FloatType) : JSON → Except Error Typed
  | .num t =>
    match roundLit k (String.ofList (jsonToLit t.toList)) with
    | some x => .ok (.float k x)
    | none => reject .outOfRange s!"too large for {k.name}"
  | .str "NaN" => .ok (.float k .nan)
  | .str "Infinity" => .ok (.float k (.inf false))
  | .str "-Infinity" => .ok (.float k (.inf true))
  | _ => reject .typeMismatch s!"expected {k.name}"

/-- A `Decimal`: a string holding a JSON number, kept as its normalized literal. -/
def decimalOf (s : String) : Except Error Typed :=
  if isJsonNumber s.toList then .ok (.decimal (normalizeNumber s.toList))
  else reject .invalidNumber "expected Decimal: a string holding a JSON number"

/-- A place in JSON (§16.3 "Places") as the steps of a place: member names as keys, array indexes as items. -/
def jsonPlace (p : List JSON.Step) : List Seg :=
  p.map fun | .member k => .key k | .index i => .index i

/-- A field without `?` that the object doesn't have. -/
def missingJ? (fields : List Field) (ms : List (String × JSON)) : Option String :=
  (fields.find? fun f => !f.optional && !ms.any (·.1 == f.key)).map (·.key)

mutual
/-- **Reading schema-based JSON** with a type: through references and secrets, then `fromJsonC`. -/
def fromJsonF (env : Env) (F : Nat) (o : String) (t : Ty) (j : JSON) : Except Error Typed :=
  match whnf env env.fuel t with
  | .error r => fail r (whnfCode r)
  | .ok (s, c) => hidden s c (fromJsonC env F (boolTy env t) (origin env o t) c j)
termination_by (sizeOf j, 2)

/-- A `Maybe` that uses `null` reads `null` as `None`, anything else as `Some`. -/
def fromJsonC (env : Env) (F : Nat) (b : Bool) (o : String) (c : Ty) (j : JSON) : Except Error Typed :=
  match nullArg? env F o c, j with
  | some _, .null => .ok (.case "None" [])
  | some a, j =>
    match whnf env env.fuel a with
    | .error r => fail r (whnfCode r)
    | .ok (s', c') =>
      (hidden s' c' (readCore env F (boolTy env a) (origin env o a) c' j)).map fun y => .case "Some" [y]
  | none, j => readCore env F b o c j
termination_by (sizeOf j, 1)

/-- Every other row of §16.3. -/
def readCore (env : Env) (F : Nat) (b : Bool) (o : String) (c : Ty) (j : JSON) : Except Error Typed :=
  match c, j with
  | .string, .str s => .ok (.str s)
  | .bytes, .str s =>
    match Bytes.unbase64 s.toList with
    | some bs => .ok (.bytes bs)
    | none => reject .invalidBase64 "expected Bytes: base64 with padding"
  | .int k, j => intOfJson k j
  | .float k, j => floatOfJson k j
  | .decimal, .str s => decimalOf s
  | .any, j =>
    match JSON.fromSelfDescribing j with
    | .ok v => .ok (.any v)
    | .error r => .error ⟨jsonPlace (JSON.selfDescribingPlace j), s!"expected Any: {r.reason}", some r.code⟩
  | .time k, .str s => if Time.check k s.toList then .ok (.time k s) else reject .invalidTime s!"not a valid {k.name}"
  | .uuid, .str s => if Uuid.check s then .ok (.uuid s) else reject .ruleRejected "not a UUID: 8-4-4-4-12 lowercase hexadecimal digits"
  | .array t, .arr xs => (readItems env F o t 0 xs).map .arr
  | .map t, .obj ms => (readEntries env F o t ms).map .map
  | .record closed fields, .obj ms =>
    match missingJ? fields ms with
    | some k => reject .missingField s!"missing field {msgText k}"
    | none => (readFields env F o closed fields false ms).map .record
  | .variant closed cases, j =>
    if b then
      match j with
      | .bool b => .ok (.case (if b then "True" else "False") [])
      | _ => reject .typeMismatch "expected true or false"
    else if isEnum (.variant closed cases) then
      match j with
      -- A string that isn't a tag is `invalid-tag`, as a `"_tag"` is (§16.3).
      | .str tag =>
        if !isTag tag.toList then reject .invalidTag "not a tag" else
        match caseOf? env cases tag with
        | some (.bare _) => .ok (.case tag [])
        | _ => reject .unknownTag s!"unknown tag {msgText tag}"
      | _ => reject .typeMismatch "expected a string: a tag"
    else
      match j with
      | .obj ms =>
        match ms.lookup "_tag" with
        -- A `"_tag"` that isn't a string, or isn't a tag, is `invalid-tag` (§16.3), whatever the variant.
        | some (.str tag) =>
          if !isTag tag.toList then reject .invalidTag "_tag: not a tag" else
          match caseOf? env cases tag with
          | some (.bare _) => if ms.length = 1 then .ok (.case tag []) else memberError "_tag" ms s!"{msgText tag} takes no arguments"
          | some (.record _ cl fields) =>
            -- The payload's fields are members of the variant's own object: no step for the payload.
            if hasReservedField fields then reject .noJsonForm reservedFieldReason else
            match missingJ? fields ms with
            | some k => reject .missingField s!"missing field {msgText k}"
            | none => (readFields env F o cl fields true ms).map fun ys => .case tag [.record ys]
          | some (.positional _ []) => if ms.length = 1 then .ok (.case tag []) else memberError "_tag" ms s!"{msgText tag} takes no arguments"
          | some (.positional _ [t1]) =>
            if ms.length = 2 then (atExtra "value" ms (memberValue env F o tag t1 ms)).map fun y => .case tag [y]
            else memberError "value" ms s!"{msgText tag} takes one argument, as value"
          | some (.positional _ ts) =>
            if ms.length = 2 then (atExtra "values" ms (memberValues env F o tag ts ms)).map (.case tag)
            else memberError "values" ms s!"{msgText tag} takes {ts.length} arguments, as values"
          -- `caseOf?` resolves every `Tag T` to one of the forms above.
          | some (.named _ _) => reject .wrongPayload s!"{msgText tag} takes one argument"
          | none =>
            if closed then reject .unknownTag s!"unknown tag {msgText tag}"
            else
              -- An unlisted tag (§16.3): bare, its `_args` as self-describing values, or a newer writer's record payload.
              match ms.filter (·.1 != "_tag") with
              | [] => .ok (.unknown tag [])
              | [("_args", x)] =>
                match x with
                | .arr (y :: ys) =>
                  match JSON.fromSelfDescribingList (y :: ys) with
                  | .ok vs => .ok (.unknown tag vs)
                  | .error r => .error ⟨.key "_args" :: jsonPlace (JSON.selfDescribingListPlace (y :: ys)), s!"_args: {r.reason}", some r.code⟩
                | _ => .error ⟨[.key "_args"], "_args: not a non-empty array", some .hausJsonForm⟩
              | rest =>
                match JSON.toValueMembers rest with
                | .ok fs => .ok (.unknown tag [.record fs])
                | .error r => reject r.code r.reason
        | some _ => reject .invalidTag "_tag: not a string"
        | none => reject .missingMember "expected an object with _tag"
      | _ => reject .typeMismatch "expected an object with _tag"
  | c, _ => reject .typeMismatch s!"expected {c.name}"
termination_by (sizeOf j, 0)

def readItems (env : Env) (F : Nat) (o : String) (t : Ty) (i : Nat) (xs : List JSON) :
    Except Error (List Typed) :=
  match xs with
  | [] => .ok []
  | x :: xs => do
    let y ← under (.index i) (fromJsonF env F o t x)
    let ys ← readItems env F o t (i + 1) xs
    return y :: ys
termination_by (sizeOf xs, 0)

def readEntries (env : Env) (F : Nat) (o : String) (t : Ty) (ms : List (String × JSON)) :
    Except Error (List (String × Typed)) :=
  match ms with
  | [] => .ok []
  | (k, x) :: ms => do
    let y ← under (.key k) (fromJsonF env F o t x)
    let ys ← readEntries env F o t ms
    return (k, y) :: ys
termination_by (sizeOf ms, 0)

/-- An object's members as a record's fields; `skipTag`: a payload's `_tag` is not a field. -/
def readFields (env : Env) (F : Nat) (o : String) (closed : Bool) (fields : List Field) (skipTag : Bool)
    (ms : List (String × JSON)) : Except Error (List (String × Typed)) :=
  match ms with
  | [] => .ok []
  | (k, x) :: ms =>
    if skipTag && k == "_tag" then readFields env F o closed fields skipTag ms else
    match fieldOf? fields k with
    | some f => do
      let y ← under (.key k) (fromJsonF env F o f.ty x)
      let ys ← readFields env F o closed fields skipTag ms
      return (k, y) :: ys
    | none =>
      if closed then .error ⟨[.key k], "not a field of this closed record", some .unknownField⟩
      else readFields env F o closed fields skipTag ms
termination_by (sizeOf ms, 0)

def readArgs (env : Env) (F : Nat) (o : String) (tag : String) (i : Nat) (ts : List Ty) (xs : List JSON) :
    Except Error (List Typed) :=
  match ts, xs with
  | t :: ts, x :: xs => do
    let y ← under (.index i) (fromJsonF env F o t x)
    let ys ← readArgs env F o tag (i + 1) ts xs
    return y :: ys
  | _, _ => .ok []
termination_by (sizeOf xs, 0)

/-- The member `value`: one positional argument. -/
def memberValue (env : Env) (F : Nat) (o : String) (tag : String) (t : Ty) (ms : List (String × JSON)) :
    Except Error Typed :=
  match ms with
  | [] => reject .unexpectedMember s!"{msgText tag} takes one argument, as value"
  | (k, x) :: ms =>
    if k = "value" then under (.key "value") (fromJsonF env F o t x) else memberValue env F o tag t ms
termination_by (sizeOf ms, 0)

/-- The member `values`: several positional arguments. -/
def memberValues (env : Env) (F : Nat) (o : String) (tag : String) (ts : List Ty) (ms : List (String × JSON)) :
    Except Error (List Typed) :=
  match ms with
  | [] => reject .unexpectedMember s!"{msgText tag} takes {ts.length} arguments, as values"
  | (k, x) :: ms =>
    if k = "values" then
      match x with
      | .arr xs =>
        if xs.length = ts.length then under (.key "values") (readArgs env F o tag 0 ts xs)
        else reject .wrongPayload s!"{msgText tag} takes {ts.length} arguments"
      | _ => reject .wrongPayload "values: not an array"
    else memberValues env F o tag ts ms
termination_by (sizeOf ms, 0)
end

/-- **Reading schema-based JSON** (§16.3) with the type `t`. -/
def fromJson (env : Env) (t : Ty) (j : JSON) : Except Error Typed := fromJsonF env (nullFuel env t) "" t j

/-! ## Text -/

def errorText (e : Error) : String := s!"{e.place}: {e.reason}"

/-- An error in JSON text, at the value's root. -/
def textError (e : JSON.Error) : Error := { path := [], reason := e.reason, code := some e.code }

/-- What is over a limit, inside the part of a value at `p`. -/
def insideJ (p : List Seg) : Option (List Seg × Code) → Option (List Seg × Code)
  | some (q, c) => some (p ++ q, c)
  | none => none

/-- The members of an object, or none. -/
def membersOf : JSON → List (String × JSON)
  | .obj ms => ms
  | _ => []

/-- The items of an array, or none. -/
def itemsOf : JSON → List JSON
  | .arr js => js
  | _ => []

/-- The first member's value, or `null`. -/
def firstOf : List (String × JSON) → JSON
  | (_, j) :: _ => j
  | [] => .null

/-- Whether a decoded value encodes to a record: as the one argument of a payload, it shares its level (§7.3). -/
def isRecord : Typed → Bool
  | .secret x => isRecord x
  | .any (.record _) | .map _ | .record _ => true
  | _ => false

def numberOver (L : Limits) (s : String) : Option (List Seg × Code) :=
  if JSON.numberFits L s.toList then none else some ([], JSON.tokenCode L s.toList)

/-- A part of a value whose own JSON is self-describing, or imported. -/
def valueOver (L : Limits) (imported : Bool) (d : Nat) (v : Value) : Option (List Seg × Code) :=
  (JSON.overLimit L imported d v).map fun (p, c) => (jsonPlace p, c)

mutual
/--
**What a decoded value has over the limits, with its place in the JSON `j` it
was read from** (§16.3 "Places"), the first in the order of the text: a level
of the value it encodes to below the `d` levels left, or a number of it. The
type (`c`, after references and secrets) says how `j` is written, as in
`toJsonC`. A level is where the JSON of its value is; a `Some` written as its
argument's JSON is there. Inside a `Secret`, it is the secret (§15).
`JSON.overLimit` of the value it encodes to decides whether there is anything.
-/
def overLimitC (L : Limits) (env : Env) (F : Nat) (o : String) (c : Ty) (d : Nat) (j : JSON) :
    Typed → Option (List Seg × Code)
  | .secret x => (overLimitC L env F o c d j x).map fun _ => ([], .invalidSecret)
  | .str _ | .bytes _ | .case _ [] | .unknown _ [] => none
  | .int n => numberOver L (intLit n)
  | .float k f => match encodeFloat k f with
    | .num s => numberOver L s
    | _ => none
  | .decimal l => numberOver L l
  | .time _ _ | .uuid _ => if d = 0 then some ([], .nestingTooDeep) else none
  | .any v => valueOver L false d v
  | .arr xs => if d = 0 then some ([], .nestingTooDeep) else
    match c with
    | .array t => overLimitItems L env F o t (d - 1) 0 (itemsOf j) xs
    | _ => none
  | .map fs => if d = 0 then some ([], .nestingTooDeep) else
    match c with
    | .map t => overLimitEntries L env F o t (d - 1) (membersOf j) fs
    | _ => none
  | .record fs => if d = 0 then some ([], .nestingTooDeep) else
    match c with
    | .record _ fields => overLimitFields L env F o fields (d - 1) (membersOf j) fs
    | _ => none
  | .unknown tag vs =>
    match (membersOf j).filter (·.1 != "_tag"), vs with
    -- A newer writer's record payload: its fields are the object's other members, imported.
    | [("_args", _)], vs => valueOver L false d (.variant tag vs)
    | _, [v] => valueOver L true d v
    | _, _ => none
  | .case tag args => if d = 0 then some ([], .nestingTooDeep) else
    match c with
    | .variant closed cases =>
      match nullArg? env F o (.variant closed cases), args with
      | some a, [y] => match whnf env env.fuel a with
        | .ok (_, c') => overLimitC L env F (origin env o a) c' (if isRecord y then d else d - 1) j y
        | .error _ => none
      | _, args =>
        match caseOf? env cases tag, args with
        | some (.record _ _ fields), [.record fs] => overLimitFields L env F o fields (d - 1) (membersOf j) fs
        | some (.positional _ [t1]), [y] => match whnf env env.fuel t1 with
          | .ok (_, c') =>
            insideJ [.key "value"] (overLimitC L env F (origin env o t1) c' (if isRecord y then d else d - 1)
              (((membersOf j).lookup "value").getD .null) y)
          | .error _ => none
        | some (.positional _ ts), args =>
          insideJ [.key "values"]
            (overLimitArgs L env F o (d - 1) 0 ts (itemsOf (((membersOf j).lookup "values").getD .null)) args)
        | _, _ => none
    | _ => none

def overLimitItems (L : Limits) (env : Env) (F : Nat) (o : String) (t : Ty) (d i : Nat) (js : List JSON) :
    List Typed → Option (List Seg × Code)
  | [] => none
  | x :: xs =>
    (match whnf env env.fuel t with
      | .ok (_, c) => insideJ [.index i] (overLimitC L env F (origin env o t) c d (js.headD .null) x)
      | .error _ => none).or (overLimitItems L env F o t d (i + 1) js.tail xs)

def overLimitEntries (L : Limits) (env : Env) (F : Nat) (o : String) (t : Ty) (d : Nat) (ms : List (String × JSON)) :
    List (String × Typed) → Option (List Seg × Code)
  | [] => none
  | (k, x) :: fs =>
    (match whnf env env.fuel t with
      | .ok (_, c) => insideJ [.key k] (overLimitC L env F (origin env o t) c d (firstOf ms) x)
      | .error _ => none).or (overLimitEntries L env F o t d ms.tail fs)

/-- The fields decoded are members of the object, in their order: the others are passed over. -/
def overLimitFields (L : Limits) (env : Env) (F : Nat) (o : String) (fields : List Field) (d : Nat)
    (ms : List (String × JSON)) : List (String × Typed) → Option (List Seg × Code)
  | [] => none
  | (k, x) :: fs =>
    let ms := ms.dropWhile (·.1 != k)
    (match fieldOf? fields k with
      | some f => match whnf env env.fuel f.ty with
        | .ok (_, c) => insideJ [.key k] (overLimitC L env F (origin env o f.ty) c d (firstOf ms) x)
        | .error _ => none
      | none => none).or (overLimitFields L env F o fields d ms.tail fs)

def overLimitArgs (L : Limits) (env : Env) (F : Nat) (o : String) (d i : Nat) :
    List Ty → List JSON → List Typed → Option (List Seg × Code)
  | t :: ts, js, x :: xs =>
    (match whnf env env.fuel t with
      | .ok (_, c) => insideJ [.index i] (overLimitC L env F (origin env o t) c d (js.headD .null) x)
      | .error _ => none).or (overLimitArgs L env F o d (i + 1) ts js.tail xs)
  | _, _, _ => none
end

/--
Schema-based JSON text read with a type, within the limits: the depth and the
numbers are those of the value it encodes to (§15, §16). What is over them is
placed in the JSON (`overLimitC`).
-/
def readJson (L : Limits) (env : Env) (t : Ty) (text : Text) : Except Error Typed := do
  let j ← (JSON.parseDepth L (JSON.jsonDepth L) text).mapError textError
  let x ← fromJson env t j
  match JSON.overLimit L false L.maxDepth (encode x) with
  | none => .ok x
  | some (_, code) =>
    let at? := match whnf env env.fuel t with
      | .ok (_, c) => overLimitC L env (nullFuel env t) (origin env "" t) c L.maxDepth j x
      | .error _ => none
    let (path, code) := at?.getD ([], code)
    .error { path, reason := if code = .invalidSecret then "not valid (in a Secret, so the value is not shown)" else "outside the limits", code := some code }

/--
**Encoding within the limits** (§9.8, §15): the value a decoded result
encodes to, checked against the limits before it is written. A value built in
code may be outside them, and so may an `Any` or an unknown value kept from
input read with larger limits (§9.5); the error is the limit's code. The node
limit (§7) comes first: encoding builds a value, and counts its size as it
builds it, before it has built a deeper or longer part (§7: a value whose
parts share each other is refused where it is built). The writers that
follow apply no limits (§11).
-/
def encodeChecked (L : Limits) (x : Typed) : Except Error Value :=
  if Canonical.writtenLength (encode x) > L.maxTextLength then
    .error { path := [], reason := s!"more than {L.maxTextLength} characters to write", code := some .textTooLong }
  else if (encode x).fits L then .ok (encode x)
  else .error { path := [], reason := "outside the limits", code := some ((encode x).limitCode L) }

/-- The place of the first secret on the way `p` into a decoded value, if there is one. -/
def secretOn : List Seg → Typed → Option (List Seg)
  | _, .secret _ => some []
  | .index i :: p, .arr xs => (xs[i]?.bind (secretOn p)).map (.index i :: ·)
  | .key k :: p, .map fs | .key k :: p, .record fs | .key k :: p, .case _ [.record fs] =>
    ((fs.lookup k).bind (secretOn p)).map (.key k :: ·)
  | .arg t i :: p, .case _ xs => (xs[i]?.bind (secretOn p)).map (.arg t i :: ·)
  | _, _ => none

/--
**Writing with `revealSecrets`** (§15): what `toJson` gives, but a secret
whose content can't be written is `invalid-secret` at the secret, and nothing
says why.
-/
def toJsonRevealed (env : Env) (t : Ty) (x : Typed) : Except Error JSON :=
  (toJson env t x).mapError fun e => match secretOn e.path x with
    | some p => { path := p, reason := "a secret that can't be written (the value is not shown)", code := some .invalidSecret }
    | none => e

/-- The text of a decoded value's schema-based JSON. -/
def writeJson (env : Env) (t : Ty) (x : Typed) : Except Error Text :=
  (toJson env t x).map JSON.write

/-! ## Tests -/

private def testEnv : Env := ⟨[("T", .ref "Maybe#0"), ("Maybe#0", .maybe (.ref "T")),
  ("D", .ref "Maybe#1"), ("Maybe#1", .maybe (.ref "T")), ("I", .int (.signed 32)),
  ("N", .ref "Maybe#2"), ("Maybe#2", .maybe (.ref "Maybe#3")), ("Maybe#3", .maybe (.ref "I")),
  ("A", .ref "Maybe#4"), ("Maybe#4", .maybe (.ref "B")), ("B", .ref "Maybe#5"), ("Maybe#5", .maybe (.ref "A")),
  ("Bool", Ty.bool), ("Flag", .ref "Bool"), ("Bits", Ty.bool), ("OptFlag", .ref "Maybe#6"),
  ("Maybe#6", .maybe (.ref "Flag")), ("Mine", .maybe (.ref "I")),
  ("Pay", .variant false [.record "C" false [.mk "_tag" true .string]]),
  ("Pay2", .variant false [.record "C" false [.mk "_args" true .string]]),
  ("Shape", .variant false [.bare "Empty"]), ("Raw", .any), ("Big", .int .int)]⟩

private def jsonOf (t : String) (src : String) : Option String :=
  match Parser.parse {} src.toList with
  | .ok [v] =>
    match decode testEnv (.ref t) v with
    | .ok x => (writeJson testEnv (.ref t) x).toOption.map String.ofList
    | .error _ => none
  | _ => none

private def readOf (t : String) (json : String) : Option String :=
  (readJson {} testEnv (.ref t) json.toList).toOption.map fun x => String.ofList (Canonical.canonical (encode x))

-- A `Maybe` that reaches itself uses the tagged form; one that only reaches such a `Maybe` doesn't.
#guard jsonOf "T" "None" == some "{\"_tag\":\"None\"}"
#guard jsonOf "T" "Some(None)" == some "{\"_tag\":\"Some\",\"value\":{\"_tag\":\"None\"}}"
#guard jsonOf "D" "None" == some "null"
#guard jsonOf "D" "Some(None)" == some "{\"_tag\":\"None\"}"
#guard jsonOf "A" "None" == some "{\"_tag\":\"None\"}" && jsonOf "B" "Some(None)" == some "{\"_tag\":\"Some\",\"value\":{\"_tag\":\"None\"}}"
#guard jsonOf "N" "None" == some "{\"_tag\":\"None\"}" && jsonOf "N" "Some(None)" == some "{\"_tag\":\"Some\",\"value\":null}"
#guard readOf "D" "null" == some "None" && readOf "D" "{\"_tag\":\"None\"}" == some "Some(None)"
-- The prelude's `Bool` is `true`/`false`, by name; a schema's own `< False | True >` is a closed enum.
#guard jsonOf "Flag" "True" == some "true" && jsonOf "Bits" "True" == some "\"True\""
#guard jsonOf "OptFlag" "None" == some "null" && jsonOf "OptFlag" "Some(False)" == some "false"
#guard readOf "Flag" "true" == some "True" && readOf "Bits" "true" == none
-- A schema's own `closed < None | Some a >` is a variant like any other.
#guard jsonOf "Mine" "None" == some "{\"_tag\":\"None\"}" && jsonOf "Mine" "Some(5)" == some "{\"_tag\":\"Some\",\"value\":5}"
#guard readOf "Mine" "null" == none
-- A record payload with a field named `_tag` or `_args` has no schema-based form.
#guard jsonOf "Pay" "C {}" == none && readOf "Pay" "{\"_tag\":\"C\"}" == none
#guard jsonOf "Pay2" "C {}" == none && readOf "Pay2" "{\"_tag\":\"C\"}" == none
-- An unknown value's arguments are `_args`, self-describing; `args` is a member like any other.
#guard jsonOf "Shape" "Hexagon(1, \"a\")" == some "{\"_tag\":\"Hexagon\",\"_args\":[{\"_num\":\"1\"},\"a\"]}"
#guard readOf "Shape" "{\"_tag\":\"Hexagon\",\"_args\":[{\"_num\":\"1\"},\"a\"]}" == some "Hexagon(1,\"a\")"
#guard readOf "Shape" "{\"_tag\":\"Run\",\"args\":[1,2]}" == some "Run{args:[1,2]}"
#guard readOf "Shape" "{\"_tag\":\"Run\",\"_args\":[]}" == none && readOf "Shape" "{\"_tag\":\"Run\",\"_args\":[1]}" == none
#guard readOf "Shape" "{\"_tag\":\"Run\",\"_args\":[{\"_num\":\"1\"}],\"x\":2}" == some "Run{_args:[{_num:\"1\"}],x:2}"
-- `Any` is the self-describing value without the envelope, and accepts raw controls.
#guard jsonOf "Raw" "[1]" == some "[{\"_num\":\"1\"}]" && readOf "Raw" "{\"_haus\":1,\"_value\":\"x\"}" == none
#guard readOf "Raw" "\"a\u007F\u202Eb\"" == some "\"a\\u{7F}\\u{202E}b\""
-- An `Int` string within the number limit (§7): 1000 characters, sign included; its hex form doesn't count.
private def readCode (t : String) (json : String) : Option Code :=
  match readJson {} testEnv (.ref t) json.toList with
  | .error e => e.code
  | .ok _ => none
#guard readCode "Big" ("\"" ++ toString (10 ^ 999) ++ "\"") == none
#guard readCode "Big" ("\"-" ++ toString (10 ^ 998) ++ "\"") == none
#guard readCode "Big" ("\"" ++ toString (10 ^ 1000) ++ "\"") == some .numberTooLong
#guard readCode "Big" ("\"-" ++ toString (10 ^ 999) ++ "\"") == some .numberTooLong
-- A member a tagged form doesn't have is `unexpected-member` at that member, as an unknown field is (§16.3 "Places").
private def readPlace (t : String) (json : String) : Option String :=
  match readJson {} testEnv (.ref t) json.toList with
  | .error e => some e.place
  | .ok _ => none
#guard readPlace "Shape" "{\"_tag\":\"Empty\",\"x\":1}" == some "$.x"
#guard readCode "Shape" "{\"_tag\":\"Empty\",\"x\":1}" == some .unexpectedMember
-- A field that a closed record doesn't list is `unknown-field` when it is written, `invalid-secret` in a `Secret`; an open record leaves it out.
private def fieldEnv : Env := ⟨[("C", .record true [.mk "id" false .string, .mk "k" true (.secret (.record true [.mk "a" false .string]))]),
  ("V", .variant true [.record "K" true [.mk "a" false .string], .record "O" false [.mk "a" false .string]])]⟩
private def writtenJson (t : String) (x : Typed) : String :=
  match writeJson fieldEnv (.ref t) x with
  | .ok j => String.ofList j
  | .error e => s!"{(e.code.map Code.name).getD "-"} {e.place}"
#guard writtenJson "C" (.record [("id", .str "x"), ("extra", .str "y")]) == "unknown-field $.extra"
#guard writtenJson "C" (.record [("id", .str "x"), ("k", .secret (.record [("a", .str "x"), ("hunter2", .str "y")]))]) == "invalid-secret $.k"
#guard writtenJson "V" (.case "K" [.record [("a", .str "x"), ("extra", .str "y")]]) == "unknown-field $.extra"
#guard writtenJson "V" (.case "O" [.record [("a", .str "x"), ("extra", .str "y")]]) == "{\"_tag\":\"O\",\"a\":\"x\"}"
-- Encoding checks the value against the limits (§9.8): an `Any` deeper than the depth limit, an unknown
-- value's long tag, an integer longer than the number limit.
private def encodeCode (L : Limits) (x : Typed) : Option Code :=
  match encodeChecked L x with
  | .error e => e.code
  | .ok _ => none
#guard encodeCode { maxDepth := 2 } (.any (.arr [.arr [.arr []]])) == some .nestingTooDeep
#guard encodeCode { maxDepth := 3 } (.any (.arr [.arr [.arr []]])) == none
#guard encodeCode { maxTextLength := 3 } (.unknown "Abcd" []) == some .textTooLong
#guard encodeCode {} (.int (10 ^ 1000)) == some .numberTooLong && encodeCode {} (.int (10 ^ 999)) == none
-- The length as it is written out, and two (§7.2): `[[],[]]` has 9.
#guard encodeCode { maxTextLength := 8 } (.any (.arr [.arr [], .arr []])) == some .textTooLong
#guard encodeCode { maxTextLength := 9 } (.any (.arr [.arr [], .arr []])) == none
#guard encodeCode { maxTextLength := 9, maxDepth := 1 } (.any (.arr [.arr [], .arr []])) == some .nestingTooDeep
-- The text limit counts the characters of the text (§16, "Limits"). What the text holds has no
-- other limit of length: base64 is shorter than its bytes in haus.
private def limitEnv : Env := ⟨[("M", .map .string), ("B", .bytes)]⟩
private def limitCode (t : String) (json : String) : Option Code :=
  match readJson { maxTextLength := 10 } limitEnv (.ref t) json.toList with
  | .error e => e.code
  | .ok _ => none
#guard limitCode "M" "{\"ab\":\"c\"}" == none && limitCode "M" "{\"ab\":\"cd\"}" == some .textTooLong
#guard limitCode "B" "\"AAAAAAAA\"" == none && limitCode "B" "\"AAAAAAAA\" " == some .textTooLong

-- What is over a limit is at its place in the JSON (§16.3 "Places"): a number in a string at the string, a level at
-- the JSON of its value, inside a secret at the secret.
private def placeEnv : Env := ⟨[("R", .record false [.mk "d" true .decimal, .mk "a" true (.array (.ref "R")),
  .mk "v" true (.variant false [.positional "Two" [.decimal, .ref "R"], .positional "One" [.decimal]]),
  .mk "m" true (.map .any), .mk "s" true (.secret .decimal)])]⟩
private def limitPlace (json : String) : Option (String × Option Code) :=
  match readJson { maxDepth := 3 } placeEnv (.ref "R") json.toList with
  | .error e => some (e.place, e.code)
  | .ok _ => none
#guard limitPlace "{\"x\": 1, \"d\": \"1e6145\"}" == some ("$.d", some .exponentTooLarge)
#guard limitPlace "{\"a\": [{}, {\"d\": \"1e6145\"}]}" == some ("$.a[1].d", some .exponentTooLarge)
#guard limitPlace "{\"a\": [{\"a\": []}]}" == some ("$.a[0].a", some .nestingTooDeep) && limitPlace "{\"a\": [{}]}" == none
#guard limitPlace "{\"v\": {\"_tag\": \"Two\", \"values\": [\"1\", {\"d\": \"1e6145\"}]}}" == some ("$.v.values[1].d", some .exponentTooLarge)
#guard limitPlace "{\"a\": [{\"v\": {\"_tag\": \"One\", \"value\": \"1\"}}]}" == some ("$.a[0].v", some .nestingTooDeep)
#guard limitPlace "{\"v\": {\"_tag\": \"New\", \"x\": [[]]}}" == some ("$.v.x[0]", some .nestingTooDeep)
#guard limitPlace "{\"m\": {\"k\": {\"_tag\": \"T\", \"_args\": [[]]}}}" == some ("$.m.k._args[0]", some .nestingTooDeep)
#guard limitPlace "{\"s\": \"1e6145\"}" == some ("$.s", some .invalidSecret)

-- What has no JSON form is at its place in the value (§15): the case, an argument, or the secret around it.
private def oddEnv : Env := ⟨[("Odd", .variant false [.record "Odd" false [.mk "_tag" false (.int (.signed 32))]]),
  ("In", .variant false [.record "In" false [.mk "a" false (.ref "Odd")]]), ("Arg", .variant false [.positional "Arg" [.ref "Odd"]]),
  ("Sec", .record false [.mk "s" false (.secret (.ref "Odd"))])]⟩
private def writePlace (t : String) (v : Value) : Option (String × Option Code) :=
  match decode oddEnv (.ref t) v >>= toJsonRevealed oddEnv (.ref t) with
  | .error e => some (e.place, e.code)
  | .ok _ => none
private def odd : Value := .variant "Odd" [.record [("_tag", .num "1")]]
#guard writePlace "Odd" odd == some ("$", some .noJsonForm)
#guard writePlace "In" (.variant "In" [.record [("a", odd)]]) == some ("$.a", some .noJsonForm)
#guard writePlace "Arg" (.variant "Arg" [odd]) == some ("$[0]", some .noJsonForm)
#guard writePlace "Sec" (.record [("s", odd)]) == some ("$.s", some .invalidSecret)

end Haus.Schema
