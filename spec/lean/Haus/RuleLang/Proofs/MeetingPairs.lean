import Haus.RuleLang.Proofs.Glushkov

/-!
# `pairStep` and `pairStepSpec` give the same pair states

`Auto.pairStepSpec` is the definition: every pair of edges whose target
sets meet. `Auto.pairStep` computes it with `meetingPairs`, an interval
join: all ranges sorted by their start, swept once, each range paired with
the other side's ranges still open. `pairStep_iff_spec`: as sets, the two
lists hold the same pair states, for sets whose ranges are written low to
high (as loading builds every set).

The sweep is proven for any order of ranges (`sweep_pairs`): a range is
paired with an earlier one of the other side when every start between
them, its own included, is at most the earlier range's end. On ranges
sorted by start that is: the later start is at most the earlier end, which
for ranges written low to high is exactly overlap.
-/

namespace Haus.RuleLang
open Haus

namespace Auto

/-- A range in the sweep: start, end, side (`false` for the first list of sets), index of its set. -/
abbrev Event := Nat × Nat × Bool × Nat

/-- After the events `P`, the range `(h, i)` of side `s` is still open: no later start is past its end. -/
def Opens (s : Bool) (P : List Event) (h i : Nat) : Prop :=
  ∃ P₁ lo P₂, P = P₁ ++ (lo, h, s, i) :: P₂ ∧ ∀ z ∈ P₂, z.1 ≤ h

/-- After the events `P`, the pair `(i, j)` was reported: a range of one side, then one of the other, with every start in between at most the first range's end. -/
def Paired (P : List Event) (i j : Nat) : Prop :=
  ∃ P₁ x P₂ y P₃, P = P₁ ++ x :: (P₂ ++ y :: P₃) ∧ x.2.2.1 ≠ y.2.2.1 ∧ (∀ z ∈ P₂ ++ [y], z.1 ≤ x.2.1) ∧
    (if x.2.2.1 then (y.2.2.2, x.2.2.2) else (x.2.2.2, y.2.2.2)) = (i, j)

theorem snoc_split {α : Type} {P P₁ P₂ : List α} {x y : α} :
    P₁ ++ x :: P₂ = P ++ [y] ↔ (P₂ = [] ∧ x = y ∧ P₁ = P) ∨ (∃ P₂', P₂ = P₂' ++ [y] ∧ P = P₁ ++ x :: P₂') := by
  constructor
  · intro h
    rcases List.eq_nil_or_concat P₂ with rfl | ⟨P₂', z, rfl⟩
    · obtain ⟨h1, h2⟩ := List.append_inj' h rfl
      simp only [List.cons.injEq, and_true] at h2
      exact .inl ⟨rfl, h2, h1⟩
    · have : (P₁ ++ x :: P₂') ++ [z] = P ++ [y] := by simpa using h
      obtain ⟨h1, h2⟩ := List.append_inj' this rfl
      simp only [List.cons.injEq, and_true] at h2
      subst h2
      exact .inr ⟨P₂', by simp, h1.symm⟩
  · rintro (⟨rfl, rfl, rfl⟩ | ⟨P₂', rfl, rfl⟩) <;> simp

theorem opens_snoc (s : Bool) (P : List Event) (y : Event) (h i : Nat) :
    Opens s (P ++ [y]) h i ↔ (y.2 = (h, s, i)) ∨ (Opens s P h i ∧ y.1 ≤ h) := by
  constructor
  · rintro ⟨P₁, lo, P₂, he, hz⟩
    rcases snoc_split.mp he.symm with ⟨rfl, rfl, rfl⟩ | ⟨P₂', rfl, rfl⟩
    · exact .inl rfl
    · exact .inr ⟨⟨P₁, lo, P₂', rfl, fun z hz' => hz z (by simp [hz'])⟩, hz y (by simp)⟩
  · rintro (hy | ⟨⟨P₁, lo, P₂, rfl, hz⟩, hy⟩)
    · obtain ⟨lo, b⟩ := y
      simp only at hy; subst hy
      exact ⟨P, lo, [], rfl, by simp⟩
    · refine ⟨P₁, lo, P₂ ++ [y], by simp, fun z hz' => ?_⟩
      rcases List.mem_append.mp hz' with hz' | hz'
      · exact hz z hz'
      · rw [List.mem_singleton.mp hz']; exact hy

theorem paired_snoc (P : List Event) (y : Event) (i j : Nat) :
    Paired (P ++ [y]) i j ↔ Paired P i j ∨
      ∃ h k, Opens (!y.2.2.1) P h k ∧ y.1 ≤ h ∧
        (if y.2.2.1 then (k, y.2.2.2) else (y.2.2.2, k)) = (i, j) := by
  constructor
  · rintro ⟨P₁, x, P₂, y', P₃, he, hs, hz, ho⟩
    rcases List.eq_nil_or_concat P₃ with rfl | ⟨P₃', z, rfl⟩
    · have : (P₁ ++ x :: P₂) ++ [y'] = P ++ [y] := by simpa using he.symm
      obtain ⟨h1, h2⟩ := List.append_inj' this rfl
      simp only [List.cons.injEq, and_true] at h2
      subst h2
      obtain ⟨a, b, c, d⟩ := x
      obtain ⟨a', b', c', d'⟩ := y'
      simp only at hs ho hz ⊢
      have hc : c = !c' := by cases c <;> cases c' <;> simp_all
      subst hc
      refine .inr ⟨b, d, ⟨P₁, a, P₂, h1.symm, fun z h => hz z (by simp [h])⟩, hz (a', b', c', d') (by simp), ?_⟩
      cases c' <;> simp_all
    · have : (P₁ ++ x :: (P₂ ++ y' :: P₃')) ++ [z] = P ++ [y] := by simpa using he.symm
      obtain ⟨h1, _⟩ := List.append_inj' this rfl
      exact .inl ⟨P₁, x, P₂, y', P₃', h1.symm, hs, hz, ho⟩
  · rintro (⟨P₁, x, P₂, y', P₃, rfl, hs, hz, ho⟩ | ⟨h, k, ⟨P₁, lo, P₂, rfl, hz⟩, hy, ho⟩)
    · exact ⟨P₁, x, P₂, y', P₃ ++ [y], by simp, hs, hz, ho⟩
    · refine ⟨P₁, (lo, h, !y.2.2.1, k), P₂, y, [], by simp, by simp, fun z hz' => ?_, ?_⟩
      · rcases List.mem_append.mp hz' with hz' | hz'
        · exact hz z hz'
        · rw [List.mem_singleton.mp hz']; exact hy
      · simp only at ho ⊢
        cases hb : y.2.2.1 <;> simp_all

/-- Induction from the right end of a list. -/
theorem snoc_ind {α : Type} {motive : List α → Prop} (nil : motive [])
    (snoc : ∀ l a, motive l → motive (l ++ [a])) (l : List α) : motive l := by
  rw [← List.reverse_reverse l]
  induction l.reverse with
  | nil => exact nil
  | cons a l ih => rw [List.reverse_cons]; exact snoc _ _ ih

/-- The state of the sweep after any events: what is open, and what was paired. -/
theorem sweep_spec (f : List (Nat × Nat) × List (Nat × Nat) × List (Nat × Nat) → Event →
      List (Nat × Nat) × List (Nat × Nat) × List (Nat × Nat))
    (hf : ∀ st y, f st y =
      if y.2.2.1 = true then
        (st.1.filter (fun x => decide (y.1 ≤ x.1)),
          (y.2.1, y.2.2.2) :: st.2.1.filter (fun x => decide (y.1 ≤ x.1)),
          (st.1.filter (fun x => decide (y.1 ≤ x.1))).map (fun x => (x.2, y.2.2.2)) ++ st.2.2)
      else
        ((y.2.1, y.2.2.2) :: st.1.filter (fun x => decide (y.1 ≤ x.1)),
          st.2.1.filter (fun x => decide (y.1 ≤ x.1)),
          (st.2.1.filter (fun x => decide (y.1 ≤ x.1))).map (fun x => (y.2.2.2, x.2)) ++ st.2.2))
    (P : List Event) :
    (∀ h i, (h, i) ∈ (P.foldl f ([], [], [])).1 ↔ Opens false P h i) ∧
    (∀ h i, (h, i) ∈ (P.foldl f ([], [], [])).2.1 ↔ Opens true P h i) ∧
    (∀ i j, (i, j) ∈ (P.foldl f ([], [], [])).2.2 ↔ Paired P i j) := by
  induction P using snoc_ind with
  | nil =>
    refine ⟨fun h i => ?_, fun h i => ?_, fun i j => ?_⟩
    · simp only [List.foldl_nil, List.not_mem_nil, false_iff]
      rintro ⟨P₁, _, _, h, _⟩; simp at h
    · simp only [List.foldl_nil, List.not_mem_nil, false_iff]
      rintro ⟨P₁, _, _, h, _⟩; simp at h
    · simp only [List.foldl_nil, List.not_mem_nil, false_iff]
      rintro ⟨P₁, _, _, _, _, h, _⟩; simp at h
  | snoc P y ih =>
    obtain ⟨o1, o2, ps⟩ := ih
    rw [List.foldl_append, List.foldl_cons, List.foldl_nil, hf]
    generalize P.foldl f ([], [], []) = st at o1 o2 ps
    obtain ⟨lo, hi, s, k⟩ := y
    refine ⟨fun h i => ?_, fun h i => ?_, fun i j => ?_⟩
    · rw [opens_snoc]
      cases s <;> simp [o1, and_comm, eq_comm]
    · rw [opens_snoc]
      cases s <;> simp [o2, and_comm, eq_comm]
    · rw [paired_snoc]
      cases s
      · simp only [Bool.false_eq_true, ite_false, List.mem_append, List.mem_map, List.mem_filter,
          decide_eq_true_eq, Prod.mk.injEq, Prod.exists, Bool.not_false, ps, o2]
        constructor
        · rintro (⟨h, k', ⟨ho, hl⟩, rfl, rfl⟩ | hp)
          · exact .inr ⟨h, k', ho, hl, rfl, rfl⟩
          · exact .inl hp
        · rintro (hp | ⟨h, k', ho, hl, rfl, rfl⟩)
          · exact .inr hp
          · exact .inl ⟨h, k', ⟨ho, hl⟩, rfl, rfl⟩
      · simp only [ite_true, List.mem_append, List.mem_map, List.mem_filter,
          decide_eq_true_eq, Prod.mk.injEq, Prod.exists, Bool.not_true, ps, o1]
        constructor
        · rintro (⟨h, k', ⟨ho, hl⟩, rfl, rfl⟩ | hp)
          · exact .inr ⟨h, k', ho, hl, rfl, rfl⟩
          · exact .inl hp
        · rintro (hp | ⟨h, k', ho, hl, rfl, rfl⟩)
          · exact .inr hp
          · exact .inl ⟨h, k', ⟨ho, hl⟩, rfl, rfl⟩

/-- Two different members of a list stand in it in one order or the other. -/
theorem two_mem_order {α : Type} : ∀ {l : List α} {a b : α}, a ∈ l → b ∈ l → a ≠ b →
    ∃ P₁ P₂ P₃, l = P₁ ++ a :: (P₂ ++ b :: P₃) ∨ l = P₁ ++ b :: (P₂ ++ a :: P₃)
  | [], _, _, ha, _, _ => absurd ha List.not_mem_nil
  | c :: l, a, b, ha, hb, hne => by
    rcases List.mem_cons.mp ha with rfl | ha'
    · rcases List.mem_cons.mp hb with rfl | hb'
      · exact absurd rfl hne
      · obtain ⟨P₂, P₃, rfl⟩ := List.append_of_mem hb'
        exact ⟨[], P₂, P₃, .inl rfl⟩
    · rcases List.mem_cons.mp hb with rfl | hb'
      · obtain ⟨P₂, P₃, rfl⟩ := List.append_of_mem ha'
        exact ⟨[], P₂, P₃, .inr rfl⟩
      · obtain ⟨P₁, P₂, P₃, h | h⟩ := two_mem_order ha' hb' hne
        · exact ⟨c :: P₁, P₂, P₃, .inl (by simp [h])⟩
        · exact ⟨c :: P₁, P₂, P₃, .inr (by simp [h])⟩

theorem pairwise_split {α : Type} {R : α → α → Prop} {P₁ P₂ P₃ : List α} {x y : α}
    (h : (P₁ ++ x :: (P₂ ++ y :: P₃)).Pairwise R) : (∀ z ∈ P₂ ++ [y], R x z) ∧ (∀ z ∈ P₂, R z y) := by
  have h' := (List.pairwise_append.mp h).2.1
  have hx := (List.pairwise_cons.mp h').1
  have h3 := (List.pairwise_append.mp (List.pairwise_cons.mp h').2).2.2
  refine ⟨fun z hz => ?_, fun z hz => h3 z hz y (List.mem_cons_self ..)⟩
  rcases List.mem_append.mp hz with hz | hz
  · exact hx z (List.mem_append_left _ hz)
  · rw [List.mem_singleton.mp hz]; exact hx y (List.mem_append_right _ (List.mem_cons_self ..))

/-- Every range of every set is written low to high. -/
def RangesOrdered (ss : Array CharSet) : Prop := ∀ s ∈ ss, ∀ r ∈ s, r.1 ≤ r.2

theorem meets_iff (s t : CharSet) :
    s.meets t = true ↔ ∃ r ∈ s, ∃ r' ∈ t, r.1 ≤ r'.2 ∧ r'.1 ≤ r.2 := by
  simp [CharSet.meets, List.any_eq_true]

theorem mem_ranges (side : Bool) (ss : Array CharSet) (e : Event) :
    e ∈ ss.toList.zipIdx.flatMap (fun x => x.1.map fun r => (r.1, r.2, side, x.2)) ↔
      e.2.2.1 = side ∧ ∃ s, ss[e.2.2.2]? = some s ∧ (e.1, e.2.1) ∈ s := by
  obtain ⟨lo, hi, sd, i⟩ := e
  simp only [List.mem_flatMap, List.mem_map, Prod.mk.injEq, Prod.exists]
  constructor
  · rintro ⟨s, i', hm, a, b, hr, rfl, rfl, rfl, rfl⟩
    have := List.mem_zipIdx_iff_getElem?.mp hm
    exact ⟨rfl, s, by simpa using this, hr⟩
  · rintro ⟨rfl, s, hs, hr⟩
    exact ⟨s, i, List.mem_zipIdx_iff_getElem?.mpr (by simpa using hs), lo, hi, hr, rfl, rfl, rfl, rfl⟩

theorem mem_dedupSorted (l : List (Nat × Nat)) (x : Nat × Nat) :
    x ∈ (l.foldl (fun acc x => if (acc.head? == some x) = true then acc else x :: acc) []).reverse ↔ x ∈ l := by
  rw [List.mem_reverse]
  suffices ∀ acc, x ∈ l.foldl (fun acc x => if (acc.head? == some x) = true then acc else x :: acc) acc ↔
      x ∈ acc ∨ x ∈ l by simpa using this []
  induction l with
  | nil => simp
  | cons y l ih =>
    intro acc
    simp only [List.foldl_cons, ih, List.mem_cons]
    split
    · next h =>
      simp only [beq_iff_eq, List.head?_eq_some_iff] at h
      obtain ⟨ys, rfl⟩ := h
      simp only [List.mem_cons]
      constructor
      · rintro ((h | h) | h)
        · exact .inr (.inl h)
        · exact .inl (.inr h)
        · exact .inr (.inr h)
      · rintro (h | h | h)
        · exact .inl h
        · exact .inl (.inl h)
        · exact .inr h
    · simp only [List.mem_cons]
      constructor
      · rintro ((h | h) | h)
        · exact .inr (.inl h)
        · exact .inl h
        · exact .inr (.inr h)
      · rintro (h | h | h)
        · exact .inl (.inr h)
        · exact .inl (.inl h)
        · exact .inr h

/-- **The interval join is exact**: `meetingPairs` lists the pairs of indices whose sets meet. -/
theorem mem_meetingPairs (xs ys : Array CharSet) (hx : RangesOrdered xs) (hy : RangesOrdered ys) (i j : Nat) :
    (i, j) ∈ meetingPairs xs ys ↔ ∃ s t, xs[i]? = some s ∧ ys[j]? = some t ∧ s.meets t = true := by
  simp only [meetingPairs]
  rw [mem_dedupSorted, List.mem_mergeSort]
  generalize hR : (List.flatMap (fun x => List.map (fun x_1 => (x_1.fst, x_1.snd, false, x.snd)) x.fst)
      xs.toList.zipIdx ++
    List.flatMap (fun x => List.map (fun x_1 => (x_1.fst, x_1.snd, true, x.snd)) x.fst) ys.toList.zipIdx) = R
  have hmem : ∀ e, e ∈ R ↔ (e.2.2.1 = false ∧ ∃ s, xs[e.2.2.2]? = some s ∧ (e.1, e.2.1) ∈ s) ∨
      (e.2.2.1 = true ∧ ∃ s, ys[e.2.2.2]? = some s ∧ (e.1, e.2.1) ∈ s) := by
    intro e; rw [← hR, List.mem_append, mem_ranges false xs e, mem_ranges true ys e]
  have hE : ∀ e, e ∈ R.mergeSort (fun a b => decide (a.1 ≤ b.1)) ↔ e ∈ R := fun e => List.mem_mergeSort
  have hsorted : (R.mergeSort (fun a b => decide (a.1 ≤ b.1))).Pairwise (fun a b => decide (a.1 ≤ b.1) = true) :=
    List.pairwise_mergeSort (fun a b c h1 h2 => by simp at *; omega) (fun a b => by simp; omega) R
  generalize R.mergeSort (fun a b => decide (a.1 ≤ b.1)) = E at hE hsorted
  obtain ⟨_, _, hp⟩ := sweep_spec _ (fun st y => rfl) E
  rw [hp]
  simp only [meets_iff]
  constructor
  · rintro ⟨P₁, ⟨lo, hi, sd, k⟩, P₂, ⟨lo', hi', sd', k'⟩, P₃, rfl, hs, hz, ho⟩
    have hxE := (hE (lo, hi, sd, k)).mp (by simp)
    have hyE := (hE _).mp (show (lo', hi', sd', k') ∈ P₁ ++ (lo, hi, sd, k) :: (P₂ ++ (lo', hi', sd', k') :: P₃) by simp)
    have hord := (pairwise_split hsorted).1 (lo', hi', sd', k') (by simp)
    have hcond := hz (lo', hi', sd', k') (by simp)
    simp only [decide_eq_true_eq] at hord hcond
    simp only at hs ho hord hcond
    cases sd <;> cases sd' <;> simp only [ne_eq, not_true_eq_false, not_false_eq_true,
      Bool.true_eq_false, Bool.false_eq_true, ite_true, ite_false, Prod.mk.injEq] at hs ho
    · obtain ⟨rfl, rfl⟩ := ho
      rcases (hmem _).mp hxE with ⟨-, s, hs1, hr1⟩ | ⟨h, _⟩
      · rcases (hmem _).mp hyE with ⟨h, _⟩ | ⟨-, t, ht1, hr2⟩
        · simp at h
        · exact ⟨s, t, hs1, ht1, _, hr1, _, hr2, by have := hy t (Array.mem_of_getElem? ht1) _ hr2; simp at this ⊢; omega, hcond⟩
      · simp at h
    · obtain ⟨rfl, rfl⟩ := ho
      rcases (hmem _).mp hyE with ⟨-, s, hs1, hr1⟩ | ⟨h, _⟩
      · rcases (hmem _).mp hxE with ⟨h, _⟩ | ⟨-, t, ht1, hr2⟩
        · simp at h
        · exact ⟨s, t, hs1, ht1, _, hr1, _, hr2, hcond, by have := hx s (Array.mem_of_getElem? hs1) _ hr1; simp at this ⊢; omega⟩
      · simp at h
  · rintro ⟨s, t, hs1, ht1, ⟨lo, hi⟩, hr1, ⟨lo', hi'⟩, hr2, h1, h2⟩
    have ha : (lo, hi, false, i) ∈ E := (hE _).mpr ((hmem _).mpr (.inl ⟨rfl, s, hs1, hr1⟩))
    have hb : (lo', hi', true, j) ∈ E := (hE _).mpr ((hmem _).mpr (.inr ⟨rfl, t, ht1, hr2⟩))
    obtain ⟨P₁, P₂, P₃, he | he⟩ := two_mem_order ha hb (by simp)
    · subst he
      have hord := (pairwise_split hsorted).2
      refine ⟨P₁, _, P₂, _, P₃, rfl, by simp, fun z hz => ?_, by simp⟩
      rcases List.mem_append.mp hz with hz | hz
      · have := hord z hz; simp at this; simp at h2; show z.1 ≤ hi; omega
      · rw [List.mem_singleton.mp hz]; simpa using h2
    · subst he
      have hord := (pairwise_split hsorted).2
      refine ⟨P₁, _, P₂, _, P₃, rfl, by simp, fun z hz => ?_, by simp⟩
      rcases List.mem_append.mp hz with hz | hz
      · have := hord z hz; simp at this; simp at h1; show z.1 ≤ hi'; omega
      · rw [List.mem_singleton.mp hz]; simpa using h1

theorem mem_pairStepSpec (A : Auto) (p q : Option Nat) (d : Bool) (x : Option Nat × Option Nat × Bool) :
    x ∈ A.pairStepSpec p q d ↔ ∃ e ∈ A.out p, ∃ e' ∈ A.out q,
      (A.sets.getD e.1 []).meets (A.sets.getD e'.1 []) = true ∧ x = pairOf d e e' := by
  simp only [pairStepSpec, List.mem_flatMap, List.mem_filterMap]
  constructor
  · rintro ⟨e, he, e', he', hx⟩
    split at hx
    · next h => exact ⟨e, he, e', he', h, (Option.some.inj hx).symm⟩
    · simp at hx
  · rintro ⟨e, he, e', he', h, rfl⟩
    exact ⟨e, he, e', he', by simpa using h⟩

/--
**`pairStep` computes `pairStepSpec`**: the same pair states, as sets, when
every range of every set is written low to high (as loading builds every
set: a range `"a".."f"` must be in order, and single characters are one
point).
-/
theorem pairStep_iff_spec (A : Auto) (hwf : RangesOrdered A.sets) (p q : Option Nat) (d : Bool)
    (x : Option Nat × Option Nat × Bool) : x ∈ A.pairStep p q d ↔ x ∈ A.pairStepSpec p q d := by
  have hsets : ∀ (es : Array (Nat × List Nat)), RangesOrdered (es.map fun e => A.sets.getD e.1 []) := by
    intro es s hs r hr
    obtain ⟨e, _, rfl⟩ := Array.mem_map.mp hs
    simp only [Array.getD_eq_getD_getElem?] at hr
    cases h : A.sets[e.1]? with
    | none => simp [h] at hr
    | some s' => simp only [h, Option.getD_some] at hr; exact hwf s' (Array.mem_of_getElem? h) r hr
  simp only [pairStep, List.mem_filterMap]
  rw [mem_pairStepSpec]
  constructor
  · rintro ⟨⟨i, j⟩, hij, hx⟩
    split at hx
    · next e e' he he' =>
      obtain ⟨s, t, hs, ht, hm⟩ := (mem_meetingPairs _ _ (hsets _) (hsets _) i j).mp hij
      simp only [Array.getElem?_map, he, he', Option.map_some, Option.some.injEq] at hs ht
      subst hs ht
      exact ⟨e, by simpa using Array.mem_of_getElem? he, e', by simpa using Array.mem_of_getElem? he', hm,
        (Option.some.inj hx).symm⟩
    · simp at hx
  · rintro ⟨e, he, e', he', hm, rfl⟩
    obtain ⟨i, hi⟩ := List.mem_iff_getElem?.mp he
    obtain ⟨j, hj⟩ := List.mem_iff_getElem?.mp he'
    refine ⟨(i, j), (mem_meetingPairs _ _ (hsets _) (hsets _) i j).mpr ⟨_, _, ?_, ?_, hm⟩, ?_⟩
    · simp [hi]
    · simp [hj]
    · simp [hi, hj]

end Auto

end Haus.RuleLang
