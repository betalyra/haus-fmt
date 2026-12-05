import Haus.RuleLang.Proofs.Longest
import Haus.RuleLang.Check

/-!
# The length-first bound of a core pattern

A pattern's bound (`patFacts`' `bound`, rules.md §9.2) is its longest text,
or less where a named pattern's own `len(c) <= n` applies. Such a bound
holds of a reading only when the named pattern's conditions passed: they
bound the span of its capture `c`. `WithinB J n e` says that every reading
of `e` in which the spans `J` vouches for hold has at most `n` characters;
`J g t n` reads "wherever tag `g` is crossed, tag `t` closes at most `n`
characters after it opens" (`SpanG`).
-/

namespace Haus.RuleLang
open Haus

/-! ## Offsets -/

theorem go_start (t : Nat) : ∀ (u : List Ev) (i j : Nat),
    Ev.offsets.go t u (i + j) = (Ev.offsets.go t u i).map (· + j)
  | [], _, _ => rfl
  | .chr _ _ :: u, i, j => by
    simp only [Ev.offsets.go]; rw [show i + j + 1 = (i + 1) + j by omega]; exact go_start t u (i + 1) j
  | .tg _ :: u, i, j => by
    simp only [Ev.offsets.go]; split
    · rfl
    · exact go_start t u i j

theorem go_le (t : Nat) : ∀ (u : List Ev) (i o : Nat), Ev.offsets.go t u i = some o → o ≤ i + (Ev.text u).length
  | [], _, _, h => by simp [Ev.offsets.go] at h
  | .chr _ _ :: u, i, o, h => by
    simp only [Ev.offsets.go] at h; have := go_le t u (i + 1) o h; simp; omega
  | .tg _ :: u, i, o, h => by
    simp only [Ev.offsets.go] at h; split at h
    · cases h; simp
    · have := go_le t u i o h; simpa using this

theorem mem_tgs_of_go {t : Nat} {u : List Ev} {i o : Nat} (h : Ev.offsets.go t u i = some o) : t ∈ Ev.tgs u := by
  by_cases hn : t ∈ Ev.tgs u
  · exact hn
  · rw [offsets_go_none u i t hn] at h; cases h

/-- A tag crossed in a reading is a tag of the pattern. -/
theorem tag_of_go {e : Core} {u : List Ev} (hu : Reads e u) (hs : e.StarsUntagged) {j i o : Nat}
    (h : Ev.offsets.go j u i = some o) : j / 2 ∈ e.tagList :=
  mem_tagEvents ((reads_tgs_sublist hu hs).subset (mem_tgs_of_go h))

/-- Offsets don't see position numbers. -/
theorem go_erase (t : Nat) : ∀ (u : List Ev) (i : Nat), Ev.offsets.go t (u.map Ev.erase) i = Ev.offsets.go t u i
  | [], _ => rfl
  | .chr _ _ :: u, i => by simp only [List.map_cons, Ev.erase, Ev.offsets.go]; exact go_erase t u (i + 1)
  | .tg _ :: u, i => by simp only [List.map_cons, Ev.erase, Ev.offsets.go]; rw [go_erase t u i]

/-- An event with its tags shifted by `k`: the tag `t` is crossed as `t + 2k`. -/
def Ev.shiftTags (k : Nat) : Ev → Ev
  | .chr i c => .chr i c
  | .tg t => .tg (t + 2 * k)

theorem go_shiftTags (k t : Nat) : ∀ (u : List Ev) (i : Nat),
    Ev.offsets.go (t + 2 * k) (u.map (Ev.shiftTags k)) i = Ev.offsets.go t u i
  | [], _ => rfl
  | .chr _ _ :: u, i => by simp only [List.map_cons, Ev.shiftTags, Ev.offsets.go]; exact go_shiftTags k t u (i + 1)
  | .tg t' :: u, i => by
    simp only [List.map_cons, Ev.shiftTags, Ev.offsets.go]
    by_cases h : t' = t
    · subst h; simp
    · have h' : t' + 2 * k ≠ t + 2 * k := by omega
      simp only [beq_iff_eq, h, h', ite_false]
      exact go_shiftTags k t u i

theorem text_shiftTags (k : Nat) : ∀ u : List Ev, Ev.text (u.map (Ev.shiftTags k)) = Ev.text u
  | [] => rfl
  | .chr _ _ :: u => by simp [Ev.shiftTags, text_shiftTags k u]
  | .tg _ :: u => by simp [Ev.shiftTags, text_shiftTags k u]

/-- A reading of a shifted pattern is a reading of the pattern with its tags shifted. -/
theorem reads_shift_ev (n : Nat) {e' : Core} {u : List Ev} (h : Reads e' u) :
    ∀ e : Core, e' = e.shift n → ∃ v, Reads e v ∧ u = v.map (Ev.shiftTags n) := by
  induction h with
  | eps => intro e he; cases e <;> simp [Core.shift] at he; exact ⟨[], .eps, rfl⟩
  | @sym i s c hc =>
    intro e he; cases e <;> simp [Core.shift] at he
    obtain ⟨rfl, rfl⟩ := he
    exact ⟨_, .sym hc, rfl⟩
  | seq _ _ iha ihb =>
    intro e he; cases e <;> simp [Core.shift] at he
    obtain ⟨v₁, h₁, rfl⟩ := iha _ he.1
    obtain ⟨v₂, h₂, rfl⟩ := ihb _ he.2
    exact ⟨v₁ ++ v₂, .seq h₁ h₂, by simp⟩
  | altL _ ih =>
    intro e he; cases e <;> simp [Core.shift] at he
    obtain ⟨v, h', rfl⟩ := ih _ he.1; exact ⟨v, .altL h', rfl⟩
  | altR _ ih =>
    intro e he; cases e <;> simp [Core.shift] at he
    obtain ⟨v, h', rfl⟩ := ih _ he.2; exact ⟨v, .altR h', rfl⟩
  | none => intro e he; cases e <;> simp [Core.shift] at he; exact ⟨[], .none, rfl⟩
  | some _ ih =>
    intro e he; cases e <;> simp [Core.shift] at he
    obtain ⟨v, h', rfl⟩ := ih _ he; exact ⟨v, .some h', rfl⟩
  | stop => intro e he; cases e <;> simp [Core.shift] at he; exact ⟨[], .stop, rfl⟩
  | more _ _ iha ihb =>
    intro e he
    cases e with
    | star a =>
      simp only [Core.shift, Core.star.injEq] at he
      obtain ⟨v₁, h₁, rfl⟩ := iha _ he
      obtain ⟨v₂, h₂, rfl⟩ := ihb (.star a) (by simp [Core.shift, he])
      exact ⟨v₁ ++ v₂, .more h₁ h₂, by simp⟩
    | _ => simp [Core.shift] at he
  | @tag k _ _ _ ih =>
    intro e he; cases e <;> simp [Core.shift] at he
    obtain ⟨rfl, he2⟩ := he
    obtain ⟨v, h', rfl⟩ := ih _ he2
    refine ⟨_, .tag h', ?_⟩
    simp only [List.map_cons, List.map_append, List.map_nil, Ev.shiftTags, List.cons_append]
    rw [show ∀ a : Nat, 2 * (a + n) = 2 * a + 2 * n from fun a => by omega,
      show ∀ a : Nat, 2 * a + 2 * n + 1 = 2 * a + 1 + 2 * n from fun a => by omega]

/-! ## The checks after a match, shifted -/

/-- The capture vector seen from tag `n` on: what a named pattern's checks, shifted by `n`, read. -/
def unshift (caps : Caps) (n : Nat) : Caps := (caps.toList.drop (2 * n)).toArray

theorem getD_unshift (caps : Caps) (n i : Nat) : (unshift caps n).getD i none = caps.getD (i + 2 * n) none := by
  simp only [unshift, Array.getD_eq_getD_getElem?, List.getElem?_toArray, List.getElem?_drop, Array.getElem?_toList]
  rw [Nat.add_comm]

theorem tookPart_unshift (caps : Caps) (n k : Nat) : tookPart (unshift caps n) k = tookPart caps (k + n) := by
  simp only [tookPart, getD_unshift]
  congr 2; omega

theorem capVal_unshift (w : List Char) (caps : Caps) (n : Nat) (c : CapInfo) :
    capVal w (unshift caps n) c = capVal w caps { c with tag := c.tag + n } := by
  simp only [capVal, getD_unshift]
  have h1 : 2 * c.tag + 2 * n = 2 * (c.tag + n) := by omega
  have h2 : 2 * c.tag + 1 + 2 * n = 2 * (c.tag + n) + 1 := by omega
  rw [h1, h2]

@[simp] theorem shift_range (k n : Nat) (lo hi : Int) : (PostCheck.range k lo hi).shift n = .range (k + n) lo hi := rfl
@[simp] theorem shift_conds (k n : Nat) (scope : List CapInfo) (cs : List (Expr × Option String)) :
    (PostCheck.conds k scope cs).shift n = .conds (k + n) (scope.map fun c => { c with tag := c.tag + n }) cs := rfl

theorem postChecks_shift (R : Rules) (w : List Char) (caps : Caps) (msg : Option String) (n : Nat) :
    ∀ L, postChecks R w caps msg (L.map (·.shift n)) = postChecks R w (unshift caps n) msg L
  | [] => rfl
  | .range k lo hi :: L => by
    simp only [List.map_cons, shift_range, postChecks, tookPart_unshift, capVal_unshift,
      postChecks_shift R w caps msg n L]
  | .conds k scope cs :: L => by
    have he : (scope.map fun c => ({ c with tag := c.tag + n } : CapInfo)).map (fun c => (c.name, capVal w caps c)) =
        scope.map fun c => (c.name, capVal w (unshift caps n) c) := by
      simp [List.map_map, capVal_unshift]
    simp only [List.map_cons, shift_conds, postChecks, tookPart_unshift, postChecks_shift R w caps msg n L, he]

theorem postChecks_cons_none {R : Rules} {w : List Char} {caps : Caps} {msg : Option String} {a : PostCheck}
    {L : List PostCheck} (h : postChecks R w caps msg (a :: L) = none) :
    postChecks R w caps msg [a] = none ∧ postChecks R w caps msg L = none := by
  cases a with
  | range k lo hi =>
    simp only [postChecks] at h ⊢
    split at h
    · split at h
      · split at h
        · simp_all
        · cases h
      · cases h
    · simp_all
  | conds k scope cs =>
    simp only [postChecks] at h ⊢
    split at h
    · split at h
      · cases h
      · simp_all
    · simp_all

/-- Passing the checks after a match is passing each. -/
theorem postChecks_mem_none {R : Rules} {w : List Char} {caps : Caps} {msg : Option String} :
    ∀ {L : List PostCheck}, postChecks R w caps msg L = none → ∀ pc ∈ L, postChecks R w caps msg [pc] = none
  | [], _, _, h => by cases h
  | a :: L, h, pc, hm => by
    obtain ⟨h1, h2⟩ := postChecks_cons_none h
    rcases List.mem_cons.mp hm with rfl | hm
    · exact h1
    · exact postChecks_mem_none h2 pc hm

/-! ## What a named pattern's `len` condition vouches for -/

/--
`pc` vouches that wherever tag `g` took part, tag `t` spans at most `n`
characters: passing `pc` after any match says so.
-/
def Justified (pc : PostCheck) (g t n : Nat) : Prop :=
  ∀ (R : Rules) (w : List Char) (caps : Caps) (msg : Option String), 3 ≤ R.fuel →
    postChecks R w caps msg [pc] = none → (caps.getD (2 * g) none).isSome →
    ∀ o o', caps.getD (2 * t) none = some o → caps.getD (2 * t + 1) none = some o' → o' ≤ w.length → o' ≤ o + n

/-- The spans a list of checks vouches for. -/
def JOf (L : List PostCheck) (g t n : Nat) : Prop := ∃ pc ∈ L, Justified pc g t n

theorem Justified.shift {pc : PostCheck} {g t n : Nat} (h : Justified pc g t n) (k : Nat) :
    Justified (pc.shift k) (g + k) (t + k) n := by
  intro R w caps msg hf hpc hg o o' ho ho' hw
  have hpc' : postChecks R w (unshift caps k) msg [pc] = none := by
    rw [← postChecks_shift]; exact hpc
  refine h R w (unshift caps k) msg hf hpc' ?_ o o' ?_ ?_ hw
  · rw [getD_unshift, show 2 * g + 2 * k = 2 * (g + k) by omega]; exact hg
  · rw [getD_unshift, show 2 * t + 2 * k = 2 * (t + k) by omega]; exact ho
  · rw [getD_unshift, show 2 * t + 1 + 2 * k = 2 * (t + k) + 1 by omega]; exact ho'

theorem JOf.shift {L : List PostCheck} {g t n : Nat} (h : JOf L g t n) (k : Nat) :
    JOf (L.map (·.shift k)) (g + k) (t + k) n := by
  obtain ⟨pc, hm, hj⟩ := h
  exact ⟨pc.shift k, List.mem_map_of_mem hm, hj.shift k⟩

theorem JOf.mono {L L' : List PostCheck} (hs : ∀ pc ∈ L, pc ∈ L') {g t n : Nat} (h : JOf L g t n) : JOf L' g t n :=
  let ⟨pc, hm, hj⟩ := h; ⟨pc, hs pc hm, hj⟩

/-- `len(c) <= n`, the condition length first reads (`lenBound`). -/
def lenCond (c : String) (n : Nat) : Expr := .cmp .le (.call "len" [.var c]) (.num n)

theorem lenBound_some {c : String} {e : Expr} {n : Nat} (h : lenBound c e = some n) : e = lenCond c n := by
  unfold lenBound at h
  split at h
  · next x m =>
    split at h
    · next hx => cases h; simp at hx; subst hx; rfl
    · cases h
  · cases h

theorem condsBound_some {c : String} : ∀ {es : List Expr} {n : Nat}, condsBound c es = some n →
    ∃ e ∈ es, lenBound c e = some n := by
  suffices ∀ (es : List Expr) (b : Option Nat) (n : Nat), es.foldl (fun b e => minO b (lenBound c e)) b = some n →
      b = some n ∨ ∃ e ∈ es, lenBound c e = some n by
    intro es n h
    rcases this es none n h with h | h
    · cases h
    · exact h
  intro es
  induction es with
  | nil => intro b n h; exact .inl h
  | cons e es ih =>
    intro b n h
    rcases ih _ n h with h | ⟨e', he', h'⟩
    · cases b with
      | none =>
        cases hl : lenBound c e with
        | none => simp [minO, hl] at h
        | some x =>
          simp only [minO, hl, Option.some.injEq] at h
          exact .inr ⟨e, List.mem_cons_self, by rw [hl, h]⟩
      | some a =>
        cases hl : lenBound c e with
        | none => simp only [minO, hl, Option.some.injEq] at h; exact .inl (by rw [h])
        | some x =>
          simp only [minO, hl, Option.some.injEq] at h
          by_cases hax : a ≤ x
          · exact .inl (by rw [← h, Nat.min_eq_left hax])
          · exact .inr ⟨e, List.mem_cons_self, by rw [hl, ← h, Nat.min_eq_right (by omega)]⟩
    · exact .inr ⟨e', List.mem_cons_of_mem _ he', h'⟩

/-- Evaluating `len(c) <= n` true: `c` is a text (or bytes) of at most `n` characters. -/
theorem eval_lenCond {fns : Fns} {fuel : Nat} {env : List (String × Val)} {c : String} {n : Nat}
    (hf : 3 ≤ fuel) (h : (evalExpr fns fuel env (lenCond c n)).isTrue = true) :
    (∃ s, env.lookup c = some (.text s) ∧ s.length ≤ n) ∨ (∃ k, env.lookup c = some (.bytes k) ∧ k ≤ n) := by
  obtain ⟨f, rfl⟩ : ∃ f, fuel = f + 3 := ⟨fuel - 3, by omega⟩
  cases hl : env.lookup c with
  | none => simp [lenCond, evalExpr, hl, Val.isTrue, cmpNums, Val.num?] at h
  | some v =>
    cases v <;> simp [lenCond, evalExpr, hl, Val.isTrue, CmpOp.int, cmpNums, Val.num?] at h
    · exact .inl ⟨_, rfl, by omega⟩
    · exact .inr ⟨_, rfl, by omega⟩

/--
**A named pattern's `len(c) <= n` vouches for its capture's span**: when
the conditions of the marker `g` passed, the capture `c` (tag `t`, first
in its scope) spans at most `n` characters.
-/
theorem justified_len {g t n : Nat} {c : String} {int : Bool} {rest : List CapInfo}
    {cs : List (Expr × Option String)} {m : Option String} (hm : (lenCond c n, m) ∈ cs) :
    Justified (.conds g (⟨c, t, int⟩ :: rest) cs) g t n := by
  intro R w caps msg hf hpc hg o o' ho ho' hw
  simp only [postChecks] at hpc
  have htp : tookPart caps g = true := hg
  rw [htp] at hpc
  simp only [ite_true] at hpc
  split at hpc
  · cases hpc
  · next hfind =>
    have hall := List.find?_eq_none.mp hfind _ hm
    simp only [Bool.not_eq_false, Bool.not_eq_eq_eq_not, Bool.not_true] at hall
    have hall' : (evalExpr R.fns R.fuel ((⟨c, t, int⟩ :: rest).map fun ci => (ci.name, capVal w caps ci))
        (lenCond c n)).isTrue = true := by simpa using hall
    rcases eval_lenCond hf hall' with ⟨s, hs, hsn⟩ | ⟨k, hk, _⟩
    · simp only [List.map_cons, List.lookup_cons, beq_self_eq_true, Option.some.injEq] at hs
      unfold capVal at hs
      rw [ho, ho'] at hs
      cases int
      · simp only [Bool.false_eq_true, ite_false, Val.text.injEq] at hs
        subst hs
        simp at hsn
        omega
      · simp at hs
    · simp only [List.map_cons, List.lookup_cons, beq_self_eq_true, Option.some.injEq] at hk
      unfold capVal at hk
      rw [ho, ho'] at hk
      cases int <;> simp at hk

/-! ## Spans and `WithinB` -/

/-- In the reading `u`: when tag `g` is crossed, tag `t` closes at most `n` characters after it opens. -/
def SpanG (u : List Ev) (g t n : Nat) : Prop :=
  (Ev.offsets.go (2 * g) u 0).isSome → ∀ o o', Ev.offsets.go (2 * t) u 0 = some o →
    Ev.offsets.go (2 * t + 1) u 0 = some o' → o' ≤ o + n

/-- Every reading of `e` in which the spans `J` vouches for hold has at most `n` characters. -/
def WithinB (J : Nat → Nat → Nat → Prop) (n : Option Nat) (e : Core) : Prop :=
  ∀ m, n = some m → ∀ u, Reads e u → (∀ g t n', J g t n' → SpanG u g t n') → (Ev.text u).length ≤ m

theorem withinB_of_within {J : Nat → Nat → Nat → Prop} {n : Option Nat} {e : Core} (h : Within n e) :
    WithinB J n e := fun m hm u hu _ => h m hm _ ⟨u, hu, rfl⟩

theorem WithinB.mono {J J' : Nat → Nat → Nat → Prop} {n : Option Nat} {e : Core} (h : WithinB J n e)
    (hJ : ∀ g t n, J g t n → J' g t n) : WithinB J' n e :=
  fun m hm u hu hs => h m hm u hu fun g t n' hj => hs g t n' (hJ g t n' hj)

theorem withinB_none (J : Nat → Nat → Nat → Prop) (e : Core) : WithinB J none e := fun _ h => by cases h

theorem withinB_minO {J : Nat → Nat → Nat → Prop} {n m : Option Nat} {e : Core} (h₁ : WithinB J n e)
    (h₂ : WithinB J m e) : WithinB J (minO n m) e := by
  intro x hx u hu hs
  cases n <;> cases m <;> simp only [minO, reduceCtorEq, Option.some.injEq] at hx
  · exact h₂ x (congrArg some hx) u hu hs
  · exact h₁ x (congrArg some hx) u hu hs
  · have := h₁ _ rfl u hu hs; have := h₂ _ rfl u hu hs; omega

/-- Without tags, a span is never in question. -/
theorem within_of_untagged {J : Nat → Nat → Nat → Prop} {n : Option Nat} {e : Core} (hu : e.Untagged)
    (h : WithinB J n e) : Within n e := by
  rintro m hm w ⟨u, hr, rfl⟩
  refine h m hm u hr fun g t n' _ hg => ?_
  rw [offsets_go_none u 0 _ (by rw [reads_untagged hr hu]; simp)] at hg; cases hg

theorem spanG_prefix {u v : List Ev} {g t n : Nat} (h : SpanG (u ++ v) g t n) : SpanG u g t n := by
  intro hg o o' ho ho'
  obtain ⟨x, hx⟩ := Option.isSome_iff_exists.mp hg
  exact h (by rw [go_append, hx]; rfl) o o' (by rw [go_append, ho]; rfl) (by rw [go_append, ho']; rfl)

theorem spanG_suffix {a b : Core} {u v : List Ev} (ha : Reads a u) (hsa : a.StarsUntagged) (hb : Reads b v)
    (hsb : b.StarsUntagged) (hnd : (a.tagList ++ b.tagList).Nodup) {g t n : Nat} (h : SpanG (u ++ v) g t n) :
    SpanG v g t n := by
  intro hg o o' ho ho'
  have hg' : (Ev.offsets.go (2 * g) (u ++ v) 0).isSome := by
    rw [go_append]
    cases hgu : Ev.offsets.go (2 * g) u 0 with
    | some _ => rfl
    | none =>
      rw [Option.none_or, go_start]
      obtain ⟨x, hx⟩ := Option.isSome_iff_exists.mp hg
      rw [hx]; rfl
  have ht : t ∈ b.tagList := by have := tag_of_go hb hsb ho; simpa using this
  have hta : t ∉ a.tagList := fun h' => (List.nodup_append.mp hnd).2.2 _ h' _ ht rfl
  obtain ⟨n1, n2⟩ := not_mem_tgs ha hsa hta
  have := h hg' (o + (Ev.text u).length) (o' + (Ev.text u).length)
    (by rw [go_append, offsets_go_none u _ _ n1, Option.none_or, go_start, ho]; rfl)
    (by rw [go_append, offsets_go_none u _ _ n2, Option.none_or, go_start, ho']; rfl)
  omega

theorem withinB_seq {J : Nat → Nat → Nat → Prop} {n m : Option Nat} {a b : Core} (ha : WithinB J n a)
    (hb : WithinB J m b) (hsa : a.StarsUntagged) (hsb : b.StarsUntagged) (hnd : (a.tagList ++ b.tagList).Nodup) :
    WithinB J (addO n m) (.seq a b) := by
  intro x hx u hu hs
  cases n <;> cases m <;> simp only [addO, reduceCtorEq, Option.some.injEq] at hx
  cases hu with
  | seq h₁ h₂ =>
    have := ha _ rfl _ h₁ fun g t n' hj => spanG_prefix (hs g t n' hj)
    have := hb _ rfl _ h₂ fun g t n' hj => spanG_suffix h₁ hsa h₂ hsb hnd (hs g t n' hj)
    rw [Ev.text_append, List.length_append]; omega

theorem withinB_alt {J : Nat → Nat → Nat → Prop} {n m : Option Nat} {a b : Core} (ha : WithinB J n a)
    (hb : WithinB J m b) : WithinB J (maxO n m) (.alt a b) := by
  intro x hx u hu hs
  cases n <;> cases m <;> simp only [maxO, reduceCtorEq, Option.some.injEq] at hx
  cases hu with
  | altL h => have := ha _ rfl _ h hs; omega
  | altR h => have := hb _ rfl _ h hs; omega

theorem withinB_opt {J : Nat → Nat → Nat → Prop} {n : Option Nat} {a : Core} (ha : WithinB J n a) :
    WithinB J n (.opt a) := by
  intro x hx u hu hs
  cases hu with
  | none => exact Nat.zero_le _
  | some h => exact ha x hx _ h hs

/-- The spans of the tags inside `a`, in a reading of `.tag k a`, are those of its reading of `a`. -/
theorem spanG_tag {k : Nat} {a : Core} {u : List Ev} (hu : Reads a u) (hsa : a.StarsUntagged)
    (hk : k ∉ a.tagList) {g t n : Nat} (h : SpanG (.tg (2 * k) :: u ++ [.tg (2 * k + 1)]) g t n) : SpanG u g t n := by
  have red : ∀ j, j / 2 ≠ k → Ev.offsets.go j (.tg (2 * k) :: u ++ [.tg (2 * k + 1)]) 0 = Ev.offsets.go j u 0 := by
    intro j hj
    have e1 : (2 * k == j) = false := by simp; omega
    have e2 : (2 * k + 1 == j) = false := by simp; omega
    simp only [List.cons_append, Ev.offsets.go, e1, Bool.false_eq_true, ite_false]
    rw [go_append]
    simp only [Ev.offsets.go, e2, Bool.false_eq_true, ite_false, Option.or_none]
  intro hg o o' ho ho'
  obtain ⟨x, hx⟩ := Option.isSome_iff_exists.mp hg
  have hgk : g ≠ k := fun he => hk (he ▸ by simpa using tag_of_go hu hsa hx)
  have htk : t ≠ k := fun he => hk (he ▸ by simpa using tag_of_go hu hsa ho)
  refine h ?_ o o' ?_ ?_
  · rw [red _ (by omega), hx]; rfl
  · rw [red _ (by omega), ho]
  · rw [red _ (by omega), ho']

theorem withinB_tag {J : Nat → Nat → Nat → Prop} {n : Option Nat} {k : Nat} {a : Core} (hk : k ∉ a.tagList)
    (hsa : a.StarsUntagged) (ha : WithinB J n a) : WithinB J n (.tag k a) := by
  intro x hx u hu hs
  cases hu with
  | tag h =>
    have := ha x hx _ h fun g t n' hj => spanG_tag h hsa hk (hs g t n' hj)
    simpa using this

/-- A tag `g` around a tag `t` whose span `J` bounds: the text is at most that long. -/
theorem withinB_tag2 {J : Nat → Nat → Nat → Prop} {g t n : Nat} {a : Core} (hJ : J g t n) (hgt : g ≠ t)
    (ht : t ∉ a.tagList) (hsa : a.StarsUntagged) : WithinB J (some n) (.tag g (.tag t a)) := by
  intro x hx u hu hs
  have hnx : n = x := Option.some.inj hx
  subst hnx
  cases hu with
  | tag h =>
    cases h with
    | @tag _ _ v hv =>
      have hsp := hs g t n hJ
      have e1 : (2 * g == 2 * t) = false := by simp; omega
      have e2 : (2 * g == 2 * t + 1) = false := by simp; omega
      have e3 : (2 * t == 2 * t + 1) = false := by simp
      have n2 := (not_mem_tgs hv hsa ht).2
      have ho : Ev.offsets.go (2 * t) (.tg (2 * g) :: (.tg (2 * t) :: v ++ [.tg (2 * t + 1)]) ++ [.tg (2 * g + 1)]) 0
          = some 0 := by simp [Ev.offsets.go, e1]
      have ho' : Ev.offsets.go (2 * t + 1)
          (.tg (2 * g) :: (.tg (2 * t) :: v ++ [.tg (2 * t + 1)]) ++ [.tg (2 * g + 1)]) 0
          = some (Ev.text v).length := by
        simp only [List.cons_append, List.append_assoc, Ev.offsets.go, e2, e3, Bool.false_eq_true, ite_false]
        rw [go_append, offsets_go_none v _ _ n2, Option.none_or]
        simp [Ev.offsets.go]
      have := hsp (by simp [Ev.offsets.go]) 0 _ ho ho'
      simpa using this

theorem withinB_shift {J J' : Nat → Nat → Nat → Prop} {n : Option Nat} {e : Core} (h : WithinB J n e) (k : Nat)
    (hJ : ∀ g t n', J g t n' → J' (g + k) (t + k) n') : WithinB J' n (e.shift k) := by
  intro x hx u hu hs
  obtain ⟨v, hv, rfl⟩ := reads_shift_ev k hu e rfl
  rw [text_shiftTags]
  refine h x hx v hv fun g t n' hj hg o o' ho ho' => ?_
  have hsp := hs _ _ _ (hJ g t n' hj)
  have r : ∀ j, 2 * (j + k) = 2 * j + 2 * k := fun j => by omega
  have r' : ∀ j, 2 * (j + k) + 1 = (2 * j + 1) + 2 * k := fun j => by omega
  refine hsp ?_ o o' ?_ ?_
  · rw [r, go_shiftTags]; exact hg
  · rw [r, go_shiftTags]; exact ho
  · rw [r', go_shiftTags]; exact ho'

end Haus.RuleLang
