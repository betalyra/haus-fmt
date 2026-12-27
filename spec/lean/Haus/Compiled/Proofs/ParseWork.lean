import Haus.Compiled.Proofs.ValueLength
import Haus.Compiled.Proofs.ParseAgrees
import Haus.Compiled.Proofs.Weighing

/-!
# Reading a schema file takes linear work (core §14, "The work of loading")

`parseC_work` (`ParseWorkRules.lean`): the parser of schema files, its steps
counted (`Haus.Compiled.parseC`), takes at most `620 · n + 506` steps for a
text of `n` characters, whether it gives a file or an error, and gives what
`parse` gives. Here are the rules it is proven with, the leaves and the
expressions.

`Costs K L m s o g e I`: from the state `s`, `m` ends with at most `o` steps
more than `K` for each character it reads, less `g`; and `I` holds then. An
error comes after at most `e` steps and `L` for each character that was left:
`L` is a little larger the further out a part stands, which pays for the
words that are looked at before it is known what they are (`ahead`).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

theorem namesSize_append (a b : List String) : namesSize (a ++ b) = namesSize a + namesSize b := by simp [namesSize]

namespace Count
open Parse (St Ws hasWord wordAt isStart startsAtom startsPart startsIs wsGo)

variable {α β : Type}

/-- What the names of captures, parameters and binders take at the end. -/
def loc (s : St) : Nat := namesSize (s.locals.toList.map (·.1))

/-! ## Running a part -/

/-- `m`, run from `s` when `c` steps were taken: `Q` holds for its answer, the state and the steps; an error comes within `B` steps. -/
def Within (m : C α) (s : St) (c : Nat) (B : Nat) (Q : α → St → Nat → Prop) : Prop :=
  match m s with
  | (.ok a t, n) => Q a t (c + n)
  | (.error _ _, n) => c + n ≤ B

variable {s : St} {c B : Nat} {Q : α → St → Nat → Prop} {R : β → St → Nat → Prop}

theorem Within.pure {a : α} (h : Q a s c) : Within (Pure.pure a) s c B Q := h

theorem Within.bind {m : C α} {f : α → C β} (h : Within m s (c + 1) B fun a t c' => Within (f a) t c' B R) : Within (m >>= f) s c B R := by
  unfold Within at h ⊢
  simp only [Bind.bind]
  cases hm : m s with
  | mk r n => cases r with
    | error e t => rw [hm] at h; show c + (n + 1) ≤ B; dsimp only at h; omega
    | ok a t =>
      rw [hm] at h
      dsimp only at h ⊢
      cases hf : f a t with
      | mk r' n' =>
        rw [hf] at h
        have e : c + (n + 1 + n') = c + 1 + n + n' := by omega
        cases r' <;> (dsimp only at h ⊢; rw [e]; exact h)

theorem Within.mono {m : C α} {Q' : α → St → Nat → Prop} (h : Within m s c B Q) (hQ : ∀ a t c', Q a t c' → Q' a t c') : Within m s c B Q' := by
  unfold Within at h ⊢
  cases hm : m s with
  | mk r n => rw [hm] at h; cases r <;> first | exact hQ _ _ _ h | exact h

theorem Within.get {f : St → C β} (h : Within (f s) s (c + 1) B R) : Within (MonadState.get >>= f) s c B R := .bind h
theorem Within.set {t : St} {f : Unit → C β} (h : Within (f ()) t (c + 1) B R) : Within (set t >>= f) s c B R := .bind h
theorem Within.tick {n : Nat} {f : Unit → C β} (h : Within (f ()) s (c + 1 + n) B R) : Within (tick n >>= f) s c B R := .bind h
theorem Within.word {t : Text} {f : String → C β} (h : Within (f (wordAt t)) s (c + 1 + ((wordAt t).length + 1)) B R) : Within (word t >>= f) s c B R := .bind h
theorem Within.test {p : Text → Bool} {t : Text} {f : Bool → C β} (h : Within (f (p t)) s (c + 1 + (lowWord t + 1)) B R) : Within (test p t >>= f) s c B R := .bind h

/-- What `isTest` reads, but one step. -/
def ahead (t : Text) : Nat :=
  lowWord t + if t.head?.any isLowerStart && wordAt t != "_" && !RuleLang.reserved (wordAt t) then wsRounds .blank (t.drop (wordAt t).length) else 0

theorem Within.isTest {t : Text} {f : Bool → C β} (h : Within (f (startsIs t)) s (c + 1 + (ahead t + 1)) B R) : Within (isTest t >>= f) s c B R := by
  refine .bind ?_
  unfold Within Count.isTest
  dsimp only
  unfold ahead at h
  rw [show lowWord t + 1 + (if (t.head?.any isLowerStart && wordAt t != "_" && !RuleLang.reserved (wordAt t)) = true then wsRounds .blank (t.drop (wordAt t).length) else 0)
    = lowWord t + (if (t.head?.any isLowerStart && wordAt t != "_" && !RuleLang.reserved (wordAt t)) = true then wsRounds .blank (t.drop (wordAt t).length) else 0) + 1 by omega]
  exact h

theorem Within.fail {k : Code} {r : String} (h : c + 1 ≤ B) : Within (fail k r : C α) s c B Q := h
theorem Within.failAt {k : Code} {r : String} {o : Nat} (h : c + 1 ≤ B) : Within (failAt k r o : C α) s c B Q := h
theorem Within.expected {w : String} {k : Code} (h : c + s.rest.length + 1 ≤ B) : Within (expected w k : C α) s c B Q := h
theorem Within.fail_bind {k : Code} {r : String} {f : α → C β} (h : c + 2 ≤ B) : Within (Count.fail k r >>= f) s c B R := .bind (.fail h)
theorem Within.failAt_bind {k : Code} {r : String} {o : Nat} {f : α → C β} (h : c + 2 ≤ B) : Within (Count.failAt k r o >>= f) s c B R := .bind (.failAt h)
theorem Within.expected_bind {w : String} {k : Code} {f : α → C β} (h : c + s.rest.length + 2 ≤ B) : Within (Count.expected w k >>= f) s c B R := .bind (.expected (by omega))

theorem Within.adv {k : Nat} {Q : Unit → St → Nat → Prop} (h : ∀ t : St, t.rest = s.rest.drop k → loc t = loc s → Q () t (c + 1)) : Within (adv k) s c B Q :=
  h { s with rest := s.rest.drop k, off := s.off + k } rfl rfl

/-! ## The cost of a part -/

/-- See the head of the file. -/
def Costs (K L : Nat) (m : C α) (s : St) (o g e : Nat) (I : α → St → Prop := fun _ _ => True) : Prop :=
  ∀ c B, c + L * s.rest.length + loc s + e ≤ B →
    Within m s c B fun a t c' => c' + K * t.rest.length + loc t + g ≤ c + K * s.rest.length + loc s + o ∧ t.rest.length ≤ s.rest.length ∧ I a t

variable {K L o g e : Nat} {I : α → St → Prop}

theorem slack {a b : Nat} (hL : 500 ≤ L) (hK : K ≤ 500) (h : a ≤ b) : L * a + K * b ≤ L * b + K * a := by
  obtain ⟨k, rfl⟩ := Nat.exists_eq_add_of_le (Nat.le_trans hK hL)
  have := Nat.mul_le_mul_left k h
  rw [Nat.add_mul, Nat.add_mul]; omega

/-- A part whose cost is known, and what comes after it. -/
theorem Within.use {m : C α} {f : α → C β} (hL : 500 ≤ L) (h : Costs K L m s o g e I) (hB : c + 1 + L * s.rest.length + loc s + e ≤ B)
    (hf : ∀ a t c', c' + K * t.rest.length + loc t + g ≤ c + 1 + K * s.rest.length + loc s + o → c' + L * t.rest.length + loc t + g ≤ c + 1 + L * s.rest.length + loc s + o →
      500 * t.rest.length ≤ L * t.rest.length → t.rest.length ≤ s.rest.length → I a t → Within (f a) t c' B R) (hK : K ≤ 500 := by decide) :
    Within (m >>= f) s c B R :=
  .bind ((h (c + 1) B hB).mono fun a t c' ⟨h1, h2, h3⟩ => hf a t c' h1 (by have := slack hL hK h2; omega) (Nat.mul_le_mul_right _ hL) h2 h3)

/-- A part whose cost is known, at the end. -/
theorem Within.last {m : C α} (h : Costs K L m s o g e I) (hB : c + L * s.rest.length + loc s + e ≤ B)
    (hQ : ∀ a t c', c' + K * t.rest.length + loc t + g ≤ c + K * s.rest.length + loc s + o → t.rest.length ≤ s.rest.length → I a t → Q a t c') : Within m s c B Q :=
  (h c B hB).mono fun a t c' ⟨h1, h2, h3⟩ => hQ a t c' h1 h2 h3

/-! ## Blanks -/

theorem rounds_start (w : Ws) (t : Text) : ∀ d o, w = .comment d o → ∀ o', wsRounds (.comment d o') t = wsRounds w t := by
  fun_induction wsRounds w t <;> intro d' o1 h o' <;> cases h <;> simp_all [wsRounds]
  all_goals grind

theorem wsGo_len : ∀ (w : Ws) (t : Text) (o : Nat),
    (match wsGo w t o with | .ok (r, _) => wsRounds w t + r.length ≤ t.length + 1 | .error _ => wsRounds w t ≤ t.length + 1) := by
  intro w t o
  fun_induction wsGo w t o <;> simp_all [wsRounds]
  all_goals first
    | omega
    | (rename_i o ih; rw [rounds_start _ _ 1 o rfl 0]; revert ih; split <;> intro ih <;> omega)
    | (rename_i ih; revert ih; split <;> intro ih <;> grind)

/-- Where no blank and no comment starts, looking takes one step. -/
theorem rounds_one {c : Char} {r : Text} (h : (c == ' ' || c == '\n' || c == '\t' || c == '\r' || c == '/') = false) : wsRounds .blank (c :: r) = 1 := by
  simp only [Bool.or_eq_false_iff, beq_eq_false_iff_ne] at h
  rw [wsRounds]
  all_goals intros; simp_all

/-- What blanks don't change: the word that comes next, if one stands here. -/
abbrev Same (s t : Text) : Prop :=
  t.length + Linear.blanks s ≤ s.length ∧ wsRounds .blank s + t.length ≤ s.length + 1 ∧ 1 ≤ wsRounds .blank s ∧
    (wordAt s).length ≤ (wordAt t).length ∧ lowWord s ≤ lowWord t ∧ ahead s ≤ ahead t

theorem rounds_pos (w : Ws) (t : Text) : 1 ≤ wsRounds w t := by
  unfold wsRounds
  split <;> first | omega | (split <;> omega)

theorem blank_word {c : Char} {r : Text} (h : (c == ' ' || c == '\n' || c == '\t' || c == '\r' || c == '/') = true) :
    wordAt (c :: r) = "" ∧ lowWord (c :: r) = 0 ∧ ahead (c :: r) = 0 := by
  have h1 : isStart c = false := by
    simp only [Bool.or_eq_true, beq_iff_eq] at h
    rcases h with (((rfl | rfl) | rfl) | rfl) | rfl <;> decide
  have h2 : isLowerStart c = false := by
    cases h2 : isLowerStart c with
    | false => rfl
    | true => simp [isStart, h2] at h1
  simp [wordAt, h1, lowWord, h2, ahead]

theorem wsGo_blanks : ∀ (t : Text) (o : Nat) (r : Text) (o' : Nat), wsGo .blank t o = .ok (r, o') → r.length + Linear.blanks t ≤ t.length
  | [], o, r, o', h => by simp [wsGo] at h; simp [h.1, Linear.blanks]
  | c :: t, o, r, o', h => by
    rw [Linear.blanks_cons]
    split
    · next hc =>
      simp only [isBlank, Bool.or_eq_true, beq_iff_eq] at hc
      have : wsGo .blank t (o + 1) = .ok (r, o') := by rcases hc with rfl | rfl <;> simpa [wsGo] using h
      have := wsGo_blanks t _ _ _ this
      simp only [List.length_cons]; omega
    · exact Parse.wsGo_le _ _ _ _ _ h

/-- `L` characters for each that is left are more than one for each. -/
theorem least {n : Nat} (hL : 500 ≤ L) : 500 * n ≤ L * n := Nat.mul_le_mul_right n hL

theorem ws_costs (hL : 500 ≤ L) (s : St) : Costs 400 L ws s 101 (100 * wsRounds .blank s.rest) 1 fun _ t => Same s.rest t.rest := by
  intro c B hB
  have stay : wsRounds .blank s.rest = 1 → Linear.blanks s.rest = 0 → Same s.rest s.rest := fun h1 h2 =>
    ⟨by omega, by omega, rounds_pos _ _, Nat.le_refl _, Nat.le_refl _, Nat.le_refl _⟩
  have hL := least (n := s.rest.length) hL
  show Within (lift Parse.ws fun s => wsRounds .blank s.rest) s c B _
  unfold Within lift
  dsimp only
  have key := wsGo_len .blank s.rest s.off
  cases hr : s.rest with
  | nil =>
    have e : Parse.ws s = .ok () s := by
      show (match s.rest with | c :: _ => _ | [] => _ : Parse.P Unit) s = _
      rw [hr]; rfl
    rw [e]
    have h1 : wsRounds .blank ([] : Text) = 1 := rfl
    dsimp only
    rw [h1, hr]
    exact ⟨by simp; omega, Nat.le_refl _, by rw [← hr]; exact stay (by rw [hr]; rfl) (by rw [hr]; rfl)⟩
  | cons d r =>
    cases hd : (d == ' ' || d == '\n' || d == '\t' || d == '\r' || d == '/') with
    | false =>
      have e : Parse.ws s = .ok () s := by
        show (match s.rest with | c :: _ => _ | [] => _ : Parse.P Unit) s = _
        rw [hr]; simp only [hd]; rfl
      have h1 := rounds_one (r := r) hd
      rw [e]
      dsimp only
      rw [h1, hr]
      refine ⟨by omega, Nat.le_refl _, ?_⟩
      have := stay (by rw [hr]; exact h1) (by
        rw [hr]; simp only [Bool.or_eq_false_iff] at hd
        rw [Linear.blanks_cons]; simp [isBlank, hd.1.1.1.1, hd.1.1.2])
      rw [hr] at this; exact this
    | true =>
      have hw := blank_word (r := r) hd
      have e : Parse.ws s = (match wsGo .blank s.rest s.off with
          | .ok (r, o) => set { s with rest := r, off := o }
          | .error e => throw e : Parse.P Unit) s := by
        show (match s.rest with | c :: _ => _ | [] => _ : Parse.P Unit) s = _
        rw [hr]; simp only [hd]; rw [← hr]; rfl
      rw [e]
      have hb := wsGo_blanks s.rest s.off
      cases hg : wsGo .blank s.rest s.off with
      | error e =>
        rw [hg] at key
        show c + wsRounds .blank (d :: r) ≤ B
        rw [← hr]; dsimp only at key; omega
      | ok p =>
        obtain ⟨r', o'⟩ := p
        rw [hg] at key
        have hb := hb _ _ hg
        dsimp only at key
        show c + wsRounds .blank (d :: r) + 400 * r'.length + loc { s with rest := r', off := o' } + 100 * wsRounds .blank (d :: r) ≤ _ ∧ r'.length ≤ _ ∧ Same (d :: r) r'
        rw [← hr]
        have : loc { s with rest := r', off := o' } = loc s := rfl
        rw [this]
        exact ⟨by omega, by omega, hb, key, rounds_pos _ _, by rw [hr, hw.1]; exact Nat.zero_le _, by rw [hr, hw.2.1]; exact Nat.zero_le _, by rw [hr, hw.2.2]; exact Nat.zero_le _⟩

/-! ## The leaves -/

theorem blanks_rounds : ∀ (t : Text), Linear.blanks t + 1 ≤ wsRounds .blank t
  | [] => by simp [Linear.blanks, wsRounds]
  | c :: t => by
    have ih := blanks_rounds t
    rw [Linear.blanks_cons]
    split
    · next hc =>
      simp only [isBlank, Bool.or_eq_true, beq_iff_eq] at hc
      rcases hc with rfl | rfl <;> (rw [wsRounds]; omega)
    · have := rounds_pos .blank (c :: t); omega

theorem wordAt_le (t : Text) : (wordAt t).length ≤ t.length := by
  cases t with
  | nil => simp [wordAt]
  | cons c r =>
    cases h : isStart c with
    | true => exact (Parse.wordAt_cons h).2
    | false => simp [wordAt, h]

theorem lowWord_le (t : Text) : lowWord t ≤ (wordAt t).length := by unfold lowWord; split <;> omega

/-- Going on, which can't fail. -/
theorem Within.advs {k : Nat} {f : Unit → C β} (hk : 1 ≤ k) (_ : 1 ≤ s.rest.length)
    (hf : ∀ t : St, t.rest.length + 1 ≤ s.rest.length → loc t = loc s → Within (f ()) t (c + 2) B R) : Within (Count.adv k >>= f) s c B R :=
  .bind (.adv fun t h1 h2 => hf t (by have := congrArg List.length h1; rw [List.length_drop] at this; omega) h2)

/-- Going on over a word. -/
theorem Within.advWord {ch : Char} {r : Text} {f : Unit → C β} (hr : s.rest = ch :: r) (hc : isStart ch = true)
    (hf : ∀ t : St, t.rest = s.rest.drop (wordAt s.rest).length → t.rest.length + (wordAt s.rest).length = s.rest.length → 1 ≤ (wordAt s.rest).length → loc t = loc s →
      Within (f ()) t (c + 2) B R) : Within (Count.adv (wordAt s.rest).length >>= f) s c B R :=
  .bind (.adv fun t h1 h2 => hf t h1 (by have := congrArg List.length h1; rw [List.length_drop] at this; have := wordAt_le s.rest; omega)
    (by have := (Parse.wordAt_cons (r := r) hc).1; rw [← hr] at this; exact this) h2)

theorem adv_costs {k : Nat} (_ : 500 ≤ L) (hk : 1 ≤ k) (hr : 1 ≤ s.rest.length) : Costs 400 L (adv k) s 1 400 1 fun _ t => t.rest.length + 1 ≤ s.rest.length := by
  intro c B hB
  refine .adv fun t h1 h2 => ?_
  have := congrArg List.length h1
  rw [List.length_drop] at this
  rw [h2]; omega

/-- A step that changes neither the text nor the names. -/
theorem still_costs {f : St → α × St} (_ : 500 ≤ L) (h : ∀ s, (f s).2.rest = s.rest ∧ (f s).2.locals = s.locals) : Costs 400 L (modifyGet f) s 0 0 0 fun _ t => t.rest = s.rest := by
  intro c B hB
  show c + 0 + 400 * (f s).2.rest.length + loc (f s).2 + 0 ≤ _ ∧ _
  have : loc (f s).2 = loc s := by unfold loc; rw [(h s).2]
  rw [(h s).1, this]
  exact ⟨by omega, Nat.le_refl _, (h s).1⟩

/-- Closes what is linear. -/
macro "lin" : tactic => `(tactic| (try simp only [List.length_cons, List.length_nil] at *) <;> omega)

/-- Goes through a part; `h, …` are the costs of the parts that it is made of, at `L`. -/
syntax "steps" ident "[" term,* "]" : tactic
macro_rules
  | `(tactic| steps $hL [$ts,*]) => `(tactic| repeat' with_reducible first
      | exact Within.fail (by lin) | exact Within.failAt (by lin) | exact Within.expected (by lin)
      | exact Within.fail_bind (by lin) | exact Within.failAt_bind (by lin) | exact Within.expected_bind (by lin)
      | refine Within.get ?_ | refine Within.tick ?_ | refine Within.word ?_ | refine Within.test ?_ | refine Within.isTest ?_
      | refine Within.use $hL (by first $[| exact $ts]*) (by lin) fun _ _ _ _ _ _ _ _ => ?_
      | refine Within.last (by first $[| exact $ts]*) (by lin) fun _ _ _ _ _ _ => ?_
      | refine Within.pure ?_
      | split
      | dsimp only)

theorem isWord_costs {w : String} (hL : 500 ≤ L) : Costs 400 L (isWord w) s 110 (100 * wsRounds .blank s.rest) 10 fun b t => Same s.rest t.rest ∧ (b = true → hasWord w t.rest = true ∧ w.length ≤ t.rest.length) := by
  intro c B hB
  have hl := least (n := s.rest.length) hL
  unfold isWord
  steps hL [ws_costs hL _]
  exact ⟨by lin, by lin, by assumption, fun h => ⟨h, Parse.hasWord_length h⟩⟩

theorem isNext_costs {ch : Char} (hL : 500 ≤ L) : Costs 400 L (isNext ch) s 110 (100 * wsRounds .blank s.rest) 10 fun b t => Same s.rest t.rest ∧ (b = true → ∃ r, t.rest = ch :: r) := by
  intro c B hB
  have hl := least (n := s.rest.length) hL
  unfold isNext
  steps hL [ws_costs hL _]
  · next d r h => exact ⟨by lin, by lin, by assumption, fun hb => ⟨r, by rw [h, beq_iff_eq.mp hb]⟩⟩
  · exact ⟨by lin, by lin, by assumption, by simp⟩

theorem keyword_costs {w : String} (hL : 500 ≤ L) (hw : 1 ≤ w.length) : Costs 400 L (keyword w) s 0 280 20 fun _ t => wsRounds .blank s.rest + t.rest.length ≤ s.rest.length + 1 := by
  intro c B hB
  have hl := least (n := s.rest.length) hL
  unfold keyword
  refine Within.use hL (isWord_costs hL) (by lin) fun b t c' h1 _ _ h2 h3 => ?_
  split
  · next hb => exact Within.last (adv_costs hL hw (by have := (h3.2 hb).2; omega)) (by lin) fun _ _ _ _ _ _ => ⟨by lin, by lin, by lin⟩
  · exact .expected (by lin)

theorem punct_costs {ch : Char} (hL : 500 ≤ L) : Costs 400 L (punct ch) s 0 280 20 := by
  intro c B hB
  have hl := least (n := s.rest.length) hL
  unfold punct
  refine Within.use hL (isNext_costs hL) (by lin) fun b t c' h1 _ _ h2 h3 => ?_
  split
  · next hb =>
    obtain ⟨r, hr⟩ := h3.2 hb
    exact Within.last (adv_costs hL (Nat.le_refl _) (by rw [hr]; simp)) (by lin) fun _ _ _ _ _ _ => ⟨by lin, by lin, trivial⟩
  · exact .expected (by lin)

theorem isDots_costs (hL : 500 ≤ L) : Costs 400 L isDots s 110 (100 * wsRounds .blank s.rest) 10 fun b t => Same s.rest t.rest ∧ (b = true → 2 ≤ t.rest.length) := by
  intro c B hB
  have hl := least (n := s.rest.length) hL
  unfold isDots
  steps hL [ws_costs hL _]
  · next h => exact ⟨by lin, by lin, by assumption, fun _ => by rw [h]; simp⟩
  · exact ⟨by lin, by lin, by assumption, by simp⟩

/-- What a name leaves: the word that stood there is read. -/
theorem ahead_name {t u : Text} (h1 : t.head?.any isLowerStart = true) (h2 : wordAt t ≠ "_") (h3 : RuleLang.reserved (wordAt t) = false) (hu : u = t.drop (wordAt t).length) :
    ahead t = (wordAt t).length + wsRounds .blank u := by
  unfold ahead lowWord
  simp [h1, h2, h3, hu]

theorem name_costs {w : String} (hL : 500 ≤ L) : Costs 400 L (name w) s 0 (250 + 100 * (wordAt s.rest).length) 20 fun x t => t.rest.length + ahead s.rest ≤ s.rest.length + wsRounds .blank t.rest ∧ x.length + t.rest.length ≤ s.rest.length ∧ (wordAt s.rest).length + t.rest.length ≤ s.rest.length := by
  intro c B hB
  have hl := least (n := s.rest.length) hL
  unfold name
  refine Within.use hL (ws_costs hL _) (by lin) fun _ t c' h1 h1' h1'' h2 h3 => .get ?_
  have hw := wordAt_le t.rest
  dsimp only
  split
  · next ch r hr =>
    split
    · next hc =>
      refine .word ?_
      split
      · next hb =>
        rw [Bool.and_eq_true, bne_iff_ne, Bool.not_eq_true'] at hb
        refine .advWord hr (Parse.lower_start hc) fun u g1 g2 g3 g4 => .pure ?_
        have := ahead_name (t := t.rest) (by rw [hr]; exact hc) hb.1 hb.2 g1
        exact ⟨by lin, by lin, by lin, by lin, by lin⟩
      · exact .expected (by lin)
    · exact .expected (by lin)
  · exact .expected (by lin)

theorem upperName_costs {w : String} (hL : 500 ≤ L) : Costs 400 L (upperName w) s 0 280 20 := by
  intro c B hB
  have hl := least (n := s.rest.length) hL
  unfold upperName
  refine Within.use hL (ws_costs hL _) (by lin) fun _ t c' h1 h1' h1'' h2 h3 => .get ?_
  have hw := wordAt_le t.rest
  dsimp only
  split
  · next ch r hr =>
    split
    · next hc =>
      refine .word (.advWord hr (Parse.isUpper_start hc) fun u g1 g2 g3 g4 => .pure ?_)
      exact ⟨by lin, by lin, trivial⟩
    · exact .expected (by lin)
  · exact .expected (by lin)

/-! ### Strings, numbers and values -/

theorem stringLen_le : ∀ (t : Text) (n : Nat), Parse.stringLen t n ≤ n + t.length + 2 := by
  intro t n
  fun_induction Parse.stringLen t n <;> simp_all <;> omega

theorem basicString_costs {r : Text} (hL : 500 ≤ L) (hr : s.rest = '"' :: r) : Costs 400 L basicString s 0 300 30 := by
  intro c B hB
  have hl := least (n := s.rest.length) hL
  have h8 := Linear.basicStringC_spec8 {} s.rest
  unfold Linear.Spec at h8
  have hres : Linear.res (Linear.basicStringC {}) s.rest = (Parser.basicString {}).run s.rest := rfl
  have hcost : Linear.cost (Linear.basicStringC {}) s.rest = Linear.basicStringCost s.rest := rfl
  rw [hres, hcost] at h8
  unfold Within basicString lift
  dsimp only
  have hsl := stringLen_le (s.rest.drop 1) 1
  have hd : (s.rest.drop 1).length ≤ s.rest.length := by simp
  cases hp : (Parser.basicString {}).run s.rest with
  | error e =>
    have e1 : ∃ x, Parse.basicString s = .error x s := by
      unfold Parse.basicString
      simp only [bind, EStateM.bind, get, getThe, MonadStateOf.get, EStateM.get, hp]
      exact ⟨_, rfl⟩
    obtain ⟨x, e1⟩ := e1
    rw [hp] at h8; rw [e1]; dsimp only at h8 ⊢; omega
  | ok p =>
    obtain ⟨x, r'⟩ := p
    have e1 : ∃ t, Parse.basicString s = .ok x t ∧ t.rest = r' ∧ loc t = loc s := by
      unfold Parse.basicString
      simp only [bind, EStateM.bind, get, getThe, MonadStateOf.get, EStateM.get, hp]
      exact ⟨_, rfl, rfl, rfl⟩
    obtain ⟨t, e1, e2, e3⟩ := e1
    rw [hp] at h8; rw [e1]; dsimp only at h8 ⊢
    obtain ⟨raw, heq, hbs⟩ := Sound.basicString_sound {} r r' x (by rw [← hr]; exact hp)
    obtain ⟨raw, y, hch, _⟩ := hbs
    have er : r = raw ++ '"' :: r' := by simpa using heq
    have hn : Parse.stringLen (s.rest.drop 1) 1 = 1 + raw.length + 1 := by
      rw [hr, List.drop_succ_cons, List.drop_zero, er]; exact (Parse.chars_goes hch 0 r' 1).2
    have hlen : s.rest.length = raw.length + r'.length + 2 := by rw [hr, er]; simp; omega
    rw [e2, e3, hn]
    exact ⟨by omega, by omega, trivial⟩

theorem str_costs (hL : 500 ≤ L) : Costs 400 L str s 0 280 40 := by
  intro c B hB
  have hl := least (n := s.rest.length) hL
  unfold str
  refine Within.use hL (ws_costs hL _) (by lin) fun _ t c' h1 h1' h1'' h2 h3 => .get ?_
  split
  · next r hr => exact Within.last (basicString_costs hL hr) (by lin) fun _ _ _ _ _ _ => ⟨by lin, by lin, trivial⟩
  · exact .expected (by lin)

theorem intSteps_le (t : Text) : Linear.lexIntCost t + intSteps t ≤ 4 * (match Parser.lexInt t with | some (i, _) => i.length | none => 0) + 2 := by
  have := Linear.lexIntCost_le t
  unfold intSteps
  split <;> simp_all <;> omega

theorem fracSteps_le {t ds r : Text} (h : Parser.lexInt t = some (ds, r)) : fracSteps t ≤ 4 * r.length + 1 ∧
    (∀ r' fs r'', r = '.' :: r' → Parser.digits isDigit r' = some (fs, r'') → fracSteps t ≤ 4 * fs.length + 1) ∧ ((∀ r', r = '.' :: r' → Parser.digits isDigit r' = none) → fracSteps t ≤ 1) := by
  by_cases hc : ∃ r', r = '.' :: r'
  · obtain ⟨r', rfl⟩ := hc
    have e : fracSteps t = Linear.digitsCost isDigit r' + match Parser.digits isDigit r' with | some (fs, _) => 3 * fs.length | none => 0 := by
      unfold fracSteps; rw [h]; rfl
    cases hd : Parser.digits isDigit r' with
    | none =>
      have := Linear.digitsCost_none _ _ hd
      rw [e, hd]
      refine ⟨by simp; omega, ?_, fun _ => by simpa using this⟩
      intro _ _ _ e h; cases e; rw [hd] at h; cases h
    | some x =>
      obtain ⟨fs, r''⟩ := x
      have h1 := Linear.digitsCost_some _ _ _ _ hd
      have h2 := (Parse.digits_le hd).2
      have e' : fracSteps t = Linear.digitsCost isDigit r' + 3 * fs.length := by rw [e, hd]
      rw [e']
      refine ⟨by simp only [List.length_cons]; omega, ?_, fun h => ?_⟩
      · intro _ _ _ e h; cases e; rw [hd] at h; cases h; omega
      · have := h _ rfl; rw [hd] at this; cases this
  · have e : fracSteps t = 0 := by
      unfold fracSteps; rw [h]
      split
      · next e => cases e; exact (hc ⟨_, rfl⟩).elim
      · rfl
    rw [e]; exact ⟨Nat.zero_le _, fun _ _ _ _ _ => Nat.zero_le _, fun _ => Nat.zero_le _⟩

theorem nat_gives : Parse.Gives Parse.nat s fun _ t => loc t = loc s ∧ t.rest.length + 1 ≤ s.rest.length ∧ Linear.lexIntCost s.rest + intSteps s.rest + 4 * t.rest.length ≤ 4 * s.rest.length + 2 := by
  unfold Parse.nat
  refine .get ?_
  have h0 := intSteps_le s.rest
  split
  · next ds r h =>
    have h1 := Parse.lexInt_le h
    rw [h] at h0
    dsimp only at h0
    split
    · trivial
    · dsimp only
      split
      · trivial
      · exact ⟨rfl, by show r.length + 1 ≤ _; omega, by show _ + 4 * r.length ≤ _; omega⟩
  · trivial

theorem decnum_gives {neg : Bool} : Parse.Gives (Parse.decnum neg) s fun _ t => loc t = loc s ∧ t.rest.length + 1 ≤ s.rest.length ∧
    Linear.lexIntCost s.rest + intSteps s.rest + fracSteps s.rest + 4 * t.rest.length ≤ 4 * s.rest.length + 3 := by
  unfold Parse.decnum
  refine .get ?_
  have h0 := intSteps_le s.rest
  split
  · next ds r h =>
    have h1 := Parse.lexInt_le h
    have h2 := fracSteps_le h
    rw [h] at h0
    dsimp only at h0 ⊢
    split
    · next r' =>
      split
      · next fs r'' hd =>
        have h3 := h2.2.1 _ _ _ rfl hd
        have h4 := Parse.digits_le hd
        simp only [List.length_cons] at h1
        repeat' split
        all_goals first
          | trivial
          | exact ⟨rfl, by show r''.length + 1 ≤ _; omega, by show _ + 4 * r''.length ≤ _; omega⟩
      · next hd =>
        have h3 := h2.2.2 (fun _ e => by cases e; exact hd)
        repeat' split
        all_goals first
          | trivial
          | exact ⟨rfl, by show ('.' :: r').length + 1 ≤ _; omega, by show _ + 4 * ('.' :: r').length ≤ _; omega⟩
    · next hn =>
      have h3 := h2.2.2 (fun r' e => (hn r' e).elim)
      repeat' split
      all_goals first
        | trivial
        | exact ⟨rfl, by show r.length + 1 ≤ _; omega, by show _ + 4 * r.length ≤ _; omega⟩
  · trivial

theorem nat_costs (hL : 500 ≤ L) : Costs 400 L nat s 0 300 10 := by
  intro c B hB
  have hl := least (n := s.rest.length) hL
  have h0 := intSteps_le s.rest
  have h1 : (match Parser.lexInt s.rest with | some (i, _) => i.length | none => 0) ≤ s.rest.length := by
    split
    · next h => have := Parse.lexInt_le h; omega
    · omega
  have h2 := nat_gives (s := s)
  unfold Parse.Gives at h2
  unfold Within nat lift
  dsimp only
  cases hx : Parse.nat s with
  | error e t => simp only [ite_true]; omega
  | ok a t =>
    rw [hx] at h2
    obtain ⟨g1, g2, g3⟩ := h2
    simp only [Bool.false_eq_true, ite_false]
    exact ⟨by omega, by omega, trivial⟩

theorem decnum_costs {neg : Bool} (hL : 500 ≤ L) : Costs 400 L (decnum neg) s 0 300 10 := by
  intro c B hB
  have hl := least (n := s.rest.length) hL
  have h0 := intSteps_le s.rest
  have h1 : (match Parser.lexInt s.rest with | some (i, _) => i.length | none => 0) + fracSteps s.rest ≤ 4 * s.rest.length + 1 := by
    split
    · next h => have := Parse.lexInt_le h; have := (fracSteps_le h).1; omega
    · next h => unfold fracSteps; rw [h]; simp
  have h2 := decnum_gives (s := s) (neg := neg)
  unfold Parse.Gives at h2
  unfold Within decnum lift
  dsimp only
  cases hx : Parse.decnum neg s with
  | error e t => simp only [ite_true]; omega
  | ok a t =>
    rw [hx] at h2
    obtain ⟨g1, g2, g3⟩ := h2
    simp only [Bool.false_eq_true, ite_false]
    exact ⟨by omega, by omega, trivial⟩

/--
A value: nothing is wasted but looking at the blanks after a tag, which are
read again after it.
-/
theorem value_costs {fuel : Nat} (hL : 500 ≤ L) (hB : c + L * s.rest.length + loc s + 80 ≤ B) :
    Within (value fuel) s c B fun _ t c' => c' + 200 * t.rest.length + loc t ≤ c + 200 * s.rest.length + loc s + 3 * Linear.blanks t.rest ∧ t.rest.length + 1 ≤ s.rest.length := by
  have hl := least (n := s.rest.length) hL
  have h1 := (Linear.boundAt {} fuel).value ({} : Limits).maxDepth s.rest
  unfold Linear.Spec at h1
  rw [(Linear.agreeAt {} fuel).value] at h1
  have hb := Linear.blanks_le s.rest
  unfold Within value lift
  dsimp only
  cases hp : (Parser.value {} fuel ({} : Limits).maxDepth).run s.rest with
  | error e =>
    have e1 : ∃ x, Parse.value fuel s = .error x s := by
      unfold Parse.value
      simp only [bind, EStateM.bind, get, getThe, MonadStateOf.get, EStateM.get, hp]
      exact ⟨_, rfl⟩
    obtain ⟨x, e1⟩ := e1
    rw [hp] at h1; rw [e1]
    simp only [Linear.ErrB] at h1
    dsimp only; omega
  | ok p =>
    obtain ⟨x, r'⟩ := p
    have e1 : ∃ t, Parse.value fuel s = .ok x t ∧ t.rest = r' ∧ loc t = loc s := by
      unfold Parse.value
      simp only [bind, EStateM.bind, get, getThe, MonadStateOf.get, EStateM.get, hp]
      exact ⟨_, rfl, rfl, rfl⟩
    obtain ⟨t, e1, e2, e3⟩ := e1
    have h2 := Parse.valueLen_ok hp
    unfold Parse.Counts at h2
    rw [hp] at h1; rw [e1]
    simp only [Linear.OkB] at h1
    dsimp only
    rw [e2, e3]
    exact ⟨by omega, by omega⟩

/-! ## Expressions -/

theorem deeper_costs {d o : Nat} (hL : 500 ≤ L) : Costs 400 L (deeper d o) s 0 0 1 fun _ t => t = s := by
  intro c B hB
  have hl := least (n := s.rest.length) hL
  unfold deeper
  split
  · exact .failAt (by lin)
  · exact .pure ⟨by lin, by lin, rfl⟩

theorem pushE_costs {n : ENode} (hL : 500 ≤ L) : Costs 400 L (pushE n) s 0 0 0 fun _ t => t.rest = s.rest := still_costs hL fun _ => ⟨rfl, rfl⟩

theorem lit_costs (hL : 500 ≤ L) : Costs 400 L lit s 0 280 40 := by
  intro c B hB
  have hl := least (n := s.rest.length) hL
  unfold lit
  refine Within.use hL (ws_costs hL _) (by lin) fun _ t c' h1 h1' h1'' h2 h3 => .get ?_
  split
  · next r hr => exact Within.use hL (basicString_costs hL hr) (by lin) fun _ _ _ _ _ _ _ _ => .pure ⟨by lin, by lin, trivial⟩
  · next hr =>
    split
    · exact .advs (Nat.le_refl _) (by rw [hr]; simp) fun u g1 g2 => .use hL (decnum_costs hL) (by have := Nat.mul_le_mul_left L g1; rw [Nat.mul_add] at this; lin) fun _ _ _ _ _ _ _ _ => .pure ⟨by lin, by lin, trivial⟩
    · exact .expected (by lin)
  · split
    · exact Within.use hL (decnum_costs hL) (by lin) fun _ _ _ _ _ _ _ _ => .pure ⟨by lin, by lin, trivial⟩
    · exact .expected (by lin)
  · exact .expected (by lin)

/-! ### Going through a part -/

theorem Within.next {ch : Char} {f : Bool → C β} (hL : 500 ≤ L) (hB : c + L * s.rest.length + loc s + 12 ≤ B)
    (h1 : ∀ t c', c' + 400 * t.rest.length + loc t ≤ c + 400 * s.rest.length + loc s + 11 → c' + L * t.rest.length + loc t ≤ c + L * s.rest.length + loc s + 11 →
      500 * t.rest.length ≤ L * t.rest.length → Same s.rest t.rest → 1 ≤ t.rest.length → Within (f true) t c' B R)
    (h0 : ∀ t c', c' + 400 * t.rest.length + loc t ≤ c + 400 * s.rest.length + loc s + 11 → c' + L * t.rest.length + loc t ≤ c + L * s.rest.length + loc s + 11 →
      500 * t.rest.length ≤ L * t.rest.length → Same s.rest t.rest → Within (f false) t c' B R) : Within (isNext ch >>= f) s c B R := by
  refine Within.use hL (isNext_costs hL) (by omega) fun b t c' g1 g2 g3 _ g4 => ?_
  cases b with
  | true => obtain ⟨r, hr⟩ := g4.2 rfl; exact h1 t c' (by omega) (by omega) g3 g4.1 (by rw [hr]; simp)
  | false => exact h0 t c' (by omega) (by omega) g3 g4.1

theorem Within.isWord {w : String} {f : Bool → C β} (hL : 500 ≤ L) (hw : 1 ≤ w.length) (hB : c + L * s.rest.length + loc s + 12 ≤ B)
    (h1 : ∀ t c', c' + 400 * t.rest.length + loc t ≤ c + 400 * s.rest.length + loc s + 11 → c' + L * t.rest.length + loc t ≤ c + L * s.rest.length + loc s + 11 →
      500 * t.rest.length ≤ L * t.rest.length → Same s.rest t.rest → 1 ≤ t.rest.length → hasWord w t.rest = true → Within (f true) t c' B R)
    (h0 : ∀ t c', c' + 400 * t.rest.length + loc t ≤ c + 400 * s.rest.length + loc s + 11 → c' + L * t.rest.length + loc t ≤ c + L * s.rest.length + loc s + 11 →
      500 * t.rest.length ≤ L * t.rest.length → Same s.rest t.rest → Within (f false) t c' B R) : Within (Count.isWord w >>= f) s c B R := by
  refine Within.use hL (isWord_costs hL) (by omega) fun b t c' g1 g2 g3 _ g4 => ?_
  cases b with
  | true => exact h1 t c' (by omega) (by omega) g3 g4.1 (Nat.le_trans hw (g4.2 rfl).2) (g4.2 rfl).1
  | false => exact h0 t c' (by omega) (by omega) g3 g4.1

theorem Within.dots {f : Bool → C β} (hL : 500 ≤ L) (hB : c + L * s.rest.length + loc s + 12 ≤ B)
    (h1 : ∀ t c', c' + 400 * t.rest.length + loc t ≤ c + 400 * s.rest.length + loc s + 11 → c' + L * t.rest.length + loc t ≤ c + L * s.rest.length + loc s + 11 →
      500 * t.rest.length ≤ L * t.rest.length → Same s.rest t.rest → 1 ≤ t.rest.length → Within (f true) t c' B R)
    (h0 : ∀ t c', c' + 400 * t.rest.length + loc t ≤ c + 400 * s.rest.length + loc s + 11 → c' + L * t.rest.length + loc t ≤ c + L * s.rest.length + loc s + 11 →
      500 * t.rest.length ≤ L * t.rest.length → Same s.rest t.rest → Within (f false) t c' B R) : Within (isDots >>= f) s c B R := by
  refine Within.use hL (isDots_costs hL) (by omega) fun b t c' g1 g2 g3 _ g4 => ?_
  cases b with
  | true => exact h1 t c' (by omega) (by omega) g3 g4.1 (by have := g4.2 rfl; omega)
  | false => exact h0 t c' (by omega) (by omega) g3 g4.1

theorem Within.deeper {d o : Nat} {f : Unit → C β} (hB : c + 2 ≤ B) (h : Within (f ()) s (c + 1) B R) : Within (Count.deeper d o >>= f) s c B R := by
  refine .bind ?_
  unfold Count.deeper
  split
  · exact .failAt hB
  · exact .pure h

/-- `advs`, with what it leaves at `L`. -/
theorem Within.goOn {k : Nat} {f : Unit → C β} (hL : 500 ≤ L) (hk : 1 ≤ k) (hr : 1 ≤ s.rest.length)
    (hf : ∀ t : St, t.rest.length + 1 ≤ s.rest.length → loc t = loc s → L * t.rest.length + 500 ≤ L * s.rest.length → 500 * t.rest.length ≤ L * t.rest.length →
      Within (f ()) t (c + 2) B R) : Within (Count.adv k >>= f) s c B R :=
  .advs hk hr fun t h1 h2 => hf t h1 h2 (by have := Nat.mul_le_mul_left L h1; rw [Nat.mul_add] at this; omega) (Nat.mul_le_mul_right _ hL)

/-- Something is left where a character was seen, or `next` said so. -/
macro "left" : tactic => `(tactic| first | omega | (have hl := congrArg List.length ‹St.rest _ = _ :: _›; simp only [List.length_cons] at hl; omega) | (simp; done))

/-- Goes through a part; `h, …` are the costs of the parts that it is made of, at `L`. -/
syntax "goes" ident "[" term,* "]" : tactic
macro_rules
  | `(tactic| goes $hL [$ts,*]) => `(tactic| repeat' with_reducible first
      | exact Within.fail (by lin) | exact Within.failAt (by lin) | exact Within.expected (by lin)
      | exact Within.fail_bind (by lin) | exact Within.failAt_bind (by lin) | exact Within.expected_bind (by lin)
      | refine Within.get ?_ | refine Within.tick ?_ | refine Within.deeper (by lin) ?_
      | refine Within.next $hL (by lin) (fun _ _ _ _ _ _ _ => ?_) fun _ _ _ _ _ _ => ?_
      | refine Within.isWord $hL (by decide) (by lin) (fun _ _ _ _ _ _ _ _ => ?_) fun _ _ _ _ _ _ => ?_
      | refine Within.dots $hL (by lin) (fun _ _ _ _ _ _ _ => ?_) fun _ _ _ _ _ _ => ?_
      | refine Within.goOn $hL (by decide) (by left) fun _ _ _ _ _ => ?_
      | refine Within.use $hL (by first $[| exact $ts]*) (by lin) fun _ _ _ _ _ _ _ _ => ?_
      | refine Within.last (by first $[| exact $ts]*) (by lin) fun _ _ _ _ _ _ => ?_
      | refine Within.pure ?_
      | dsimp only [↓reduceIte, Bool.false_eq_true, Bool.not_true, Bool.not_false]
      | simp only [↓reduceIte, Bool.false_eq_true, Bool.not_true, Bool.not_false]
      | split)

theorem lits_costs (hL : 500 ≤ L) : ∀ (n : Nat) (acc : Array ELit) (s : St), Costs 400 L (lits n acc) s 0 200 60
  | 0, _, s => fun c B hB => by unfold lits; exact .fail (by lin)
  | n + 1, acc, s => fun c B hB => by
    have hl := least (n := s.rest.length) hL
    unfold lits
    goes hL [lit_costs hL, punct_costs hL, lits_costs hL n _ _]
    all_goals exact ⟨by lin, by lin, trivial⟩

/-! ### What stands ahead -/

theorem ahead_nil : ahead [] = 0 := by simp [ahead, lowWord]

theorem ahead_zero {ch : Char} {r : Text} (h : isLowerStart ch = false) (h' : isUpper ch = false) : ahead (ch :: r) = 0 ∧ (wordAt (ch :: r)).length = 0 := by
  simp [ahead, lowWord, wordAt, isStart, h, h']

theorem ahead_reserved {t : Text} (h : RuleLang.reserved (wordAt t) = true) : ahead t ≤ (wordAt t).length := by
  have := lowWord_le t
  unfold ahead; simp only [h, Bool.not_true, Bool.and_false, Bool.false_eq_true, ↓reduceIte]; omega

theorem startsWith_split : ∀ (w t : Text), Parse.startsWith w t = true → t = w ++ t.drop w.length
  | [], t, _ => by simp
  | _ :: _, [], h => by simp [Parse.startsWith] at h
  | a :: w, b :: t, h => by
    simp only [Parse.startsWith, Bool.and_eq_true, beq_iff_eq] at h
    obtain ⟨rfl, h⟩ := h
    have := startsWith_split w t h
    simp only [List.length_cons, List.drop_succ_cons, List.cons_append]; rw [← this]

theorem hasWord_word {w : String} {t : Text} (h : hasWord w t = true) (h1 : ∃ c r, w.toList = c :: r ∧ isStart c = true) (h2 : ∀ c ∈ w.toList, isIdentChar c = true) : wordAt t = w := by
  unfold hasWord at h
  simp only [Bool.and_eq_true, Bool.not_eq_true'] at h
  have e := startsWith_split _ _ h.1
  have h3 : ∀ c, (t.drop w.toList.length).head? = some c → isIdentChar c = false := by
    intro c hc; have := h.2; rw [hc] at this; exact this
  have h4 := (Parse.takeWhile_all h2 h3).1
  rw [← e] at h4
  obtain ⟨c, r, hw, hc⟩ := h1
  rw [hw] at e
  have ht : wordAt t = String.ofList (t.takeWhile isIdentChar) := by
    generalize t.drop _ = u at e
    subst e
    simp [wordAt, hc]
  rw [ht, h4]; simp

theorem ahead_if {t : Text} (h : hasWord "if" t = true) : ahead t ≤ 3 ∧ (wordAt t).length ≤ 3 := by
  have h1 := hasWord_word h ⟨'i', ['f'], rfl, by decide⟩ (by decide)
  have := ahead_reserved (t := t) (by rw [h1]; decide)
  rw [h1] at this ⊢; exact ⟨Nat.le_trans this (by decide), by decide⟩
theorem ahead_not {t : Text} (h : hasWord "not" t = true) : ahead t ≤ 3 ∧ (wordAt t).length ≤ 3 := by
  have h1 := hasWord_word h ⟨'n', ['o', 't'], rfl, by decide⟩ (by decide)
  have := ahead_reserved (t := t) (by rw [h1]; decide)
  rw [h1] at this ⊢; exact ⟨Nat.le_trans this (by decide), by decide⟩

theorem digit_up {ch : Char} (h : isDigit ch = true) : isUpper ch = false := by
  cases hl : isUpper ch with
  | false => rfl
  | true =>
    exfalso
    simp only [isUpper, isDigit, Bool.and_eq_true, decide_eq_true_eq] at hl h
    exact absurd (Char.le_trans hl.1 h.2) (by decide)

theorem digit_low {ch : Char} (h : isDigit ch = true) : isLowerStart ch = false := by
  cases hl : isLowerStart ch with
  | false => rfl
  | true =>
    exfalso
    simp only [isLowerStart, isDigit, Bool.or_eq_true, Bool.and_eq_true, decide_eq_true_eq, beq_iff_eq] at hl h
    rcases hl with hl | rfl
    · exact absurd (Char.le_trans hl.1 h.2) (by decide)
    · exact absurd h.2 (by decide)

/-! ### The parts that call each other -/

/-- An expression that may start with a name reads all that `isTest` read. -/
abbrev Past (s : St) : Nat → St → Prop := fun _ t => t.rest.length + ahead s.rest ≤ s.rest.length + 4 ∧ t.rest.length + (wordAt s.rest).length ≤ s.rest.length + 4

structure ExprsCost (n : Nat) : Prop where
  expr : ∀ d s, Costs 400 600 (expr n d) s 0 90 110 (Past s)
  disjRest : ∀ d a s, Costs 400 600 (disjRest n d a) s 12 0 20
  conjRest : ∀ d a s, Costs 400 600 (conjRest n d a) s 12 0 20
  neg : ∀ d s, Costs 400 600 (neg n d) s 0 140 90 (Past s)
  cmp : ∀ d s, Costs 400 600 (cmp n d) s 0 160 70 (Past s)
  sum : ∀ d s, Costs 400 600 (sum n d) s 0 180 60 (Past s)
  sumRest : ∀ d a s, Costs 400 600 (sumRest n d a) s 5 0 20
  termRest : ∀ d a s, Costs 400 600 (termRest n d a) s 5 0 20
  unary : ∀ d s, Costs 400 600 (unary n d) s 0 200 50 (Past s)
  args : ∀ d s, Costs 400 600 (args n d) s 0 50 130
  argsRest : ∀ d acc s, Costs 400 600 (argsRest n d acc) s 0 50 50

theorem h6 : 500 ≤ 600 := by decide

theorem exprsCost_zero : ExprsCost 0 := by
  constructor <;> intros <;> intro c B hB <;> first
    | (unfold expr; exact .fail (by lin)) | (unfold disjRest; exact .fail (by lin)) | (unfold conjRest; exact .fail (by lin))
    | (unfold neg; exact .fail (by lin)) | (unfold cmp; exact .fail (by lin)) | (unfold sum; exact .fail (by lin))
    | (unfold sumRest; exact .fail (by lin)) | (unfold termRest; exact .fail (by lin)) | (unfold unary; exact .fail (by lin))
    | (unfold args; exact .fail (by lin)) | (unfold argsRest; exact .fail (by lin))

theorem expr_step {n : Nat} (ih : ExprsCost n) : ∀ d s, Costs 400 600 (expr (n + 1) d) s 0 90 110 (Past s) := by
  intro d s c B hB
  have hl := least (n := s.rest.length) h6
  unfold expr
  refine Within.isWord h6 (by decide) (by lin) (fun t c' g1 g2 g3 g4 g5 g6 => ?_) fun t c' g1 g2 g3 g4 => ?_
  · have ha := ahead_if g6
    goes h6 [ih.expr _ _, keyword_costs h6 (by decide), pushE_costs h6]
    all_goals exact ⟨by lin, by lin, by lin⟩
  · goes h6 [ih.neg _ _, ih.conjRest _ _ _, ih.disjRest _ _ _]
    all_goals exact ⟨by lin, by lin, by lin⟩

theorem disjRest_step {n : Nat} (ih : ExprsCost n) : ∀ d a s, Costs 400 600 (disjRest (n + 1) d a) s 12 0 20 := by
  intro d a s c B hB
  have hl := least (n := s.rest.length) h6
  unfold disjRest
  goes h6 [ih.neg _ _, ih.conjRest _ _ _, ih.disjRest _ _ _, pushE_costs h6]
  all_goals exact ⟨by lin, by lin, trivial⟩

theorem conjRest_step {n : Nat} (ih : ExprsCost n) : ∀ d a s, Costs 400 600 (conjRest (n + 1) d a) s 12 0 20 := by
  intro d a s c B hB
  have hl := least (n := s.rest.length) h6
  unfold conjRest
  goes h6 [ih.neg _ _, ih.conjRest _ _ _, pushE_costs h6]
  all_goals exact ⟨by lin, by lin, trivial⟩

theorem neg_step {n : Nat} (ih : ExprsCost n) : ∀ d s, Costs 400 600 (neg (n + 1) d) s 0 140 90 (Past s) := by
  intro d s c B hB
  have hl := least (n := s.rest.length) h6
  unfold neg
  refine Within.isWord h6 (by decide) (by lin) (fun t c' g1 g2 g3 g4 g5 g6 => ?_) fun t c' g1 g2 g3 g4 => ?_
  · have ha := ahead_not g6
    goes h6 [ih.neg _ _, pushE_costs h6]
    all_goals exact ⟨by lin, by lin, by lin⟩
  · goes h6 [ih.cmp _ _]
    all_goals exact ⟨by lin, by lin, by lin⟩

theorem cmp_step {n : Nat} (ih : ExprsCost n) : ∀ d s, Costs 400 600 (cmp (n + 1) d) s 0 160 70 (Past s) := by
  intro d s c B hB
  have hl := least (n := s.rest.length) h6
  unfold cmp
  refine Within.use h6 (ih.sum d s) (by lin) fun a t c' g1 _ _ g2 g3 => .use h6 (ws_costs h6 t) (by lin) fun _ u c'' g4 _ _ g5 g6 => ?_
  have hp : u.rest.length + ahead s.rest ≤ s.rest.length + 4 ∧ u.rest.length + (wordAt s.rest).length ≤ s.rest.length + 4 := by unfold Past at g3; omega
  have hc : c'' + 400 * u.rest.length + loc u + 170 ≤ c + 400 * s.rest.length + loc s := by omega
  have hb : c'' + 600 * u.rest.length + loc u + 200 ≤ B := by omega
  have hs : u.rest.length ≤ s.rest.length := by omega
  clear hB g1 g2 g3 g4 g5 g6 hl
  have op : ∀ (k : Nat) (o : RuleLang.CmpOp), 1 ≤ k → 1 ≤ u.rest.length → Within (do adv k; pushE (.cmp o a (← sum n d))) u (c'' + 1) B
      fun x t c' => c' + 400 * t.rest.length + loc t + 160 ≤ c + 400 * s.rest.length + loc s + 0 ∧ t.rest.length ≤ s.rest.length ∧ Past s x t := by
    intro k o hk hr
    refine Within.goOn h6 hk hr fun _ _ _ _ _ => ?_
    goes h6 [ih.sum _ _, pushE_costs h6]
    exact ⟨by lin, by lin, by lin⟩
  refine .get ?_
  dsimp only
  split
  · exact op _ _ (by decide) (by left)
  · exact op _ _ (by decide) (by left)
  · exact op _ _ (by decide) (by left)
  · exact op _ _ (by decide) (by left)
  · exact op _ _ (by decide) (by left)
  · exact op _ _ (by decide) (by left)
  · split
    · next hw =>
      have h1 : 1 ≤ u.rest.length := Nat.le_trans (by decide) (Parse.hasWord_length hw)
      goes h6 [ih.sum _ _, pushE_costs h6, lits_costs h6 _ _ _]
      all_goals exact ⟨by lin, by lin, by lin⟩
    · exact .pure ⟨by lin, by lin, by lin⟩

theorem sum_step {n : Nat} (ih : ExprsCost n) : ∀ d s, Costs 400 600 (sum (n + 1) d) s 0 180 60 (Past s) := by
  intro d s c B hB
  have hl := least (n := s.rest.length) h6
  unfold sum
  goes h6 [ih.unary _ _, ih.termRest _ _ _, ih.sumRest _ _ _]
  all_goals exact ⟨by lin, by lin, by lin⟩

theorem sumRest_step {n : Nat} (ih : ExprsCost n) : ∀ d a s, Costs 400 600 (sumRest (n + 1) d a) s 5 0 20 := by
  intro d a s c B hB
  have hl := least (n := s.rest.length) h6
  unfold sumRest
  goes h6 [ws_costs h6 _, ih.unary _ _, ih.termRest _ _ _, ih.sumRest _ _ _, pushE_costs h6]
  all_goals exact ⟨by lin, by lin, trivial⟩

theorem termRest_step {n : Nat} (ih : ExprsCost n) : ∀ d a s, Costs 400 600 (termRest (n + 1) d a) s 5 0 20 := by
  intro d a s c B hB
  have hl := least (n := s.rest.length) h6
  unfold termRest
  refine Within.use h6 (ws_costs h6 s) (by lin) fun _ t c' g1 g1' _ g2 g3 => .get ?_
  have hw : ∀ w : String, 1 ≤ w.length → hasWord w t.rest = true → 1 ≤ t.rest.length := fun w h1 h2 => Nat.le_trans h1 (Parse.hasWord_length h2)
  split
  · goes h6 [ih.unary _ _, ih.termRest _ _ _, pushE_costs h6]
    exact ⟨by lin, by lin, trivial⟩
  · split
    · next h =>
      have := hw _ (by decide) h
      goes h6 [ih.unary _ _, ih.termRest _ _ _, pushE_costs h6]
      exact ⟨by lin, by lin, trivial⟩
    · split
      · next h =>
        have := hw _ (by decide) h
        goes h6 [ih.unary _ _, ih.termRest _ _ _, pushE_costs h6]
        exact ⟨by lin, by lin, trivial⟩
      · exact .pure ⟨by lin, by lin, trivial⟩

theorem unary_step {n : Nat} (ih : ExprsCost n) : ∀ d s, Costs 400 600 (unary (n + 1) d) s 0 200 50 (Past s) := by
  intro d s c B hB
  have hl := least (n := s.rest.length) h6
  unfold unary
  refine Within.use h6 (ws_costs h6 s) (by lin) fun _ t c' g1 g1' _ g2 g3 => .get ?_
  have hc : c' + 400 * t.rest.length + loc t ≤ c + 400 * s.rest.length + loc s + 2 := by omega
  have hb : c' + 600 * t.rest.length + loc t + 48 ≤ B := by omega
  have ha : ahead s.rest ≤ ahead t.rest ∧ (wordAt s.rest).length ≤ (wordAt t.rest).length := by omega
  clear hB g1 g1' g3 hl
  split
  · next r hr =>
    have h0 : ahead t.rest = 0 ∧ (wordAt t.rest).length = 0 := by rw [hr]; exact ahead_zero (by decide) (by decide)
    goes h6 [ws_costs h6 _, decnum_costs h6, ih.unary _ _, pushE_costs h6]
    all_goals exact ⟨by lin, by lin, by lin⟩
  · next r hr =>
    have h0 : ahead t.rest = 0 ∧ (wordAt t.rest).length = 0 := by rw [hr]; exact ahead_zero (by decide) (by decide)
    goes h6 [ih.expr _ _, punct_costs h6, pushE_costs h6]
    all_goals exact ⟨by lin, by lin, by lin⟩
  · next r hr =>
    have h0 : ahead t.rest = 0 ∧ (wordAt t.rest).length = 0 := by rw [hr]; exact ahead_zero (by decide) (by decide)
    goes h6 [basicString_costs h6 hr, pushE_costs h6]
    all_goals exact ⟨by lin, by lin, by lin⟩
  · next ch r n1 n2 n3 hr =>
    split
    · next hd =>
      have h0 : ahead t.rest = 0 ∧ (wordAt t.rest).length = 0 := by
        rw [hr]; exact ahead_zero (digit_low hd) (digit_up hd)
      goes h6 [decnum_costs h6, pushE_costs h6]
      all_goals exact ⟨by lin, by lin, by lin⟩
    · have hw := wordAt_le t.rest
      have h1 : 1 ≤ t.rest.length := by rw [hr]; simp
      refine .word ?_
      dsimp only
      split
      · next hk =>
        have ha' : ahead t.rest ≤ 3 := by
          have hk' : wordAt t.rest = "len" ∨ wordAt t.rest = "has" := by simpa using hk
          have := ahead_reserved (t := t.rest) (by rcases hk' with h | h <;> (rw [h]; decide))
          rcases hk' with h | h <;> (rw [h] at this; exact Nat.le_trans this (by decide))
        have hk1 : 1 ≤ (wordAt t.rest).length ∧ (wordAt t.rest).length ≤ 3 := by
          have hk' : wordAt t.rest = "len" ∨ wordAt t.rest = "has" := by simpa using hk
          rcases hk' with h | h <;> (rw [h]; decide)
        refine Within.goOn h6 hk1.1 h1 fun _ _ _ _ _ => ?_
        goes h6 [ih.args _ _, pushE_costs h6]
        all_goals exact ⟨by lin, by lin, by lin⟩
      · refine Within.use (L := 590) (by decide) (name_costs (by decide)) (by lin) fun x u c'' g1 g2 _ g3 g4 => ?_
        have hc' : c'' + 400 * u.rest.length + loc u + 240 ≤ c + 400 * s.rest.length + loc s := by omega
        have hb' : c'' + 600 * u.rest.length + loc u + 240 ≤ B := by omega
        clear hc hb g1 g2
        goes h6 [ih.args _ _, pushE_costs h6, lit_costs h6]
        all_goals exact ⟨by lin, by lin, by lin⟩
  · exact .expected (by lin)

theorem args_step {n : Nat} (ih : ExprsCost n) : ∀ d s, Costs 400 600 (args (n + 1) d) s 0 50 130 := by
  intro d s c B hB
  have hl := least (n := s.rest.length) h6
  unfold args
  goes h6 [ih.expr _ _, ih.argsRest _ _ _]
  all_goals exact ⟨by lin, by lin, trivial⟩

theorem argsRest_step {n : Nat} (ih : ExprsCost n) : ∀ d acc s, Costs 400 600 (argsRest (n + 1) d acc) s 0 50 50 := by
  intro d acc s c B hB
  have hl := least (n := s.rest.length) h6
  unfold argsRest
  goes h6 [ih.expr _ _, ih.argsRest _ _ _, punct_costs h6]
  all_goals exact ⟨by lin, by lin, trivial⟩

theorem exprsCost_succ {n : Nat} (ih : ExprsCost n) : ExprsCost (n + 1) :=
  ⟨expr_step ih, disjRest_step ih, conjRest_step ih, neg_step ih, cmp_step ih, sum_step ih, sumRest_step ih, termRest_step ih, unary_step ih, args_step ih, argsRest_step ih⟩

theorem exprsCost : ∀ n, ExprsCost n
  | 0 => exprsCost_zero
  | n + 1 => exprsCost_succ (exprsCost n)

end Count
end Haus.Compiled
