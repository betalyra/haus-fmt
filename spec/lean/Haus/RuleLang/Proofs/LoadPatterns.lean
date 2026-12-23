import Haus.RuleLang.Proofs.Bound
import Haus.RuleLang.Proofs.Inlinable
import Haus.RuleLang.Proofs.EmptyReadings
import Haus.RuleLang.Proofs.Intervals

/-!
# Loading builds well-formed patterns

Step 3 (`scopePat`) checks a pattern's names, ranges and captures;
`scopePat_wf` reads off what compiling needs (`PatWF`): ranges of one kind
in order, names that are classes or named patterns, and no capture or
tagged named pattern inside a repetition. `expand_ok`: expanding such a
pattern gives a core with every set well formed (`Core.SetsOk`), no tag
inside a repetition (`Core.StarsUntagged`), and the tags `k … next − 1`,
each once, `next − k` its count of captures and markers. Named patterns are
stored that way (`loadPat_ok`, `EnvOk`), which is what makes inlining them
keep these facts.
-/

namespace Haus.RuleLang
open Haus

theorem kbind_ok {α β : Type} {x : KindM α} {f : α → KindM β} {s : KState}
    {r : β} {s' : KState} (h : (x >>= f).run s = .ok (r, s')) :
    ∃ a t, x.run s = .ok (a, t) ∧ (f a).run t = .ok (r, s') := by
  simp only [StateT.run_bind] at h
  cases hx : x.run s with
  | error e => rw [hx] at h; cases h
  | ok p => rw [hx] at h; exact ⟨p.1, p.2, rfl, h⟩

theorem need_ok {b : Bool} {reason : String} {s : KState} {r : Unit} {s' : KState}
    (h : (need b reason).run s = .ok (r, s')) : b = true ∧ s' = s := by
  unfold need at h
  split at h
  · next hb => cases h; exact ⟨hb, rfl⟩
  · cases h

theorem bad_ok {α : Type} {reason : String} {s : KState} {r : α} {s' : KState}
    (h : (bad reason : KindM α).run s = .ok (r, s')) : False := by
  cases h

theorem foldlM_ok {α β : Type} (f : β → α → KindM β) :
    ∀ (l : List α) (b : β) (s : KState) (r : β) (s' : KState), (l.foldlM f b).run s = .ok (r, s') →
      ∀ x ∈ l, ∃ b t r t', (f b x).run t = .ok (r, t')
  | [], _, _, _, _, _, x, hx => by cases hx
  | a :: l, b, s, r, s', h, x, hx => by
    simp only [List.foldlM_cons] at h
    obtain ⟨b', t, h1, h2⟩ := kbind_ok h
    rcases List.mem_cons.mp hx with rfl | hx
    · exact ⟨b, s, b', t, h1⟩
    · exact foldlM_ok f l b' t r s' h2 x hx

/-- What step 3 guarantees of a pattern, as far as compiling it needs. -/
inductive PatWF (env : Env) : Bool → Pat → Prop
  | lit {rep : Bool} {s : String} : PatWF env rep (.lit s)
  | range {rep : Bool} {lo hi : String} : rangeOk lo hi = true → PatWF env rep (.range lo hi)
  | cls {rep : Bool} {n : String} {s : CharSet} : env.class? n = some s → PatWF env rep (.name n)
  | pat {rep : Bool} {n : String} {P : PatEntry} : env.class? n = none → env.lookup n = some (.pat P) →
      (rep = true → P.facts.tagged = false) → PatWF env rep (.name n)
  | group {rep : Bool} {p : Pat} : PatWF env rep p → PatWF env rep (.group p)
  | opt {rep : Bool} {p : Pat} : PatWF env rep p → PatWF env rep (.opt p)
  | star {rep : Bool} {p : Pat} : PatWF env true p → PatWF env rep (.star p)
  | count {rep : Bool} {p : Pat} {lo : Nat} {hi : Option Nat} : PatWF env true p → hi.all (lo ≤ ·) = true →
      PatWF env rep (.count p lo hi)
  | cap {x : String} {p : Pat} {r : Option (Expr × Expr)} : PatWF env false p → PatWF env false (.cap x p r)
  | seq {rep : Bool} {ps : List Pat} : (∀ p ∈ ps, PatWF env rep p) → PatWF env rep (.seq ps)
  | alt {rep : Bool} {ps : List Pat} : (∀ p ∈ ps, PatWF env rep p) → PatWF env rep (.alt ps)

theorem scopePat_wf (env : Env) (fuel : Nat) :
    ∀ (p : Pat) (rep : Bool) (bound : List String) (s : KState) (r : List (String × Bool)) (s' : KState),
      (scopePat env fuel rep bound p).run s = .ok (r, s') → PatWF env rep p
  | .lit _, _, _, _, _, _, _ => .lit
  | .range lo hi, rep, bound, s, r, s', h => by
    rw [scopePat] at h
    obtain ⟨_, _, h1, _⟩ := kbind_ok h
    exact .range (need_ok h1).1
  | .name n, rep, bound, s, r, s', h => by
    rw [scopePat] at h
    cases hc : env.class? n with
    | some cs => exact .cls hc
    | none =>
      simp only [hc, Option.isSome_none, Bool.false_eq_true, ite_false] at h
      split at h
      · next P hP =>
        obtain ⟨_, _, h1, _⟩ := kbind_ok h
        have := (need_ok h1).1
        exact .pat hc hP fun hr => by simpa [hr] using this
      · exact (bad_ok h).elim
      · exact (bad_ok h).elim
  | .group p, rep, bound, s, r, s', h => by
    rw [scopePat] at h; exact .group (scopePat_wf env fuel p rep bound s r s' h)
  | .opt p, rep, bound, s, r, s', h => by
    rw [scopePat] at h; exact .opt (scopePat_wf env fuel p rep bound s r s' h)
  | .star p, rep, bound, s, r, s', h => by
    rw [scopePat] at h; exact .star (scopePat_wf env fuel p true bound s r s' h)
  | .count p lo hi, rep, bound, s, r, s', h => by
    rw [scopePat] at h
    obtain ⟨_, _, h1, h2⟩ := kbind_ok h
    exact .count (scopePat_wf env fuel p true bound _ r s' h2) (need_ok h1).1
  | .cap x p rr, rep, bound, s, r, s', h => by
    rw [scopePat] at h
    obtain ⟨_, _, h1, h⟩ := kbind_ok h
    obtain ⟨_, _, _, h⟩ := kbind_ok h
    obtain ⟨_, _, h3, _⟩ := kbind_ok h
    have hr : rep = false := by simpa using (need_ok h1).1
    subst hr
    exact .cap (scopePat_wf env fuel p false _ _ _ _ h3)
  | .seq ps, rep, bound, s, r, s', h => by
    rw [scopePat] at h
    refine .seq fun p hp => ?_
    obtain ⟨_, _, _, _, h⟩ := foldlM_ok _ _ _ _ _ _ h ⟨p, hp⟩ (List.mem_attach _ _)
    obtain ⟨_, _, h, _⟩ := kbind_ok h
    exact scopePat_wf env fuel p rep _ _ _ _ h
  | .alt ps, rep, bound, s, r, s', h => by
    rw [scopePat] at h
    refine .alt fun p hp => ?_
    obtain ⟨_, _, _, _, h⟩ := foldlM_ok _ _ _ _ _ _ h ⟨p, hp⟩ (List.mem_attach _ _)
    obtain ⟨_, _, h, _⟩ := kbind_ok h
    exact scopePat_wf env fuel p rep _ _ _ _ h
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/-! ## Facts of core patterns -/

/-- Every range starts at a character and is written low to high. -/
def CharSet.Ok (s : CharSet) : Prop := ∀ r ∈ s, r.1 ≤ r.2 ∧ ∃ c : Char, c.toNat = r.1

theorem charSet_ok_append {s t : CharSet} (hs : s.Ok) (ht : t.Ok) : (s ++ t).Ok := by
  intro r hr
  rcases List.mem_append.mp hr with h | h
  · exact hs r h
  · exact ht r h

theorem charSet_ok_single (c : Char) : CharSet.Ok [(c.toNat, c.toNat)] := by
  intro r hr
  simp only [List.mem_singleton] at hr
  subst hr
  exact ⟨Nat.le_refl _, c, rfl⟩

theorem charSet_ok_range (c : Char) (b : Nat) (hb : c.toNat ≤ b) : CharSet.Ok [(c.toNat, b)] := by
  intro r hr
  simp only [List.mem_singleton] at hr
  subst hr
  exact ⟨hb, c, rfl⟩

/-- Merging keeps a set well formed: each merged run starts where one of the set's ranges starts, and ends no lower. -/
theorem charSet_ok_merged {s : CharSet} (hs : s.Ok) : (CharSet.merged s).Ok := by
  have key : ∀ (l acc : CharSet), l.Ok → acc.Ok →
      (l.foldl (fun (acc : CharSet) (r : Nat × Nat) => match acc with
        | (lo, hi) :: rest => if r.1 ≤ hi + 1 then (lo, max hi r.2) :: rest else r :: acc
        | [] => [r]) acc).Ok := by
    intro l
    induction l with
    | nil => intro acc _ h; exact h
    | cons a l ih =>
      intro acc hl hacc
      simp only [List.foldl_cons]
      apply ih _ (fun r hr => hl r (List.mem_cons_of_mem _ hr))
      have ha := hl a List.mem_cons_self
      match acc, hacc with
      | [], _ =>
        intro r hr
        rw [List.mem_singleton.mp hr]
        exact ha
      | (lo, hi) :: rest, hacc =>
        dsimp only
        split
        · intro r hr
          rcases List.mem_cons.mp hr with rfl | hr
          · obtain ⟨h1, c, hc⟩ := hacc (lo, hi) List.mem_cons_self
            exact ⟨Nat.le_trans h1 (Nat.le_max_left _ _), c, hc⟩
          · exact hacc r (List.mem_cons_of_mem _ hr)
        · intro r hr
          rcases List.mem_cons.mp hr with rfl | hr
          · exact ha
          · exact hacc r hr
  intro r hr
  unfold CharSet.merged at hr
  exact key _ [] (fun r hr => hs r (List.mem_mergeSort.mp hr)) (fun _ h => by cases h) r
    (List.mem_reverse.mp hr)

theorem builtinClass_ok {n : String} {s : CharSet} (h : builtinClass? n = some s) : s.Ok := by
  unfold builtinClass? at h
  have h48 : digitSet.Ok := charSet_ok_range '0' 57 (by decide)
  have h65 : upperSet.Ok := charSet_ok_range 'A' 90 (by decide)
  have h97 : lowerSet.Ok := charSet_ok_range 'a' 122 (by decide)
  split at h <;> cases h
  · exact h48
  · exact h65
  · exact h97
  · exact charSet_ok_append h65 h97
  · exact charSet_ok_append (charSet_ok_append h48 h65) h97

theorem rangeSet_ok {lo hi : String} (h : rangeOk lo hi = true) : (rangeSet lo hi).Ok := by
  unfold rangeOk at h
  split at h
  · next a b ha hb =>
    simp only [Bool.and_eq_true, decide_eq_true_eq] at h
    simp only [rangeSet, ha, hb, List.headD_cons]
    intro r hr
    simp only [List.mem_singleton] at hr
    subst hr
    exact ⟨h.2, a, rfl⟩
  · cases h

theorem charSet_merged_ne_nil {s : CharSet} (hs : s ≠ []) : CharSet.merged s ≠ [] := by
  have key : ∀ (l acc : CharSet), (l ≠ [] ∨ acc ≠ []) →
      (l.foldl (fun (acc : CharSet) (r : Nat × Nat) => match acc with
        | (lo, hi) :: rest => if r.1 ≤ hi + 1 then (lo, max hi r.2) :: rest else r :: acc
        | [] => [r]) acc) ≠ [] := by
    intro l
    induction l with
    | nil => intro acc h; rcases h with h | h; exact absurd rfl h; exact h
    | cons a l ih =>
      intro acc _
      simp only [List.foldl_cons]
      apply ih _ (.inr ?_)
      cases acc with
      | nil => simp
      | cons b rest => dsimp only; split <;> simp
  unfold CharSet.merged
  intro h
  have hr := List.reverse_eq_nil_iff.mp h
  refine key _ [] (.inl ?_) hr
  intro hm
  have := congrArg List.length hm
  rw [List.length_mergeSort, List.length_nil] at this
  exact hs (List.eq_nil_of_length_eq_zero this)

theorem builtinClass_ne_nil {n : String} {s : CharSet} (h : builtinClass? n = some s) : s ≠ [] := by
  unfold builtinClass? at h
  split at h <;> cases h <;> decide

theorem rangeSet_ne_nil {lo hi : String} (h : rangeOk lo hi = true) : rangeSet lo hi ≠ [] := by
  unfold rangeOk at h
  split at h
  · next a b ha hb => simp [rangeSet, ha, hb]
  · cases h

theorem charSet_mem_of_ok_ne_nil {s : CharSet} (hok : s.Ok) (hne : s ≠ []) : ∃ c, s.mem c = true := by
  cases s with
  | nil => exact absurd rfl hne
  | cons r rest =>
    obtain ⟨hle, c, hc⟩ := hok r List.mem_cons_self
    exact ⟨c, by simp only [CharSet.mem, List.any_cons, Bool.or_eq_true, Bool.and_eq_true, decide_eq_true_eq]; omega⟩

theorem untagged_iff : ∀ (e : Core), e.Untagged ↔ e.tagList = []
  | .eps | .sym _ _ => by simp [Core.Untagged, Core.tagList]
  | .seq a b | .alt a b => by simp [Core.Untagged, Core.tagList, untagged_iff a, untagged_iff b]
  | .opt a | .star a => by simp [Core.Untagged, Core.tagList, untagged_iff a]
  | .tag _ _ => by simp [Core.Untagged, Core.tagList]

theorem starsUntagged_of_untagged : ∀ {e : Core}, e.Untagged → e.StarsUntagged
  | .eps, _ | .sym _ _, _ => trivial
  | .seq _ _, h | .alt _ _, h => ⟨starsUntagged_of_untagged h.1, starsUntagged_of_untagged h.2⟩
  | .opt a, h => starsUntagged_of_untagged (e := a) h
  | .star _, h => h
  | .tag _ _, h => h.elim

/-! ### Shifting tags -/

theorem shift_sets (n : Nat) : ∀ (e : Core), (e.shift n).sets = e.sets
  | .eps | .sym _ _ => rfl
  | .seq a b | .alt a b => by simp [Core.shift, Core.sets, shift_sets n a, shift_sets n b]
  | .opt a | .star a | .tag _ a => by simp [Core.shift, Core.sets, shift_sets n a]

theorem shift_tagList (n : Nat) : ∀ (e : Core), (e.shift n).tagList = e.tagList.map (· + n)
  | .eps | .sym _ _ => rfl
  | .seq a b | .alt a b => by simp [Core.shift, Core.tagList, shift_tagList n a, shift_tagList n b]
  | .opt a | .star a => by simp [Core.shift, Core.tagList, shift_tagList n a]
  | .tag _ a => by simp [Core.shift, Core.tagList, shift_tagList n a]

theorem shift_untagged (n : Nat) (e : Core) : (e.shift n).Untagged ↔ e.Untagged := by
  rw [untagged_iff, untagged_iff, shift_tagList]; simp

theorem shift_starsUntagged (n : Nat) : ∀ (e : Core), (e.shift n).StarsUntagged ↔ e.StarsUntagged
  | .eps | .sym _ _ => Iff.rfl
  | .seq a b | .alt a b => by
    simp only [Core.shift, Core.StarsUntagged, shift_starsUntagged n a, shift_starsUntagged n b]
  | .opt a | .tag _ a => by simp only [Core.shift, Core.StarsUntagged, shift_starsUntagged n a]
  | .star a => by simp only [Core.shift, Core.StarsUntagged]; exact shift_untagged n a

/-! ### Building blocks of `expand` -/

theorem lit_sets : ∀ (cs : List Char), ∀ s ∈ (Core.lit cs).sets, s.Ok
  | [] => by simp [Core.lit, Core.sets]
  | [c] => by simp only [Core.lit, Core.sets, List.mem_singleton]; rintro _ rfl; exact charSet_ok_single c
  | c :: d :: r => by
    intro s hs
    simp only [Core.lit, Core.sets, List.mem_append, List.mem_singleton] at hs
    rcases hs with rfl | hs
    · exact charSet_ok_single c
    · exact lit_sets (d :: r) s hs

theorem lit_nonempty : ∀ (cs : List Char), (Core.lit cs).SetsNonempty
  | [] => by intro s hs; simp [Core.lit, Core.sets] at hs
  | [c] => by
    intro s hs
    simp only [Core.lit, Core.sets, List.mem_singleton] at hs
    subst hs
    exact charSet_mem_of_ok_ne_nil (charSet_ok_single c) (by simp)
  | c :: d :: r => by
    intro s hs
    simp only [Core.lit, Core.sets, List.mem_append, List.mem_singleton] at hs
    rcases hs with rfl | hs
    · exact charSet_mem_of_ok_ne_nil (charSet_ok_single c) (by simp)
    · exact lit_nonempty (d :: r) s hs

theorem lit_untagged : ∀ (cs : List Char), (Core.lit cs).Untagged
  | [] | [_] => trivial
  | _ :: d :: r => ⟨trivial, lit_untagged (d :: r)⟩

theorem copies_sets (p : Core) : ∀ (n : Nat), ∀ s ∈ (p.copies n).sets, s ∈ p.sets
  | 0 => by simp [Core.copies, Core.sets]
  | 1 => fun _ h => h
  | n + 2 => by
    intro s hs
    simp only [Core.copies, Core.sets, List.mem_append] at hs
    rcases hs with h | h
    · exact h
    · exact copies_sets p (n + 1) s h

theorem copies_untagged {p : Core} (hp : p.Untagged) : ∀ (n : Nat), (p.copies n).Untagged
  | 0 => trivial
  | 1 => hp
  | n + 2 => ⟨hp, copies_untagged hp (n + 1)⟩

theorem upTo_sets (p : Core) : ∀ (n : Nat), ∀ s ∈ (p.upTo n).sets, s ∈ p.sets
  | 0 => by simp [Core.upTo, Core.sets]
  | 1 => fun _ h => h
  | n + 2 => by
    intro s hs
    simp only [Core.upTo, Core.sets, List.mem_append] at hs
    rcases hs with h | h
    · exact h
    · exact upTo_sets p (n + 1) s h

theorem upTo_untagged {p : Core} (hp : p.Untagged) : ∀ (n : Nat), (p.upTo n).Untagged
  | 0 => trivial
  | 1 => hp
  | n + 2 => ⟨hp, upTo_untagged hp (n + 1)⟩

theorem count_sets (p : Core) (lo : Nat) (hi : Option Nat) : ∀ s ∈ (Core.count p lo hi).sets, s ∈ p.sets := by
  intro s hs
  cases hi with
  | some hi =>
    simp only [Core.count] at hs
    split at hs
    · exact copies_sets p lo s hs
    · split at hs
      · exact upTo_sets p _ s hs
      · simp only [Core.sets, List.mem_append] at hs
        rcases hs with h | h
        · exact copies_sets p lo s h
        · exact upTo_sets p _ s h
  | none =>
    simp only [Core.count] at hs
    split at hs
    · exact hs
    · simp only [Core.sets, List.mem_append] at hs
      rcases hs with h | h
      · exact copies_sets p lo s h
      · exact h

theorem count_untagged {p : Core} (hp : p.Untagged) (lo : Nat) (hi : Option Nat) : (Core.count p lo hi).Untagged := by
  cases hi with
  | some hi =>
    simp only [Core.count]
    split
    · exact copies_untagged hp lo
    · split
      · exact upTo_untagged hp _
      · exact ⟨copies_untagged hp lo, upTo_untagged hp _⟩
  | none =>
    simp only [Core.count]
    split
    · exact hp
    · exact ⟨copies_untagged hp lo, hp⟩

theorem seqs_sets : ∀ (cs : List Core), ∀ s ∈ (Core.seqs cs).sets, ∃ c ∈ cs, s ∈ c.sets
  | [] => by simp [Core.seqs, Core.sets]
  | [c] => fun s h => ⟨c, List.mem_singleton_self c, h⟩
  | c :: d :: r => by
    intro s hs
    simp only [Core.seqs, Core.sets, List.mem_append] at hs
    rcases hs with h | h
    · exact ⟨c, List.mem_cons_self, h⟩
    · obtain ⟨c', hc', h'⟩ := seqs_sets (d :: r) s h
      exact ⟨c', List.mem_cons_of_mem _ hc', h'⟩

theorem alts_sets : ∀ (cs : List Core), ∀ s ∈ (Core.alts cs).sets, ∃ c ∈ cs, s ∈ c.sets
  | [] => by simp [Core.alts, Core.sets]
  | [c] => fun s h => ⟨c, List.mem_singleton_self c, h⟩
  | c :: d :: r => by
    intro s hs
    simp only [Core.alts, Core.sets, List.mem_append] at hs
    rcases hs with h | h
    · exact ⟨c, List.mem_cons_self, h⟩
    · obtain ⟨c', hc', h'⟩ := alts_sets (d :: r) s h
      exact ⟨c', List.mem_cons_of_mem _ hc', h'⟩

theorem seqs_tagList : ∀ (cs : List Core), (Core.seqs cs).tagList = cs.flatMap Core.tagList
  | [] => rfl
  | [c] => by simp [Core.seqs]
  | c :: d :: r => by simp only [Core.seqs, Core.tagList, seqs_tagList (d :: r), List.flatMap_cons]

theorem alts_tagList : ∀ (cs : List Core), (Core.alts cs).tagList = cs.flatMap Core.tagList
  | [] => rfl
  | [c] => by simp [Core.alts]
  | c :: d :: r => by simp only [Core.alts, Core.tagList, alts_tagList (d :: r), List.flatMap_cons]

theorem seqs_stars : ∀ (cs : List Core), (∀ c ∈ cs, c.StarsUntagged) → (Core.seqs cs).StarsUntagged
  | [], _ => trivial
  | [c], h => h c (List.mem_singleton_self c)
  | c :: d :: r, h => ⟨h c List.mem_cons_self, seqs_stars (d :: r) fun x hx => h x (List.mem_cons_of_mem _ hx)⟩

theorem alts_stars : ∀ (cs : List Core), (∀ c ∈ cs, c.StarsUntagged) → (Core.alts cs).StarsUntagged
  | [], _ => trivial
  | [c], h => h c (List.mem_singleton_self c)
  | c :: d :: r, h => ⟨h c List.mem_cons_self, alts_stars (d :: r) fun x hx => h x (List.mem_cons_of_mem _ hx)⟩

/-! ## What loading keeps in the definitions -/

/-- A named pattern as loading stores it: its core well-formed, its tags `0 … caps − 1`, none without a tag. -/
structure PatEntry.Ok (P : PatEntry) : Prop where
  sets : P.core.SetsOk
  nonempty : P.core.SetsNonempty
  stars : P.core.StarsUntagged
  nodup : P.core.tagList.Nodup
  lt : ∀ k ∈ P.core.tagList, k < P.facts.caps
  caps0 : P.facts.tagged = false → P.facts.caps = 0
  /-- Its longest text bounds what it accepts. -/
  longest : Within P.facts.longest P.core
  /-- Without captures or conditions, nothing to check after a match. -/
  checks0 : P.facts.tagged = false → P.checks = []
  /-- Every capture range it checks is on a capture of at most `maxDigits` characters. -/
  ranges : ∀ k lo hi, PostCheck.range k lo hi ∈ P.checks → ∃ a, TagSub k a P.core ∧ Within (some maxDigits) a
  /-- Its length-first bound bounds every reading whose spans its checks vouch for. -/
  bound : WithinB (JOf P.checks) P.facts.bound P.core

def Entry.Ok : Entry → Prop
  | .cls s => s.Ok ∧ s ≠ []
  | .pat P => P.Ok
  | .fn F => F.body.Inlinable F.params

/-- The definitions loaded so far: each name once, every class and named pattern well-formed. -/
structure EnvOk (env : Env) : Prop where
  nodup : (env.map (·.1)).Nodup
  ok : ∀ ne ∈ env, ne.2.Ok

theorem mem_of_lookup {α β : Type} [BEq α] [LawfulBEq α] : ∀ {l : List (α × β)} {a : α} {b : β},
    l.lookup a = some b → (a, b) ∈ l
  | [], _, _, h => by cases h
  | (a', b') :: l, a, b, h => by
    simp only [List.lookup_cons] at h
    split at h
    · next he =>
      cases h
      have : a = a' := by simpa using he
      subst this
      exact List.mem_cons_self
    · exact List.mem_cons_of_mem _ (mem_of_lookup h)

theorem EnvOk.lookup {env : Env} (h : EnvOk env) {n : String} {e : Entry} (he : env.lookup n = some e) : e.Ok :=
  h.ok _ (mem_of_lookup he)

theorem EnvOk.class {env : Env} (h : EnvOk env) {n : String} {s : CharSet} (hs : env.class? n = some s) : s.Ok := by
  unfold Env.class? at hs
  split at hs
  · next hb => cases hs; exact builtinClass_ok hb
  · split at hs
    · next hl => cases hs; exact (h.lookup hl).1
    · cases hs

theorem EnvOk.class_ne_nil {env : Env} (h : EnvOk env) {n : String} {s : CharSet} (hs : env.class? n = some s) : s ≠ [] := by
  unfold Env.class? at hs
  split at hs
  · next hb => cases hs; exact builtinClass_ne_nil hb
  · split at hs
    · next hl => cases hs; exact (h.lookup hl).2
    · cases hs

/-! ## Expanding a well-scoped pattern -/

/-- What expanding `p` with tags from `k` gives: a well-formed core, tags `k … next − 1`, each once. -/
structure ExpOk (env : Env) (fuel k : Nat) (p : Pat) : Prop where
  sets : (expand env fuel k p).core.SetsOk
  nonempty : (expand env fuel k p).core.SetsNonempty
  stars : (expand env fuel k p).core.StarsUntagged
  nodup : (expand env fuel k p).core.tagList.Nodup
  range : ∀ t ∈ (expand env fuel k p).core.tagList, k ≤ t ∧ t < (expand env fuel k p).next
  next : (expand env fuel k p).next = k + (patFacts env p).caps
  caps0 : (patFacts env p).tagged = false → (patFacts env p).caps = 0

theorem ExpOk.untagged {env : Env} {fuel k : Nat} {p : Pat} (h : ExpOk env fuel k p)
    (ht : (patFacts env p).tagged = false) : (expand env fuel k p).core.Untagged := by
  rw [untagged_iff]
  apply List.eq_nil_iff_forall_not_mem.mpr
  intro t ht'
  have := h.range t ht'
  have := h.next
  have := h.caps0 ht
  omega

/-- A core without tags, expanded with no tag. -/
theorem expOk_of_untagged {env : Env} {fuel k : Nat} {p : Pat} (hu : (expand env fuel k p).core.Untagged)
    (hs : (expand env fuel k p).core.SetsOk) (hne : (expand env fuel k p).core.SetsNonempty)
    (hn : (expand env fuel k p).next = k) (hc : (patFacts env p).caps = 0) : ExpOk env fuel k p := by
  have ht := (untagged_iff _).mp hu
  refine ⟨hs, hne, starsUntagged_of_untagged hu, ?_, ?_, ?_, fun _ => hc⟩
  · rw [ht]; exact List.nodup_nil
  · rw [ht]; intro t h; cases h
  · rw [hn, hc]; rfl

abbrev ExpAcc := List Core × List PostCheck × List CapInfo × Nat

/-- One step of expanding a sequence or alternatives. -/
def expandStep (env : Env) (fuel : Nat) {ps : List Pat} (acc : ExpAcc) (q : {p // p ∈ ps}) : ExpAcc :=
  let x := expand env fuel acc.2.2.2 q.1
  (acc.1 ++ [x.core], acc.2.1 ++ x.checks, acc.2.2.1 ++ x.caps, x.next)

theorem expand_seq (env : Env) (fuel k : Nat) (ps : List Pat) :
    expand env fuel k (.seq ps) =
      let r := ps.attach.foldl (expandStep env fuel) ([], [], [], k)
      ⟨Core.seqs r.1, r.2.1, r.2.2.1, r.2.2.2⟩ := by
  rw [expand]; rfl

theorem expand_alt (env : Env) (fuel k : Nat) (ps : List Pat) :
    expand env fuel k (.alt ps) =
      let r := ps.attach.foldl (expandStep env fuel) ([], [], [], k)
      ⟨Core.alts r.1, r.2.1, r.2.2.1, r.2.2.2⟩ := by
  rw [expand]; rfl

theorem patFacts_seq (env : Env) (ps : List Pat) : patFacts env (.seq ps) = seqFacts (ps.map (patFacts env)) := by
  rw [patFacts]; congr 1; simp

theorem patFacts_alt (env : Env) (ps : List Pat) : patFacts env (.alt ps) = altFacts (ps.map (patFacts env)) := by
  rw [patFacts]; congr 1; simp

theorem foldl_caps (g : PatFacts → PatFacts → PatFacts)
    (hg : ∀ a f, (g a f).caps = a.caps + f.caps ∧ (g a f).tagged = (a.tagged || f.tagged)) :
    ∀ (fs : List PatFacts) (a : PatFacts),
      (fs.foldl g a).caps = a.caps + (fs.map (·.caps)).sum ∧ (fs.foldl g a).tagged = (a.tagged || fs.any (·.tagged))
  | [], a => by simp
  | f :: fs, a => by
    obtain ⟨h1, h2⟩ := foldl_caps g hg fs (g a f)
    simp only [List.foldl_cons, List.map_cons, List.sum_cons, List.any_cons, h1, h2, (hg a f).1, (hg a f).2]
    constructor
    · omega
    · cases a.tagged <;> rfl

theorem seqFacts_caps (fs : List PatFacts) :
    (seqFacts fs).caps = (fs.map (·.caps)).sum ∧ (seqFacts fs).tagged = fs.any (·.tagged) := by
  unfold seqFacts
  refine ⟨?_, ?_⟩
  · rw [(foldl_caps _ ?h fs _).1]; simp [zeroFacts]
    case h => intros; exact ⟨rfl, rfl⟩
  · rw [(foldl_caps _ ?h' fs _).2]; simp [zeroFacts]
    case h' => intros; exact ⟨rfl, rfl⟩

theorem altFacts_caps (fs : List PatFacts) :
    (altFacts fs).caps = (fs.map (·.caps)).sum ∧ (altFacts fs).tagged = fs.any (·.tagged) := by
  cases fs with
  | nil => exact ⟨rfl, rfl⟩
  | cons f fs =>
    unfold altFacts
    simp only [List.map_cons, List.sum_cons, List.any_cons]
    refine ⟨?_, ?_⟩
    · rw [(foldl_caps _ ?h fs _).1]
      case h => intros; exact ⟨rfl, rfl⟩
    · rw [(foldl_caps _ ?h' fs _).2]
      case h' => intros; exact ⟨rfl, rfl⟩

/-- The state of the loop over a sequence's parts: the cores so far are well-formed, their tags `k … next − 1`. -/
structure FoldInv (k : Nat) (acc : ExpAcc) : Prop where
  ok : ∀ c ∈ acc.1, c.SetsOk ∧ c.SetsNonempty ∧ c.StarsUntagged
  nodup : (acc.1.flatMap Core.tagList).Nodup
  range : ∀ t ∈ acc.1.flatMap Core.tagList, k ≤ t ∧ t < acc.2.2.2
  le : k ≤ acc.2.2.2

theorem fold_ok (env : Env) (fuel k : Nat) {ps : List Pat} :
    ∀ (l : List {p // p ∈ ps}) (acc : ExpAcc), (∀ q ∈ l, ∀ k, ExpOk env fuel k q.1) → FoldInv k acc →
      FoldInv k (l.foldl (expandStep env fuel) acc) ∧
      (l.foldl (expandStep env fuel) acc).2.2.2 = acc.2.2.2 + (l.map fun q => (patFacts env q.1).caps).sum
  | [], acc, _, hi => ⟨hi, by simp⟩
  | q :: l, acc, hl, hi => by
    have hq := hl q List.mem_cons_self acc.2.2.2
    have hi' : FoldInv k (expandStep env fuel acc q) := by
      dsimp only [expandStep]
      refine ⟨fun c hc => ?_, ?_, fun t ht => ?_, ?_⟩
      · rcases List.mem_append.mp hc with h | h
        · exact hi.ok c h
        · simp only [List.mem_singleton] at h; subst h; exact ⟨hq.sets, hq.nonempty, hq.stars⟩
      · simp only [List.flatMap_append, List.flatMap_singleton]
        refine List.nodup_append.mpr ⟨hi.nodup, hq.nodup, fun a ha b hb hab => ?_⟩
        have := hi.range a ha
        have := hq.range b hb
        omega
      · simp only [List.flatMap_append, List.flatMap_singleton, List.mem_append] at ht
        have := hq.next
        dsimp only
        rcases ht with h | h
        · have := hi.range t h; omega
        · have := hq.range t h; have := hi.le; omega
      · have := hq.next; have := hi.le; dsimp only; omega
    obtain ⟨h1, h2⟩ := fold_ok env fuel k l (expandStep env fuel acc q) (fun q' h' => hl q' (List.mem_cons_of_mem _ h')) hi'
    refine ⟨h1, ?_⟩
    rw [List.foldl_cons, h2]
    simp only [expandStep, hq.next, List.map_cons, List.sum_cons]
    omega

/-- The parts of a sequence or alternatives, expanded one after the other. -/
theorem fold_parts (env : Env) (fuel k : Nat) (ps : List Pat) (h : ∀ p ∈ ps, ∀ k, ExpOk env fuel k p) :
    FoldInv k (ps.attach.foldl (expandStep env fuel) ([], [], [], k)) ∧
    (ps.attach.foldl (expandStep env fuel) ([], [], [], k)).2.2.2 = k + (ps.map fun p => (patFacts env p).caps).sum := by
  obtain ⟨h1, h2⟩ := fold_ok env fuel k ps.attach ([], [], [], k) (fun q _ => h q.1 q.2)
    ⟨fun _ h => (by cases h), List.nodup_nil, fun _ h => (by cases h), Nat.le_refl _⟩
  refine ⟨h1, ?_⟩
  rw [h2]
  simp

theorem caps0_parts (env : Env) (ps : List Pat) (h : ∀ p ∈ ps, (patFacts env p).tagged = false → (patFacts env p).caps = 0)
    (ht : (ps.map (patFacts env)).any (·.tagged) = false) : ((ps.map (patFacts env)).map (·.caps)).sum = 0 := by
  simp only [List.any_eq_false, List.mem_map, Bool.not_eq_true] at ht
  simp only [List.map_map]
  apply List.sum_eq_zero_iff_forall_eq_nat.mpr
  intro x hx
  obtain ⟨p, hp, rfl⟩ := List.mem_map.mp hx
  exact h p hp (ht _ ⟨p, hp, rfl⟩)

/--
**Expanding a pattern that passed step 3** gives a core with every set well
formed, no tag inside a repetition, and the tags `k … next − 1`, each once;
`next − k` is the pattern's count of captures and markers, none in a
repetition.
-/
theorem expand_ok (env : Env) (fuel : Nat) (henv : EnvOk env) {rep : Bool} {p : Pat} (hwf : PatWF env rep p) :
    (rep = true → (patFacts env p).tagged = false) ∧ ∀ k, ExpOk env fuel k p := by
  induction hwf with
  | lit =>
    refine ⟨fun _ => (by rw [patFacts]), fun k => expOk_of_untagged ?_ ?_ ?_ ?_ ?_⟩
    · rw [expand]; exact lit_untagged _
    · rw [expand]; exact lit_sets _
    · rw [expand]; exact lit_nonempty _
    · rw [expand]
    · rw [patFacts]
  | range h =>
    refine ⟨fun _ => (by rw [patFacts]; rfl), fun k => expOk_of_untagged ?_ ?_ ?_ ?_ ?_⟩
    · rw [expand]; trivial
    · rw [expand]; intro s hs; simp only [Core.sets, List.mem_singleton] at hs; subst hs; exact rangeSet_ok h
    · rw [expand]; intro s hs; simp only [Core.sets, List.mem_singleton] at hs; subst hs
      exact charSet_mem_of_ok_ne_nil (rangeSet_ok h) (rangeSet_ne_nil h)
    · rw [expand]
    · rw [patFacts]; rfl
  | cls h =>
    refine ⟨fun _ => (by rw [patFacts, h]; rfl), fun k => expOk_of_untagged ?_ ?_ ?_ ?_ ?_⟩
    · rw [expand, h]; trivial
    · rw [expand, h]; intro s hs; simp only [Core.sets, List.mem_singleton] at hs; subst hs; exact henv.class h
    · rw [expand, h]; intro s hs; simp only [Core.sets, List.mem_singleton] at hs; subst hs
      exact charSet_mem_of_ok_ne_nil (henv.class h) (henv.class_ne_nil h)
    · rw [expand, h]
    · rw [patFacts, h]; rfl
  | @pat rep n P hc hl hrep =>
    have hP : P.Ok := henv.lookup hl
    have hf : patFacts env (.name n) = { P.facts with depth := P.facts.depth + 1 } := by rw [patFacts, hc, hl]
    have he : ∀ k, expand env fuel k (.name n) = ⟨P.core.shift k, P.checks.map (·.shift k), [], k + P.facts.caps⟩ := by
      intro k; rw [expand, hc, hl]
    refine ⟨fun h => (by rw [hf]; exact hrep h), fun k => ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_⟩⟩
    · rw [he]; intro s hs; rw [shift_sets] at hs; exact hP.sets s hs
    · rw [he]; intro s hs; rw [shift_sets] at hs; exact hP.nonempty s hs
    · rw [he]; exact (shift_starsUntagged k _).mpr hP.stars
    · rw [he, shift_tagList]; exact hP.nodup.map (· + k) (fun a b h e => h (by omega))
    · rw [he, shift_tagList]; intro t ht
      obtain ⟨a, ha, rfl⟩ := List.mem_map.mp ht
      have := hP.lt a ha
      simp only; omega
    · rw [he, hf]
    · rw [hf]; exact hP.caps0
  | @group _ p _ ih =>
    obtain ⟨ih1, ih2⟩ := ih
    have hf : patFacts env (.group p) = { patFacts env p with depth := (patFacts env p).depth + 1 } := by
      rw [patFacts]
    have he : ∀ k, expand env fuel k (.group p) = expand env fuel k p := fun k => by rw [expand]
    refine ⟨fun h => (by rw [hf]; exact ih1 h), fun k => ?_⟩
    have := ih2 k
    refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_⟩ <;> simp only [he, hf]
    · exact this.sets
    · exact this.nonempty
    · exact this.stars
    · exact this.nodup
    · exact this.range
    · exact this.next
    · exact this.caps0
  | @opt _ p _ ih =>
    obtain ⟨ih1, ih2⟩ := ih
    have hf : (patFacts env (.opt p)).caps = (patFacts env p).caps ∧
        (patFacts env (.opt p)).tagged = (patFacts env p).tagged := by rw [patFacts]; exact ⟨rfl, rfl⟩
    have he : ∀ k, (expand env fuel k (.opt p)).core = .opt (expand env fuel k p).core ∧
        (expand env fuel k (.opt p)).next = (expand env fuel k p).next := fun k => by rw [expand]; exact ⟨rfl, rfl⟩
    refine ⟨fun h => (by rw [hf.2]; exact ih1 h), fun k => ?_⟩
    have := ih2 k
    refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_⟩ <;> simp only [(he k).1, (he k).2, hf.1, hf.2]
    · exact this.sets
    · exact this.nonempty
    · exact this.stars
    · exact this.nodup
    · exact this.range
    · exact this.next
    · exact this.caps0
  | @star _ p _ ih =>
    obtain ⟨ih1, ih2⟩ := ih
    have ht := ih1 rfl
    have hf : (patFacts env (.star p)).caps = (patFacts env p).caps ∧
        (patFacts env (.star p)).tagged = (patFacts env p).tagged := by rw [patFacts]; exact ⟨rfl, rfl⟩
    refine ⟨fun _ => (by rw [hf.2]; exact ht), fun k => ?_⟩
    have := ih2 k
    have hu := this.untagged ht
    refine expOk_of_untagged ?_ ?_ ?_ ?_ ?_
    · rw [expand]; exact hu
    · rw [expand]; exact this.sets
    · rw [expand]; exact this.nonempty
    · rw [expand]; simp only; rw [this.next, this.caps0 ht]; rfl
    · rw [hf.1]; exact this.caps0 ht
  | @count _ p lo hi _ _ ih =>
    obtain ⟨ih1, ih2⟩ := ih
    have ht := ih1 rfl
    have h0 := (ih2 0).caps0 ht
    have hfacts : (patFacts env (.count p lo hi)).tagged = false ∧ (patFacts env (.count p lo hi)).caps = 0 := by
      cases hi <;> rw [patFacts] <;> simp [h0, ht]
    refine ⟨fun _ => hfacts.1, fun k => ?_⟩
    have := ih2 k
    have hu := this.untagged ht
    refine expOk_of_untagged ?_ ?_ ?_ ?_ hfacts.2
    · rw [expand]; exact count_untagged hu lo hi
    · rw [expand]; intro s hs; exact this.sets s (count_sets _ lo hi s hs)
    · rw [expand]; intro s hs; exact this.nonempty s (count_sets _ lo hi s hs)
    · rw [expand]; simp only; rw [this.next, h0]; rfl
  | @cap x p r _ ih =>
    obtain ⟨_, ih2⟩ := ih
    have hf : (patFacts env (.cap x p r)).caps = (patFacts env p).caps + 1 ∧
        (patFacts env (.cap x p r)).tagged = true := by
      rcases r with _ | ⟨lo, hi⟩ <;> rw [patFacts] <;> exact ⟨rfl, rfl⟩
    refine ⟨fun h => (by cases h), fun k => ?_⟩
    have := ih2 (k + 1)
    have he : (expand env fuel k (.cap x p r)).core = .tag k (expand env fuel (k + 1) p).core ∧
        (expand env fuel k (.cap x p r)).next = (expand env fuel (k + 1) p).next := by
      rcases r with _ | ⟨lo, hi⟩ <;> rw [expand] <;> exact ⟨rfl, rfl⟩
    refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_⟩
    · rw [he.1]; exact this.sets
    · rw [he.1]; exact this.nonempty
    · rw [he.1]; exact this.stars
    · rw [he.1]
      refine List.nodup_cons.mpr ⟨fun h => ?_, this.nodup⟩
      have := this.range k h; omega
    · rw [he.1, he.2]; intro t ht
      rcases List.mem_cons.mp ht with rfl | h
      · have := this.next; omega
      · have := this.range t h; omega
    · rw [he.2, this.next, hf.1]; omega
    · rw [hf.2]; intro h; cases h
  | @seq rep ps _ ih =>
    have hih := fun p hp => (ih p hp).2
    have hfc := seqFacts_caps (ps.map (patFacts env))
    rw [← patFacts_seq] at hfc
    refine ⟨fun h => ?_, fun k => ?_⟩
    · rw [hfc.2]
      simp only [List.any_eq_false, List.mem_map, Bool.not_eq_true]
      rintro _ ⟨p, hp, rfl⟩; exact (ih p hp).1 h
    · obtain ⟨hinv, hnext⟩ := fold_parts env fuel k ps hih
      refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_⟩ <;> try (rw [expand_seq]; dsimp only)
      · intro s hs
        obtain ⟨c, hc, hs⟩ := seqs_sets _ s hs
        exact (hinv.ok c hc).1 s hs
      · intro s hs
        obtain ⟨c, hc, hs⟩ := seqs_sets _ s hs
        exact (hinv.ok c hc).2.1 s hs
      · exact seqs_stars _ fun c hc => (hinv.ok c hc).2.2
      · rw [seqs_tagList]; exact hinv.nodup
      · rw [seqs_tagList]; exact hinv.range
      · rw [hnext, hfc.1, List.map_map]; rfl
      · intro ht; rw [hfc.1]; rw [hfc.2] at ht
        exact caps0_parts env ps (fun p hp => ((hih p hp) 0).caps0) ht
  | @alt rep ps _ ih =>
    have hih := fun p hp => (ih p hp).2
    have hfc := altFacts_caps (ps.map (patFacts env))
    rw [← patFacts_alt] at hfc
    refine ⟨fun h => ?_, fun k => ?_⟩
    · rw [hfc.2]
      simp only [List.any_eq_false, List.mem_map, Bool.not_eq_true]
      rintro _ ⟨p, hp, rfl⟩; exact (ih p hp).1 h
    · obtain ⟨hinv, hnext⟩ := fold_parts env fuel k ps hih
      refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_⟩ <;> try (rw [expand_alt]; dsimp only)
      · intro s hs
        obtain ⟨c, hc, hs⟩ := alts_sets _ s hs
        exact (hinv.ok c hc).1 s hs
      · intro s hs
        obtain ⟨c, hc, hs⟩ := alts_sets _ s hs
        exact (hinv.ok c hc).2.1 s hs
      · exact alts_stars _ fun c hc => (hinv.ok c hc).2.2
      · rw [alts_tagList]; exact hinv.nodup
      · rw [alts_tagList]; exact hinv.range
      · rw [hnext, hfc.1, List.map_map]; rfl
      · intro ht; rw [hfc.1]; rw [hfc.2] at ht
        exact caps0_parts env ps (fun p hp => ((hih p hp) 0).caps0) ht

/-! ## The longest text, and the captures a range is checked on -/

theorem forM_ok {α : Type} (f : α → Load Unit) : ∀ (l : List α), l.forM f = .ok () → ∀ x ∈ l, f x = .ok ()
  | [], _, _, hx => by cases hx
  | a :: l, h, x, hx => by
    simp only [List.forM_eq_forM, List.forM_cons] at h
    obtain ⟨u, h1, h2⟩ := bind_ok h
    rcases List.mem_cons.mp hx with rfl | hx
    · cases u; exact h1
    · exact forM_ok f l h2 x hx

/-- Two lists paired element by element. -/
inductive Pairs {α β : Type} (R : α → β → Prop) : List α → List β → Prop
  | nil : Pairs R [] []
  | cons {a : α} {b : β} {as : List α} {bs : List β} : R a b → Pairs R as bs → Pairs R (a :: as) (b :: bs)

theorem Pairs.mem {α β : Type} {R : α → β → Prop} {as : List α} {bs : List β} (h : Pairs R as bs) :
    ∀ a ∈ as, ∃ b ∈ bs, R a b := by
  induction h with
  | nil => intro a ha; cases ha
  | cons hab _ ih =>
    intro a' ha'
    rcases List.mem_cons.mp ha' with rfl | ha'
    · exact ⟨_, List.mem_cons_self, hab⟩
    · obtain ⟨b, hb, h⟩ := ih a' ha'; exact ⟨b, List.mem_cons_of_mem _ hb, h⟩

/-- The parts of a sequence or alternatives as expanded: one per part, each the part expanded from some tag. -/
theorem fold_expanded (env : Env) (fuel : Nat) {ps : List Pat} :
    ∀ (l : List {p // p ∈ ps}) (acc : ExpAcc), ∃ xs : List Expanded,
      Pairs (fun x (q : {p // p ∈ ps}) => ∃ k, x = expand env fuel k q.1) xs l ∧
      (l.foldl (expandStep env fuel) acc).1 = acc.1 ++ xs.map (·.core) ∧
      (l.foldl (expandStep env fuel) acc).2.1 = acc.2.1 ++ xs.flatMap (·.checks)
  | [], acc => ⟨[], .nil, by simp, by simp⟩
  | q :: l, acc => by
    obtain ⟨xs, hp, h1, h2⟩ := fold_expanded env fuel l (expandStep env fuel acc q)
    refine ⟨expand env fuel acc.2.2.2 q.1 :: xs, .cons ⟨_, rfl⟩ hp, ?_, ?_⟩
    · rw [List.foldl_cons, h1]; simp [expandStep]
    · rw [List.foldl_cons, h2]; simp [expandStep]

/-- A sequence's or alternatives' parts, expanded: the cores and checks of the parts, each expanded from some tag. -/
theorem expand_parts (env : Env) (fuel k : Nat) (ps : List Pat) :
    ∃ xs : List Expanded, Pairs (fun x p => ∃ k, x = expand env fuel k p) xs ps ∧
      (ps.attach.foldl (expandStep env fuel) ([], [], [], k)).1 = xs.map (·.core) ∧
      (ps.attach.foldl (expandStep env fuel) ([], [], [], k)).2.1 = xs.flatMap (·.checks) := by
  obtain ⟨xs, hp, h1, h2⟩ := fold_expanded env fuel ps.attach ([], [], [], k)
  refine ⟨xs, ?_, by simpa using h1, by simpa using h2⟩
  suffices ∀ (l : List {p // p ∈ ps}) (xs : List Expanded),
      Pairs (fun x (q : {p // p ∈ ps}) => ∃ k, x = expand env fuel k q.1) xs l →
      Pairs (fun x p => ∃ k, x = expand env fuel k p) xs (l.map (·.1)) by
    simpa using this ps.attach xs hp
  intro l xs hp
  induction hp with
  | nil => exact .nil
  | cons h _ ih => exact .cons h ih

theorem foldl_proj {β : Type} (g : PatFacts → PatFacts → PatFacts) (π : PatFacts → β) (op : β → β → β)
    (hg : ∀ a f, π (g a f) = op (π a) (π f)) :
    ∀ (fs : List PatFacts) (a : PatFacts), π (fs.foldl g a) = (fs.map π).foldl op (π a)
  | [], _ => rfl
  | f :: fs, a => by simp only [List.foldl_cons, List.map_cons]; rw [foldl_proj g π op hg fs, hg]

theorem seqFacts_longest (fs : List PatFacts) :
    (seqFacts fs).longest = (fs.map (·.longest)).foldl addO (some 0) := by
  unfold seqFacts; rw [foldl_proj _ (·.longest) addO (fun _ _ => rfl)]; rfl

theorem altFacts_longest (f : PatFacts) (fs : List PatFacts) :
    (altFacts (f :: fs)).longest = (fs.map (·.longest)).foldl maxO f.longest := by
  unfold altFacts; rw [foldl_proj _ (·.longest) maxO (fun _ _ => rfl)]

theorem allWithin_parts {env : Env} {fuel : Nat} {ps : List Pat} {xs : List Expanded}
    (hp : Pairs (fun x p => ∃ k, x = expand env fuel k p) xs ps)
    (ih : ∀ p ∈ ps, ∀ k, Within (patFacts env p).longest (expand env fuel k p).core) :
    AllWithin (ps.map fun p => (patFacts env p).longest) (xs.map (·.core)) := by
  induction hp with
  | nil => exact .nil
  | cons hx _ ihp =>
    obtain ⟨k', rfl⟩ := hx
    exact .cons (ih _ List.mem_cons_self k') (ihp fun p hp => ih p (List.mem_cons_of_mem _ hp))

/--
**The longest text is sound**: every text the expanded pattern accepts has
at most `(patFacts env p).longest` characters, for a pattern that passed
step 3 and named patterns stored by loading.
-/
theorem expand_longest (env : Env) (fuel : Nat) (henv : EnvOk env) {rep : Bool} {p : Pat} (hwf : PatWF env rep p) :
    ∀ k, Within (patFacts env p).longest (expand env fuel k p).core := by
  induction hwf with
  | @lit _ s =>
    intro k; rw [patFacts, expand]
    have := within_lit s.toList; rwa [String.length_toList] at this
  | range => intro k; rw [patFacts, expand]; exact within_sym _ _
  | cls h => intro k; rw [patFacts, expand, h]; exact within_sym _ _
  | @pat _ n P hc hl _ =>
    intro k
    have hP : P.Ok := henv.lookup hl
    rw [patFacts, hc, expand, hc]; simp only [hl]
    exact within_shift hP.longest k
  | group _ ih => intro k; rw [patFacts, expand]; exact ih k
  | opt _ ih => intro k; rw [patFacts, expand]; exact within_opt (ih k)
  | star _ ih => intro k; rw [patFacts, expand]; exact within_star (ih k)
  | @count _ p lo hi _ hord ih =>
    intro k
    cases hi with
    | some hi =>
      rw [patFacts, expand]
      exact within_count_some (ih k) (by simpa using hord)
    | none => rw [patFacts, expand]; exact within_count_none (ih k) lo
  | @cap x p r _ ih =>
    intro k
    rcases r with _ | ⟨lo, hi⟩ <;> rw [patFacts, expand] <;> exact within_tag (ih (k + 1))
  | @seq _ ps _ ih =>
    intro k
    obtain ⟨xs, hp, h1, -⟩ := expand_parts env fuel k ps
    rw [patFacts_seq, seqFacts_longest, expand_seq]
    dsimp only
    rw [h1, List.map_map]
    exact within_seqs (allWithin_parts hp ih)
  | @alt _ ps _ ih =>
    intro k
    obtain ⟨xs, hp, h1, -⟩ := expand_parts env fuel k ps
    rw [patFacts_alt, expand_alt]
    dsimp only
    rw [h1]
    clear h1
    cases hp with
    | nil => exact within_eps
    | cons hx hp =>
      obtain ⟨k', rfl⟩ := hx
      rw [List.map_cons, altFacts_longest, List.map_cons, List.map_map]
      exact within_alts (ih _ List.mem_cons_self k')
        (allWithin_parts hp fun p hp => ih p (List.mem_cons_of_mem _ hp))

theorem TagSub.seqs {k : Nat} {a c : Core} (h : TagSub k a c) : ∀ {cs : List Core}, c ∈ cs → TagSub k a (Core.seqs cs)
  | [], hc => by cases hc
  | [c'], hc => by rw [List.mem_singleton] at hc; subst hc; exact h
  | c' :: c'' :: cs, hc => by
    change TagSub k a (.seq c' (Core.seqs (c'' :: cs)))
    rcases List.mem_cons.mp hc with rfl | hc
    · exact .seqL h
    · exact .seqR (TagSub.seqs h hc)

theorem TagSub.alts {k : Nat} {a c : Core} (h : TagSub k a c) : ∀ {cs : List Core}, c ∈ cs → TagSub k a (Core.alts cs)
  | [], hc => by cases hc
  | [c'], hc => by rw [List.mem_singleton] at hc; subst hc; exact h
  | c' :: c'' :: cs, hc => by
    change TagSub k a (.alt c' (Core.alts (c'' :: cs)))
    rcases List.mem_cons.mp hc with rfl | hc
    · exact .altL h
    · exact .altR (TagSub.alts h hc)

theorem flatMap_checks_nil {env : Env} {fuel : Nat} {ps : List Pat} {xs : List Expanded}
    (hp : Pairs (fun x p => ∃ k, x = expand env fuel k p) xs ps)
    (ih : ∀ p ∈ ps, ∀ k, (expand env fuel k p).checks = []) : xs.flatMap (·.checks) = [] := by
  rw [List.flatMap_eq_nil_iff]
  intro x hx
  obtain ⟨p, hp, k, rfl⟩ := hp.mem x hx
  exact ih p hp k

/-- A pattern without captures or conditions, nor named patterns with them, has nothing to check after a match. -/
theorem expand_checks_nil (env : Env) (fuel : Nat) (henv : EnvOk env) {rep : Bool} {p : Pat} (hwf : PatWF env rep p) :
    (patFacts env p).tagged = false → ∀ k, (expand env fuel k p).checks = [] := by
  induction hwf with
  | lit | range => intro _ k; rw [expand]
  | cls h => intro _ k; rw [expand, h]
  | @pat _ n P hc hl _ =>
    intro ht k
    have hP : P.Ok := henv.lookup hl
    rw [patFacts, hc] at ht; simp only [hl] at ht
    rw [expand, hc]; simp only [hl, hP.checks0 ht, List.map_nil]
  | group _ ih => intro ht k; rw [patFacts] at ht; rw [expand]; exact ih ht k
  | opt _ ih => intro ht k; rw [patFacts] at ht; rw [expand]; exact ih ht k
  | star _ ih => intro ht k; rw [patFacts] at ht; rw [expand]; exact ih ht k
  | @count _ p lo hi _ _ ih =>
    intro ht k
    have ht' : (patFacts env p).tagged = false := by cases hi <;> rw [patFacts] at ht <;> exact ht
    rw [expand]; exact ih ht' k
  | @cap x p r _ _ => intro ht; rcases r with _ | ⟨lo, hi⟩ <;> rw [patFacts] at ht <;> cases ht
  | @seq _ ps _ ih =>
    intro ht k
    rw [patFacts_seq, (seqFacts_caps _).2] at ht
    obtain ⟨xs, hp, -, h2⟩ := expand_parts env fuel k ps
    rw [expand_seq]; dsimp only; rw [h2]
    refine flatMap_checks_nil hp fun p hp k => ih p hp ?_ k
    simp only [List.any_eq_false, List.mem_map, Bool.not_eq_true] at ht
    exact ht _ ⟨p, hp, rfl⟩
  | @alt _ ps _ ih =>
    intro ht k
    rw [patFacts_alt, (altFacts_caps _).2] at ht
    obtain ⟨xs, hp, -, h2⟩ := expand_parts env fuel k ps
    rw [expand_alt]; dsimp only; rw [h2]
    refine flatMap_checks_nil hp fun p hp k => ih p hp ?_ k
    simp only [List.any_eq_false, List.mem_map, Bool.not_eq_true] at ht
    exact ht _ ⟨p, hp, rfl⟩

/-- Every range check a part of a sequence or alternatives makes is on a tag of that part. -/
theorem parts_ranges {env : Env} {fuel : Nat} {ps : List Pat} {xs : List Expanded}
    (hp : Pairs (fun x p => ∃ k, x = expand env fuel k p) xs ps)
    (ih : ∀ p ∈ ps, ∀ k k' lo hi, PostCheck.range k' lo hi ∈ (expand env fuel k p).checks →
      ∃ a, TagSub k' a (expand env fuel k p).core ∧ Within (some maxDigits) a)
    {k' : Nat} {lo hi : Int} (hm : PostCheck.range k' lo hi ∈ xs.flatMap (·.checks)) :
    ∃ x ∈ xs, ∃ a, TagSub k' a x.core ∧ Within (some maxDigits) a := by
  obtain ⟨x, hx, hm⟩ := List.mem_flatMap.mp hm
  obtain ⟨p, hp, k, rfl⟩ := hp.mem x hx
  exact ⟨_, hx, ih p hp k k' lo hi hm⟩

/--
**Every capture range is checked on a short capture**: each range check
expanding a pattern makes (its own integer captures', and those of the named
patterns it uses) is on a tag whose body accepts only texts of at most
`maxDigits` characters, given step 4's check of the pattern's own integer
captures (`ownLimits`).
-/
theorem expand_ranges (env : Env) (fuel : Nat) (henv : EnvOk env) {rep : Bool} {p : Pat} (hwf : PatWF env rep p) :
    ownLimits env p = .ok () → ∀ k k' lo hi, PostCheck.range k' lo hi ∈ (expand env fuel k p).checks →
      ∃ a, TagSub k' a (expand env fuel k p).core ∧ Within (some maxDigits) a := by
  induction hwf with
  | lit | range => intro _ k k' lo hi hm; rw [expand] at hm; cases hm
  | cls h => intro _ k k' lo hi hm; rw [expand, h] at hm; cases hm
  | @pat _ n P hc hl _ =>
    intro _ k k' lo hi hm
    have hP : P.Ok := henv.lookup hl
    rw [expand, hc] at hm ⊢; simp only [hl] at hm ⊢
    obtain ⟨c, hcm, he⟩ := List.mem_map.mp hm
    cases c with
    | range j lo' hi' =>
      simp only [PostCheck.shift, PostCheck.range.injEq] at he
      obtain ⟨rfl, rfl, rfl⟩ := he
      obtain ⟨a, hs, hw⟩ := hP.ranges j _ _ hcm
      exact ⟨a.shift k, hs.shift k, within_shift hw k⟩
    | conds => simp [PostCheck.shift] at he
  | group _ ih => intro hol k; rw [ownLimits] at hol; rw [expand]; exact ih hol k
  | opt _ ih =>
    intro hol k k' lo hi hm
    rw [ownLimits] at hol; rw [expand] at hm ⊢
    obtain ⟨a, hs, hw⟩ := ih hol k k' lo hi hm
    exact ⟨a, .opt hs, hw⟩
  | @star _ p hwf' _ =>
    intro _ k k' lo hi hm
    rw [expand] at hm
    rw [expand_checks_nil env fuel henv hwf' ((expand_ok env fuel henv hwf').1 rfl) k] at hm; cases hm
  | @count _ p lo' hi' hwf' _ _ =>
    intro _ k k' lo hi hm
    rw [expand] at hm
    rw [expand_checks_nil env fuel henv hwf' ((expand_ok env fuel henv hwf').1 rfl) k] at hm; cases hm
  | @cap x p r hwf' ih =>
    intro hol k k' lo hi hm
    rw [ownLimits] at hol
    have hcore : (expand env fuel k (.cap x p r)).core = .tag k (expand env fuel (k + 1) p).core := by
      rcases r with _ | ⟨lo, hi⟩ <;> rw [expand]
    rw [hcore]
    rcases r with _ | ⟨elo, ehi⟩
    · simp only [Option.isSome_none, Bool.false_eq_true, ite_false] at hol
      rw [expand] at hm
      simp only [List.append_nil] at hm
      obtain ⟨a, hs, hw⟩ := ih hol (k + 1) k' lo hi hm
      exact ⟨a, .tag hs, hw⟩
    · simp only [Option.isSome_some, ite_true] at hol
      split at hol
      · next n hn =>
        obtain ⟨_, h1, hol⟩ := bind_ok hol
        have hle : n ≤ maxDigits := by unfold check at h1; split at h1 <;> simp_all
        rw [expand] at hm
        rcases List.mem_append.mp hm with hm | hm
        · obtain ⟨a, hs, hw⟩ := ih hol (k + 1) k' lo hi hm
          exact ⟨a, .tag hs, hw⟩
        · have hk : k' = k := by
            split at hm
            · simp only [List.mem_singleton, PostCheck.range.injEq] at hm; exact hm.1
            · cases hm
          subst hk
          exact ⟨_, .here, (Within.mono (fun m hm w hw =>
            expand_longest env fuel henv hwf' (k' + 1) m (hn ▸ hm) w hw)) hle⟩
      · obtain ⟨_, h1, _⟩ := bind_ok hol; cases h1
  | @seq _ ps _ ih =>
    intro hol k k' lo hi hm
    rw [ownLimits] at hol
    have hall := forM_ok _ _ hol
    obtain ⟨xs, hp, h1, h2⟩ := expand_parts env fuel k ps
    rw [expand_seq] at hm ⊢; dsimp only at hm ⊢; rw [h2] at hm; rw [h1]
    obtain ⟨x, hx, a, hs, hw⟩ := parts_ranges hp
      (fun p hp => ih p hp (hall ⟨p, hp⟩ (List.mem_attach _ _))) hm
    exact ⟨a, hs.seqs (List.mem_map_of_mem hx), hw⟩
  | @alt _ ps _ ih =>
    intro hol k k' lo hi hm
    rw [ownLimits] at hol
    have hall := forM_ok _ _ hol
    obtain ⟨xs, hp, h1, h2⟩ := expand_parts env fuel k ps
    rw [expand_alt] at hm ⊢; dsimp only at hm ⊢; rw [h2] at hm; rw [h1]
    obtain ⟨x, hx, a, hs, hw⟩ := parts_ranges hp
      (fun p hp => ih p hp (hall ⟨p, hp⟩ (List.mem_attach _ _))) hm
    exact ⟨a, hs.alts (List.mem_map_of_mem hx), hw⟩

/-! ## The length-first bound -/

theorem seqFacts_bound (fs : List PatFacts) :
    (seqFacts fs).bound = (fs.map (·.bound)).foldl addO (some 0) := by
  unfold seqFacts; rw [foldl_proj _ (·.bound) addO (fun _ _ => rfl)]; rfl

theorem altFacts_bound (f : PatFacts) (fs : List PatFacts) :
    (altFacts (f :: fs)).bound = (fs.map (·.bound)).foldl maxO f.bound := by
  unfold altFacts; rw [foldl_proj _ (·.bound) maxO (fun _ _ => rfl)]

theorem reads_alts : ∀ {cs : List Core} {u : List Ev}, cs ≠ [] → Reads (Core.alts cs) u → ∃ c ∈ cs, Reads c u
  | [], _, h, _ => absurd rfl h
  | [c], _, _, h => ⟨c, List.mem_singleton_self _, h⟩
  | c :: c' :: cs, u, _, h => by
    change Reads (.alt c (Core.alts (c' :: cs))) u at h
    cases h with
    | altL h => exact ⟨c, List.mem_cons_self, h⟩
    | altR h =>
      obtain ⟨d, hd, h⟩ := reads_alts (cs := c' :: cs) (by simp) h
      exact ⟨d, List.mem_cons_of_mem _ hd, h⟩

theorem withinB_seqs {J : Nat → Nat → Nat → Prop} : ∀ {cs : List Core} {ns : List (Option Nat)},
    Pairs (fun c n => WithinB J n c) cs ns → (∀ c ∈ cs, c.StarsUntagged) → (cs.flatMap Core.tagList).Nodup →
    WithinB J (ns.foldl addO (some 0)) (Core.seqs cs)
  | [], [], _, _, _ => withinB_of_within within_eps
  | [c], [n], .cons h .nil, _, _ => by
    cases n with
    | none => exact withinB_none _ _
    | some x => simpa [addO, Core.seqs] using h
  | c :: c' :: cs, n :: n' :: ns, .cons h hs, hst, hnd => by
    change WithinB J _ (.seq c (Core.seqs (c' :: cs)))
    have hnd' : (c.tagList ++ (Core.seqs (c' :: cs)).tagList).Nodup := by
      rw [seqs_tagList]; simpa [List.flatMap_cons] using hnd
    have ih := withinB_seqs hs (fun d hd => hst d (List.mem_cons_of_mem _ hd))
      (by simp only [List.flatMap_cons] at hnd; exact (List.nodup_append.mp hnd).2.1)
    have := withinB_seq h ih (hst c List.mem_cons_self)
      (seqs_stars _ fun d hd => hst d (List.mem_cons_of_mem _ hd)) hnd'
    rw [List.foldl_cons]
    cases n with
    | none =>
      have : ∀ l : List (Option Nat), l.foldl addO none = none := by
        intro l; induction l with
        | nil => rfl
        | cons _ _ ih => exact ih
      rw [show addO (some 0) none = none from rfl, this]; exact withinB_none _ _
    | some x =>
      rw [show addO (some 0) (some x) = some x by simp [addO], foldl_addO_some]
      exact this

theorem withinB_alts {J : Nat → Nat → Nat → Prop} {c : Core} {cs : List Core} {n : Option Nat}
    {ns : List (Option Nat)} (h : WithinB J n c) (hs : Pairs (fun c n => WithinB J n c) cs ns) :
    WithinB J (ns.foldl maxO n) (Core.alts (c :: cs)) := by
  intro m hm u hu hsp
  obtain ⟨d, hd, hdu⟩ := reads_alts (by simp) hu
  have hall := foldl_maxO_le ns n m hm
  rcases List.mem_cons.mp hd with rfl | hd
  · obtain ⟨y, hy, hym⟩ := hall n List.mem_cons_self
    exact Nat.le_trans (h y hy u hdu hsp) hym
  · obtain ⟨x, hx, hxd⟩ := hs.mem d hd
    obtain ⟨y, hy, hym⟩ := hall x (List.mem_cons_of_mem _ hx)
    exact Nat.le_trans (hxd y hy u hdu hsp) hym

theorem pairs_withinB {env : Env} {fuel : Nat} {ps : List Pat} {xs : List Expanded}
    (hp : Pairs (fun x p => ∃ k, x = expand env fuel k p) xs ps)
    (ih : ∀ p ∈ ps, ∀ k, WithinB (JOf (expand env fuel k p).checks) (patFacts env p).bound (expand env fuel k p).core)
    (L : List PostCheck) (hL : ∀ x ∈ xs, ∀ pc ∈ x.checks, pc ∈ L) :
    Pairs (fun c n => WithinB (JOf L) n c) (xs.map (·.core)) (ps.map fun p => (patFacts env p).bound) := by
  induction hp with
  | nil => exact .nil
  | cons hx _ ihp =>
    obtain ⟨k, rfl⟩ := hx
    exact .cons ((ih _ List.mem_cons_self k).mono fun g t n hj => hj.mono (hL _ List.mem_cons_self))
      (ihp (fun p hp => ih p (List.mem_cons_of_mem _ hp)) fun x hx => hL x (List.mem_cons_of_mem _ hx))

/--
**The length-first bound is sound**: every reading of the expanded pattern
in which the spans its checks vouch for hold (the named patterns' own
`len(c) <= n`) has at most `(patFacts env p).bound` characters.
-/
theorem expand_bound (env : Env) (fuel : Nat) (henv : EnvOk env) {rep : Bool} {p : Pat} (hwf : PatWF env rep p) :
    ∀ k, WithinB (JOf (expand env fuel k p).checks) (patFacts env p).bound (expand env fuel k p).core := by
  induction hwf with
  | @lit _ s =>
    intro k; rw [patFacts, expand]
    have := within_lit s.toList; rw [String.length_toList] at this
    exact withinB_of_within this
  | range => intro k; rw [patFacts, expand]; exact withinB_of_within (within_sym _ _)
  | cls h => intro k; rw [patFacts, expand, h]; exact withinB_of_within (within_sym _ _)
  | @pat _ n P hc hl _ =>
    intro k
    have hP : P.Ok := henv.lookup hl
    rw [patFacts, hc, expand, hc]; simp only [hl]
    exact withinB_shift hP.bound k fun g t n' hj => hj.shift k
  | group _ ih => intro k; rw [patFacts, expand]; exact ih k
  | opt _ ih => intro k; rw [patFacts, expand]; exact withinB_opt (ih k)
  | @star _ p hwf' _ =>
    intro k; rw [patFacts, expand]
    exact withinB_of_within (within_star (expand_longest env fuel henv hwf' k))
  | @count _ p lo hi hwf' hord ih =>
    intro k
    cases hi with
    | some hi =>
      rw [patFacts, expand]
      have hu := ((expand_ok env fuel henv hwf').2 k).untagged ((expand_ok env fuel henv hwf').1 rfl)
      exact withinB_of_within (within_count_some (within_of_untagged hu (ih k)) (by simpa using hord))
    | none =>
      rw [patFacts, expand]
      exact withinB_of_within (within_count_none (expand_longest env fuel henv hwf' k) lo)
  | @cap x p r hwf' ih =>
    intro k
    have hx := (expand_ok env fuel henv hwf').2 (k + 1)
    have hk : k ∉ (expand env fuel (k + 1) p).core.tagList := fun h => by have := (hx.range k h).1; omega
    rcases r with _ | ⟨lo, hi⟩ <;> rw [patFacts, expand] <;>
      exact withinB_tag hk hx.stars ((ih (k + 1)).mono fun g t n hj => hj.mono fun pc hpc => List.mem_append_left _ hpc)
  | @seq _ ps hps ih =>
    intro k
    obtain ⟨xs, hp, h1, h2⟩ := expand_parts env fuel k ps
    have hinv := (fold_parts env fuel k ps fun p hp => (expand_ok env fuel henv (hps p hp)).2).1
    have hst : ∀ c ∈ xs.map (·.core), c.StarsUntagged := fun c hc => (hinv.ok c (h1 ▸ hc)).2.2
    have hnd : ((xs.map (·.core)).flatMap Core.tagList).Nodup := h1 ▸ hinv.nodup
    rw [patFacts_seq, seqFacts_bound, expand_seq]
    dsimp only
    rw [h1, h2, List.map_map]
    exact withinB_seqs (pairs_withinB hp ih _ fun x hx pc hpc => List.mem_flatMap.mpr ⟨x, hx, hpc⟩) hst hnd
  | @alt _ ps _ ih =>
    intro k
    obtain ⟨xs, hp, h1, h2⟩ := expand_parts env fuel k ps
    rw [patFacts_alt, expand_alt]
    dsimp only
    rw [h1, h2]
    have hL : ∀ x ∈ xs, ∀ pc ∈ x.checks, pc ∈ xs.flatMap (·.checks) :=
      fun x hx pc hpc => List.mem_flatMap.mpr ⟨x, hx, hpc⟩
    cases hp with
    | nil => exact withinB_of_within within_eps
    | cons hx hp =>
      obtain ⟨k', rfl⟩ := hx
      rw [List.map_cons, altFacts_bound, List.map_cons, List.map_map]
      exact withinB_alts ((ih _ List.mem_cons_self k').mono fun g t n hj => hj.mono (hL _ List.mem_cons_self))
        (pairs_withinB hp (fun p hp => ih p (List.mem_cons_of_mem _ hp)) _
          fun x hx => hL x (List.mem_cons_of_mem _ hx))

/-! ## Compiling a pattern -/

theorem compilePat_ok {env : Env} {fuel : Nat} {p : Pat} {k : Nat} {x : Expanded}
    (h : (compilePat env fuel p k).1 = .ok x) :
    x = expand env fuel k p ∧ (expand env fuel k p).core.auto.ambiguous = false := by
  simp only [compilePat] at h
  split at h
  · cases h
  · split at h
    · cases h
    · next ha =>
      cases h
      rw [ambiguityCheck_eq] at ha
      exact ⟨rfl, by simpa using ha⟩

/-- A pattern that compiles has its automaton (one with two empty readings at a node has none built). -/
theorem compilePat_auto {env : Env} {fuel : Nat} {p : Pat} {k : Nat} {x : Expanded}
    (h : (compilePat env fuel p k).1 = .ok x) :
    (compilePat env fuel p k).2 = (expand env fuel k p).core.auto := by
  simp only [compilePat] at h ⊢
  split at h
  · cases h
  · next he => simp [he]

/-- **A named pattern loads well-formed**: its core, its tags `0 … caps − 1` each once. -/
theorem loadPat_ok {env : Env} {fuel : Nat} {tbl tbl' : KState} {spent : Nat} {body : Pat} {conds : List Cond}
    {P : PatEntry} (henv : EnvOk env) (h : loadPat env fuel tbl spent body conds = .ok (P, tbl')) : P.Ok := by
  unfold loadPat at h
  obtain ⟨⟨ctx, s⟩, h1, h⟩ := bind_ok h
  obtain ⟨a, t, h1, -⟩ := kbind_ok h1
  have hwf := scopePat_wf env fuel body false [] tbl a t h1
  have hexp := (expand_ok env fuel henv hwf).2
  have hlong := expand_longest env fuel henv hwf
  dsimp only at h
  obtain ⟨_, _, h⟩ := bind_ok h -- the texts' characters
  obtain ⟨_, h4, h⟩ := bind_ok h
  have hol : ownLimits env body = .ok () := by
    unfold patLimits at h4; obtain ⟨u, h4, _⟩ := bind_ok h4; cases u; exact h4
  have hrng := expand_ranges env fuel henv hwf hol
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h -- the texts' length
  obtain ⟨_, _, h⟩ := bind_ok h -- the load budget
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨x, hx, h⟩ := bind_ok h
  obtain ⟨rfl, -⟩ := compilePat_ok hx
  split at h
  · next hc =>
    cases h
    simp only [hc, ite_true] at *
    have := hexp 1
    refine ⟨this.sets, this.nonempty, this.stars, ?_, ?_, fun ht => by simp at ht, within_tag (hlong 1),
      fun ht => by simp at ht, fun k lo hi hm => ?_, ?_⟩
    · refine List.nodup_cons.mpr ⟨fun h => ?_, this.nodup⟩
      have := this.range 0 h; omega
    · intro t ht
      rcases List.mem_cons.mp ht with rfl | ht
      · simp
      · have h1 := this.range t ht; have h2 := this.next; simp only; omega
    · rcases List.mem_append.mp hm with hm | hm
      · obtain ⟨a, hs, hw⟩ := hrng 1 k lo hi hm
        exact ⟨a, .tag hs, hw⟩
      · simp at hm
    · refine withinB_minO (withinB_tag (fun h => by have := (this.range 0 h).1; omega) this.stars
        ((expand_bound env fuel henv hwf 1).mono fun g t n hj => hj.mono fun pc hpc => List.mem_append_left _ hpc)) ?_
      cases hbody : body with
      | cap c q r =>
        simp only [wholeBound]
        cases hsp : condsBound c (condExprs conds) with
        | none => exact withinB_none _ _
        | some n =>
          obtain ⟨e, he, hle⟩ := condsBound_some hsp
          have he' := lenBound_some hle
          subst he'
          obtain ⟨cd, hcd, hcde⟩ := List.mem_filterMap.mp he
          have hcb : cd.body = .expr (lenCond c n) := by
            revert hcde; cases cd.body <;> simp
          subst hbody
          have hq : PatWF env false q := by cases hwf with | cap h => exact h
          have hxq := (expand_ok env fuel henv hq).2 2
          have hcore : (expand env fuel 1 (.cap c q r)).core = .tag 1 (expand env fuel 2 q).core := by
            rcases r with _ | ⟨lo, hi⟩ <;> rw [expand]
          have hcaps : (expand env fuel 1 (.cap c q r)).caps = ⟨c, 1, r.isSome⟩ :: (expand env fuel 2 q).caps := by
            rcases r with _ | ⟨lo, hi⟩ <;> rw [expand]
          rw [hcaps, hcore]
          refine withinB_tag2 (g := 0) (t := 1) ⟨_, List.mem_append_right _ (List.mem_singleton_self _),
            justified_len (m := cd.msg) ?_⟩ (by omega) (fun h => by have := (hxq.range 1 h).1; omega) hxq.stars
          exact List.mem_filterMap.mpr ⟨cd, hcd, by rw [hcb]⟩
      | _ => exact withinB_none _ _
  · next hc =>
    cases h
    simp only [Bool.not_eq_true] at hc
    have hnil : conds = [] := by simpa using hc
    simp only [hc] at *
    have := hexp 0
    refine ⟨this.sets, this.nonempty, this.stars, this.nodup, fun t ht => ?_, fun ht => ?_, hlong 0, fun ht => ?_, hrng 0, ?_⟩
    · have h1 := this.range t ht; have h2 := this.next; simp only; omega
    · simp only [Bool.or_false] at ht; simpa using this.caps0 ht
    · simp only [Bool.or_false] at ht
      exact expand_checks_nil env fuel henv hwf ht 0
    · subst hnil
      refine withinB_minO (expand_bound env fuel henv hwf 0) ?_
      unfold wholeBound; split <;> exact withinB_none _ _

end Haus.RuleLang
