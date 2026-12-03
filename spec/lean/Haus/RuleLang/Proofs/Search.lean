import Haus.RuleLang.Proofs.Match

/-!
# The ambiguity search, against two paths over one text

`Auto.ambiguous` runs a worklist search over pair states `(p, q, d)`
(`Auto.search`), stepping with `Auto.pairStep`. This file proves, for any
automaton whose edges lead to positions in range and whose `pairStep`
steps exactly on shared characters:

* the search visits exactly the pair states reachable from the start and
  answers whether one of them can end two ways (`search_iff`); its fuel
  never runs out;
* such a pair state exists exactly when two different paths read one text
  (`ambiguous_iff_twoPaths`).

`Haus.RuleLang.Proofs.Ambiguity` discharges the hypotheses for `Core.auto`.
-/

namespace Haus.RuleLang
open Haus

namespace Auto

/-! ## Pair states and their table -/

abbrev PState := Option Nat × Option Nat × Bool

/-- Both positions of a pair state are in range. -/
def ValidPair (A : Auto) (x : PState) : Prop := stateNum x.1 ≤ A.size ∧ stateNum x.2.1 ≤ A.size

def pairIdx (A : Auto) (x : PState) : Nat := A.pairIndex x.1 x.2.1 x.2.2

def numStates (A : Auto) : Nat := 2 * (A.size + 1) * (A.size + 1)

theorem stateNum_inj {p q : Option Nat} (h : stateNum p = stateNum q) : p = q := by
  cases p <;> cases q <;> simp_all [stateNum]

theorem pairIdx_lt {A : Auto} {x : PState} (h : A.ValidPair x) : A.pairIdx x < A.numStates := by
  obtain ⟨p, q, d⟩ := x
  simp only [ValidPair, pairIdx, pairIndex, numStates] at h ⊢
  have h1 : stateNum p * (A.size + 1) + (A.size + 1) ≤ (A.size + 1) * (A.size + 1) := by
    have := Nat.mul_le_mul_right (A.size + 1) (show stateNum p + 1 ≤ A.size + 1 by omega)
    simpa [Nat.add_mul] using this
  have h2 : 2 * (A.size + 1) * (A.size + 1) = 2 * ((A.size + 1) * (A.size + 1)) := Nat.mul_assoc ..
  rw [h2]
  split <;> omega

theorem pairIdx_inj {A : Auto} {x y : PState} (hx : A.ValidPair x) (hy : A.ValidPair y)
    (h : A.pairIdx x = A.pairIdx y) : x = y := by
  obtain ⟨p, q, d⟩ := x
  obtain ⟨p', q', d'⟩ := y
  simp only [ValidPair, pairIdx, pairIndex] at hx hy h
  generalize hS : A.size + 1 = S at hx hy h
  generalize ha : stateNum p = a at hx h
  generalize hb : stateNum q = b at hx h
  generalize ha' : stateNum p' = a' at hy h
  generalize hb' : stateNum q' = b' at hy h
  have hd : d = d' := by cases d <;> cases d' <;> simp at h ⊢ <;> omega
  subst hd
  have hX : a * S + b = a' * S + b' := by cases d <;> simp at h <;> omega
  have hS0 : 0 < S := by omega
  have hdiv : (S * a + b) / S = (S * a' + b') / S := by rw [Nat.mul_comm S, Nat.mul_comm S, hX]
  have hmod : (S * a + b) % S = (S * a' + b') % S := by rw [Nat.mul_comm S, Nat.mul_comm S, hX]
  rw [Nat.mul_add_div hS0, Nat.mul_add_div hS0, Nat.div_eq_of_lt (by omega), Nat.div_eq_of_lt (by omega)] at hdiv
  rw [Nat.mul_add_mod, Nat.mul_add_mod, Nat.mod_eq_of_lt (by omega), Nat.mod_eq_of_lt (by omega)] at hmod
  simp only [Nat.add_zero] at hdiv
  subst hdiv hmod
  rw [stateNum_inj (ha.trans ha'.symm), stateNum_inj (hb.trans hb'.symm)]

/-! ## Reachable pair states -/

/-- The pair states the search can reach from the start. -/
inductive Reach (A : Auto) : PState → Prop
  | init : Reach A (none, none, false)
  | next {p q : Option Nat} {d : Bool} {x : PState} : Reach A (p, q, d) → x ∈ A.pairStep p q d → Reach A x

/-- Every edge leads to a position in range. -/
def OutInRange (A : Auto) : Prop := ∀ s q t, (q, t) ∈ A.out s → q < A.size

theorem mem_pairStep {A : Auto} {p q : Option Nat} {d : Bool} {x : PState} (h : x ∈ A.pairStep p q d) :
    ∃ e ∈ A.out p, ∃ e' ∈ A.out q, x = pairOf d e e' := by
  simp only [pairStep, List.mem_filterMap] at h
  obtain ⟨⟨i, j⟩, _, hx⟩ := h
  split at hx
  · next e e' he he' =>
    simp only [Option.some.injEq] at hx
    exact ⟨e, by simpa using Array.mem_of_getElem? he, e', by simpa using Array.mem_of_getElem? he', hx.symm⟩
  · simp at hx

theorem pairOf_valid {A : Auto} {d : Bool} {e e' : Nat × List Nat} (he : e.1 < A.size) (he' : e'.1 < A.size) :
    A.ValidPair (pairOf d e e') := by
  obtain ⟨p', t⟩ := e
  obtain ⟨q', t'⟩ := e'
  simp only [pairOf]
  split <;> simp [ValidPair, stateNum] <;> omega

theorem pairStep_valid {A : Auto} (hv : A.OutInRange) {p q : Option Nat} {d : Bool} {x : PState}
    (h : x ∈ A.pairStep p q d) : A.ValidPair x := by
  obtain ⟨e, he, e', he', rfl⟩ := mem_pairStep h
  exact pairOf_valid (hv _ _ _ he) (hv _ _ _ he')

theorem reach_valid {A : Auto} (hv : A.OutInRange) {x : PState} (h : A.Reach x) : A.ValidPair x := by
  cases h with
  | init => simp [ValidPair, stateNum]
  | next _ hx => exact pairStep_valid hv hx

/-! ## The search -/

def seen? (A : Auto) (seen : Array Bool) (x : PState) : Bool := seen.getD (A.pairIdx x) true

/-- The step function of `search`'s inner fold, by name. -/
def pushStep (A : Auto) : Array Bool × List PState → PState → Array Bool × List PState :=
  fun (seen, work) s@(p', q', d') =>
    let i := A.pairIndex p' q' d'
    if seen.getD i true then (seen, work) else (seen.set! i true, s :: work)

theorem pushStep_eq (A : Auto) (seen : Array Bool) (work : List PState) (y : PState) :
    A.pushStep (seen, work) y =
      if seen.getD (A.pairIdx y) true then (seen, work) else (seen.set! (A.pairIdx y) true, y :: work) := by
  obtain ⟨p, q, d⟩ := y; rfl

theorem search_succ (A : Auto) (fuel : Nat) (p q : Option Nat) (d : Bool) (work : List PState)
    (seen : Array Bool) :
    A.search (fuel + 1) ((p, q, d) :: work) seen =
      if A.endsTwo p q d then true
      else A.search fuel ((A.pairStep p q d).foldl A.pushStep (seen, work)).2
        ((A.pairStep p q d).foldl A.pushStep (seen, work)).1 := rfl

/-- What holds of the worklist and the table of seen states at each call of `search`. -/
structure SearchInv (A : Auto) (fuel : Nat) (work : List PState) (seen : Array Bool) : Prop where
  size_eq : seen.size = A.numStates
  reach : ∀ x ∈ work, A.Reach x
  /-- Every seen state is waiting, or done: it can't end two ways and its successors are seen. -/
  closed : ∀ x, A.ValidPair x → A.seen? seen x = true →
    x ∈ work ∨ (A.endsTwo x.1 x.2.1 x.2.2 = false ∧ ∀ y ∈ A.pairStep x.1 x.2.1 x.2.2, A.seen? seen y = true)
  start : A.seen? seen (none, none, false) = true
  /-- Every call takes one item, and an item is pushed only when its state is first seen. -/
  fuel_ok : seen.count false + work.length < fuel

theorem seen?_set {A : Auto} {seen : Array Bool} {x y : PState} (hx : A.ValidPair x) (hy : A.ValidPair y)
    (hs : seen.size = A.numStates) :
    A.seen? (seen.set! (A.pairIdx y) true) x = (if x = y then true else A.seen? seen x) := by
  simp only [seen?, Array.set!_eq_setIfInBounds, Array.getD_eq_getD_getElem?, Array.getElem?_setIfInBounds]
  by_cases hxy : x = y
  · subst hxy; simp [hs, pairIdx_lt hx]
  · have : A.pairIdx y ≠ A.pairIdx x := fun h => hxy (pairIdx_inj hx hy h.symm)
    simp [hxy, this]

/--
One round of the search: the successors `L` of the popped state, each
pushed and marked when unseen. Stated for any step function `f` that does
this, so that it applies to the lambda inside `search` as written.
-/
theorem pushNew_spec (A : Auto) (f : Array Bool × List PState → PState → Array Bool × List PState)
    (hf : ∀ seen work y, f (seen, work) y =
      if seen.getD (A.pairIdx y) true then (seen, work) else (seen.set! (A.pairIdx y) true, y :: work)) :
    ∀ (L : List PState) (seen : Array Bool) (work : List PState), (∀ y ∈ L, A.ValidPair y) →
      seen.size = A.numStates →
      (L.foldl f (seen, work)).1.size = A.numStates ∧
      (∀ z ∈ (L.foldl f (seen, work)).2, z ∈ work ∨ z ∈ L) ∧
      (∀ z ∈ work, z ∈ (L.foldl f (seen, work)).2) ∧
      (∀ x, A.ValidPair x → A.seen? seen x = true → A.seen? (L.foldl f (seen, work)).1 x = true) ∧
      (∀ y ∈ L, A.seen? (L.foldl f (seen, work)).1 y = true) ∧
      (∀ x, A.ValidPair x → A.seen? (L.foldl f (seen, work)).1 x = true →
        A.seen? seen x = true ∨ x ∈ (L.foldl f (seen, work)).2) ∧
      (L.foldl f (seen, work)).1.count false + (L.foldl f (seen, work)).2.length =
        seen.count false + work.length
  | [], seen, work, _, hs =>
    ⟨hs, fun z h => .inl h, fun z h => h, fun _ _ h => h, fun _ h => absurd h List.not_mem_nil,
      fun _ _ h => .inl h, rfl⟩
  | y :: L, seen, work, hL, hs => by
    have hy := hL y (List.mem_cons_self ..)
    have hL' : ∀ z ∈ L, A.ValidPair z := fun z h => hL z (List.mem_cons_of_mem _ h)
    have hlt : A.pairIdx y < seen.size := hs ▸ pairIdx_lt hy
    simp only [List.foldl_cons, hf]
    by_cases hseen : seen.getD (A.pairIdx y) true = true
    · simp only [hseen, ite_true]
      obtain ⟨h1, h2, h3, h4, h5, h6, h7⟩ := pushNew_spec A f hf L seen work hL' hs
      refine ⟨h1, fun z hz => ?_, h3, h4, fun z hz => ?_, h6, h7⟩
      · rcases h2 z hz with h | h
        · exact .inl h
        · exact .inr (List.mem_cons_of_mem _ h)
      · rcases List.mem_cons.mp hz with rfl | hz
        · exact h4 _ hy hseen
        · exact h5 z hz
    · simp only [hseen, Bool.false_eq_true, ite_false]
      have hs' : (seen.set! (A.pairIdx y) true).size = A.numStates := by simp [hs]
      obtain ⟨h1, h2, h3, h4, h5, h6, h7⟩ := pushNew_spec A f hf L _ (y :: work) hL' hs'
      refine ⟨h1, fun z hz => ?_, fun z hz => h3 z (List.mem_cons_of_mem _ hz), fun x hx h => ?_,
        fun z hz => ?_, fun x hx h => ?_, ?_⟩
      · rcases h2 z hz with h | h
        · rcases List.mem_cons.mp h with rfl | h
          · exact .inr (List.mem_cons_self ..)
          · exact .inl h
        · exact .inr (List.mem_cons_of_mem _ h)
      · refine h4 x hx ?_
        rw [seen?_set hx hy hs]; split <;> simp_all
      · rcases List.mem_cons.mp hz with rfl | hz
        · exact h4 _ hy (by rw [seen?_set hy hy hs]; simp)
        · exact h5 z hz
      · rcases h6 x hx h with h | h
        · rw [seen?_set hx hy hs] at h
          split at h
          · next hxy => subst hxy; exact .inr (h3 _ (List.mem_cons_self ..))
          · exact .inl h
        · exact .inr h
      · rw [h7]
        have hf' : seen[A.pairIdx y] = false := by
          simp only [Array.getD_eq_getD_getElem?, Array.getElem?_eq_getElem hlt, Option.getD_some] at hseen
          simpa using hseen
        rw [Array.set!_eq_setIfInBounds, Array.setIfInBounds, dite_eq_left_of_eq_true (eq_true hlt), Array.count_set hlt]
        simp only [hf', beq_self_eq_true, ite_true, Bool.true_beq, Bool.false_eq_true, ite_false,
          Nat.add_zero, List.length_cons]
        have : 0 < seen.count false := by
          rw [Array.count_pos_iff, ← hf']; exact Array.getElem_mem hlt
        omega

/-- The search answers whether some reachable pair state can end two ways. -/
theorem search_iff (A : Auto) (hv : A.OutInRange) :
    ∀ (fuel : Nat) (work : List PState) (seen : Array Bool), A.SearchInv fuel work seen →
      (A.search fuel work seen = true ↔ ∃ x, A.Reach x ∧ A.endsTwo x.1 x.2.1 x.2.2 = true)
  | 0, _, _, h => absurd h.fuel_ok (Nat.not_lt_zero _)
  | fuel + 1, [], seen, h => by
    simp only [search, Bool.false_eq_true, false_iff, not_exists, not_and]
    -- Every reachable state is seen, hence done.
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
    rw [search_succ]
    by_cases he : A.endsTwo p q d = true
    · simp only [he, ite_true, true_iff]; exact ⟨_, hx, he⟩
    · simp only [he, Bool.false_eq_true, ite_false]
      have hL : ∀ y ∈ A.pairStep p q d, A.ValidPair y := fun y hy => pairStep_valid hv hy
      obtain ⟨h1, h2, h3, h4, h5, h6, h7⟩ :=
        pushNew_spec A A.pushStep (pushStep_eq A) (A.pairStep p q d) seen work hL h.size_eq
      refine search_iff A hv fuel _ _
        ⟨h1, fun z hz => ?_, fun z hz hs => ?_, h4 _ (by simp [ValidPair, stateNum]) h.start, ?_⟩
      · rcases h2 z hz with h' | h'
        · exact h.reach z (List.mem_cons_of_mem _ h')
        · exact .next hx h'
      · rcases h6 z hz hs with h' | h'
        · rcases h.closed z hz h' with h'' | ⟨hno, hsucc⟩
          · rcases List.mem_cons.mp h'' with rfl | h''
            · exact .inr ⟨by simpa using he, h5⟩
            · exact .inl (h3 z h'')
          · exact .inr ⟨hno, fun y hy => h4 y (pairStep_valid hv hy) (hsucc y hy)⟩
        · exact .inl h'
      · have := h.fuel_ok
        simp only [List.length_cons] at this
        omega

/-- **The search is exact**: `ambiguous` is true when some reachable pair state can end two ways, and only then. -/
theorem ambiguous_iff_reach (A : Auto) (hv : A.OutInRange) :
    A.ambiguous = true ↔ ∃ x, A.Reach x ∧ A.endsTwo x.1 x.2.1 x.2.2 = true := by
  have hinit : A.ValidPair (none, none, false) := by simp [ValidPair, stateNum]
  have hlt := pairIdx_lt hinit
  have hset : ∀ x, A.ValidPair x →
      A.seen? ((Array.replicate A.numStates false).set! (A.pairIdx (none, none, false)) true) x =
        (if x = (none, none, false) then true else A.seen? (Array.replicate A.numStates false) x) :=
    fun x hx => seen?_set hx hinit (by simp)
  refine search_iff A hv _ _ _ ⟨by simp [numStates], fun z hz => ?_, fun z hz hs => ?_, ?_, ?_⟩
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


/-! ## Pair states and two paths over one text -/

/-- Two different paths read one text: the automaton's own form of ambiguity. -/
def TwoPaths (A : Auto) : Prop :=
  ∃ u v, Path A.edges none u ∧ Path A.edges none v ∧ Ev.text u = Ev.text v ∧ u ≠ v

/-- `pairStep` steps on exactly the pairs of edges whose targets read a common character. -/
def StepsOnChars (A : Auto) : Prop :=
  ∀ p q d x, x ∈ A.pairStep p q d ↔
    ∃ e ∈ A.out p, ∃ e' ∈ A.out q, (∃ c, A.edges.ok e.1 c ∧ A.edges.ok e'.1 c) ∧ x = pairOf d e e'

theorem pairOf_cases (d : Bool) (p' q' : Nat) (t t' : List Nat) :
    pairOf d (p', t) (q', t') = (some p', some q', (d || p' != q' || t != t')) ∨
      ((d || p' != q' || t != t') = true ∧ pairOf d (p', t) (q', t') = (some q', some p', true)) := by
  simp only [pairOf]
  split
  · next h => simp only [Bool.and_eq_true, decide_eq_true_eq] at h; exact .inr ⟨h.1, by rw [h.1]⟩
  · exact .inl rfl

theorem endsTwo_iff (A : Auto) (p q : Option Nat) (d : Bool) :
    A.endsTwo p q d = true ↔ ∃ t ∈ A.finals p, ∃ t' ∈ A.finals q, (d || t != t') = true := by
  simp [endsTwo, List.any_eq_true]

theorem tagEvs_inj : ∀ {t t' : List Nat}, tagEvs t = tagEvs t' → t = t'
  | [], [], _ => rfl
  | k :: t, k' :: t', h => by
    simp only [tagEvs_cons, List.cons.injEq, Ev.tg.injEq] at h
    rw [h.1, tagEvs_inj h.2]
  | [], _ :: _, h | _ :: _, [], h => by simp [tagEvs] at h

def Ev.isTg : Ev → Bool
  | .tg _ => true
  | .chr _ _ => false

/-- An event list without its trailing tags. -/
def dropTags (u : List Ev) : List Ev := (u.reverse.dropWhile Ev.isTg).reverse

theorem dropTags_append_tags (u : List Ev) (t : List Nat) : dropTags (u ++ tagEvs t) = dropTags u := by
  simp only [dropTags, List.reverse_append]
  rw [List.dropWhile_append_of_pos]
  intro a ha
  simp only [tagEvs, List.mem_reverse, List.mem_map] at ha
  obtain ⟨_, _, rfl⟩ := ha; rfl

theorem Pre.dropTags_eq {E : Edges} {s : Option Nat} {ρ : List Ev} (h : Pre E s ρ) : dropTags ρ = ρ := by
  cases h with
  | start => rfl
  | step => simp [Haus.RuleLang.Auto.dropTags, Ev.isTg]

theorem Pre.tags_inj {E : Edges} {s s' : Option Nat} {ρ ρ' : List Ev} {t t' : List Nat}
    (h : Pre E s ρ) (h' : Pre E s' ρ') (he : ρ ++ tagEvs t = ρ' ++ tagEvs t') : ρ = ρ' ∧ t = t' := by
  have : ρ = ρ' := by
    have := congrArg dropTags he
    rwa [dropTags_append_tags, dropTags_append_tags, Pre.dropTags_eq h, Pre.dropTags_eq h'] at this
  subst this
  exact ⟨rfl, tagEvs_inj (List.append_cancel_left he)⟩

theorem Pre.step_inj {E : Edges} {s s' : Option Nat} {ρ ρ' : List Ev} {t t' : List Nat} {q q' : Nat}
    {c c' : Char} (h : Pre E s ρ) (h' : Pre E s' ρ')
    (he : ρ ++ tagEvs t ++ [.chr q c] = ρ' ++ tagEvs t' ++ [.chr q' c']) : ρ = ρ' ∧ t = t' ∧ q = q' := by
  obtain ⟨h1, h2⟩ := List.append_inj' he rfl
  simp only [List.cons.injEq, Ev.chr.injEq, and_true] at h2
  obtain ⟨hr, ht⟩ := Pre.tags_inj h h' h1
  exact ⟨hr, ht, h2.1⟩

/-- Two paths over one text, walked in step, reach a pair state that can end two ways. -/
theorem lockstep (A : Auto) (hsteps : A.StepsOnChars) :
    ∀ (n : Nat) (p q : Option Nat) (d : Bool) (u v : List Ev), (Ev.text u).length = n → A.Reach (p, q, d) →
      Path A.edges p u → Path A.edges q v → Ev.text u = Ev.text v → (d = true ∨ u ≠ v) →
      ∃ x, A.Reach x ∧ A.endsTwo x.1 x.2.1 x.2.2 = true := by
  intro n
  induction n with
  | zero =>
    intro p q d u v hn hr hu hv ht hd
    cases hu with
    | @fin _ t hf =>
      cases hv with
      | @fin _ t' hf' =>
        refine ⟨_, hr, (endsTwo_iff A p q d).mpr ⟨t, hf, t', hf', ?_⟩⟩
        rcases hd with rfl | hd
        · rfl
        · have : t ≠ t' := fun h => hd (by rw [h])
          simp [this]
      | step => simp at ht
    | step => simp at hn
  | succ m ih =>
    intro p q d u v hn hr hu hv ht hd
    cases hu with
    | fin => simp at hn
    | @step _ q₁ t c u' ho hk hu' =>
      cases hv with
      | fin => simp at ht
      | @step _ q₂ t' c' v' ho' hk' hv' =>
        simp only [Ev.text_append, Ev.text_tagEvs, Ev.text_chr, List.nil_append, List.cons.injEq] at ht
        obtain ⟨rfl, ht⟩ := ht
        simp only [Ev.text_append, Ev.text_tagEvs, Ev.text_chr, List.nil_append, List.length_cons,
          Nat.add_right_cancel_iff] at hn
        have hx := (hsteps p q d _).mpr ⟨(q₁, t), ho, (q₂, t'), ho', ⟨c, hk, hk'⟩, rfl⟩
        rcases pairOf_cases d q₁ q₂ t t' with he | ⟨hd', he⟩
        · rw [he] at hx
          refine ih _ _ _ u' v' hn (.next hr hx) hu' hv' ht ?_
          by_cases hd' : (d || q₁ != q₂ || t != t') = true
          · exact .inl hd'
          · simp only [Bool.or_eq_true, bne_iff_ne, ne_eq, not_or, Decidable.not_not, Bool.not_eq_true] at hd'
            obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hd'
            rcases hd with h | h
            · exact absurd h (by simp)
            · exact .inr fun h' => h (by rw [h'])
        · rw [he] at hx
          exact ih _ _ _ v' u' (by rw [← ht]; exact hn) (.next hr hx) hv' hu' ht.symm (.inl rfl)

/-- A reachable pair state is the end of two path prefixes over one text, equal exactly when the flag is down. -/
theorem reach_prefixes (A : Auto) (hsteps : A.StepsOnChars) {x : PState} (h : A.Reach x) :
    ∃ ρ₁ ρ₂, Pre A.edges x.1 ρ₁ ∧ Pre A.edges x.2.1 ρ₂ ∧ Ev.text ρ₁ = Ev.text ρ₂ ∧ (ρ₁ = ρ₂ ↔ x.2.2 = false) := by
  induction h with
  | init => exact ⟨[], [], .start, .start, rfl, by simp⟩
  | @next p q d x hr hx ih =>
    obtain ⟨ρ₁, ρ₂, h₁, h₂, ht, hd⟩ := ih
    obtain ⟨⟨q₁, t⟩, ho, ⟨q₂, t'⟩, ho', ⟨c, hk, hk'⟩, rfl⟩ := (hsteps p q d x).mp hx
    have s₁ : Pre A.edges (some q₁) (ρ₁ ++ tagEvs t ++ [.chr q₁ c]) := .step h₁ ho hk
    have s₂ : Pre A.edges (some q₂) (ρ₂ ++ tagEvs t' ++ [.chr q₂ c]) := .step h₂ ho' hk'
    have hte : Ev.text (ρ₁ ++ tagEvs t ++ [.chr q₁ c]) = Ev.text (ρ₂ ++ tagEvs t' ++ [.chr q₂ c]) := by
      simp [ht]
    have key : (ρ₁ ++ tagEvs t ++ [.chr q₁ c] = ρ₂ ++ tagEvs t' ++ [.chr q₂ c]) ↔
        (d || q₁ != q₂ || t != t') = false := by
      simp only [Bool.or_eq_false_iff, bne_eq_false_iff_eq]
      constructor
      · intro he
        obtain ⟨hr, ht', hq⟩ := Pre.step_inj h₁ h₂ he
        exact ⟨⟨hd.mp hr, hq⟩, ht'⟩
      · rintro ⟨⟨hd', rfl⟩, rfl⟩
        rw [hd.mpr hd']
    rcases pairOf_cases d q₁ q₂ t t' with he | ⟨hd', he⟩
    · rw [he]; exact ⟨_, _, s₁, s₂, hte, key⟩
    · rw [he]
      refine ⟨_, _, s₂, s₁, hte.symm, ?_⟩
      simp only [Bool.true_eq_false, iff_false]
      intro h; exact absurd (key.mp h.symm) (by rw [hd']; simp)

/-- A reachable pair state can end two ways exactly when two different paths read one text. -/
theorem reach_iff_twoPaths (A : Auto) (hsteps : A.StepsOnChars) :
    (∃ x, A.Reach x ∧ A.endsTwo x.1 x.2.1 x.2.2 = true) ↔ A.TwoPaths := by
  constructor
  · rintro ⟨⟨p, q, d⟩, hr, he⟩
    obtain ⟨ρ₁, ρ₂, h₁, h₂, ht, hd⟩ := reach_prefixes A hsteps hr
    obtain ⟨t, hf, t', hf', hdt⟩ := (endsTwo_iff A p q d).mp he
    refine ⟨ρ₁ ++ tagEvs t, ρ₂ ++ tagEvs t', h₁.path (.fin hf), h₂.path (.fin hf'), by simp [ht], ?_⟩
    intro hu
    obtain ⟨hr', rfl⟩ := Pre.tags_inj h₁ h₂ hu
    have := hd.mp hr'
    simp_all
  · rintro ⟨u, v, hu, hv, ht, hne⟩
    exact lockstep A hsteps _ none none false u v rfl .init hu hv ht (.inr hne)

/--
**The search decides the automaton's ambiguity**: for an automaton whose
edges stay in range and whose `pairStep` steps on shared characters,
`ambiguous` is true exactly when two different paths read one text.
-/
theorem ambiguous_iff_twoPaths (A : Auto) (hv : A.OutInRange) (hsteps : A.StepsOnChars) :
    A.ambiguous = true ↔ A.TwoPaths :=
  (ambiguous_iff_reach A hv).trans (reach_iff_twoPaths A hsteps)

end Auto

end Haus.RuleLang
