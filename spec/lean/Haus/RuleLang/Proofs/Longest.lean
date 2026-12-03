import Haus.RuleLang.Proofs.Captures
import Haus.RuleLang.Load

/-!
# The longest text of a core pattern, and the span of a tag

`Within n e`: every text `e` accepts has at most `n` characters (`none`
bounds nothing). The lemmas here follow `patFacts`' rules for the longest
text (`addO`, `maxO`, `starO`, `mulO`) on the cores expanding builds.

`span_le`: in a reading of a pattern whose tags are distinct and stand in
no repetition, the tag `k` opens and closes `N` characters apart at most
when its body accepts only texts of at most `N` characters. So the offsets
matching reports for a capture (`run_span_le`) are at most the longest
text of the capture's pattern apart.
-/

namespace Haus.RuleLang
open Haus

/-! ## What a core accepts, by its form -/

theorem accepts_eps {w : List Char} (h : Accepts .eps w) : w = [] := by
  obtain ⟨u, hu, rfl⟩ := h; cases hu; rfl

theorem accepts_sym {i : Nat} {s : CharSet} {w : List Char} (h : Accepts (.sym i s) w) : w.length = 1 := by
  obtain ⟨u, hu, rfl⟩ := h; cases hu; rfl

theorem accepts_seq {a b : Core} {w : List Char} (h : Accepts (.seq a b) w) :
    ∃ w₁ w₂, w = w₁ ++ w₂ ∧ Accepts a w₁ ∧ Accepts b w₂ := by
  obtain ⟨u, hu, rfl⟩ := h
  cases hu with
  | seq h₁ h₂ => exact ⟨_, _, Ev.text_append _ _, ⟨_, h₁, rfl⟩, ⟨_, h₂, rfl⟩⟩

theorem accepts_alt {a b : Core} {w : List Char} (h : Accepts (.alt a b) w) : Accepts a w ∨ Accepts b w := by
  obtain ⟨u, hu, rfl⟩ := h
  cases hu with
  | altL h => exact .inl ⟨_, h, rfl⟩
  | altR h => exact .inr ⟨_, h, rfl⟩

theorem accepts_opt {a : Core} {w : List Char} (h : Accepts (.opt a) w) : w = [] ∨ Accepts a w := by
  obtain ⟨u, hu, rfl⟩ := h
  cases hu with
  | none => exact .inl rfl
  | some h => exact .inr ⟨_, h, rfl⟩

theorem accepts_tag {k : Nat} {a : Core} {w : List Char} (h : Accepts (.tag k a) w) : Accepts a w := by
  obtain ⟨u, hu, rfl⟩ := h
  cases hu with
  | tag h => exact ⟨_, h, by simp⟩

/-- A star of a pattern that reads only the empty text reads only the empty text. -/
theorem reads_star_empty {a : Core} (ha : ∀ v, Reads a v → Ev.text v = []) :
    ∀ {e : Core} {u : List Ev}, Reads e u → e = .star a → Ev.text u = [] := by
  intro e u h
  induction h with
  | stop => intro _; rfl
  | more h₁ _ _ ih₂ =>
    intro he; cases he
    rw [Ev.text_append, ha _ h₁, ih₂ rfl]; rfl
  | _ => intro he; cases he

/-! ## `Within` -/

/-- Every text `e` accepts has at most `n` characters; `none` bounds nothing. -/
def Within (n : Option Nat) (e : Core) : Prop := ∀ m, n = some m → ∀ w, Accepts e w → w.length ≤ m

theorem within_none (e : Core) : Within none e := fun _ h => by cases h

theorem Within.mono {m m' : Nat} {e : Core} (h : Within (some m) e) (hm : m ≤ m') : Within (some m') e :=
  fun _ he w hw => by cases he; exact Nat.le_trans (h m rfl w hw) hm

theorem Within.of_accepts {n : Option Nat} {e e' : Core} (h : Within n e) (he : ∀ w, Accepts e' w → Accepts e w) :
    Within n e' := fun m hm w hw => h m hm w (he w hw)

theorem within_eps : Within (some 0) .eps := fun _ hm w hw => by cases hm; rw [accepts_eps hw]; exact Nat.le_refl _

theorem within_sym (i : Nat) (s : CharSet) : Within (some 1) (.sym i s) :=
  fun _ hm w hw => by cases hm; rw [accepts_sym hw]; exact Nat.le_refl _

theorem within_seq {n m : Option Nat} {a b : Core} (ha : Within n a) (hb : Within m b) : Within (addO n m) (.seq a b) := by
  intro x hx w hw
  cases n <;> cases m <;> simp only [addO, reduceCtorEq, Option.some.injEq] at hx
  obtain ⟨w₁, w₂, rfl, h₁, h₂⟩ := accepts_seq hw
  have := ha _ rfl w₁ h₁
  have := hb _ rfl w₂ h₂
  rw [List.length_append]; omega

theorem within_alt {n m : Option Nat} {a b : Core} (ha : Within n a) (hb : Within m b) : Within (maxO n m) (.alt a b) := by
  intro x hx w hw
  cases n <;> cases m <;> simp only [maxO, reduceCtorEq, Option.some.injEq] at hx
  rcases accepts_alt hw with h | h
  · have := ha _ rfl w h; omega
  · have := hb _ rfl w h; omega

theorem within_opt {n : Option Nat} {a : Core} (ha : Within n a) : Within n (.opt a) := by
  intro x hx w hw
  rcases accepts_opt hw with rfl | h
  · exact Nat.zero_le _
  · exact ha x hx w h

theorem within_tag {n : Option Nat} {k : Nat} {a : Core} (ha : Within n a) : Within n (.tag k a) :=
  ha.of_accepts fun _ => accepts_tag

theorem within_star {n : Option Nat} {a : Core} (ha : Within n a) : Within (starO n) (.star a) := by
  intro x hx w hw
  match n, hx with
  | some 0, hx =>
    cases hx
    obtain ⟨u, hu, rfl⟩ := hw
    have h0 : ∀ v, Reads a v → Ev.text v = [] := fun v hv =>
      List.eq_nil_of_length_eq_zero (Nat.le_zero.mp (ha 0 rfl _ ⟨v, hv, rfl⟩))
    rw [reads_star_empty h0 hu rfl]; exact Nat.le_refl _

theorem within_lit : ∀ (cs : List Char), Within (some cs.length) (Core.lit cs)
  | [] => within_eps
  | [c] => within_sym _ _
  | c :: d :: r => by
    have := within_seq (within_sym 0 [(c.toNat, c.toNat)]) (within_lit (d :: r))
    simpa [Core.lit, addO, Nat.add_comm] using this

theorem within_copies {n : Option Nat} {a : Core} (ha : Within n a) : ∀ m, Within (mulO m n) (a.copies m)
  | 0 => by show Within _ .eps; cases n <;> simpa [mulO] using within_eps
  | 1 => by show Within _ a; cases n <;> simpa [mulO] using ha
  | m + 2 => by
    have := within_seq ha (within_copies ha (m + 1))
    show Within _ (.seq a (a.copies (m + 1)))
    cases n with
    | none => simp only [mulO]; exact within_none _
    | some x =>
      simp only [mulO, addO] at this ⊢
      exact this.mono (by rw [Nat.add_mul, Nat.add_mul]; simp only [Nat.one_mul]; omega)

theorem within_upTo {x : Nat} {a : Core} (ha : Within (some x) a) : ∀ j, Within (some (j * x)) (a.upTo j)
  | 0 => by show Within _ .eps; simpa using within_eps
  | 1 => by show Within _ (.opt a); simpa using within_opt ha
  | j + 2 => by
    show Within _ (.opt (.seq a (a.upTo (j + 1))))
    have := within_opt (within_seq ha (within_upTo ha (j + 1)))
    simp only [addO] at this
    exact this.mono (by rw [Nat.add_mul, Nat.add_mul]; simp only [Nat.one_mul]; omega)

/-- A bounded count: `lo` copies and up to `hi − lo` more, at most `hi` times the longest. -/
theorem within_count_some {n : Option Nat} {a : Core} (ha : Within n a) {lo hi : Nat} (hle : lo ≤ hi) :
    Within (mulO hi n) (Core.count a lo (some hi)) := by
  rw [Core.count]
  by_cases h1 : hi ≤ lo
  · simp only [h1, ↓reduceIte]
    have : hi = lo := by omega
    subst this; exact within_copies ha _
  · simp only [h1, ↓reduceIte]
    cases n with
    | none => simp only [mulO, show (hi == 0) = false by simp; omega]; exact within_none _
    | some x =>
      simp only [mulO]
      have hu := within_upTo ha (hi - lo)
      by_cases h0 : lo = 0
      · subst h0; simpa using hu
      · simp only [show (lo == 0) = false by simpa using h0, Bool.false_eq_true, ↓reduceIte]
        have := within_seq (within_copies ha lo) hu
        simp only [mulO, addO] at this
        exact this.mono (by rw [← Nat.add_mul]; exact Nat.mul_le_mul_right _ (by omega))

/-- An open count: none, unless the pattern reads only the empty text. -/
theorem within_count_none {n : Option Nat} {a : Core} (ha : Within n a) (lo : Nat) :
    Within (starO n) (Core.count a lo none) := by
  rw [Core.count]
  by_cases h0 : lo = 0
  · subst h0; exact within_star ha
  · simp only [show (lo == 0) = false by simpa using h0, Bool.false_eq_true, ↓reduceIte]
    match n, ha with
    | some 0, ha =>
      have := within_seq (within_copies ha lo) (within_star ha)
      simpa [mulO, addO, starO] using this
    | none, _ => exact within_none _
    | some (_ + 1), _ => exact within_none _

/-! ## Shifted tags read the same texts -/

theorem reads_shift (n : Nat) {e' : Core} {u : List Ev} (h : Reads e' u) :
    ∀ e : Core, e' = e.shift n → ∃ v, Reads e v ∧ Ev.text v = Ev.text u := by
  induction h with
  | eps => intro e he; cases e <;> simp [Core.shift] at he; exact ⟨[], .eps, rfl⟩
  | @sym i s c hc =>
    intro e he; cases e <;> simp [Core.shift] at he
    obtain ⟨rfl, rfl⟩ := he
    exact ⟨_, .sym hc, rfl⟩
  | seq _ _ iha ihb =>
    intro e he; cases e <;> simp [Core.shift] at he
    obtain ⟨v₁, h₁, e₁⟩ := iha _ he.1
    obtain ⟨v₂, h₂, e₂⟩ := ihb _ he.2
    exact ⟨v₁ ++ v₂, .seq h₁ h₂, by simp [e₁, e₂]⟩
  | altL _ ih =>
    intro e he; cases e <;> simp [Core.shift] at he
    obtain ⟨v, h', e'⟩ := ih _ he.1; exact ⟨v, .altL h', e'⟩
  | altR _ ih =>
    intro e he; cases e <;> simp [Core.shift] at he
    obtain ⟨v, h', e'⟩ := ih _ he.2; exact ⟨v, .altR h', e'⟩
  | none => intro e he; cases e <;> simp [Core.shift] at he; exact ⟨[], .none, rfl⟩
  | some _ ih =>
    intro e he; cases e <;> simp [Core.shift] at he
    obtain ⟨v, h', e'⟩ := ih _ he; exact ⟨v, .some h', e'⟩
  | stop => intro e he; cases e <;> simp [Core.shift] at he; exact ⟨[], .stop, rfl⟩
  | more _ _ iha ihb =>
    intro e he
    cases e with
    | star a =>
      simp only [Core.shift, Core.star.injEq] at he
      obtain ⟨v₁, h₁, e₁⟩ := iha _ he
      obtain ⟨v₂, h₂, e₂⟩ := ihb (.star a) (by simp [Core.shift, he])
      exact ⟨v₁ ++ v₂, .more h₁ h₂, by simp [e₁, e₂]⟩
    | _ => simp [Core.shift] at he
  | tag _ ih =>
    intro e he; cases e <;> simp [Core.shift] at he
    obtain ⟨_, he2⟩ := he
    obtain ⟨v, h', e'⟩ := ih _ he2
    exact ⟨_, .tag h', by simp [e']⟩

theorem within_shift {m : Option Nat} {e : Core} (h : Within m e) (n : Nat) : Within m (e.shift n) :=
  h.of_accepts fun _ ⟨_, hu, hw⟩ => let ⟨v, hv, ht⟩ := reads_shift n hu e rfl; ⟨v, hv, ht.trans hw⟩

/-! ## Sequences and alternatives of many -/

/-- Each core of a list within its bound. -/
inductive AllWithin : List (Option Nat) → List Core → Prop
  | nil : AllWithin [] []
  | cons {n : Option Nat} {c : Core} {ns : List (Option Nat)} {cs : List Core} :
      Within n c → AllWithin ns cs → AllWithin (n :: ns) (c :: cs)

theorem AllWithin.mem {ns : List (Option Nat)} {cs : List Core} (h : AllWithin ns cs) :
    ∀ c ∈ cs, ∃ n ∈ ns, Within n c := by
  induction h with
  | nil => intro c hc; cases hc
  | cons hc _ ih =>
    intro c' hc'
    rcases List.mem_cons.mp hc' with rfl | hc'
    · exact ⟨_, List.mem_cons_self, hc⟩
    · obtain ⟨n, hn, h⟩ := ih c' hc'; exact ⟨n, List.mem_cons_of_mem _ hn, h⟩

theorem foldl_addO_some : ∀ (ns : List (Option Nat)) (a : Nat),
    ns.foldl addO (some a) = addO (some a) (ns.foldl addO (some 0))
  | [], a => by simp [addO]
  | n :: ns, a => by
    cases n with
    | none =>
      have : ∀ l : List (Option Nat), l.foldl addO none = none := by
        intro l; induction l with
        | nil => rfl
        | cons _ _ ih => exact ih
      simp [addO, this]
    | some b =>
      simp only [List.foldl_cons, addO]
      rw [foldl_addO_some ns (a + b), foldl_addO_some ns (0 + b)]
      cases ns.foldl addO (some 0) <;> simp [addO]; omega

theorem within_seqs : ∀ {cs : List Core} {ns : List (Option Nat)}, AllWithin ns cs →
    Within (ns.foldl addO (some 0)) (Core.seqs cs)
  | [], [], _ => within_eps
  | [c], [n], .cons h .nil => by
    cases n with
    | none => exact within_none _
    | some x => simpa [addO, Core.seqs] using h
  | c :: c' :: cs, n :: n' :: ns, .cons h hs => by
    have := within_seq h (within_seqs hs)
    change Within _ (.seq c (Core.seqs (c' :: cs)))
    rw [List.foldl_cons]
    cases n with
    | none =>
      have : ∀ l : List (Option Nat), l.foldl addO none = none := by
        intro l; induction l with
        | nil => rfl
        | cons _ _ ih => exact ih
      rw [show addO (some 0) none = none from rfl, this]; exact within_none _
    | some x =>
      rw [show addO (some 0) (some x) = some x by simp [addO], foldl_addO_some]
      exact this

/-- What a `maxO` fold bounds: every entry. -/
theorem foldl_maxO_le : ∀ (ns : List (Option Nat)) (a : Option Nat) (m : Nat), ns.foldl maxO a = some m →
    ∀ x ∈ a :: ns, ∃ y, x = some y ∧ y ≤ m
  | [], a, m, h, x, hx => by
    simp only [List.foldl_nil] at h; subst h
    simp only [List.mem_singleton] at hx; subst hx; exact ⟨m, rfl, Nat.le_refl _⟩
  | n :: ns, a, m, h, x, hx => by
    simp only [List.foldl_cons] at h
    have ih := foldl_maxO_le ns (maxO a n) m h
    obtain ⟨y, hy, hym⟩ := ih _ List.mem_cons_self
    cases a <;> cases n <;> simp only [maxO, reduceCtorEq, Option.some.injEq] at hy
    rename_i a' n'
    rcases List.mem_cons.mp hx with rfl | hx
    · exact ⟨a', rfl, by omega⟩
    rcases List.mem_cons.mp hx with rfl | hx
    · exact ⟨n', rfl, by omega⟩
    · exact ih x (List.mem_cons_of_mem _ hx)

theorem accepts_alts : ∀ {cs : List Core} {w : List Char}, cs ≠ [] → Accepts (Core.alts cs) w → ∃ c ∈ cs, Accepts c w
  | [], _, h, _ => absurd rfl h
  | [c], _, _, h => ⟨c, List.mem_singleton_self _, h⟩
  | c :: c' :: cs, w, _, h => by
    change Accepts (.alt c (Core.alts (c' :: cs))) w at h
    rcases accepts_alt h with h | h
    · exact ⟨c, List.mem_cons_self, h⟩
    · obtain ⟨d, hd, h⟩ := accepts_alts (cs := c' :: cs) (by simp) h
      exact ⟨d, List.mem_cons_of_mem _ hd, h⟩

theorem within_alts {c : Core} {cs : List Core} {n : Option Nat} {ns : List (Option Nat)}
    (h : Within n c) (hs : AllWithin ns cs) : Within (ns.foldl maxO n) (Core.alts (c :: cs)) := by
  intro m hm w hw
  obtain ⟨d, hd, hdw⟩ := accepts_alts (by simp) hw
  have hall := foldl_maxO_le ns n m hm
  rcases List.mem_cons.mp hd with rfl | hd
  · obtain ⟨y, hy, hym⟩ := hall n List.mem_cons_self
    exact Nat.le_trans (h y hy w hdw) hym
  · obtain ⟨x, hx, hxd⟩ := hs.mem d hd
    obtain ⟨y, hy, hym⟩ := hall x (List.mem_cons_of_mem _ hx)
    exact Nat.le_trans (hxd y hy w hdw) hym

/-! ## Tags inside a pattern -/

/-- `.tag k a` stands somewhere in the pattern. -/
inductive TagSub (k : Nat) (a : Core) : Core → Prop
  | here : TagSub k a (.tag k a)
  | tag {j : Nat} {b : Core} : TagSub k a b → TagSub k a (.tag j b)
  | seqL {b c : Core} : TagSub k a b → TagSub k a (.seq b c)
  | seqR {b c : Core} : TagSub k a c → TagSub k a (.seq b c)
  | altL {b c : Core} : TagSub k a b → TagSub k a (.alt b c)
  | altR {b c : Core} : TagSub k a c → TagSub k a (.alt b c)
  | opt {b : Core} : TagSub k a b → TagSub k a (.opt b)
  | star {b : Core} : TagSub k a b → TagSub k a (.star b)

theorem TagSub.mem {k : Nat} {a e : Core} (h : TagSub k a e) : k ∈ e.tagList := by
  induction h with
  | here => exact List.mem_cons_self
  | tag _ ih => exact List.mem_cons_of_mem _ ih
  | seqL _ ih | altL _ ih => exact List.mem_append_left _ ih
  | seqR _ ih | altR _ ih => exact List.mem_append_right _ ih
  | opt _ ih | star _ ih => exact ih

theorem TagSub.erase {k : Nat} {a e : Core} (h : TagSub k a e) :
    ∀ {e'}, e.erase = e'.erase → ∃ a', TagSub k a' e' ∧ a.erase = a'.erase := by
  induction h with
  | here => intro e' he; cases e' <;> simp [Core.erase] at he; obtain ⟨rfl, he⟩ := he; exact ⟨_, .here, he⟩
  | tag _ ih =>
    intro e' he; cases e' <;> simp [Core.erase] at he
    obtain ⟨a', h', ha⟩ := ih he.2; exact ⟨a', .tag h', ha⟩
  | seqL _ ih =>
    intro e' he; cases e' <;> simp [Core.erase] at he
    obtain ⟨a', h', ha⟩ := ih he.1; exact ⟨a', .seqL h', ha⟩
  | seqR _ ih =>
    intro e' he; cases e' <;> simp [Core.erase] at he
    obtain ⟨a', h', ha⟩ := ih he.2; exact ⟨a', .seqR h', ha⟩
  | altL _ ih =>
    intro e' he; cases e' <;> simp [Core.erase] at he
    obtain ⟨a', h', ha⟩ := ih he.1; exact ⟨a', .altL h', ha⟩
  | altR _ ih =>
    intro e' he; cases e' <;> simp [Core.erase] at he
    obtain ⟨a', h', ha⟩ := ih he.2; exact ⟨a', .altR h', ha⟩
  | opt _ ih =>
    intro e' he; cases e' <;> simp [Core.erase] at he
    obtain ⟨a', h', ha⟩ := ih he; exact ⟨a', .opt h', ha⟩
  | star _ ih =>
    intro e' he; cases e' <;> simp [Core.erase] at he
    obtain ⟨a', h', ha⟩ := ih he; exact ⟨a', .star h', ha⟩

theorem TagSub.shift {k : Nat} {a e : Core} (h : TagSub k a e) (n : Nat) : TagSub (k + n) (a.shift n) (e.shift n) := by
  induction h with
  | here => exact .here
  | tag _ ih => exact .tag ih
  | seqL _ ih => exact .seqL ih
  | seqR _ ih => exact .seqR ih
  | altL _ ih => exact .altL ih
  | altR _ ih => exact .altR ih
  | opt _ ih => exact .opt ih
  | star _ ih => exact .star ih

/-- Numbering keeps a tag and what its body accepts. -/
theorem TagSub.numbered {k N : Nat} {a e : Core} (h : TagSub k a e) (ha : Within (some N) a) :
    ∃ a', TagSub k a' e.numbered ∧ Within (some N) a' := by
  obtain ⟨a', h', he⟩ := h.erase (e' := e.numbered) (by rw [Core.numbered, number_erase])
  exact ⟨a', h', ha.of_accepts fun w => accepts_erase he.symm w⟩

/-! ## The span of a tag in a reading -/

theorem go_append (t : Nat) : ∀ (u v : List Ev) (i : Nat),
    Ev.offsets.go t (u ++ v) i = (Ev.offsets.go t u i).or (Ev.offsets.go t v (i + (Ev.text u).length))
  | [], v, i => by simp [Ev.offsets.go]
  | .chr _ _ :: u, v, i => by
    simp only [List.cons_append, Ev.offsets.go, Ev.text_chr, List.length_cons]
    rw [go_append t u v (i + 1)]; congr 2; omega
  | .tg t' :: u, v, i => by
    simp only [List.cons_append, Ev.offsets.go, Ev.text_tg]
    split
    · rfl
    · exact go_append t u v i

theorem not_mem_tgs {e : Core} {u : List Ev} (hu : Reads e u) (hst : e.StarsUntagged) {k : Nat}
    (hk : k ∉ e.tagList) : 2 * k ∉ Ev.tgs u ∧ 2 * k + 1 ∉ Ev.tgs u := by
  have hsub := reads_tgs_sublist hu hst
  refine ⟨fun h => hk ?_, fun h => hk ?_⟩
  · have := mem_tagEvents (hsub.subset h); simpa using this
  · have := mem_tagEvents (hsub.subset h)
    have h2 : (2 * k + 1) / 2 = k := by omega
    rwa [h2] at this

/--
**The span of a tag.** In a reading of a pattern with distinct tags, none in
a repetition, the tag `k` around `a` closes at most `N` characters after it
opens when `a` accepts only texts of at most `N` characters.
-/
theorem span_le {k N : Nat} {a : Core} (ha : Within (some N) a) :
    ∀ {c : Core} {u : List Ev}, Reads c u → c.StarsUntagged → c.tagList.Nodup → TagSub k a c →
      ∀ i o e, Ev.offsets.go (2 * k) u i = some o → Ev.offsets.go (2 * k + 1) u i = some e → e ≤ o + N := by
  intro c u hu
  induction hu with
  | eps | none | stop => intro _ _ _ i o e ho; simp [Ev.offsets.go] at ho
  | sym => intro _ _ _ i o e ho; simp [Ev.offsets.go] at ho
  | @seq b c' u v hb hc ihb ihc =>
    intro hst hnd hsub i o e ho he
    simp only [Core.tagList, List.nodup_append] at hnd
    rw [go_append] at ho he
    cases hsub with
    | seqL hs =>
      have hk : k ∉ c'.tagList := fun h => hnd.2.2 _ hs.mem _ h rfl
      obtain ⟨n1, n2⟩ := not_mem_tgs hc hst.2 hk
      rw [offsets_go_none v _ _ n1] at ho
      rw [offsets_go_none v _ _ n2] at he
      simp only [Option.or_none] at ho he
      exact ihb hst.1 hnd.1 hs i o e ho he
    | seqR hs =>
      have hk : k ∉ b.tagList := fun h => hnd.2.2 _ h _ hs.mem rfl
      obtain ⟨n1, n2⟩ := not_mem_tgs hb hst.1 hk
      rw [offsets_go_none u _ _ n1] at ho
      rw [offsets_go_none u _ _ n2] at he
      simp only [Option.none_or] at ho he
      exact ihc hst.2 hnd.2.1 hs _ o e ho he
  | @altL b c' u hb ih =>
    intro hst hnd hsub i o e ho he
    simp only [Core.tagList, List.nodup_append] at hnd
    cases hsub with
    | altL hs => exact ih hst.1 hnd.1 hs i o e ho he
    | altR hs =>
      have hk : k ∉ b.tagList := fun h => hnd.2.2 _ h _ hs.mem rfl
      rw [offsets_go_none u _ _ (not_mem_tgs hb hst.1 hk).1] at ho; cases ho
  | @altR b c' u hc ih =>
    intro hst hnd hsub i o e ho he
    simp only [Core.tagList, List.nodup_append] at hnd
    cases hsub with
    | altR hs => exact ih hst.2 hnd.2.1 hs i o e ho he
    | altL hs =>
      have hk : k ∉ c'.tagList := fun h => hnd.2.2 _ hs.mem _ h rfl
      rw [offsets_go_none u _ _ (not_mem_tgs hc hst.2 hk).1] at ho; cases ho
  | some _ ih =>
    intro hst hnd hsub i o e ho he
    cases hsub with
    | opt hs => exact ih hst hnd hs i o e ho he
  | @more b u v hb hv _ _ =>
    intro hst _ _ i o e ho _
    have h1 := reads_untagged hb hst
    have h2 := reads_untagged hv hst
    rw [offsets_go_none (u ++ v) i _ (by simp [h1, h2])] at ho; cases ho
  | @tag j b u hb ih =>
    intro hst hnd hsub i o e ho he
    simp only [Core.tagList, List.nodup_cons] at hnd
    simp only [Ev.offsets.go, List.cons_append] at ho he
    cases hsub with
    | here =>
      simp only [beq_self_eq_true, ite_true, Option.some.injEq] at ho
      subst ho
      have h21 : (2 * k == 2 * k + 1) = false := by simp
      simp only [h21, Bool.false_eq_true, ite_false] at he
      rw [go_append, offsets_go_none u _ _ (not_mem_tgs hb hst hnd.1).2] at he
      simp only [Option.none_or, Ev.offsets.go, beq_self_eq_true, ite_true, Option.some.injEq] at he
      subst he
      have := ha N rfl _ ⟨u, hb, rfl⟩
      omega
    | tag hs =>
      have hjk : j ≠ k := fun h => hnd.1 (h ▸ hs.mem)
      have e1 : (2 * j == 2 * k) = false := by simp; omega
      have e2 : (2 * j == 2 * k + 1) = false := by simp; omega
      have e3 : (2 * j + 1 == 2 * k) = false := by simp; omega
      have e4 : (2 * j + 1 == 2 * k + 1) = false := by simp; omega
      simp only [e1, e2, Bool.false_eq_true, ite_false] at ho he
      rw [go_append] at ho he
      simp only [Ev.offsets.go, e3, e4, Bool.false_eq_true, ite_false, Option.or_none] at ho he
      exact ih hst hnd.2 hs i o e ho he

/--
**The span of a capture, as matching reports it.** When `run` matches `w`
for a pattern with distinct tags below `tags`, none in a repetition, a tag
whose body accepts only texts of at most `N` characters is crossed at
offsets at most `N` apart.
-/
theorem run_span_le (e : Core) (hst : e.StarsUntagged) (tags : Nat) (hnd : e.tagList.Nodup)
    (hlt : ∀ k ∈ e.tagList, k < tags) (w : List Char) (cs : Caps) (hrun : e.auto.run tags w = some cs)
    {k N : Nat} {a : Core} (hsub : TagSub k a e) (ha : Within (some N) a) {o o' : Nat}
    (ho : cs.getD (2 * k) none = some o) (ho' : cs.getD (2 * k + 1) none = some o') : o' ≤ o + N := by
  obtain ⟨u, hp, _, rfl⟩ := run_sound _ tags w cs hrun
  have hu := (reads_iff_auto e hst u).mpr hp
  have hst' := (starsUntagged_numbered e).mpr hst
  have hsubl := reads_tgs_sublist hu hst'
  have hnd' : e.numbered.tagEvents.Nodup := tagEvents_nodup (by rw [tagList_numbered]; exact hnd)
  rw [capsAfter_eq_capsOf tags u (hnd'.sublist hsubl) (fun t ht =>
    tagEvents_lt (e := e.numbered) (by rw [tagList_numbered]; exact hlt) (hsubl.subset ht))] at ho ho'
  have get : ∀ j x, (capsOf tags u).getD j none = some x → Ev.offsets.go j u 0 = some x := by
    intro j x h
    simp only [capsOf, Array.getD_eq_getD_getElem?, List.getElem?_toArray, List.getElem?_map] at h
    by_cases hj : j < 2 * tags
    · rw [List.getElem?_range hj] at h; simpa [Ev.offsets] using h
    · rw [List.getElem?_eq_none (by simp; omega)] at h; cases h
  obtain ⟨a', hsub', ha'⟩ := hsub.numbered ha
  have hnd'' : e.numbered.tagList.Nodup := by rw [tagList_numbered]; exact hnd
  exact span_le ha' hu hst' hnd'' hsub' 0 o o' (get _ _ ho) (get _ _ ho')

end Haus.RuleLang
