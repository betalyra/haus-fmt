import Haus.Compiled.Proofs.Weighing
import Haus.Compiled.Proofs.Checking

/-!
# How many pieces a value has (core §7.1, "Memory of readers")

A **piece** is what an implementation has to hold something for: a value, an
entry of an array, of a payload or of a record, and each character or byte of
a text (a string, a number, a tag, a key). `Value.pieces` counts those of
what `parse` returns, `Typed.pieces` those of what `decode` returns: the
structures themselves, not a model of them.

`parse_pieces`: the values of a text have at most `3 · n + 1` pieces.
`decode_pieces`: a decoded value has at most the pieces of the value, and 6
more for each value in it (itself decoded, an `Any` around it, and up to 4
`Secret`s, 5 for a schema that no loading has checked), whatever the schema
is: a field that is missing adds nothing.
-/

set_option autoImplicit false

namespace Haus

mutual
/-- The pieces of a value: itself, its characters or bytes, and each part with its place in it. -/
def Value.pieces : Value → Nat
  | .num s | .str s => 1 + s.length
  | .bytes bs => 1 + bs.length
  | .arr xs => 1 + Value.piecesList xs
  | .record fs => 1 + Value.piecesFields fs
  | .variant t xs => 1 + t.length + Value.piecesList xs
def Value.piecesList : List Value → Nat
  | [] => 0
  | x :: xs => 1 + x.pieces + Value.piecesList xs
def Value.piecesFields : List (String × Value) → Nat
  | [] => 0
  | (k, x) :: fs => 1 + k.length + x.pieces + Value.piecesFields fs
end

mutual
/--
The pieces of a decoded value. An integer has its decimal digits; a float is
one piece, as it has a fixed size (at most 53 bits and an exponent); a
`Secret` is one around what it holds.
-/
def Schema.Typed.pieces : Schema.Typed → Nat
  | .int n => 1 + (Nat.toDigits 10 n.natAbs).length
  | .float _ _ => 1
  | .decimal s | .str s | .time _ s | .uuid s => 1 + s.length
  | .bytes bs => 1 + bs.length
  | .any v => 1 + v.pieces
  | .secret x => 1 + x.pieces
  | .arr xs => 1 + Schema.Typed.piecesList xs
  | .map fs | .record fs => 1 + Schema.Typed.piecesFields fs
  | .case t xs => 1 + t.length + Schema.Typed.piecesList xs
  | .unknown t xs => 1 + t.length + Value.piecesList xs
def Schema.Typed.piecesList : List Schema.Typed → Nat
  | [] => 0
  | x :: xs => 1 + x.pieces + Schema.Typed.piecesList xs
def Schema.Typed.piecesFields : List (String × Schema.Typed) → Nat
  | [] => 0
  | (k, x) :: fs => 1 + k.length + x.pieces + Schema.Typed.piecesFields fs
end

namespace Compiled
open Haus.Schema Haus.Grammar Parse

/-! ## Parsing -/

/-- A number's literal, written the normal way, has at most two characters for each that it was written with. -/
theorem normalizeNumber_twice (lit : Text) : (normalizeNumber lit).length ≤ 2 * lit.length := by
  have body : ∀ (neg : Bool) (body : Text), (normalizeBody neg body).length ≤ 2 * body.length + (if neg then 1 else 0) := by
    intro neg body
    have hf := Linear.filter_length_le (· != '_') body
    unfold normalizeBody
    have hs : (signText neg).length = if neg then 1 else 0 := by cases neg <;> rfl
    split
    · next ds h =>
      rw [h] at hf
      have := Linear.repr_length_le (by omega : 16 ≤ 16) ds
      simp only [String.length_append, List.length_cons] at *
      omega
    · next ds h =>
      rw [h] at hf
      have := Linear.repr_length_le (by omega : 2 ≤ 16) ds
      simp only [String.length_append, List.length_cons] at *
      omega
    · have hm := Linear.takeWhile_dropWhile_length (fun c => c != 'e' && c != 'E') (body.filter (· != '_'))
      have hneg : (if neg = true then ['-'] else []).length = if neg then 1 else 0 := by cases neg <;> rfl
      simp only [String.length_ofList, List.length_append]
      cases hd : List.dropWhile (fun c => c != 'e' && c != 'E') (List.filter (fun x => x != '_') body) with
      | nil => simp only [hd, List.length_nil] at *; omega
      | cons x e =>
        have := Linear.normalizeExponent_length e
        simp only [hd, List.length_cons] at *
        omega
  unfold normalizeNumber
  split
  · next r => have := body true r; simp only [List.length_cons]; simp at this; omega
  · have := body false lit; simpa using this

mutual
theorem val_pieces {L : Limits} {n : Nat} {t : Text} {v : Value} : Val L n t v → 1 ≤ t.length ∧ v.pieces ≤ 3 * t.length
  | .number _ t h => by
    have h1 := numberLit_pos h
    have h2 := normalizeNumber_twice t
    simp only [Value.pieces]; omega
  | .string _ _ _ h => by have := basicString_length h; simp only [Value.pieces]; omega
  | .blockString _ _ _ h => by
    cases h with
    | mk sp nl content indent ss _ _ _ h _ _ =>
      have h1 := blockLines_length h
      have h2 : (blockText ss).length = (List.intercalate ['\n'] ss).length := by simp [blockText]
      simp only [Value.pieces, h2, List.length_append, List.length_cons]; omega
  | .bytes _ _ _ h _ => by have := byteChars_length h; simp only [Value.pieces, List.length_append, List.length_cons]; omega
  | .array _ _ _ hi => by have := items_pieces hi; simp only [Value.pieces, List.length_append, List.length_cons]; omega
  | .record _ _ _ hr => by have := record_pieces hr; simp only [Value.pieces]; omega
  | .tag _ _ ht _ => by have := tag_pos ht; simp only [Value.pieces, Value.piecesList, String.length_ofList]; omega
  | .payload _ _ _ _ _ ht _ _ hi _ => by
    have := tag_pos ht; have := items_pieces hi
    simp only [Value.pieces, String.length_ofList, List.length_append, List.length_cons]; omega
  | .recordPayload _ _ _ _ _ ht _ _ hr => by
    have := tag_pos ht; have := record_pieces hr
    simp only [Value.pieces, Value.piecesList, String.length_ofList, List.length_append]; omega

theorem items_pieces {L : Limits} {n : Nat} {t : Text} {xs : List Value} : Items L n t xs → Value.piecesList xs ≤ 3 * t.length + 1
  | .empty .. => by simp [Value.piecesList]
  | .some _ _ _ _ _ hi => by have := itemsFrom_pieces hi; simp only [List.length_append]; omega

theorem itemsFrom_pieces {L : Limits} {n : Nat} {t : Text} {xs : List Value} : ItemsFrom L n t xs → Value.piecesList xs ≤ 3 * t.length + 1
  | .last _ _ _ _ hv _ => by have := val_pieces hv; simp only [Value.piecesList, List.length_append]; omega
  | .lastComma _ _ _ _ _ hv _ _ => by have := val_pieces hv; simp only [Value.piecesList, List.length_append]; omega
  | .cons _ _ _ _ _ _ _ hv _ _ hi => by
    have := val_pieces hv; have := itemsFrom_pieces hi; simp only [Value.piecesList, List.length_append, List.length_cons]; omega

theorem record_pieces {L : Limits} {n : Nat} {t : Text} {fs : List (String × Value)} : Record L n t fs → Value.piecesFields fs + 5 ≤ 3 * t.length
  | .mk _ _ _ hf _ => by have := fields_pieces hf; simp only [List.length_append, List.length_cons, List.length_nil]; omega

theorem fields_pieces {L : Limits} {n : Nat} {t : Text} {fs : List (String × Value)} : Grammar.Fields L n t fs → Value.piecesFields fs ≤ 3 * t.length
  | .empty .. => by simp [Value.piecesFields]
  | .some _ _ _ _ _ hi => by have := fieldsFrom_pieces hi; simp only [List.length_append]; omega

theorem fieldsFrom_pieces {L : Limits} {n : Nat} {t : Text} {fs : List (String × Value)} : FieldsFrom L n t fs → Value.piecesFields fs ≤ 3 * t.length
  | .last _ _ _ _ hv _ => by have := field_pieces hv; simp only [Value.piecesFields, List.length_append] at *; omega
  | .lastComma _ _ _ _ _ hv _ _ => by have := field_pieces hv; simp only [Value.piecesFields, List.length_append] at *; omega
  | .cons _ _ _ _ _ _ _ hv _ _ hi => by
    have := field_pieces hv; have := fieldsFrom_pieces hi; simp only [Value.piecesFields, List.length_append, List.length_cons] at *; omega

theorem field_pieces {L : Limits} {n : Nat} {t : Text} {x : String × Value} : Field L n t x → 1 + x.1.length + x.2.pieces ≤ 3 * t.length
  | .mk _ _ _ _ _ _ _ hk _ _ hv => by have := val_pieces hv; have := key_length hk; simp only [List.length_append, List.length_cons]; omega
end

theorem fileItems_pieces {L : Limits} {t : Text} {xs : List Value} : FileItems L t xs → Value.piecesList xs ≤ 3 * t.length + 1
  | .last _ _ _ hv _ => by have := val_pieces hv; simp only [Value.piecesList, List.length_append]; omega
  | .lastComma _ _ _ _ hv _ _ => by have := val_pieces hv; simp only [Value.piecesList, List.length_append]; omega
  | .cons _ _ _ _ _ _ hv _ _ hi => by
    have := val_pieces hv; have := fileItems_pieces hi; simp only [Value.piecesList, List.length_append, List.length_cons]; omega

/--
**What a parser returns is linear in the text** (core §7.1): the values of a
text of `n` characters, with their characters, bytes, keys and list entries,
are at most `3 · n + 1` pieces, whatever the limits are.
-/
theorem parse_pieces {L : Limits} {input : Text} {vs : List Value} (h : Parser.parse L input = .ok vs) : Value.piecesList vs ≤ 3 * input.length + 1 := by
  cases (parse_correct L input vs).mp h with
  | empty => simp [Value.piecesList]
  | values b w t _ _ _ hi => have := fileItems_pieces hi; simp only [List.length_append]; omega

mutual
/-- A value has at least one piece for each value in it. -/
theorem values_le_pieces : ∀ v : Value, (measure v).1 ≤ v.pieces
  | .num _ | .str _ | .bytes _ => by simp only [measure, Value.pieces]; omega
  | .arr xs => by have := valuesList_le_pieces xs; simp only [measure, Value.pieces]; omega
  | .record fs => by have := valuesFields_le_pieces fs; simp only [measure, Value.pieces]; omega
  | .variant _ xs => by have := valuesList_le_pieces xs; simp only [measure, Value.pieces]; omega
theorem valuesList_le_pieces : ∀ xs : List Value, (measureList xs).1 ≤ Value.piecesList xs
  | [] => by simp [measureList]
  | x :: xs => by have := values_le_pieces x; have := valuesList_le_pieces xs; simp only [measureList, Value.piecesList]; omega
theorem valuesFields_le_pieces : ∀ fs : List (String × Value), (measureFields fs).1 ≤ Value.piecesFields fs
  | [] => by simp [measureFields]
  | (_, x) :: fs => by have := values_le_pieces x; have := valuesFields_le_pieces fs; simp only [measureFields, Value.piecesFields]; omega
end

/-! ## Decoding -/

/-- `Q` holds for the answer of `x`, if it has one. -/
def Yields {α : Type} (x : DM α) (Q : α → Prop) : Prop := ∀ m a m', x m = .ok a m' → Q a

section
variable {α β : Type} {T : Types} {R : Ruled}

theorem Yields.pure {a : α} {Q : α → Prop} (h : Q a) : Yields (Pure.pure a) Q := fun _ _ _ e => by cases e; exact h
theorem Yields.throw {e : DErr} {Q : α → Prop} : Yields (throw e) Q := fun _ _ _ h => by cases h
theorem Yields.reject {c : Code} {r : String} {Q : α → Prop} : Yields (Compiled.reject c r) Q := fun _ _ _ h => by cases h
theorem Yields.any {x : DM α} : Yields x fun _ => True := fun _ _ _ _ => trivial
theorem Yields.bind {x : DM α} {f : α → DM β} {P : α → Prop} {Q : β → Prop} (hx : Yields x P) (hf : ∀ a, P a → Yields (f a) Q) : Yields (x >>= f) Q := by
  intro m b m' h
  simp only [Bind.bind, EStateM.bind] at h
  cases e : x m with
  | ok a m1 => rw [e] at h; exact hf a (hx _ _ _ e) _ _ _ h
  | error e' m1 => rw [e] at h; cases h
/-- A part whose answer doesn't matter comes first. -/
theorem Yields.after {x : DM α} {f : α → DM β} {Q : β → Prop} (hf : ∀ a, Yields (f a) Q) : Yields (x >>= f) Q := Yields.any.bind fun a _ => hf a
theorem Yields.under {x : DM α} {s : Schema.Seg} {Q : α → Prop} (hx : Yields x Q) : Yields (Compiled.under s x) Q := by
  intro m a m' h
  unfold Compiled.under at h
  cases e : x m with
  | ok b m1 => rw [e] at h; cases h; exact hx _ _ _ e
  | error e' m1 => rw [e] at h; cases h

def DecodeSmall (T : Types) (R : Ruled) (v : Value) : Prop := ∀ p, Yields (decode T R p v) fun x => x.pieces ≤ v.pieces + 6 * (measure v).1

theorem items_small : ∀ (xs : List Value) (p : Pos) (i : Nat), (∀ x ∈ xs, DecodeSmall T R x) →
    Yields (items T R p i xs) fun ys => Typed.piecesList ys ≤ Value.piecesList xs + 6 * (measureList xs).1
  | [], _, _, _ => by rw [items]; exact .pure (by simp [Typed.piecesList])
  | x :: xs, p, i, h => by
    rw [items]
    refine (h x List.mem_cons_self p).under.bind fun y hy => (items_small xs p (i + 1) fun y hy => h y (List.mem_cons_of_mem _ hy)).bind fun ys hys => .pure ?_
    simp only [Typed.piecesList, Value.piecesList, measureList]; omega

theorem entries_small : ∀ (fs : List (String × Value)) (p : Pos), (∀ f ∈ fs, DecodeSmall T R f.2) →
    Yields (entries T R p fs) fun ys => Typed.piecesFields ys ≤ Value.piecesFields fs + 6 * (measureFields fs).1
  | [], _, _ => by rw [entries]; exact .pure (by simp [Typed.piecesFields])
  | (k, x) :: fs, p, h => by
    rw [entries]
    refine .after fun _ => (h _ List.mem_cons_self p).under.bind fun y hy => (entries_small fs p fun y hy => h y (List.mem_cons_of_mem _ hy)).bind fun ys hys => .pure ?_
    simp only [Typed.piecesFields, Value.piecesFields, measureFields] at *; omega

theorem recordFields_small {inst : Nat} {closed : Bool} {fields : Array CField} {index : Std.HashMap Nat Nat} : ∀ (fs : List (String × Value)),
    (∀ f ∈ fs, DecodeSmall T R f.2) → Yields (recordFields T R inst closed fields index fs) fun ys => Typed.piecesFields ys ≤ Value.piecesFields fs + 6 * (measureFields fs).1
  | [], _ => by rw [recordFields]; exact .pure (by simp [Typed.piecesFields])
  | (k, x) :: fs, h => by
    have ih := recordFields_small (inst := inst) (closed := closed) (fields := fields) (index := index) fs fun y hy => h y (List.mem_cons_of_mem _ hy)
    rw [recordFields]
    refine .after fun _ => ?_
    split
    · refine (h _ List.mem_cons_self _).under.bind fun y hy => ih.bind fun ys hys => .pure ?_
      simp only [Typed.piecesFields, Value.piecesFields, measureFields] at *; omega
    · cases closed with
      | true => exact .throw
      | false =>
        intro m a m' e
        have := ih m a m' e
        simp only [Value.piecesFields, measureFields]; omega

theorem arguments_small {tag : String} {types : Array Nat} {inst : Nat} : ∀ (xs : List Value) (i : Nat), (∀ x ∈ xs, DecodeSmall T R x) →
    Yields (arguments T R tag types inst i xs) fun ys => Typed.piecesList ys ≤ Value.piecesList xs + 6 * (measureList xs).1
  | [], _, _ => by rw [arguments]; exact .pure (by simp [Typed.piecesList])
  | x :: xs, i, h => by
    rw [arguments]
    refine (h x List.mem_cons_self _).under.bind fun y hy => (arguments_small xs (i + 1) fun y hy => h y (List.mem_cons_of_mem _ hy)).bind fun ys hys => .pure ?_
    simp only [Typed.piecesList, Value.piecesList, measureList]; omega

/-- An integer has at most as many digits as its literal has characters. -/
theorem wholeLit_short {a : Text} {n : Int} (h : wholeLit a = some n) : (Nat.toDigits 10 n.natAbs).length ≤ a.length := by
  have key : ∀ ds : Text, wholeDigits ds = true → (Nat.toDigits 10 (digitsValue 10 ds)).length ≤ ds.length := by
    intro ds h
    simp only [wholeDigits, Bool.and_eq_true, bne_iff_ne, ne_eq] at h
    exact toDigits_length (List.length_pos_iff.mpr h.1.1) (digits_lt ds h.1.2)
  unfold wholeLit at h
  split at h
  · split at h
    · next hd => cases h; have := key _ hd; simp only [List.length_cons, Int.natAbs_neg, Int.natAbs_natCast]; omega
    · cases h
  · split at h
    · next hd => cases h; exact key _ hd
    · cases h

theorem shape_small {v : Value} (IH : ∀ x : Value, sizeOf x < sizeOf v → DecodeSmall T R x) (p : Pos) :
    Yields (shape T R p v) fun x => x.pieces + 5 ≤ v.pieces + 6 * (measure v).1 := by
  have rej : ∀ {Q : Typed → Prop} (s : String), Yields (Compiled.reject .typeMismatch s : DM Typed) Q := fun _ => .reject
  rw [shape.eq_def]
  dsimp only
  generalize T.nodes[p.node]! = nd
  cases nd with
  | param _ | named _ _ => cases v <;> exact rej _
  | prim q =>
    cases q with
    | any => exact .after fun _ => .pure (by have := measure_pos v; simp only [Typed.pieces]; omega)
    | string =>
      cases v with
      | str x => exact .after fun _ => .pure (by simp only [Typed.pieces, Value.pieces, measure]; omega)
      | _ => exact rej _
    | bytes =>
      cases v with
      | bytes x => exact .after fun _ => .pure (by simp only [Typed.pieces, Value.pieces, measure]; omega)
      | _ => exact rej _
    | decimal =>
      cases v with
      | num x => exact .after fun _ => .pure (by simp only [Typed.pieces, Value.pieces, measure]; omega)
      | _ => exact rej _
    | int k =>
      cases v with
      | num x =>
        refine .after fun _ => ?_
        split
        · next n h =>
          split
          · have := wholeLit_short h
            rw [String.length_toList] at this
            exact .pure (by simp only [Typed.pieces, Value.pieces, measure]; omega)
          · exact .reject
        · exact .reject
      | _ => exact rej _
    | float k =>
      cases v with
      | num x =>
        refine .after fun _ => ?_
        split
        · exact .pure (by simp only [Typed.pieces, Value.pieces, measure]; omega)
        · exact .reject
      | variant tag args =>
        cases args with
        | cons _ _ => exact rej _
        | nil =>
          refine .after fun _ => ?_
          split
          · exact .pure (by simp only [Typed.pieces, Value.pieces, measure]; omega)
          · exact .reject
      | _ => exact rej _
    | time k =>
      cases v with
      | variant tag args =>
        match args with
        | [.str x] =>
          refine .after fun _ => ?_
          split
          · exact .reject
          · have : ∀ m : Option String, Yields (if m.isSome then Compiled.under (.arg tag 0) (Compiled.reject .invalidTime s!"not a valid {k.name}") else return Typed.time k x : DM Typed)
                fun y : Typed => y.pieces + 5 ≤ (Value.variant tag [.str x]).pieces + 6 * (measure (Value.variant tag [.str x])).1 := by
              intro m
              split
              · exact Yields.under .reject
              · exact .pure (by simp only [Typed.pieces, Value.pieces, Value.piecesList, measure, measureList]; omega)
            split <;> exact .after this
        | [] | [.num _] | [.bytes _] | [.arr _] | [.record _] | [.variant _ _] => exact rej _
        | y :: _ :: _ => cases y <;> exact rej _
      | _ => exact rej _
    | uuid =>
      cases v with
      | variant tag args =>
        refine .after fun _ => ?_
        split
        · exact .reject
        · split
          · next x =>
            have : ∀ m : Option String, Yields (match m with | some m => Compiled.reject .ruleRejected m | none => return Typed.uuid x : DM Typed)
                fun y : Typed => y.pieces + 5 ≤ (Value.variant tag [.str x]).pieces + 6 * (measure (Value.variant tag [.str x])).1 := by
              intro m
              split
              · exact .reject
              · exact .pure (by simp only [Typed.pieces, Value.pieces, Value.piecesList, measure, measureList]; omega)
            refine .after fun _ => ?_
            split <;> exact .after this
          · exact Yields.under .reject
          · exact .reject
      | _ => exact rej _
    | bool =>
      cases v with
      | variant tag args =>
        refine .after fun _ => ?_
        split
        · exact .reject
        · split
          · exact .reject
          · exact .pure (by simp only [Typed.pieces, Typed.piecesList, Value.pieces, measure]; omega)
      | _ => exact rej _
  | wrap k a =>
    cases k with
    | secret => cases v <;> exact rej _
    | array =>
      cases v with
      | arr xs =>
        exact (items_small xs _ 0 fun x hx => IH x (by have := List.sizeOf_lt_of_mem hx; simp; omega)).bind fun ys h => .pure (by simp only [Typed.pieces, Value.pieces, measure]; omega)
      | _ => exact rej _
    | map =>
      cases v with
      | record fs =>
        exact (entries_small fs _ fun f hf => IH f.2 (sizeOf_field hf)).bind fun ys h => .pure (by simp only [Typed.pieces, Value.pieces, measure]; omega)
      | _ => exact rej _
    | maybe =>
      cases v with
      | variant tag args =>
        refine .after fun _ => ?_
        split
        · split
          · exact .pure (by simp only [Typed.pieces, Typed.piecesList, Value.pieces, measure]; omega)
          · exact .reject
        · split
          · split
            · next x =>
              exact (IH x (by simp; omega) _).under.bind fun y h => .pure (by simp only [Typed.pieces, Typed.piecesList, Value.pieces, Value.piecesList, measure, measureList]; omega)
            · exact .reject
          · exact .reject
      | _ => exact rej _
  | result e a =>
    cases v with
    | variant tag args =>
      refine .after fun _ => ?_
      split
      · exact .reject
      · split
        · next x =>
          exact (IH x (by simp; omega) _).under.bind fun y h => .pure (by simp only [Typed.pieces, Typed.piecesList, Value.pieces, Value.piecesList, measure, measureList]; omega)
        · exact .reject
    | _ => exact rej _
  | record cl ms =>
    cases v with
    | record fs =>
      dsimp only
      split
      · refine .after fun _ => ?_
        exact (recordFields_small fs fun f hf => IH f.2 (sizeOf_field hf)).bind fun ys h => .pure (by simp only [Typed.pieces, Value.pieces, measure]; omega)
      · exact rej _
    | _ => exact rej _
  | variant cl ms =>
    cases v with
    | variant tag args =>
      dsimp only
      refine .after fun _ => ?_
      split
      · split
        · split
          · exact .reject
          · exact .after fun _ => .pure (by simp only [Typed.pieces, Value.pieces, measure]; omega)
        · split
          · split
            · next fs =>
              split
              · refine .after fun _ => .after fun _ => ?_
                exact (recordFields_small fs fun f hf => IH f.2 (by have := sizeOf_field hf; simp at this ⊢; omega)).bind fun ys h => .pure (by simp only [Typed.pieces, Typed.piecesList, Value.pieces, Value.piecesList, measure, measureList]; omega)
              · exact .reject
            · exact .reject
          · split
            · exact .reject
            · exact (arguments_small args 0 fun x hx => IH x (by have := List.sizeOf_lt_of_mem hx; simp; omega)).bind fun ys h => .pure (by simp only [Typed.pieces, Value.pieces, measure]; omega)
      · exact .reject
    | _ => exact rej _

theorem hide_pieces : ∀ (s : Nat) (x : Typed), (Typed.hide s x).pieces = s + x.pieces
  | 0, x => by simp [Typed.hide]
  | s + 1, x => by simp only [Typed.hide, Typed.pieces, hide_pieces s x]; omega

theorem secrets_le (T : Types) : ∀ (n : Nat) (p : Pos), (T.secrets n p).1 ≤ n
  | 0, _ => Nat.le_refl _
  | n + 1, p => by
    unfold Types.secrets
    dsimp only
    split
    · exact Nat.succ_le_succ (secrets_le T n _)
    · exact Nat.zero_le _

theorem decode_small : ∀ v, DecodeSmall T R v := by
  have key : ∀ (n : Nat) (v : Value), sizeOf v < n → DecodeSmall T R v := by
    intro n
    induction n with
    | zero => intro v h; exact absurd h (Nat.not_lt_zero _)
    | succ n ih =>
      intro v hv p
      have hs := secrets_le T (maxSecrets + 1) p
      have h5 : maxSecrets + 1 = 5 := rfl
      rw [decode]
      dsimp only
      refine .after fun _ => .after fun _ => ?_
      have hr : Yields (do let x ← shape T R (T.secrets (maxSecrets + 1) p).2 v; ruleAt T R (T.secrets (maxSecrets + 1) p).2 x; return x : DM Typed) fun x => x.pieces + 5 ≤ v.pieces + 6 * (measure v).1 :=
        (shape_small (fun x hx => ih x (by omega)) _).bind fun x hx => .after fun _ => .pure hx
      by_cases h0 : ((T.secrets (maxSecrets + 1) p).1 == 0) = true
      · simp only [h0, ↓reduceIte]
        intro m a m' e; have := hr m a m' e; omega
      · simp only [h0, Bool.false_eq_true, ↓reduceIte]
        intro m a m' e
        dsimp only at e
        split at e
        · next x m1 h => cases e; have := hr _ _ _ h; rw [hide_pieces]; omega
        · split at e <;> cases e
  exact fun v => key _ v (Nat.lt_succ_self _)

/--
**A decoded value is linear in the value, whatever the schema is**: at most
the pieces of the value and 6 more for each value in it, so at most 7 times
its pieces. Nothing is added for a field that the type lists and the data
doesn't have.
-/
theorem decode_pieces {S : Compiled.Schema} {p : Pos} {v : Value} {x : Typed} (h : (S.decode p v).1 = .ok x) :
    x.pieces ≤ v.pieces + 6 * (measure v).1 ∧ x.pieces ≤ 7 * v.pieces := by
  unfold Compiled.Schema.decode at h
  have hv := values_le_pieces v
  split at h
  · next y m e => cases h; have := decode_small v p {} _ _ e; exact ⟨this, by omega⟩
  · cases h

end

/-- **A text decoded**: each value of a text of `n` characters, decoded with any type of any schema, has at most `21 · n + 7` pieces. -/
theorem decode_text_pieces {L : Limits} {input : Text} {vs : List Value} (hp : Parser.parse L input = .ok vs) {S : Compiled.Schema} {p : Pos} {v : Value} (hv : v ∈ vs)
    {x : Typed} (h : (S.decode p v).1 = .ok x) : x.pieces ≤ 21 * input.length + 7 := by
  have h1 := parse_pieces hp
  have h2 : ∀ xs : List Value, v ∈ xs → v.pieces ≤ Value.piecesList xs := by
    intro xs h
    induction xs with
    | nil => cases h
    | cons y ys ih =>
      simp only [Value.piecesList]
      rcases List.mem_cons.mp h with rfl | h
      · omega
      · have := ih h; omega
  have := h2 vs hv
  have := (decode_pieces h).2
  omega

-- The densest texts: a number for every two characters is 3 pieces for them. And nothing is added for what a schema has.
#guard (Parser.parse {} "1,1,1,1,1,1".toList).toOption.map Value.piecesList == some 18
end Compiled
end Haus
