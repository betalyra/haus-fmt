import Haus.Compiled.Proofs
import Haus.Compiled.Proofs.Width
import Haus.RuleLang.Proofs.Captures

/-!
# The pairs the search finds are the co-live graph (rules.md §7.5, §9.6)

"Two positions are co-live when some text reaches both" (`CoLive`). The pair
search that decides ambiguity finds exactly these pairs when it finds no
ambiguity (`pairSearch_seen`, `mreach_iff_coLive`), so the width that loading
gives a pattern is the number of §7.5 for its co-live graph (`patAuto_width`).
-/

namespace Haus.Compiled
open Haus Haus.RuleLang

/-- Some reading of the text `w`, the text read so far, is at the state `s` (rules.md §7.5: `s` is live). -/
def Live (A : Auto) (w : List Char) (s : Option Nat) : Prop := ∃ ρ, Pre A.edges s ρ ∧ Ev.text ρ = w

/-- "Two positions are *co-live* when some text reaches both" (rules.md §7.5). -/
def CoLive (A : Auto) (x y : Nat) : Prop := ∃ w, Live A w (some x) ∧ Live A w (some y)

theorem Live.nil {A : Auto} {s : Option Nat} (h : Live A [] s) : s = none := by
  obtain ⟨ρ, hρ, ht⟩ := h
  exact hρ.text_none ht

theorem Live.start (A : Auto) : Live A [] none := ⟨[], .start, rfl⟩

theorem Live.step {A : Auto} {w : List Char} {s : Option Nat} {q : Nat} {t : List Nat} {c : Char} (h : Live A w s)
    (hq : (q, t) ∈ A.out s) (hc : (A.sets.getD q []).mem c = true) : Live A (w ++ [c]) (some q) := by
  obtain ⟨ρ, hρ, ht⟩ := h
  exact ⟨_, .step hρ hq hc, by simp [ht]⟩

theorem Live.inv {A : Auto} {w : List Char} {c : Char} {s : Option Nat} (h : Live A (w ++ [c]) s) :
    ∃ q, s = some q ∧ (A.sets.getD q []).mem c = true ∧ ∃ p t, Live A w p ∧ (q, t) ∈ A.out p := by
  obtain ⟨ρ, hρ, ht⟩ := h
  cases hρ with
  | start => simp at ht
  | @step p q t c' ρ₀ hρ₀ hqt hok =>
    simp only [Ev.text_append, Ev.text_tagEvs, List.append_nil, Ev.text_chr, Ev.text_nil] at ht
    obtain ⟨ht₀, hc⟩ := List.append_inj' ht rfl
    simp only [List.cons.injEq, and_true] at hc
    subst hc
    exact ⟨q, rfl, hok, p, t, ⟨ρ₀, hρ₀, ht₀⟩, hqt⟩

/-- Two states that one text reaches are a pair of the search. -/
theorem mreach_of_live {A : Auto} (hm : ∀ x y, A.meetsAt x y = true ↔ ∃ c, A.edges.ok x c ∧ A.edges.ok y c) :
    ∀ (n : Nat) (w : List Char), w.length = n → ∀ {p q : Option Nat}, Live A w p → Live A w q → A.MReach p q
  | 0, w, hn, p, q, hp, hq => by
    obtain rfl := List.length_eq_zero_iff.mp hn
    rw [hp.nil, hq.nil]; exact .init
  | n + 1, w, hn, p, q, hp, hq => by
    have hne : w ≠ [] := fun h => by simp [h] at hn
    obtain ⟨w', c, rfl⟩ : ∃ w' c, w = w' ++ [c] := ⟨_, _, (List.dropLast_concat_getLast hne).symm⟩
    obtain ⟨x, rfl, hx, p', t, hp', hxt⟩ := hp.inv
    obtain ⟨y, rfl, hy, q', t', hq', hyt⟩ := hq.inv
    exact .next (mreach_of_live hm n w' (by simpa using hn) hp' hq') (Auto.mem_targets.mpr ⟨t, hxt⟩)
      (Auto.mem_targets.mpr ⟨t', hyt⟩) ((hm x y).mpr ⟨c, hx, hy⟩)

/-- The two states of a pair of the search are reached by one text. -/
theorem live_of_mreach {A : Auto} (hm : ∀ x y, A.meetsAt x y = true ↔ ∃ c, A.edges.ok x c ∧ A.edges.ok y c)
    {p q : Option Nat} (h : A.MReach p q) : ∃ w, Live A w p ∧ Live A w q := by
  induction h with
  | init => exact ⟨[], .start A, .start A⟩
  | next _ hx hy hxy ih =>
    obtain ⟨w, hp, hq⟩ := ih
    obtain ⟨c, h1, h2⟩ := (hm _ _).mp hxy
    obtain ⟨t, ht⟩ := Auto.mem_targets.mp hx
    obtain ⟨t', ht'⟩ := Auto.mem_targets.mp hy
    exact ⟨w ++ [c], hp.step ht h1, hq.step ht' h2⟩

theorem mreach_iff_coLive {A : Auto} (hm : ∀ x y, A.meetsAt x y = true ↔ ∃ c, A.edges.ok x c ∧ A.edges.ok y c)
    (x y : Nat) : A.MReach (some x) (some y) ↔ CoLive A x y :=
  ⟨live_of_mreach hm, fun ⟨w, h1, h2⟩ => mreach_of_live hm _ w rfl h1 h2⟩

/-! ## The table the search leaves -/

/-- Every pair found is one the rows reach. -/
def SeenReach (A : Auto) (st : Auto.MState) : Prop :=
  ∀ x y, st.seen.contains (x, y) = true → A.MReach (some x) (some y)

theorem pairsGo_end {A : Auto} {C : Auto.MCtx} (hC : Auto.CtxOk A C) (hv : A.OutInRange) :
    ∀ (fuel : Nat) (st : Auto.MState) (fs : Auto.MStateF), Auto.MRel A C st fs → A.MInv fuel st → SeenReach A st →
      (pairsGo A C fuel fs).1 = false →
      ∃ st' : Auto.MState, st'.work = [] ∧ (∃ fuel', A.MInv fuel' st') ∧ SeenReach A st' ∧ Auto.MRel A C st' (pairsGo A C fuel fs).2
  | 0, _, _, _, h, _, _ => absurd h.fuel_ok (Nat.not_lt_zero _)
  | fuel + 1, ⟨seen, taken, [], rows⟩, ⟨seenN, seenF, taken', full, work', rows'⟩, hr, h, hs, _ => by
    have hw : work' = [] := hr.work
    subst hw
    exact ⟨_, rfl, ⟨_, h⟩, hs, hr⟩
  | fuel + 1, ⟨seen, taken, (p, q) :: work, rows⟩, ⟨seenN, seenF, taken', full, work', rows'⟩, hr, h, hs, hf => by
    have hw : work' = (p, q) :: work := hr.work
    have hrw : rows' = rows := hr.rows
    subst hw hrw
    simp only [pairsGo, Auto.stopsAtF_eq hC] at hf ⊢
    by_cases hst : A.stopsAt p q = true
    · simp [hst] at hf
    · have hst' : A.stopsAt p q = false := by simpa using hst
      simp only [hst', Bool.false_eq_true, ite_false] at hf ⊢
      have hi := Auto.minv_pop (c := rows' + (if p != q then 2 else 1)) hv h hst'
      have hvq := hr.valid _ List.mem_cons_self
      refine pairsGo_end hC hv fuel _ _ ?_ hi ?_ hf
      · rw [hC.tgt]
        exact Auto.takeRows_sim hC hvq.2 _ _ _ (fun x hx => hC.lt p x hx) ⟨rfl, rfl, hr.seenNSize, hr.seenFSize,
          hr.takenSize, hr.fullSize, hr.seenN, hr.seenF, hr.taken, hr.full,
          fun z hz => hr.valid z (List.mem_cons_of_mem _ hz)⟩
      · intro x y hxy
        have he := (Auto.takeRows_ext hv (h.valid _ List.mem_cons_self) (A.targets p)
          ⟨seen, taken, work, rows' + (if p != q then 2 else 1)⟩ (fun x h => h) h.symm h.rows).1
        rcases he.seen_new x y hxy with h' | h' | h'
        · exact hs x y h'
        · exact hi.reach _ h'
        · exact (hi.reach _ h').symm

/-- **The search finds every pair**: with no ambiguity found, its table holds the pairs of positions that the rows reach. -/
theorem pairSearch_seen (A : Auto) (hv : A.OutInRange) (h : (pairSearch A).1 = false) (x y : Nat)
    (hx : x < A.targetBound) (hy : y < A.targetBound) :
    (pairSearch A).2.1.seenF.getD (x * A.targetBound + y) false = true ↔ A.MReach (some x) (some y) := by
  have hr0 : Auto.MRel A (Auto.mctx A) ⟨{}, {}, [(none, none)], 0⟩
      ⟨Array.replicate (Auto.mctx A).n 0, Array.replicate ((Auto.mctx A).n * (Auto.mctx A).n) false,
       Array.replicate (((Auto.mctx A).n + 1) * (Auto.mctx A).n) false, Array.replicate (Auto.mctx A).n false, [(none, none)], 0⟩ := by
    refine ⟨rfl, rfl, by simp, by simp, by simp, by simp, fun x hx y => ?_, fun x y hx hy => ?_,
      fun s x hs hx => ?_, fun x hx hf => ?_, fun z hz => ?_⟩
    · simp [Array.getD_eq_getD_getElem?, hx]
    · simp [Array.getD_eq_getD_getElem?, Auto.idx_lt hx hy]
    · simp [Array.getD_eq_getD_getElem?, Auto.idx_lt hs hx]
    · simp [Array.getD_eq_getD_getElem?, hx] at hf
    · simp only [List.mem_singleton] at hz; subst hz; simp [Auto.stateNum]
  obtain ⟨st, hw, ⟨fuel, hi⟩, hs, hr⟩ := pairsGo_end (Auto.mctx_ok A) hv _ _ _ hr0 (Auto.minv_init A)
    (fun x y h => by simp at h) h
  have hseen : (pairSearch A).2.1.seenF.getD (x * A.targetBound + y) false = st.seen.contains (x, y) :=
    hr.seenF x y hx hy
  rw [hseen]
  refine ⟨hs x y, fun hm => ?_⟩
  obtain ⟨seen, taken, work, rows⟩ := st
  simp only at hw
  subst hw
  have done : ∀ p q, A.Covered ⟨seen, taken, [], rows⟩ p q → A.Done ⟨seen, taken, [], rows⟩ p q ∨ A.Done ⟨seen, taken, [], rows⟩ q p := by
    intro p q hc
    rcases hc with hc | hc | hc | hc
    · exact absurd hc List.not_mem_nil
    · exact absurd hc List.not_mem_nil
    · exact .inl hc
    · exact .inr hc
  have found : ∀ p q x y, (A.Covered ⟨seen, taken, [], rows⟩ p q) → x ∈ A.targets p → y ∈ A.targets q →
      A.meetsAt x y = true → seen.contains (x, y) = true := by
    intro p q x y hc hx hy hmt
    rcases done p q hc with hd | hd
    · exact hi.rows q x (hd.2 x hx) y hy hmt
    · have := hi.rows p y (hd.2 y hy) x hx (by rw [Auto.meetsAt_comm]; exact hmt)
      rw [← this]; exact hi.symm x y
  have cov : ∀ p q, A.MReach p q → A.Covered ⟨seen, taken, [], rows⟩ p q := by
    intro p q hm
    induction hm with
    | init => exact hi.start
    | next _ hx hy hmt ih => exact hi.cover _ _ (found _ _ _ _ ih hx hy hmt)
  cases hm with
  | next hpq hx hy hmt => exact found _ _ _ _ (cov _ _ hpq) hx hy hmt

/-! ## The width -/

theorem path_enters {E : Edges} {i : Nat} {c : Char} : ∀ {s : Option Nat} {u : List Ev}, Path E s u → Ev.chr i c ∈ u →
    ∃ p t, E.out p i t := by
  intro s u h
  induction h with
  | fin => intro hm; exfalso; simp [tagEvs] at hm
  | @step s q t c' u ho _ _ ih =>
    intro hm
    rcases List.mem_append.mp hm with hm | hm
    · exfalso; simp [tagEvs] at hm
    · rcases List.mem_cons.mp hm with hm | hm
      · cases hm; exact ⟨s, t, ho⟩
      · exact ih hm

/-- Every position of a pattern is the target of an edge: the table of the search has a row for each. -/
theorem auto_targetBound (e : Core) (hst : e.StarsUntagged) (hne : e.SetsNonempty) : e.auto.targetBound = e.auto.size := by
  apply Nat.le_antisymm
  · unfold Auto.targetBound
    have key : ∀ (l : List Nat) (m : Nat), m ≤ e.auto.size → (∀ x ∈ l, x < e.auto.size) →
        l.foldl (fun m x => max m (x + 1)) m ≤ e.auto.size := by
      intro l
      induction l with
      | nil => intro m hm _; exact hm
      | cons x l ih =>
        intro m hm hl
        exact ih _ (Nat.max_le.mpr ⟨hm, hl x List.mem_cons_self⟩) fun y hy => hl y (List.mem_cons_of_mem _ hy)
    refine key _ 0 (Nat.zero_le _) fun x hx => ?_
    rcases List.mem_append.mp hx with hx | hx
    · obtain ⟨⟨q, t⟩, h, rfl⟩ := List.mem_map.mp hx
      exact auto_outInRange e none q t h
    · obtain ⟨⟨q, t⟩, h, rfl⟩ := List.mem_map.mp hx
      obtain ⟨l, hl, hq⟩ := List.mem_flatten.mp h
      obtain ⟨p, hp, rfl⟩ := Array.getElem_of_mem (Array.mem_toList_iff.mp hl)
      refine auto_outInRange e (some p) q t ?_
      simpa [Auto.out, Array.getD_eq_getD_getElem?, Array.getElem?_eq_getElem hp] using hq
  · by_cases h0 : e.auto.size = 0
    · omega
    · have hx : e.auto.size - 1 < e.auto.size := by omega
      have hpos : e.auto.size - 1 ∈ e.numbered.positions := by
        rw [Core.numbered, number_positions, List.mem_range']
        rw [auto_size] at hx ⊢
        exact ⟨_, hx, by omega⟩
      have hne' : e.numbered.SetsNonempty := fun s hs => hne s (by rwa [Core.numbered, number_sets] at hs)
      obtain ⟨u, c, hu, hc⟩ := reads_through e.numbered hne' _ hpos
      obtain ⟨p, t, ho⟩ := path_enters ((reads_iff_auto e hst u).mp hu) hc
      have := Auto.targets_lt e.auto p _ (Auto.mem_targets.mpr ⟨t, ho⟩)
      omega

/-- What a pattern that loads is, with what matching needs: its sets sorted, its tags once each. -/
structure Loads (B : Built) (A : Auto) (w : Nat) : Prop where
  auto : A = B.core.auto
  stars : B.core.StarsUntagged
  setsOk : B.core.SetsOk
  setsNonempty : B.core.SetsNonempty
  apart : ∀ s ∈ B.core.sets, s.Pairwise fun r r' => r.2 < r'.1
  tagsNodup : B.core.tagList.Nodup
  tagsLt : ∀ k ∈ B.core.tagList, k < B.tags
  emp : ∃ x, B.core.emp = some x
  unambiguous : Unambiguous B.core.numbered
  noStop : ∀ p q, A.MReach p q → A.stopsAt p q = false
  width : w = degeneracy1 A.size (pairSearch A).2.1.seenF

theorem tagList_eq : ∀ (e : Core) (acc : List Nat), tagList e acc = e.tagList ++ acc
  | .eps, _ | .sym _ _, _ => rfl
  | .seq a b, acc | .alt a b, acc => by simp [tagList, Core.tagList, tagList_eq a, tagList_eq b]
  | .opt a, acc | .star a, acc => by simp only [tagList, Core.tagList]; exact tagList_eq a acc
  | .tag k a, acc => by simp [tagList, Core.tagList, tagList_eq a]

theorem tagsOkB_spec {e : Core} {n : Nat} (h : tagsOkB e n = true) : e.tagList.Nodup ∧ ∀ k ∈ e.tagList, k < n := by
  have key : ∀ (l : List Nat) (a : Array Bool) (b : Bool), a.size = n →
      (l.foldl (fun (a : Array Bool × Bool) t => (a.1.set! t true, a.2 && t < n && !(a.1.getD t true))) (a, b)).2 = true →
      b = true ∧ l.Nodup ∧ ∀ k ∈ l, k < n ∧ a.getD k true = false := by
    intro l
    induction l with
    | nil => intro a b _ h; exact ⟨h, List.nodup_nil, by simp⟩
    | cons t l ih =>
      intro a b ha h
      obtain ⟨h1, h2, h3⟩ := ih _ _ (by simp [ha]) h
      simp only [Bool.and_eq_true, decide_eq_true_eq, Bool.not_eq_true'] at h1
      obtain ⟨⟨hb, ht⟩, hat⟩ := h1
      have hne : ∀ k ∈ l, k ≠ t := by
        intro k hk e
        subst e
        have := (h3 k hk).2
        rw [getD_set!] at this
        simp [ha, ht] at this
      refine ⟨hb, List.nodup_cons.mpr ⟨fun hm => hne t hm rfl, h2⟩, fun k hk => ?_⟩
      rcases List.mem_cons.mp hk with rfl | hk
      · exact ⟨ht, hat⟩
      · refine ⟨(h3 k hk).1, ?_⟩
        have := (h3 k hk).2
        rwa [getD_set!, ite_eq_right (fun h => hne k hk h.1.symm)] at this
  unfold tagsOkB at h
  rw [tagList_eq, List.append_nil] at h
  obtain ⟨-, h2, h3⟩ := key _ _ _ (by simp) h
  exact ⟨h2, fun k hk => (h3 k hk).1⟩

theorem patAuto_loads {B : Built} {A : Auto} {w : Nat} (h : patAuto B = .ok (A, w)) : Loads B A w := by
  obtain ⟨rfl, h1, h2, h3, h4⟩ := patAuto_ok h
  unfold patAuto at h
  split at h
  · cases h
  · next he =>
    dsimp only at h
    split at h
    · cases h
    · next hw =>
      split at h
      · cases h
      · next hm =>
        simp only [Except.ok.injEq, Prod.mk.injEq, true_and] at h
        simp only [Bool.not_eq_true', Bool.not_eq_false, Bool.and_eq_true, List.all_eq_true] at hw
        have hm' : (pairSearch B.core.auto).1 = false := by simpa using hm
        have hv := auto_outInRange B.core
        have hn : (pairSearch B.core.auto).2.2 = B.core.auto.targetBound := rfl
        obtain ⟨t1, t2⟩ := tagsOkB_spec hw.2
        exact { auto := rfl, stars := h1, setsOk := h2, setsNonempty := h3, unambiguous := h4
                apart := fun s hs => (Auto.sortedB_spec s (hw.1.2.2 s hs)).2
                tagsNodup := t1, tagsLt := t2
                emp := by
                  cases hx : B.core.emp with
                  | none => simp [hx] at he
                  | some x => exact ⟨x, rfl⟩
                noStop := fun p q hpq => by
                  cases hs : B.core.auto.stopsAt p q with
                  | false => rfl
                  | true =>
                    have := (Auto.masked_iff_mreach B.core.auto hv).mpr ⟨p, q, hpq, hs⟩
                    rw [← pairSearch_fst, hm'] at this; cases this
                width := by rw [← h, hn, auto_targetBound B.core h1 h3] }

theorem Loads.meets {B : Built} {A : Auto} {w : Nat} (h : Loads B A w) (x y : Nat) :
    A.meetsAt x y = true ↔ ∃ c, A.edges.ok x c ∧ A.edges.ok y c := by
  rw [h.auto]; exact auto_meetsAt B.core h.setsOk x y

/-- The table the width is computed from is the co-live graph. -/
theorem Loads.seen {B : Built} {A : Auto} {w : Nat} (h : Loads B A w) (x y : Nat) (hx : x < A.size) (hy : y < A.size) :
    (pairSearch A).2.1.seenF.getD (x * A.size + y) false = true ↔ CoLive A x y := by
  have hb : A.targetBound = A.size := by rw [h.auto]; exact auto_targetBound B.core h.stars h.setsNonempty
  have hv : A.OutInRange := by rw [h.auto]; exact auto_outInRange B.core
  have hf : (pairSearch A).1 = false := by
    rw [pairSearch_fst]
    cases hm : A.masked with
    | false => rfl
    | true =>
      obtain ⟨p, q, h1, h2⟩ := (Auto.masked_iff_mreach A hv).mp hm
      rw [h.noStop p q h1] at h2; cases h2
  rw [← mreach_iff_coLive h.meets, ← hb]
  exact pairSearch_seen A hv hf x y (by omega) (by omega)

theorem Loads.symm {B : Built} {A : Auto} {w : Nat} (h : Loads B A w) (x y : Nat) (hx : x < A.size) (hy : y < A.size) :
    joined A.size (pairSearch A).2.1.seenF x y = joined A.size (pairSearch A).2.1.seenF y x := by
  apply Bool.eq_iff_iff.mpr
  simp only [joined, Bool.and_eq_true, bne_iff_ne, h.seen x y hx hy, h.seen y x hy hx]
  constructor <;> rintro ⟨h1, w, h2, h3⟩ <;> exact ⟨Ne.symm h1, w, h3, h2⟩

/--
**The width of a pattern that loads is the number of rules.md §7.5.** Join
two positions when some text reaches both; take away, again and again, a
position with the fewest neighbours left; `k` is the largest number any had
when it was taken away. The width that `patAuto`, the function loading runs,
gives is `k + 1`. `Peels.unique` says that `k` doesn't depend on the order.
-/
theorem patAuto_width {B : Built} {A : Auto} {w : Nat} (h : patAuto B = .ok (A, w)) :
    ∃ adj : Nat → Nat → Bool, (∀ x y, x < A.size → y < A.size → (adj x y = true ↔ x ≠ y ∧ CoLive A x y)) ∧
      ∃ k, Peels adj (List.range A.size) k ∧ w = k + 1 := by
  have L := patAuto_loads h
  obtain ⟨k, hk, he⟩ := degeneracy1_peels A.size (pairSearch A).2.1.seenF L.symm
  exact ⟨_, fun x y hx hy => by simp only [joined, Bool.and_eq_true, bne_iff_ne, L.seen x y hx hy, ne_eq],
    k, hk, by rw [L.width, he]⟩

/--
**The positions live after any text are at most the width** (rules.md
§7.5): they are all co-live with each other. For every pattern that loads,
every text and any of its live positions, each named once.
-/
theorem live_le_width {B : Built} {A : Auto} {w : Nat} (h : patAuto B = .ok (A, w)) (t : List Char) (K : List Nat)
    (hK : K.Nodup) (hl : ∀ x ∈ K, Live A t (some x)) : K.length ≤ w := by
  have L := patAuto_loads h
  have hlt : ∀ x ∈ K, x < A.size := by
    intro x hx
    obtain ⟨ρ, hρ, -⟩ := hl x hx
    cases hρ with
    | step _ hq _ => have hv : A.OutInRange := by { rw [L.auto]; exact auto_outInRange B.core }; exact hv _ _ _ hq
  rw [L.width]
  exact clique_le_degeneracy1 A.size _ L.symm hK hlt
    fun x hx y hy _ => (L.seen x y (hlt x hx) (hlt y hy)).mpr ⟨t, hl x hx, hl y hy⟩

end Haus.Compiled
