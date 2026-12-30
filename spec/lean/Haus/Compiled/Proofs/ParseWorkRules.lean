import Haus.Compiled.Proofs.ParseWork

/-!
# Reading a schema file takes linear work: patterns, types, rules and files

The parts of `ParseWork.lean` put together, up to `parseC_work`.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

namespace Count
open Parse (St Ws hasWord wordAt isStart startsAtom startsPart startsIs wsGo)

variable {α β : Type} {s : St} {c B : Nat} {Q : α → St → Nat → Prop} {R : β → St → Nat → Prop} {K L o g e : Nat} {I : α → St → Prop}

/-! ## A ledger -/

/--
What is known on the way through a part, started with `N` characters left:
`A` is what it may take with an answer, `B` with an error, and `a` and `b` are
what is left of them, beside `K` and `L` for each character that is left.
-/
structure Has (K L : Nat) (s : St) (c N A B a b : Nat) : Prop where
  len : s.rest.length ≤ N
  ok : c + K * s.rest.length + loc s + a ≤ A
  err : c + L * s.rest.length + loc s + b ≤ B

/-- What a part ends with: `g` is left. -/
abbrev Ends (K g N A : Nat) : α → St → Nat → Prop := fun _ t c => t.rest.length ≤ N ∧ c + K * t.rest.length + loc t + g ≤ A

variable {N A a b k : Nat}

/-- From the ledger to the cost of a part. -/
theorem Costs.of {m : C α} (h : ∀ c A B, Has K L s c s.rest.length A B o e → Within m s c B (Ends K g s.rest.length A)) : Costs K L m s o g e :=
  fun c B hB => (h c (c + K * s.rest.length + loc s + o) B ⟨Nat.le_refl _, Nat.le_refl _, hB⟩).mono fun _ _ _ ⟨h1, h2⟩ => ⟨h2, h1, trivial⟩

theorem Has.pure {x : α} (h : Has K L s c N A B a b) (hg : g ≤ a) : Within (Pure.pure x) s c B (Ends K g N A) :=
  .pure ⟨h.len, by have := h.ok; omega⟩

theorem Has.fail {r : Code} {w : String} (h : Has K L s c N A B a b) (hb : 1 ≤ b) : Within (Count.fail r w : C α) s c B Q := .fail (by have := h.err; omega)
theorem Has.failAt {r : Code} {w : String} {o : Nat} (h : Has K L s c N A B a b) (hb : 1 ≤ b) : Within (Count.failAt r w o : C α) s c B Q := .failAt (by have := h.err; omega)
theorem Has.expected {r : Code} {w : String} (h : Has K L s c N A B a b) (hL : 1 ≤ L) (hb : 1 ≤ b) : Within (Count.expected w r : C α) s c B Q :=
  .expected (by have := h.err; have := Nat.le_mul_of_pos_left s.rest.length hL; omega)
theorem Has.fail_bind {r : Code} {w : String} {f : α → C β} (h : Has K L s c N A B a b) (hb : 2 ≤ b) : Within (Count.fail r w >>= f) s c B R := .fail_bind (by have := h.err; omega)
theorem Has.failAt_bind {r : Code} {w : String} {o : Nat} {f : α → C β} (h : Has K L s c N A B a b) (hb : 2 ≤ b) : Within (Count.failAt r w o >>= f) s c B R := .failAt_bind (by have := h.err; omega)
theorem Has.expected_bind {r : Code} {w : String} {f : α → C β} (h : Has K L s c N A B a b) (hL : 1 ≤ L) (hb : 2 ≤ b) : Within (Count.expected w r >>= f) s c B R :=
  .expected_bind (by have := h.err; have := Nat.le_mul_of_pos_left s.rest.length hL; omega)

theorem Has.get {f : St → C β} (h : Has K L s c N A B a b) (ha : 1 ≤ a) (hb : 1 ≤ b) (hf : Has K L s (c + 1) N A B (a - 1) (b - 1) → Within (f s) s (c + 1) B R) :
    Within (MonadState.get >>= f) s c B R := .get (hf ⟨h.len, by have := h.ok; omega, by have := h.err; omega⟩)

/-- Going on, or changing something else than the text and the names. -/
theorem Has.adv {f : Unit → C β} (h : Has K L s c N A B a b) (hk : 1 ≤ k) (hr : 1 ≤ s.rest.length) (ha : 2 ≤ K) (hb : 2 ≤ L)
    (hf : ∀ t, Has K L t (c + 2) N A B (a + (K - 2)) (b + (L - 2)) → Within (f ()) t (c + 2) B R) : Within (Count.adv k >>= f) s c B R := by
  refine .advs hk hr fun t h1 h2 => hf t ⟨by have := h.len; omega, ?_, ?_⟩
  · have := Nat.mul_le_mul_left K h1; have := h.ok; rw [Nat.mul_add] at *; omega
  · have := Nat.mul_le_mul_left L h1; have := h.err; rw [Nat.mul_add] at *; omega

theorem Has.use {K' : Nat} {m : C α} {f : α → C β} (h : Has K L s c N A B a b) (hm : Costs K' L m s o g e I) (hK : K' ≤ K) (hL : K ≤ L) (he : e + 1 ≤ b) (ha : o + 1 ≤ a + g) (hb : o + 1 ≤ b + g)
    (hf : ∀ x t c', Has K L t c' N A B (a + g - (o + 1)) (b + g - (o + 1)) → I x t → Within (f x) t c' B R) : Within (m >>= f) s c B R := by
  refine .bind ((hm (c + 1) B (by have := h.err; omega)).mono fun x t c' ⟨h1, h2, h3⟩ => hf x t c' ⟨by have := h.len; omega, ?_, ?_⟩ h3)
  · obtain ⟨d, rfl⟩ := Nat.exists_eq_add_of_le hK
    have := Nat.mul_le_mul_left d h2; have := h.ok
    rw [Nat.add_mul] at *; omega
  · obtain ⟨d, rfl⟩ := Nat.exists_eq_add_of_le (Nat.le_trans hK hL)
    have := Nat.mul_le_mul_left d h2; have := h.err
    rw [Nat.add_mul] at *; omega

theorem Has.last {K' : Nat} {m : C α} (h : Has K L s c N A B a b) (hm : Costs K' L m s o g e I) (hK : K' ≤ K) (he : e ≤ b) (ha : o + k ≤ a + g) : Within m s c B (Ends K k N A) := by
  refine (hm c B (by have := h.err; omega)).mono fun x t c' ⟨h1, h2, h3⟩ => ⟨by have := h.len; omega, ?_⟩
  obtain ⟨d, rfl⟩ := Nat.exists_eq_add_of_le hK
  have := Nat.mul_le_mul_left d h2; have := h.ok
  rw [Nat.add_mul] at *; omega

theorem Has.deeper {d o : Nat} {f : Unit → C β} (h : Has K L s c N A B a b) (ha : 1 ≤ a) (hb : 2 ≤ b) (hf : Has K L s (c + 1) N A B (a - 1) (b - 1) → Within (f ()) s (c + 1) B R) :
    Within (Count.deeper d o >>= f) s c B R :=
  .deeper (by have := h.err; omega) (hf ⟨h.len, by have := h.ok; omega, by have := h.err; omega⟩)

/-- A test of what comes next, both answers. -/
theorem Has.ask {m : C Bool} {f : Bool → C β} {I : Bool → St → Prop} (h : Has K L s c N A B a b) (hm : Costs 400 L m s 110 (100 * wsRounds .blank s.rest) 10 I) (hI : ∀ t, I true t → 1 ≤ t.rest.length)
    (hK : 400 ≤ K) (hL : K ≤ L) (ha : 11 ≤ a) (hb : 11 ≤ b)
    (h1 : ∀ t c', Has K L t c' N A B (a - 11) (b - 11) → 1 ≤ t.rest.length → Within (f true) t c' B R)
    (h0 : ∀ t c', Has K L t c' N A B (a - 11) (b - 11) → Within (f false) t c' B R) : Within (m >>= f) s c B R := by
  have hr := rounds_pos .blank s.rest
  refine h.use hm hK hL hb (by omega) (by omega) fun x t c' h' hi => ?_
  have h'' : Has K L t c' N A B (a - 11) (b - 11) := ⟨h'.len, by have := h'.ok; omega, by have := h'.err; omega⟩
  cases x with
  | true => exact h1 t c' h'' (hI t hi)
  | false => exact h0 t c' h''

theorem next_costs {ch : Char} (hL : 500 ≤ L) : Costs 400 L (isNext ch) s 110 (100 * wsRounds .blank s.rest) 10 fun b t => b = true → 1 ≤ t.rest.length :=
  fun c B hB => (isNext_costs hL c B hB).mono fun _ _ _ ⟨h1, h2, h3⟩ => ⟨h1, h2, fun hb => by obtain ⟨r, hr⟩ := h3.2 hb; rw [hr]; simp⟩
theorem asked_costs {w : String} (hL : 500 ≤ L) (hw : 1 ≤ w.length) : Costs 400 L (isWord w) s 110 (100 * wsRounds .blank s.rest) 10 fun b t => b = true → 1 ≤ t.rest.length :=
  fun c B hB => (isWord_costs hL c B hB).mono fun _ _ _ ⟨h1, h2, h3⟩ => ⟨h1, h2, fun hb => Nat.le_trans hw (h3.2 hb).2⟩
theorem dots_costs (hL : 500 ≤ L) : Costs 400 L isDots s 110 (100 * wsRounds .blank s.rest) 10 fun b t => b = true → 1 ≤ t.rest.length :=
  fun c B hB => (isDots_costs hL c B hB).mono fun _ _ _ ⟨h1, h2, h3⟩ => ⟨h1, h2, fun hb => by have := h3.2 hb; omega⟩

/-- Blanks, when nothing is asked of what they leave. -/
theorem blank_costs (hL : 500 ≤ L) {s : St} : Costs 400 L ws s 1 0 1 fun _ t => lowWord s.rest ≤ lowWord t.rest :=
  fun c B hB => (ws_costs hL s c B hB).mono fun _ _ _ ⟨h1, h2, h3⟩ => ⟨by have := h3.2.2.1; omega, h2, h3.2.2.2.2.1⟩

theorem Within.modify {u : St → St} {f : Unit → C β} (h : Within (f ()) (u s) (c + 1) B R) : Within (modify u >>= f) s c B R := .bind h
theorem Within.modifyGet {u : St → α × St} (h : Q (u s).1 (u s).2 c) : Within (modifyGet u) s c B Q := h

/-- A step that changes neither the text nor the names. -/
theorem Has.still {f : Unit → C β} {u : St → St} (h : Has K L s c N A B a b) (hu : (u s).rest = s.rest) (hl : (u s).locals = s.locals) (ha : 1 ≤ a) (hb : 1 ≤ b)
    (hf : Has K L (u s) (c + 1) N A B (a - 1) (b - 1) → Within (f ()) (u s) (c + 1) B R) : Within (modify u >>= f) s c B R := by
  have e : loc (u s) = loc s := by unfold loc; rw [hl]
  exact .modify (hf ⟨by rw [hu]; exact h.len, by rw [hu, e]; have := h.ok; omega, by rw [hu, e]; have := h.err; omega⟩)

theorem Has.take {u : St → α × St} (h : Has K L s c N A B a b) (hu : (u s).2.rest = s.rest) (hl : (u s).2.locals = s.locals) (ha : g ≤ a) : Within (modifyGet u) s c B (Ends K g N A) := by
  have e : loc (u s).2 = loc s := by unfold loc; rw [hl]
  exact .modifyGet ⟨by rw [hu]; exact h.len, by rw [hu, e]; have := h.ok; omega⟩

/-- Going on over the word that was just read (`word`), which pays for that. -/
theorem Has.advWord {ch : Char} {r : Text} {f : Unit → C β} (h : Has K L s c N A B a b) (hr : s.rest = ch :: r) (hc : isStart ch = true) (hK : 5 ≤ K) (hL : 5 ≤ L)
    (hf : ∀ (t : St) c', Has K L t c' N A B (a + (K - 5)) (b + (L - 5)) → Within (f ()) t c' B R) :
    Within (Count.adv (wordAt s.rest).length >>= f) s (c + 1 + ((wordAt s.rest).length + 1)) B R := by
  refine .advWord hr hc fun t _ h2 h3 h4 => hf t _ ⟨by have := h.len; omega, ?_, ?_⟩
  · have := h.ok
    obtain ⟨d, rfl⟩ := Nat.exists_eq_add_of_le (Nat.le_trans (by decide : 1 ≤ 5) hK)
    have h5 : d * 1 ≤ d * (wordAt s.rest).length := Nat.mul_le_mul_left _ h3
    rw [← h2, Nat.mul_add, Nat.add_mul 1 d (wordAt s.rest).length] at this; omega
  · have := h.err
    obtain ⟨d, rfl⟩ := Nat.exists_eq_add_of_le (Nat.le_trans (by decide : 1 ≤ 5) hL)
    have h5 : d * 1 ≤ d * (wordAt s.rest).length := Nat.mul_le_mul_left _ h3
    rw [← h2, Nat.mul_add, Nat.add_mul 1 d (wordAt s.rest).length] at this; omega

theorem Has.wordFail {w : String} {k : Code} (h : Has K L s c N A B a b) (hL : 5 ≤ L) (hb : 5 ≤ b) :
    Within (Count.expected w k : C α) s (c + 1 + ((wordAt s.rest).length + 1)) B Q := by
  have h1 := wordAt_le s.rest
  have h2 : 5 * s.rest.length ≤ L * s.rest.length := Nat.mul_le_mul_right _ hL
  have := h.err
  exact .expected (by omega)

theorem Has.wordFail_bind {w : String} {k : Code} {f : α → C β} (h : Has K L s c N A B a b) (hL : 5 ≤ L) (hb : 5 ≤ b) :
    Within (Count.expected w k >>= f) s (c + 1 + ((wordAt s.rest).length + 1)) B R := by
  have h1 := wordAt_le s.rest
  have h2 : 5 * s.rest.length ≤ L * s.rest.length := Nat.mul_le_mul_right _ hL
  have := h.err
  exact .expected_bind (by omega)

theorem called_costs {w : String} (hL : 500 ≤ L) : Costs 400 L (name w) s 0 250 20 fun x t => x.length + t.rest.length ≤ s.rest.length :=
  fun c B hB => (name_costs hL c B hB).mono fun _ _ _ ⟨h1, h2, h3⟩ => ⟨by omega, h2, h3.2.1⟩

/-- Closes `1 ≤ …` for what is left, where a character was seen or an answer said so. -/
macro "seen" : tactic => `(tactic| first | assumption | (rw [‹St.rest _ = _ :: _›]; simp; done))

/-- Goes through a part with the ledger; `h, …` are the costs of the parts that it is made of, `hL` that `L` isn't small. -/
syntax "ledger" term "with" "[" term,* "]" : tactic
macro_rules
  | `(tactic| ledger $hL with [$ts,*]) => `(tactic| repeat' with_reducible first
      | exact Has.pure (by assumption) (by omega)
      | exact Has.fail (by assumption) (by omega) | exact Has.failAt (by assumption) (by omega) | exact Has.expected (by assumption) (by omega) (by omega)
      | exact Has.fail_bind (by assumption) (by omega) | exact Has.failAt_bind (by assumption) (by omega) | exact Has.expected_bind (by assumption) (by omega) (by omega)
      | refine Has.get (by assumption) (by omega) (by omega) fun _ => ?_
      | refine Has.deeper (by assumption) (by omega) (by omega) fun _ => ?_
      | refine Has.ask (by assumption) (next_costs $hL) (fun _ h => h rfl) (by omega) (by omega) (by omega) (by omega) (fun _ _ _ _ => ?_) fun _ _ _ => ?_
      | refine Has.ask (by assumption) (asked_costs $hL (by decide)) (fun _ h => h rfl) (by omega) (by omega) (by omega) (by omega) (fun _ _ _ _ => ?_) fun _ _ _ => ?_
      | refine Has.ask (by assumption) (dots_costs $hL) (fun _ h => h rfl) (by omega) (by omega) (by omega) (by omega) (fun _ _ _ _ => ?_) fun _ _ _ => ?_
      | refine Has.adv (by assumption) (by omega) (by seen) (by omega) (by omega) fun _ _ => ?_
      | refine Has.use (by assumption) (by first | exact blank_costs $hL | exact punct_costs $hL | exact keyword_costs $hL (by decide) $[| exact $ts]*) (by omega) (by omega) (by omega) (by omega) (by omega) fun _ _ _ _ _ => ?_
      | exact Has.last (by assumption) (by first $[| exact $ts]*) (by omega) (by omega) (by omega)
      | refine Has.still (by assumption) rfl rfl (by omega) (by omega) fun _ => ?_
      | exact Has.take (by assumption) rfl rfl (by omega)
      | dsimp only [↓reduceIte, Bool.false_eq_true, Bool.not_true, Bool.not_false]
      | simp only [↓reduceIte, Bool.false_eq_true, Bool.not_true, Bool.not_false]
      | split)

/-! ## Patterns -/

/-- Like `Costs`, for a part before which the word that comes next was read (`test`): that is paid by the word. -/
def CostsW (K L : Nat) (m : C α) (s : St) (o g e : Nat) (I : α → St → Prop := fun _ _ => True) : Prop :=
  ∀ c B, c + L * s.rest.length + loc s + e ≤ B + lowWord s.rest →
    Within m s c B fun a t c' => c' + K * t.rest.length + loc t + g + 100 * lowWord s.rest ≤ c + K * s.rest.length + loc s + o ∧ t.rest.length ≤ s.rest.length ∧ I a t

theorem Within.useW {m : C α} {f : α → C β} (hL : 500 ≤ L) (h : CostsW K L m s o g e I) (hB : c + 1 + L * s.rest.length + loc s + e ≤ B + lowWord s.rest)
    (hf : ∀ a t c', c' + K * t.rest.length + loc t + g + 100 * lowWord s.rest ≤ c + 1 + K * s.rest.length + loc s + o →
      c' + L * t.rest.length + loc t + g + 100 * lowWord s.rest ≤ c + 1 + L * s.rest.length + loc s + o →
      500 * t.rest.length ≤ L * t.rest.length → t.rest.length ≤ s.rest.length → I a t → Within (f a) t c' B R) (hK : K ≤ 500 := by decide) :
    Within (m >>= f) s c B R :=
  .bind ((h (c + 1) B hB).mono fun a t c' ⟨h1, h2, h3⟩ => hf a t c' h1 (by have := slack hL hK h2; omega) (Nat.mul_le_mul_right _ hL) h2 h3)

/-- Two characters that were seen. -/
theorem Within.adv2 {a b : Char} {r : Text} {f : Unit → C β} (hL : 500 ≤ L) (hr : s.rest = a :: b :: r)
    (hf : ∀ t : St, t.rest = r → t.rest.length + 2 = s.rest.length → loc t = loc s → L * t.rest.length + 1000 ≤ L * s.rest.length → 500 * t.rest.length ≤ L * t.rest.length →
      Within (f ()) t (c + 2) B R) : Within (Count.adv 2 >>= f) s c B R :=
  .bind (.adv fun t h1 h2 => by
    have e : t.rest = r := by rw [h1, hr]; rfl
    have h3 : t.rest.length + 2 = s.rest.length := by rw [e, hr]; simp
    exact hf t e h3 h2 (by have := Nat.mul_le_mul_left L (Nat.le_of_eq h3); rw [Nat.mul_add] at this; omega) (Nat.mul_le_mul_right _ hL))

theorem Within.local {x : String} {o : Nat} {f : Unit → C β} (hf : ∀ t : St, t.rest = s.rest → loc t = loc s + (x.length + 1) → Within (f ()) t (c + 1) B R) :
    Within (local' x o >>= f) s c B R :=
  .bind (by
    show Within (f ()) { s with locals := s.locals.push (x, o) } (c + 1 + 0) B R
    refine hf _ rfl ?_
    unfold loc
    simp [namesSize])

theorem exprOf_costs {p : C Nat} {I : St → Nat → St → Prop} (h : ∀ s, Costs 400 600 p s 0 g e (I s)) (s : St) : Costs 400 600 (exprOf p) s 3 g (e + 3) := by
  intro c B hB
  have hl := least (n := s.rest.length) h6
  unfold exprOf
  refine .modify ?_
  refine Within.use h6 (h _) (by show c + 1 + 1 + 600 * s.rest.length + loc s + e ≤ B; omega) fun a t c' g1 _ _ g2 _ => ?_
  refine .modifyGet ?_
  exact ⟨by show c' + 400 * t.rest.length + loc t + g ≤ _; have : loc { s with es := #[] } = loc s := rfl; rw [this] at g1; dsimp only at g1; omega, g2, trivial⟩

theorem pushP_costs {n : PNode} (hL : 500 ≤ L) : Costs 400 L (pushP n) s 0 0 0 fun _ t => t.rest = s.rest := still_costs hL fun _ => ⟨rfl, rfl⟩

theorem h62 : 500 ≤ 620 := by decide

theorem reserved_short {w : String} (h : RuleLang.reserved w = true) : w.length ≤ 9 := by
  have : ∀ x ∈ RuleLang.keywords ++ ["import"] ++ RuleLang.classNames, x.length ≤ 9 := by decide
  apply this
  unfold RuleLang.reserved at h
  simp only [Bool.or_eq_true, List.contains_iff_mem, beq_iff_eq] at h
  simp only [List.mem_append, List.mem_singleton]
  exact h

/-- No part of a pattern starts here: the word that was read is short. -/
theorem startsPart_no {t : Text} (h : startsPart t = false) : lowWord t ≤ 9 := by
  unfold lowWord
  split
  · next hl =>
    cases t with
    | nil => simp [wordAt]
    | cons ch r =>
      have hl' : isLowerStart ch = true := by simpa using hl
      unfold startsPart at h
      dsimp only at h
      split at h
      · cases h
      · simp only [Bool.and_eq_false_iff, Bool.not_eq_false'] at h
        rcases h with (h | h) | h
        · have : wordAt (ch :: r) = "_" := by simpa using h
          rw [this]; decide
        · have : wordAt (ch :: r) = "import" := by simpa using h
          rw [this]; decide
        · exact reserved_short (by unfold RuleLang.reserved; simp only [h, Bool.true_or])
  · omega

theorem startsPart_low {t : Text} {ch : Char} {r : Text} (ht : t = ch :: r) (h : startsPart t = true) (h1 : ch ≠ '"') (h2 : ch ≠ '(') (h3 : ch ≠ '{') : isLowerStart ch = true := by
  subst ht
  unfold startsPart at h
  dsimp only at h
  split at h
  · next hc => simp [h1, h2, h3] at hc
  · split at h
    · assumption
    · cases h

theorem slope {x y K' : Nat} (hK : K' ≤ K) (h : x ≤ y) : K * x + K' * y ≤ K * y + K' * x := by
  obtain ⟨k, rfl⟩ := Nat.exists_eq_add_of_le hK
  have := Nat.mul_le_mul_left k h
  rw [Nat.add_mul, Nat.add_mul]; omega

theorem Costs.up {L' : Nat} {m : C α} {I : α → St → Prop} (h : Costs K L m s o g e I) (hL : L ≤ L') : Costs K L' m s o g e I := fun c B hB =>
  h c B (by have := Nat.mul_le_mul_right s.rest.length hL; omega)

/-- A part that costs the same, whether the word before it was read or not. -/
theorem CostsW.costs {m : C α} (h : CostsW K L m s o g e I) : Costs K L m s o g e I := fun c B hB =>
  (h c B (by omega)).mono fun _ _ _ ⟨h1, h2, h3⟩ => ⟨by omega, h2, h3⟩

/-- A test of the word that comes next, and the part that reads the word. -/
theorem Has.part {m : C α} {f : α → C β} {I : α → St → Prop} (h : Has K L s c N A B a b) (hm : CostsW K L m s o g e I) (hK : K ≤ L)
    (he : e + 3 ≤ b) (ha : o + 3 ≤ a + g) (hb : o + 3 ≤ b + g)
    (hf : ∀ x t c', Has K L t c' N A B (a + g - (o + 3)) (b + g - (o + 3)) → Within (f x) t c' B R) : Within (m >>= f) s (c + 1 + (lowWord s.rest + 1)) B R := by
  refine .bind ((hm (c + 1 + (lowWord s.rest + 1) + 1) B (by have := h.err; omega)).mono fun x t c' ⟨h1, h2, _⟩ => hf x t c' ⟨by have := h.len; omega, ?_, ?_⟩)
  · have := h.ok; omega
  · obtain ⟨d, rfl⟩ := Nat.exists_eq_add_of_le hK
    have := Nat.mul_le_mul_left d h2; have := h.err
    rw [Nat.add_mul] at *; omega

/-- A test that says no. -/
theorem Has.not {t0 : Text} (h : Has K L s c N A B a b) (hw : lowWord s.rest ≤ 9) (ha : 11 ≤ a) (hb : 11 ≤ b) (ht : t0 = s.rest) :
    Has K L s (c + 1 + (lowWord t0 + 1)) N A B (a - 11) (b - 11) := by
  subst ht; exact ⟨h.len, by have := h.ok; omega, by have := h.err; omega⟩

theorem CostsW.then {m : C α} {f : α → C β} {e' g' : Nat} {I : α → St → Prop} (hm : CostsW K L m s 0 g e I) (hK : K ≤ L) (hw : 100 ≤ K) (he : e + 1 ≤ e') (hg : 1 ≤ g)
    (hf : ∀ x t c' A B, Has K L t c' s.rest.length A B (g - 1) (e' + g - 1) → Within (f x) t c' B (Ends K g' s.rest.length A)) : CostsW K L (m >>= f) s 0 g' e' := by
  intro c B hB
  have h1 := lowWord_le s.rest
  have h2 := wordAt_le s.rest
  have h3 : 100 * s.rest.length ≤ K * s.rest.length := Nat.mul_le_mul_right _ hw
  refine .bind ((hm (c + 1) B (by omega)).mono fun x t c' ⟨g1, g2, _⟩ => ?_)
  refine (hf x t c' (c + K * s.rest.length + loc s - 100 * lowWord s.rest) B ⟨g2, by omega, ?_⟩).mono fun _ _ _ ⟨g3, g4⟩ => ⟨by omega, g3, trivial⟩
  obtain ⟨d, rfl⟩ := Nat.exists_eq_add_of_le hK
  have := Nat.mul_le_mul_left d g2
  rw [Nat.add_mul] at *; omega

set_option maxRecDepth 4000 in
/-- A string, where one starts, seen as the ledger has it. -/
theorem Has.string {f : String → C β} {r : Text} (h : Has K L s c N A B a b) (hr : s.rest = '"' :: r) (hK : 400 ≤ K) (hK' : K ≤ L) (hL : 500 ≤ L) (hb : 31 ≤ b)
    (hf : ∀ x t c', Has K L t c' N A B (a + 299) (b + 299) → Within (f x) t c' B R) : Within (basicString >>= f) s c B R :=
  h.use (basicString_costs hL hr) hK hK' (by omega) (by omega) (by omega) fun x t c' h' _ => hf x t c' ⟨h'.len, by have := h'.ok; omega, by have := h'.err; omega⟩

theorem head_quote {t : Text} (h : (t.head? == some '"') = true) : ∃ r, t = '"' :: r := by
  cases t with
  | nil => simp at h
  | cons x y => simp at h; exact ⟨y, by rw [h]⟩

theorem Has.adv2 {x y : Char} {r : Text} {f : Unit → C β} (h : Has K L s c N A B a b) (hr : s.rest = x :: y :: r) (hK : 2 ≤ K) (hL : 2 ≤ L)
    (hf : ∀ t, t.rest = r → Has K L t (c + 2) N A B (a + (K - 2)) (b + (L - 2)) → Within (f ()) t (c + 2) B R) : Within (Count.adv 2 >>= f) s c B R := by
  refine .bind (.adv fun t h1 h2 => hf t (by rw [h1, hr]; rfl) ?_)
  have h3 : t.rest.length + 2 = s.rest.length := by rw [h1, hr]; simp
  have h4 := Nat.mul_le_mul_left K (show t.rest.length + 1 ≤ s.rest.length by omega)
  have h5 := Nat.mul_le_mul_left L (show t.rest.length + 1 ≤ s.rest.length by omega)
  have h6 := h.ok
  have h7 := h.err
  rw [Nat.mul_add] at h4 h5
  exact ⟨by have := h.len; omega, by omega, by omega⟩

set_option maxRecDepth 4000 in
/-- A name kept for the last check: it is paid by its characters. -/
theorem Has.named {w : String} {o : Nat} {f : String → C β} (h : Has K L s c N A B a b) (hK : 401 ≤ K) (hK' : K ≤ L) (hL : 500 ≤ L) (hb : 21 ≤ b)
    (hf : ∀ x t c', Has K L t c' N A B (a + 247) (b + 247) → Within (f x) t c' B R) : Within (name w >>= fun x => local' x o >>= fun _ => f x) s c B R := by
  refine .bind ((called_costs hL (c + 1) B (by have := h.err; omega)).mono fun x t c' ⟨h1, h2, h3⟩ => .local fun u hu hl => hf x u _ ?_)
  have hu := congrArg List.length hu
  have h5 := h.ok; have h6 := h.err
  have h7 := slope hK h2
  have h8 := slope (Nat.le_trans hK hK') h2
  exact ⟨by have := h.len; omega, by rw [hu]; omega, by rw [hu]; omega⟩

structure PatsCost (n : Nat) : Prop where
  pattern : ∀ d s, Costs 480 620 (pattern n d) s 0 100 90
  alts : ∀ d acc s, Costs 480 620 (alts n d acc) s 15 0 20
  pseq : ∀ d s, Costs 480 620 (pseq n d) s 0 130 80
  parts : ∀ d acc s, Costs 480 620 (parts n d acc) s 20 0 80
  prep : ∀ d s, CostsW 480 620 (prep n d) s 0 160 60
  prim : ∀ d s, CostsW 480 620 (prim n d) s 0 200 50

theorem pattern_step {n : Nat} (ih : PatsCost n) : ∀ d s, Costs 480 620 (pattern (n + 1) d) s 0 100 90 := by
  intro d s
  refine .of fun c A B _ => ?_
  unfold pattern
  ledger h62 with [ih.pseq _ _, ih.alts _ _ _, pushP_costs h62]

theorem alts_step {n : Nat} (ih : PatsCost n) : ∀ d acc s, Costs 480 620 (alts (n + 1) d acc) s 15 0 20 := by
  intro d acc s
  refine .of fun c A B _ => ?_
  unfold alts
  ledger h62 with [ih.pseq _ _, ih.alts _ _ _]

theorem pseq_step {n : Nat} (ih : PatsCost n) : ∀ d s, Costs 480 620 (pseq (n + 1) d) s 0 130 80 := by
  intro d s
  refine .of fun c A B _ => ?_
  unfold pseq
  ledger h62 with [(ih.prep _ _).costs, ih.parts _ _ _, pushP_costs h62]

theorem parts_step {n : Nat} (ih : PatsCost n) : ∀ d acc s, Costs 480 620 (parts (n + 1) d acc) s 20 0 80 := by
  intro d acc s
  refine .of fun c A B h => ?_
  unfold parts
  refine h.get (by omega) (by omega) fun h => h.use (blank_costs h62) (by omega) (by omega) (by omega) (by omega) (by omega) fun _ t c' h1 _ => h1.get (by omega) (by omega) fun h2 => .test ?_
  split
  · dsimp only
    split
    · exact .expected_bind (by have := h2.err; have := lowWord_le t.rest; have := wordAt_le t.rest; omega)
    refine h2.part (ih.prep d t) (by omega) (by omega) (by omega) (by omega) fun _ _ _ _ => ?_
    ledger h62 with [ih.parts _ _ _]
  · next hn =>
    exact (h2.not (startsPart_no (Bool.eq_false_iff.mpr hn)) (by omega) (by omega) rfl).pure (by omega)

theorem prep_step {n : Nat} (ih : PatsCost n) : ∀ d s, CostsW 480 620 (prep (n + 1) d) s 0 160 60 := by
  intro d s
  unfold prep
  refine (ih.prim d s).then (by omega) (by omega) (by omega) (by omega) fun _ t c' A B _ => ?_
  ledger h62 with [nat_costs h62, pushP_costs h62]

theorem prim_step {n : Nat} (ih : PatsCost n) : ∀ d s, CostsW 480 620 (prim (n + 1) d) s 0 200 50 := by
  intro d s c B hB
  have hl := least (n := s.rest.length) h62
  unfold prim
  have hlo := lowWord_le s.rest
  have hwo := wordAt_le s.rest
  refine Within.use (L := 610) (by omega) (blank_costs (by omega)) (by omega) fun _ t c' g1 g2 g3 g4 g5 => .get ?_
  have hc : c' + 480 * t.rest.length + loc t ≤ c + 480 * s.rest.length + loc s + 2 := by omega
  have hb : c' + 620 * t.rest.length + loc t + 47 ≤ B + lowWord t.rest := by omega
  clear hB g1 g2 hl hlo hwo
  -- Where no word stands.
  have zero : lowWord t.rest = 0 → ∀ {m : C Nat}, (∀ A, Has 480 620 t (c' + 1) s.rest.length A B 3 46 → Within m t (c' + 1) B (Ends 480 206 s.rest.length A)) →
      Within m t (c' + 1) B fun a t c' => c' + 480 * t.rest.length + loc t + 200 + 100 * lowWord s.rest ≤ c + 480 * s.rest.length + loc s + 0 ∧ t.rest.length ≤ s.rest.length ∧ True :=
    fun h0 m h => (h (c + 480 * s.rest.length + loc s + 6) ⟨g4, by omega, by omega⟩).mono fun _ _ _ ⟨h1, h2⟩ => ⟨by omega, h1, trivial⟩
  split
  · next r hr =>
    refine zero (by rw [hr]; rfl) fun A h => ?_
    refine h.string hr (by omega) (by omega) (by omega) (by omega) fun _ u _ h1 => h1.get (by omega) (by omega) fun h2 => ?_
    split
    · next hu =>
      refine h2.adv2 hu (by omega) (by omega) fun v hv h3 => ?_
      split
      · next hq =>
        obtain ⟨r', hq⟩ := head_quote hq
        refine h3.string (hv.trans hq) (by omega) (by omega) (by omega) (by omega) fun _ _ _ _ => ?_
        ledger h62 with [pushP_costs h62]
      · ledger h62 with [pushP_costs h62]
    · ledger h62 with [pushP_costs h62]
  · next r hr =>
    refine zero (by rw [hr]; rfl) fun A _ => ?_
    ledger h62 with [ih.pattern _ _, pushP_costs h62]
  · next r hr =>
    refine zero (by rw [hr]; rfl) fun A h => ?_
    refine h.deeper (by omega) (by omega) fun h => h.adv (by omega) (by rw [hr]; simp) (by omega) (by omega) fun _ h =>
      h.use (blank_costs h62) (by omega) (by omega) (by omega) (by omega) (by omega) fun _ _ _ h _ => h.get (by omega) (by omega) fun h =>
      h.named (by omega) (by omega) (by omega) (by omega) fun _ _ _ _ => ?_
    ledger h62 with [ih.pattern _ _, (exprOf_costs (fun s => (exprsCost n).sum _ s) _).up (by omega), pushP_costs h62]
  · next n1 n2 n3 =>
    have h1 := lowWord_le t.rest
    have h2 := wordAt_le t.rest
    refine .test ?_
    split
    · next hs =>
      cases hr : t.rest with
      | nil => rw [hr] at hs; cases hs
      | cons ch r =>
        rw [← hr]
        have hlow := startsPart_low hr hs (by rintro rfl; exact n1 _ hr) (by rintro rfl; exact n2 _ hr) (by rintro rfl; exact n3 _ hr)
        refine .word (.advWord hr (Parse.lower_start hlow) fun u _ _ _ _ => ?_)
        exact ⟨by show _ + 0 + 480 * u.rest.length + loc u + _ + _ ≤ _; omega, by show u.rest.length ≤ _; omega, trivial⟩
    · exact .expected (by omega)

theorem patsCost_succ {n : Nat} (ih : PatsCost n) : PatsCost (n + 1) :=
  ⟨pattern_step ih, alts_step ih, pseq_step ih, parts_step ih, prep_step ih, prim_step ih⟩

theorem patsCost_zero : PatsCost 0 := by
  have w : ∀ {γ : Type} {m : C γ} {o g e : Nat}, (∀ s c, Within m s c (c + 1) fun _ _ _ => False) → 2 ≤ e → ∀ s, CostsW 480 620 m s o g e := by
    intro γ m o g e h he s c B hB
    have h1 := lowWord_le s.rest
    have h2 := wordAt_le s.rest
    have h3 := h s c
    unfold Within at h3 ⊢
    cases hm : m s with
    | mk r n => rw [hm] at h3; cases r with
      | ok => exact h3.elim
      | error => dsimp only at h3 ⊢; omega
  constructor
  · intro d s; exact (w (fun s c => by unfold pattern; exact .fail (Nat.le_refl _)) (by decide) s).costs
  · intro d a s; exact (w (fun s c => by unfold alts; exact .fail (Nat.le_refl _)) (by decide) s).costs
  · intro d s; exact (w (fun s c => by unfold pseq; exact .fail (Nat.le_refl _)) (by decide) s).costs
  · intro d a s; exact (w (fun s c => by unfold parts; exact .fail (Nat.le_refl _)) (by decide) s).costs
  · intro d s; exact w (fun s c => by unfold prep; exact .fail (Nat.le_refl _)) (by decide) s
  · intro d s; exact w (fun s c => by unfold prim; exact .fail (Nat.le_refl _)) (by decide) s

theorem patsCost : ∀ n, PatsCost n
  | 0 => patsCost_zero
  | n + 1 => patsCost_succ (patsCost n)

theorem patOf_costs (n : Nat) (s : St) : Costs 480 620 (patOf n) s 5 90 100 := by
  refine .of fun c A B _ => ?_
  unfold patOf
  ledger h62 with [(patsCost n).pattern 0 _]

/-! ## Going on through parts of parts -/

theorem Has.tick {n : Nat} {f : Unit → C β} (h : Has K L s c N A B a b) (ha : n + 1 ≤ a) (hb : n + 1 ≤ b) (hf : Has K L s (c + 1 + n) N A B (a - (n + 1)) (b - (n + 1)) → Within (f ()) s (c + 1 + n) B R) :
    Within (Count.tick n >>= f) s c B R := .tick (hf ⟨h.len, by have := h.ok; omega, by have := h.err; omega⟩)

/-- A part that is itself made of parts. -/
theorem Has.nest {m : C α} {f : α → C β} (h : Has K L s c N A B a b) (ha : 1 ≤ a) (hb : 1 ≤ b)
    (hf : Has K L s (c + 1) N A B (a - 1) (b - 1) → Within m s (c + 1) B fun x t c' => Within (f x) t c' B R) : Within (m >>= f) s c B R :=
  .bind (hf ⟨h.len, by have := h.ok; omega, by have := h.err; omega⟩)

theorem Has.run {K' : Nat} {m : C α} {I : α → St → Prop} (h : Has K L s c N A B a b) (hm : Costs K' L m s o g e I) (hK : K' ≤ K) (hL : K ≤ L) (he : e ≤ b) (ha : o ≤ a + g) (hb : o ≤ b + g)
    (hf : ∀ x t c', Has K L t c' N A B (a + g - o) (b + g - o) → I x t → Q x t c') : Within m s c B Q := by
  refine (hm c B (by have := h.err; omega)).mono fun x t c' ⟨h1, h2, h3⟩ => hf x t c' ⟨by have := h.len; omega, ?_, ?_⟩ h3
  · have := slope hK h2; have := h.ok; omega
  · have := slope (Nat.le_trans hK hL) h2; have := h.err; omega

/-! ## Attributes -/

/-- A value and the blanks after it. -/
theorem Has.value {fuel : Nat} {f : Value → C β} (h : Has K L s c N A B a b) (hK : 400 ≤ K) (hK' : K ≤ L) (hL : 510 ≤ L) (hb : 90 ≤ b)
    (hf : ∀ x t c', Has K L t c' N A B (a + 180) (b + 180) → Within (f x) t c' B R) : Within (value fuel >>= fun x => ws >>= fun _ => f x) s c B R := by
  have h5 := h.ok; have h6 := h.err
  have hl := h.len
  refine .bind ((value_costs (Nat.le_trans (by decide) hL) (by omega)).mono fun x t c1 ⟨h1, h2⟩ => .bind ?_)
  have hbl := Linear.blanks_le t.rest
  have hr := blanks_rounds t.rest
  have h7 := slope (K := K) (K' := 400) hK (Nat.le_of_lt h2)
  have h8 := slope (K := L) (K' := 400) (Nat.le_trans hK hK') (Nat.le_of_lt h2)
  have hl1 : 510 * t.rest.length ≤ L * t.rest.length := Nat.mul_le_mul_right _ hL
  refine (ws_costs (L := 500) (Nat.le_refl _) t (c1 + 1) B (by omega)).mono fun _ u c2 ⟨g1, g2, _⟩ => hf x u c2 ⟨by omega, ?_, ?_⟩
  · have := slope (K := K) (K' := 400) hK g2; omega
  · have := slope (K := L) (K' := 400) (Nat.le_trans hK hK') g2; omega

theorem isSpread_costs (hL : 500 ≤ L) : Costs 400 L isSpread s 110 (100 * wsRounds .blank s.rest) 10 fun b t => b = true → 1 ≤ t.rest.length := by
  intro c B hB
  have hl := least (n := s.rest.length) hL
  unfold isSpread
  steps hL [ws_costs hL _]
  · next h => exact ⟨by lin, by lin, fun _ => by rw [h]; simp⟩
  · exact ⟨by lin, by lin, by simp⟩

theorem Has.ends {x : α} (h : Has K L s c N A B a b) (hg : g ≤ a) : Ends K g N A x s c := ⟨h.len, by have := h.ok; omega⟩

theorem Has.take' {u : St → α × St} (h : Has K L s c N A B a b) (hu : (u s).2.rest = s.rest) (hl : (u s).2.locals = s.locals)
    (hf : Has K L (u s).2 c N A B a b → Q (u s).1 (u s).2 c) : Within (modifyGet u) s c B Q :=
  (.modifyGet (hf ⟨by rw [hu]; exact h.len, by have e : loc (u s).2 = loc s := by { unfold loc; rw [hl] }; rw [hu, e]; exact h.ok, by have e : loc (u s).2 = loc s := by { unfold loc; rw [hl] }; rw [hu, e]; exact h.err⟩))

/-- `ledger`, also through parts of parts. -/
syntax "ledgers" term "with" "[" term,* "]" : tactic
macro_rules
  | `(tactic| ledgers $hL with [$ts,*]) => `(tactic| repeat' with_reducible first
      | refine Has.tick (by assumption) (by omega) (by omega) fun _ => ?_
      | refine Has.get (by assumption) (by omega) (by omega) fun _ => ?_
      | refine Has.ask (by assumption) (next_costs $hL) (fun _ h => h rfl) (by omega) (by omega) (by omega) (by omega) (fun _ _ _ _ => ?_) fun _ _ _ => ?_
      | refine Has.adv (by assumption) (by decide) (by seen) (by omega) (by omega) fun _ _ => ?_
      | refine Has.use (by assumption) (by first | exact blank_costs $hL | exact punct_costs $hL | exact keyword_costs $hL (by decide) $[| exact $ts]*) (by omega) (by omega) (by omega) (by omega) (by omega) fun _ _ _ _ _ => ?_
      | exact Has.last (by assumption) (by first $[| exact $ts]*) (by omega) (by omega) (by omega)
      | refine Has.run (by assumption) (by first $[| exact $ts]*) (by omega) (by omega) (by omega) (by omega) (by omega) fun _ _ _ _ _ => ?_
      | exact Has.pure (by assumption) (by omega) | exact Has.ends (by assumption) (by omega)
      | exact Has.fail (by assumption) (by omega) | exact Has.failAt (by assumption) (by omega) | exact Has.expected (by assumption) (by omega) (by omega)
      | exact Has.fail_bind (by assumption) (by omega) | exact Has.failAt_bind (by assumption) (by omega) | exact Has.expected_bind (by assumption) (by omega) (by omega)
      | refine Within.pure ?_
      | dsimp only [↓reduceIte, Bool.false_eq_true, Bool.not_true, Bool.not_false]
      | simp only [↓reduceIte, Bool.false_eq_true, Bool.not_true, Bool.not_false]
      | refine Has.value (by assumption) (by omega) (by omega) (by omega) (by omega) fun _ _ _ _ => ?_
      | refine Has.string (by assumption) (by assumption) (by omega) (by omega) (by omega) (by omega) fun _ _ _ _ => ?_
      | refine Has.named (by assumption) (by omega) (by omega) (by omega) (by omega) fun _ _ _ _ => ?_
      | refine Has.ask (by assumption) (asked_costs $hL (by decide)) (fun _ h => h rfl) (by omega) (by omega) (by omega) (by omega) (fun _ _ _ _ => ?_) fun _ _ _ => ?_
      | refine Has.ask (by assumption) (isSpread_costs $hL) (fun _ h => h rfl) (by omega) (by omega) (by omega) (by omega) (fun _ _ _ _ => ?_) fun _ _ _ => ?_
      | refine Has.still (by assumption) rfl rfl (by omega) (by omega) fun _ => ?_
      | refine Has.take' (by assumption) rfl rfl fun _ => ?_
      | refine Has.nest (by assumption) (by omega) (by omega) fun _ => ?_
      | split)

theorem attrArgs_costs {fuel start : Nat} : ∀ (n : Nat) (acc : Array Value) (s : St), Costs 480 620 (attrArgs fuel start n acc) s 5 100 120
  | 0, _, s => .of fun c A B h => by unfold attrArgs; exact h.fail (by omega)
  | n + 1, acc, s => .of fun c A B h => by
    unfold attrArgs
    ledgers h62 with [attrArgs_costs n _ _]

/-- A word that names an attribute or a tag is read before it is looked at. -/
theorem word_empty {t : Text} (h : (wordAt t == "" || !isLowerStart ((wordAt t).toList.headD ' ')) = false) : ∃ ch r, t = ch :: r ∧ isStart ch = true := by
  cases t with
  | nil => simp [wordAt] at h
  | cons ch r =>
    cases hs : isStart ch with
    | true => exact ⟨ch, r, rfl, hs⟩
    | false => simp [wordAt, hs] at h

theorem attributes_costs {fuel : Nat} : ∀ (n : Nat) (dep : Bool) (first : Option Nat) (s : St), Costs 480 620 (attributes fuel n dep first) s 20 0 60
  | 0, _, _, s => .of fun c A B h => by unfold attributes; exact h.fail (by omega)
  | n + 1, dep, first, s => .of fun c A B h => by
    unfold attributes
    refine h.ask (next_costs h62) (fun _ h => h rfl) (by omega) (by omega) (by omega) (by omega) (fun _ _ h h1 => ?_) fun _ _ _ => ?_
    · simp only [↓reduceIte, Bool.false_eq_true, Bool.not_true]
      refine h.get (by omega) (by omega) fun h => h.adv (by decide) h1 (by omega) (by omega) fun u h => h.get (by omega) (by omega) fun h => .word ?_
      split
      · exact h.wordFail_bind (by omega) (by omega)
      · next hw =>
        obtain ⟨ch, r, hr, hs⟩ := word_empty (Bool.eq_false_iff.mpr hw)
        refine h.advWord hr hs (by omega) (by omega) fun _ _ _ => ?_
        ledgers h62 with [attrArgs_costs _ _ _, attributes_costs n _ _ _]
    · ledger h62 with []

/-! ## Types -/

theorem Has.typeDeeper {d o : Nat} {f : Unit → C β} (h : Has K L s c N A B a b) (ha : 1 ≤ a) (hb : 2 ≤ b) (hf : Has K L s (c + 1) N A B (a - 1) (b - 1) → Within (f ()) s (c + 1) B R) :
    Within (Count.typeDeeper d o >>= f) s c B R := by
  refine .bind ?_
  unfold Count.typeDeeper
  split
  · exact .failAt (by have := h.err; omega)
  · exact .pure (hf ⟨h.len, by have := h.ok; omega, by have := h.err; omega⟩)

theorem pushT_costs {n : TNode} (hL : 500 ≤ L) : Costs 400 L (pushT n) s 0 0 0 fun _ t => t.rest = s.rest := still_costs hL fun _ => ⟨rfl, rfl⟩

theorem fieldKey_costs {w : String} : Costs 480 620 (fieldKey w) s 5 200 60 := .of fun c A B h => by
  unfold fieldKey
  refine h.use (blank_costs h62) (by omega) (by omega) (by omega) (by omega) (by omega) fun _ t c' h _ => h.get (by omega) (by omega) fun h => ?_
  dsimp only
  split
  · next r hr => exact h.last (basicString_costs h62 hr) (by omega) (by omega) (by omega)
  · next ch r _ hr =>
    split
    · next hc => exact .word (h.advWord hr (Parse.lower_start hc) (by omega) (by omega) fun _ _ h => h.pure (by omega))
    · exact h.expected (by omega) (by omega)
  · exact h.expected (by omega) (by omega)

theorem spreadName_costs : Costs 480 620 spreadName s 5 200 60 := .of fun c A B h => by
  unfold spreadName
  refine h.get (by omega) (by omega) fun h => ?_
  split
  · next ch r hr =>
    have hw := wordAt_le s.rest
    have hf : ∀ {γ : Type} {Q : γ → St → Nat → Prop} {k : Code} {x : String}, Within (Count.fail k x : C γ) s (c + 1 + 1 + ((wordAt s.rest).length + 1)) B Q := .fail (by have := h.err; omega)
    refine .word ?_
    split
    · next hc => exact h.advWord hr (Parse.isUpper_start hc) (by omega) (by omega) fun _ _ h => h.pure (by omega)
    · split
      · exact hf
      · split
        · exact hf
        · exact h.wordFail (by omega) (by omega)
  · exact h.expected (by omega) (by omega)

/-- No type starts here: the word that was read is short. -/
theorem startsAtom_no {t : Text} (h : startsAtom t = false) : lowWord t ≤ 9 := by
  unfold lowWord
  split
  · next hl =>
    cases t with
    | nil => simp [wordAt]
    | cons ch r =>
      have hl' : isLowerStart ch = true := by simpa using hl
      unfold startsAtom at h
      dsimp only at h
      split at h
      · cases h
      · simp only [Bool.or_eq_false_iff] at h
        have h2 := h.2
        unfold Parse.isParamWord at h2
        simp only [Bool.and_eq_false_iff, bne_eq_false_iff_eq, Bool.not_eq_false'] at h2
        rcases h2 with ((h2 | h2) | h2) | h2
        · rw [h2]; decide
        · rw [h2]; decide
        · rw [h2]; decide
        · exact reserved_short h2
  · omega

structure TypesCost (n : Nat) : Prop where
  type : ∀ d s, Costs 480 620 (type n d) s 5 150 120
  atoms : ∀ d acc s, Costs 480 620 (atoms n d acc) s 20 0 90
  atom : ∀ d s, CostsW 480 620 (atom n d) s 0 200 60
  record : ∀ d cl s, Costs 480 620 (record n d cl) s 40 100 150
  members : ∀ d ms s, Costs 480 620 (members n d ms) s 60 150 120
  variant : ∀ d cl o s, Costs 480 620 (variant n d cl o) s 40 100 150
  cases : ∀ d as s, Costs 480 620 (cases n d as) s 60 150 120

theorem type_step {n : Nat} (ih : TypesCost n) : ∀ d s, Costs 480 620 (type (n + 1) d) s 5 150 120 := by
  intro d s
  refine .of fun c A B h => ?_
  unfold type
  refine h.use (blank_costs h62) (by omega) (by omega) (by omega) (by omega) (by omega) fun _ t c' h _ => h.get (by omega) (by omega) fun h => ?_
  split
  · next hu =>
    cases hr : t.rest with
    | nil => rw [hr] at hu; simp at hu
    | cons ch r =>
      rw [← hr]
      refine .word (h.advWord hr (Parse.isUpper_start (by simpa [hr] using hu)) (by omega) (by omega) fun _ _ _ => ?_)
      ledger h62 with [ih.atoms _ _ _, pushT_costs h62]
  · ledger h62 with [(ih.atom _ _).costs]

theorem atoms_step {n : Nat} (ih : TypesCost n) : ∀ d acc s, Costs 480 620 (atoms (n + 1) d acc) s 20 0 90 := by
  intro d acc s
  refine .of fun c A B h => ?_
  unfold atoms
  refine h.use (blank_costs h62) (by omega) (by omega) (by omega) (by omega) (by omega) fun _ t c' h _ => h.get (by omega) (by omega) fun h => .test ?_
  split
  · refine h.part (ih.atom d t) (by omega) (by omega) (by omega) (by omega) fun _ _ _ _ => ?_
    ledger h62 with [ih.atoms _ _ _]
  · next hn => exact (h.not (startsAtom_no (Bool.eq_false_iff.mpr hn)) (by omega) (by omega) rfl).pure (by omega)

theorem atom_step {n : Nat} (ih : TypesCost n) : ∀ d s, CostsW 480 620 (atom (n + 1) d) s 0 200 60 := by
  intro d s c B hB
  have hl := least (n := s.rest.length) h62
  unfold atom
  have hlo := lowWord_le s.rest
  have hwo := wordAt_le s.rest
  refine Within.use (L := 610) (by omega) (blank_costs (by omega)) (by omega) fun _ t c' g1 g2 g3 g4 g5 => .get ?_
  have hc : c' + 480 * t.rest.length + loc t ≤ c + 480 * s.rest.length + loc s + 2 := by omega
  have hb : c' + 620 * t.rest.length + loc t + 57 ≤ B + lowWord t.rest := by omega
  clear hB g1 g2 hl hlo hwo
  have h1 := lowWord_le t.rest
  have h2 := wordAt_le t.rest
  -- After a word that is read, what is left pays for it.
  have after : ∀ {m : C Nat} (u : St), u.rest.length + (wordAt t.rest).length = t.rest.length → 1 ≤ (wordAt t.rest).length → loc u = loc t →
      (∀ A, Has 480 620 u (c' + 1 + 1 + ((wordAt t.rest).length + 1) + 2) s.rest.length A B 20 46 → Within m u (c' + 1 + 1 + ((wordAt t.rest).length + 1) + 2) B (Ends 480 20 s.rest.length A)) →
      Within m u (c' + 1 + 1 + ((wordAt t.rest).length + 1) + 2) B fun a t c' => c' + 480 * t.rest.length + loc t + 200 + 100 * lowWord s.rest ≤ c + 480 * s.rest.length + loc s + 0 ∧ t.rest.length ≤ s.rest.length ∧ True :=
    fun u k1 k2 k3 h => (h (c + 480 * s.rest.length + loc s - 100 * lowWord s.rest - 200 + 20) ⟨by omega, by omega, by omega⟩).mono fun _ _ _ ⟨h1, h2⟩ => ⟨by omega, h1, trivial⟩
  split
  · next ch r hr =>
    refine .word ?_
    dsimp only
    split
    · next hu =>
      refine .advWord hr (Parse.isUpper_start hu) fun u _ k1 k2 k3 => after u k1 k2 k3 fun A h => ?_
      ledger h62 with [pushT_costs h62]
    · split
      · next hcl =>
        have hcl : wordAt t.rest = "closed" := by simpa using hcl
        have hs : isStart ch = true := by
          cases hs : isStart ch with
          | true => rfl
          | false => rw [hr] at hcl; simp [wordAt, hs] at hcl
        have h6' : (wordAt t.rest).length = 6 := by rw [hcl]; decide
        have e : adv 6 = adv (wordAt t.rest).length := by rw [h6']
        rw [e]
        refine .advWord hr hs fun u _ k1 k2 k3 => after u k1 k2 k3 fun A h => ?_
        refine h.use (blank_costs h62) (by omega) (by omega) (by omega) (by omega) (by omega) fun _ v _ h _ => h.get (by omega) (by omega) fun h => ?_
        split
        · next hv =>
          refine h.typeDeeper (by omega) (by omega) fun h => h.adv (by decide) (by rw [hv]; simp) (by omega) (by omega) fun _ _ => ?_
          ledger h62 with [ih.record _ _ _]
        · next hv =>
          refine h.typeDeeper (by omega) (by omega) fun h => h.adv (by decide) (by rw [hv]; simp) (by omega) (by omega) fun _ _ => ?_
          ledger h62 with [ih.variant _ _ _ _]
        · exact h.expected (by omega) (by omega)
      · split
        · exact .fail (by omega)
        · split
          · next hp =>
            rw [Bool.and_eq_true] at hp
            refine .advWord hr (Parse.lower_start hp.1) fun u _ k1 k2 k3 => after u k1 k2 k3 fun A h => ?_
            ledger h62 with [pushT_costs h62]
          · -- No word stands here, or one that can't be a type.
            have open' : ∀ {o : Char} {m : C Nat} (off : Nat), (ch == o) = true → isStart o = false → isLowerStart o = false →
                (∀ u c1 A, Has 480 620 u c1 s.rest.length A B 470 600 → Within m u c1 B (Ends 480 215 s.rest.length A)) →
                Within (typeDeeper d off >>= fun _ => adv 1 >>= fun _ => m) t (c' + 1 + 1 + ((wordAt t.rest).length + 1)) B
                  fun a t c' => c' + 480 * t.rest.length + loc t + 200 + 100 * lowWord s.rest ≤ c + 480 * s.rest.length + loc s + 0 ∧ t.rest.length ≤ s.rest.length ∧ True := by
              intro o m off ho hs hls h
              have ho : ch = o := by simpa using ho
              subst ho
              have e1 : (wordAt t.rest).length = 0 := by rw [hr]; simp [wordAt, hs]
              have e2 : lowWord t.rest = 0 := by omega
              have h0 : Has 480 620 t (c' + 1 + 1 + ((wordAt t.rest).length + 1)) s.rest.length (c + 480 * s.rest.length + loc s + 15) B 10 50 := ⟨g4, by omega, by omega⟩
              refine (h0.typeDeeper (by omega) (by omega) fun h1 => h1.adv (by decide) (by rw [hr]; simp) (by omega) (by omega) fun u h1 =>
                h _ _ (c + 480 * s.rest.length + loc s + 15) ⟨h1.len, by have := h1.ok; omega, by have := h1.err; omega⟩).mono fun _ _ _ ⟨h1, h2⟩ => ⟨by omega, h1, trivial⟩
            split
            · next ho =>
              refine open' _ ho (by decide) (by decide) fun u c1 A _ => ?_
              ledger h62 with [ih.type _ _]
            · split
              · next ho =>
                refine open' _ ho (by decide) (by decide) fun u c1 A _ => ?_
                ledger h62 with [ih.record _ _ _]
              · split
                · next ho =>
                  refine open' _ ho (by decide) (by decide) fun u c1 A _ => ?_
                  ledger h62 with [ih.variant _ _ _ _]
                · exact .expected (by omega)
  · exact .expected (by omega)

theorem record_step {n : Nat} (ih : TypesCost n) : ∀ d cl s, Costs 480 620 (record (n + 1) d cl) s 40 100 150 := by
  intro d cl s
  refine .of fun c A B h => ?_
  unfold record
  ledger h62 with [ih.members _ _ _, pushT_costs h62]

theorem members_step {n : Nat} (ih : TypesCost n) : ∀ d ms s, Costs 480 620 (members (n + 1) d ms) s 60 150 120 := by
  intro d ms s
  refine .of fun c A B h => ?_
  unfold members
  ledgers h62 with [attributes_costs _ _ _ _, spreadName_costs, fieldKey_costs, ih.type _ _, ih.members _ _ _]

theorem variant_step {n : Nat} (ih : TypesCost n) : ∀ d cl o s, Costs 480 620 (variant (n + 1) d cl o) s 40 100 150 := by
  intro d cl o s
  refine .of fun c A B h => ?_
  unfold variant
  ledger h62 with [ih.cases _ _ _, pushT_costs h62]

theorem cases_step {n : Nat} (ih : TypesCost n) : ∀ d as s, Costs 480 620 (cases (n + 1) d as) s 60 150 120 := by
  intro d as s
  refine .of fun c A B h => ?_
  unfold cases
  ledgers h62 with [attributes_costs _ _ _ _, spreadName_costs, (upperName_costs h62), ih.atoms _ _ _, ih.cases _ _ _]

theorem typesCost_succ {n : Nat} (ih : TypesCost n) : TypesCost (n + 1) :=
  ⟨type_step ih, atoms_step ih, atom_step ih, record_step ih, members_step ih, variant_step ih, cases_step ih⟩

theorem typesCost_zero : TypesCost 0 := by
  constructor <;> intros
  · exact .of fun c A B h => by unfold type; exact h.fail (by omega)
  · exact .of fun c A B h => by unfold atoms; exact h.fail (by omega)
  · intro c B hB
    have := lowWord_le (St.rest ‹St›); have := wordAt_le (St.rest ‹St›)
    unfold atom; exact .fail (by omega)
  · exact .of fun c A B h => by unfold record; exact h.fail (by omega)
  · exact .of fun c A B h => by unfold members; exact h.fail (by omega)
  · exact .of fun c A B h => by unfold variant; exact h.fail (by omega)
  · exact .of fun c A B h => by unfold cases; exact h.fail (by omega)

theorem typesCost : ∀ n, TypesCost n
  | 0 => typesCost_zero
  | n + 1 => typesCost_succ (typesCost n)

/-! ## Conditions and rules -/

theorem ahead_le (t : Text) : ahead t ≤ t.length + 1 := by
  have h1 := lowWord_le t
  have h2 := wordAt_le t
  unfold ahead
  split
  · have := wsGo_len .blank (t.drop (wordAt t).length) 0
    have h3 : (t.drop (wordAt t).length).length = t.length - (wordAt t).length := by simp
    split at this <;> omega
  · omega

theorem exprOf_past (n : Nat) (s : St) : Costs 400 600 (exprOf (expr n 0)) s 5 90 115
    fun _ t => t.rest.length + ahead s.rest ≤ s.rest.length + 4 ∧ t.rest.length + (wordAt s.rest).length ≤ s.rest.length + 4 := by
  intro c B hB
  unfold exprOf
  refine .modify ?_
  refine Within.use h6 ((exprsCost n).expr 0 _) (by show c + 1 + 1 + 600 * s.rest.length + loc s + 110 ≤ B; omega) fun a t c' g1 _ _ g2 g3 => ?_
  refine .modifyGet ?_
  exact ⟨by show c' + 400 * t.rest.length + loc t + 90 ≤ _; have : loc { s with es := #[] } = loc s := rfl; rw [this] at g1; dsimp only at g1; omega, g2, g3⟩

/-- `name is`, where it was seen before: what `isTest` read is read again. -/
theorem nameIs_costs {f : String → C β} {w : String} (hB : c + 600 * s.rest.length + loc s + 40 ≤ B)
    (hf : ∀ x t c', c' + 400 * t.rest.length + loc t + 500 ≤ c + 400 * s.rest.length + loc s → t.rest.length + ahead s.rest ≤ s.rest.length + 1 → t.rest.length + (wordAt s.rest).length ≤ s.rest.length → Within (f x) t c' B R) :
    Within (name w >>= fun x => keyword "is" >>= fun _ => f x) s c B R := by
  refine Within.use h6 (name_costs h6) (by omega) fun x t c1 h1 h1' _ h2 h3 => ?_
  refine Within.use h6 (keyword_costs h6 (by decide)) (by omega) fun _ u c2 g1 _ _ g2 g3 => ?_
  exact hf x u c2 (by omega) (by omega) (by omega)

/-- `otherwise` and its text, or none. -/
theorem Has.message {f : Option String → C β} (h : Has 480 620 s c N A B a b) (ha : 20 ≤ a) (hb : 60 ≤ b)
    (hf : ∀ x t c', Has 480 620 t c' N A B (a - 20) (b - 20) → Within (f x) t c' B R) :
    Within (Count.isWord "otherwise" >>= fun w => if w = true then Count.adv 9 >>= fun _ => str >>= fun x => Pure.pure (some x) >>= f else Pure.pure none >>= f) s c B R := by
  refine h.ask (asked_costs h62 (by decide)) (fun _ h => h rfl) (by omega) (by omega) (by omega) (by omega) (fun t c' h h1 => ?_) fun t c' h => ?_
  · simp only [↓reduceIte]
    refine h.adv (by decide) h1 (by omega) (by omega) fun _ h => h.use (str_costs h62) (by omega) (by omega) (by omega) (by omega) (by omega) fun _ _ _ h _ => h.nest (by omega) (by omega) fun h => .pure ?_
    exact hf _ _ _ ⟨h.len, by have := h.ok; omega, by have := h.err; omega⟩
  · simp only [Bool.false_eq_true, ↓reduceIte]
    refine h.nest (by omega) (by omega) fun h => .pure ?_
    exact hf _ _ _ ⟨h.len, by have := h.ok; omega, by have := h.err; omega⟩

/-- A condition, before which the word that comes next may have been read. -/
theorem cond_costs {n : Nat} {f : Cond → C β} (hB : c + 620 * s.rest.length + loc s + 200 ≤ B + (wordAt s.rest).length)
    (hf : ∀ x t c', c' + 480 * t.rest.length + loc t + 40 + (wordAt s.rest).length ≤ c + 480 * s.rest.length + loc s → t.rest.length ≤ s.rest.length → Within (f x) t c' B R) :
    Within (cond n >>= f) s c B R := by
  have hl := least (n := s.rest.length) h62
  have hw := wordAt_le s.rest
  refine .bind ?_
  unfold cond
  refine Within.use (L := 610) (by omega) (ws_costs (by omega) s) (by omega) fun _ t c1 h1 _ _ h2 h3 => .get ?_
  have hw1 := wordAt_le t.rest
  have ha := ahead_le t.rest
  have hc1 : c1 + 400 * t.rest.length + loc t ≤ c + 400 * s.rest.length + loc s + 3 := by omega
  have hw2 : (wordAt s.rest).length ≤ (wordAt t.rest).length := by omega
  clear h1 h3 hw
  -- What is left after the condition itself.
  have rest : ∀ (b : CondBody) (u : St) (c2 : Nat), c2 + 480 * u.rest.length + loc u + 60 + (wordAt s.rest).length ≤ c + 480 * s.rest.length + loc s → u.rest.length ≤ s.rest.length →
      Within (do
        let msg ← if ← isWord "otherwise" then do adv 9; Pure.pure (some (← str)) else Pure.pure none
        return ⟨b, msg, t.off⟩ : C Cond) u c2 B fun x t c' => Within (f x) t c' B R := by
    intro b u c2 k1 k2
    have k3 := slope (K := 620) (K' := 480) (by omega) k2
    have h : Has 480 620 u c2 s.rest.length (c + 480 * s.rest.length + loc s - (wordAt s.rest).length) B 60 60 := ⟨k2, by omega, by omega⟩
    refine h.message (by omega) (by omega) fun x v c3 h => .pure ?_
    exact hf _ _ _ (by have := h.ok; omega) h.len
  refine .isTest ?_
  split
  · refine nameIs_costs (by omega) fun x u c2 k1 k2 k3 => ?_
    have hu : u.rest.length ≤ t.rest.length + 1 := by omega
    refine Within.use h62 (patOf_costs n _) (by omega) fun p v c3 k4 _ _ k5 _ => .bind (.pure ?_)
    exact rest _ _ _ (by omega) (by omega)
  · refine Within.use h6 (exprOf_past n _) (by omega) fun p v c3 k4 _ _ k5 k6 => .bind (.pure ?_)
    exact rest _ _ _ (by omega) (by omega)

theorem conds_costs {m : Nat} {stop : String → Bool} (hstop : ∀ w, stop w = true → w.length ≤ 9) : ∀ (n : Nat) (acc : Array Cond) (s : St) (c B : Nat),
    c + 620 * s.rest.length + loc s + 210 ≤ B + (wordAt s.rest).length →
    Within (conds m stop n acc) s c B fun _ t c' => c' + 480 * t.rest.length + loc t + 10 + (wordAt s.rest).length ≤ c + 480 * s.rest.length + loc s ∧ t.rest.length ≤ s.rest.length
  | 0, acc, s, c, B, hB => by
    have hw := wordAt_le s.rest
    unfold conds; exact .fail (by omega)
  | n + 1, acc, s, c, B, hB => by
    have hw := wordAt_le s.rest
    unfold conds
    refine cond_costs (by omega) fun x t c1 h1 h2 => ?_
    have k3 := slope (K := 620) (K' := 480) (by omega) h2
    have h : Has 480 620 t c1 s.rest.length (c + 480 * s.rest.length + loc s - (wordAt s.rest).length) B 40 30 := ⟨h2, by omega, by omega⟩
    have fin : ∀ {a : Array Cond} {t : St} {c1 : Nat}, Has 480 620 t c1 s.rest.length (c + 480 * s.rest.length + loc s - (wordAt s.rest).length) B 10 0 →
        c1 + 480 * t.rest.length + loc t + 10 + (wordAt s.rest).length ≤ c + 480 * s.rest.length + loc s ∧ t.rest.length ≤ s.rest.length := fun h => ⟨by have := h.ok; omega, h.len⟩
    refine h.ask (next_costs h62) (fun _ h => h rfl) (by omega) (by omega) (by omega) (by omega) (fun t c' h h1 => ?_) fun t c' h => ?_
    · simp only [↓reduceIte]
      refine h.adv (by decide) h1 (by omega) (by omega) fun _ h => h.use (blank_costs h62) (by omega) (by omega) (by omega) (by omega) (by omega) fun _ u c2 h _ => h.get (by omega) (by omega) fun h => .word ?_
      have hu := wordAt_le u.rest
      have h3 := h.ok; have h4 := h.err; have h5 := h.len
      split
      · next hs =>
        refine .pure ?_
        have : (wordAt u.rest).length ≤ 9 := by
          simp only [Bool.or_eq_true, beq_iff_eq] at hs
          rcases hs with (hs | hs) | hs
          · cases hr : u.rest with
            | nil => simp [wordAt]
            | cons => rw [hr] at hs; cases hs
          · cases hr : u.rest with
            | nil => simp [wordAt]
            | cons x y => rw [hr] at hs; simp at hs; subst hs; simp [wordAt, show isStart '@' = false by decide]
          · exact hstop _ hs
        exact ⟨by omega, h5⟩
      · exact (conds_costs hstop n _ u _ B (by omega)).mono fun _ v c3 ⟨g1, g2⟩ => ⟨by omega, by omega⟩
    · simp only [Bool.false_eq_true, ↓reduceIte]
      exact .pure (fin (a := acc) ⟨h.len, by have := h.ok; omega, by have := h.err; omega⟩)

theorem conds_cost {m n : Nat} {stop : String → Bool} (hstop : ∀ w, stop w = true → w.length ≤ 9) (acc : Array Cond) : Costs 480 620 (conds m stop n acc) s 0 10 210 := fun c B hB =>
  (conds_costs hstop n acc s c B (by omega)).mono fun _ _ _ ⟨h1, h2⟩ => ⟨by omega, h2, trivial⟩

theorem clauseEnd_short {w : String} (h : Parse.clauseEnd w = true) : w.length ≤ 9 := by
  simp only [Parse.clauseEnd, Bool.or_eq_true, beq_iff_eq] at h
  rcases h with (rfl | rfl) | rfl <;> decide
theorem defStart_short {w : String} (h : Parse.defStart w = true) : w.length ≤ 9 := by
  simp only [Parse.defStart, Bool.or_eq_true, beq_iff_eq] at h
  rcases h with (((rfl | rfl) | rfl) | rfl) | rfl <;> decide

/-! ### Binders -/

theorem binders_costs : ∀ n, (∀ d s, Costs 480 620 (binder n d) s 0 200 70) ∧ (∀ d acc s, Costs 480 620 (subs n d acc) s (acc.length + 20) 100 100)
  | 0 => ⟨fun d s => .of fun c A B h => by unfold binder; exact h.fail (by omega), fun d acc s => .of fun c A B h => by unfold subs; exact h.fail (by omega)⟩
  | n + 1 => by
    have ih := binders_costs n
    constructor
    · intro d s
      refine .of fun c A B h => ?_
      unfold binder
      have h0 : ∀ s, Costs 480 620 (subs n d []) s 20 100 100 := fun s => ih.2 d [] s
      ledger h62 with [upperName_costs h62, h0 _]
    · intro d acc s
      refine .of fun c A B h => ?_
      unfold subs
      have rest : ∀ (x : Sub) (t : St) (c' : Nat), Has 480 620 t c' s.rest.length A B (acc.length + 40) 60 → Within (do
          if ← isNext ',' then adv 1; subs n d (x :: acc)
          else punct ')'; tick (acc.length + 1); return (x :: acc).reverse : C (List Sub)) t c' B (Ends 480 100 s.rest.length A) := by
        intro x t c' h
        refine h.ask (next_costs h62) (fun _ h => h rfl) (by omega) (by omega) (by omega) (by omega) (fun t c' h h1 => ?_) fun t c' h => ?_
        · simp only [↓reduceIte]
          exact h.adv (by decide) h1 (by omega) (by omega) fun _ h => h.last (ih.2 _ _ _) (by omega) (by omega) (by simp only [List.length_cons]; omega)
        · simp only [Bool.false_eq_true, ↓reduceIte]
          refine h.use (punct_costs h62) (by omega) (by omega) (by omega) (by omega) (by omega) fun _ t c' h _ => ?_
          exact .tick (.pure ⟨h.len, by have := h.ok; omega⟩)
      refine h.use (blank_costs h62) (by omega) (by omega) (by omega) (by omega) (by omega) fun _ t c' h _ => h.get (by omega) (by omega) fun h => ?_
      split
      · next ch r hr =>
        split
        · refine h.deeper (by omega) (by omega) fun h => h.use (ih.1 _ _) (by omega) (by omega) (by omega) (by omega) (by omega) fun _ _ _ h _ => h.nest (by omega) (by omega) fun h => .pure ?_
          exact rest _ _ _ ⟨h.len, by have := h.ok; omega, by have := h.err; omega⟩
        · have hw := wordAt_le t.rest
          have h3 := h.ok; have h4 := h.err; have h5 := h.len
          refine .word ?_
          split
          · next hu =>
            have hu : wordAt t.rest = "_" := by simpa using hu
            have hu : (wordAt t.rest).length = 1 := by rw [hu]; decide
            refine .advs (by decide) (by rw [hr]; simp) fun u k1 k2 => .bind (.pure ?_)
            exact rest _ _ _ ⟨by omega, by omega, by omega⟩
          · refine Within.use h6 (name_costs h6) (by omega) fun x u c2 k1 _ _ k2 k3 => .local fun v k4 k5 => .bind (.pure ?_)
            have k4 := congrArg List.length k4
            exact rest _ _ _ ⟨by omega, by omega, by omega⟩
      · exact h.expected_bind (by omega) (by omega)

/-! ### Clauses, examples, rules -/

theorem clause_costs {n o : Nat} : Costs 480 620 (clause n o) s 30 90 320 := .of fun c A B h => by
  unfold clause
  ledgers h62 with [(binders_costs n).1 _ _, patOf_costs _ _, conds_cost (fun _ => clauseEnd_short) _, str_costs h62]

theorem clauses_costs {m : Nat} : ∀ (n : Nat) (acc : Array Clause) (s : St), Costs 480 620 (clauses m n acc) s 20 0 60
  | 0, _, s => .of fun c A B h => by unfold clauses; exact h.fail (by omega)
  | n + 1, _, s => .of fun c A B h => by
    unfold clauses
    ledger h62 with [clause_costs, clauses_costs n _ _]

/-- An example's value, and whether a comma comes after it: that is found after the blanks, which the value may have read already. -/
theorem Has.example {m : Nat} {f : Value → Bool → C β} (h : Has 480 620 s c N A B a b) (hb : 90 ≤ b)
    (h1 : ∀ x t c', Has 480 620 t c' N A B (a + 100) (b + 100) → 1 ≤ t.rest.length → Within (f x true) t c' B R)
    (h0 : ∀ x t c', Has 480 620 t c' N A B (a + 100) (b + 100) → Within (f x false) t c' B R) : Within (exampleValue m >>= fun x => isNext ',' >>= f x) s c B R := by
  have h5 := h.ok; have h6 := h.err
  have hl := h.len
  refine .bind ?_
  have hv : Within (exampleValue m) s (c + 1) B fun x t c1 => ∃ c0, c1 = c0 + 1 ∧ c0 + 200 * t.rest.length + loc t ≤ c + 1 + 200 * s.rest.length + loc s + 3 * Linear.blanks t.rest ∧ t.rest.length + 1 ≤ s.rest.length := by
    have hv := value_costs (L := 620) (s := s) (c := c + 1) (B := B - 1) (fuel := m) (by omega) (by omega)
    unfold Within exampleValue lift at *
    have e : (Count.value m s).1 = Parse.value m s := rfl
    cases hm : Count.value m s with
    | mk r n =>
      have hn : (Count.value m s).2 = n := by rw [hm]
      rw [hm] at hv
      unfold Parse.exampleValue
      rw [← e, hm]
      cases r with
      | ok x t => exact ⟨_, by simp only; omega, hv.1, hv.2⟩
      | error x t => dsimp only at hv ⊢; omega
  refine hv.mono fun x t c1 ⟨c0, e, g1, g2⟩ => .bind ?_
  subst e
  have hbl := Linear.blanks_le t.rest
  have hr := blanks_rounds t.rest
  have h7 := slope (K := 480) (K' := 400) (by omega) (Nat.le_of_lt g2)
  refine ((next_costs (L := 500) (Nat.le_refl _)) (c0 + 1 + 1) B (by omega)).mono fun y u c2 ⟨k1, k2, k3⟩ => ?_
  have hu : Has 480 620 u c2 N A B (a + 100) (b + 100) := ⟨by omega, by omega, by omega⟩
  cases y with
  | true => exact h1 x u c2 hu (k3 rfl)
  | false => exact h0 x u c2 hu

theorem examples_costs {m : Nat} : ∀ (n : Nat) (ok : Option Bool) (acc : Array Example) (s : St), Costs 480 620 (examples m n ok acc) s 30 0 140
  | 0, _, _, s => .of fun c A B h => by unfold examples; exact h.fail (by omega)
  | n + 1, some _, _, s => .of fun c A B h => by
    unfold examples
    refine h.use (blank_costs h62) (by omega) (by omega) (by omega) (by omega) (by omega) fun _ t c' h _ => h.get (by omega) (by omega) fun h => ?_
    refine h.example (by omega) (fun _ _ _ _ _ => ?_) fun _ _ _ _ => ?_
    · ledgers h62 with [examples_costs n _ _ _]
    · ledgers h62 with [examples_costs n _ _ _]
  | n + 1, none, _, s => .of fun c A B h => by
    unfold examples
    ledgers h62 with [examples_costs n _ _ _]

theorem rule_costs {n o : Nat} : Costs 480 620 (rule n o) s 0 150 300 := .of fun c A B h => by
  unfold rule
  ledgers h62 with [str_costs h62, clauses_costs _ _ _, examples_costs _ _ _ _]

/-! ## Definitions, imports and files -/

theorem params_costs : ∀ (n : Nat) (acc : Array String) (s : St), Costs 480 620 (params n acc) s 20 0 60
  | 0, _, s => .of fun c A B h => by unfold params; exact h.fail (by omega)
  | n + 1, _, s => .of fun c A B h => by
    unfold params
    refine h.use (blank_costs h62) (by omega) (by omega) (by omega) (by omega) (by omega) fun _ t c' h _ => h.get (by omega) (by omega) fun h => ?_
    dsimp only
    split
    · next ch r hr =>
      split
      · next hl =>
        have hs := Parse.lower_start hl
        refine .word ?_
        split
        · split
          · exact h.wordFail_bind (by omega) (by omega)
          · refine h.advWord hr hs (by omega) (by omega) fun _ _ h => ?_
            ledger h62 with [params_costs n _ _]
        · next hp =>
          have : (wordAt t.rest).length ≤ 9 := by
            have hp := Bool.eq_false_iff.mpr hp
            unfold Parse.isParamWord at hp
            simp only [Bool.and_eq_false_iff, bne_eq_false_iff_eq, Bool.not_eq_false'] at hp
            rcases hp with ((h2 | h2) | h2) | h2
            · rw [h2]; decide
            · rw [h2]; decide
            · rw [h2]; decide
            · exact reserved_short h2
          exact .pure ⟨h.len, by have := h.ok; omega⟩
      · exact h.pure (by omega)
    · exact h.pure (by omega)

theorem typeDef_costs {n o : Nat} {dep : Bool} : Costs 480 620 (typeDef n o dep) s 0 100 400 := .of fun c A B h => by
  unfold typeDef
  ledgers h62 with [upperName_costs h62, params_costs _ _ _, (typesCost n).type _ _, rule_costs]

/-! ### The names of definitions -/

/-- What a part that is counted leaves, `parse` leaves. -/
theorem Costs.gives {m : C α} {x : Parse.P α} {I : α → St → Prop} (h : Costs K L m s o g e I) (he : Erases m x) : Parse.Gives x s fun a t => t.rest.length ≤ s.rest.length ∧ I a t := by
  have h1 := h 0 _ (Nat.le_refl _)
  have h2 := he s
  unfold Within at h1
  unfold Parse.Gives
  cases hm : m s with
  | mk r n =>
    rw [hm] at h1 h2
    rw [← h2]
    cases r with
    | ok a t => exact h1.2
    | error => trivial

/-- And the other way round. -/
theorem Costs.with {m : C α} {x : Parse.P α} {I : α → St → Prop} (h : Costs K L m s o g e) (he : Erases m x) (hg : Parse.Gives x s I) : Costs K L m s o g e I := fun c B hB => by
  have h1 := h c B hB
  have h2 := he s
  unfold Within at h1 ⊢
  unfold Parse.Gives at hg
  cases hm : m s with
  | mk r n =>
    rw [hm] at h1 h2
    rw [← h2] at hg
    cases r with
    | ok a t => exact ⟨h1.1, h1.2.1, hg⟩
    | error => exact h1

theorem fnParams_costs : ∀ (n : Nat) (acc : Array String) (s : St), Costs 480 620 (fnParams n acc) s 20 100 80
  | 0, _, s => .of fun c A B h => by unfold fnParams; exact h.fail (by omega)
  | n + 1, _, s => .of fun c A B h => by
    unfold fnParams
    ledgers h62 with [fnParams_costs n _ _]

theorem fnDef_costs {n o : Nat} : Costs 480 620 (fnDef n o) s 0 100 300 := .of fun c A B h => by
  unfold fnDef
  ledgers h62 with [called_costs h62, fnParams_costs _ _ _, (exprOf_past n _).up (by omega)]

theorem patDef_costs {n o : Nat} : Costs 480 620 (patDef n o) s 0 100 400 := .of fun c A B h => by
  unfold patDef
  ledgers h62 with [called_costs h62, patOf_costs _ _, conds_cost (fun _ => defStart_short) _]

theorem citem_costs : Costs 480 620 citem s 5 200 60 := .of fun c A B h => by
  unfold citem
  refine h.use (blank_costs h62) (by omega) (by omega) (by omega) (by omega) (by omega) fun _ t c' h _ => h.get (by omega) (by omega) fun h => ?_
  dsimp only
  split
  · next r hr =>
    refine h.string hr (by omega) (by omega) (by omega) (by omega) fun _ u _ h1 => h1.get (by omega) (by omega) fun h2 => ?_
    split
    · next hu =>
      refine h2.adv2 hu (by omega) (by omega) fun v hv h3 => ?_
      split
      · next hq =>
        obtain ⟨r', hq⟩ := head_quote hq
        exact h3.string (hv.trans hq) (by omega) (by omega) (by omega) (by omega) fun _ _ _ h => h.pure (by omega)
      · exact h3.expected (by omega) (by omega)
    · exact h2.pure (by omega)
  · next ch r _ hr =>
    have h1 := lowWord_le t.rest
    have h2 := wordAt_le t.rest
    have h3 := h.ok; have h4 := h.err; have h5 := h.len
    refine .test ?_
    split
    · next hc =>
      rw [Bool.and_eq_true] at hc
      refine .word (.advWord hr (Parse.lower_start hc.1) fun u _ k1 k2 k3 => .pure ⟨by omega, by omega⟩)
    · exact .expected (by omega)
  · exact h.expected (by omega) (by omega)

theorem citems_costs : ∀ (n : Nat) (acc : Array CItem) (s : St), Costs 480 620 (citems n acc) s 20 0 60
  | 0, _, s => .of fun c A B h => by unfold citems; exact h.fail (by omega)
  | n + 1, _, s => .of fun c A B h => by
    unfold citems
    ledgers h62 with [citem_costs, citems_costs n _ _]

theorem charsDef_costs {n o : Nat} : Costs 480 620 (charsDef n o) s 0 100 300 := .of fun c A B h => by
  unfold charsDef
  ledgers h62 with [called_costs h62, citem_costs, citems_costs _ _ _]

theorem importNames_costs : ∀ (n : Nat) (acc : Array (String × Nat)) (s : St), Costs 480 620 (importNames n acc) s 20 100 80
  | 0, _, s => .of fun c A B h => by unfold importNames; exact h.fail (by omega)
  | n + 1, _, s => .of fun c A B h => by
    unfold importNames
    ledgers h62 with [upperName_costs h62, importNames_costs n _ _]

theorem module_costs : Costs 480 620 module s 5 100 60 := .of fun c A B h => by
  unfold module
  refine h.use (blank_costs h62) (by omega) (by omega) (by omega) (by omega) (by omega) fun _ t c' h _ => h.get (by omega) (by omega) fun h => ?_
  have h3 := h.ok; have h4 := h.err; have h5 := h.len
  have goOn : ∀ {k c1 : Nat} {x : String}, 1 ≤ k → k ≤ t.rest.length → c1 ≤ c' + 1 + 2 * k + 5 → Within (adv k >>= fun _ => Pure.pure x) t c1 B (Ends 480 100 s.rest.length A) := by
    intro k c1 x hk1 hk hc
    refine .bind (.adv fun u k1 k2 => .pure ?_)
    have := congrArg List.length k1
    rw [List.length_drop] at this
    exact ⟨by omega, by omega⟩
  dsimp only
  split
  · next ch r hr =>
    have hw : ((t.rest.drop 4).takeWhile isIdentChar).length ≤ t.rest.length - 4 := by
      have := (List.takeWhile_sublist (p := isIdentChar) (l := t.rest.drop 4)).length_le
      rw [List.length_drop] at this; exact this
    have h6 : 5 ≤ t.rest.length := by rw [hr]; simp
    split
    · exact .tick (goOn (by omega) (by omega) (by omega))
    · exact h.expected (by omega) (by omega)
  · next ch r _ hr =>
    have hw := fun p => (List.takeWhile_sublist (p := p) (l := r)).length_le
    have h6 : t.rest.length = r.length + 1 := by rw [hr]; simp
    generalize hm : List.takeWhile _ r = m
    have hm : m.length ≤ r.length := by rw [← hm]; exact hw _
    refine .tick ?_
    split
    · exact goOn (by omega) (by omega) (by omega)
    · exact .expected (by omega)
  · exact h.expected (by omega) (by omega)

theorem importDef_costs {n o : Nat} : Costs 480 620 (importDef n o) s 5 50 200 := .of fun c A B h => by
  unfold importDef
  ledgers h62 with [module_costs, importNames_costs _ _ _]

/-- What a part leaves of the text is no longer than the text. -/
theorem shorter {m : C α} {x : Parse.P α} {I : α → St → Prop} (h : Costs K L m s o g e I) (he : Erases m x) : Parse.Gives x s fun _ t => t.rest.length ≤ s.rest.length :=
  (h.gives he).mono fun _ _ h => h.1

theorem any_gives {x : Parse.P α} : Parse.Gives x s fun _ _ => True := by unfold Parse.Gives; split <;> trivial

/-- A definition that starts with its name and one more character. -/
theorem named_gives {w : String} {ch : Char} {f : String → Parse.P Def} (h : ∀ x s, Parse.Gives (f x) s fun d t => d.others = [x] ∧ t.rest.length ≤ s.rest.length) :
    Parse.Gives (Parse.name w >>= fun x => Parse.punct ch >>= fun _ => f x) s fun d t => namesSize d.others + t.rest.length ≤ s.rest.length := by
  refine .bind (((called_costs h62).gives (name_erases w)).mono fun x t ⟨_, h1⟩ => .bind ((Parse.punct_reads ch t).mono fun _ u h2 => (h x u).mono fun d v ⟨h3, h4⟩ => ?_))
  have := h2.rest
  rw [h3]; simp only [namesSize, List.map_cons, List.map_nil, List.sum_cons, List.sum_nil]; omega

theorem fnDef_names {n o : Nat} : Parse.Gives (Parse.fnDef n o) s fun d t => namesSize d.others + t.rest.length ≤ s.rest.length := by
  unfold Parse.fnDef
  refine named_gives fun x s => ?_
  have rest : ∀ (xs : Array String) (t : St), t.rest.length ≤ s.rest.length → Parse.Gives (do Parse.punct '='; return .fn x o xs (← Parse.exprOf (Parse.expr n 0)) : Parse.P Def) t fun d t => d.others = [x] ∧ t.rest.length ≤ s.rest.length := by
    intro xs t h
    refine .bind ((Parse.punct_reads '=' t).mono fun _ u h2 => .bind ((shorter (exprOf_past n u) (exprOf_erases ((exprsErase _).expr _))).mono fun _ v h3 => .pure ⟨rfl, ?_⟩))
    have := h2.rest; omega
  refine .bind ((Parse.isNext_reads ')' s).mono fun b t h1 => ?_)
  have h1 := h1.rest
  split
  · exact .bind ((Parse.Reads.adv t).mono fun _ u h2 => .bind (.pure (rest _ _ (by have := h2.rest; omega))))
  · exact .bind ((shorter (fnParams_costs _ _ _) (fnParams_erases _ _)).mono fun _ u h2 => rest _ _ (by omega))

theorem patDef_names {n o : Nat} : Parse.Gives (Parse.patDef n o) s fun d t => namesSize d.others + t.rest.length ≤ s.rest.length := by
  unfold Parse.patDef
  refine named_gives fun x s => ?_
  refine .bind ((shorter (patOf_costs n s) (patOf_erases _)).mono fun p t h1 => .bind (((isWord_costs h62).gives (isWord_erases _)).mono fun b u h2 => ?_))
  split
  · refine .bind ((Parse.Reads.adv u).mono fun _ v h3 => .bind ((shorter (conds_cost (fun _ => defStart_short) _) (conds_erases _ _ _ _)).mono fun _ w h4 => .pure ⟨rfl, ?_⟩))
    have := h3.rest; omega
  · exact .pure ⟨rfl, by omega⟩

theorem charsDef_names {n o : Nat} : Parse.Gives (Parse.charsDef n o) s fun d t => namesSize d.others + t.rest.length ≤ s.rest.length := by
  unfold Parse.charsDef
  refine named_gives fun x s => ?_
  refine .bind ((shorter citem_costs citem_erases).mono fun p t h1 => .bind ((shorter (citems_costs _ _ _) (citems_erases _ _)).mono fun _ u h2 => .pure ⟨rfl, by omega⟩))

theorem typeDef_names {n o : Nat} {dep : Bool} : Parse.Gives (Parse.typeDef n o dep) s fun d t => namesSize d.others + t.rest.length ≤ s.rest.length := by
  have h1 : Parse.Gives (Parse.typeDef n o dep) s fun d _ => d.others = [] := by
    unfold Parse.typeDef
    refine .bind (any_gives.mono fun _ _ _ => .bind (any_gives.mono fun _ _ _ => .bind (any_gives.mono fun _ _ _ => .bind (any_gives.mono fun _ _ _ => .bind (any_gives.mono fun _ _ _ =>
      .bind (any_gives.mono fun _ _ _ => .bind (any_gives.mono fun _ _ _ => .bind (any_gives.mono fun _ _ _ => .bind (any_gives.mono fun _ _ _ => .bind (any_gives.mono fun _ _ _ =>
      .bind (any_gives.mono fun _ _ _ => ?_)))))))))))
    split
    · exact .bind (any_gives.mono fun _ _ _ => .bind (any_gives.mono fun _ _ _ => .bind (.pure (.pure rfl))))
    · exact .bind (.pure (.pure rfl))
  have h2 := shorter (typeDef_costs (s := s) (n := n) (o := o) (dep := dep)) (typeDef_erases _ _ _)
  unfold Parse.Gives at *
  cases hx : Parse.typeDef n o dep s with
  | ok d t => rw [hx] at h1 h2; dsimp only at h1 h2 ⊢; rw [h1]; simpa [namesSize] using h2
  | error => trivial

/-- What the last check takes for the definitions so far. -/
def defsSize (f : File) : Nat := f.defs.size + namesSize (f.defs.toList.flatMap Def.others)

theorem items_costs {m : Nat} : ∀ (n : Nat) (f : File) (s : St) (c B : Nat), c + 620 * s.rest.length + loc s + 500 ≤ B →
    Within (items m n f) s c B fun f' t c' => c' + 490 * t.rest.length + loc t + defsSize f' ≤ c + 490 * s.rest.length + loc s + defsSize f + 40
  | 0, f, s, c, B, hB => by unfold items; exact .fail (by omega)
  | n + 1, f, s, c, B, hB => by
    unfold items
    have h : Has 480 620 s c s.rest.length (c + 480 * s.rest.length + loc s + 40) B 40 500 := ⟨Nat.le_refl _, by omega, by omega⟩
    refine h.use (blank_costs h62) (by omega) (by omega) (by omega) (by omega) (by omega) fun _ t c1 h _ => h.get (by omega) (by omega) fun h => ?_
    split
    · refine .pure ?_
      have := h.ok; have := h.len; omega
    · refine h.use (attributes_costs _ _ _ _) (by omega) (by omega) (by omega) (by omega) (by omega) fun x u c2 h _ => ?_
      refine h.use (blank_costs h62) (by omega) (by omega) (by omega) (by omega) (by omega) fun _ v c3 h _ => h.get (by omega) (by omega) fun h => ?_
      have hw : ∀ w : String, 1 ≤ w.length → hasWord w v.rest = true → 1 ≤ v.rest.length := fun w h1 h2 => Nat.le_trans h1 (Parse.hasWord_length h2)
      -- A definition, after its word.
      have defn : ∀ {k e : Nat} {d : C Def}, 1 ≤ k → 1 ≤ v.rest.length → e ≤ 400 → (∀ s, Costs 480 620 d s 0 100 e fun d t => namesSize d.others + t.rest.length ≤ s.rest.length) →
          Within (adv k >>= fun _ => d >>= fun d => items m n { f with defs := f.defs.push d }) v (c3 + 1) B
            fun f' t c' => c' + 490 * t.rest.length + loc t + defsSize f' ≤ c + 490 * s.rest.length + loc s + defsSize f + 40 := by
        intro k e d hk hr he hd
        refine .advs hk hr fun u1 k1 k2 => ?_
        have h1 := h.ok; have h2 := h.err; have h3 := h.len
        refine Within.use h62 (hd _) (by omega) fun x u2 c4 k3 _ _ k4 k5 => ?_
        refine (items_costs n _ u2 c4 B (by omega)).mono fun f' t c' k6 => ?_
        have : defsSize { f with defs := f.defs.push x } = defsSize f + 1 + namesSize x.others := by
          unfold defsSize; simp only [Array.size_push, Array.toList_push, List.flatMap_append, namesSize_append, List.flatMap_cons, List.flatMap_nil, List.append_nil]; omega
        rw [this] at k6; omega
      dsimp only
      split
      · next h1 => exact defn (by decide) (hw _ (by decide) h1) (Nat.le_refl _) fun s => typeDef_costs.with (typeDef_erases _ _ _) typeDef_names
      · split
        · exact h.expected (by omega) (by omega)
        · split
          · next h1 =>
            split
            · exact .fail_bind (by have := h.err; omega)
            refine h.adv (by decide) (hw _ (by decide) h1) (by omega) (by omega) fun u1 h => h.use importDef_costs (by omega) (by omega) (by omega) (by omega) (by omega) fun i u2 c4 h _ => ?_
            have h1 := h.ok; have h2 := h.err; have h3 := h.len
            refine (items_costs n _ u2 c4 B (by omega)).mono fun f' t c' k6 => ?_
            have : defsSize { f with imports := f.imports.push i } = defsSize f := rfl
            rw [this] at k6; omega
          · split
            · next h1 => exact defn (by decide) (hw _ (by decide) h1) (by decide) fun s => fnDef_costs.with (fnDef_erases _ _) fnDef_names
            · split
              · next h1 => exact defn (by decide) (hw _ (by decide) h1) (Nat.le_refl _) fun s => patDef_costs.with (patDef_erases _ _) patDef_names
              · split
                · next h1 => exact defn (by decide) (hw _ (by decide) h1) (by decide) fun s => charsDef_costs.with (charsDef_erases _ _) charsDef_names
                · exact h.expected (by omega) (by omega)

end Count

theorem parseFromC_work (t : Text) (o : Nat) : (parseFromC t o).2 ≤ 620 * t.length + 506 := by
  unfold parseFromC
  split
  · simp only; omega
  · dsimp only
    have h := Count.items_costs (m := 16 * (t.length + 2)) (16 * (t.length + 2)) {} { rest := t, off := o } 0 (620 * t.length + 500) (by simp [Count.loc, namesSize])
    unfold Count.Within at h
    cases hm : Count.items (16 * (t.length + 2)) (16 * (t.length + 2)) {} { rest := t, off := o } with
    | mk r n =>
      rw [hm] at h
      cases r with
      | error e s => dsimp only at h ⊢; omega
      | ok f s =>
        have e1 : Count.loc { rest := t, off := o } = 0 := by simp [Count.loc, namesSize]
        have e2 : Count.defsSize {} = 0 := by simp [Count.defsSize, namesSize]
        have e3 : fileCost f s = Count.defsSize f + Count.loc s + 1 := rfl
        rw [e1, e2] at h
        dsimp only at h ⊢
        rw [e3]; omega

/--
**Reading a schema file takes linear work** (core §14): the parser takes at
most `620 · n + 506` steps for a text of `n` characters, whether it gives a
file or an error; and what it gives is what `parse` gives.
-/
theorem parseC_work (input : Text) : (parseC input).1 = parse input ∧ (parseC input).2 ≤ 620 * input.length + 506 := by
  refine ⟨parseC_eq input, ?_⟩
  unfold parseC
  split
  · next r => have := parseFromC_work r 1; simp only [List.length_cons]; omega
  · exact parseFromC_work _ 0

end Haus.Compiled
