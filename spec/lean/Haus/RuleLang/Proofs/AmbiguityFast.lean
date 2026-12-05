import Haus.RuleLang.Proofs.Search
import Haus.RuleLang.Proofs.MeetingPairs

/-!
# The faster ambiguity search is the search

`Auto.ambiguousFast` returns what `Auto.ambiguous` returns, for every
automaton (`ambiguous_eq_ambiguousFast`), so the compiled code runs it
(`@[csimp]`) while the proofs read `ambiguous`:

* the table of meeting sets is exact: `MeetTable.meets` on the built table
  is `CharSet.meets` on the two positions' sets (`meets_build`), when every
  range is written low to high (through `mem_meetingPairs`);
* `pairStepFast` steps to the same pair states as `pairStep`, as sets
  (`mem_pairStepFast`);
* `searchWith` answers, like `search`, whether a reachable pair state can
  end two ways, for any step function with `pairStep`'s pair states
  (`searchWith_iff`, `search_iff`'s proof with the step function a
  parameter);
* an automaton that isn't `wellFormed` is checked by `ambiguous` itself.
-/

namespace Haus.RuleLang
open Haus

namespace Auto

/-! ## The table of meeting sets -/

/-- Marking the pairs of `l` at `a * k + b` marks exactly them, and keeps the size. -/
theorem foldl_mark (k : Nat) :
    ∀ (l : List (Nat × Nat)) (m : Array Bool),
      (l.foldl (fun (m : Array Bool) x => m.set! (x.1 * k + x.2) true) m).size = m.size ∧
      ∀ i, i < m.size → ((l.foldl (fun (m : Array Bool) x => m.set! (x.1 * k + x.2) true) m)[i]?.getD false = true ↔
        m[i]?.getD false = true ∨ ∃ a b, (a, b) ∈ l ∧ a * k + b = i)
  | [], m => ⟨rfl, fun i _ => by simp⟩
  | (a, b) :: l, m => by
    simp only [List.foldl_cons]
    obtain ⟨hs, hi⟩ := foldl_mark k l (m.set! (a * k + b) true)
    refine ⟨by rw [hs]; simp, fun i hlt => ?_⟩
    rw [hi i (by simpa using hlt)]
    simp only [Array.set!_eq_setIfInBounds, Array.getElem?_setIfInBounds,
      List.mem_cons, Prod.mk.injEq]
    by_cases hab : a * k + b = i
    · subst hab; simp [hlt]; exact .inr ⟨a, b, .inl ⟨rfl, rfl⟩, rfl⟩
    · simp only [hab, ite_false]
      constructor
      · rintro (h | ⟨a', b', hm, he⟩)
        · exact .inl h
        · exact .inr ⟨a', b', .inr hm, he⟩
      · rintro (h | ⟨a', b', (⟨rfl, rfl⟩ | hm), he⟩)
        · exact .inl h
        · exact absurd he hab
        · exact .inr ⟨a', b', hm, he⟩

theorem index_inj {k a b a' b' : Nat} (hb : b < k) (hb' : b' < k) (h : a * k + b = a' * k + b') :
    a = a' ∧ b = b' := by
  have hm : ∀ x y, y < k → (x * k + y) % k = y := fun x y hy => by
    rw [Nat.mul_comm, Nat.mul_add_mod, Nat.mod_eq_of_lt hy]
  have hbb : b = b' := by rw [← hm a b hb, ← hm a' b' hb', h]
  subst hbb
  have hk : 0 < k := Nat.lt_of_le_of_lt (Nat.zero_le _) hb
  have hak : a * k = a' * k := Nat.add_right_cancel h
  exact ⟨Nat.eq_of_mul_eq_mul_right hk hak, rfl⟩

@[simp] theorem meets_nil_left (t : CharSet) : CharSet.meets [] t = false := rfl
@[simp] theorem meets_nil_right (s : CharSet) : CharSet.meets s [] = false := by
  simp [CharSet.meets]

/-- **The table is exact**: for sets written low to high, it says whether two positions' sets meet. -/
theorem meets_build {sets : Array CharSet} (hord : RangesOrdered sets) (x y : Nat) :
    (MeetTable.build sets).meets x y = (sets.getD x []).meets (sets.getD y []) := by
  simp only [MeetTable.build, MeetTable.meets, Array.getElem?_map, Array.getD_eq_getD_getElem?]
  generalize hD : sets.toList.eraseDups = D
  have hmemD : ∀ s, s ∈ D ↔ s ∈ sets := fun s => by rw [← hD, List.mem_eraseDups, Array.mem_toList_iff]
  have hordD : RangesOrdered D.toArray := fun s hs => hord s ((hmemD s).mp (by simpa using hs))
  cases hx : sets[x]? with
  | none => simp
  | some s =>
    cases hy : sets[y]? with
    | none => simp
    | some t =>
      simp only [Option.map_some, Option.getD_some]
      have hs : s ∈ D := (hmemD s).mpr (Array.mem_of_getElem? hx)
      have ht : t ∈ D := (hmemD t).mpr (Array.mem_of_getElem? hy)
      have ha : D.idxOf s < D.length := List.idxOf_lt_length_of_mem hs
      have hb : D.idxOf t < D.length := List.idxOf_lt_length_of_mem ht
      have hDa : D.toArray[D.idxOf s]? = some s := by simp [ha, List.getElem_idxOf]
      have hDb : D.toArray[D.idxOf t]? = some t := by simp [hb, List.getElem_idxOf]
      have hlt : D.idxOf s * D.length + D.idxOf t < (Array.replicate (D.length * D.length) false).size := by
        simp only [Array.size_replicate]
        have := Nat.mul_le_mul_right D.length (show D.idxOf s + 1 ≤ D.length by omega)
        rw [Nat.add_mul, Nat.one_mul] at this
        omega
      rw [Bool.eq_iff_iff, (foldl_mark D.length _ _).2 _ hlt]
      simp only [Array.getElem?_replicate]
      constructor
      · rintro (h | ⟨a', b', hm, he⟩)
        · split at h <;> simp at h
        · obtain ⟨s', t', hs', ht', hst⟩ := (mem_meetingPairs _ _ hordD hordD a' b').mp hm
          have hb' : b' < D.length := by simpa using (Array.getElem?_eq_some_iff.mp ht').1
          obtain ⟨rfl, rfl⟩ := index_inj hb' hb he
          rw [hDa] at hs'; rw [hDb] at ht'
          cases hs'; cases ht'
          exact hst
      · intro h
        exact .inr ⟨_, _, (mem_meetingPairs _ _ hordD hordD _ _).mpr ⟨s, t, hDa, hDb, h⟩, rfl⟩

/-! ## One step -/

/-- **`pairStepFast` steps as `pairStep` does**: the same pair states, as sets. -/
theorem mem_pairStepFast (A : Auto) (hord : RangesOrdered A.sets) (p q : Option Nat) (d : Bool) (x : PState) :
    x ∈ A.pairStepFast (MeetTable.build A.sets) p q d ↔ x ∈ A.pairStep p q d := by
  unfold pairStepFast
  dsimp only
  split
  · rw [pairStep_iff_spec A hord, mem_pairStepSpec]
    simp only [List.mem_flatMap, List.mem_filterMap, meets_build hord]
    constructor
    · rintro ⟨e, he, e', he', hx⟩
      split at hx
      · next h => exact ⟨e, he, e', he', h, (Option.some.inj hx).symm⟩
      · simp at hx
    · rintro ⟨e, he, e', he', h, rfl⟩
      exact ⟨e, he, e', he', by simp only [h, ite_true]⟩
  · rfl

/-! ## The search with another step function -/

theorem searchWith_succ (A : Auto) (next : Option Nat → Option Nat → Bool → List PState) (fuel : Nat)
    (p q : Option Nat) (d : Bool) (work : List PState) (seen : Array Bool) :
    A.searchWith next (fuel + 1) ((p, q, d) :: work) seen =
      if A.endsTwo p q d then true
      else A.searchWith next fuel ((next p q d).foldl A.pushStep (seen, work)).2
        ((next p q d).foldl A.pushStep (seen, work)).1 := rfl

/--
`search_iff` for `searchWith`: with a step function that gives `pairStep`'s
pair states, the search answers whether some reachable pair state can end
two ways. The invariant is `search`'s own (`SearchInv`).
-/
theorem searchWith_iff (A : Auto) (hv : A.OutInRange) (next : Option Nat → Option Nat → Bool → List PState)
    (hnext : ∀ p q d x, x ∈ next p q d ↔ x ∈ A.pairStep p q d) :
    ∀ (fuel : Nat) (work : List PState) (seen : Array Bool), A.SearchInv fuel work seen →
      (A.searchWith next fuel work seen = true ↔ ∃ x, A.Reach x ∧ A.endsTwo x.1 x.2.1 x.2.2 = true)
  | 0, _, _, h => absurd h.fuel_ok (Nat.not_lt_zero _)
  | fuel + 1, [], seen, h => by
    simp only [searchWith, Bool.false_eq_true, false_iff, not_exists, not_and]
    have seenAll : ∀ x, A.Reach x → A.seen? seen x = true := by
      intro x hx
      induction hx with
      | init => exact h.start
      | @next p q d y hr hy ih =>
        rcases h.closed _ (reach_valid hv hr) ih with h' | ⟨_, h'⟩
        · exact absurd h' List.not_mem_nil
        · exact h' y hy
    intro x hx he
    rcases h.closed x (reach_valid hv hx) (seenAll x hx) with h' | ⟨h', _⟩
    · exact absurd h' List.not_mem_nil
    · rw [h'] at he; exact absurd he Bool.false_ne_true
  | fuel + 1, (p, q, d) :: work, seen, h => by
    have hx : A.Reach (p, q, d) := h.reach _ (List.mem_cons_self ..)
    rw [searchWith_succ]
    by_cases he : A.endsTwo p q d = true
    · simp only [he, ite_true, true_iff]; exact ⟨_, hx, he⟩
    · simp only [he, Bool.false_eq_true, ite_false]
      have hL : ∀ y ∈ next p q d, A.ValidPair y := fun y hy => pairStep_valid hv ((hnext _ _ _ _).mp hy)
      obtain ⟨h1, h2, h3, h4, h5, h6, h7⟩ :=
        pushNew_spec A A.pushStep (pushStep_eq A) (next p q d) seen work hL h.size_eq
      refine searchWith_iff A hv next hnext fuel _ _
        ⟨h1, fun z hz => ?_, fun z hz hs => ?_, h4 _ (by simp [ValidPair, stateNum]) h.start, ?_⟩
      · rcases h2 z hz with h' | h'
        · exact h.reach z (List.mem_cons_of_mem _ h')
        · exact .next hx ((hnext _ _ _ _).mp h')
      · rcases h6 z hz hs with h' | h'
        · rcases h.closed z hz h' with h'' | ⟨hno, hsucc⟩
          · rcases List.mem_cons.mp h'' with rfl | h''
            · exact .inr ⟨by simpa using he, fun y hy => h5 y ((hnext _ _ _ _).mpr hy)⟩
            · exact .inl (h3 z h'')
          · exact .inr ⟨hno, fun y hy => h4 y (pairStep_valid hv hy) (hsucc y hy)⟩
        · exact .inl h'
      · have := h.fuel_ok
        simp only [List.length_cons] at this
        omega

/-! ## The whole check -/

theorem wellFormed_ordered {A : Auto} (h : A.wellFormed = true) : RangesOrdered A.sets := by
  simp only [wellFormed, Bool.and_eq_true, Array.all_eq_true_iff_forall_mem, List.all_eq_true,
    decide_eq_true_eq] at h
  exact fun s hs r hr => h.1.1 s hs r hr

theorem wellFormed_outInRange {A : Auto} (h : A.wellFormed = true) : A.OutInRange := by
  simp only [wellFormed, Bool.and_eq_true, Array.all_eq_true_iff_forall_mem, List.all_eq_true,
    decide_eq_true_eq] at h
  intro s q t hq
  cases s with
  | none => exact h.1.2 (q, t) hq
  | some p =>
    simp only [out, Array.getD_eq_getD_getElem?] at hq
    cases hp : A.follow[p]? with
    | none => simp [hp] at hq
    | some es => simp only [hp, Option.getD_some] at hq; exact h.2 es (Array.mem_of_getElem? hp) (q, t) hq

/-- **`ambiguousFast` is `ambiguous`**, for every automaton. -/
theorem ambiguousFast_eq (A : Auto) : A.ambiguousFast = A.ambiguous := by
  unfold ambiguousFast
  split
  · next hwf =>
    have hv := wellFormed_outInRange hwf
    have hnext := mem_pairStepFast A (wellFormed_ordered hwf)
    rw [Bool.eq_iff_iff, ambiguous_iff_reach A hv]
    have hinit : A.ValidPair (none, none, false) := by simp [ValidPair, stateNum]
    have hlt := pairIdx_lt hinit
    have hset : ∀ x, A.ValidPair x →
        A.seen? ((Array.replicate A.numStates false).set! (A.pairIdx (none, none, false)) true) x =
          (if x = (none, none, false) then true else A.seen? (Array.replicate A.numStates false) x) :=
      fun x hx => seen?_set hx hinit (by simp)
    refine searchWith_iff A hv _ hnext _ _ _ ⟨by simp [numStates], fun z hz => ?_, fun z hz hs => ?_, ?_, ?_⟩
    · simp only [List.mem_singleton] at hz; subst hz; exact .init
    · have : A.seen? ((Array.replicate A.numStates false).set! (A.pairIdx (none, none, false)) true) z = true := hs
      rw [hset z hz] at this
      split at this
      · next h => exact .inl (by simp [h])
      · simp [seen?, pairIdx_lt hz] at this
    · show A.seen? ((Array.replicate A.numStates false).set! (A.pairIdx (none, none, false)) true) _ = true
      rw [hset _ hinit]; simp
    · show ((Array.replicate A.numStates false).set! (A.pairIdx (none, none, false)) true).count false + 1 <
        A.numStates + 1
      rw [Array.set!_eq_setIfInBounds, Array.setIfInBounds, dite_eq_left_of_eq_true (eq_true (by simpa using hlt)),
        Array.count_set (by simpa using hlt)]
      simp
      have : 0 < A.numStates := Nat.lt_of_le_of_lt (Nat.zero_le _) hlt
      omega
  · rfl

/-- The compiled code checks ambiguity with `ambiguousFast`. -/
@[csimp] theorem ambiguous_eq_ambiguousFast : @ambiguous = @ambiguousFast := by
  funext A
  exact (ambiguousFast_eq A).symm

end Auto

end Haus.RuleLang
