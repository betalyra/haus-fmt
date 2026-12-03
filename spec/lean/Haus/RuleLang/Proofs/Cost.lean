import Haus.RuleLang.Proofs.Ambiguity

/-!
# The cost of matching

A step-count model of `Auto.run`, mirroring `Auto.go`: one step costs one
unit per live entry and one per edge out of it (`stepCost`); the end costs
one unit per live entry (`goCost`). The theorems:

* `step_live`: after any step, the live entries have distinct states, each
  a position in range: at most one live path per position (draft,
  "Checking a value", step 3);
* `runCost_le`: matching a text `w` costs at most
  `(|w| + 1) · (positions + 1) · (d + 1)` units, where `d` bounds the
  edges out of a state: linear in the text, whatever the pattern.
-/

namespace Haus.RuleLang
open Haus

namespace Auto

/-- The work of one step: each live entry, and each edge out of it. -/
def stepCost (A : Auto) (live : List (Option Nat × Caps)) : Nat :=
  (live.map fun x => (A.out x.1).length + 1).sum

/-- The work of reading the rest of a text, step by step as `go` does it, and the live entries at the end. -/
def goCost (A : Auto) : List Char → Nat → List (Option Nat × Caps) → Nat
  | [], _, live => live.length
  | c :: w, i, live => A.stepCost live + match A.step c i live with
    | [] => 0
    | next => A.goCost w (i + 1) next

/-- The work of `run`. -/
def runCost (A : Auto) (tags : Nat) (w : List Char) : Nat :=
  A.goCost w 0 [(none, Array.replicate (2 * tags) none)]

/-- Live entries with distinct states, each the start or a position in range. -/
def LiveWF (A : Auto) (live : List (Option Nat × Caps)) : Prop :=
  (live.map (·.1)).Nodup ∧ ∀ x ∈ live, stateNum x.1 ≤ A.size

theorem nodup_reverse {α : Type} {l : List α} : l.reverse.Nodup ↔ l.Nodup := by
  unfold List.Nodup
  rw [List.pairwise_reverse]
  exact ⟨fun h => h.imp fun h e => h e.symm, fun h => h.imp fun h e => h e.symm⟩

/-- **At most one live path per position**: a step keeps one entry per position it reaches. -/
theorem step_live (A : Auto) (hv : A.OutInRange) (c : Char) (i : Nat) (live : List (Option Nat × Caps)) :
    A.LiveWF (A.step c i live) := by
  simp only [step, LiveWF, List.map_reverse, nodup_reverse, List.mem_reverse]
  refine foldl_preserve (fun acc : List (Option Nat × Caps) =>
      (acc.map (·.1)).Nodup ∧ ∀ x ∈ acc, stateNum x.1 ≤ A.size) _ live [] (by simp) ?_
  rintro acc ⟨p, cs⟩ _ hacc
  refine foldl_preserve (fun acc : List (Option Nat × Caps) =>
      (acc.map (·.1)).Nodup ∧ ∀ x ∈ acc, stateNum x.1 ≤ A.size) _ (A.out p) acc hacc ?_
  rintro acc ⟨q, t⟩ hqt ⟨hnd, hin⟩
  simp only
  split
  · next h =>
    simp only [Bool.and_eq_true, Bool.not_eq_true', List.any_eq_false, beq_iff_eq] at h
    refine ⟨?_, fun x hx => ?_⟩
    · simp only [List.map_cons, List.nodup_cons, List.mem_map]
      refine ⟨fun ⟨y, hy, he⟩ => h.2 y hy he, hnd⟩
    · rcases List.mem_cons.mp hx with rfl | hx
      · have := hv _ _ _ hqt; simp [stateNum]; omega
      · exact hin x hx
  · exact ⟨hnd, hin⟩

theorem liveWF_length {A : Auto} {live : List (Option Nat × Caps)} (h : A.LiveWF live) :
    live.length ≤ A.size + 1 := by
  have hsub : live.map (·.1) ⊆ none :: (List.range A.size).map some := by
    intro s hs
    obtain ⟨x, hx, rfl⟩ := List.mem_map.mp hs
    have := h.2 x hx
    cases hx1 : x.1 with
    | none => exact List.mem_cons_self ..
    | some q =>
      rw [hx1] at this
      simp only [stateNum] at this
      exact List.mem_cons_of_mem _ (List.mem_map.mpr ⟨q, List.mem_range.mpr (by omega), rfl⟩)
  have := List.Nodup.length_le_of_subset h.1 hsub
  simpa using this

theorem sum_le_length_mul {α : Type} (f : α → Nat) (b : Nat) :
    ∀ (l : List α), (∀ x ∈ l, f x ≤ b) → (l.map f).sum ≤ l.length * b
  | [], _ => by simp
  | x :: l, h => by
    simp only [List.map_cons, List.sum_cons, List.length_cons, Nat.succ_mul]
    have := sum_le_length_mul f b l (fun y hy => h y (List.mem_cons_of_mem _ hy))
    have := h x (List.mem_cons_self ..)
    omega

theorem goCost_le (A : Auto) (hv : A.OutInRange) (d : Nat) (hd : ∀ s, (A.out s).length ≤ d) :
    ∀ (w : List Char) (i : Nat) (live : List (Option Nat × Caps)), A.LiveWF live →
      A.goCost w i live ≤ (w.length + 1) * ((A.size + 1) * (d + 1))
  | [], _, live, h => by
    simp only [goCost, List.length_nil, Nat.zero_add, Nat.one_mul]
    have := liveWF_length h
    have := Nat.le_mul_of_pos_right (A.size + 1) (show 0 < d + 1 by omega)
    omega
  | c :: w, i, live, h => by
    have hstep : A.stepCost live ≤ (A.size + 1) * (d + 1) := by
      have h1 := sum_le_length_mul (fun x : Option Nat × Caps => (A.out x.1).length + 1) (d + 1) live
        (fun x _ => by have := hd x.1; omega)
      have h2 := Nat.mul_le_mul_right (d + 1) (liveWF_length h)
      exact Nat.le_trans h1 h2
    have hrest : (match A.step c i live with
        | [] => 0
        | next => A.goCost w (i + 1) next) ≤ (w.length + 1) * ((A.size + 1) * (d + 1)) := by
      split
      · exact Nat.zero_le _
      · exact goCost_le A hv d hd w (i + 1) _ (step_live A hv c i live)
    simp only [goCost, List.length_cons]
    rw [Nat.succ_mul (w.length + 1)]
    omega

/--
**Matching is linear in the text.** With every edge leading to a position
in range, and at most `d` edges out of any state: `run` on a text `w`
costs at most `(|w| + 1) · (positions + 1) · (d + 1)` units (one per live
entry and one per edge followed, each step).
-/
theorem runCost_le (A : Auto) (hv : A.OutInRange) (d : Nat) (hd : ∀ s, (A.out s).length ≤ d)
    (tags : Nat) (w : List Char) :
    A.runCost tags w ≤ (w.length + 1) * ((A.size + 1) * (d + 1)) :=
  goCost_le A hv d hd w 0 _ ⟨by simp, by simp [stateNum]⟩

end Auto

/--
**The cost of matching a pattern.** For the automaton of any pattern: at
most `(|w| + 1) · (positions + 1) · (d + 1)` units for a text `w`, where
`positions` is the number of positions after expansion (at most 1024 by
the limits) and `d` bounds the edges out of a state.
-/
theorem auto_runCost_le (e : Core) (d : Nat) (hd : ∀ s, (e.auto.out s).length ≤ d) (tags : Nat) (w : List Char) :
    e.auto.runCost tags w ≤ (w.length + 1) * ((e.sets.length + 1) * (d + 1)) := by
  have := Auto.runCost_le e.auto (auto_outInRange e) d hd tags w
  rwa [auto_size] at this

end Haus.RuleLang
