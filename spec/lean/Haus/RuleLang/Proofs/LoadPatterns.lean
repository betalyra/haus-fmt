import Haus.RuleLang.Proofs.Captures
import Haus.RuleLang.Proofs.Ambiguity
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

abbrev KState := List ((String × List Kind) × Kind)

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
  | count {rep : Bool} {p : Pat} {lo : Nat} {hi : Option Nat} : PatWF env true p → PatWF env rep (.count p lo hi)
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
    obtain ⟨_, _, _, h2⟩ := kbind_ok h
    exact .count (scopePat_wf env fuel p true bound _ r s' h2)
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
  stars : P.core.StarsUntagged
  nodup : P.core.tagList.Nodup
  lt : ∀ k ∈ P.core.tagList, k < P.facts.caps
  caps0 : P.facts.tagged = false → P.facts.caps = 0

def Entry.Ok : Entry → Prop
  | .cls s => s.Ok
  | .pat P => P.Ok
  | .fn _ => True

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
    · next hl => cases hs; exact h.lookup hl
    · cases hs

/-! ## Expanding a well-scoped pattern -/

/-- What expanding `p` with tags from `k` gives: a well-formed core, tags `k … next − 1`, each once. -/
structure ExpOk (env : Env) (fuel k : Nat) (p : Pat) : Prop where
  sets : (expand env fuel k p).core.SetsOk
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
    (hs : (expand env fuel k p).core.SetsOk) (hn : (expand env fuel k p).next = k)
    (hc : (patFacts env p).caps = 0) : ExpOk env fuel k p := by
  have ht := (untagged_iff _).mp hu
  refine ⟨hs, starsUntagged_of_untagged hu, ?_, ?_, ?_, fun _ => hc⟩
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
  ok : ∀ c ∈ acc.1, c.SetsOk ∧ c.StarsUntagged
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
        · simp only [List.mem_singleton] at h; subst h; exact ⟨hq.sets, hq.stars⟩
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
    refine ⟨fun _ => (by rw [patFacts]), fun k => expOk_of_untagged ?_ ?_ ?_ ?_⟩
    · rw [expand]; exact lit_untagged _
    · rw [expand]; exact lit_sets _
    · rw [expand]
    · rw [patFacts]
  | range h =>
    refine ⟨fun _ => (by rw [patFacts]; rfl), fun k => expOk_of_untagged ?_ ?_ ?_ ?_⟩
    · rw [expand]; trivial
    · rw [expand]; intro s hs; simp only [Core.sets, List.mem_singleton] at hs; subst hs; exact rangeSet_ok h
    · rw [expand]
    · rw [patFacts]; rfl
  | cls h =>
    refine ⟨fun _ => (by rw [patFacts, h]; rfl), fun k => expOk_of_untagged ?_ ?_ ?_ ?_⟩
    · rw [expand, h]; trivial
    · rw [expand, h]; intro s hs; simp only [Core.sets, List.mem_singleton] at hs; subst hs; exact henv.class h
    · rw [expand, h]
    · rw [patFacts, h]; rfl
  | @pat rep n P hc hl hrep =>
    have hP : P.Ok := henv.lookup hl
    have hf : patFacts env (.name n) = { P.facts with depth := P.facts.depth + 1 } := by rw [patFacts, hc, hl]
    have he : ∀ k, expand env fuel k (.name n) = ⟨P.core.shift k, P.checks.map (·.shift k), [], k + P.facts.caps⟩ := by
      intro k; rw [expand, hc, hl]
    refine ⟨fun h => (by rw [hf]; exact hrep h), fun k => ⟨?_, ?_, ?_, ?_, ?_, ?_⟩⟩
    · rw [he]; intro s hs; rw [shift_sets] at hs; exact hP.sets s hs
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
    refine ⟨?_, ?_, ?_, ?_, ?_, ?_⟩ <;> simp only [he, hf]
    · exact this.sets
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
    refine ⟨?_, ?_, ?_, ?_, ?_, ?_⟩ <;> simp only [(he k).1, (he k).2, hf.1, hf.2]
    · exact this.sets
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
    refine expOk_of_untagged ?_ ?_ ?_ ?_
    · rw [expand]; exact hu
    · rw [expand]; exact this.sets
    · rw [expand]; simp only; rw [this.next, this.caps0 ht]; rfl
    · rw [hf.1]; exact this.caps0 ht
  | @count _ p lo hi _ ih =>
    obtain ⟨ih1, ih2⟩ := ih
    have ht := ih1 rfl
    have h0 := (ih2 0).caps0 ht
    have hfacts : (patFacts env (.count p lo hi)).tagged = false ∧ (patFacts env (.count p lo hi)).caps = 0 := by
      cases hi <;> rw [patFacts] <;> simp [h0, ht]
    refine ⟨fun _ => hfacts.1, fun k => ?_⟩
    have := ih2 k
    have hu := this.untagged ht
    refine expOk_of_untagged ?_ ?_ ?_ hfacts.2
    · rw [expand]; exact count_untagged hu lo hi
    · rw [expand]; intro s hs; exact this.sets s (count_sets _ lo hi s hs)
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
    refine ⟨?_, ?_, ?_, ?_, ?_, ?_⟩
    · rw [he.1]; exact this.sets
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
      refine ⟨?_, ?_, ?_, ?_, ?_, ?_⟩ <;> try (rw [expand_seq]; dsimp only)
      · intro s hs
        obtain ⟨c, hc, hs⟩ := seqs_sets _ s hs
        exact (hinv.ok c hc).1 s hs
      · exact seqs_stars _ fun c hc => (hinv.ok c hc).2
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
      refine ⟨?_, ?_, ?_, ?_, ?_, ?_⟩ <;> try (rw [expand_alt]; dsimp only)
      · intro s hs
        obtain ⟨c, hc, hs⟩ := alts_sets _ s hs
        exact (hinv.ok c hc).1 s hs
      · exact alts_stars _ fun c hc => (hinv.ok c hc).2
      · rw [alts_tagList]; exact hinv.nodup
      · rw [alts_tagList]; exact hinv.range
      · rw [hnext, hfc.1, List.map_map]; rfl
      · intro ht; rw [hfc.1]; rw [hfc.2] at ht
        exact caps0_parts env ps (fun p hp => ((hih p hp) 0).caps0) ht

/-! ## Compiling a pattern -/

theorem compilePat_ok {env : Env} {fuel : Nat} {p : Pat} {k : Nat} {x : Expanded}
    (h : (compilePat env fuel p k).1 = .ok x) :
    x = expand env fuel k p ∧ (expand env fuel k p).core.auto.ambiguous = false := by
  simp only [compilePat] at h
  split at h
  · cases h
  · next ha => cases h; exact ⟨rfl, by simpa using ha⟩

theorem compilePat_auto (env : Env) (fuel : Nat) (p : Pat) (k : Nat) :
    (compilePat env fuel p k).2 = (expand env fuel k p).core.auto := rfl

/-- **A named pattern loads well-formed**: its core, its tags `0 … caps − 1` each once. -/
theorem loadPat_ok {env : Env} {fuel : Nat} {body : Pat} {conds : List Cond} {P : PatEntry} (henv : EnvOk env)
    (h : loadPat env fuel body conds = .ok P) : P.Ok := by
  unfold loadPat at h
  obtain ⟨⟨ctx, s⟩, h1, h⟩ := bind_ok h
  obtain ⟨a, t, h1, -⟩ := kbind_ok h1
  have hexp := (expand_ok env fuel henv (scopePat_wf env fuel body false [] [] a t h1)).2
  dsimp only at h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨x, hx, h⟩ := bind_ok h
  obtain ⟨rfl, -⟩ := compilePat_ok hx
  split at h
  · next hc =>
    cases h
    simp only [hc, ite_true] at *
    have := hexp 1
    refine ⟨this.sets, this.stars, ?_, ?_, fun ht => by simp at ht⟩
    · refine List.nodup_cons.mpr ⟨fun h => ?_, this.nodup⟩
      have := this.range 0 h; omega
    · intro t ht
      rcases List.mem_cons.mp ht with rfl | ht
      · simp
      · have h1 := this.range t ht; have h2 := this.next; simp only; omega
  · next hc =>
    cases h
    simp only [Bool.not_eq_true] at hc
    simp only [hc] at *
    have := hexp 0
    refine ⟨this.sets, this.stars, this.nodup, fun t ht => ?_, fun ht => ?_⟩
    · have h1 := this.range t ht; have h2 := this.next; simp only; omega
    · simp only [Bool.or_false] at ht; simpa using this.caps0 ht

end Haus.RuleLang
