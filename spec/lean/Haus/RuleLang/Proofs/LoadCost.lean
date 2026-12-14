import Haus.RuleLang.Proofs.Cost

/-!
# The work of the ambiguity check, and matching against the automaton's edges

The load budget (rules.md §7.8, `loadBudget`) is meant to bound the work of
loading the patterns of a file. This file counts the part of that work the
model does per pattern use after expanding it: the ambiguity search over
pair states, and the matching of a text afterwards.

* `searchC`, `ambiguousC`: `Auto.search` and `Auto.ambiguous` with their
  work counted, one unit per pair state taken from the work list and one per
  pair of edges out of its two states (the pairs `pairStepSpec` tries);
  `ambiguousC_fst`: the same answer as `ambiguous`.
* `ambiguousC_le`, `auto_ambiguousC_le`: that work is at most
  `(2 (P + 1)² + 1) · (1 + E²)`, `P` the positions and `E` the edges of the
  automaton (`edgeCount`, the edges out of the start and out of every
  position): the search takes each pair state from the work list at most
  once (its fuel), and a state has at most `E` edges.
* `runCost_le_edges`, `auto_runCost_le_edges`: matching a text of length `L`
  costs at most `(L + 1) · (P + 1 + E)` units of `runCost` (one per live
  entry and per edge followed, each step): the live entries have distinct
  states (`step_live`), so one step follows each edge at most once.

What is **not** proven here (see the README, "The load cost"): that `E` is
at most `P · (P + 1)` for a pattern that loads (one edge per pair of
positions; true of unambiguous patterns, whose two edges to one target with
different tags would be an ambiguity, but the proof needs Glushkov's
structure), so neither bound is yet stated in `P` and `R` alone; the work of
building the automaton (`glushkov`, `groupFollow`), which is not counted;
and the sorting inside `pairStep` (`meetingPairs`), which the unit per pair
of edges stands for.
-/

namespace Haus.RuleLang
open Haus

namespace Auto

/-! ## The ambiguity search, counted -/

/-- `search`, with its work: one unit per pair state taken from the work list, one per pair of edges out of it. -/
def searchC (A : Auto) : Nat → List (Option Nat × Option Nat × Bool) → Array Bool → Bool × Nat
  | 0, _, _ => (true, 0)
  | _ + 1, [], _ => (false, 0)
  | fuel + 1, (p, q, d) :: work, seen =>
    if A.endsTwo p q d then (true, 1)
    else
      let (seen, work) := (A.pairStep p q d).foldl (fun (seen, work) s@(p', q', d') =>
        let i := A.pairIndex p' q' d'
        if seen.getD i true then (seen, work) else (seen.set! i true, s :: work)) (seen, work)
      let r := A.searchC fuel work seen
      (r.1, r.2 + 1 + (A.out p).length * (A.out q).length)

/-- **The counted search answers as `search` does.** -/
theorem searchC_fst (A : Auto) :
    ∀ (fuel : Nat) (work : List (Option Nat × Option Nat × Bool)) (seen : Array Bool),
      (A.searchC fuel work seen).1 = A.search fuel work seen
  | 0, _, _ => rfl
  | _ + 1, [], _ => rfl
  | fuel + 1, (p, q, d) :: work, seen => by
    simp only [searchC, search]
    split
    · rfl
    · exact searchC_fst A fuel _ _

/-- With at most `D` edges out of any state, the search's work is at most `fuel · (1 + D²)`. -/
theorem searchC_le (A : Auto) (D : Nat) (hD : ∀ s, (A.out s).length ≤ D) :
    ∀ (fuel : Nat) (work : List (Option Nat × Option Nat × Bool)) (seen : Array Bool),
      (A.searchC fuel work seen).2 ≤ fuel * (1 + D * D)
  | 0, _, _ => by simp [searchC]
  | _ + 1, [], _ => by simp [searchC]
  | fuel + 1, (p, q, d) :: work, seen => by
    simp only [searchC]
    split
    · simp only [Nat.succ_mul]; omega
    · have ih := searchC_le A D hD fuel
      have hpq : (A.out p).length * (A.out q).length ≤ D * D := Nat.mul_le_mul (hD p) (hD q)
      generalize (A.pairStep p q d).foldl _ (seen, work) = sw
      obtain ⟨seen', work'⟩ := sw
      have := ih work' seen'
      simp only [Nat.succ_mul]
      omega

/-- `ambiguous`, with the work of its search. -/
def ambiguousC (A : Auto) : Bool × Nat :=
  let states := 2 * (A.size + 1) * (A.size + 1)
  A.searchC (states + 1) [(none, none, false)] ((Array.replicate states false).set! (A.pairIndex none none false) true)

theorem ambiguousC_fst (A : Auto) : A.ambiguousC.1 = A.ambiguous := searchC_fst A _ _ _

/-- **The ambiguity search is polynomial**: at most `(2 (P + 1)² + 1) · (1 + D²)` units, `D` the edges out of a state. -/
theorem ambiguousC_le (A : Auto) (D : Nat) (hD : ∀ s, (A.out s).length ≤ D) :
    A.ambiguousC.2 ≤ (2 * (A.size + 1) * (A.size + 1) + 1) * (1 + D * D) :=
  searchC_le A D hD _ _ _

/-! ## The edges of an automaton -/

/-- The states: the start and the positions. -/
def states (A : Auto) : List (Option Nat) := none :: (List.range A.size).map some

/-- The edges of the automaton: those out of the start and out of every position. -/
def edgeCount (A : Auto) : Nat := (A.states.map fun s => (A.out s).length).sum

theorem mem_states {A : Auto} {s : Option Nat} (h : stateNum s ≤ A.size) : s ∈ A.states := by
  cases s with
  | none => exact List.mem_cons_self ..
  | some p =>
    simp only [stateNum] at h
    exact List.mem_cons_of_mem _ (List.mem_map.mpr ⟨p, List.mem_range.mpr (by omega), rfl⟩)

theorem sum_le_of_nodup_subset {α : Type} [DecidableEq α] (f : α → Nat) :
    ∀ (l U : List α), l.Nodup → l ⊆ U → (l.map f).sum ≤ (U.map f).sum
  | [], _, _, _ => by simp
  | a :: l, U, hn, hs => by
    have ha : a ∈ U := hs List.mem_cons_self
    have hp := ((List.perm_cons_erase ha).map f).sum_nat
    rw [hp]
    simp only [List.map_cons, List.sum_cons]
    have hn' := List.nodup_cons.mp hn
    have := sum_le_of_nodup_subset f l (U.erase a) hn'.2 (fun x hx => by
      have hxa : x ≠ a := fun e => hn'.1 (e ▸ hx)
      exact (List.mem_erase_of_ne hxa).mpr (hs (List.mem_cons_of_mem _ hx)))
    omega

/-- A state of the automaton has at most `edgeCount` edges out of it. -/
theorem out_le_edgeCount {A : Auto} {s : Option Nat} (h : s ∈ A.states) : (A.out s).length ≤ A.edgeCount := by
  have := sum_le_of_nodup_subset (fun s => (A.out s).length) [s] A.states (by simp)
    (fun x hx => by simp only [List.mem_singleton] at hx; subst hx; exact h)
  simpa [edgeCount] using this

/-! ## Matching against the edges -/

/-- **One step follows each edge at most once**: its work is at most `P + 1 + E`. -/
theorem stepCost_le_edges (A : Auto) {live : List (Option Nat × Caps)} (h : A.LiveWF live) :
    A.stepCost live ≤ A.size + 1 + A.edgeCount := by
  have hlen := liveWF_length h
  have hsum : ((live.map (·.1)).map fun s => (A.out s).length).sum ≤ A.edgeCount :=
    sum_le_of_nodup_subset _ _ A.states h.1 (fun s hs => by
      obtain ⟨x, hx, rfl⟩ := List.mem_map.mp hs
      exact mem_states (h.2 x hx))
  have heq : ∀ l : List (Option Nat × Caps), (l.map fun x => (A.out x.1).length + 1).sum =
      ((l.map (·.1)).map fun s => (A.out s).length).sum + l.length := by
    intro l
    induction l with
    | nil => rfl
    | cons x l ih => simp only [List.map_cons, List.sum_cons, List.length_cons]; rw [ih]; omega
  have := heq live
  simp only [stepCost]
  omega

theorem goCost_le_edges (A : Auto) (hv : A.OutInRange) :
    ∀ (w : List Char) (i : Nat) (live : List (Option Nat × Caps)), A.LiveWF live →
      A.goCost w i live ≤ (w.length + 1) * (A.size + 1 + A.edgeCount)
  | [], _, live, h => by
    simp only [goCost, List.length_nil, Nat.zero_add, Nat.one_mul]
    have := liveWF_length h
    omega
  | c :: w, i, live, h => by
    have hstep := stepCost_le_edges A h
    have hlive := step_live A hv c i live
    simp only [goCost, List.length_cons]
    rw [Nat.succ_mul (w.length + 1)]
    cases hs : A.step c i live with
    | nil => simp only; omega
    | cons x xs =>
      rw [hs] at hlive
      have := goCost_le_edges A hv w (i + 1) (x :: xs) hlive
      simp only
      omega

/--
**Matching is linear in the text, with the automaton's edges as the
constant**: `run` on a text of length `L` costs at most
`(L + 1) · (P + 1 + E)` units, `P` the positions and `E` the edges.
-/
theorem runCost_le_edges (A : Auto) (hv : A.OutInRange) (tags : Nat) (w : List Char) :
    A.runCost tags w ≤ (w.length + 1) * (A.size + 1 + A.edgeCount) :=
  goCost_le_edges A hv w 0 _ ⟨by simp, by simp [stateNum]⟩

end Auto

/-! ## For the automaton of a pattern -/

theorem groupFollow_size (size : Nat) (es : List (Nat × Nat × List Nat)) : (groupFollow size es).size = size := by
  unfold groupFollow
  simp only [Array.size_map]
  suffices ∀ (l : List (Nat × Nat × List Nat)) (acc : Array (List (Nat × List Nat))), acc.size = size →
      (l.foldl (fun (acc : Array (List (Nat × List Nat))) (p, q, t) =>
        if p < size then acc.modify p ((q, t) :: ·) else acc) acc).size = size from
    this es _ (by simp)
  intro l
  induction l with
  | nil => intro acc h; exact h
  | cons x l ih =>
    intro acc h
    obtain ⟨p, q, t⟩ := x
    simp only [List.foldl_cons]
    apply ih
    split <;> simp [h]

/-- Every state of a pattern's automaton has at most `edgeCount` edges out of it (outside the states, none). -/
theorem auto_out_le (e : Core) (s : Option Nat) : (e.auto.out s).length ≤ e.auto.edgeCount := by
  by_cases hs : Auto.stateNum s ≤ e.auto.size
  · exact Auto.out_le_edgeCount (Auto.mem_states hs)
  · cases s with
    | none => simp [Auto.stateNum] at hs
    | some p =>
      simp only [Auto.stateNum] at hs
      have hsz : e.auto.follow.size = e.auto.size := by
        simp only [Core.auto]; exact groupFollow_size _ _
      have : e.auto.follow.getD p [] = [] := by
        simp only [Array.getD_eq_getD_getElem?]
        rw [Array.getElem?_eq_none (by omega)]
        rfl
      simp only [Auto.out, this, List.length_nil, Nat.zero_le]

/--
**The ambiguity check of a pattern, counted**: it answers as `ambiguous`,
with at most `(2 (P + 1)² + 1) · (1 + E²)` units of work, `P` the
pattern's positions and `E` its automaton's edges.
-/
theorem auto_ambiguousC (e : Core) :
    e.auto.ambiguousC.1 = e.auto.ambiguous ∧
    e.auto.ambiguousC.2 ≤ (2 * (e.sets.length + 1) * (e.sets.length + 1) + 1) *
      (1 + e.auto.edgeCount * e.auto.edgeCount) := by
  refine ⟨Auto.ambiguousC_fst _, ?_⟩
  have := Auto.ambiguousC_le e.auto _ (auto_out_le e)
  rwa [auto_size] at this

/--
**Matching a text against a pattern** costs at most `(L + 1) · (P + 1 + E)`
units, `L` the text's length: `c = 1` unit per live entry and per edge
followed, at most one live entry per position.
-/
theorem auto_runCost_le_edges (e : Core) (tags : Nat) (w : List Char) :
    e.auto.runCost tags w ≤ (w.length + 1) * (e.sets.length + 1 + e.auto.edgeCount) := by
  have := Auto.runCost_le_edges e.auto (auto_outInRange e) tags w
  rwa [auto_size] at this

/-! ## Examples, counted -/

-- `"ab"`: 2 positions, 2 edges (start → a, a → b); the search visits 3 pair states.
#guard (Core.lit "ab".toList).auto.edgeCount == 2
#guard (Core.lit "ab".toList).auto.ambiguousC == (false, 5)
-- `"a" | "a"`: ambiguous; found at the second pair state.
#guard (Core.alt (.sym 0 [(97, 97)]) (.sym 0 [(97, 97)])).auto.ambiguousC.1 == true
-- `("a" | "b")*`: 2 positions, 6 edges; the work stays within the bound.
#guard
  let e := Core.star (.alt (.sym 0 [(97, 97)]) (.sym 0 [(98, 98)]))
  e.auto.edgeCount == 6 &&
  e.auto.ambiguousC.2 ≤ (2 * 3 * 3 + 1) * (1 + 6 * 6) &&
  e.auto.runCost 0 "abab".toList ≤ 5 * (3 + 6)

end Haus.RuleLang
