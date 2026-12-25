import Haus.Compiled.Pattern

/-!
# The runs of a character set (rules.md §7.3)

`R` counts, for a character set, "the maximal runs of consecutive code
points it holds, its items merged". `mergeRuns_spec`: `mergeRuns`, which
loading applies to a set where it is defined, gives runs in order, with at
least one code point between each two, that hold the same code points;
`maximal_unique`: there is only one such list, so its length is a number of
the set, whatever way it was written.
-/

namespace Haus.Compiled
open Haus Haus.RuleLang

/-- A code point in a set. -/
def Holds (s : CharSet) (c : Nat) : Prop := ∃ r ∈ s, r.1 ≤ c ∧ c ≤ r.2

/-- Runs in order, none empty, with a code point left out between each two: the maximal runs of what they hold. -/
structure Maximal (s : CharSet) : Prop where
  proper : ∀ r ∈ s, r.1 ≤ r.2
  apart : s.Pairwise fun r r' => r.2 + 1 < r'.1

/-- **A set of code points has one list of maximal runs.** -/
theorem maximal_unique : ∀ {s t : CharSet}, Maximal s → Maximal t → (∀ c, Holds s c ↔ Holds t c) → s = t
  | [], [], _, _, _ => rfl
  | [], r :: t, _, ht, h => by
    obtain ⟨_, h', _⟩ := (h r.1).mpr ⟨r, List.mem_cons_self, Nat.le_refl _, ht.proper r List.mem_cons_self⟩
    exact absurd h' List.not_mem_nil
  | r :: s, [], hs, _, h => by
    obtain ⟨_, h', _⟩ := (h r.1).mp ⟨r, List.mem_cons_self, Nat.le_refl _, hs.proper r List.mem_cons_self⟩
    exact absurd h' List.not_mem_nil
  | (a, b) :: s, (c, d) :: t, hs, ht, h => by
    obtain ⟨hs1, hs2⟩ := List.pairwise_cons.mp hs.apart
    obtain ⟨ht1, ht2⟩ := List.pairwise_cons.mp ht.apart
    have hab : a ≤ b := hs.proper _ List.mem_cons_self
    have hcd : c ≤ d := ht.proper _ List.mem_cons_self
    -- What a list of runs holds from its first run on.
    have inS : ∀ x, Holds ((a, b) :: s) x ↔ (a ≤ x ∧ x ≤ b) ∨ Holds s x := fun x => by simp [Holds]
    have inT : ∀ x, Holds ((c, d) :: t) x ↔ (c ≤ x ∧ x ≤ d) ∨ Holds t x := fun x => by simp [Holds]
    have gtS : ∀ x, Holds s x → b + 1 < x := fun x ⟨r, hr, h1, _⟩ => Nat.lt_of_lt_of_le (hs1 r hr) h1
    have gtT : ∀ x, Holds t x → d + 1 < x := fun x ⟨r, hr, h1, _⟩ => Nat.lt_of_lt_of_le (ht1 r hr) h1
    have hac : a = c := by
      have h1 := (inT a).mp ((h a).mp ((inS a).mpr (.inl ⟨Nat.le_refl _, hab⟩)))
      have h2 := (inS c).mp ((h c).mpr ((inT c).mpr (.inl ⟨Nat.le_refl _, hcd⟩)))
      rcases h1 with h1 | h1 <;> rcases h2 with h2 | h2
      · omega
      · have := gtS c h2; omega
      · have := gtT a h1; omega
      · have := gtS c h2; have := gtT a h1; omega
    subst hac
    have hbd : b = d := by
      rcases Nat.lt_trichotomy b d with hlt | heq | hgt
      · have h1 := (inS (b + 1)).mp ((h (b + 1)).mpr ((inT (b + 1)).mpr (.inl ⟨by omega, by omega⟩)))
        rcases h1 with h1 | h1
        · omega
        · have := gtS _ h1; omega
      · exact heq
      · have h1 := (inT (d + 1)).mp ((h (d + 1)).mp ((inS (d + 1)).mpr (.inl ⟨by omega, by omega⟩)))
        rcases h1 with h1 | h1
        · omega
        · have := gtT _ h1; omega
    subst hbd
    congr 1
    refine maximal_unique ⟨fun r hr => hs.proper r (List.mem_cons_of_mem _ hr), hs2⟩
      ⟨fun r hr => ht.proper r (List.mem_cons_of_mem _ hr), ht2⟩ fun x => ⟨fun hx => ?_, fun hx => ?_⟩
    · have := gtS x hx
      rcases (inT x).mp ((h x).mp ((inS x).mpr (.inr hx))) with h1 | h1
      · omega
      · exact h1
    · have := gtT x hx
      rcases (inS x).mp ((h x).mpr ((inT x).mpr (.inr hx))) with h1 | h1
      · omega
      · exact h1

/-- One run added to those before it, the last first. -/
def addRun (acc : CharSet) (r : Nat × Nat) : CharSet :=
  match acc with
  | (lo, hi) :: rest => if r.1 ≤ hi + 1 then (lo, max hi r.2) :: rest else r :: acc
  | [] => [r]

theorem addRun_fold : ∀ (l acc : CharSet), l.Pairwise (fun r r' => r.1 ≤ r'.1) → (∀ r ∈ l, r.1 ≤ r.2) →
    (∀ r ∈ acc, r.1 ≤ r.2) → acc.Pairwise (fun r r' => r'.2 + 1 < r.1) → (∀ r ∈ l, ∀ r' ∈ acc, r'.1 ≤ r.1) →
    let out := l.foldl addRun acc
    (∀ r ∈ out, r.1 ≤ r.2) ∧ out.Pairwise (fun r r' => r'.2 + 1 < r.1) ∧ ∀ c, Holds out c ↔ Holds acc c ∨ Holds l c
  | [], acc, _, _, h1, h2, _ => ⟨h1, h2, fun c => by simp [Holds]⟩
  | r :: l, acc, hl, hp, h1, h2, h3 => by
    obtain ⟨hl1, hl2⟩ := List.pairwise_cons.mp hl
    have hr := hp r List.mem_cons_self
    have hp' : ∀ r ∈ l, r.1 ≤ r.2 := fun r hr => hp r (List.mem_cons_of_mem _ hr)
    simp only [List.foldl_cons]
    match acc, h1, h2, h3 with
    | [], _, _, _ =>
      obtain ⟨o1, o2, o3⟩ := addRun_fold l [r] hl2 hp' (by simpa using hr) (by simp) (by simpa using hl1)
      exact ⟨o1, o2, fun c => by rw [show addRun [] r = [r] from rfl, o3 c]; simp [Holds]⟩
    | (lo, hi) :: rest, h1, h2, h3 =>
      obtain ⟨h4, h5⟩ := List.pairwise_cons.mp h2
      have hlo := h3 r List.mem_cons_self (lo, hi) List.mem_cons_self
      have hlh := h1 (lo, hi) List.mem_cons_self
      simp only at hlo hlh
      by_cases hc : r.1 ≤ hi + 1
      · have he : addRun ((lo, hi) :: rest) r = (lo, max hi r.2) :: rest := by simp [addRun, hc]
        rw [he]
        obtain ⟨o1, o2, o3⟩ := addRun_fold l ((lo, max hi r.2) :: rest) hl2 hp'
          (fun x hx => by
            rcases List.mem_cons.mp hx with rfl | hx
            · simp only; omega
            · exact h1 x (List.mem_cons_of_mem _ hx))
          (List.pairwise_cons.mpr ⟨fun x hx => h4 x hx, h5⟩)
          (fun x hx y hy => by
            rcases List.mem_cons.mp hy with rfl | hy
            · have := hl1 x hx; simp only; omega
            · exact h3 x (List.mem_cons_of_mem _ hx) y (List.mem_cons_of_mem _ hy))
        refine ⟨o1, o2, fun c => ?_⟩
        rw [o3 c]
        simp only [Holds, List.mem_cons, exists_eq_or_imp]
        constructor
        · rintro ((h | h) | h)
          · by_cases hcr : r.1 ≤ c ∧ c ≤ r.2
            · exact .inr (.inl hcr)
            · exact .inl (.inl (by omega))
          · exact .inl (.inr h)
          · exact .inr (.inr h)
        · rintro ((h | h) | (h | h))
          · exact .inl (.inl (by omega))
          · exact .inl (.inr h)
          · exact .inl (.inl (by omega))
          · exact .inr h
      · have he : addRun ((lo, hi) :: rest) r = r :: (lo, hi) :: rest := by simp [addRun, hc]
        rw [he]
        obtain ⟨o1, o2, o3⟩ := addRun_fold l (r :: (lo, hi) :: rest) hl2 hp'
          (fun x hx => by
            rcases List.mem_cons.mp hx with rfl | hx
            · exact hr
            · exact h1 x hx)
          (List.pairwise_cons.mpr ⟨fun x hx => by
            rcases List.mem_cons.mp hx with rfl | hx
            · simp only; omega
            · have := h4 x hx; simp only at this; omega, h2⟩)
          (fun x hx y hy => by
            rcases List.mem_cons.mp hy with rfl | hy
            · exact hl1 x hx
            · exact h3 x (List.mem_cons_of_mem _ hx) y hy)
        refine ⟨o1, o2, fun c => ?_⟩
        rw [o3 c]
        simp only [Holds, List.mem_cons, exists_eq_or_imp]
        constructor
        · rintro ((h | h) | h)
          · exact .inr (.inl h)
          · exact .inl h
          · exact .inr (.inr h)
        · rintro (h | (h | h))
          · exact .inl (.inr h)
          · exact .inl (.inl h)
          · exact .inr h

/--
**`mergeRuns` gives the maximal runs** of the code points a set's items
hold. The items are proper runs: `loadChars` takes characters, ranges in
order (`runOf`) and the runs of sets defined before.
-/
theorem mergeRuns_spec (s : CharSet) (hs : ∀ r ∈ s, r.1 ≤ r.2) :
    Maximal (mergeRuns s) ∧ ∀ c, Holds (mergeRuns s) c ↔ Holds s c := by
  let le (a b : Nat × Nat) : Bool := a.1 ≤ b.1
  have hm : ∀ r, r ∈ s.mergeSort le ↔ r ∈ s := fun r => (List.mergeSort_perm s le).mem_iff
  have hp : (s.mergeSort le).Pairwise fun a b => a.1 ≤ b.1 :=
    List.Pairwise.imp (fun h => by simpa [le] using h)
      (List.pairwise_mergeSort (fun a b c h1 h2 => by simp only [le, decide_eq_true_eq] at *; omega)
        (fun a b => by simp only [le, Bool.or_eq_true, decide_eq_true_eq]; omega) s)
  obtain ⟨h1, h2, h3⟩ := addRun_fold (s.mergeSort le) [] hp (fun r hr => hs r ((hm r).mp hr)) (by simp) .nil (by simp)
  have he : mergeRuns s = ((s.mergeSort le).foldl addRun []).reverse := rfl
  rw [he]
  refine ⟨⟨fun r hr => h1 r (List.mem_reverse.mp hr), List.pairwise_reverse.mpr h2⟩, fun c => ?_⟩
  have h4 := h3 c
  simp only [Holds, List.mem_reverse, List.not_mem_nil, false_and, exists_false, false_or, hm] at h4 ⊢
  exact h4

/-- The built-in sets are written as maximal runs: 1 for `digit`, `upper` and `lower`, 2 for `alpha`, 3 for `alnum`. -/
theorem builtin_maximal {n : String} {s : CharSet} (h : builtinClass? n = some s) : Maximal s := by
  unfold builtinClass? at h
  split at h <;> first
    | cases h; exact ⟨by decide, by decide⟩
    | cases h

end Haus.Compiled
