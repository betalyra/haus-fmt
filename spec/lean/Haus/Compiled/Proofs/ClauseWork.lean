import Haus.Compiled.Proofs.UseWork
import Haus.Compiled.Proofs.RuleMeaning

/-!
# The work of sizing a clause (rules.md §7.2, §8.2)

`sizeClause_runs`: compiling a clause takes at most a constant for what it was
written with, and `K` for each entry and pair that it is charged. `K` is
`perEntry A`, where `A` is what a value of the clause's program holds from when
it is made until a condition finds it: a constant and the logarithm of sorting
(`segment`). For each match the pairs charged pay also for its automaton,
which is made only later (`heldBy`).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-! ## What is settled -/

/-- What was charged so far. -/
def charged (s : LoadSt FileSt) : Nat := s.entries + s.pairs

/-- What an entry or a pair pays for. -/
def perEntry (A : Nat) : Nat := 1000 * (4 + 2 * A)

/-- From `s` with `cr` to `t` with `u` left: what was charged on the way paid the rest, `K` steps for each. -/
structure Settled (K cr u : Nat) (s t : LoadSt FileSt) : Prop where
  work : t.work + unkinded t.data + u + K * charged s ≤ s.work + unkinded s.data + cr + K * charged t
  later : Later s t

/-- What a run that failed took. -/
structure Lost (K cr : Nat) (s t : LoadSt FileSt) : Prop where
  work : t.work + K * charged s ≤ s.work + unkinded s.data + cr + K * charged t
  le : charged s ≤ charged t

variable {K cr u v : Nat} {s t r : LoadSt FileSt}

theorem Later.charged {s t : LoadSt FileSt} (h : Later s t) : charged s ≤ charged t := Nat.add_le_add h.entries h.pairs

theorem Settled.refl (h : u ≤ cr) : Settled K cr u s s := ⟨by omega, .refl _⟩
theorem Settled.trans (h : Settled K cr u s t) (h' : Settled K u v t r) : Settled K cr v s r := ⟨by have := h.work; have := h'.work; omega, h.later.trans h'.later⟩
theorem Settled.lost (h : Settled K cr u s t) : Lost K cr s t := ⟨by have := h.work; omega, h.later.charged⟩
theorem Settled.then (h : Settled K cr u s t) (h' : Lost K u t r) : Lost K cr s r := ⟨by have := h.work; have := h'.work; omega, Nat.le_trans h.later.charged h'.le⟩
theorem Settled.mono (h : Settled K cr u s t) {cr' u' : Nat} (hc : cr + u' ≤ cr' + u) : Settled K cr' u' s t := ⟨by have := h.work; omega, h.later⟩
theorem Lost.mono (h : Lost K cr s t) {cr' : Nat} (hc : cr ≤ cr') : Lost K cr' s t := ⟨by have := h.work; omega, h.le⟩

/-- Paying more for each. -/
theorem charged_more {K K' : Nat} (hK : K ≤ K') {a b : Nat} (h : a ≤ b) : K * b + K' * a ≤ K * a + K' * b := by
  obtain ⟨d, rfl⟩ : ∃ d, b = a + d := ⟨b - a, by omega⟩
  have := Nat.mul_le_mul_right d hK
  simp only [Nat.mul_add]; omega

theorem PaidBy.settled {k : Nat} (h : PaidBy k s t) (hK : 1000 ≤ K) (u : Nat) : Settled K (k + u) u s t := by
  have h1 := h.work
  have h2 := charged_more hK h.later.charged
  exact ⟨by unfold Haus.Compiled.charged at *; omega, h.later⟩

theorem Spent.lost {k : Nat} (h : Spent k s t) (hK : 1000 ≤ K) : Lost K k s t := by
  obtain ⟨h1, h2, h3⟩ := h
  have h4 := charged_more hK (show charged s ≤ charged t from Nat.add_le_add h2 h3)
  exact ⟨by unfold charged at *; omega, Nat.add_le_add h2 h3⟩

theorem Took.settled {k : Nat} (h : Took k s t) (u : Nat) : Settled K (k + u) u s t := by
  refine ⟨?_, h.later⟩
  have := h.work
  rw [h.data, show charged t = charged s by unfold charged; rw [h.entries, h.pairs]]; omega

theorem Uses.settled (h : Uses cr u s t) : Settled K cr u s t := by
  obtain ⟨k, h1, h2⟩ := h
  exact (h1.settled u).mono (by omega)

/-- What a match holds until its automaton is made, and one step for each of the two rounds that take a condition. -/
def autoCost (B : Built) : Nat := 4 * (B.core.sets.length * (B.core.sets.length + 0)) + 1
def heldBy : CItem' → Nat
  | .is _ B _ _ _ _ => 2 + autoCost B
  | .expr _ _ _ => 2

/-! ## What a use is charged -/

/-- Whatever `x` does, what was charged stays. -/
def Climbs {α : Type} (x : RM α) : Prop := ∀ s, Exec x s (fun _ t => Later s t) fun _ t => Later s t

section
variable {α β γ : Type}
theorem Climbs.pure {a : α} : Climbs (Pure.pure a) := fun _ => Exec.pure (.refl _)
theorem Climbs.throw {e : Err} : Climbs (throw e : RM α) := fun _ => Exec.throw (.refl _)
theorem Climbs.bind {x : RM α} {f : α → RM β} (hx : Climbs x) (hf : ∀ a, Climbs (f a)) : Climbs (x >>= f) := fun s =>
  Exec.bind ((hx s).mono (fun a t h => (hf a t).mono (fun _ _ g => h.trans g) fun _ _ g => h.trans g) fun _ _ h => h)
theorem Climbs.tick {n : Nat} : Climbs (Compiled.tick n) := fun _ => show Later _ _ from .same rfl rfl
theorem Climbs.get {f : LoadSt FileSt → RM β} (h : ∀ s, Climbs (f s)) : Climbs (MonadState.get >>= f) := fun s => h s s
theorem Climbs.ite {c : Prop} [Decidable c] {x y : RM α} (hx : Climbs x) (hy : Climbs y) : Climbs (if c then x else y) := by split <;> assumption
theorem Climbs.charge {i u o : Nat} : Climbs (Compiled.charge i u o : RM Unit) := fun s => by
  have : Exec (Compiled.charge i u o >>= Pure.pure : RM Unit) s (fun _ t => Later s t) fun _ t => Later s t := Exec.charge (fun _ _ => .refl _) fun hb => Exec.pure (.charge hb)
  simpa using this
theorem Climbs.chargePairs {i u o : Nat} : Climbs (Compiled.chargePairs i u o : RM Unit) := fun s => by
  unfold Compiled.chargePairs
  refine Exec.get (Exec.ite (fun _ => Exec.throw (.refl _)) fun hc => ?_)
  exact show Later s { s with pairs := s.pairs + i } from ⟨Nat.le_refl _, Nat.le_add_right _ _, fun _ => Nat.le_of_not_lt hc⟩
theorem Climbs.forIn {xs : List γ} {f : γ → β → RM (ForInStep β)} (hf : ∀ x b, Climbs (f x b)) (b : β) : Climbs (ForIn.forIn xs b f) := by
  induction xs generalizing b with
  | nil => rw [List.forIn_nil]; exact .pure
  | cons x xs ih =>
    rw [List.forIn_cons]
    refine (hf x b).bind fun r => ?_
    cases r with
    | done b => exact .pure
    | yield b => exact ih b
end

theorem constant_climbs (body : Array RNode) (free : Array Bool) (w u o : Nat) : Climbs (constant body free w u o) := by
  unfold constant
  exact Climbs.charge.bind fun _ => .bind (fun s => (valueLoop_later _ _ _ _ _ _ _ s).mono (fun _ _ h => h.1) fun _ _ h => h.1) fun _ => .pure

theorem sizePat_climbs (env : Env) (f : PFacts) (caps : Array Cap) (off : Nat) : Climbs (sizePat env f caps off) := by
  unfold sizePat
  refine .ite (.bind .throw fun _ => ?_) ?_ <;>
  · refine Climbs.charge.bind fun _ => Climbs.chargePairs.bind fun _ => Climbs.tick.bind fun _ => .get fun s0 => .bind ?_ fun _ => .get fun s1 => .pure
    rw [← Array.forIn_toList]
    refine .forIn (fun c b => ?_) _
    cases c.range with
    | none => exact .pure
    | some lh =>
      refine (constant_climbs _ _ _ _ _).bind fun a => (constant_climbs _ _ _ _ _).bind fun b => ?_
      dsimp only
      repeat' split
      all_goals exact .pure

/-- What `sizePat` lets through was charged. -/
theorem sizePat_charges {env : Env} {f : PFacts} {caps : Array Cap} {off : Nat} {s t : LoadSt FileSt} {r : Array (Option (Int × Int)) × Option String × Nat} (h : sizePat env f caps off s = .ok r t) :
    charged s + f.condEntries + f.pairs ≤ charged t := by
  have key : ∀ (s : LoadSt FileSt), (do
      charge (f.nodes + f.condEntries) env.unit off
      chargePairs f.pairs env.unit off
      tick f.nodes
      let mut out : Array (Option (Int × Int)) := Array.mkEmpty caps.size
      let mut unfit : Option String := none
      let before := (← get).entries
      for c in caps do
        match c.range with
        | none => out := out.push none
        | some (lo, hi) =>
          let (a, e) ← constant lo.body lo.free lo.weight env.unit off
          let (b, e') ← constant hi.body hi.free hi.weight env.unit off
          unfit := unfit <|> e <|> e'
          match a, b with
          | some a, some b =>
            if a > b then unfit := unfit <|> some s!"the range of {c.name} is empty"
            out := out.push (some (a, b))
          | _, _ => unfit := unfit <|> some s!"the range of {c.name} is not constant"; out := out.push (some (0, 0))
      return (out, unfit, (← get).entries - before) : RM _) s = .ok r t → charged s + f.condEntries + f.pairs ≤ charged t := by
    intro s h
    obtain ⟨_, t1, h1, h2⟩ := bind_ok h
    obtain ⟨_, t2, h3, h4⟩ := bind_ok h2
    have a1 : charged t1 = charged s + (f.nodes + f.condEntries) := by
      simp only [charge, Bind.bind, EStateM.bind, MonadState.get, getThe, MonadStateOf.get, EStateM.get] at h1
      split at h1 <;> cases h1; unfold charged; dsimp only; omega
    have a2 : charged t2 = charged t1 + f.pairs := by
      simp only [chargePairs, Bind.bind, EStateM.bind, MonadState.get, getThe, MonadStateOf.get, EStateM.get] at h3
      split at h3 <;> cases h3; unfold charged; dsimp only; omega
    have a3 : Later t2 t := by
      refine Exec.ok (Q := fun _ v => Later t2 v) (E := fun _ v => Later t2 v) ?_ h4
      refine (Climbs.tick.bind fun _ => .get fun s0 => .bind ?_ fun _ => .get fun s1 => .pure) t2
      rw [← Array.forIn_toList]
      refine .forIn (fun c b => ?_) _
      cases c.range with
      | none => exact .pure
      | some lh =>
        refine (constant_climbs _ _ _ _ _).bind fun a => (constant_climbs _ _ _ _ _).bind fun b => ?_
        dsimp only
        repeat' split
        all_goals exact .pure
    have := a3.charged
    omega
  unfold sizePat at h
  dsimp only at h
  split at h
  · obtain ⟨_, _, h1, _⟩ := bind_ok h; cases h1
  · exact key s h

theorem charged_budget {s : LoadSt FileSt} (h : s.cost ≤ loadBudget) : charged s ≤ 2 ^ 24 := by
  unfold LoadSt.cost entryWeight loadBudget at h; unfold charged; omega

theorem perEntry_le {A : Nat} : 1000 ≤ perEntry A := by unfold perEntry; omega

/-- What is charged pays for `W` steps, and `3 + 2 A` times for what they made, if `W` is at most 1000 for each. -/
theorem settle_steps {A cr W : Nat} {s t : LoadSt FileSt} (hd : t.data = s.data) (hl : Later s t) (hw : t.work ≤ s.work + W) (hW : W + 1000 * charged s ≤ 1000 * charged t) :
    Settled (perEntry A) cr (cr + (3 + 2 * A) * W) s t := by
  refine ⟨?_, hl⟩
  rw [hd]
  obtain ⟨d, e⟩ : ∃ d, charged t = charged s + d := ⟨charged t - charged s, by have := hl.charged; omega⟩
  have h1 : (4 + 2 * A) * W ≤ perEntry A * d := by
    unfold perEntry
    rw [Nat.mul_comm 1000, Nat.mul_assoc]
    exact Nat.mul_le_mul_left _ (by omega)
  have h2 : (4 + 2 * A) * W = W + (3 + 2 * A) * W := by rw [show 4 + 2 * A = 1 + (3 + 2 * A) by omega, Nat.add_mul, Nat.one_mul]
  rw [e, Nat.mul_add]; omega

/-! ## A clause while it is compiled -/

/-- Its program holds what its names and its calls say. -/
structure SzOk (sz : SizeSt) : Prop where
  st : StOk sz.st
  slots : ∀ v ∈ sz.slots, v < sz.st.P.vals.size
  calls : ∀ (f : Nat) (as : Array Nat) r, sz.calls[(f, as)]? = some r → (∀ a ∈ as, a < sz.st.P.vals.size) ∧ r < sz.st.P.vals.size

/-- What it holds for the work to come. -/
def holds (A : Nat) (sz : SizeSt) : Nat := A * unfound sz.st.P sz.st.seen + sumOf heldBy sz.out

def capCount : KItem → Nat
  | .is _ _ _ caps _ _ _ => caps.size
  | .expr _ _ _ _ _ _ => 0

/-- What is known of a condition after the step of scope and kinds, `m` names bound before it. -/
def ItemWf (D : FileSt) (env : Env) (n m : Nat) : KItem → Prop
  | .is _ p f caps _ _ _ => CapsOk n caps ∧ Scoped env (p, f)
  | .expr body _ w _ _ _ => EndOk n body w ∧ ∃ nf, BodyWF D nf m body

def ItemsWf (D : FileSt) (env : Env) (n : Nat) : Nat → List KItem → Prop
  | _, [] => True
  | m, it :: its => ItemWf D env n m it ∧ ItemsWf D env n (m + capCount it) its

/-- What a condition takes that isn't charged. -/
def itemCost (A : Nat) : KItem → Nat
  | .is _ p _ _ _ _ _ => 3 + 2 * p.weight + (1 + A) * 96
  | .expr _ _ _ _ _ _ => 2

theorem Exec.any {σ α : Type} {x : M σ α} {s : LoadSt σ} {Q : α → LoadSt σ → Prop} (h : Exec x s Q fun _ _ => False) : ∃ a t, Q a t := by
  unfold Exec at h
  cases hx : x s with
  | ok a t => rw [hx] at h; exact ⟨a, t, h⟩
  | error e t => rw [hx] at h; exact h.elim

/-- **An expression compiled**: its program stays one, and its charge pays for its steps and for the values they make. -/
theorem valueOf_runs {D : FileSt} (hD : FileOk D) (hf : FnsFit D) {n : Nat} (hn : n ≤ D.fns.size) {P : Prog} {calls : Calls} {body : Array RNode} {free : Array Bool} {slots : Array Nat} (u o : Nat) {w : Nat}
    (hP : Keyed P) (hs : ∀ v ∈ slots, v < P.vals.size) (hc : ∀ (f : Nat) (as : Array Nat) r, calls[(f, as)]? = some r → (∀ a ∈ as, a < P.vals.size) ∧ r < P.vals.size)
    (hb : EndOk n body w) (hw : ∃ nf, BodyWF D nf slots.size body) {s : LoadSt FileSt} (hsd : s.data = D) :
    Exec (valueOf P calls body free slots u o) s
      (fun a t => t.data = D ∧ Later s t ∧ Keyed a.2.1 ∧ a.1 < a.2.1.vals.size ∧ P.vals.size ≤ a.2.1.vals.size ∧ NoCaps P a.2.1 ∧
        (∀ (f : Nat) (as : Array Nat) r, a.2.2[(f, as)]? = some r → (∀ a' ∈ as, a' < a.2.1.vals.size) ∧ r < a.2.1.vals.size) ∧
        ∃ W, 1 ≤ W ∧ t.work = s.work + W ∧ W + 1000 * charged s ≤ 300 * w + 1 + 1000 * charged t ∧ a.2.1.vals.size ≤ P.vals.size + 2 * W)
      fun _ t => Spent (300 * w + 1) s t := by
  have h1 := valueOf_costs (n := n) (k := 300 * w) ⟨hb.2.2, hb.1⟩ P calls free slots u o s (by rw [hsd]; exact hf) (by rw [hsd]; exact hn)
  refine ((h1.and (valueLoop_grows u o true _ _ P calls s)).known).mono ?_ fun _ _ h => h.1
  rintro ⟨r, P', calls'⟩ t ⟨⟨⟨_, h2⟩, h3, h4, h5⟩, h6⟩
  dsimp only at h4 h5 ⊢
  have hd : t.data = D := (valueLoop_data _ h6).trans hsd
  have idm : ∀ xs : Array Nat, xs.map id = xs := fun xs => by simp
  have hC : SameCalls P id calls calls := by
    refine ⟨fun f as r hr => ?_, fun f as r hr => ⟨as, r, (idm as).symm, (hc f as r hr).1, hr⟩⟩
    obtain ⟨g1, g2⟩ := hc f as r hr
    exact ⟨g1, g2, by rw [idm]; exact hr⟩
  have hF : SameFrames D P id [{ call := none, body, free, slots }] [{ call := none, body, free, slots }] :=
    .cons ⟨rfl, rfl, rfl, ⟨(idm _).symm, hs⟩, ⟨by simp, by simp⟩, hw, .inl ⟨rfl, rfl⟩⟩ .nil
  obtain ⟨b, t', _, φ', g1, g2, _⟩ := (valueLoop_same hD (.refl D) u o u o true _ (s' := s) hsd hsd (Both.refl hP) hC hF h6).any
  dsimp only at g1 g2
  refine ⟨hd, h2.later, g1.both.left, g1.lt, h4, valueLoop_caps _ h6, fun f as r hr => ⟨(g2.left f as r hr).1, (g2.left f as r hr).2.1⟩, t.work - s.work, by omega, by omega, ?_, by omega⟩
  have := h2.work
  rw [hd, hsd] at this
  unfold charged; omega

theorem opsFold (chs : List PCheck) : ∀ k : Nat, chs.foldl (fun n ch => n + ch.ops) k = k + (chs.map PCheck.ops).sum := by
  induction chs with
  | nil => intro k; rfl
  | cons ch chs ih => intro k; rw [List.foldl_cons, ih]; simp; omega

theorem maxOps_le (b : Bool) : maxOps b ≤ 96 := by cases b <;> decide

section
variable {D : FileSt} {env : Env} {named : Array PTree} {n A N : Nat}

/-- What sizing one condition gives. -/
def SizedTo (D : FileSt) (A : Nat) (sz : SizeSt) (it : KItem) (s : LoadSt FileSt) (sz' : SizeSt) (t : LoadSt FileSt) : Prop :=
  t.data = D ∧ SzOk sz' ∧ sz'.slots.size = sz.slots.size + capCount it ∧ sz'.st.P.vals.size + 2000 * charged s ≤ sz.st.P.vals.size + 96 + 2000 * charged t ∧
    Settled (perEntry A) (holds A sz + itemCost A it) (holds A sz') s t

theorem sizeItem_runs (hD : FileOk D) (hf : FnsFit D) (hn : n ≤ D.fns.size) (hE : EnvFits D env.pats) (hO : EnvOk env named) (hA : 4 + lookupSteps (N + 2000 * 2 ^ 24) ≤ A) (isTag : Bool) {it : KItem} {sz : SizeSt}
    (hw : ItemWf D env n sz.slots.size it) (h : SzOk sz) {s : LoadSt FileSt} (hs : s.data = D) (hc : s.cost ≤ loadBudget) (hN : sz.st.P.vals.size + 96 ≤ N + 2000 * charged s) :
    Exec (sizeItem env isTag sz it) s (SizedTo D A sz it s) fun _ t => Lost (perEntry A) (holds A sz + itemCost A it) s t := by
  have small : ∀ {k : Nat} {t : LoadSt FileSt}, t.cost ≤ loadBudget → k ≤ N + 2000 * charged t → 4 + lookupSteps k ≤ A := fun h1 h2 =>
    Nat.le_trans (Nat.add_le_add_left (lookupSteps_mono (by have := charged_budget h1; omega)) 4) hA
  cases it with
  | expr body free w fs msg off =>
    obtain ⟨hw1, hw2⟩ := hw
    have hw0 : 1 ≤ w := by have := hw1.2.1; have := hw1.2.2; omega
    unfold sizeItem
    dsimp only
    refine Exec.charge (fun _ _ => (Settled.refl (Nat.zero_le _)).lost) fun hb => ?_
    have l1 : Later s { s with entries := s.entries + w } := .charge hb
    have c1 : charged { s with entries := s.entries + w } = charged s + w := by unfold charged; dsimp only; omega
    refine Exec.bind ((valueOf_runs hD hf hn env.unit off h.st.keyed h.slots h.calls hw1 hw2 (s := { s with entries := s.entries + w }) hs).mono ?_ ?_)
    · rintro ⟨v, P, calls⟩ t ⟨h1, h2, h3, h4, h5, h6, h7, W, h8, h9, h10, h11⟩
      dsimp only at h3 h4 h5 h6 h7 h9 h11 ⊢
      rw [c1] at h10
      have l2 := l1.trans h2
      have hst : StOk { sz.st with P } := ⟨h3, Nat.le_trans h.st.size h5, fun v i hv hk => by obtain ⟨g1, g2⟩ := h6 v i hv hk; exact h.st.caps v i g1 g2⟩
      have p1 : Settled (perEntry A) (holds A sz + 2) (holds A sz + 2 + (3 + 2 * A) * W) s t := settle_steps (h1.trans hs.symm) l2 (by omega) (by omega)
      refine Exec.bind ((root_runs hst v (small (t := t) (l2.cost hc) (by dsimp only; omega)) t).mono ?_ ?_)
      all_goals
        have g1 := unfound_grow sz.st.seen h5
        have g2 : A * unfound P sz.st.seen ≤ A * unfound sz.st.P sz.st.seen + 2 * A * W := by
          have := Nat.mul_le_mul_left A (show unfound P sz.st.seen ≤ unfound sz.st.P sz.st.seen + 2 * W by omega)
          rw [Nat.mul_add, Nat.mul_left_comm, ← Nat.mul_assoc] at this; exact this
        have g3 : (3 + 2 * A) * W = 3 * W + 2 * A * W := Nat.add_mul _ _ _
      · rintro ⟨root, c⟩ t2 ⟨i1, i2, i3⟩
        dsimp only at i1 i2 i3 ⊢
        rw [i2] at i3
        have e2 : t2.data = t.data := by obtain ⟨_, j, _⟩ := i3; exact j.data
        have e3 : charged t2 = charged t := by obtain ⟨_, j, _⟩ := i3; unfold charged; rw [j.entries, j.pairs]
        refine Exec.pure ⟨e2.trans h1, ⟨⟨by dsimp only; rw [i2]; exact h3, by dsimp only; exact i1.size, by dsimp only; exact i1.caps⟩, fun x hx => ?_, fun f as r hr => ?_⟩, rfl, ?_, ?_⟩
        · dsimp only at hx ⊢; rw [i2]; exact Nat.lt_of_lt_of_le (h.slots x hx) h5
        · dsimp only at hr ⊢; rw [i2]; exact h7 f as r hr
        · dsimp only; rw [i2, e3]; omega
        · refine p1.trans (i3.settled.mono ?_)
          unfold holds
          dsimp only
          rw [i2, sumOf_push]
          simp only [heldBy]; omega
      · intro _ t2 i3
        dsimp only at i3
        exact (p1.trans (i3.settled.mono (u' := 0) (by unfold holds; omega))).lost
    · intro _ t h1
      have p1 : Settled (perEntry A) (holds A sz + itemCost A (.expr body free w fs msg off)) (300 * w + 1) s { s with entries := s.entries + w } := by
        refine ⟨?_, l1⟩
        rw [c1, Nat.mul_add]
        have := Nat.mul_le_mul_right w (perEntry_le (A := A))
        dsimp only; omega
      exact p1.then (h1.lost perEntry_le)
  | is a p facts caps bound msg off =>
    obtain ⟨hcaps, bnd, bnd', off0, s0, s0', fs, caps', hsc, hfs⟩ := hw
    dsimp only at hsc hfs
    subst hfs
    have key : ∀ {s1 : LoadSt FileSt}, s1.data = D → Later s s1 → Settled (perEntry A) (holds A sz + itemCost A (.is a p fs.back! caps bound msg off)) (holds A sz + itemCost A (.is a p fs.back! caps bound msg off)) s s1 → Exec (do
        let (ranges, e, _) ← sizePat env fs.back! caps off
        if sz.st.ops + fs.back!.ops + 1 > maxOps isTag then tooLarge env.unit off s!"more than {maxOps isTag} operations for one value"
        let B ← buildPat env p ranges
        if B.checks.foldl (fun n ch => n + ch.ops) caps.size > fs.back!.ops then
          throw { code := .outOfFuel, reason := "operations of a match", unit := env.unit, off }
        let st := { sz.st with ops := sz.st.ops + fs.back!.ops + 1 }
        let (vs, st) := st.addCaps (some a) ((List.range caps.size).map fun i => capIv (ranges.getD i none)) #[]
        let own := (caps.zip vs).mapIdx fun i (c, v) => (B.caps[i]!, c.range.isSome, v)
        let (checks, st) ← useChecks (some a) env.unit off B.checks.toList st #[]
        let out := sz.out.push (.is sz.slots[a]! B bound checks own msg)
        return { unfit := sz.unfit <|> e, st, slots := sz.slots ++ vs, calls := sz.calls, out } : RM SizeSt) s1 (SizedTo D A sz (.is a p fs.back! caps bound msg off) s)
          fun _ t => Lost (perEntry A) (holds A sz + itemCost A (.is a p fs.back! caps bound msg off)) s t := by
      intro s1 hs1 l1 p1
      generalize hcr : holds A sz + itemCost A (.is a p fs.back! caps bound msg off) = cr at p1 ⊢
      refine Exec.bind (((sizePat_gains env fs.back! hcaps off s1 (by rw [hs1]; exact hf) (by rw [hs1]; exact hn)).known).mono ?_ fun _ _ g => p1.then ((g.lost perEntry_le).mono (Nat.zero_le _)))
      rintro ⟨ranges, e, k⟩ t1 ⟨⟨_, g1, g2, g3, g4⟩, h1⟩
      have d1 : t1.data = D := (sizePat_data h1).1.trans hs1
      have g5 := sizePat_charges h1
      -- The charge pays for itself, for the automaton and for the conditions of the named patterns.
      have p2 : Settled (perEntry A) cr (cr + 4 * fs.back!.pairs + (2 + 2 * A) * (1000 * fs.back!.condEntries)) s1 t1 := by
        refine ⟨?_, g4⟩
        rw [d1, hs1] at g1 ⊢
        obtain ⟨d, e⟩ : ∃ d, charged t1 = charged s1 + d := ⟨charged t1 - charged s1, by omega⟩
        have g6 : perEntry A * d = 1000 * d + 1000 * d + (2 + 2 * A) * (1000 * d) := by
          unfold perEntry
          rw [show 4 + 2 * A = 1 + 1 + (2 + 2 * A) by omega, Nat.mul_add 1000, Nat.add_mul, Nat.mul_assoc 1000 (2 + 2 * A), Nat.mul_left_comm 1000]; omega
        have g7 : (2 + 2 * A) * (1000 * fs.back!.condEntries) ≤ (2 + 2 * A) * (1000 * d) := Nat.mul_le_mul_left _ (by omega)
        have g8 : 1000 * charged t1 = 1000 * charged s1 + 1000 * d := by rw [e]; omega
        rw [e, Nat.mul_add, g6]
        unfold charged at g8 ⊢; omega
      have p3 := p1.trans p2
      have l3 := l1.trans g4
      dsimp only
      refine Exec.ite (fun _ => Exec.bind (Exec.throw p3.lost)) fun hops => ?_
      refine Exec.bind (((buildPat_costs env p ranges 0 t1 (n := n) (by rw [d1]; exact hf) (by rw [d1]; exact hn)).known).mono ?_ fun _ _ g => p3.then ((g.lost perEntry_le).mono (by rw [← hcr]; simp only [itemCost]; omega)))
      rintro B t2 ⟨⟨_, h2⟩, h3⟩
      have d2 : t2.data = D := (buildPat_data h3).trans d1
      have hcr2 : cr = holds A sz + 3 + (1 + A) * 96 + 2 * p.weight := by rw [← hcr]; simp only [itemCost]; omega
      have p4 : Settled (perEntry A) cr (holds A sz + 3 + (1 + A) * 96 + (4 * fs.back!.pairs + (2 + 2 * A) * (1000 * fs.back!.condEntries))) s t2 :=
        p3.trans ((h2.settled perEntry_le (holds A sz + 3 + (1 + A) * 96 + (4 * fs.back!.pairs + (2 + 2 * A) * (1000 * fs.back!.condEntries)))).mono (by omega))
      have l4 := l3.trans h2.later
      refine Exec.ite (fun _ => Exec.bind (Exec.throw p4.lost)) fun hck => ?_
      generalize ha : CSt.addCaps (some a) ((List.range caps.size).map fun i => capIv (ranges.getD i none)) { sz.st with ops := sz.st.ops + fs.back!.ops + 1 } #[] = x
      obtain ⟨vs, c1⟩ := x
      dsimp only
      have hst : StOk { sz.st with ops := sz.st.ops + fs.back!.ops + 1 } := ⟨h.st.keyed, h.st.size, h.st.caps⟩
      obtain ⟨a1, a2, a3, a4, _, a6, _, _⟩ := addCaps_runs _ hst ha
      simp only [List.length_map, List.length_range, Array.size_empty, Nat.zero_add] at a2 a3 a4 a6
      have hb := sizePat_charged h1
      simp only [entryWeight, loadBudget] at hb
      obtain ⟨ws, w1, w2⟩ := buildPat_fits hE hsc (by omega) h3
      rw [← Array.foldl_toList, opsFold] at hck
      have hsum : caps.size + (B.checks.toList.map PCheck.ops).sum ≤ 96 := by have := maxOps_le isTag; omega
      have hch := l4.charged
      have hsz1 : c1.P.vals.size + ((B.checks.toList.map PCheck.ops).sum + 2 * ws.sum) + 2000 * charged s ≤ sz.st.P.vals.size + 96 + 2000 * charged t2 := by
        have := h2.later.charged; have := l1.charged; omega
      have m1 : A * unfound c1.P c1.seen ≤ A * unfound sz.st.P sz.st.seen + A * caps.size := by
        rw [← Nat.mul_add, a2]
        have := unfound_grow (P := sz.st.P) (P' := c1.P) sz.st.seen (by omega)
        exact Nat.mul_le_mul_left _ (by omega)
      have m2 : (1 + A) * caps.size + (1 + A) * (B.checks.toList.map PCheck.ops).sum ≤ (1 + A) * 96 := by rw [← Nat.mul_add]; exact Nat.mul_le_mul_left _ hsum
      have m3 : (1 + A) * caps.size = caps.size + A * caps.size := by rw [Nat.add_mul, Nat.one_mul]
      have m4 : (2 + 2 * A) * ws.sum ≤ (2 + 2 * A) * (1000 * fs.back!.condEntries) := Nat.mul_le_mul_left _ w2
      have m5 : autoCost B ≤ 4 * fs.back!.pairs + 1 := by
        obtain ⟨_, q1, _, q2, _⟩ := use_counts hO hsc h1 h3
        have q3 : B.core.sets.length ≤ fs.back!.positions := by omega
        unfold autoCost PFacts.pairs
        have := Nat.mul_le_mul q3 (show B.core.sets.length + 0 ≤ fs.back!.positions + fs.back!.runs by omega)
        omega
      refine Exec.bind ((useChecks_runs (A := A) (some a) env.unit off B.checks.toList w1 a1 d2 (small (t := t2) (l4.cost hc) (by omega))).mono ?_ ?_)
      · rintro ⟨checks, c2⟩ t3 ⟨b1, b2, b3, b4⟩
        dsimp only at b1 b2 b3 b4 ⊢
        have e2 : t3.data = t2.data := by obtain ⟨_, j, _⟩ := b4; exact j.data
        have e3 : charged t3 = charged t2 := by obtain ⟨_, j, _⟩ := b4; unfold charged; rw [j.entries, j.pairs]
        refine Exec.pure ⟨e2.trans d2, ⟨b1, fun x hx => ?_, fun f as r hr => ?_⟩, by simp only [Array.size_append, a4, capCount], by dsimp only; omega, ?_⟩
        · dsimp only at hx ⊢
          rcases Array.mem_append.mp hx with hx | hx
          · have := h.slots x hx; omega
          · obtain ⟨j, hj, rfl⟩ := Array.mem_iff_getElem.mp hx
            have := a6 j (by omega)
            rw [getElem!_pos vs j hj] at this
            omega
        · obtain ⟨q1, q2⟩ := h.calls f as r hr
          exact ⟨fun x hx => by have := q1 x hx; dsimp only; omega, by dsimp only; omega⟩
        · rw [hcr]
          refine p4.trans (b4.settled.mono ?_)
          unfold holds
          dsimp only
          rw [sumOf_push]
          simp only [heldBy]; omega
      · intro _ t3 b4
        exact (p4.trans (b4.settled.mono (u' := 0) (by unfold holds; omega))).lost
    unfold sizeItem
    dsimp only
    split
    · refine Exec.charge (fun _ _ => (Settled.refl (Nat.zero_le _)).lost) fun hb => key hs (.charge hb) ⟨?_, .charge hb⟩
      have : perEntry A * charged s ≤ perEntry A * charged { s with entries := s.entries + 1 } := Nat.mul_le_mul_left _ (Later.charge hb).charged
      dsimp only; omega
    · exact key hs (.refl s) (.refl (Nat.le_refl _))

end

end Haus.Compiled
