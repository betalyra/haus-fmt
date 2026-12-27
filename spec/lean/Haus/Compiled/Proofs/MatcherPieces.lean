import Haus.Compiled.Pieces
import Haus.Compiled.Proofs.Matching
import Haus.Compiled.Proofs.Makes
import Haus.Compiled.Proofs.Once

/-!
# How large a matcher is (rules.md §9.6)

`make_pieces`: the matcher of a pattern that loads, with `P` positions, `R`
runs and `T` tags (its captures and its uses of named patterns with
conditions), has at most `(1 + 2T) · (P + 1) · (R + 2)` pieces: a state has
one edge to a position, since the pattern is unambiguous and some text
reaches every state, and an edge crosses each tag once. `use_matcher`: so the
matcher of a use is paid by the `P · (P + R)` that the use is charged.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-! ## Every state is reached -/

theorem reads_some : ∀ (e : Core), e.SetsNonempty → ∃ u, RuleLang.Reads e u
  | .eps, _ => ⟨_, .eps⟩
  | .sym i s, h => by obtain ⟨c, hc⟩ := h s (by simp [Core.sets]); exact ⟨_, .sym hc⟩
  | .seq a b, h => by
    obtain ⟨u, hu⟩ := reads_some a fun s hs => h s (by simp [Core.sets, hs])
    obtain ⟨v, hv⟩ := reads_some b fun s hs => h s (by simp [Core.sets, hs])
    exact ⟨_, .seq hu hv⟩
  | .alt a b, h => by
    obtain ⟨u, hu⟩ := reads_some a fun s hs => h s (by simp [Core.sets, hs])
    exact ⟨_, .altL hu⟩
  | .opt a, _ => ⟨_, .none⟩
  | .star a, _ => ⟨_, .stop⟩
  | .tag k a, h => by obtain ⟨u, hu⟩ := reads_some a h; exact ⟨_, .tag hu⟩

theorem reads_through {p : Nat} : ∀ (e : Core), e.SetsNonempty → p ∈ e.positions → ∃ u c, RuleLang.Reads e u ∧ Ev.chr p c ∈ u
  | .eps, _, h => by simp [Core.positions] at h
  | .sym i s, h, hp => by
    simp only [Core.positions, List.mem_singleton] at hp; subst hp
    obtain ⟨c, hc⟩ := h s (by simp [Core.sets]); exact ⟨_, c, .sym hc, by simp⟩
  | .seq a b, h, hp => by
    have ha : a.SetsNonempty := fun s hs => h s (by simp [Core.sets, hs])
    have hb : b.SetsNonempty := fun s hs => h s (by simp [Core.sets, hs])
    rcases List.mem_append.mp hp with hp | hp
    · obtain ⟨u, c, h1, h2⟩ := reads_through a ha hp; obtain ⟨v, hv⟩ := reads_some b hb; exact ⟨_, c, .seq h1 hv, by simp [h2]⟩
    · obtain ⟨u, c, h1, h2⟩ := reads_through b hb hp; obtain ⟨v, hv⟩ := reads_some a ha; exact ⟨_, c, .seq hv h1, by simp [h2]⟩
  | .alt a b, h, hp => by
    rcases List.mem_append.mp hp with hp | hp
    · obtain ⟨u, c, h1, h2⟩ := reads_through a (fun s hs => h s (by simp [Core.sets, hs])) hp; exact ⟨_, c, .altL h1, h2⟩
    · obtain ⟨u, c, h1, h2⟩ := reads_through b (fun s hs => h s (by simp [Core.sets, hs])) hp; exact ⟨_, c, .altR h1, h2⟩
  | .opt a, h, hp => by obtain ⟨u, c, h1, h2⟩ := reads_through a h hp; exact ⟨_, c, .some h1, h2⟩
  | .star a, h, hp => by obtain ⟨u, c, h1, h2⟩ := reads_through a h hp; exact ⟨_, c, .more h1 .stop, by simp [h2]⟩
  | .tag k a, h, hp => by obtain ⟨u, c, h1, h2⟩ := reads_through a h hp; exact ⟨_, c, .tag h1, by simp [h2]⟩

theorem path_reaches {E : Edges} {p : Nat} {c : Char} {s : Option Nat} {u : List Ev} (h : Path E s u) : Ev.chr p c ∈ u → (∃ ρ, Pre E s ρ) → ∃ ρ, Pre E (some p) ρ := by
  induction h with
  | fin => intro hm; exfalso; simp [tagEvs] at hm
  | @step s q t c' u ho hk _ ih =>
    rintro hm ⟨ρ, hρ⟩
    have hq := Pre.step hρ ho hk
    rcases List.mem_append.mp hm with hm | hm
    · exfalso; simp [tagEvs] at hm
    · rcases List.mem_cons.mp hm with hm | hm
      · cases hm; exact ⟨_, hq⟩
      · exact ih hm ⟨_, hq⟩

theorem Loads.reached {B : Built} {A : Auto} {w : Nat} (L : Loads B A w) {i : Nat} (hi : i ≤ A.size) : ∃ t, Live A t (Auto.unNum i) := by
  cases i with
  | zero => exact ⟨[], .start A⟩
  | succ p =>
    have hp : p ∈ B.core.numbered.positions := by
      rw [Core.numbered, number_positions, List.mem_range']
      refine ⟨p, ?_, by omega⟩
      have : A.size = (B.core.number 0).2 := by rw [L.auto]; rfl
      rw [number_snd] at this; omega
    have hne : B.core.numbered.SetsNonempty := by intro s hs; exact L.setsNonempty s (by rw [Core.numbered, number_sets] at hs; exact hs)
    obtain ⟨u, c, h1, h2⟩ := reads_through _ hne hp
    have h3 := (reads_iff_auto B.core L.stars u).mp h1
    rw [← L.auto] at h3
    obtain ⟨ρ, h4⟩ := path_reaches h3 h2 ⟨_, .start⟩
    exact ⟨_, ρ, h4, rfl⟩

/-! ## The tags of an edge -/

/-- Each tag of `e` is crossed at most once by an edge or an end. -/
structure TagsFew (e : Core) (n : Nat) : Prop where
  empty : ∀ t ∈ (glushkov e).empty, t.length ≤ n
  first : ∀ q t, (q, t) ∈ (glushkov e).first → t.length ≤ n
  last : ∀ p t, (p, t) ∈ (glushkov e).last → t.length ≤ n
  follow : ∀ p q t, (p, q, t) ∈ (glushkov e).follow → t.length ≤ n

theorem untagged_none : ∀ (e : Core), e.Untagged → e.tagList = []
  | .eps, _ | .sym _ _, _ => rfl
  | .seq a b, h | .alt a b, h => by simp [Core.tagList, untagged_none a h.1, untagged_none b h.2]
  | .opt a, h | .star a, h => untagged_none a h
  | .tag _ _, h => h.elim

theorem starsUntagged_of : ∀ (e : Core), e.Untagged → e.StarsUntagged
  | .eps, _ | .sym _ _, _ => trivial
  | .seq a b, h | .alt a b, h => ⟨starsUntagged_of a h.1, starsUntagged_of b h.2⟩
  | .opt a, h => starsUntagged_of a h
  | .star _, h => h
  | .tag _ _, h => h.elim

theorem tagsFew : ∀ (e : Core), e.StarsUntagged → TagsFew e (2 * e.tagList.length)
  | .eps, _ => ⟨by simp [glushkov], by simp [glushkov], by simp [glushkov], by simp [glushkov]⟩
  | .sym _ _, _ => ⟨by simp [glushkov], by simp [glushkov], by simp [glushkov], by simp [glushkov]⟩
  | .seq a b, h => by
    have ha := tagsFew a h.1
    have hb := tagsFew b h.2
    have e : 2 * (Core.seq a b).tagList.length = 2 * a.tagList.length + 2 * b.tagList.length := by simp [Core.tagList]; omega
    rw [e]
    refine ⟨fun t h => ?_, fun q t h => ?_, fun p t h => ?_, fun p q t h => ?_⟩
    · obtain ⟨t1, t2, h1, h2, rfl⟩ := (Haus.RuleLang.seq_empty (A := glushkov a) (B := glushkov b)).mp h
      have := ha.empty _ h1; have := hb.empty _ h2; simp; omega
    · rcases (seq_first (A := glushkov a) (B := glushkov b)).mp h with h | ⟨t1, t2, h1, h2, rfl⟩
      · have := ha.first _ _ h; omega
      · have := ha.empty _ h1; have := hb.first _ _ h2; simp; omega
    · rcases (seq_last (A := glushkov a) (B := glushkov b)).mp h with h | ⟨t1, t2, h1, h2, rfl⟩
      · have := hb.last _ _ h; omega
      · have := ha.last _ _ h1; have := hb.empty _ h2; simp; omega
    · rcases (seq_follow (A := glushkov a) (B := glushkov b)).mp h with h | h | ⟨t1, t2, h1, h2, rfl⟩
      · have := ha.follow _ _ _ h; omega
      · have := hb.follow _ _ _ h; omega
      · have := ha.last _ _ h1; have := hb.first _ _ h2; simp; omega
  | .alt a b, h => by
    have ha := tagsFew a h.1
    have hb := tagsFew b h.2
    have e : 2 * (Core.alt a b).tagList.length = 2 * a.tagList.length + 2 * b.tagList.length := by simp [Core.tagList]; omega
    rw [e]
    refine ⟨fun t h => ?_, fun q t h => ?_, fun p t h => ?_, fun p q t h => ?_⟩
    · simp only [glushkov, dedup, List.mem_eraseDups, List.mem_append] at h
      rcases h with h | h
      · have := ha.empty _ h; omega
      · have := hb.empty _ h; omega
    · rcases List.mem_append.mp h with h | h
      · have := ha.first _ _ h; omega
      · have := hb.first _ _ h; omega
    · rcases List.mem_append.mp h with h | h
      · have := ha.last _ _ h; omega
      · have := hb.last _ _ h; omega
    · rcases List.mem_append.mp h with h | h
      · have := ha.follow _ _ _ h; omega
      · have := hb.follow _ _ _ h; omega
  | .opt a, h => by
    have ha := tagsFew a h
    refine ⟨fun t h => ?_, ha.first, ha.last, ha.follow⟩
    simp only [glushkov, dedup, List.mem_eraseDups, List.mem_cons] at h
    rcases h with rfl | h
    · exact Nat.zero_le _
    · exact ha.empty _ h
  | .star a, h => by
    have ha := tagsFew a (starsUntagged_of a h)
    have e : (Core.star a).tagList = [] := untagged_none a h
    have e' : a.tagList = [] := e
    rw [e'] at ha
    rw [e]
    refine ⟨by simp [glushkov], ha.first, ha.last, fun p q t h => ?_⟩
    rcases List.mem_append.mp h with h | h
    · exact ha.follow _ _ _ h
    · obtain ⟨t1, t2, h1, h2, rfl⟩ := mem_cross.mp h
      have k1 := ha.last _ _ h1; have k2 := ha.first _ _ h2
      rw [List.length_append]; simp only [List.length_nil] at k1 k2 ⊢; omega
  | .tag k a, h => by
    have ha := tagsFew a h
    have e : 2 * (Core.tag k a).tagList.length = 2 * a.tagList.length + 2 := by simp [Core.tagList]; omega
    rw [e]
    refine ⟨fun t h => ?_, fun q t h => ?_, fun p t h => ?_, fun p q t h => ?_⟩
    · obtain ⟨t1, h1, rfl⟩ := (tag_empty (A := glushkov a)).mp h; have := ha.empty _ h1; simp; omega
    · obtain ⟨t1, h1, rfl⟩ := (tag_first (A := glushkov a)).mp h; have := ha.first _ _ h1; simp; omega
    · obtain ⟨t1, h1, rfl⟩ := (tag_last (A := glushkov a)).mp h; have := ha.last _ _ h1; simp; omega
    · have := ha.follow _ _ _ h; omega

/-! ## The trees of runs -/

theorem build_pieces (rs : Array (Nat × Nat × Nat × List Nat)) {n : Nat} (h : ∀ i : Nat, (rs[i]!).2.2.2.length ≤ n) :
    ∀ (f lo hi : Nat), (Runs.build rs f lo hi).pieces ≤ (hi - lo) * (1 + n)
  | 0, _, _ => by simp [Runs.build, Runs.pieces]
  | f + 1, lo, hi => by
    unfold Runs.build
    split
    · simp [Runs.pieces]
    · have h1 := build_pieces rs h f lo ((lo + hi) / 2)
      have h2 := build_pieces rs h f ((lo + hi) / 2 + 1) hi
      have h3 := h ((lo + hi) / 2)
      rcases hr : rs[(lo + hi) / 2]! with ⟨a, b, q, g⟩
      rw [hr] at h3
      have e : hi - lo = 1 + (((lo + hi) / 2) - lo) + (hi - ((lo + hi) / 2 + 1)) := by omega
      dsimp only at h3
      simp only [hr, Runs.pieces]
      rw [e, Nat.add_mul, Nat.add_mul]
      omega

/-- The values of `f` at different places below `n` add up to at most those at all of them. -/
theorem sum_nodup_le (f : Nat → Nat) : ∀ (l m : List Nat), l.Nodup → (∀ i ∈ l, i ∈ m) → (l.map f).sum ≤ (m.map f).sum
  | [], _, _, _ => Nat.zero_le _
  | x :: l, m, h1, h2 => by
    obtain ⟨h3, h4⟩ := List.nodup_cons.mp h1
    have h5 := (List.perm_cons_erase (h2 x List.mem_cons_self)).map f
    have h6 := sum_nodup_le f l (m.erase x) h4 fun i hi => (List.mem_erase_of_ne (by rintro rfl; exact h3 hi)).mpr (h2 i (List.mem_cons_of_mem _ hi))
    rw [h5.sum_nat]
    simp only [List.map_cons, List.sum_cons]; omega

theorem sum_getD (s : List CharSet) : ((List.range s.length).map fun q => (s.getD q []).length).sum = (s.map List.length).sum := by
  congr 1
  apply List.ext_getElem?
  intro i
  simp only [List.getElem?_map]
  by_cases h : i < s.length
  · simp [h]
  · simp [h]

variable {B : Built} {A : Auto} {w : Nat}

/-- The runs of the targets of a state are at most those of all positions. -/
theorem Loads.runs_few (L : Loads B A w) {i : Nat} (hi : i ≤ A.size) :
    (runsOf A (A.out (Auto.unNum i))).pieces ≤ (B.core.sets.map List.length).sum * (1 + 2 * B.core.tagList.length) := by
  obtain ⟨t, hl⟩ := L.reached hi
  have hnd := L.nodup_targets hl
  have hsz : A.sets = B.core.sets.toArray := by rw [L.auto]; show ((B.core.number 0).1.sets).toArray = _; rw [number_sets]
  have hlt : ∀ q ∈ (A.out (Auto.unNum i)).map (·.1), q < B.core.sets.length := by
    intro q hq
    obtain ⟨⟨q', g⟩, h1, rfl⟩ := List.mem_map.mp hq
    have := auto_outInRange B.core (Auto.unNum i) q' g (by rw [← L.auto]; exact h1)
    have e : B.core.auto.size = B.core.sets.length := by show (B.core.number 0).2 = _; rw [number_snd]; omega
    rw [e] at this; exact this
  have htags : ∀ q g, (q, g) ∈ A.out (Auto.unNum i) → g.length ≤ 2 * B.core.tagList.length := by
    intro q g h
    have h1 := ((auto_edges B.core).1 (Auto.unNum i) q g).mp (by rw [← L.auto]; exact h)
    have h2 := tagsFew B.core.numbered ((starsUntagged_numbered B.core).mpr L.stars)
    rw [tagList_numbered] at h2
    cases hs : Auto.unNum i with
    | none => rw [hs] at h1; exact h2.first _ _ h1
    | some p => rw [hs] at h1; exact h2.follow _ _ _ h1
  -- The runs, before they are sorted.
  have key : ∀ out : List (Nat × List Nat), (out.flatMap fun (q, g) => (A.sets.getD q []).map fun (lo, hi) => (lo, hi, q, g)).length = ((out.map (·.1)).map fun q => (B.core.sets.getD q []).length).sum := by
    intro out
    induction out with
    | nil => rfl
    | cons x out ih =>
      rw [List.flatMap_cons, List.length_append, ih, List.length_map]
      simp only [List.map_cons, List.sum_cons, hsz]
      congr 2; simp
  unfold runsOf
  dsimp only
  refine Nat.le_trans (build_pieces _ (n := 2 * B.core.tagList.length) ?_ _ _ _) ?_
  · intro j
    simp only [getElem!_def, List.getElem?_toArray]
    split
    · next r hr =>
      have := List.mem_mergeSort.mp (List.mem_of_getElem? hr)
      obtain ⟨⟨q, g⟩, h1, h2⟩ := List.mem_flatMap.mp this
      obtain ⟨⟨lo, hi⟩, _, rfl⟩ := List.mem_map.mp h2
      exact htags q g h1
    · exact Nat.zero_le _
  · refine Nat.mul_le_mul_right _ ?_
    rw [Nat.sub_zero, List.size_toArray, List.length_mergeSort, key, ← sum_getD]
    exact sum_nodup_le _ _ _ hnd fun q hq => List.mem_range.mpr (hlt q hq)

/-- The tags crossed at the end of a text, in a state. -/
theorem Loads.finals_few (L : Loads B A w) (s : Option Nat) : ((A.finals s).head?.getD []).length ≤ 2 * B.core.tagList.length := by
  cases h : (A.finals s).head? with
  | none => exact Nat.zero_le _
  | some t =>
    have h0 : t ∈ A.finals s := List.mem_of_head? h
    have h1 := ((auto_edges B.core).2.1 s t).mp (by rw [← L.auto]; exact h0)
    have h2 := tagsFew B.core.numbered ((starsUntagged_numbered B.core).mpr L.stars)
    rw [tagList_numbered] at h2
    cases s with
    | none => exact h2.empty _ h1
    | some p => exact h2.last _ _ h1

theorem piecesOf_le {α : Type} (f : α → Nat) (xs : Array α) {n : Nat} (h : ∀ (i : Nat) x, xs[i]? = some x → f x ≤ n) : piecesOf f xs ≤ xs.size * n := by
  unfold piecesOf
  rw [← Array.length_toList]
  have h : ∀ x ∈ xs.toList, f x ≤ n := fun x hx => by
    obtain ⟨i, hi⟩ := List.getElem?_of_mem hx
    exact h i x (by rw [← Array.getElem?_toList]; exact hi)
  generalize xs.toList = l at h ⊢
  induction l with
  | nil => simp
  | cons x l ih =>
    have := h x List.mem_cons_self
    have := ih fun y hy => h y (List.mem_cons_of_mem _ hy)
    simp only [List.map_cons, List.sum_cons, List.length_cons, Nat.add_mul]; omega

/--
**A matcher is as large as its pattern costs** (rules.md §9.6, "Matching"):
with `P` positions, `R` runs and `T` tags, at most `(1 + 2T) · (P + 1) · (R + 2)`
pieces, every tree of every state made.
-/
theorem make_pieces (L : Loads B A w) (tags : Nat) :
    (Matcher.make A tags).pieces ≤ (1 + 2 * B.core.tagList.length) * ((B.core.sets.length + 1) * ((B.core.sets.map List.length).sum + 2)) := by
  have hsize : A.size = B.core.sets.length := by rw [L.auto]; show (B.core.number 0).2 = _; rw [number_snd]; omega
  generalize hT : 2 * B.core.tagList.length = T
  generalize hR : (B.core.sets.map List.length).sum = R
  have h1 : (Matcher.make A tags).next.size = A.size + 1 := by
    have : ∀ (l : List Nat) (st : Std.HashMap (List (Nat × List Nat)) (Thunk Runs) × Array (Thunk Runs)), (l.foldl (Matcher.share A) st).2.size = st.2.size + l.length := by
      intro l
      induction l with
      | nil => intro st; rfl
      | cons x l ih =>
        intro st
        rw [List.foldl_cons, ih]
        have : (Matcher.share A st x).2.size = st.2.size + 1 := by unfold Matcher.share; dsimp only; split <;> simp
        rw [this, List.length_cons]; omega
    show ((List.range (A.size + 1)).foldl (Matcher.share A) ({}, Array.mkEmpty (A.size + 1))).2.size = _
    rw [this]; simp
  have h2 : (Matcher.make A tags).final.size = A.size + 1 := by simp [Matcher.make]
  have h3 : piecesOf (fun t : Thunk Runs => 1 + t.get.pieces) (Matcher.make A tags).next ≤ (A.size + 1) * (1 + R * (1 + T)) := by
    rw [← h1]
    refine piecesOf_le _ _ fun i t hi => ?_
    have hlt := (Array.getElem?_eq_some_iff.mp hi).1
    rw [h1] at hlt
    have e : Auto.stateNum (Auto.unNum i) = i := by cases i <;> rfl
    have h4 := make_next A tags (Auto.unNum i) (by rw [e]; omega)
    rw [e, Array.getD_eq_getD_getElem?, hi, Option.getD_some] at h4
    have h5 := L.runs_few (i := i) (by omega)
    rw [hT, hR] at h5
    rw [h4]; omega
  have h4 : piecesOf (fun f : Option (List Nat) => 1 + (f.getD []).length) (Matcher.make A tags).final ≤ (A.size + 1) * (1 + T) := by
    rw [← h2]
    refine piecesOf_le _ _ fun i t hi => ?_
    have hlt := (Array.getElem?_eq_some_iff.mp hi).1
    rw [h2] at hlt
    have e : Auto.stateNum (Auto.unNum i) = i := by cases i <;> rfl
    have h5 := make_final A tags (Auto.unNum i) (by rw [e]; omega)
    rw [e, Array.getD_eq_getD_getElem?, hi, Option.getD_some] at h5
    have := L.finals_few (Auto.unNum i)
    rw [h5]; omega
  unfold Matcher.pieces
  rw [← hsize]
  have h5 : (1 + T) * ((A.size + 1) * (R + 2)) = (A.size + 1) * (R * (1 + T)) + (A.size + 1) * (1 + T) + (A.size + 1) * (1 + T) := by
    rw [Nat.mul_left_comm, ← Nat.mul_add, ← Nat.mul_add, Nat.mul_comm R (1 + T)]; congr 1
  have h6 : (A.size + 1) * (1 + R * (1 + T)) = (A.size + 1) + (A.size + 1) * (R * (1 + T)) := by rw [Nat.mul_add, Nat.mul_one]
  have h7 : A.size + 1 ≤ (A.size + 1) * (1 + T) := Nat.le_mul_of_pos_right _ (by omega)
  omega

/--
**The matcher of a use is paid by its cost** (rules.md §7.3): for a pattern
whose scope and size loading accepted at any place of a file, at most
`2 · (1 + 2 · tags) · (P · (P + R) + 1)` pieces, `P · (P + R)` being what the
use was charged. A use in a clause has at most 96 captures and uses of named
patterns with conditions, which are its tags, as each is an operation.
-/
theorem use_matcher {i : Nat} {ds : List Def} {env : Env} {named : Array PTree} (he : FileEnv i ds env named) {p : Pat} {bound bound' : Std.HashSet String}
    {off off' : Nat} {s s' t t' u u' : LoadSt FileSt} {facts : Array PFacts} {caps caps' : Array Cap}
    (h1 : scopePat env p bound off s = .ok (facts, caps, bound') s')
    {r : Array (Option (Int × Int)) × Option String × Nat} (h2 : sizePat env facts.back! caps' off' t = .ok r t')
    {ranges : Array (Option (Int × Int))} {first : Nat} (h3 : buildPat env p ranges first u = .ok B u') (h4 : patAuto B = .ok (A, w)) :
    (Matcher.make A B.tags).pieces ≤ 2 * (1 + 2 * B.tags) * (facts.back!.pairs + 1) := by
  have L := patAuto_loads h4
  obtain ⟨_, _, hP, hR⟩ := use_once he h1 h2 h3
  have h5 := make_pieces L B.tags
  have hT : B.core.tagList.length ≤ B.tags := by
    have := sum_nodup_le (fun _ => 1) B.core.tagList (List.range B.tags) L.tagsNodup fun k hk => List.mem_range.mpr (L.tagsLt k hk)
    rw [Parse.sum_ones, Parse.sum_ones, List.length_range] at this; exact this
  have hPR : B.core.sets.length ≤ (B.core.sets.map List.length).sum := by
    have hne := L.setsNonempty
    unfold Core.SetsNonempty at hne
    generalize B.core.sets = l at hne ⊢
    induction l with
    | nil => exact Nat.zero_le _
    | cons x l ih =>
      have h6 := ih fun s hs => hne s (List.mem_cons_of_mem _ hs)
      obtain ⟨c, hc⟩ := hne x List.mem_cons_self
      have h7 : 1 ≤ x.length := by cases x with
        | nil => simp [CharSet.mem] at hc
        | cons => simp
      simp only [List.length_cons, List.map_cons, List.sum_cons]; omega
  have h0 : B.core.sets.length = 0 → (B.core.sets.map List.length).sum = 0 := fun h => by rw [List.length_eq_zero_iff.mp h]; rfl
  unfold PFacts.pairs
  generalize B.core.sets.length = P at *
  generalize (B.core.sets.map List.length).sum = R at *
  generalize facts.back!.positions = P' at *
  generalize facts.back!.runs = R' at *
  have h8 : (P + 1) * (R + 2) ≤ 2 * (P' * (P' + R') + 1) := by
    refine Nat.le_trans ?_ (Nat.mul_le_mul_left 2 (Nat.add_le_add_right (Nat.mul_le_mul hP (Nat.add_le_add hP hR)) 1))
    cases P with
    | zero => rw [h0 rfl]; omega
    | succ q =>
      have : R ≤ (q + 1) * R := Nat.le_mul_of_pos_left _ (by omega)
      have : (q + 1) * 1 ≤ (q + 1) * (q + 1) := Nat.mul_le_mul_left _ (by omega)
      have e1 : (q + 1 + 1) * (R + 2) = (q + 1) * R + (q + 1) * 2 + (R + 2) := by rw [Nat.add_mul, Nat.mul_add, Nat.one_mul]
      have e2 : (q + 1) * (q + 1 + R) = (q + 1) * (q + 1) + (q + 1) * R := Nat.mul_add _ _ _
      rw [e1, e2]; omega
  refine Nat.le_trans h5 (Nat.le_trans (Nat.mul_le_mul (Nat.add_le_add_left (Nat.mul_le_mul_left 2 hT) 1) h8) ?_)
  rw [Nat.mul_left_comm, ← Nat.mul_assoc]; exact Nat.le_refl _

end Haus.Compiled
