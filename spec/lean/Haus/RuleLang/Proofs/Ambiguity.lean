import Haus.RuleLang.Proofs.Search
import Haus.RuleLang.Proofs.MeetingPairs

/-!
# The ambiguity check is sound and complete

`Auto.ambiguous` on `e.auto` answers exactly whether the numbered pattern
has two different readings of one text (`ambiguous_eq_false_iff`): the
draft's definition (Compiling, step 6), with tags as part of a reading.

A reading's tags include every capture and every named pattern's marker
(the phase-1 decision: a named pattern's inner captures and its
conditions' marker are tags, for ambiguity too). So `s is (e | "")` with
`pattern e = "" where …` is ambiguous: its two readings of the empty text
differ in whether the marker is crossed, that is in whether `e`'s
conditions run.
-/

namespace Haus.RuleLang
open Haus

/-- Every range of every set of `e` starts at a character and is written low to high (as loading builds every set). -/
def Core.SetsOk (e : Core) : Prop := ∀ s ∈ e.sets, ∀ r ∈ s, r.1 ≤ r.2 ∧ ∃ c : Char, c.toNat = r.1

/-- Two sets of ranges that start at characters meet exactly when a character is in both. -/
theorem meets_iff_char {s t : CharSet} (hs : ∀ r ∈ s, r.1 ≤ r.2 ∧ ∃ c : Char, c.toNat = r.1)
    (ht : ∀ r ∈ t, r.1 ≤ r.2 ∧ ∃ c : Char, c.toNat = r.1) :
    s.meets t = true ↔ ∃ c, s.mem c = true ∧ t.mem c = true := by
  rw [Auto.meets_iff]
  simp only [CharSet.mem, List.any_eq_true, Bool.and_eq_true, decide_eq_true_eq, Prod.exists]
  constructor
  · rintro ⟨lo, hi, hr, lo', hi', hr', h1, h2⟩
    obtain ⟨hle, c, hc⟩ := hs _ hr
    obtain ⟨hle', c', hc'⟩ := ht _ hr'
    simp only at hle hle' hc hc'
    by_cases h : lo ≤ lo'
    · exact ⟨c', ⟨lo, hi, hr, by omega, by omega⟩, ⟨lo', hi', hr', by omega, by omega⟩⟩
    · exact ⟨c, ⟨lo, hi, hr, by omega, by omega⟩, ⟨lo', hi', hr', by omega, by omega⟩⟩
  · rintro ⟨c, ⟨lo, hi, hr, h1, h2⟩, ⟨lo', hi', hr', h3, h4⟩⟩
    exact ⟨lo, hi, hr, lo', hi', hr', by omega, by omega⟩

theorem auto_outInRange (e : Core) : e.auto.OutInRange := by
  intro s q t h
  obtain ⟨ho, _, _⟩ := auto_edges e
  obtain ⟨fa, _, wa⟩ := glushkov_positions e.numbered
  have hq : q ∈ e.numbered.positions := by
    have := (ho s q t).mp h
    cases s with
    | none => exact fa _ _ this
    | some p => exact (wa _ _ _ this).2
  rw [Core.numbered, number_positions, List.mem_range'] at hq
  rw [auto_size]; omega

theorem auto_sets (e : Core) : e.auto.sets = e.sets.toArray := by
  show (e.number 0).1.sets.toArray = _; rw [number_sets]

theorem auto_stepsOnChars (e : Core) (hsets : e.SetsOk) : e.auto.StepsOnChars := by
  have hord : Auto.RangesOrdered e.auto.sets := by
    rw [auto_sets]; intro s hs r hr; exact (hsets s (by simpa using hs) r hr).1
  have hget : ∀ q, ∀ r ∈ e.auto.sets.getD q [], r.1 ≤ r.2 ∧ ∃ c : Char, c.toNat = r.1 := by
    intro q r hr
    rw [auto_sets, Array.getD_eq_getD_getElem?] at hr
    cases h : e.sets.toArray[q]? with
    | none => simp [h] at hr
    | some s => simp only [h, Option.getD_some] at hr; exact hsets s (by simpa using Array.mem_of_getElem? h) r hr
  intro p q d x
  rw [Auto.pairStep_iff_spec _ hord, Auto.mem_pairStepSpec]
  constructor
  · rintro ⟨e₁, h₁, e₂, h₂, hm, rfl⟩
    exact ⟨e₁, h₁, e₂, h₂, (meets_iff_char (hget _) (hget _)).mp hm, rfl⟩
  · rintro ⟨e₁, h₁, e₂, h₂, hc, rfl⟩
    exact ⟨e₁, h₁, e₂, h₂, (meets_iff_char (hget _) (hget _)).mpr hc, rfl⟩

/--
**The ambiguity check is sound and complete.** For a pattern with no tag
inside a repetition, whose sets are ranges from a character, low to high
(both as loading builds every pattern): `ambiguous` is false exactly when
no text has two different readings, tags included.

For a rule author: a pattern loads exactly when the draft's definition says
it is unambiguous; no unambiguous pattern is rejected and no ambiguous one
slips through.
-/
theorem ambiguous_eq_false_iff (e : Core) (hst : e.StarsUntagged) (hsets : e.SetsOk) :
    e.auto.ambiguous = false ↔ Unambiguous e.numbered := by
  have key := Auto.ambiguous_iff_twoPaths e.auto (auto_outInRange e) (auto_stepsOnChars e hsets)
  constructor
  · intro h u v hu hv ht
    refine Classical.byContradiction fun hne => ?_
    have : e.auto.ambiguous = true :=
      key.mpr ⟨u, v, (reads_iff_auto e hst u).mp hu, (reads_iff_auto e hst v).mp hv, ht, hne⟩
    rw [h] at this; exact Bool.false_ne_true this
  · intro h
    cases ha : e.auto.ambiguous with
    | false => rfl
    | true =>
      obtain ⟨u, v, hu, hv, ht, hne⟩ := key.mp ha
      exact absurd (h u v ((reads_iff_auto e hst u).mpr hu) ((reads_iff_auto e hst v).mpr hv) ht) hne

end Haus.RuleLang
