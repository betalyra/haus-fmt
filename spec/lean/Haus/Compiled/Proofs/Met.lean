import Haus.Compiled.Proofs.Budget

/-!
# What the meter counts is in the input (core §9 item 8)

`decode_meets`: decoding counts no more values and characters than the value
decoded has (`measure`). So the bound of core §9 item 8 is one by the input,
and not by what the decoder says it has met.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang Haus.Schema

/-- The meter after a computation, whatever it gives. -/
def metAfter {α : Type} : EStateM.Result DErr Met α → Met
  | .ok _ m => m
  | .error _ m => m

/-- `x` meets at most `v` values and `c` characters, and its steps stay within what is met. -/
def Meets {α : Type} (x : DM α) (v c : Nat) : Prop := ∀ m, (metAfter (x m)).values ≤ m.values + v ∧ (metAfter (x m)).chars ≤ m.chars + c ∧
  (m.steps ≤ m.bound → (metAfter (x m)).steps ≤ (metAfter (x m)).bound)

section
variable {α β : Type}

theorem Meets.mono {x : DM α} {v c v' c' : Nat} (h : Meets x v c) (hv : v ≤ v') (hc : c ≤ c') : Meets x v' c' := fun m => by
  have := h m; exact ⟨by omega, by omega, this.2.2⟩

theorem Meets.pure (a : α) : Meets (Pure.pure a : DM α) 0 0 := fun _ => ⟨Nat.le_refl _, Nat.le_refl _, id⟩
theorem Meets.throw (e : DErr) : Meets (throw e : DM α) 0 0 := fun _ => ⟨Nat.le_refl _, Nat.le_refl _, id⟩
theorem Meets.reject (code : Code) (reason : String) : Meets (Compiled.reject code reason : DM α) 0 0 := fun _ => ⟨Nat.le_refl _, Nat.le_refl _, id⟩

theorem Meets.spend (n : Nat) : Meets (Compiled.spend n) 0 0 := by
  intro m
  simp only [Compiled.spend, bind, EStateM.bind, get, getThe, MonadStateOf.get, EStateM.get, set]
  split
  · exact ⟨Nat.le_refl _, Nat.le_refl _, id⟩
  · next h => exact ⟨Nat.le_refl _, Nat.le_refl _, fun _ => Nat.le_of_not_lt h⟩

theorem Meets.meet (v c : Nat) : Meets (Compiled.meet v c) v c := by
  intro m
  have := Meets.spend (v + c) { m with values := m.values + v, chars := m.chars + c }
  simp only [Compiled.meet, bind, EStateM.bind, modify, modifyGet, MonadStateOf.modifyGet, EStateM.modifyGet]
  exact ⟨this.1, this.2.1, fun h => this.2.2 (by unfold Met.bound at *; dsimp only; omega)⟩

theorem Meets.bind {x : DM α} {f : α → DM β} {v c v' c' : Nat} (h : Meets x v c) (h' : ∀ a, Meets (f a) v' c') : Meets (x >>= f) (v + v') (c + c') := by
  intro m
  have h1 := h m
  simp only [Bind.bind, EStateM.bind]
  cases hx : x m with
  | error e m1 => rw [hx] at h1; simp only [metAfter] at h1 ⊢; exact ⟨by omega, by omega, h1.2.2⟩
  | ok a m1 =>
    rw [hx] at h1
    have h2 := h' a m1
    simp only [metAfter] at h1
    dsimp only
    exact ⟨by omega, by omega, fun h => h2.2.2 (h1.2.2 h)⟩

/-- One after the other, within what there is. -/
theorem Meets.andThen {x : DM α} {f : α → DM β} {v c v1 c1 v2 c2 : Nat} (h : Meets x v1 c1) (h' : ∀ a, Meets (f a) v2 c2)
    (hv : v1 + v2 ≤ v) (hc : c1 + c2 ≤ c) : Meets (x >>= f) v c := (h.bind h').mono hv hc

theorem Meets.then0 {x : DM α} {f : α → DM β} {v c : Nat} (h : Meets x 0 0) (h' : ∀ a, Meets (f a) v c) : Meets (x >>= f) v c :=
  h.andThen h' (by omega) (by omega)

theorem Meets.under {x : DM α} {v c : Nat} (s : Haus.Schema.Seg) (h : Meets x v c) : Meets (Compiled.under s x) v c := by
  intro m
  have := h m
  unfold Compiled.under
  cases hx : x m with
  | error e m' => rw [hx] at this; exact this
  | ok a m' => rw [hx] at this; exact this

/-- What meets nothing meets no more than there is. -/
theorem Meets.none {x : DM α} {v c : Nat} (h : Meets x 0 0) : Meets x v c := h.mono (Nat.zero_le _) (Nat.zero_le _)

end

/-! ## A rule meets nothing new -/

theorem condRun_meets (c : RCond) (sets : Array PSet) (vs : Array V) : Meets (c.run sets vs) 0 0 := by
  unfold RCond.run
  dsimp only
  exact (Meets.spend _).then0 (fun _ => .pure _)

theorem runConds_meets (sets : Array PSet) (dflt : String) : ∀ (cs : List RCond) (vs : Array V), Meets (runConds sets dflt cs vs) 0 0 := by
  intro cs
  induction cs with
  | nil => intro vs; exact .pure _
  | cons c cs ih =>
    intro vs
    unfold runConds
    refine (condRun_meets _ _ _).then0 (fun a => ?_)
    dsimp only
    split
    · exact ih _
    · exact .pure _

theorem runChecks_meets (sets : Array PSet) (msg : Option String) (w : Array Char) (at_ : Array (Option Nat)) : ∀ (chs : List RCheck) (vs : Array V),
    Meets (runChecks sets msg w at_ chs vs) 0 0 := by
  intro chs
  induction chs with
  | nil => intro vs; exact .pure _
  | cons ch chs ih =>
    intro vs
    cases ch with
    | range t lo hi =>
      unfold runChecks
      refine (Meets.spend _).then0 (fun _ => ?_)
      split
      · exact .pure _
      · exact ih _
    | conds t caps conds =>
      unfold runChecks
      refine (Meets.spend _).then0 (fun _ => ?_)
      split
      · exact ih _
      · refine (Meets.spend _).then0 (fun _ => ?_)
        refine (runConds_meets _ _ _ _).then0 (fun a => ?_)
        dsimp only
        split
        · exact .pure _
        · exact ih _

theorem isRun_meets (c : RIs) (sets : Array PSet) (vs : Array V) : Meets (c.run sets vs) 0 0 := by
  unfold RIs.run
  split
  · refine (Meets.spend _).then0 (fun _ => ?_)
    split
    · exact .pure _
    · dsimp only
      refine (Meets.spend _).then0 (fun _ => ?_)
      split
      · exact .pure _
      · refine (runChecks_meets _ _ _ _ _ _).then0 (fun a => ?_)
        split
        · exact .pure _
        · exact (Meets.spend _).then0 (fun _ => .pure _)
  · exact .pure _

theorem runItems_meets (sets : Array PSet) : ∀ (its : List RItem) (vs : Array V), Meets (runItems sets its vs) 0 0 := by
  intro its
  induction its with
  | nil => intro vs; exact .pure _
  | cons it its ih =>
    intro vs
    cases it with
    | expr e =>
      unfold runItems
      refine (condRun_meets _ _ _).then0 (fun a => ?_)
      dsimp only
      split
      · exact ih _
      · exact .pure _
    | is i =>
      unfold runItems
      refine (isRun_meets _ _ _).then0 (fun a => ?_)
      dsimp only
      split
      · exact .pure _
      · exact ih _

theorem check_meets (r : TRule) (tag : String) (args : List Typed) : Meets (r.check tag args) 0 0 := by
  have h1 : Meets (r.checkTag tag) 0 0 := by
    unfold TRule.checkTag
    split
    · exact .pure _
    · exact runItems_meets _ _ _
  have h2 : Meets (match r.cases.get? tag with
      | none => (return none : DM (Option String))
      | some c => c.check r.sets args) 0 0 := by
    split
    · exact .pure _
    · unfold RClause.check
      split
      · split
        · exact .pure _
        · exact runItems_meets _ _ _
      · exact (Meets.spend _).then0 fun _ => runItems_meets _ _ _
  unfold TRule.check
  cases r.tag with
  | none => exact h2
  | some c =>
    dsimp only
    split
    · exact .pure _
    · refine h1.then0 (fun a => ?_)
      cases a with
      | some m => exact .pure _
      | none => exact h2

/-! ## Decoding -/

section
variable {T : Types} {R : Ruled}

/-- Decoding `v` meets no more than there is in `v`. -/
def DecodeMeets (T : Types) (R : Ruled) (v : Value) : Prop := ∀ p, Meets (decode T R p v) (measure v).1 (measure v).2

theorem measure_pos (v : Value) : 1 ≤ (measure v).1 := by cases v <;> simp only [measure] <;> omega

theorem items_meets : ∀ (xs : List Value) (p : Pos) (i : Nat), (∀ x ∈ xs, DecodeMeets T R x) →
    Meets (items T R p i xs) (measureList xs).1 (measureList xs).2 := by
  intro xs
  induction xs with
  | nil => intro p i _; rw [items]; exact .pure _
  | cons x xs ih =>
    intro p i h
    rw [items]
    refine ((h x List.mem_cons_self p).under _).andThen (fun y => (ih p (i + 1) fun y hy => h y (List.mem_cons_of_mem _ hy)).andThen (fun ys => .pure _) (Nat.le_refl _) (Nat.le_refl _)) ?_ ?_ <;>
      simp only [measureList] <;> omega

theorem entries_meets : ∀ (fs : List (String × Value)) (p : Pos), (∀ f ∈ fs, DecodeMeets T R f.2) →
    Meets (entries T R p fs) (measureFields fs).1 (measureFields fs).2 := by
  intro fs
  induction fs with
  | nil => intro p _; rw [entries]; exact .pure _
  | cons f fs ih =>
    obtain ⟨k, x⟩ := f
    intro p h
    rw [entries]
    refine (Meets.meet 0 k.length).andThen (fun _ => ((h _ List.mem_cons_self p).under _).andThen (fun y => (ih p fun y hy => h y (List.mem_cons_of_mem _ hy)).andThen (fun ys => .pure _)
      (Nat.le_refl _) (Nat.le_refl _)) (Nat.le_refl _) (Nat.le_refl _)) ?_ ?_ <;>
      simp only [measureFields] <;> omega

theorem recordFields_meets {inst : Nat} {closed : Bool} {fields : Array CField} {index : Std.HashMap Nat Nat} : ∀ (fs : List (String × Value)),
    (∀ f ∈ fs, DecodeMeets T R f.2) → Meets (recordFields T R inst closed fields index fs) (measureFields fs).1 (measureFields fs).2 := by
  intro fs
  induction fs with
  | nil => intro _; rw [recordFields]; exact .pure _
  | cons f fs ih =>
    obtain ⟨k, x⟩ := f
    intro h
    have ih := ih fun y hy => h y (List.mem_cons_of_mem _ hy)
    rw [recordFields]
    refine (Meets.meet 0 k.length).andThen (v2 := (measure x).1 + (measureFields fs).1) (c2 := (measure x).2 + (measureFields fs).2) (fun _ => ?_) ?_ ?_
    · split
      · exact ((h _ List.mem_cons_self _).under _).andThen (fun y => ih.andThen (fun ys => .pure _) (Nat.le_refl _) (Nat.le_refl _)) (Nat.le_refl _) (Nat.le_refl _)
      · cases closed with
        | true => exact (Meets.throw _).none
        | false => exact ih.mono (by omega) (by omega)
    · simp only [measureFields]; omega
    · simp only [measureFields]; omega

theorem arguments_meets {tag : String} {types : Array Nat} {inst : Nat} : ∀ (xs : List Value) (i : Nat), (∀ x ∈ xs, DecodeMeets T R x) →
    Meets (arguments T R tag types inst i xs) (measureList xs).1 (measureList xs).2 := by
  intro xs
  induction xs with
  | nil => intro i _; rw [arguments]; exact .pure _
  | cons x xs ih =>
    intro i h
    rw [arguments]
    refine ((h x List.mem_cons_self _).under _).andThen (fun y => (ih (i + 1) fun y hy => h y (List.mem_cons_of_mem _ hy)).andThen (fun ys => .pure _) (Nat.le_refl _) (Nat.le_refl _)) ?_ ?_ <;>
      simp only [measureList] <;> omega

theorem allThere_meets (fields : Array CField) (index : Std.HashMap Nat Nat) (required : Nat) (fs : List (String × Value)) : Meets (allThere T fields index required fs) 0 0 := by
  unfold allThere
  split
  · exact .pure _
  · exact .reject _ _

theorem ruleAt_meets (p : Pos) (x : Typed) : Meets (ruleAt T R p x) 0 0 := by
  unfold ruleAt
  split
  · split
    · have done : ∀ {y : DM (Option String)} {d : Nat}, Meets y 0 0 →
          Meets (y >>= fun m => if let some m := m then throw { code := .ruleRejected, reason := m, rule := some d } else pure ()) 0 0 := by
        intro y d h
        refine h.then0 (fun m => ?_)
        cases m with
        | some m => exact .throw _
        | none => exact .pure _
      split
      · exact done (check_meets _ _ _)
      · exact done (check_meets _ _ _)
      · exact .pure _
    · exact .pure _
  · exact .pure _

theorem shape_meets {v : Value} (IH : ∀ x : Value, sizeOf x < sizeOf v → DecodeMeets T R x) (p : Pos) :
    Meets (shape T R p v) ((measure v).1 - 1) (measure v).2 := by
  have rej : ∀ {v c : Nat} (s : String), Meets (Compiled.reject .typeMismatch s : DM Typed) v c := fun _ => (Meets.reject _ _).none
  have no : ∀ {v c : Nat} {code : Code} {s : String}, Meets (Compiled.reject code s : DM Typed) v c := (Meets.reject _ _).none
  have ok : ∀ {v c : Nat} {x : Typed}, Meets (Pure.pure x : DM Typed) v c := (Meets.pure _).none
  rw [shape.eq_def]
  dsimp only
  generalize T.nodes[p.node]! = nd
  cases nd with
  | param _ | named _ _ => cases v <;> exact rej _
  | prim q =>
    cases q with
    | any => exact (Meets.meet _ _).andThen (fun _ => .pure _) (Nat.le_refl _) (Nat.le_refl _)
    | string =>
      cases v with
      | str x => exact (Meets.meet 0 _).andThen (fun _ => .pure _) (by simp only [measure]; omega) (by simp only [measure]; omega)
      | _ => exact rej _
    | bytes =>
      cases v with
      | bytes x => exact (Meets.meet 0 _).andThen (fun _ => .pure _) (by simp only [measure]; omega) (by simp only [measure]; omega)
      | _ => exact rej _
    | decimal =>
      cases v with
      | num x => exact (Meets.meet 0 _).andThen (fun _ => .pure _) (by simp only [measure]; omega) (by simp only [measure]; omega)
      | _ => exact rej _
    | int k =>
      cases v with
      | num x =>
        refine (Meets.meet 0 _).andThen (v2 := 0) (c2 := 0) (fun _ => ?_) (by simp only [measure]; omega) (by simp only [measure]; omega)
        split
        · split
          · exact ok
          · exact no
        · exact no
      | _ => exact rej _
    | float k =>
      cases v with
      | num x =>
        refine (Meets.meet 0 _).andThen (v2 := 0) (c2 := 0) (fun _ => ?_) (by simp only [measure]; omega) (by simp only [measure]; omega)
        split
        · exact ok
        · exact no
      | variant tag args =>
        cases args with
        | cons _ _ => exact rej _
        | nil =>
          refine (Meets.meet 0 _).andThen (v2 := 0) (c2 := 0) (fun _ => ?_) (by simp only [measure]; omega) (by simp only [measure]; omega)
          split
          · exact ok
          · exact no
      | _ => exact rej _
    | time k =>
      cases v with
      | variant tag args =>
        match args with
        | [.str x] =>
          refine (Meets.meet 1 _).andThen (v2 := 0) (c2 := 0) (fun _ => ?_) (by simp only [measure, measureList]; omega) (by simp only [measure, measureList]; omega)
          split
          · exact no
          · cases R.time tag with
            | none => exact ok
            | some r =>
              refine (check_meets r _ _).then0 fun m => ?_
              split
              · exact no.under _
              · exact ok
        | [] | [.num _] | [.bytes _] | [.arr _] | [.record _] | [.variant _ _] => exact rej _
        | y :: _ :: _ => cases y <;> exact rej _
      | _ => exact rej _
    | uuid =>
      cases v with
      | variant tag args =>
        have hl : ∀ xs : List Value, xs.length ≤ (measureList xs).1 := by
          intro xs
          induction xs with
          | nil => exact Nat.zero_le _
          | cons y xs ih => have := measure_pos y; simp only [List.length_cons, measureList]; omega
        refine (Meets.meet _ _).andThen (v2 := 0) (c2 := (measureList args).2) (fun _ => ?_) (by have := hl args; simp only [measure]; omega) (by simp only [measure]; omega)
        split
        · exact no
        · split
          · refine (Meets.meet 0 _).andThen (v2 := 0) (c2 := 0) (fun _ => ?_) (by omega) (by simp only [measureList, measure]; omega)
            cases R.uuid with
            | none => exact ok
            | some r =>
              refine (check_meets r _ _).then0 fun m => ?_
              split
              · exact no
              · exact ok
          · exact no.under _
          · exact no
      | _ => exact rej _
    | bool =>
      cases v with
      | variant tag args =>
        refine (Meets.meet 0 _).andThen (v2 := 0) (c2 := 0) (fun _ => ?_) (by omega) (by simp only [measure]; omega)
        split
        · exact no
        · split
          · exact no
          · exact ok
      | _ => exact rej _
  | wrap k a =>
    cases k with
    | secret => cases v <;> exact rej _
    | array =>
      cases v with
      | arr xs =>
        exact (items_meets xs _ 0 fun x hx => IH x (by have := List.sizeOf_lt_of_mem hx; simp; omega)).andThen (fun _ => .pure _) (by simp only [measure]; omega) (by simp only [measure]; omega)
      | _ => exact rej _
    | map =>
      cases v with
      | record fs =>
        exact (entries_meets fs _ fun f hf => IH f.2 (sizeOf_field hf)).andThen (fun _ => .pure _) (by simp only [measure]; omega) (by simp only [measure]; omega)
      | _ => exact rej _
    | maybe =>
      cases v with
      | variant tag args =>
        refine (Meets.meet 0 _).andThen (v2 := (measureList args).1) (c2 := (measureList args).2) (fun _ => ?_) (by simp only [measure]; omega) (by simp only [measure]; omega)
        split
        · split
          · exact ok
          · exact no
        · split
          · split
            · next x =>
              exact ((IH x (by simp; omega) _).under _).andThen (fun _ => .pure _) (by simp only [measureList]; omega) (by simp only [measureList]; omega)
            · exact no
          · exact no
      | _ => exact rej _
  | result e a =>
    cases v with
    | variant tag args =>
      refine (Meets.meet 0 _).andThen (v2 := (measureList args).1) (c2 := (measureList args).2) (fun _ => ?_) (by simp only [measure]; omega) (by simp only [measure]; omega)
      split
      · exact no
      · split
        · next x =>
          exact ((IH x (by simp; omega) _).under _).andThen (fun _ => .pure _) (by simp only [measureList]; omega) (by simp only [measureList]; omega)
        · exact no
    | _ => exact rej _
  | record cl ms =>
    cases v with
    | record fs =>
      dsimp only
      split
      · refine (allThere_meets _ _ _ _).then0 fun _ => ?_
        exact (recordFields_meets fs fun f hf => IH f.2 (sizeOf_field hf)).andThen (fun _ => .pure _) (by simp only [measure]; omega) (by simp only [measure]; omega)
      · exact rej _
    | _ => exact rej _
  | variant cl ms =>
    cases v with
    | variant tag args =>
      dsimp only
      refine (Meets.meet 0 _).andThen (v2 := (measureList args).1) (c2 := (measureList args).2) (fun _ => ?_) (by simp only [measure]; omega) (by simp only [measure]; omega)
      split
      · split
        · split
          · exact no
          · exact (Meets.meet _ _).andThen (fun _ => .pure _) (Nat.le_refl _) (Nat.le_refl _)
        · split
          · split
            · next fs =>
              split
              · refine (Meets.meet 1 0).andThen (v2 := (measureFields fs).1) (c2 := (measureFields fs).2) (fun _ => ?_) (by simp only [measureList, measure]; omega) (by simp only [measureList, measure]; omega)
                refine (allThere_meets _ _ _ _).then0 fun _ => ?_
                exact (recordFields_meets fs fun f hf => IH f.2 (by have := sizeOf_field hf; simp at this ⊢; omega)).andThen (fun _ => .pure _) (Nat.le_refl _) (Nat.le_refl _)
              · exact no
            · exact no
          · split
            · exact no
            · exact (arguments_meets args 0 fun x hx => IH x (by have := List.sizeOf_lt_of_mem hx; simp; omega)).andThen (fun _ => .pure _) (Nat.le_refl _) (Nat.le_refl _)
      · exact no
    | _ => exact rej _

/-- **The meter counts no value and no character that the input doesn't have.** -/
theorem decode_meets : ∀ v, DecodeMeets T R v := by
  have key : ∀ (n : Nat) (v : Value), sizeOf v < n → DecodeMeets T R v := by
    intro n
    induction n with
    | zero => intro v h; exact absurd h (Nat.not_lt_zero _)
    | succ n ih =>
      intro v hv p
      have hpos := measure_pos v
      rw [decode]
      dsimp only
      refine (Meets.meet 1 0).andThen (v2 := (measure v).1 - 1) (c2 := (measure v).2) (fun _ => (Meets.spend _).then0 fun _ => ?_) (by omega) (by omega)
      have hr : Meets (do let x ← shape T R (T.secrets (maxSecrets + 1) p).2 v; ruleAt T R (T.secrets (maxSecrets + 1) p).2 x; return x : DM Typed) ((measure v).1 - 1) (measure v).2 :=
        (shape_meets (fun x hx => ih x (by omega)) _).andThen (fun x => (ruleAt_meets _ x).then0 fun _ => .pure _) (Nat.le_refl _) (Nat.le_refl _)
      by_cases h0 : ((T.secrets (maxSecrets + 1) p).1 == 0) = true
      · simp only [h0, ↓reduceIte]; exact hr
      · simp only [h0, Bool.false_eq_true, ↓reduceIte]
        intro m
        have := hr m
        dsimp only
        cases hx : (do let x ← shape T R (T.secrets (maxSecrets + 1) p).2 v; ruleAt T R (T.secrets (maxSecrets + 1) p).2 x; return x : DM Typed) m with
        | ok x m' => rw [hx] at this; exact this
        | error e m' =>
          rw [hx] at this
          dsimp only
          split <;> exact this
  exact fun v => key _ v (Nat.lt_succ_self _)

end

/-- **Decoding stays within its meter**, whatever the rules are: at most 101 steps for each value, and 65 for each character. -/
theorem decode_steps (T : Types) (R : Ruled) (p : Pos) (v : Value) : (metAfter (decode T R p v {})).steps ≤ 101 * (measure v).1 + 65 * (measure v).2 := by
  obtain ⟨h1, h2, h3⟩ := decode_meets (T := T) (R := R) v p {}
  have := h3 (Nat.le_refl _)
  unfold Met.bound at this
  dsimp only at h1 h2
  omega

end Haus.Compiled
