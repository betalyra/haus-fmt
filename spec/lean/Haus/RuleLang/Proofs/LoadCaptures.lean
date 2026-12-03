import Haus.RuleLang.Proofs.Checking

/-!
# Captures: what loading knows of them, and what matching gives

Step 3 names a pattern's captures (`scopePat`); step 5 gives each integer
capture its declared range (`capRanges`, `capIv`); expanding numbers them
and puts each range check after the match (`expand`). This file shows the
three agree: step 3's captures are expanding's, by name and kind, each name
once and new (`scopePat_caps`); every integer capture has a range check and
a range that fits 64 bits (`own_ranges`). So after a match whose range checks
pass, the captures' values hold what step 5 assumed of them
(`caps_envRel`), and every list of checks a pattern expands to computes
only integers that fit (`expand_checksFit`).
-/

namespace Haus.RuleLang

theorem foldlM_pre_k {α β : Type} (f : β → α → KindM β) (l : List α) (I : List α → β → Prop)
    (hstep : ∀ pre a rest b t r t', l = pre ++ a :: rest → I pre b → (f b a).run t = .ok (r, t') → I (pre ++ [a]) r)
    (b0 : β) (h0 : I [] b0) (s : KState) (r : β) (s' : KState) (h : (l.foldlM f b0).run s = .ok (r, s')) : I l r := by
  suffices key : ∀ rest pre b t, l = pre ++ rest → I pre b → (rest.foldlM f b).run t = .ok (r, s') → I l r from
    key l [] b0 s rfl h0 h
  intro rest
  induction rest with
  | nil => intro pre b t hl hb h; simp only [List.foldlM_nil] at h; cases h; simpa [hl] using hb
  | cons a rest ih =>
    intro pre b t hl hb h
    simp only [List.foldlM_cons] at h
    obtain ⟨b', t', h1, h⟩ := kbind_ok h
    exact ih (pre ++ [a]) b' t' (by simp [hl]) (hstep pre a rest b t b' t' hl hb h1) h

/-- A capture as step 3 names it: its name and whether it is an integer. -/
def CapInfo.key (c : CapInfo) : String × Bool := (c.name, c.int)

theorem expandStep_caps (env : Env) (fuel : Nat) {ps : List Pat} :
    ∀ (l : List {p // p ∈ ps}) (acc : ExpAcc),
      (∀ q ∈ l, ∀ k, (expand env fuel k q.1).caps.map CapInfo.key = (expand env fuel 0 q.1).caps.map CapInfo.key) →
      (l.foldl (expandStep env fuel) acc).2.2.1.map CapInfo.key =
        acc.2.2.1.map CapInfo.key ++ l.flatMap fun q => (expand env fuel 0 q.1).caps.map CapInfo.key
  | [], acc, _ => by simp
  | q :: l, acc, h => by
    rw [List.foldl_cons, expandStep_caps env fuel l _ (fun q' hq' => h q' (List.mem_cons_of_mem _ hq'))]
    simp only [expandStep, List.map_append, h q List.mem_cons_self, List.flatMap_cons, List.append_assoc]

/-- **Step 3's captures are expanding's**, by name and integer flag, whatever the first tag; their names are distinct and new. -/
theorem scopePat_caps (env : Env) (fuel : Nat) :
    ∀ (p : Pat) (rep : Bool) (bound : List String) (s : KState) (r : List (String × Bool)) (s' : KState),
      (scopePat env fuel rep bound p).run s = .ok (r, s') →
      (∀ k, (expand env fuel k p).caps.map CapInfo.key = r) ∧ (r.map (·.1)).Nodup ∧ ∀ y ∈ r.map (·.1), y ∉ bound
  | .lit _, _, _, s, r, s', h => by
    rw [scopePat] at h; cases h; exact ⟨fun k => by rw [expand]; rfl, List.nodup_nil, fun _ h => by cases h⟩
  | .range lo hi, rep, bound, s, r, s', h => by
    rw [scopePat] at h
    obtain ⟨_, _, _, h⟩ := kbind_ok h
    cases h; exact ⟨fun k => by rw [expand]; rfl, List.nodup_nil, fun _ h => by cases h⟩
  | .name n, rep, bound, s, r, s', h => by
    have hn : ∀ k, (expand env fuel k (.name n)).caps = [] := by
      intro k; rw [expand]; split
      · rfl
      · split <;> rfl
    rw [scopePat] at h
    split at h
    · cases h; exact ⟨fun k => by rw [hn]; rfl, List.nodup_nil, fun _ h => by cases h⟩
    · split at h
      · obtain ⟨_, _, _, h⟩ := kbind_ok h
        cases h; exact ⟨fun k => by rw [hn]; rfl, List.nodup_nil, fun _ h => by cases h⟩
      · exact (bad_ok h).elim
      · exact (bad_ok h).elim
  | .group p, rep, bound, s, r, s', h => by
    rw [scopePat] at h
    obtain ⟨h1, h2, h3⟩ := scopePat_caps env fuel p rep bound s r s' h
    exact ⟨fun k => by rw [expand]; exact h1 k, h2, h3⟩
  | .opt p, rep, bound, s, r, s', h => by
    rw [scopePat] at h
    obtain ⟨h1, h2, h3⟩ := scopePat_caps env fuel p rep bound s r s' h
    exact ⟨fun k => by rw [expand]; exact h1 k, h2, h3⟩
  | .star p, rep, bound, s, r, s', h => by
    rw [scopePat] at h
    obtain ⟨h1, h2, h3⟩ := scopePat_caps env fuel p true bound s r s' h
    exact ⟨fun k => by rw [expand]; exact h1 k, h2, h3⟩
  | .count p lo hi, rep, bound, s, r, s', h => by
    rw [scopePat] at h
    obtain ⟨_, _, _, h⟩ := kbind_ok h
    obtain ⟨h1, h2, h3⟩ := scopePat_caps env fuel p true bound _ r s' h
    exact ⟨fun k => by rw [expand]; exact h1 k, h2, h3⟩
  | .cap x p rr, rep, bound, s, r, s', h => by
    have he : ∀ k, (expand env fuel k (.cap x p rr)).caps = ⟨x, k, rr.isSome⟩ :: (expand env fuel (k + 1) p).caps := by
      intro k; rcases rr with _ | ⟨lo, hi⟩ <;> rw [expand]
    rw [scopePat] at h
    obtain ⟨_, _, _, h⟩ := kbind_ok h
    obtain ⟨_, _, h2, h⟩ := kbind_ok h
    obtain ⟨inner, _, h3, h⟩ := kbind_ok h
    have hx : x ∉ bound := by simpa using (need_ok h2).1
    obtain ⟨i1, i2, i3⟩ := scopePat_caps env fuel p rep (x :: bound) _ inner _ h3
    have hr : r = (x, rr.isSome) :: inner := by
      split at h
      · obtain ⟨_, _, _, h⟩ := kbind_ok h
        obtain ⟨_, _, _, h⟩ := kbind_ok h
        obtain ⟨_, _, _, h⟩ := kbind_ok h
        obtain ⟨_, _, _, h⟩ := kbind_ok h
        obtain ⟨_, _, _, h⟩ := kbind_ok h
        cases h; rfl
      · cases h; rfl
    subst hr
    refine ⟨fun k => by rw [he, List.map_cons, i1]; rfl, ?_, ?_⟩
    · simp only [List.map_cons, List.nodup_cons]
      exact ⟨fun hm => i3 x hm List.mem_cons_self, i2⟩
    · intro y hy
      simp only [List.map_cons, List.mem_cons] at hy
      rcases hy with rfl | hy
      · exact hx
      · exact fun hb => i3 y hy (List.mem_cons_of_mem _ hb)
  | .seq ps, rep, bound, s, r, s', h => by
    have hq : ∀ q : {p // p ∈ ps}, ∀ s r s' bound', (scopePat env fuel rep bound' q.1).run s = .ok (r, s') →
        (∀ k, (expand env fuel k q.1).caps.map CapInfo.key = r) ∧ (r.map (·.1)).Nodup ∧
          ∀ y ∈ r.map (·.1), y ∉ bound' := fun q s r s' bound' h' => by
      have := q.2; exact scopePat_caps env fuel q.1 rep bound' s r s' h'
    rw [scopePat] at h
    have H := foldlM_pre_k _ _ (fun pre (acc : List (String × Bool)) =>
        acc = pre.flatMap (fun q => (expand env fuel 0 q.1).caps.map CapInfo.key) ∧ (acc.map (·.1)).Nodup ∧
          (∀ y ∈ acc.map (·.1), y ∉ bound) ∧
          ∀ q ∈ pre, ∀ k, (expand env fuel k q.1).caps.map CapInfo.key = (expand env fuel 0 q.1).caps.map CapInfo.key)
      ?step [] ⟨rfl, List.nodup_nil, fun _ h => (by cases h), fun _ h => (by cases h)⟩ _ _ _ h
    case step =>
      intro pre a rest b t r' t' _ hb hf
      obtain ⟨inner, t'', h1, h2⟩ := kbind_ok hf
      cases h2
      obtain ⟨i1, i2, i3⟩ := hq a _ _ _ _ h1
      obtain ⟨b1, b2, b3, b4⟩ := hb
      refine ⟨by rw [b1, ← i1 0]; simp, ?_, ?_, fun q hq' k => ?_⟩
      · rw [List.map_append]
        refine List.nodup_append.mpr ⟨b2, i2, fun a ha c hc hac => ?_⟩
        subst hac
        exact i3 a hc (List.mem_append_right _ ha)
      · intro y hy
        rw [List.map_append] at hy
        rcases List.mem_append.mp hy with hy | hy
        · exact b3 y hy
        · exact fun hm => i3 y hy (List.mem_append_left _ hm)
      · rcases List.mem_append.mp hq' with hq' | hq'
        · exact b4 q hq' k
        · simp only [List.mem_singleton] at hq'; subst hq'; rw [i1, i1]
    obtain ⟨H1, H2, H3, H4⟩ := H
    refine ⟨fun k => ?_, H2, H3⟩
    rw [expand_seq, H1]
    dsimp only
    rw [expandStep_caps env fuel ps.attach ([], [], [], k) H4]
    simp
  | .alt ps, rep, bound, s, r, s', h => by
    have hq : ∀ q : {p // p ∈ ps}, ∀ s r s' bound', (scopePat env fuel rep bound' q.1).run s = .ok (r, s') →
        (∀ k, (expand env fuel k q.1).caps.map CapInfo.key = r) ∧ (r.map (·.1)).Nodup ∧
          ∀ y ∈ r.map (·.1), y ∉ bound' := fun q s r s' bound' h' => by
      have := q.2; exact scopePat_caps env fuel q.1 rep bound' s r s' h'
    rw [scopePat] at h
    have H := foldlM_pre_k _ _ (fun pre (acc : List (String × Bool)) =>
        acc = pre.flatMap (fun q => (expand env fuel 0 q.1).caps.map CapInfo.key) ∧ (acc.map (·.1)).Nodup ∧
          (∀ y ∈ acc.map (·.1), y ∉ bound) ∧
          ∀ q ∈ pre, ∀ k, (expand env fuel k q.1).caps.map CapInfo.key = (expand env fuel 0 q.1).caps.map CapInfo.key)
      ?step [] ⟨rfl, List.nodup_nil, fun _ h => (by cases h), fun _ h => (by cases h)⟩ _ _ _ h
    case step =>
      intro pre a rest b t r' t' _ hb hf
      obtain ⟨inner, t'', h1, h2⟩ := kbind_ok hf
      cases h2
      obtain ⟨i1, i2, i3⟩ := hq a _ _ _ _ h1
      obtain ⟨b1, b2, b3, b4⟩ := hb
      refine ⟨by rw [b1, ← i1 0]; simp, ?_, ?_, fun q hq' k => ?_⟩
      · rw [List.map_append]
        refine List.nodup_append.mpr ⟨b2, i2, fun a ha c hc hac => ?_⟩
        subst hac
        exact i3 a hc (List.mem_append_right _ ha)
      · intro y hy
        rw [List.map_append] at hy
        rcases List.mem_append.mp hy with hy | hy
        · exact b3 y hy
        · exact fun hm => i3 y hy (List.mem_append_left _ hm)
      · rcases List.mem_append.mp hq' with hq' | hq'
        · exact b4 q hq' k
        · simp only [List.mem_singleton] at hq'; subst hq'; rw [i1, i1]
    obtain ⟨H1, H2, H3, H4⟩ := H
    refine ⟨fun k => ?_, H2, H3⟩
    rw [expand_alt, H1]
    dsimp only
    rw [expandStep_caps env fuel ps.attach ([], [], [], k) H4]
    simp

termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/-! ## The capture ranges' ends are kinded -/

/-- Every capture range written in the pattern (not in named patterns it uses) has integer ends. -/
inductive RangesKinded (fns : Fns) : Pat → Prop
  | lit {s : String} : RangesKinded fns (.lit s)
  | range {lo hi : String} : RangesKinded fns (.range lo hi)
  | name {n : String} : RangesKinded fns (.name n)
  | group {p : Pat} : RangesKinded fns p → RangesKinded fns (.group p)
  | opt {p : Pat} : RangesKinded fns p → RangesKinded fns (.opt p)
  | star {p : Pat} : RangesKinded fns p → RangesKinded fns (.star p)
  | count {p : Pat} {lo : Nat} {hi : Option Nat} : RangesKinded fns p → RangesKinded fns (.count p lo hi)
  | cap {x : String} {p : Pat} {r : Option (Expr × Expr)} :
      (∀ lo hi, r = some (lo, hi) → HasKind fns [] lo .int ∧ HasKind fns [] hi .int) → RangesKinded fns p →
      RangesKinded fns (.cap x p r)
  | seq {ps : List Pat} : (∀ p ∈ ps, RangesKinded fns p) → RangesKinded fns (.seq ps)
  | alt {ps : List Pat} : (∀ p ∈ ps, RangesKinded fns p) → RangesKinded fns (.alt ps)

theorem foldlM_pre_ks {α β : Type} (f : β → α → KindM β) (l : List α) (I : List α → KState → Prop)
    (hstep : ∀ pre a rest b t r t', l = pre ++ a :: rest → I pre t → (f b a).run t = .ok (r, t') → I (pre ++ [a]) t')
    (b0 : β) (s : KState) (h0 : I [] s) (r : β) (s' : KState) (h : (l.foldlM f b0).run s = .ok (r, s')) : I l s' := by
  suffices key : ∀ rest pre b t, l = pre ++ rest → I pre t → (rest.foldlM f b).run t = .ok (r, s') → I l s' from
    key l [] b0 s rfl h0 h
  intro rest
  induction rest with
  | nil => intro pre b t hl hb h; simp only [List.foldlM_nil] at h; cases h; simpa [hl] using hb
  | cons a rest ih =>
    intro pre b t hl hb h
    simp only [List.foldlM_cons] at h
    obtain ⟨b', t', h1, h⟩ := kbind_ok h
    exact ih (pre ++ [a]) b' t' (by simp [hl]) (hstep pre a rest b t b' t' hl hb h1) h

/-- **Scoping kinds the capture ranges' ends** (with a table of checked calls, and text literals within the limit). -/
theorem scopePat_ranges (env : Env) (fuel : Nat) (hnd : (env.map (·.1)).Nodup)
    (hfl : ∀ f F, env.fn? f = some F → F.body.LitsOk) :
    ∀ (p : Pat) (rep : Bool) (bound : List String) (s : KState) (r : List (String × Bool)) (s' : KState),
      TableOk env s → p.LitsOk → (scopePat env fuel rep bound p).run s = .ok (r, s') → RangesKinded env.fns p
  | .lit _, _, _, _, _, _, _, _, _ => .lit
  | .range _ _, _, _, _, _, _, _, _, _ => .range
  | .name _, _, _, _, _, _, _, _, _ => .name
  | .group p, rep, bound, s, r, s', hs, hl, h => by
    rw [scopePat] at h
    exact .group (scopePat_ranges env fuel hnd hfl p rep bound s r s' hs
      (Pat.litsOk_sub hl fun _ h => by rw [Pat.texts]; exact h) h)
  | .opt p, rep, bound, s, r, s', hs, hl, h => by
    rw [scopePat] at h
    exact .opt (scopePat_ranges env fuel hnd hfl p rep bound s r s' hs
      (Pat.litsOk_sub hl fun _ h => by rw [Pat.texts]; exact h) h)
  | .star p, rep, bound, s, r, s', hs, hl, h => by
    rw [scopePat] at h
    exact .star (scopePat_ranges env fuel hnd hfl p true bound s r s' hs
      (Pat.litsOk_sub hl fun _ h => by rw [Pat.texts]; exact h) h)
  | .count p lo hi, rep, bound, s, r, s', hs, hl, h => by
    rw [scopePat] at h
    obtain ⟨_, t, h1, h2⟩ := kbind_ok h
    obtain ⟨_, ht⟩ := need_ok h1
    exact .count (scopePat_ranges env fuel hnd hfl p true bound t r s' (by rw [ht]; exact hs)
      (Pat.litsOk_sub hl fun _ h => by rw [Pat.texts]; exact h) h2)
  | .cap x p none, rep, bound, s, r, s', hs, hl, h => by
    have hlp : p.LitsOk := Pat.litsOk_sub hl fun _ h => by rw [Pat.texts]; simpa using h
    rw [scopePat] at h
    obtain ⟨_, t1, h1, h⟩ := kbind_ok h
    obtain ⟨_, t2, h2, h⟩ := kbind_ok h
    obtain ⟨inner, t3, h3, h⟩ := kbind_ok h
    obtain ⟨_, e1⟩ := need_ok h1
    obtain ⟨_, e2⟩ := need_ok h2
    exact .cap (fun _ _ h => (by cases h))
      (scopePat_ranges env fuel hnd hfl p rep _ t2 inner t3 (by rw [e2, e1]; exact hs) hlp h3)
  | .cap x p (some (lo, hi)), rep, bound, s, r, s', hs, hl, h => by
    have hlp : p.LitsOk := Pat.litsOk_sub hl fun _ h => by rw [Pat.texts]; exact List.mem_append_left _ h
    have hrl : ∀ s ∈ lo.texts ++ hi.texts, s.length ≤ maxText := fun s h' =>
      hl s (by rw [Pat.texts]; exact List.mem_append_right _ h')
    rw [scopePat] at h
    obtain ⟨_, t1, h1, h⟩ := kbind_ok h
    obtain ⟨_, t2, h2, h⟩ := kbind_ok h
    obtain ⟨inner, t3, h3, h⟩ := kbind_ok h
    obtain ⟨_, e1⟩ := need_ok h1
    obtain ⟨_, e2⟩ := need_ok h2
    have hs2 : TableOk env t2 := by rw [e2, e1]; exact hs
    have hrk := scopePat_ranges env fuel hnd hfl p rep _ t2 inner t3 hs2 hlp h3
    have ht3 := scopePat_table env fuel hnd hfl p rep _ t2 inner t3 hs2 hlp h3
    obtain ⟨_, t4, h4, h⟩ := kbind_ok h
    obtain ⟨_, t5, h5, h⟩ := kbind_ok h
    obtain ⟨klo, t6, h6, h⟩ := kbind_ok h
    obtain ⟨khi, t7, h7, h⟩ := kbind_ok h
    obtain ⟨_, t8, h8, h⟩ := kbind_ok h
    obtain ⟨_, e4⟩ := need_ok h4
    obtain ⟨_, e5⟩ := need_ok h5
    obtain ⟨hk, _⟩ := need_ok h8
    obtain ⟨ht6, hklo⟩ := kindOf_hasKind env hnd hfl fuel [] lo t5 klo t6 (by rw [e5, e4]; exact ht3)
      (fun s h' => hrl s (List.mem_append_left _ h')) h6
    obtain ⟨_, hkhi⟩ := kindOf_hasKind env hnd hfl fuel [] hi t6 khi t7 ht6
      (fun s h' => hrl s (List.mem_append_right _ h')) h7
    simp only [Bool.and_eq_true, beq_iff_eq] at hk
    obtain ⟨rfl, rfl⟩ := hk
    exact .cap (fun lo' hi' he => by cases he; exact ⟨hklo, hkhi⟩) hrk
  | .seq ps, rep, bound, s, r, s', hs, hl, h => by
    rw [scopePat] at h
    have H := foldlM_pre_ks _ _ (fun pre t => TableOk env t ∧ ∀ q ∈ pre, RangesKinded env.fns q.1) ?step _ _
      ⟨hs, fun _ h => (by cases h)⟩ _ _ h
    case step =>
      intro pre q rest b t r' t' _ hI hq
      have hmem : q.1 ∈ ps := q.2
      obtain ⟨inner, t'', h2, h3⟩ := kbind_ok hq
      cases h3
      have hlq : q.1.LitsOk := Pat.litsOk_sub hl fun _ h => by
        rw [Pat.texts_seq]; exact List.mem_flatMap.mpr ⟨q.1, q.2, h⟩
      have hrq := scopePat_ranges env fuel hnd hfl q.1 rep _ t inner _ hI.1 hlq h2
      refine ⟨scopePat_table env fuel hnd hfl q.1 rep _ t inner _ hI.1 hlq h2, fun q' hq' => ?_⟩
      rcases List.mem_append.mp hq' with hq' | hq'
      · exact hI.2 q' hq'
      · simp only [List.mem_singleton] at hq'; rw [hq']; exact hrq
    exact .seq fun p hp => H.2 ⟨p, hp⟩ (List.mem_attach _ _)
  | .alt ps, rep, bound, s, r, s', hs, hl, h => by
    rw [scopePat] at h
    have H := foldlM_pre_ks _ _ (fun pre t => TableOk env t ∧ ∀ q ∈ pre, RangesKinded env.fns q.1) ?step _ _
      ⟨hs, fun _ h => (by cases h)⟩ _ _ h
    case step =>
      intro pre q rest b t r' t' _ hI hq
      have hmem : q.1 ∈ ps := q.2
      obtain ⟨inner, t'', h2, h3⟩ := kbind_ok hq
      cases h3
      have hlq : q.1.LitsOk := Pat.litsOk_sub hl fun _ h => by
        rw [Pat.texts_alt]; exact List.mem_flatMap.mpr ⟨q.1, q.2, h⟩
      have hrq := scopePat_ranges env fuel hnd hfl q.1 rep _ t inner _ hI.1 hlq h2
      refine ⟨scopePat_table env fuel hnd hfl q.1 rep _ t inner _ hI.1 hlq h2, fun q' hq' => ?_⟩
      rcases List.mem_append.mp hq' with hq' | hq'
      · exact hI.2 q' hq'
      · simp only [List.mem_singleton] at hq'; rw [hq']; exact hrq
    exact .alt fun p hp => H.2 ⟨p, hp⟩ (List.mem_attach _ _)
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/-! ## The parts of a sequence, expanded -/

theorem fold_mem (env : Env) (fuel : Nat) {ps : List Pat} :
    ∀ (l : List {p // p ∈ ps}) (acc : ExpAcc),
      (∀ pc ∈ acc.2.1, pc ∈ (l.foldl (expandStep env fuel) acc).2.1) ∧
      ∀ c ∈ (l.foldl (expandStep env fuel) acc).2.2.1, c ∈ acc.2.2.1 ∨ ∃ q ∈ l, ∃ k',
        c ∈ (expand env fuel k' q.1).caps ∧ ∀ pc ∈ (expand env fuel k' q.1).checks, pc ∈ (l.foldl (expandStep env fuel) acc).2.1
  | [], acc => ⟨fun _ h => h, fun c h => .inl h⟩
  | q :: l, acc => by
    obtain ⟨ih1, ih2⟩ := fold_mem env fuel l (expandStep env fuel acc q)
    simp only [List.foldl_cons]
    refine ⟨fun pc hpc => ih1 pc (by simp [expandStep, hpc]), fun c hc => ?_⟩
    rcases ih2 c hc with hc | ⟨q', hq', k', h1, h2⟩
    · simp only [expandStep, List.mem_append] at hc
      rcases hc with hc | hc
      · exact .inl hc
      · exact .inr ⟨q, List.mem_cons_self, _, hc, fun pc hpc => ih1 pc (by simp [expandStep, hpc])⟩
    · exact .inr ⟨q', List.mem_cons_of_mem _ hq', k', h1, h2⟩

/-- The integer captures' names. -/
def intNames (cs : List CapInfo) : List String := (cs.filter (·.int)).map (·.name)

theorem fold_keys (env : Env) (fuel : Nat) {ps : List Pat} :
    ∀ (l : List {p // p ∈ ps}) (acc : ExpAcc),
      (∀ q ∈ l, ∀ k, (capIv env fuel q.1).map (·.1) = intNames (expand env fuel k q.1).caps) →
      intNames (l.foldl (expandStep env fuel) acc).2.2.1 =
        intNames acc.2.2.1 ++ l.flatMap fun q => (capIv env fuel q.1).map (·.1)
  | [], acc, _ => by simp
  | q :: l, acc, h => by
    rw [List.foldl_cons, fold_keys env fuel l _ fun q' hq' => h q' (List.mem_cons_of_mem _ hq')]
    simp only [expandStep, intNames, List.filter_append, List.map_append, List.flatMap_cons, List.append_assoc]
    rw [h q List.mem_cons_self]
    rfl

theorem fold_checksFit (env : Env) (fuel : Nat) (fns : Fns) {ps : List Pat} :
    ∀ (l : List {p // p ∈ ps}) (acc : ExpAcc), (∀ q ∈ l, ∀ k, ChecksFit fns fuel (expand env fuel k q.1).checks) →
      ChecksFit fns fuel acc.2.1 → ChecksFit fns fuel (l.foldl (expandStep env fuel) acc).2.1
  | [], _, _, ha => ha
  | q :: l, acc, h, ha => by
    rw [List.foldl_cons]
    exact fold_checksFit env fuel fns l _ (fun q' hq' => h q' (List.mem_cons_of_mem _ hq'))
      (ha.append (h q List.mem_cons_self _))

theorem forM_ok {α : Type} (f : α → Load Unit) : ∀ (l : List α), l.forM f = .ok () → ∀ x ∈ l, f x = .ok ()
  | [], _, _, hx => by cases hx
  | a :: l, h, x, hx => by
    simp only [List.forM_eq_forM, List.forM_cons] at h
    obtain ⟨u, h1, h2⟩ := bind_ok h
    rcases List.mem_cons.mp hx with rfl | hx
    · cases u; exact h1
    · exact forM_ok f l h2 x hx

/-! ## Integer captures and their ranges -/

/--
**Every integer capture has its range**: the names step 5 gives ranges to
are the integer captures', in order; each range fits 64 bits; and each
integer capture's range is checked after the match.
-/
theorem own_ranges (env : Env) (fuel : Nat) (hag : AgreeFns env env.fns) :
    ∀ (p : Pat), RangesKinded env.fns p → capRanges env fuel p = .ok () → ∀ k,
      (capIv env fuel p).map (·.1) = intNames (expand env fuel k p).caps ∧
      (∀ yI ∈ capIv env fuel p, yI.2.fits = true) ∧
      ∀ c ∈ (expand env fuel k p).caps, c.int = true → ∃ a b,
        PostCheck.range c.tag a b ∈ (expand env fuel k p).checks ∧ (c.name, (⟨a, b⟩ : Iv)) ∈ capIv env fuel p
  | .lit s, _, _, k => by
    have hiv : capIv env fuel (.lit s) = [] := by simp [capIv]
    rw [hiv, expand]; exact ⟨rfl, fun _ h => (by cases h), fun c h => (by cases h)⟩
  | .range lo hi, _, _, k => by
    have hiv : capIv env fuel (.range lo hi) = [] := by simp [capIv]
    rw [hiv, expand]; exact ⟨rfl, fun _ h => (by cases h), fun c h => (by cases h)⟩
  | .name n, _, _, k => by
    have hn : (expand env fuel k (.name n)).caps = [] := by
      rw [expand]; split
      · rfl
      · split <;> rfl
    have hiv : capIv env fuel (.name n) = [] := by simp [capIv]
    rw [hiv, hn]; exact ⟨rfl, fun _ h => (by cases h), fun c h => (by cases h)⟩
  | .group p, hk, hc, k => by
    cases hk with | group hk =>
    rw [capRanges] at hc
    have := own_ranges env fuel hag p hk hc k
    rw [capIv, expand]; exact this
  | .opt p, hk, hc, k => by
    cases hk with | opt hk =>
    rw [capRanges] at hc
    have := own_ranges env fuel hag p hk hc k
    rw [capIv, expand]; exact this
  | .star p, hk, hc, k => by
    cases hk with | star hk =>
    rw [capRanges] at hc
    have := own_ranges env fuel hag p hk hc k
    rw [capIv, expand]; exact this
  | .count p lo hi, hk, hc, k => by
    cases hk with | count hk =>
    rw [capRanges] at hc
    have := own_ranges env fuel hag p hk hc k
    rw [capIv, expand]; exact this
  | .cap x p none, hk, hc, k => by
    cases hk with | cap _ hk =>
    simp only [capRanges] at hc
    obtain ⟨h1, h2, h3⟩ := own_ranges env fuel hag p hk hc (k + 1)
    have he : expand env fuel k (.cap x p none) =
        ⟨.tag k (expand env fuel (k + 1) p).core, (expand env fuel (k + 1) p).checks,
          ⟨x, k, false⟩ :: (expand env fuel (k + 1) p).caps, (expand env fuel (k + 1) p).next⟩ := by
      rw [expand]; simp
    rw [capIv, he]
    simp only [List.nil_append]
    refine ⟨by rw [h1]; simp [intNames], h2, fun c hc hci => ?_⟩
    rcases List.mem_cons.mp hc with rfl | hc
    · cases hci
    · exact h3 c hc hci
  | .cap x p (some (lo, hi)), hk, hc, k => by
    cases hk with | cap hr hk =>
    obtain ⟨hklo, hkhi⟩ := hr lo hi rfl
    rw [capRanges] at hc
    obtain ⟨rlo, hlo, hc⟩ := bind_ok hc
    obtain ⟨rhi, hhi, hc⟩ := bind_ok hc
    split at hc
    · next a b ha hb =>
      obtain ⟨_, _, hc⟩ := bind_ok hc
      obtain ⟨h1, h2, h3⟩ := own_ranges env fuel hag p hk hc (k + 1)
      have hma := const_fits env env.fns hag fuel fuel lo rlo a hklo hlo ha
      have hmb := const_fits env env.fns hag fuel fuel hi rhi b hkhi hhi hb
      have he : expand env fuel k (.cap x p (some (lo, hi))) =
          ⟨.tag k (expand env fuel (k + 1) p).core, (expand env fuel (k + 1) p).checks ++ [.range k a b],
            ⟨x, k, true⟩ :: (expand env fuel (k + 1) p).caps, (expand env fuel (k + 1) p).next⟩ := by
        rw [expand]; simp [ha, hb]
      have hiv : capIv env fuel (.cap x p (some (lo, hi))) = (x, ⟨a, b⟩) :: capIv env fuel p := by
        rw [capIv]; simp [ha, hb]
      rw [hiv, he]
      refine ⟨by rw [List.map_cons, h1]; simp [intNames], fun yI hyI => ?_, fun c hc hci => ?_⟩
      · rcases List.mem_cons.mp hyI with rfl | hyI
        · simp only [Iv.fits, Iv.i64, Iv.mem] at hma hmb ⊢
          simp only [Bool.and_eq_true]
          exact ⟨decide_eq_true hma.1, decide_eq_true hmb.2⟩
        · exact h2 yI hyI
      · rcases List.mem_cons.mp hc with rfl | hc
        · exact ⟨a, b, by simp, by simp⟩
        · obtain ⟨a', b', hr1, hr2⟩ := h3 c hc hci
          exact ⟨a', b', List.mem_append_left _ hr1, List.mem_cons_of_mem _ hr2⟩
    · obtain ⟨_, hc1, _⟩ := bind_ok hc
      cases hc1
  | .seq ps, hk, hc, k => by
    cases hk with | seq hk =>
    rw [capRanges] at hc
    have hq : ∀ q : {p // p ∈ ps}, ∀ k, _ := fun q k => by
      have := q.2
      exact own_ranges env fuel hag q.1 (hk q.1 q.2) (forM_ok _ _ hc q (List.mem_attach _ _)) k
    have hiv : capIv env fuel (.seq ps) = ps.attach.flatMap fun q => capIv env fuel q.1 := by
      rw [capIv]
    obtain ⟨hm1, hm2⟩ := fold_mem env fuel ps.attach ([], [], [], k)
    rw [hiv, expand_seq]
    dsimp only
    refine ⟨?_, fun yI hyI => ?_, fun c hc hci => ?_⟩
    · rw [fold_keys env fuel ps.attach _ (fun q _ k => (hq q k).1)]
      simp [intNames, List.map_flatMap]
    · obtain ⟨q, _, hyI⟩ := List.mem_flatMap.mp hyI
      exact (hq q 0).2.1 yI hyI
    · rcases hm2 c hc with hc | ⟨q, _, k', h1, h2⟩
      · cases hc
      · obtain ⟨a, b, hr1, hr2⟩ := (hq q k').2.2 c h1 hci
        exact ⟨a, b, h2 _ hr1, List.mem_flatMap.mpr ⟨q, List.mem_attach _ _, hr2⟩⟩
  | .alt ps, hk, hc, k => by
    cases hk with | alt hk =>
    rw [capRanges] at hc
    have hq : ∀ q : {p // p ∈ ps}, ∀ k, _ := fun q k => by
      have := q.2
      exact own_ranges env fuel hag q.1 (hk q.1 q.2) (forM_ok _ _ hc q (List.mem_attach _ _)) k
    have hiv : capIv env fuel (.alt ps) = ps.attach.flatMap fun q => capIv env fuel q.1 := by
      rw [capIv]
    obtain ⟨hm1, hm2⟩ := fold_mem env fuel ps.attach ([], [], [], k)
    rw [hiv, expand_alt]
    dsimp only
    refine ⟨?_, fun yI hyI => ?_, fun c hc hci => ?_⟩
    · rw [fold_keys env fuel ps.attach _ (fun q _ k => (hq q k).1)]
      simp [intNames, List.map_flatMap]
    · obtain ⟨q, _, hyI⟩ := List.mem_flatMap.mp hyI
      exact (hq q 0).2.1 yI hyI
    · rcases hm2 c hc with hc | ⟨q, _, k', h1, h2⟩
      · cases hc
      · obtain ⟨a, b, hr1, hr2⟩ := (hq q k').2.2 c h1 hci
        exact ⟨a, b, h2 _ hr1, List.mem_flatMap.mpr ⟨q, List.mem_attach _ _, hr2⟩⟩
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega


/-! ## The checks a pattern expands to -/

/--
**The checks after a match compute only integers that fit**, for every
pattern, when the named patterns' checks do (`hpat`): a pattern's checks
are its captures' range checks and its named patterns' checks, shifted.
-/
theorem expand_checksFit (env : Env) (fuel : Nat)
    (hpat : ∀ n P, env.lookup n = some (.pat P) → ChecksFit env.fns fuel P.checks) :
    ∀ (p : Pat) (k : Nat), ChecksFit env.fns fuel (expand env fuel k p).checks
  | .lit _, k => by rw [expand]; exact ChecksFit.nil _ _
  | .range _ _, k => by rw [expand]; exact ChecksFit.nil _ _
  | .name n, k => by
    rw [expand]
    split
    · exact ChecksFit.nil _ _
    · split
      · next P hP => exact (hpat n P hP).shift k
      · exact ChecksFit.nil _ _
  | .group p, k => by rw [expand]; exact expand_checksFit env fuel hpat p k
  | .opt p, k => by rw [expand]; exact expand_checksFit env fuel hpat p k
  | .star p, k => by rw [expand]; exact expand_checksFit env fuel hpat p k
  | .count p _ _, k => by rw [expand]; exact expand_checksFit env fuel hpat p k
  | .cap x p none, k => by
    rw [expand]; simpa using expand_checksFit env fuel hpat p (k + 1)
  | .cap x p (some (lo, hi)), k => by
    rw [expand]
    dsimp only
    split
    · exact (expand_checksFit env fuel hpat p (k + 1)).append (ChecksFit.range _ _ _ _ _)
    · simpa using expand_checksFit env fuel hpat p (k + 1)
  | .seq ps, k => by
    rw [expand_seq]
    exact fold_checksFit env fuel env.fns ps.attach _
      (fun q _ k => by have := q.2; exact expand_checksFit env fuel hpat q.1 k) (ChecksFit.nil _ _)
  | .alt ps, k => by
    rw [expand_alt]
    exact fold_checksFit env fuel env.fns ps.attach _
      (fun q _ k => by have := q.2; exact expand_checksFit env fuel hpat q.1 k) (ChecksFit.nil _ _)
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/-! ## The captures' values after a match -/

/-- What loading knows of a capture (step 5's names): kind, presence and declared range. -/
def capVar (ivs : List (String × Iv)) (pres : List String) (c : CapInfo) : Var where
  kind := if c.int then .int else .text
  iv := ivs.lookup c.name
  capture := true
  present := pres.contains c.name

/-- What loading knows of a pattern's captures (step 5's names): kind, presence and declared range. -/
def capCtx (ivs : List (String × Iv)) (pres : List String) (cs : List CapInfo) : List (String × Var) :=
  cs.map fun c => (c.name, capVar ivs pres c)

theorem lookup_some_of_mem {β : Type} : ∀ {l : List (String × β)} {a : String} {b : β}, (a, b) ∈ l → ∃ b', l.lookup a = some b'
  | [], _, _, h => by cases h
  | (a', b') :: l, a, b, h => by
    simp only [List.lookup_cons]
    split
    · exact ⟨_, rfl⟩
    · next hne =>
      rcases List.mem_cons.mp h with he | h
      · cases he; simp at hne
      · exact lookup_some_of_mem h

theorem string_ofList_length (l : List Char) : (String.ofList l).length = l.length := by simp

/--
**After a match whose range checks pass, the captures hold what step 5
assumed**: each integer capture's value lies in its declared range, each
text capture is within the string limit (it is part of the text matched).
-/
theorem caps_envRel (R : Rules) (w : List Char) (caps : Caps) (msg : Option String) (cs : List CapInfo)
    (checks : List PostCheck) (ivs : List (String × Iv)) (pres : List String)
    (hkeys : ivs.map (·.1) = intNames cs) (hnd : (cs.map (·.name)).Nodup) (hfit : ∀ yI ∈ ivs, yI.2.fits = true)
    (hmem : ∀ c ∈ cs, c.int = true → ∃ a b, PostCheck.range c.tag a b ∈ checks ∧ (c.name, (⟨a, b⟩ : Iv)) ∈ ivs)
    (hw : w.length ≤ maxText) (hpc : postChecks R w caps msg checks = none) :
    EnvRel (capCtx ivs pres cs) (cs.map fun c => (c.name, capVal w caps c)) ∧ IvsOk (capCtx ivs pres cs) := by
  have hndi : (ivs.map (·.1)).Nodup := by
    rw [hkeys]; exact hnd.sublist ((List.filter_sublist).map _)
  have hrange : ∀ c ∈ cs, c.int = true → ∃ I, ivs.lookup c.name = some I ∧
      ∀ z, capVal w caps c = .int z → I.mem z := by
    intro c hc hci
    obtain ⟨a, b, hr, hiv⟩ := hmem c hc hci
    refine ⟨⟨a, b⟩, lookup_eq_of_mem hndi hiv, fun z hz => ?_⟩
    have htp : tookPart caps c.tag = true := by
      simp only [capVal] at hz
      simp only [tookPart]
      split at hz
      · next o e ho he => rw [ho]; rfl
      · cases hz
    obtain ⟨v, hv, hlo, hhi⟩ := postChecks_ranges R w caps msg checks hpc c.tag a b hr htp
    have : capVal w caps ⟨"", c.tag, true⟩ = capVal w caps c := by
      obtain ⟨n, t, i⟩ := c; simp only at hci; subst hci; rfl
    rw [this, hz] at hv
    cases hv
    exact ⟨hlo, hhi⟩
  refine ⟨fun x v hv => ?_, fun x var hv hk => ?_, fun x var J hv hJ => ?_⟩
  · obtain ⟨c, hc, rfl, hl⟩ := lookup_map_pair (·.name) (capVal w caps)
      (capVar ivs pres) cs x v hv
    refine ⟨_, by unfold capCtx; exact hl, ?_, fun z I hz hI => ?_⟩
    · simp only [capVal]
      split
      · next o e _ _ =>
        split
        · next hci => simp [ValOk, capVar, hci]
        · next hci =>
          simp only [ValOk, capVar, hci, Bool.false_eq_true, ite_false, true_and, string_ofList_length]
          simp only [List.length_take, List.length_drop]
          omega
      · trivial
    · have hci : c.int = true := by
        simp only [capVal] at hz
        split at hz
        · split at hz
          · assumption
          · cases hz
        · cases hz
      obtain ⟨I', hI', hmz⟩ := hrange c hc hci
      simp only [capVar] at hI
      rw [hI'] at hI; cases hI
      exact hmz z hz
  · unfold capCtx at hv
    obtain ⟨c, hc, rfl, _⟩ := lookup_map_pair (·.name)
      (capVar ivs pres) (capVar ivs pres) cs x var hv
    have hci : c.int = true := by
      simp only [capVar] at hk; split at hk
      · assumption
      · cases hk
    obtain ⟨I, hI, _⟩ := hrange c hc hci
    exact ⟨I, hI⟩
  · unfold capCtx at hv
    obtain ⟨c, hc, rfl, _⟩ := lookup_map_pair (·.name)
      (capVar ivs pres) (capVar ivs pres) cs x var hv
    exact hfit _ (mem_of_lookup hJ)

end Haus.RuleLang
