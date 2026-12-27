import Haus.Compiled.Proofs.Loading
import Haus.Compiled.Load

/-!
# The work of loading rules: names, kinds, programs (rules.md §8, §9.6)

`Costs n x k P`: when the file has `n` functions at least, `x` takes at most
`k` steps, and 1000 for each entry and pair that it charges, whether it ends
or fails; and `P` holds for its answer. A function whose kinds aren't found
yet holds the steps that checking its body will take (`unkinded`): its first
call uses them, and no other call pays again.

The parts: character sets (`loadChars_costs`), expressions (`resolveExp_costs`),
functions (`loadFn_costs`), kinds (`kindOf_costs`) and programs
(`valueOf_costs`, `constant_costs`). Sorting takes a logarithm more: `L` is
one of at least the numbers sorted.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-! ## What is held and what is paid -/

def stepsOf (body : Array RNode) : Nat := (body.toList.map RNode.steps).sum

theorem bodySteps_eq (body : Array RNode) : bodySteps body = stepsOf body := by
  have : ∀ (l : List RNode) (k : Nat), l.foldl (fun k n => k + n.steps) k = k + (l.map RNode.steps).sum := by
    intro l
    induction l with
    | nil => intro k; rfl
    | cons n l ih => intro k; rw [List.foldl_cons, ih]; simp; omega
  unfold bodySteps stepsOf
  rw [← Array.foldl_toList, this]; omega

theorem RNode.steps_pos (n : RNode) : 1 ≤ n.steps := by cases n <;> simp only [RNode.steps] <;> omega

/-- The steps that finding the kinds of a function takes: its body once, and its end. -/
def Fn.toFind (F : Fn) : Nat := if F.kinds.isNone then stepsOf F.body + 1 else 0

def toFindAll (D : FileSt) : Nat := (D.fns.toList.map Fn.toFind).sum

/-- What the functions that weren't called yet hold: twice those steps, as a run that fails may be in the middle of each. -/
def unkinded (D : FileSt) : Nat := 2 * toFindAll D

/-- The functions of a file: their bodies are small for what they count, and call only functions before them. -/
structure FnsFit (D : FileSt) : Prop where
  small : ∀ (i : Nat) F, D.fns[i]? = some F → 1 ≤ stepsOf F.body ∧ stepsOf F.body ≤ 300 * F.weight
  below : ∀ (i : Nat) F, D.fns[i]? = some F → ∀ n ∈ F.body, ∀ f as, n.call? = some (f, as) → f < i

/-- `t` is a state after `s`: what is charged stays, and is within the budget. -/
structure Later {σ : Type} (s t : LoadSt σ) : Prop where
  entries : s.entries ≤ t.entries
  pairs : s.pairs ≤ t.pairs
  cost : s.cost ≤ loadBudget → t.cost ≤ loadBudget

theorem Later.refl {σ : Type} (s : LoadSt σ) : Later s s := ⟨Nat.le_refl _, Nat.le_refl _, id⟩
theorem Later.trans {σ : Type} {s t u : LoadSt σ} (h : Later s t) (h' : Later t u) : Later s u :=
  ⟨Nat.le_trans h.entries h'.entries, Nat.le_trans h.pairs h'.pairs, fun h1 => h'.cost (h.cost h1)⟩
theorem Later.same {σ : Type} {s t : LoadSt σ} (h1 : t.entries = s.entries) (h2 : t.pairs = s.pairs) : Later s t :=
  ⟨Nat.le_of_eq h1.symm, Nat.le_of_eq h2.symm, fun h => by unfold LoadSt.cost at *; rw [h1, h2]; exact h⟩
theorem Later.charge {σ : Type} {s : LoadSt σ} {i : Nat} (h : entryWeight * (s.entries + i) + s.pairs ≤ loadBudget) : Later s { s with entries := s.entries + i } :=
  ⟨Nat.le_add_right _ _, Nat.le_refl _, fun _ => h⟩
theorem Took.later {σ : Type} {k : Nat} {s t : LoadSt σ} (h : Took k s t) : Later s t := .same h.entries h.pairs

/-- `t` is `s` after `k` steps, and 1000 for each entry and pair charged. -/
structure PaidBy (k : Nat) (s t : LoadSt FileSt) : Prop where
  work : t.work + unkinded t.data + 1000 * (s.entries + s.pairs) ≤ s.work + unkinded s.data + k + 1000 * (t.entries + t.pairs)
  fit : FnsFit t.data
  fns : s.data.fns.size ≤ t.data.fns.size
  later : Later s t

theorem PaidBy.refl {k : Nat} {s : LoadSt FileSt} (h : FnsFit s.data) : PaidBy k s s := ⟨by omega, h, Nat.le_refl _, .refl _⟩
theorem PaidBy.trans {k m : Nat} {s t u : LoadSt FileSt} (h : PaidBy k s t) (h' : PaidBy m t u) : PaidBy (k + m) s u :=
  ⟨by have := h.work; have := h'.work; omega, h'.fit, Nat.le_trans h.fns h'.fns, h.later.trans h'.later⟩
theorem PaidBy.mono {k m : Nat} {s t : LoadSt FileSt} (h : PaidBy k s t) (hk : k ≤ m) : PaidBy m s t := ⟨by have := h.work; omega, h.fit, h.fns, h.later⟩

/-- The steps of a run that failed: what is held doesn't matter after it. -/
def Spent (k : Nat) (s t : LoadSt FileSt) : Prop := t.work + 1000 * (s.entries + s.pairs) ≤ s.work + unkinded s.data + k + 1000 * (t.entries + t.pairs) ∧ s.entries ≤ t.entries ∧ s.pairs ≤ t.pairs

theorem PaidBy.spent {k : Nat} {s t : LoadSt FileSt} (h : PaidBy k s t) : Spent k s t := by have := h.work; have := h.later.entries; have := h.later.pairs; unfold Spent; omega
theorem PaidBy.then {k m : Nat} {s t u : LoadSt FileSt} (h : PaidBy k s t) (h' : Spent m t u) : Spent (k + m) s u := by have := h.work; have := h.later.entries; have := h.later.pairs; unfold Spent at *; omega
theorem Spent.mono {k m : Nat} {s t : LoadSt FileSt} (h : Spent k s t) (hk : k ≤ m) : Spent m s t := by unfold Spent at *; omega

variable {α β : Type} {n k m : Nat} {P : α → Prop} {Q : β → Prop}

def Costs (n : Nat) (x : RM α) (k : Nat) (P : α → Prop := fun _ => True) : Prop :=
  ∀ s, FnsFit s.data → n ≤ s.data.fns.size → Exec x s (fun a t => P a ∧ PaidBy k s t) (fun _ t => Spent k s t)

theorem Costs.pure {a : α} (h : P a) : Costs n (Pure.pure a) k P := fun _ hs _ => Exec.pure ⟨h, .refl hs⟩
theorem Costs.throw {e : Err} : Costs n (throw e : RM α) k P := fun _ hs _ => Exec.throw (PaidBy.refl hs).spent
theorem Costs.bad {u o : Nat} {r : String} : Costs n (badRule u o r : RM α) k P := Costs.throw

theorem Costs.bind {x : RM α} {f : α → RM β} (hx : Costs n x k P) (hf : ∀ a, P a → Costs n (f a) m Q) : Costs n (x >>= f) (k + m) Q := fun s hs hn =>
  Exec.bind <| (hx s hs hn).mono (fun a t h => (hf a h.1 t h.2.fit (Nat.le_trans hn h.2.fns)).mono (fun _ _ h' => ⟨h'.1, h.2.trans h'.2⟩) fun _ _ h' => h.2.then h')
    fun _ _ h => h.mono (Nat.le_add_right _ _)

theorem Costs.mono {x : RM α} {P' : α → Prop} (h : Costs n x k P) (hk : k ≤ m) (hP : ∀ a, P a → P' a) : Costs n x m P' := fun s hs hn =>
  (h s hs hn).mono (fun a _ h => ⟨hP a h.1, h.2.mono hk⟩) fun _ _ h => h.mono hk
theorem Costs.le {x : RM α} (h : Costs n x k P) (hk : k ≤ m) : Costs n x m P := h.mono hk fun _ h => h
theorem Costs.any {x : RM α} (h : Costs n x k P) : Costs n x k := h.mono (Nat.le_refl _) fun _ _ => trivial

theorem Costs.ite {c : Prop} [Decidable c] {x y : RM α} (hx : c → Costs n x k P) (hy : ¬c → Costs n y k P) : Costs n (if c then x else y) k P := by
  split
  · next h => exact hx h
  · next h => exact hy h

theorem Costs.bind0 {x : RM α} {f : α → RM β} (hx : Costs n x 0 P) (hf : ∀ a, P a → Costs n (f a) m Q) : Costs n (x >>= f) m Q := (hx.bind hf).le (by omega)
theorem Costs.bad_bind {u o : Nat} {r : String} {f : α → RM β} : Costs n (badRule u o r >>= f) k Q := (Costs.bad (P := fun _ => False) (k := 0)).bind0 fun _ h => h.elim

theorem Costs.tick {i : Nat} {f : Unit → RM β} (h : Costs n (f ()) m Q) : Costs n (Compiled.tick i >>= f) (i + m) Q := fun s hs hn =>
  Exec.tick fun t ht => by
    have hp : PaidBy i s t := ⟨by have := ht.work; rw [ht.data, ht.entries, ht.pairs]; omega, by rw [ht.data]; exact hs, by rw [ht.data]; exact Nat.le_refl _, ht.later⟩
    exact (h t hp.fit (Nat.le_trans hn hp.fns)).mono (fun _ _ h' => ⟨h'.1, hp.trans h'.2⟩) fun _ _ h' => hp.then h'

/-- What is charged pays for what comes after it. -/
theorem Costs.charge {i u o : Nat} {f : Unit → RM β} (h : Costs n (f ()) (m + 1000 * i) Q) : Costs n (Compiled.charge i u o >>= f) m Q := fun s hs hn => by
  refine Exec.charge (fun _ _ => (PaidBy.refl hs).spent) fun hb => (h { s with entries := s.entries + i } hs hn).mono (fun _ _ h' => ⟨h'.1, ?_, h'.2.fit, h'.2.fns, Later.trans (.charge hb) h'.2.later⟩) fun _ _ h' => ?_
  · have := h'.2.work; dsimp only at this; omega
  · unfold Spent at *; dsimp only at h'; omega

theorem Costs.need {b : Bool} {u o : Nat} {r : String} : Costs n (Compiled.need b u o r : RM Unit) 0 fun _ => b = true := by
  unfold Compiled.need
  exact .ite (fun h => .pure h) fun _ => .bad

/-- A change of the tables that leaves the functions. -/
theorem Costs.tables {g : LoadSt FileSt → α × LoadSt FileSt} (h : ∀ s, (g s).2.work = s.work ∧ (g s).2.entries = s.entries ∧ (g s).2.pairs = s.pairs ∧ (g s).2.data.fns = s.data.fns) :
    Costs n (modifyGet g : RM α) 0 := fun s hs _ => by
  obtain ⟨h1, h2, h3, h4⟩ := h s
  show True ∧ PaidBy 0 s (g s).2
  exact ⟨trivial, by rw [h1, h2, h3]; unfold unkinded toFindAll; rw [h4]; exact Nat.le_refl _, ⟨by rw [h4]; exact hs.small, by rw [h4]; exact hs.below⟩, by rw [h4]; exact Nat.le_refl _, .same h2 h3⟩

theorem Costs.get {f : LoadSt FileSt → RM β} (h : ∀ s0 : LoadSt FileSt, Costs n (f s0) m Q) : Costs n (MonadState.get >>= f) m Q := fun s hs hn => h s s hs hn

/-- A loop: each round costs what its element does, and keeps `I`. -/
theorem Costs.forIn {γ : Type} {xs : List γ} {f : γ → β → RM (ForInStep β)} {c : γ → Nat} (I : β → Prop) (hf : ∀ x ∈ xs, ∀ b, I b → Costs n (f x b) (c x) fun r => ∃ b', r = .yield b' ∧ I b') {b : β} (hb : I b) :
    Costs n (forIn xs b f) (xs.map c).sum I := by
  induction xs generalizing b with
  | nil => rw [List.forIn_nil]; exact .pure hb
  | cons x xs ih =>
    rw [List.forIn_cons]
    simp only [List.map_cons, List.sum_cons]
    refine (hf x List.mem_cons_self b hb).bind fun r hr => ?_
    obtain ⟨b', rfl, hb'⟩ := hr
    exact ih (fun y hy => hf y (List.mem_cons_of_mem _ hy)) hb'

/-! ## Texts, sets, character sets -/

theorem textsOk_costs (ts : Array String) (u o : Nat) : Costs n (textsOk ts u o) (sumOf String.length ts) := by
  unfold textsOk
  rw [← Array.forIn_toList]
  refine ((Costs.forIn (c := String.length) (fun _ => True) (fun t _ b _ => ?_) trivial).bind (m := 0) fun _ _ => .pure trivial).le (Nat.le_refl _)
  exact (Costs.tick (m := 0) ((Costs.need.bind (m := 0) fun _ _ => .pure ⟨_, rfl, trivial⟩).le (Nat.le_refl _))).le (Nat.le_refl _)

theorem textsShort_costs (ts : Array String) (u o : Nat) : Costs n (textsShort ts u o) 0 := by
  unfold textsShort
  rw [← Array.forIn_toList]
  refine ((Costs.forIn (c := fun _ => 0) (fun _ => True) (fun t _ b _ => ?_) trivial).bind (m := 0) fun _ _ => .pure trivial).le ?_
  · exact .ite (fun _ => .throw) fun _ => .pure ⟨_, rfl, trivial⟩
  · have : ∀ l : List String, (l.map fun _ => 0).sum = 0 := by intro l; induction l <;> simp_all
    rw [this]; exact Nat.le_refl _

theorem strId_costs (x : String) : Costs n (strId x) 0 := by
  unfold strId
  refine .get fun s0 => ?_
  split
  · exact .pure trivial
  · exact .tables fun s => ⟨rfl, rfl, rfl, rfl⟩

theorem litKeys_costs : ∀ (ls : List ELit) (key : Array (Bool × DNum × Nat)), Costs n (litKeys ls key) 0
  | [], _ => .pure trivial
  | .num d :: ls, key => by unfold litKeys; exact litKeys_costs ls _
  | .str x :: ls, key => by unfold litKeys; exact ((strId_costs x).bind fun _ _ => litKeys_costs ls _).le (Nat.le_refl _)

theorem setId_costs (ls : Array ELit) : Costs n (setId ls) (ls.size * lookupSteps ls.size) := by
  unfold setId
  refine (Costs.tick (m := 0) (((litKeys_costs ls.toList _).bind (m := 0) fun key _ => .get fun s0 => ?_).le (Nat.le_refl _))).le (Nat.le_refl _)
  split
  · exact .pure trivial
  · exact .tables fun s => ⟨rfl, rfl, rfl, rfl⟩

/-- **A character set**: a step for each of its items, and for each of the runs charged, with the logarithm of sorting them. -/
theorem loadChars_costs (env : Env) (items : Array CItem) (off : Nat) : Costs n (loadChars env items off) (items.size + 1000) := by
  unfold loadChars
  dsimp only
  rw [← Array.forIn_toList]
  refine ((Costs.forIn (c := fun _ => 1) (fun _ => True) (fun it _ b _ => ?_) trivial).bind (m := 1000) fun b _ => ?_).le (by rw [sum_map_one, Array.length_toList]; exact Nat.le_refl _)
  · refine (Costs.tick (m := 0) ?_).le (Nat.le_refl _)
    repeat' split
    all_goals first
      | exact .bad_bind
      | exact (Costs.pure (P := fun _ => True) trivial).bind0 fun _ _ => .pure ⟨_, rfl, trivial⟩
  · -- The budget allows fewer than 2¹⁹ runs, so the logarithm is at most 20.
    intro s hs hn
    refine Exec.charge (fun _ _ => (PaidBy.refl hs).spent) fun hb => ?_
    have hr : b.2 < 2 ^ 20 := by simp only [entryWeight, loadBudget] at hb; omega
    have hl : lookupSteps b.2 ≤ 1000 := by
      unfold lookupSteps
      split
      · omega
      · have : (b.2 - 1).log2 < 20 := (Nat.log2_lt (by omega)).mpr (by omega)
        omega
    have hm : b.2 * lookupSteps b.2 ≤ 1000 * b.2 := by rw [Nat.mul_comm 1000]; exact Nat.mul_le_mul_left _ hl
    refine Exec.tick fun t ht => Exec.pure ⟨trivial, ?_, by rw [ht.data]; exact hs, by rw [ht.data]; exact Nat.le_refl _, Later.trans (.charge hb) ht.later⟩
    have h1 := ht.work; have h2 := ht.entries; have h3 := ht.pairs
    dsimp only at h1 h2 h3
    rw [ht.data, h2, h3]
    show t.work + unkinded s.data + _ ≤ _
    omega

/-! ## Expressions -/

/-- What an expression takes to go through, its sets sorted: `L` is at least the logarithm of each. -/
def SetsWithin (L : Nat) (n : ENode) : Prop := ∀ a ls, n = .set a ls → lookupSteps ls.size ≤ L

theorem sumOf_size {γ : Type} (f : γ → Nat) (hf : ∀ x, 1 ≤ f x) (xs : Array γ) : xs.size ≤ sumOf f xs := by
  have : ∀ l : List γ, l.length ≤ (l.map f).sum := by
    intro l
    induction l with
    | nil => exact Nat.le_refl _
    | cons x l ih => have := hf x; simp only [List.length_cons, List.map_cons, List.sum_cons]; omega
  have := this xs.toList
  rw [Array.length_toList] at this; exact this

theorem ELit.weight_pos (l : ELit) : 1 ≤ l.weight := by cases l <;> simp only [ELit.weight] <;> omega

/-- What the nodes of a body are: few steps, and calls of functions there are. -/
structure BodyFits (n k : Nat) (body : Array RNode) : Prop where
  steps : stepsOf body ≤ k
  calls : ∀ r ∈ body, ∀ f as, r.call? = some (f, as) → f < n

theorem stepsOf_push (body : Array RNode) (r : RNode) : stepsOf (body.push r) = stepsOf body + r.steps := by simp [stepsOf]

/-- The name in a `has(x)` takes the place of a node that took no fewer steps. -/
theorem stepsOf_name (body : Array RNode) (a i : Nat) : stepsOf (body.set! a (.name i)) ≤ stepsOf body := by
  have : ∀ (l : List RNode) (a : Nat), ((l.set a (.name i)).map RNode.steps).sum ≤ (l.map RNode.steps).sum := by
    intro l
    induction l with
    | nil => intro a; exact Nat.le_refl _
    | cons r l ih =>
      intro a
      cases a with
      | zero =>
        have := r.steps_pos
        have e : (RNode.name i).steps = 1 := rfl
        simp only [List.set_cons_zero, List.map_cons, List.sum_cons, e]; omega
      | succ a => have := ih a; simp only [List.set_cons_succ, List.map_cons, List.sum_cons]; omega
  unfold stepsOf
  rw [Array.set!_eq_setIfInBounds, Array.toList_setIfInBounds]; exact this _ _

theorem BodyFits.name {k : Nat} {body : Array RNode} (h : BodyFits n k body) (a i : Nat) : BodyFits n k (body.set! a (.name i)) := by
  refine ⟨Nat.le_trans (stepsOf_name _ _ _) h.steps, fun r hr f as hc => ?_⟩
  rcases Array.mem_or_eq_of_mem_setIfInBounds (by rwa [Array.set!_eq_setIfInBounds] at hr) with hr | rfl
  · exact h.calls r hr f as hc
  · cases hc

theorem resolveNode_costs {sc : Scope} (hsc : ∀ (f : String) i, sc.fns.get? f = some i → i < n) (e : Exp) (u o : Nat) {k L : Nat} {out : Array RNode} (h : BodyFits n k out) {x : ENode} (hL : SetsWithin L x) :
    Costs n (resolveNode sc e u o out x) (x.weight * (L + 1)) fun r => BodyFits n k r.1 ∧ r.2.1.steps ≤ 2 * x.weight ∧ ∀ f as, r.2.1.call? = some (f, as) → f < n := by
  have pos : 1 ≤ x.weight := by cases x <;> simp only [ENode.weight] <;> omega
  have plain : ∀ {r : RNode} {w : Nat}, r.steps = 1 → r.call? = none → ∀ {out' : Array RNode}, BodyFits n k out' → BodyFits n k (out', r, w).1 ∧ (out', r, w).2.1.steps ≤ 2 * x.weight ∧ ∀ f as, (out', r, w).2.1.call? = some (f, as) → f < n := fun {r w} h1 h2 {out'} ho =>
    ⟨ho, by show r.steps ≤ _; omega, fun f as hc => by rw [show (out', r, w).2.1 = r from rfl, h2] at hc; cases hc⟩
  have slot : ∀ y, Costs n (match sc.slots.get? y with
      | some i => pure i
      | none => badRule u o (if sc.inFn then s!"{y} is not a parameter" else s!"{y} is not defined here") : RM Nat) 0 := fun y => by
    split
    · exact .pure trivial
    · exact .bad
  unfold resolveNode
  cases x with
  | num d => exact .pure (plain rfl rfl h)
  | str x => exact (strId_costs x).bind0 fun i _ => .pure (plain (r := .str i) rfl rfl h)
  | var y => exact (slot y).bind0 fun i _ => .pure (plain (r := .slot i) rfl rfl h)
  | dflt y d =>
    dsimp only
    refine .ite (fun _ => .bad_bind) fun _ => (slot y).bind0 fun i _ => ?_
    split
    · exact (strId_costs _).bind0 fun j _ => .pure (plain (r := .dflt i _ j) rfl rfl h)
    · exact (Costs.pure (P := fun _ => True) trivial).bind0 fun j _ => .pure (plain (r := .dflt i _ j) rfl rfl h)
  | has as =>
    dsimp only
    refine .ite (fun _ => .bad_bind) fun _ => ?_
    split
    · next a _ =>
      split
      · next y _ => exact (slot y).bind0 fun i _ => .pure (plain (r := .has i) rfl rfl (h.name a i))
      · exact .bad
    · exact .bad
  | len as =>
    dsimp only
    split
    · exact .pure (plain rfl rfl h)
    · exact .bad
  | call f as =>
    dsimp only
    refine (Costs.tick (m := 0) ?_).le (by simp only [ENode.weight, Nat.add_mul, Nat.mul_add]; omega)
    cases hf : sc.fns.get? f with
    | none => exact .bad
    | some i =>
      dsimp only
      refine .get fun s0 => ?_
      refine .ite (fun _ => .bad_bind) fun _ => ?_
      have done : Costs n (pure (out, .call i as, 1) : RM (Array RNode × RNode × Nat)) 0 fun r => BodyFits n k r.1 ∧ r.2.1.steps ≤ 2 * (ENode.call f as).weight ∧ ∀ f as, r.2.1.call? = some (f, as) → f < n :=
        .pure ⟨h, by show 2 + 2 * as.size ≤ 2 * (1 + as.size); omega, fun g bs hc => by cases hc; exact hsc f i hf⟩
      refine .ite (fun _ => ?_) fun _ => done
      -- Marking the function as called changes nothing that counts.
      refine Costs.bind0 (P := fun _ => True) (fun s hs hn => ?_) fun _ _ => done
      have get : ∀ j : Nat, (s.data.fns.modify i fun F => { F with called := true })[j]? = (s.data.fns[j]?).map fun F => if i = j then { F with called := true } else F := fun j => by
        rw [Array.getElem?_modify]; split <;> simp_all
      have e : unkinded { s.data with fns := s.data.fns.modify i fun F => { F with called := true } } = unkinded s.data := by
        unfold unkinded toFindAll
        congr 2
        apply List.ext_getElem?
        intro j
        rw [List.getElem?_map, List.getElem?_map, Array.getElem?_toList, Array.getElem?_toList, get]
        cases s.data.fns[j]? with
        | none => rfl
        | some F => simp only [Option.map_some]; split <;> rfl
      refine show True ∧ PaidBy 0 s { s with data := { s.data with fns := s.data.fns.modify i fun F => { F with called := true } } } from ⟨trivial, ?_, ⟨fun j F hF => ?_, fun j F hF => ?_⟩, ?_, .same rfl rfl⟩
      · show s.work + unkinded { s.data with fns := s.data.fns.modify i fun F => { F with called := true } } + _ ≤ _
        rw [e]; exact Nat.le_refl _
      all_goals first
        | (show s.data.fns.size ≤ (s.data.fns.modify i fun F => { F with called := true }).size; simp; done)
        | (have hF' : (s.data.fns.modify i fun F => { F with called := true })[j]? = some F := hF
           rw [get] at hF'
           cases hg : s.data.fns[j]? with
           | none => rw [hg] at hF'; cases hF'
           | some G =>
             rw [hg] at hF'
             simp only [Option.map_some, Option.some.injEq] at hF'
             have hb : F.body = G.body ∧ F.weight = G.weight := by subst hF'; split <;> exact ⟨rfl, rfl⟩
             first
              | (rw [hb.1, hb.2]; exact hs.small j G hg)
              | (rw [hb.1]; exact hs.below j G hg))
  | set a ls =>
    have h1 := sumOf_size ELit.weight ELit.weight_pos ls
    have h2 := Nat.mul_le_mul_left ls.size (hL a ls rfl)
    refine ((setId_costs ls).bind (m := 0) fun i _ => .pure ⟨h, ?_, fun f as hc => by cases hc⟩).le ?_
    · have h3 := Nat.mul_le_mul_right L h1
      simp only [ENode.weight, Nat.add_mul, Nat.mul_add]; omega
    · show 1 + ls.size ≤ 2 * (1 + sumOf ELit.weight ls); omega
  | bin op a b =>
    dsimp only
    have done : ∀ op', Costs n (pure (out, .bin op' a b, 1) : RM (Array RNode × RNode × Nat)) ((ENode.bin op a b).weight * (L + 1)) fun r => BodyFits n k r.1 ∧ r.2.1.steps ≤ 2 * (ENode.bin op a b).weight ∧ ∀ f as, r.2.1.call? = some (f, as) → f < n :=
      fun op' => .pure (plain rfl rfl h)
    split
    all_goals first
      | exact .ite (fun _ => .bad_bind) fun _ => done _
      | exact done _
  | _ => exact .pure (plain rfl rfl h)

theorem ENode.weight_pos (x : ENode) : 1 ≤ x.weight := by cases x <;> simp only [ENode.weight] <;> omega

theorem resolveNodes_costs {sc : Scope} (hsc : ∀ (f : String) i, sc.fns.get? f = some i → i < n) (e : Exp) (u o : Nat) {L : Nat} : ∀ (xs : List ENode) (k : Nat) (out : Array RNode) (w : Nat),
    (∀ x ∈ xs, SetsWithin L x) → BodyFits n k out → Costs n (resolveNodes sc e u o xs out w) ((xs.map ENode.weight).sum * (L + 2)) fun r => BodyFits n (k + 2 * (xs.map ENode.weight).sum) r.1
  | [], _, _, _, _, h => .pure h
  | x :: xs, k, out, w, hL, h => by
    have hw := x.weight_pos
    unfold resolveNodes
    refine (Costs.tick ((resolveNode_costs hsc e u o h (hL x List.mem_cons_self)).bind (m := (xs.map ENode.weight).sum * (L + 2)) fun r hr => ?_)).le ?_
    · obtain ⟨out', y, w'⟩ := r
      obtain ⟨h1, h2, h3⟩ := hr
      dsimp only at h1 h2 h3 ⊢
      refine (resolveNodes_costs hsc e u o xs (k + 2 * x.weight) (out'.push y) (w + w') (fun z hz => hL z (List.mem_cons_of_mem _ hz)) ⟨?_, fun z hz f as hc => ?_⟩).mono (Nat.le_refl _) fun a ha => ⟨?_, ha.calls⟩
      · rw [stepsOf_push]; have := h1.steps; omega
      · rcases Array.mem_push.mp hz with hz | rfl
        · exact h1.calls z hz f as hc
        · exact h3 f as hc
      · have := ha.steps; simp only [List.map_cons, List.sum_cons]; omega
    · simp only [List.map_cons, List.sum_cons, Nat.add_mul, Nat.mul_add]; omega

/-- A body that loading can go through: small for what it counts, and for the text it was written with. -/
structure IsSmall (n : Nat) (e : Exp) (body : Array RNode) (w : Nat) : Prop where
  fits : BodyFits n (2 * e.weight) body
  pos : 1 ≤ stepsOf body
  small : stepsOf body ≤ 300 * w

theorem bodyOk_steps {body : Array RNode} (hb : bodyOk body = true) : 1 ≤ stepsOf body := by
  have h0 : 0 < body.size := by
    have := hb
    unfold bodyOk at this
    simp only [Bool.and_eq_true, decide_eq_true_eq] at this
    exact this.1.1.1.1
  have := body[0].steps_pos
  have h1 : body[0] ∈ body.toList := Array.mem_toList_iff.mpr (Array.getElem_mem h0)
  have h2 : ∀ l : List RNode, body[0] ∈ l → 1 ≤ (l.map RNode.steps).sum := by
    intro l
    induction l with
    | nil => intro h; cases h
    | cons r l ih =>
      intro h
      simp only [List.map_cons, List.sum_cons]
      have := r.steps_pos; omega
  exact h2 _ h1

/-- **Names resolved**: at most a constant for each node, argument and literal written, and the logarithm of sorting its sets. -/
theorem resolveExp_costs {sc : Scope} (hsc : ∀ (f : String) i, sc.fns.get? f = some i → i < n) (e : Exp) (u o : Nat) {L : Nat} (hL : ∀ x ∈ e, SetsWithin L x) :
    Costs n (resolveExp sc e u o) (e.weight * (L + 2)) fun r => IsSmall n e r.1 r.2 := by
  unfold resolveExp
  refine ((resolveNodes_costs hsc e u o e.toList 0 (Array.mkEmpty e.size) 0 (fun x hx => hL x (Array.mem_toList_iff.mp hx)) ⟨by simp [stepsOf], fun r hr => absurd hr (by simp)⟩).bind (m := 0) fun r hr => ?_).le (Nat.le_refl _)
  obtain ⟨body, w⟩ := r
  dsimp only at hr ⊢
  refine .ite (fun hb => ?_) fun _ => .throw
  simp only [Bool.and_eq_true, decide_eq_true_eq, bodySteps_eq, stepsPerNode] at hb
  exact .pure ⟨⟨by have := hr.steps; rw [Nat.zero_add] at this; exact this, hr.calls⟩, bodyOk_steps hb.1, hb.2⟩

/-! ## Functions -/

theorem bindParams_costs (u o : Nat) : ∀ (ps : List String) (slots : Std.HashMap String Nat) (i : Nat), Costs n (bindParams u o ps slots i) ps.length
  | [], _, _ => .pure trivial
  | p :: ps, slots, i => by
    unfold bindParams
    exact (Costs.tick (Costs.need.bind0 fun _ _ => bindParams_costs u o ps _ _)).le (by simp only [List.length_cons]; omega)

/-- **A function**: at most a constant for each parameter and node, what finding its kinds takes included. -/
theorem loadFn_costs {env : Env} (henv : ∀ (f : String) i, env.fns.get? f = some i → i < n) (name : String) (o : Nat) (ps : Array String) (e : Exp) {L : Nat} (hL : ∀ x ∈ e, SetsWithin L x) {s : LoadSt FileSt}
    (hs : FnsFit s.data) (hn : n ≤ s.data.fns.size) :
    Exec (loadFn env name o ps e) s (fun i t => i < t.data.fns.size ∧ PaidBy (ps.size + e.weight * (L + 6) + 2) s t) (fun _ t => Spent (ps.size + e.weight * (L + 6) + 2) s t) := by
  unfold loadFn
  refine Exec.bind (((bindParams_costs env.unit o ps.toList {} 0) s hs hn).mono (fun slots t1 h1 => ?_) fun _ _ h => h.mono (by rw [Array.length_toList]; omega))
  have p1 := h1.2
  refine Exec.bind (((resolveExp_costs (sc := { slots, fns := env.fns, inFn := true }) henv e env.unit o hL) t1 p1.fit (Nat.le_trans hn p1.fns)).mono (fun r t2 h2 => ?_)
    fun _ _ h => (p1.then h).mono (by rw [Array.length_toList]; simp only [Nat.mul_add]; omega))
  obtain ⟨body, w⟩ := r
  obtain ⟨h2, p2⟩ := h2
  have p := p1.trans p2
  dsimp only at h2 ⊢
  let F : Fn := { name, off := o, arity := ps.size, body, weight := w }
  show t2.data.fns.size < (t2.data.fns.push F).size ∧ PaidBy _ s { t2 with data := { t2.data with fnNodes := t2.data.fnNodes + bodySteps body + 1, fns := t2.data.fns.push F } }
  refine ⟨by simp, ?_, ⟨fun j G hG => ?_, fun j G hG => ?_⟩, by have := p.fns; simp; omega, p.later.trans (.same rfl rfl)⟩
  · have e1 : unkinded { t2.data with fnNodes := t2.data.fnNodes + bodySteps body + 1, fns := t2.data.fns.push F } = unkinded t2.data + 2 * (stepsOf body + 1) := by
      simp [unkinded, toFindAll, Fn.toFind, F]; omega
    have := p.work; have := h2.fits.steps
    dsimp only
    rw [e1, Array.length_toList] at *
    simp only [Nat.mul_add] at *; omega
  · rw [show (_ : FileSt).fns = t2.data.fns.push F from rfl, Array.getElem?_push] at hG
    split at hG
    · cases hG; exact ⟨h2.pos, h2.small⟩
    · exact p.fit.small j G hG
  · rw [show (_ : FileSt).fns = t2.data.fns.push F from rfl, Array.getElem?_push] at hG
    split at hG
    · next hj => cases hG; intro r hr f as hc; have := h2.fits.calls r hr f as hc; have := p.fns; omega
    · exact p.fit.below j G hG

end Haus.Compiled
