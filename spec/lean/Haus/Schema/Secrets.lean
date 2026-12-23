import Haus.Schema.Correct

/-!
# Encoding a secret (spec §15, "Encoding a secret")

A secret is not a haus value of the program: `Typed.secret` exists only in a
decoded result, and `Value` has no such node (§15, `decode.secret.not-a-value`).
An encoder refuses a secret by default, with `cannot-encode` at the secret
(`encodeWith env t false`); with `revealSecrets` (`encodeWith env t true`) it
writes every secret in full, as `encode` does, and the value it gives is
ordinary data.

`secretAt env t x` is the place of the first secret in a value `x` decoded
with the type `t`, in the order of the value, with the steps of §15: a
record case's fields are steps from the case itself, so the type is needed
to tell a record case from a positional argument that is a record. The
schema-based JSON writer refuses a secret the same way, at the same place
(`Json.SchemaBased`'s runners use `secretAt` before writing).
-/

namespace Haus.Schema
open Haus

mutual
/-- The place of the first secret in `x`, decoded with the type `t`; `none` if it holds none. -/
def secretAt (env : Env) (t : Ty) : Typed → Option (List Seg)
  | .secret _ => some []
  | .arr xs =>
    match whnf env env.fuel t with
    | .ok (_, .array e) => secretItems env e 0 xs
    | _ => none
  | .map fs =>
    match whnf env env.fuel t with
    | .ok (_, .map e) => secretEntries env e fs
    | _ => none
  | .record fs =>
    match whnf env env.fuel t with
    | .ok (_, .record _ fields) => secretFields env fields fs
    | _ => none
  | .case tag args =>
    match whnf env env.fuel t with
    | .ok (_, .variant _ cases) =>
      match caseOf? env cases tag with
      -- A record case: its fields are steps from the case itself (§15).
      | some (.record _ cl fields) => secretOne env (.record cl fields) args
      | some (.positional _ ts) => secretArgs env tag 0 ts args
      | _ => none
    | _ => none
  | _ => none

/-- The only argument of a record case. -/
def secretOne (env : Env) (t : Ty) : List Typed → Option (List Seg)
  | [x] => secretAt env t x
  | _ => none

def secretItems (env : Env) (t : Ty) (i : Nat) : List Typed → Option (List Seg)
  | [] => none
  | x :: xs =>
    match secretAt env t x with
    | some p => some (.index i :: p)
    | none => secretItems env t (i + 1) xs

def secretEntries (env : Env) (t : Ty) : List (String × Typed) → Option (List Seg)
  | [] => none
  | (k, x) :: fs =>
    match secretAt env t x with
    | some p => some (.key k :: p)
    | none => secretEntries env t fs

def secretFields (env : Env) (fields : List Field) : List (String × Typed) → Option (List Seg)
  | [] => none
  | (k, x) :: fs =>
    match (fieldOf? fields k).bind fun f => secretAt env f.ty x with
    | some p => some (.key k :: p)
    | none => secretFields env fields fs

def secretArgs (env : Env) (tag : String) (i : Nat) : List Ty → List Typed → Option (List Seg)
  | t :: ts, x :: xs =>
    match secretAt env t x with
    | some p => some (.arg tag i :: p)
    | none => secretArgs env tag (i + 1) ts xs
  | _, _ => none
end

/-- The error for a secret encoded without `revealSecrets`: its place, nothing of the value. -/
def secretRefused (p : List Seg) : Error :=
  { path := p, reason := "a secret, written only with revealSecrets (the value is not shown)", code := some .cannotEncode }

/--
**Encoding with or without `revealSecrets`** (§15, "Encoding a secret"), of
a value decoded with the type `t`: without it, a secret is refused, at the
first one; with it, every secret is written in full.
-/
def encodeWith (env : Env) (t : Ty) (reveal : Bool) (x : Typed) : Except Error Value :=
  if reveal then .ok (encode x)
  else match secretAt env t x with
    | some p => .error (secretRefused p)
    | none => .ok (encode x)

/-- With `revealSecrets`, encoding is `encode`: every secret written in full. -/
theorem encodeWith_reveal (env : Env) (t : Ty) (x : Typed) : encodeWith env t true x = .ok (encode x) := rfl

/-- A value without a secret encodes alike with and without the option. -/
theorem encodeWith_no_secret {env : Env} {t : Ty} {x : Typed} (h : secretAt env t x = none) (reveal : Bool) :
    encodeWith env t reveal x = .ok (encode x) := by
  cases reveal <;> simp [encodeWith, h]

/-- Without the option, a secret is `cannot-encode` at its place. -/
theorem encodeWith_secret {env : Env} {t : Ty} {x : Typed} {p : List Seg} (h : secretAt env t x = some p) :
    encodeWith env t false x = .error (secretRefused p) := by
  simp [encodeWith, h]

/-! ## Completeness: no secret can slip past `secretAt` -/

mutual
/-- Whether a decoded value holds any `Secret` node at any depth. -/
def Typed.hasSecret : Typed → Bool
  | .secret _ => true
  | .arr xs => hasSecretList xs
  | .map fs => hasSecretFields fs
  | .record fs => hasSecretFields fs
  | .case _ xs => hasSecretList xs
  | _ => false

def hasSecretList : List Typed → Bool
  | [] => false
  | x :: xs => x.hasSecret || hasSecretList xs

def hasSecretFields : List (String × Typed) → Bool
  | [] => false
  | (_, x) :: fs => x.hasSecret || hasSecretFields fs
end

mutual
private theorem dec_secretAt_none (env : Env) :
    ∀ {t v x}, Dec env t v x → secretAt env t x = none → x.hasSecret = false
  | _, _, _, .intro hw hc, hs => by
    rename_i s c x₀
    cases s with
    | succ s' => simp [Typed.hide, secretAt] at hs
    | zero =>
      simp only [Typed.hide] at hs ⊢
      cases hc with
      | string _ | bytes _ | int _ _ | float _ | floatTag _ | decimal _ | any _ | time _ | uuid _ | unknown _ | bare _ =>
        rfl
      | array hi =>
        simp only [secretAt, hw] at hs
        exact items_secretAt_none env hi 0 hs
      | map he =>
        simp only [secretAt, hw] at hs
        exact entries_secretAt_none env he hs
      | record _ hf =>
        simp only [secretAt, hw] at hs
        exact fields_secretAt_none env hf hs
      | recordCase hcase hdec =>
        simp only [secretAt, hw, hcase, secretOne] at hs
        simp [Typed.hasSecret, hasSecretList, dec_secretAt_none env hdec hs]
      | positional hcase ha =>
        simp only [secretAt, hw, hcase] at hs
        exact args_secretAt_none env ha _ 0 hs

private theorem items_secretAt_none (env : Env) :
    ∀ {t xs ys}, Items env t xs ys → ∀ i, secretItems env t i ys = none → hasSecretList ys = false
  | _, _, _, .nil, _, _ => rfl
  | _, _, _, .cons (t := t) (y := y) hd hr, i, hs => by
    simp only [secretItems] at hs
    cases h1 : secretAt env t y with
    | some _ => simp [h1] at hs
    | none =>
      simp only [h1] at hs
      simp [hasSecretList, dec_secretAt_none env hd h1, items_secretAt_none env hr (i + 1) hs]

private theorem entries_secretAt_none (env : Env) :
    ∀ {t fs ys}, Entries env t fs ys → secretEntries env t ys = none → hasSecretFields ys = false
  | _, _, _, .nil, _ => rfl
  | _, _, _, .cons (t := t) (y := y) hd hr, hs => by
    simp only [secretEntries] at hs
    cases h1 : secretAt env t y with
    | some _ => simp [h1] at hs
    | none =>
      simp only [h1] at hs
      simp [hasSecretFields, dec_secretAt_none env hd h1, entries_secretAt_none env hr hs]

private theorem fields_secretAt_none (env : Env) :
    ∀ {closed fields fs ys}, Fields env closed fields fs ys → secretFields env fields ys = none → hasSecretFields ys = false
  | _, _, _, _, .nil, _ => rfl
  | _, _, _, _, .skip _ hr, hs => fields_secretAt_none env hr hs
  | _, _, _, _, .keep (f := f) (y := y) hfo hd hr, hs => by
    simp only [secretFields, hfo, Option.bind_some] at hs
    cases h1 : secretAt env f.ty y with
    | some _ => simp [h1] at hs
    | none =>
      simp only [h1] at hs
      simp [hasSecretFields, dec_secretAt_none env hd h1, fields_secretAt_none env hr hs]

private theorem args_secretAt_none (env : Env) :
    ∀ {ts xs ys}, Args env ts xs ys → ∀ tag i, secretArgs env tag i ts ys = none → hasSecretList ys = false
  | _, _, _, .nil, _, _, _ => rfl
  | _, _, _, .cons (t := t) (y := y) hd hr, tag, i, hs => by
    simp only [secretArgs] at hs
    cases h1 : secretAt env t y with
    | some _ => simp [h1] at hs
    | none =>
      simp only [h1] at hs
      simp [hasSecretList, dec_secretAt_none env hd h1, args_secretAt_none env hr tag (i + 1) hs]
end

/-- **Completeness of `secretAt`**: if `secretAt` finds no secret in a decoded value, the value contains none at any depth. -/
theorem secretAt_none_noSecret {env : Env} {t : Ty} {v : Value} {x : Typed}
    (hd : decode env t v = .ok x) (hs : secretAt env t x = none) : x.hasSecret = false :=
  dec_secretAt_none env (decode_iff.mp hd) hs

/-- **No secret leaks without `revealSecrets`**: encoding a decoded value with `reveal = false` succeeds only if it holds no `Secret` anywhere. -/
theorem encodeWith_no_secret_leak {env : Env} {t : Ty} {v : Value} {x : Typed} {w : Value}
    (hd : decode env t v = .ok x) (he : encodeWith env t false x = .ok w) : x.hasSecret = false := by
  unfold encodeWith at he
  simp only [Bool.false_eq_true, ↓reduceIte] at he
  cases hs : secretAt env t x with
  | some p => simp [hs] at he
  | none => exact secretAt_none_noSecret hd hs

/-! ## Examples -/

private def env : Env := ⟨[("Key", .secret .string),
  ("Config", .record false [.mk "name" false .string, .mk "key" false (.ref "Key"), .mk "pin" true (.secret (.int .int))]),
  ("Vault", .map (.secret (.record false [.mk "id" false (.int .int)]))),
  ("Box", .variant true [.positional "Box" [.secret (.record false [.mk "w" false (.int .int)])]]),
  ("Shape", .variant true [.record "Circle" false [.mk "r" false (.ref "Key")]])]⟩

private def placeOf (t : String) (src : String) : Option String :=
  match Parser.parse {} src.toList with
  | .ok [v] =>
    match decode env (.ref t) v with
    | .ok x =>
      match encodeWith env (.ref t) false x with
      | .error e => some e.place
      | .ok _ => none
    | .error _ => none
  | _ => none

#guard placeOf "Key" "\"sk-1\"" == some "$"
#guard placeOf "Config" "{ name: \"a\", key: \"sk-1\" }" == some "$.key"
#guard placeOf "Config" "{ pin: 1, name: \"a\", key: \"sk-1\" }" == some "$.pin"
#guard placeOf "Vault" "{ a: { id: 1 } }" == some "$.a"
#guard placeOf "Vault" "{}" == none
#guard placeOf "Box" "Box { w: 1 }" == some "$[0]"
-- A record case's fields are steps from the case itself.
#guard placeOf "Shape" "Circle { r: \"x\" }" == some "$.r"

end Haus.Schema
