import Haus.Schema.Correct

/-!
# Writing a field that the type doesn't list (spec §15, "Encoding")

A value that decoding gave has the fields its type lists and no others, but
`Typed.record` can hold any (a map or a value tree of a host language can,
too). `listed env t x` is `x` as an encoder writes it with the type `t`: a
field that a `closed` record doesn't list is `unknown-field`, at the field,
as in decoding, and one that an open record doesn't list is left out. Inside
a `Secret` the error is `invalid-secret`, at the secret, and doesn't name the
field. `encodeWith` (`Haus.Schema.Secrets`) and `toJson` (`Haus.Json.SchemaBased`)
write `listed env t x`.

It looks at the fields only: a value of another kind than `t` is left as it is.
`Dec.listed`: a decoded value is written as it is.
-/

namespace Haus.Schema
open Haus

mutual
/-- `x` with the fields that the type `t` lists, or the error of the first field that a closed record doesn't. -/
def listed (env : Env) (t : Ty) : Typed → Except Error Typed
  | .secret x =>
    match listed env t x with
    | .ok y => .ok (.secret y)
    | .error _ => .error (secretError (match whnf env env.fuel t with | .ok (_, c) => c | .error _ => t))
  | .arr xs =>
    match whnf env env.fuel t with
    | .ok (_, .array e) => (listedItems env e 0 xs).map .arr
    | _ => .ok (.arr xs)
  | .map fs =>
    match whnf env env.fuel t with
    | .ok (_, .map e) => (listedEntries env e fs).map .map
    | _ => .ok (.map fs)
  | .record fs =>
    match whnf env env.fuel t with
    | .ok (_, .record closed fields) => (listedFields env closed fields fs).map .record
    | _ => .ok (.record fs)
  | .case tag args =>
    match whnf env env.fuel t with
    | .ok (_, .variant _ cases) =>
      match caseOf? env cases tag with
      -- A record case: its fields are steps from the case itself (§15).
      | some (.record _ cl fields) => (listedOne env (.record cl fields) args).map (.case tag)
      | some (.positional _ ts) => (listedArgs env tag 0 ts args).map (.case tag)
      | _ => .ok (.case tag args)
    | _ => .ok (.case tag args)
  | x => .ok x

/-- The only argument of a record case. -/
def listedOne (env : Env) (t : Ty) : List Typed → Except Error (List Typed)
  | [x] => (listed env t x).map ([·])
  | xs => .ok xs

def listedItems (env : Env) (t : Ty) (i : Nat) : List Typed → Except Error (List Typed)
  | [] => .ok []
  | x :: xs => do
    let y ← under (.index i) (listed env t x)
    let ys ← listedItems env t (i + 1) xs
    return y :: ys

def listedEntries (env : Env) (t : Ty) : List (String × Typed) → Except Error (List (String × Typed))
  | [] => .ok []
  | (k, x) :: fs => do
    let y ← under (.key k) (listed env t x)
    let ys ← listedEntries env t fs
    return (k, y) :: ys

/-- A record's fields: each one the type lists; the others left out, or an error if closed (as `decodeFields`). -/
def listedFields (env : Env) (closed : Bool) (fields : List Field) :
    List (String × Typed) → Except Error (List (String × Typed))
  | [] => .ok []
  | (k, x) :: fs =>
    match fieldOf? fields k with
    | some f => do
      let y ← under (.key k) (listed env f.ty x)
      let ys ← listedFields env closed fields fs
      return (k, y) :: ys
    | none =>
      if closed then .error { path := [.key k], reason := "not a field of this closed record", code := some .unknownField }
      else listedFields env closed fields fs

def listedArgs (env : Env) (tag : String) (i : Nat) : List Ty → List Typed → Except Error (List Typed)
  | t :: ts, x :: xs => do
    let y ← under (.arg tag i) (listed env t x)
    let ys ← listedArgs env tag (i + 1) ts xs
    return y :: ys
  | _, xs => .ok xs
end

/-! ## A decoded value has only fields its type lists -/

theorem listed_hide {env : Env} {t : Ty} {x : Typed} (h : listed env t x = .ok x) :
    ∀ s, listed env t (x.hide s) = .ok (x.hide s)
  | 0 => h
  | s + 1 => by simp only [Typed.hide, listed, listed_hide h s]

mutual
/-- **A decoded value is written as it is**: it holds no field that its type doesn't list. -/
theorem Dec.listed {env : Env} : ∀ {t v x}, Dec env t v x → listed env t x = .ok x
  | _, _, _, .intro hw hc => by
    refine listed_hide ?_ _
    cases hc with
    | string _ | bytes _ | int _ _ | float _ | floatTag _ | decimal _ | any _ | time _ | uuid _ | unknown _ =>
      simp only [Schema.listed]
    | bare hcase => simp only [Schema.listed, hw, hcase]
    | array hi => simp only [Schema.listed, hw, Items.listed hi 0, Except.map]
    | map he => simp only [Schema.listed, hw, Entries.listed he, Except.map]
    | record _ hf => simp only [Schema.listed, hw, Fields.listed hf, Except.map]
    | recordCase hcase hdec => simp only [Schema.listed, hw, hcase, listedOne, Dec.listed hdec, Except.map]
    | positional hcase ha => simp only [Schema.listed, hw, hcase, Args.listed ha _ 0, Except.map]

theorem Items.listed {env : Env} : ∀ {t xs ys}, Items env t xs ys → ∀ i, listedItems env t i ys = .ok ys
  | _, _, _, .nil, _ => rfl
  | _, _, _, .cons hd hr, i => by simp only [listedItems, Dec.listed hd, Items.listed hr (i + 1)]; rfl

theorem Entries.listed {env : Env} : ∀ {t fs ys}, Entries env t fs ys → listedEntries env t ys = .ok ys
  | _, _, _, .nil => rfl
  | _, _, _, .cons hd hr => by simp only [listedEntries, Dec.listed hd, Entries.listed hr]; rfl

theorem Fields.listed {env : Env} : ∀ {closed fields fs ys}, Fields env closed fields fs ys → listedFields env closed fields ys = .ok ys
  | _, _, _, _, .nil => rfl
  | _, _, _, _, .skip _ hr => Fields.listed hr
  | _, _, _, _, .keep hfo hd hr => by simp only [listedFields, hfo, Dec.listed hd, Fields.listed hr]; rfl

theorem Args.listed {env : Env} : ∀ {ts xs ys}, Args env ts xs ys → ∀ tag i, listedArgs env tag i ts ys = .ok ys
  | _, _, _, .nil, _, _ => rfl
  | _, _, _, .cons hd hr, tag, i => by simp only [listedArgs, Dec.listed hd, Args.listed hr tag (i + 1)]; rfl
end

/-- `Dec.listed` for the decoder. -/
theorem decode_listed {env : Env} {t : Ty} {v : Value} {x : Typed} (h : decode env t v = .ok x) : listed env t x = .ok x :=
  (decode_iff.mp h).listed

/-! ## What is written has only listed fields -/

theorem listedFields_keys {env : Env} {closed : Bool} {fields : List Field} :
    ∀ {fs ys : List (String × Typed)}, listedFields env closed fields fs = .ok ys →
      (∀ p ∈ ys, (fieldOf? fields p.1).isSome) ∧ (closed = true → ys.map (·.1) = fs.map (·.1))
  | [], _, h => by cases h; simp
  | (k, x) :: fs, ys, h => by
    unfold listedFields at h
    split at h
    · next f hf =>
      simp only [bind_ok] at h
      obtain ⟨y, _, ys', hys, h⟩ := h
      cases h
      obtain ⟨h1, h2⟩ := listedFields_keys hys
      refine ⟨fun p hp => ?_, fun hc => by simp [h2 hc]⟩
      rcases List.mem_cons.mp hp with rfl | hp
      · simp [hf]
      · exact h1 p hp
    · split at h
      · cases h
      · next hc =>
        obtain ⟨h1, _⟩ := listedFields_keys h
        exact ⟨h1, fun h => absurd h hc⟩

/-- **A closed record is written only when it lists every field** (§15): a record with another field is an error. -/
theorem listed_closed {env : Env} {t : Ty} {s : Nat} {fields : List Field} {fs : List (String × Typed)} {y : Typed}
    (hw : whnf env env.fuel t = .ok (s, .record true fields)) (h : listed env t (.record fs) = .ok y) :
    ∀ p ∈ fs, (fieldOf? fields p.1).isSome := by
  simp only [listed, hw, map_ok] at h
  obtain ⟨ys, h, _⟩ := h
  obtain ⟨h1, h2⟩ := listedFields_keys h
  intro p hp
  have : p.1 ∈ ys.map (·.1) := h2 rfl ▸ List.mem_map_of_mem hp
  obtain ⟨q, hq, e⟩ := List.mem_map.mp this
  exact e ▸ h1 q hq

end Haus.Schema
