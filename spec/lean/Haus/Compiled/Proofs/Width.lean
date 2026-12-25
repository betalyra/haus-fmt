import Haus.Compiled.Pattern

/-!
# The width is the degeneracy plus one, and bounds every clique (rules.md §7.5)

rules.md §7.5 defines the width by taking positions away: "Take away, again
and again, a position with the fewest co-live neighbours left: the largest
number of neighbours any had when it was taken away, plus 1, is the width".
`Peels adj S k` says that sentence for the vertices `S`, with `k` the largest
number. The theorems:

* `degeneracy1_peels`: `degeneracy1`, the function loading runs, gives such a
  `k`, plus one;
* `Peels.unique`: whichever of several vertices is taken first, the number is
  the same, as §7.5 says;
* `Peels.clique` and `clique_le_degeneracy1`: vertices that are all joined to
  each other are at most `k + 1`.
-/

namespace Haus.Compiled
open Haus

/-- The neighbours of `x` in `S`. -/
def neighbours (adj : Nat → Nat → Bool) (S : List Nat) (x : Nat) : Nat := S.countP (adj x)

/--
`Peels adj S k`: taking away from `S`, again and again, a vertex with the
fewest neighbours left, `k` is the largest number of neighbours any had when
it was taken away.
-/
inductive Peels (adj : Nat → Nat → Bool) : List Nat → Nat → Prop
  | nil : Peels adj [] 0
  | take {S : List Nat} {x k : Nat} : x ∈ S → (∀ y ∈ S, neighbours adj S x ≤ neighbours adj S y) →
      Peels adj (S.erase x) k → Peels adj S (max (neighbours adj S x) k)

theorem neighbours_mono {adj : Nat → Nat → Bool} {S T : List Nat} (hT : T.Nodup) (h : ∀ y ∈ T, y ∈ S) (x : Nat) :
    neighbours adj T x ≤ neighbours adj S x := by
  simp only [neighbours, List.countP_eq_length_filter]
  exact List.Nodup.length_le_of_subset (hT.filter _) fun y hy => by
    simp only [List.mem_filter] at hy ⊢; exact ⟨h y hy.1, hy.2⟩

/-- Every part of `S` has a vertex with at most `k` neighbours in it. -/
theorem Peels.part_le {adj : Nat → Nat → Bool} {S : List Nat} {k : Nat} (h : Peels adj S k) :
    ∀ T : List Nat, T.Nodup → (∀ y ∈ T, y ∈ S) → T ≠ [] → ∃ x ∈ T, neighbours adj T x ≤ k := by
  induction h with
  | nil => intro T _ hs hne; cases T with
    | nil => exact absurd rfl hne
    | cons a _ => exact absurd (hs a List.mem_cons_self) List.not_mem_nil
  | @take S x k hx _ _ ih =>
    intro T hT hs hne
    by_cases hxT : x ∈ T
    · exact ⟨x, hxT, Nat.le_trans (neighbours_mono hT hs x) (Nat.le_max_left ..)⟩
    · obtain ⟨y, hy, hle⟩ := ih T hT (fun y hy => (List.mem_erase_of_ne (fun e : y = x => hxT (e ▸ hy))).mpr (hs y hy)) hne
      exact ⟨y, hy, Nat.le_trans hle (Nat.le_max_right ..)⟩

/-- Some part of `S` has only vertices with at least `k` neighbours in it. -/
theorem Peels.part_ge {adj : Nat → Nat → Bool} {S : List Nat} {k : Nat} (h : Peels adj S k) :
    S.Nodup → S ≠ [] → ∃ T : List Nat, T.Nodup ∧ (∀ y ∈ T, y ∈ S) ∧ T ≠ [] ∧ ∀ x ∈ T, k ≤ neighbours adj T x := by
  induction h with
  | nil => intro _ h; exact absurd rfl h
  | @take S x k hx hmin hp ih =>
    intro hS hne
    by_cases hk : k ≤ neighbours adj S x
    · exact ⟨S, hS, fun _ h => h, hne, fun y hy => by rw [Nat.max_eq_left hk]; exact hmin y hy⟩
    · have he : S.erase x ≠ [] := by
        intro he
        rw [he] at hp
        cases hp with
        | nil => omega
        | take h => exact absurd h List.not_mem_nil
      obtain ⟨T, h1, h2, h3, h4⟩ := ih (hS.erase x) he
      exact ⟨T, h1, fun y hy => List.mem_of_mem_erase (h2 y hy), h3,
        fun y hy => by rw [Nat.max_eq_right (by omega)]; exact h4 y hy⟩

/-- **The width is one number, whichever of several positions is taken first** (rules.md §7.5). -/
theorem Peels.unique {adj : Nat → Nat → Bool} {S : List Nat} {k k' : Nat} (hS : S.Nodup) (h : Peels adj S k)
    (h' : Peels adj S k') : k = k' := by
  by_cases hne : S = []
  · subst hne
    cases h with
    | nil => cases h' with
      | nil => rfl
      | take h => exact absurd h List.not_mem_nil
    | take h => exact absurd h List.not_mem_nil
  · have le : ∀ {k k'}, Peels adj S k → Peels adj S k' → k ≤ k' := by
      intro k k' h h'
      obtain ⟨T, h1, h2, h3, h4⟩ := h.part_ge hS hne
      obtain ⟨x, hx, hle⟩ := h'.part_le T h1 h2 h3
      exact Nat.le_trans (h4 x hx) hle
    exact Nat.le_antisymm (le h h') (le h' h)

/-- **Vertices all joined to each other are at most the width.** -/
theorem Peels.clique {adj : Nat → Nat → Bool} {S : List Nat} {k : Nat} (h : Peels adj S k) {K : List Nat}
    (hK : K.Nodup) (hs : ∀ x ∈ K, x ∈ S) (hc : ∀ x ∈ K, ∀ y ∈ K, x ≠ y → adj x y = true) : K.length ≤ k + 1 := by
  by_cases hne : K = []
  · subst hne; simp
  · obtain ⟨x, hx, hle⟩ := h.part_le K hK hs hne
    have h1 : (K.erase x).length ≤ neighbours adj K x := by
      simp only [neighbours, List.countP_eq_length_filter]
      refine List.Nodup.length_le_of_subset (hK.erase x) fun y hy => ?_
      have hy' := (List.Nodup.mem_erase_iff hK).mp hy
      exact List.mem_filter.mpr ⟨hy'.2, hc x hx y hy'.2 (Ne.symm hy'.1)⟩
    rw [List.length_erase_of_mem hx] at h1
    omega

/-! ## `degeneracy1` peels -/

/-- `f 0 + … + f (n - 1)`. -/
def sumTo (f : Nat → Nat) : Nat → Nat
  | 0 => 0
  | n + 1 => sumTo f n + f n

theorem sumTo_congr {f g : Nat → Nat} : ∀ {n : Nat}, (∀ i, i < n → f i = g i) → sumTo f n = sumTo g n
  | 0, _ => rfl
  | n + 1, h => by simp only [sumTo]; rw [sumTo_congr fun i hi => h i (by omega), h n (by omega)]

theorem sumTo_update {f g : Nat → Nat} {i : Nat} : ∀ {n : Nat}, i < n → (∀ j, j ≠ i → f j = g j) →
    sumTo f n + g i = sumTo g n + f i
  | 0, h, _ => absurd h (Nat.not_lt_zero _)
  | n + 1, h, he => by
    simp only [sumTo]
    by_cases hi : i = n
    · subst hi
      rw [sumTo_congr fun j hj => he j (by omega)]; omega
    · have := sumTo_update (n := n) (by omega) he
      rw [he n (Ne.symm hi)]; omega

theorem sumTo_le {f : Nat → Nat} {c : Nat} : ∀ {n : Nat}, (∀ i, i < n → f i ≤ c) → sumTo f n ≤ n * c
  | 0, _ => by simp [sumTo]
  | n + 1, h => by
    simp only [sumTo, Nat.succ_mul]
    exact Nat.add_le_add (sumTo_le fun i hi => h i (by omega)) (h n (by omega))

theorem getD_set! {α : Type} (a : Array α) (i j : Nat) (v d : α) :
    (a.set! i v).getD j d = if i = j ∧ i < a.size then v else a.getD j d := by
  simp only [Array.set!_eq_setIfInBounds, Array.getD_eq_getD_getElem?, Array.getElem?_setIfInBounds]
  by_cases h : i = j
  · subst h
    by_cases hs : i < a.size
    · simp [hs]
    · simp [hs]
  · simp [h]

theorem getD_modifyL {α : Type} (a : Array (List α)) (i j : Nat) (f : List α → List α) (h : i < a.size) :
    (a.modify i f).getD j [] = if i = j then f (a.getD j []) else a.getD j [] := by
  simp only [Array.getD_eq_getD_getElem?, Array.getElem?_modify]
  by_cases hij : i = j
  · subst hij; simp [Array.getElem?_eq_getElem h]
  · simp [hij]

/-- The places still in buckets and the neighbours still counted: what a round of `lowerOne` keeps. -/
def pending (n : Nat) (deg : Array Nat) (buckets : Array (List Nat)) : Nat :=
  sumTo (fun k => (buckets.getD k []).length) (n + 1) + sumTo (fun v => deg.getD v 0) n

theorem lowerOne_fold (n : Nat) (adj gone : Array Bool) (x : Nat) :
    ∀ (vs : List Nat) (deg : Array Nat) (buckets : Array (List Nat)), vs.Nodup → deg.size = n → buckets.size = n + 1 →
      (∀ y ∈ vs, y < n) →
      (∀ y ∈ vs, (joined n adj x y && !gone.getD y true) = true → 1 ≤ deg.getD y 0 ∧ deg.getD y 0 ≤ n) →
      let r := vs.foldl (lowerOne n adj gone x) (deg, buckets)
      r.1.size = n ∧ r.2.size = n + 1 ∧
      (∀ y, r.1.getD y 0 = if y ∈ vs ∧ (joined n adj x y && !gone.getD y true) = true then deg.getD y 0 - 1 else deg.getD y 0) ∧
      (∀ k v, v ∈ buckets.getD k [] → v ∈ r.2.getD k []) ∧
      (∀ y ∈ vs, (joined n adj x y && !gone.getD y true) = true → y ∈ r.2.getD (deg.getD y 0 - 1) []) ∧
      pending n r.1 r.2 = pending n deg buckets
  | [], deg, buckets, _, hd, hb, _, _ => ⟨hd, hb, fun y => by simp, fun _ _ h => h, by simp, rfl⟩
  | y :: vs, deg, buckets, hnd, hd, hb, hlt, hdeg => by
    have hy : y < n := hlt y List.mem_cons_self
    obtain ⟨hy1, hnd'⟩ := List.nodup_cons.mp hnd
    simp only [List.foldl_cons]
    by_cases hc : (joined n adj x y && !gone.getD y true) = true
    · have hdy := hdeg y List.mem_cons_self hc
      have hstep : lowerOne n adj gone x (deg, buckets) y =
          (deg.set! y (deg.getD y 0 - 1), buckets.modify (deg.getD y 0 - 1) (y :: ·)) := by
        simp only [lowerOne, hc, ite_true]
      rw [hstep]
      have hget : ∀ z, (deg.set! y (deg.getD y 0 - 1)).getD z 0 = if y = z then deg.getD y 0 - 1 else deg.getD z 0 := by
        intro z; rw [getD_set!, hd]; simp [hy]
      have hbk : ∀ k, (buckets.modify (deg.getD y 0 - 1) (y :: ·)).getD k [] =
          if deg.getD y 0 - 1 = k then y :: buckets.getD k [] else buckets.getD k [] := by
        intro k; exact getD_modifyL _ _ _ _ (by omega)
      obtain ⟨r1, r2, r3, r4, r5, r6⟩ := lowerOne_fold n adj gone x vs (deg.set! y (deg.getD y 0 - 1))
        (buckets.modify (deg.getD y 0 - 1) (y :: ·)) hnd' (by simp [hd]) (by simp [hb])
        (fun z hz => hlt z (List.mem_cons_of_mem _ hz))
        (fun z hz hcz => by
          have hne : y ≠ z := fun e => hy1 (e ▸ hz)
          rw [hget, ite_eq_right hne]; exact hdeg z (List.mem_cons_of_mem _ hz) hcz)
      refine ⟨r1, r2, fun z => ?_, fun k v hv => r4 k v ?_, fun z hz hcz => ?_, ?_⟩
      · rw [r3 z, hget]
        by_cases hzy : y = z
        · subst hzy; simp only [hy1, false_and, ite_false, ite_true, List.mem_cons, true_or, true_and, hc]
        · simp [Ne.symm hzy, hzy]
      · rw [hbk]; split
        · exact List.mem_cons_of_mem _ hv
        · exact hv
      · rcases List.mem_cons.mp hz with rfl | hz
        · refine r4 _ _ ?_
          rw [hbk]; simp
        · have hne : y ≠ z := fun e => hy1 (e ▸ hz)
          have := r5 z hz hcz
          rwa [hget, ite_eq_right hne] at this
      · rw [r6]
        simp only [pending]
        have h1 := sumTo_update (f := fun k => ((buckets.modify (deg.getD y 0 - 1) (y :: ·)).getD k []).length)
          (g := fun k => (buckets.getD k []).length) (i := deg.getD y 0 - 1) (n := n + 1) (by omega)
          (fun j hj => by simp only [hbk, ite_eq_right (Ne.symm hj)])
        have h2 := sumTo_update (f := fun v => (deg.set! y (deg.getD y 0 - 1)).getD v 0)
          (g := fun v => deg.getD v 0) (i := y) (n := n) hy
          (fun j hj => by simp only [hget, ite_eq_right (Ne.symm hj)])
        simp only [hbk, hget, ite_true, List.length_cons] at h1 h2
        simp only [hbk, hget]
        omega
    · have hstep : lowerOne n adj gone x (deg, buckets) y = (deg, buckets) := by
        simp only [lowerOne]; rw [ite_eq_right hc]
      rw [hstep]
      obtain ⟨r1, r2, r3, r4, r5, r6⟩ := lowerOne_fold n adj gone x vs deg buckets hnd' hd hb
        (fun z hz => hlt z (List.mem_cons_of_mem _ hz)) (fun z hz => hdeg z (List.mem_cons_of_mem _ hz))
      refine ⟨r1, r2, fun z => ?_, r4, fun z hz hcz => ?_, r6⟩
      · rw [r3 z]
        by_cases hzy : z = y
        · subst hzy; simp only [hy1, false_and, ite_false, List.mem_cons, true_or, true_and, ite_eq_right hc]
        · simp [hzy]
      · rcases List.mem_cons.mp hz with rfl | hz
        · exact absurd hcz hc
        · exact r5 z hz hcz

/-- The vertices not taken away. -/
def leftOf (n : Nat) (gone : Array Bool) : List Nat := (List.range n).filter fun v => !gone.getD v true

theorem nodup_leftOf (n : Nat) (gone : Array Bool) : (leftOf n gone).Nodup := List.nodup_range.filter _

theorem mem_leftOf {n : Nat} {gone : Array Bool} {v : Nat} : v ∈ leftOf n gone ↔ v < n ∧ gone.getD v true = false := by
  simp [leftOf, List.mem_filter]

/-- What holds at each round of `peelGo`. -/
structure PeelInv (n : Nat) (adj : Array Bool) (fuel : Nat) (deg : Array Nat) (buckets : Array (List Nat))
    (gone : Array Bool) (left b : Nat) : Prop where
  degSize : deg.size = n
  bucketsSize : buckets.size = n + 1
  goneSize : gone.size = n
  left_eq : left = (leftOf n gone).length
  deg_eq : ∀ v ∈ leftOf n gone, deg.getD v 0 = neighbours (joined n adj) (leftOf n gone) v
  bucket : ∀ v ∈ leftOf n gone, v ∈ buckets.getD (deg.getD v 0) []
  low : ∀ v ∈ leftOf n gone, b ≤ deg.getD v 0
  fuel_ok : pending n deg buckets + (n - b) + left < fuel

theorem neighbours_lt {n : Nat} {adj : Array Bool} {S : List Nat} (hs : ∀ v ∈ S, v < n) (hS : S.Nodup) {v : Nat}
    (hv : v ∈ S) : neighbours (joined n adj) S v < n := by
  have h1 : neighbours (joined n adj) S v ≤ (S.erase v).length := by
    simp only [neighbours, List.countP_eq_length_filter]
    refine List.Nodup.length_le_of_subset (hS.filter _) fun y hy => ?_
    simp only [List.mem_filter, joined, Bool.and_eq_true, bne_iff_ne] at hy
    exact (List.Nodup.mem_erase_iff hS).mpr ⟨Ne.symm hy.2.1, hy.1⟩
  have h2 : S.length ≤ (List.range n).length :=
    List.Nodup.length_le_of_subset hS fun y hy => List.mem_range.mpr (hs y hy)
  have h3 := List.length_pos_of_mem hv
  rw [List.length_erase_of_mem hv] at h1
  simp only [List.length_range] at h2
  omega

theorem leftOf_set {n : Nat} {gone : Array Bool} {x : Nat} (hg : gone.size = n) (hx : x ∈ leftOf n gone) :
    leftOf n (gone.set! x true) = (leftOf n gone).erase x := by
  rw [(nodup_leftOf n gone).erase_eq_filter]
  simp only [leftOf, List.filter_filter]
  apply List.filter_congr
  intro v hv
  have hxn := (mem_leftOf.mp hx).1
  rw [getD_set!, hg]
  by_cases h : x = v
  · subst h; simp [hxn]
  · simp [h, Ne.symm h]

theorem peelGo_spec (n : Nat) (adj : Array Bool) (hsym : ∀ x y, x < n → y < n → joined n adj x y = joined n adj y x) :
    ∀ (fuel : Nat) (deg : Array Nat) (buckets : Array (List Nat)) (gone : Array Bool) (left most b : Nat),
      PeelInv n adj fuel deg buckets gone left b →
      ∃ k, Peels (joined n adj) (leftOf n gone) k ∧ peelGo n adj (List.range n) fuel deg buckets gone left most b = max most k
  | 0, _, _, _, _, _, _, h => absurd h.fuel_ok (Nat.not_lt_zero _)
  | fuel + 1, deg, buckets, gone, left, most, b, h => by
    unfold peelGo
    by_cases hl : left = 0
    · refine ⟨0, ?_, by simp [hl]⟩
      have : leftOf n gone = [] := List.length_eq_zero_iff.mp (by rw [← h.left_eq, hl])
      rw [this]; exact .nil
    · have hl' : (left == 0) = false := by simpa using hl
      simp only [hl', Bool.false_eq_true, ite_false]
      have hne : ∃ v, v ∈ leftOf n gone := List.exists_mem_of_length_pos (by have := h.left_eq; omega)
      obtain ⟨v0, hv0⟩ := hne
      have hlt : ∀ v ∈ leftOf n gone, v < n := fun v hv => (mem_leftOf.mp hv).1
      have hdlt : ∀ v ∈ leftOf n gone, deg.getD v 0 < n := fun v hv => by
        rw [h.deg_eq v hv]; exact neighbours_lt hlt (nodup_leftOf n gone) hv
      have hbn : b < n := Nat.lt_of_le_of_lt (h.low v0 hv0) (hdlt v0 hv0)
      split
      · next hb =>
        apply peelGo_spec n adj hsym fuel
        refine { h with low := fun v hv => ?_, fuel_ok := ?_ }
        · have h1 := h.low v hv
          have h2 := h.bucket v hv
          by_cases he : b = deg.getD v 0
          · rw [← he, hb] at h2; exact absurd h2 List.not_mem_nil
          · omega
        · have := h.fuel_ok; omega
      · next x rest hb =>
        have hset : ∀ k, (buckets.set! b rest).getD k [] = if b = k then rest else buckets.getD k [] := by
          intro k; rw [getD_set!, h.bucketsSize]; simp [show b < n + 1 by omega]
        have hpend : pending n deg (buckets.set! b rest) + 1 = pending n deg buckets := by
          have h1 := sumTo_update (f := fun k => ((buckets.set! b rest).getD k []).length)
            (g := fun k => (buckets.getD k []).length) (i := b) (n := n + 1) (by omega)
            (fun j hj => by simp only [hset, ite_eq_right (Ne.symm hj)])
          simp only [hset, ite_true, hb, List.length_cons] at h1
          simp only [pending, hset]
          omega
        split
        · next hskip =>
          apply peelGo_spec n adj hsym fuel
          refine { h with bucketsSize := by simp [h.bucketsSize], bucket := fun v hv => ?_, fuel_ok := ?_ }
          · have h2 := h.bucket v hv
            rw [hset]
            split
            · next he =>
              rw [← he, hb] at h2
              rcases List.mem_cons.mp h2 with rfl | h2
              · have := (mem_leftOf.mp hv).2
                simp [this, he] at hskip
              · exact h2
            · exact h2
          · have := h.fuel_ok; omega
        · next hskip =>
          simp only [Bool.or_eq_true, not_or, Bool.not_eq_true, bne_eq_false_iff_eq] at hskip
          obtain ⟨hxg, hxd⟩ := hskip
          have hxn : x < n := by
            by_cases hx : x < n
            · exact hx
            · have : gone.getD x true = true := by
                simp [Array.getD_eq_getD_getElem?, Array.getElem?_eq_none (show gone.size ≤ x by rw [h.goneSize]; omega)]
              rw [this] at hxg; cases hxg
          have hxS : x ∈ leftOf n gone := mem_leftOf.mpr ⟨hxn, hxg⟩
          have hS' := leftOf_set h.goneSize hxS
          have hmem' : ∀ y, y ∈ leftOf n (gone.set! x true) ↔ y ≠ x ∧ y ∈ leftOf n gone := by
            intro y; rw [hS']; exact List.Nodup.mem_erase_iff (nodup_leftOf n gone)
          have hcond : ∀ y, y < n → ((joined n adj x y && !(gone.set! x true).getD y true) = true ↔
              joined n adj x y = true ∧ y ∈ leftOf n (gone.set! x true)) := by
            intro y hy; rw [mem_leftOf]; simp [hy]
          have hnb : ∀ y, y ∈ leftOf n (gone.set! x true) → neighbours (joined n adj) (leftOf n (gone.set! x true)) y =
              neighbours (joined n adj) (leftOf n gone) y - (if joined n adj y x then 1 else 0) := by
            intro y _
            have hc := (List.perm_cons_erase hxS).countP_eq (joined n adj y)
            simp only [neighbours, hS', List.countP_cons] at hc ⊢
            omega
          have hpos : ∀ y, y ∈ leftOf n gone → joined n adj x y = true → 1 ≤ deg.getD y 0 := by
            intro y hy hj
            rw [h.deg_eq y hy]
            exact List.countP_pos_iff.mpr ⟨x, hxS, by rw [hsym y x (hlt y hy) hxn]; exact hj⟩
          obtain ⟨r1, r2, r3, r4, r5, r6⟩ := lowerOne_fold n adj (gone.set! x true) x (List.range n) deg
            (buckets.set! b rest) List.nodup_range h.degSize (by simp [h.bucketsSize]) (fun y hy => List.mem_range.mp hy)
            (fun y hy hc => by
              have hc' := (hcond y (List.mem_range.mp hy)).mp hc
              have hyS := ((hmem' y).mp hc'.2).2
              exact ⟨hpos y hyS hc'.1, Nat.le_of_lt (hdlt y hyS)⟩)
          have hdeg' : ∀ y ∈ leftOf n (gone.set! x true),
              ((List.range n).foldl (lowerOne n adj (gone.set! x true) x) (deg, buckets.set! b rest)).1.getD y 0 =
                deg.getD y 0 - (if joined n adj x y then 1 else 0) := by
            intro y hy
            have hyn := (mem_leftOf.mp hy).1
            rw [r3 y]
            by_cases hj : joined n adj x y = true
            · rw [ite_eq_left ⟨List.mem_range.mpr hyn, (hcond y hyn).mpr ⟨hj, hy⟩⟩, ite_eq_left hj]
            · rw [ite_eq_right (fun hc => hj ((hcond y hyn).mp hc.2).1), ite_eq_right hj]; rfl
          obtain ⟨k, hk, he⟩ := peelGo_spec n adj hsym fuel _ _ (gone.set! x true) (left - 1) (max most b) (b - 1)
            { degSize := r1
              bucketsSize := r2
              goneSize := by simp [h.goneSize]
              left_eq := by rw [hS', List.length_erase_of_mem hxS, h.left_eq]
              deg_eq := fun y hy => by
                have hyS := ((hmem' y).mp hy).2
                rw [hdeg' y hy, hnb y hy, h.deg_eq y hyS, hsym x y hxn (hlt y hyS)]
              bucket := fun y hy => by
                have hyS := ((hmem' y).mp hy)
                rw [hdeg' y hy]
                by_cases hj : joined n adj x y = true
                · rw [ite_eq_left hj]
                  exact r5 y (List.mem_range.mpr (hlt y hyS.2)) ((hcond y (hlt y hyS.2)).mpr ⟨hj, hy⟩)
                · rw [ite_eq_right hj, Nat.sub_zero]
                  refine r4 _ _ ?_
                  have h2 := h.bucket y hyS.2
                  rw [hset]
                  split
                  · next he =>
                    rw [← he, hb] at h2
                    exact (List.mem_cons.mp h2).resolve_left hyS.1
                  · exact h2
              low := fun y hy => by
                have := h.low y ((hmem' y).mp hy).2
                rw [hdeg' y hy]; split <;> omega
              fuel_ok := by
                have := h.fuel_ok
                rw [r6]; omega }
          have hxb : neighbours (joined n adj) (leftOf n gone) x = b := by rw [← h.deg_eq x hxS, hxd]
          refine ⟨max b k, ?_, ?_⟩
          · rw [← hxb]
            refine .take hxS (fun y hy => ?_) (hS' ▸ hk)
            rw [hxb, ← h.deg_eq y hy]; exact h.low y hy
          · rw [Nat.max_assoc] at he; exact he

theorem fill_spec (n : Nat) (deg : Array Nat) (hd : ∀ v, v < n → deg.getD v 0 ≤ n) :
    ∀ (vs : List Nat) (bs : Array (List Nat)), (∀ v ∈ vs, v < n) → bs.size = n + 1 →
      let r := vs.foldl (fun (bs : Array (List Nat)) x => bs.modify (deg.getD x 0) (x :: ·)) bs
      r.size = n + 1 ∧ (∀ k v, v ∈ bs.getD k [] → v ∈ r.getD k []) ∧ (∀ v ∈ vs, v ∈ r.getD (deg.getD v 0) []) ∧
      sumTo (fun k => (r.getD k []).length) (n + 1) = sumTo (fun k => (bs.getD k []).length) (n + 1) + vs.length
  | [], bs, _, hb => ⟨hb, fun _ _ h => h, by simp, rfl⟩
  | x :: vs, bs, hlt, hb => by
    have hx := hd x (hlt x List.mem_cons_self)
    have hbk : ∀ k, (bs.modify (deg.getD x 0) (x :: ·)).getD k [] =
        if deg.getD x 0 = k then x :: bs.getD k [] else bs.getD k [] :=
      fun k => getD_modifyL _ _ _ _ (by omega)
    obtain ⟨r1, r2, r3, r4⟩ := fill_spec n deg hd vs (bs.modify (deg.getD x 0) (x :: ·))
      (fun v hv => hlt v (List.mem_cons_of_mem _ hv)) (by simp [hb])
    simp only [List.foldl_cons]
    refine ⟨r1, fun k v hv => r2 k v ?_, fun v hv => ?_, ?_⟩
    · rw [hbk]; split
      · exact List.mem_cons_of_mem _ hv
      · exact hv
    · rcases List.mem_cons.mp hv with rfl | hv
      · refine r2 _ _ ?_; rw [hbk]; simp
      · exact r3 v hv
    · rw [r4]
      have h1 := sumTo_update (f := fun k => ((bs.modify (deg.getD x 0) (x :: ·)).getD k []).length)
        (g := fun k => (bs.getD k []).length) (i := deg.getD x 0) (n := n + 1) (by omega)
        (fun j hj => by simp only [hbk, ite_eq_right (Ne.symm hj)])
      simp only [hbk, ite_true, List.length_cons] at h1
      simp only [hbk, List.length_cons]
      omega

/--
**`degeneracy1` is the number of rules.md §7.5**: what taking away a vertex
with the fewest neighbours left, again and again, gives, plus one. For a
symmetric table; the table of the pair search is one (`pairSearch_seen`).
-/
theorem degeneracy1_peels (n : Nat) (adj : Array Bool)
    (hsym : ∀ x y, x < n → y < n → joined n adj x y = joined n adj y x) :
    ∃ k, Peels (joined n adj) (List.range n) k ∧ degeneracy1 n adj = k + 1 := by
  have hleft : leftOf n (Array.replicate n false) = List.range n := by
    refine List.filter_eq_self.mpr fun v hv => ?_
    have := List.mem_range.mp hv
    simp [Array.getD_eq_getD_getElem?, this]
  have hdeg : ∀ v, v < n → ((Array.range n).map fun x => (List.range n).countP (joined n adj x)).getD v 0 =
      neighbours (joined n adj) (List.range n) v := by
    intro v hv; simp [Array.getD_eq_getD_getElem?, hv, neighbours]
  have hdlt : ∀ v, v < n → neighbours (joined n adj) (List.range n) v < n := fun v hv =>
    neighbours_lt (fun _ h => List.mem_range.mp h) List.nodup_range (List.mem_range.mpr hv)
  obtain ⟨f1, _, f3, f4⟩ := fill_spec n ((Array.range n).map fun x => (List.range n).countP (joined n adj x))
    (fun v hv => by rw [hdeg v hv]; exact Nat.le_of_lt (hdlt v hv)) (List.range n) (Array.replicate (n + 1) [])
    (fun _ h => List.mem_range.mp h) (by simp)
  obtain ⟨k, hk, he⟩ := peelGo_spec n adj hsym (3 * n + n * n + 2)
    ((Array.range n).map fun x => (List.range n).countP (joined n adj x)) _ (Array.replicate n false) n 0 0
    { degSize := by simp
      bucketsSize := f1
      goneSize := by simp
      left_eq := by rw [hleft]; simp
      deg_eq := fun v hv => by rw [hleft] at hv ⊢; exact hdeg v (List.mem_range.mp hv)
      bucket := fun v hv => by rw [hleft] at hv; exact f3 v hv
      low := fun _ _ => Nat.zero_le _
      fuel_ok := by
        have h0 : sumTo (fun k => ((Array.replicate (n + 1) ([] : List Nat)).getD k []).length) (n + 1) = 0 := by
          have := sumTo_le (f := fun k => ((Array.replicate (n + 1) ([] : List Nat)).getD k []).length) (c := 0) (n := n + 1)
            (fun i hi => by simp [Array.getD_eq_getD_getElem?, hi])
          omega
        have h1 := sumTo_le (f := fun v => ((Array.range n).map fun x => (List.range n).countP (joined n adj x)).getD v 0)
          (c := n) (n := n) (fun v hv => by rw [hdeg v hv]; exact Nat.le_of_lt (hdlt v hv))
        simp only [pending, f4, h0, List.length_range]
        omega }
  rw [hleft] at hk
  exact ⟨k, hk, by show peelGo n adj (List.range n) _ _ _ _ _ _ _ + 1 = _; rw [he, Nat.zero_max]⟩

/-- **Vertices all joined to each other are at most `degeneracy1`.** -/
theorem clique_le_degeneracy1 (n : Nat) (adj : Array Bool)
    (hsym : ∀ x y, x < n → y < n → joined n adj x y = joined n adj y x) {K : List Nat} (hK : K.Nodup)
    (hs : ∀ x ∈ K, x < n) (hc : ∀ x ∈ K, ∀ y ∈ K, x ≠ y → adj.getD (x * n + y) false = true) :
    K.length ≤ degeneracy1 n adj := by
  obtain ⟨k, hk, he⟩ := degeneracy1_peels n adj hsym
  rw [he]
  exact hk.clique hK (fun x hx => List.mem_range.mpr (hs x hx))
    fun x hx y hy hxy => by simp [joined, hxy, hc x hx y hy hxy]

theorem one_le_degeneracy1 (n : Nat) (adj : Array Bool) : 1 ≤ degeneracy1 n adj := Nat.le_add_left 1 _

end Haus.Compiled
