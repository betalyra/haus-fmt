import Haus.Time.Parts
import Haus.Lists

/-!
# std/time: what the pieces read

Each piece of `Haus.Time.Parts` gets two lemmas, as for the parser: what it
read is described by the rules of `Haus.Time.Spec` (soundness), and what the
rules describe it reads (completeness). Greedy pieces need to know what
follows: a fraction must not be followed by a digit or `.` (`FracFollow`),
and an absent duration component must be followed by the end, the `T`, or a
component with a different letter (`Later`). With them `Haus.Time.Spelling`
reads the value of a valid string. Some lemmas about `Spec` alone (offsets,
zones) are here too.

These were the pieces of the hand-written checker, whose `check_iff`
(`check ty s = true ↔ Valid ty s`) this file proved; the model now checks
std/time with the rule engine (`Haus.Time.Check`).
-/

namespace Haus.Time
open Haus

/-! ## Pieces -/

/-- A fraction can only be followed by something that doesn't continue it. -/
def FracFollow (r : Text) : Prop := ∀ c, r.head? = some c → isDigit c = false ∧ c ≠ '.'

theorem fraction_sound {t f r : Text} (h : fraction t = some (f, r)) : t = f ++ r ∧ Fraction f := by
  unfold fraction at h
  split at h
  · rename_i t'
    dsimp only at h
    split at h
    · rename_i hl
      simp only [Option.some.injEq, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl⟩ := h
      simp only [Bool.and_eq_true, decide_eq_true_eq] at hl
      refine ⟨by simp [List.takeWhile_append_dropWhile], .inr ⟨_, rfl, hl.1, hl.2, ?_⟩⟩
      intro c hc; exact mem_takeWhile hc
    · simp at h
  · simp at h; obtain ⟨rfl, rfl⟩ := h; exact ⟨rfl, .inl rfl⟩

theorem fraction_complete {f r : Text} (hf : Fraction f) (hr : FracFollow r) : fraction (f ++ r) = some (f, r) := by
  rcases hf with rfl | ⟨ds, rfl, h1, h9, hd⟩
  · cases r with
    | nil => rfl
    | cons c r' =>
      have := (hr c rfl).2
      simp only [List.nil_append]
      unfold fraction
      split
      · rename_i heq; exact absurd (List.cons.inj heq).1 this
      · rfl
  · obtain ⟨ht, hdw⟩ := takeWhile_append hd (x := r) fun c hc => (hr c hc).1
    have : (1 ≤ ds.length && ds.length ≤ 9) = true := by simp [h1, h9]
    simp [fraction, ht, hdw, this]

theorem fracFollow_nil : FracFollow [] := by intro c hc; simp at hc

/-! ## Offsets and instants -/

theorem digits2 {t : Text} (h : DigitsN 2 t) : ∃ a b, t = [a, b] ∧ isDigit a = true ∧ isDigit b = true := by
  obtain ⟨hl, hd⟩ := h
  match t, hl with
  | [a, b], _ => exact ⟨a, b, rfl, hd a (by simp), hd b (by simp)⟩

theorem numOffset_length {o : Text} (h : NumOffset o) : o.length = 6 := by
  obtain ⟨sg, hh, m, rfl, -, ⟨h1, -⟩, ⟨h2, -⟩, -⟩ := h
  simp [h1, h2]

theorem numOffset_head {o : Text} (h : NumOffset o) : ∃ sg r, o = sg :: r ∧ (sg = '+' ∨ sg = '-') := by
  obtain ⟨sg, hh, m, rfl, hs, -⟩ := h
  exact ⟨sg, _, rfl, hs⟩

theorem offset_fracFollow {o : Text} (h : Offset o) (r : Text) : FracFollow (o ++ r) := by
  intro c hc
  rcases h with rfl | h
  · simp at hc; subst hc; decide
  · obtain ⟨sg, o', rfl, hs⟩ := numOffset_head h
    simp at hc; subst hc; rcases hs with rfl | rfl <;> decide

/-! ## Zones -/

theorem mem_intercalate {x c : Char} {ls : List Text} (h : c ∈ [x].intercalate ls) : c = x ∨ ∃ l ∈ ls, c ∈ l := by
  induction ls with
  | nil => simp at h
  | cons l ls ih =>
    cases ls with
    | nil => simp at h; exact .inr ⟨l, by simp, h⟩
    | cons l' ls' =>
      rw [List.intercalate_cons_cons] at h
      simp only [List.mem_append, List.mem_singleton] at h
      rcases h with (h | h) | h
      · exact .inr ⟨l, by simp, h⟩
      · exact .inl h
      · rcases ih h with h | ⟨l'', hl, hc⟩
        · exact .inl h
        · exact .inr ⟨l'', List.mem_cons_of_mem _ hl, hc⟩

/-- A zone has no `]`, so the closing bracket of a `ZonedDateTime` is the first one. -/
theorem zone_no_bracket {z : Text} (h : Zone z) : ']' ∉ z := by
  intro hm
  rcases h with h | ⟨-, -, -, -, hp⟩
  · obtain ⟨sg, a, b, rfl, hs, ha, hb, -⟩ := h
    simp only [List.cons_append, List.mem_cons, List.mem_append] at hm
    rcases hm with h | h | h | h
    · rcases hs with rfl | rfl <;> simp at h
    · have := ha.2 _ h; simp [isDigit] at this
    · simp at h
    · have := hb.2 _ h; simp [isDigit] at this
  · rw [← List.intercalate_splitOn (xs := z) '/'] at hm
    rcases mem_intercalate hm with h | ⟨p, hp', hc⟩
    · simp at h
    · have := (hp p hp').2.2.2 _ hc
      simp [isZoneChar, isLetter, isDigit] at this

/-! ## Durations -/

theorem noLeadingZero_iff (t : Text) : noLeadingZero t = true ↔ (t.head? = some '0' → t = ['0']) := by
  match t with
  | [] => simp [noLeadingZero]
  | [c] => by_cases h : c = '0' <;> simp [noLeadingZero, h]
  | c :: d :: r =>
    by_cases h : c = '0'
    · subst h; simp [noLeadingZero]
    · simp [noLeadingZero, h]

theorem component_sound {u : Char} {t r : Text} {v : Option Nat} (h : component u t = (v, r)) :
    ∃ ct, t = ct ++ r ∧ Component u ct v := by
  unfold component at h
  dsimp only at h
  split at h
  · rename_i c r' hd
    split at h
    · rename_i hc
      simp only [Prod.mk.injEq] at h; obtain ⟨rfl, rfl⟩ := h
      simp only [Bool.and_eq_true, bne_iff_ne, ne_eq, beq_iff_eq] at hc
      obtain ⟨⟨hne, hlz⟩, rfl⟩ := hc
      refine ⟨t.takeWhile isDigit ++ [c], ?_,
        .some _ ⟨⟨hne, fun x hx => mem_takeWhile hx⟩, (noLeadingZero_iff _).mp hlz⟩⟩
      conv => lhs; rw [← List.takeWhile_append_dropWhile (p := isDigit) (l := t), hd]
      simp
    · simp only [Prod.mk.injEq] at h; obtain ⟨rfl, rfl⟩ := h; exact ⟨[], rfl, .none⟩
  · simp only [Prod.mk.injEq] at h; obtain ⟨rfl, rfl⟩ := h; exact ⟨[], rfl, .none⟩

theorem seconds_sound {t r : Text} {v : Option Nat} (h : seconds t = (v, r)) : ∃ ct, t = ct ++ r ∧ Seconds ct v := by
  unfold seconds at h
  dsimp only at h
  split at h
  · rename_i f r' hf
    split at h
    · rename_i hne
      simp only [Prod.mk.injEq] at h; obtain ⟨rfl, rfl⟩ := h
      simp only [Bool.and_eq_true] at hne
      obtain ⟨he, hfr⟩ := fraction_sound hf
      refine ⟨t.takeWhile isDigit ++ f ++ ['S'], ?_,
        .some _ _ ⟨⟨by simpa using hne.1, fun x hx => mem_takeWhile hx⟩, (noLeadingZero_iff _).mp hne.2⟩ hfr⟩
      conv => lhs; rw [← List.takeWhile_append_dropWhile (p := isDigit) (l := t), he]
      simp
    · simp only [Prod.mk.injEq] at h; obtain ⟨rfl, rfl⟩ := h; exact ⟨[], rfl, .none⟩
  · simp only [Prod.mk.injEq] at h; obtain ⟨rfl, rfl⟩ := h; exact ⟨[], rfl, .none⟩

/-- What follows a component that is absent: the end, the `T`, or a later component (`us`: the letters that can end its digits). -/
def Later (us : List Char) (t : Text) : Prop :=
  t = [] ∨ (∃ r, t = 'T' :: r) ∨ ∃ ds c r, t = ds ++ c :: r ∧ Digits1 ds ∧ c ∈ us

theorem component_skip {u : Char} {us : List Char} {t : Text} (h : Later us t) (hu : u ∉ us)
    (hd : ∀ c ∈ us, isDigit c = false) : component u t = (none, t) := by
  rcases h with rfl | ⟨r, rfl⟩ | ⟨ds, c, r, rfl, ⟨hne, hds⟩, hc⟩
  · rfl
  · simp [component, isDigit]
  · obtain ⟨ht, hdw⟩ := takeWhile_append hds (x := c :: r) (by intro x hx; simp at hx; subst hx; exact hd _ hc)
    have : c ≠ u := by rintro rfl; exact hu hc
    simp [component, ht, hdw, this]

theorem component_some {u : Char} {ds : Text} (h : Natural ds) (hu : isDigit u = false) (r : Text) :
    component u (ds ++ u :: r) = (some (num ds), r) := by
  obtain ⟨ht, hdw⟩ := takeWhile_append h.1.2 (x := u :: r) (by intro x hx; simp at hx; subst hx; exact hu)
  simp [component, ht, hdw, h.1.1, (noLeadingZero_iff ds).mpr h.2]

theorem component_complete {u : Char} {us : List Char} {ct t : Text} {v : Option Nat} (hc : Component u ct v)
    (h : Later us t) (hu : u ∉ us) (hd : ∀ c ∈ us, isDigit c = false) (hud : isDigit u = false) :
    component u (ct ++ t) = (v, t) := by
  cases hc with
  | none => exact component_skip h hu hd
  | some ds hds => rw [List.append_assoc]; exact component_some hds hud t

theorem later_component {u : Char} {us : List Char} {ct t : Text} {v : Option Nat} (hc : Component u ct v)
    (h : Later us t) (hu : u ∈ us) : Later us (ct ++ t) := by
  cases hc with
  | none => exact h
  | some ds hds => exact .inr (.inr ⟨ds, u, t, by simp, hds.1, hu⟩)

theorem later_mono {us us' : List Char} {t : Text} (h : Later us t) (hs : ∀ c ∈ us, c ∈ us') : Later us' t := by
  rcases h with h | h | ⟨ds, c, r, e, hds, hc⟩
  · exact .inl h
  · exact .inr (.inl h)
  · exact .inr (.inr ⟨ds, c, r, e, hds, hs c hc⟩)

theorem later_seconds {ts : Text} {v : Option Nat} (h : Seconds ts v) : Later ['.', 'S'] ts := by
  cases h with
  | none => exact .inl rfl
  | some ds f hds hf =>
    rcases hf with rfl | ⟨fs, rfl, -⟩
    · exact .inr (.inr ⟨ds, 'S', [], by simp, hds.1, by simp⟩)
    · exact .inr (.inr ⟨ds, '.', fs ++ ['S'], by simp, hds.1, by simp⟩)

theorem later_timePart {tt : Text} {h m s : Option Nat} (hp : TimePart tt h m s) : Later [] tt := by
  cases hp with
  | none => exact .inl rfl
  | some => exact .inr (.inl ⟨_, rfl⟩)

theorem seconds_complete {ts : Text} {v : Option Nat} (h : Seconds ts v) : seconds ts = (v, []) := by
  cases h with
  | none => rfl
  | some ds f hds hf =>
    obtain ⟨ht, hdw⟩ := takeWhile_append hds.1.2 (x := f ++ ['S'])
      (by rcases hf with rfl | ⟨fs, rfl, -⟩ <;> intro x hx <;> simp at hx <;> subst hx <;> decide)
    have hfr := fraction_complete hf (r := ['S']) (by intro c hc; simp at hc; subst hc; decide)
    have hne : (ds != []) = true := by simpa using hds.1.1
    simp only [List.append_assoc] at ht hdw ⊢
    simp [seconds, ht, hdw, hfr, hne, (noLeadingZero_iff ds).mpr hds.2]

theorem component_nil {u : Char} {ct : Text} {v : Option Nat} (h : Component u ct v) : ct = [] ↔ v = none := by
  cases h <;> simp

end Haus.Time
