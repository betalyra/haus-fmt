import Haus.Compiled.Proofs.PatternTree
import Haus.Compiled.Proofs.Renaming
import Haus.Compiled.Proofs.Patterns
import Haus.Compiled.Proofs.DefWork

/-!
# The conditions of a named pattern, used (rules.md §7.2, §7.3)

A use of a named pattern compiles the pattern's conditions again, into the
program of its clause, and charges nothing for that: the pattern's
`condEntries`, which the use has been charged, pay. `CheckFits D ch w`: the
conditions of the check `ch` were compiled once, for the pattern itself, in
`w` steps; so every use takes `w` steps for them (`valueLoop_same`).
`loadPat_fits`: these steps are at most 1000 for each of the pattern's
`condEntries`. `useChecks_runs`: what the checks of a use take, the operations
found for them included. A value that no condition needed yet holds `A` steps
(`unfound`), for the one time it is found.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-! ## The state of a clause's program -/

structure StOk (c : CSt) : Prop where
  keyed : Keyed c.P
  size : c.seen.size ≤ c.P.vals.size
  caps : ∀ (v i : Nat), v < c.P.vals.size → c.P.vals[v]!.key = .cap i → i < c.caps

/-- The values that no condition so far has found. -/
def unfound (P : Prog) (seen : Array Bool) : Nat := total (fun v => if seen[v]! then 0 else 1) P.vals.size 0

theorem unfound_grow {P P' : Prog} (seen : Array Bool) (h : P.vals.size ≤ P'.vals.size) : unfound P' seen ≤ unfound P seen + (P'.vals.size - P.vals.size) := by
  obtain ⟨k, hk⟩ : ∃ k, P'.vals.size = P.vals.size + k := ⟨P'.vals.size - P.vals.size, by omega⟩
  unfold unfound
  rw [hk, total_add]
  have := total_le (f := fun v => if seen[v]! then 0 else 1) (g := fun _ => 1) k (0 + P.vals.size) fun u _ _ => by split <;> omega
  rw [total_const] at this; omega

theorem unfound_le (P : Prog) (seen : Array Bool) : unfound P seen ≤ P.vals.size := by
  have := total_le (f := fun v => if seen[v]! then 0 else 1) (g := fun _ => 1) P.vals.size 0 fun u _ _ => by split <;> omega
  rw [total_const] at this; unfold unfound; omega

theorem default_noOp (P : Prog) {v : Nat} (h : P.vals.size ≤ v) (o : Op) : P.vals[v]!.key ≠ .op o := by
  rw [getElem!_neg _ v (by omega)]; exact fun h => by cases h

/-- `t` is `s` after `k` steps, which `cr` and what the values found held pay; `u` is what the others hold still. -/
def Uses (cr u : Nat) (s t : LoadSt FileSt) : Prop := ∃ k, Took k s t ∧ k + u ≤ cr

theorem Uses.refl {cr u : Nat} (s : LoadSt FileSt) (h : u ≤ cr) : Uses cr u s s := ⟨0, .refl _ _, by omega⟩
theorem Uses.trans {cr u v : Nat} {s t r : LoadSt FileSt} (h : Uses cr u s t) (h' : Uses u v t r) : Uses cr v s r := by
  obtain ⟨k, h1, h2⟩ := h; obtain ⟨m, h3, h4⟩ := h'
  exact ⟨k + m, h1.trans h3, by omega⟩
theorem Uses.mono {cr cr' u u' : Nat} {s t : LoadSt FileSt} (h : Uses cr u s t) (h1 : cr + u' ≤ cr' + u) : Uses cr' u' s t := by
  obtain ⟨k, h2, h3⟩ := h; exact ⟨k, h2, by omega⟩

/-- **What a condition needs**: the values found for it pay. -/
theorem root_runs {c : CSt} (h : StOk c) (r : Nat) {A : Nat} (hA : 4 + lookupSteps c.P.vals.size ≤ A) (s : LoadSt FileSt) :
    Exec (c.root r) s (fun a t => StOk a.2 ∧ a.2.P = c.P ∧ Uses (1 + A * unfound c.P c.seen) (A * unfound a.2.P a.2.seen) s t) fun _ t => Uses (1 + A * unfound c.P c.seen) 0 s t := by
  unfold CSt.root
  obtain ⟨g1, g2⟩ := growSeen_ok c.seen c.P.vals.size h.size
  have e1 : notSeen (growSeen c.seen c.P.vals.size) = unfound c.P c.seen := by
    unfold notSeen unfound; rw [g1]; simp only [g2]
  refine Exec.bind ((segment_runs c.P (growSeen c.seen c.P.vals.size) r s fun v hv o => default_noOp c.P (by rw [g1] at hv; exact hv) o).mono ?_ ?_)
  · rintro ⟨found, seen⟩ t ⟨h1, h2, h3⟩
    dsimp only at h1 h2 h3
    rw [g1] at h2
    have e2 : notSeen seen = unfound c.P seen := by unfold notSeen unfound; rw [h2]
    rw [e1, e2] at h3
    refine Exec.pure ⟨⟨h.keyed, Nat.le_of_eq h2, h.caps⟩, rfl, _, h1, ?_⟩
    dsimp only
    have h4 : found.size * (4 + lookupSteps found.size) ≤ A * found.size := by
      rw [Nat.mul_comm A]
      refine Nat.mul_le_mul_left _ (Nat.le_trans (Nat.add_le_add_left (lookupSteps_mono ?_) 4) hA)
      have := unfound_le c.P c.seen; omega
    rw [← h3, Nat.mul_add A]; omega
  · intro _ t h1
    rw [e1] at h1
    refine ⟨_, h1, ?_⟩
    have := Nat.mul_le_mul_right (unfound c.P c.seen) (show 4 ≤ A by omega)
    omega

/-! ## A program that grows -/

theorem add_grows {P P' : Prog} {v : VInfo} {r : Nat} (h : P.add v = (r, P')) : P.vals.size ≤ P'.vals.size ∧ P'.vals.size ≤ P.vals.size + 1 := by
  rcases add_cases h with ⟨_, rfl⟩ | ⟨_, _, rfl⟩
  · omega
  · simp

theorem op_grows {sets : Array PSet} {P P' : Prog} {o : Op} {r : Nat} (h : P.op sets o = (r, P')) : P.vals.size ≤ P'.vals.size ∧ P'.vals.size ≤ P.vals.size + 1 := by
  obtain ⟨P0, v, h1, _, _, h2⟩ := op_add h
  rw [← h1.1]; exact add_grows h2

theorem num_grows {P P' : Prog} {d : Dec} {f : Bool} {r : Nat} (h : P.num d f = (r, P')) : P.vals.size ≤ P'.vals.size ∧ P'.vals.size ≤ P.vals.size + 1 := by
  obtain ⟨P0, v, h1, _, _, h2⟩ := num_add h
  rw [← h1.1]; exact add_grows h2

theorem nodeValue_grows (sets : Array PSet) (strs : Array (String × Nat)) (P : Prog) (slots vals : Array Nat) (f : Bool) (n : RNode) :
    P.vals.size ≤ (nodeValue sets strs P slots vals f n).2.vals.size ∧ (nodeValue sets strs P slots vals f n).2.vals.size ≤ P.vals.size + 2 := by
  have op : ∀ (P : Prog) (o : Op), P.vals.size ≤ (P.op sets o).2.vals.size ∧ (P.op sets o).2.vals.size ≤ P.vals.size + 1 := fun P o => op_grows (r := (P.op sets o).1) rfl
  cases n with
  | num d => have := num_grows (P := P) (d := d) (f := f) (r := (P.num d f).1) rfl; exact ⟨this.1, Nat.le_succ_of_le this.2⟩
  | str id => have := add_grows (P := P) (r := (P.str id strs[id]!).1) (P' := (P.str id strs[id]!).2) rfl; exact ⟨this.1, Nat.le_succ_of_le this.2⟩
  | slot | name | paren | call => exact ⟨Nat.le_refl _, Nat.le_add_right _ _⟩
  | dflt i d id =>
    have h1 : P.vals.size ≤ (litValue strs P id d).2.vals.size ∧ (litValue strs P id d).2.vals.size ≤ P.vals.size + 1 := by
      cases d with
      | num d => exact num_grows (r := (P.num d false).1) rfl
      | str s => exact add_grows (r := (P.str id (strs[id]?.getD default)).1) rfl
    have h2 := op (litValue strs P id d).2 (.dflt slots[i]! (litValue strs P id d).1)
    exact ⟨Nat.le_trans h1.1 h2.1, Nat.le_trans h2.2 (Nat.succ_le_succ h1.2)⟩
  | set a ls s =>
    have := op (P.checkSet vals[a]! sets[s]?) (.set vals[a]! s ls.size)
    rw [(checkSet_same P vals[a]! sets[s]?).1] at this
    exact ⟨this.1, Nat.le_succ_of_le this.2⟩
  | _ => have := op P; exact ⟨(this _).1, Nat.le_succ_of_le (this _).2⟩

/-- Compiling makes at most two values in each step, and takes one step at least. -/
theorem valueLoop_grows (u o : Nat) (c : Bool) : ∀ (m : Nat) (frs : List VFrame) (P : Prog) (calls : Calls) (s : LoadSt FileSt),
    Exec (valueLoop u o c m frs P calls) s (fun a t => s.work + 1 ≤ t.work ∧ P.vals.size ≤ a.2.1.vals.size ∧ a.2.1.vals.size + 2 * s.work ≤ P.vals.size + 2 * t.work) fun _ _ => True
  | 0, _, _, _, _ => by unfold valueLoop; exact Exec.throw trivial
  | _ + 1, [], _, _, _ => by unfold valueLoop; exact Exec.throw trivial
  | m + 1, fr :: rest, P, calls, s => by
    unfold valueLoop
    refine Exec.ticked ?_
    have go : ∀ {frs calls P'} {t : LoadSt FileSt}, s.work + 1 ≤ t.work → P.vals.size ≤ P'.vals.size → P'.vals.size ≤ P.vals.size + 2 →
        Exec (valueLoop u o c m frs P' calls) t (fun a t => s.work + 1 ≤ t.work ∧ P.vals.size ≤ a.2.1.vals.size ∧ a.2.1.vals.size + 2 * s.work ≤ P.vals.size + 2 * t.work) fun _ _ => True :=
      fun h1 h2 h3 => (valueLoop_grows u o c m _ _ _ _).mono (fun _ _ g => ⟨by omega, by omega, by omega⟩) fun _ _ _ => trivial
    split
    · refine Exec.get ?_
      dsimp only
      split
      · refine Exec.ticked ?_
        split
        · exact go (by dsimp only; omega) (Nat.le_refl _) (by omega)
        · cases c with
          | false => exact go (by dsimp only; omega) (Nat.le_refl _) (by omega)
          | true => exact Exec.charge (fun _ _ => trivial) fun _ => go (by dsimp only; omega) (Nat.le_refl _) (by omega)
      · exact go (Nat.le_refl _) (nodeValue_grows _ _ _ _ _ _ _).1 (nodeValue_grows _ _ _ _ _ _ _).2
    · dsimp only
      split
      · exact Exec.pure ⟨Nat.le_refl _, Nat.le_refl _, by dsimp only; omega⟩
      · exact go (Nat.le_refl _) (Nat.le_refl _) (by omega)

/-! ## Conditions compiled once -/

/-- The conditions of a named pattern, compiled one after the other for the pattern itself, took `w` steps. -/
inductive CondsRun (D : FileSt) (slots : Array Nat) : List PCond → Prog → Calls → Nat → Prop
  | nil {P : Prog} {calls : Calls} : CondsRun D slots [] P calls 0
  | cons {pc : PCond} {pcs : List PCond} {P : Prog} {calls : Calls} {u o w : Nat} {a : Nat × Prog × Calls} {s t : LoadSt FileSt} :
      s.data = D → (∃ nf, BodyWF D nf slots.size pc.body) → valueOf P calls pc.body pc.free slots u o true s = .ok a t → CondsRun D slots pcs a.2.1 a.2.2 w →
      CondsRun D slots (pc :: pcs) P calls (t.work - s.work + w)

/-- A program that holds `n` captures and nothing else. -/
structure CapsProg (P : Prog) (slots : Array Nat) (n : Nat) : Prop where
  keyed : Keyed P
  size : P.vals.size = n
  slots : slots.size = n ∧ ∀ i, i < n → slots[i]! = i
  keys : ∀ i, i < n → (∃ j, P.vals[i]!.key = .cap j) ∧ P.vals[i]!.u64 = false

/-- The check `ch` of a named pattern: its conditions were compiled once in `w` steps. -/
def CheckFits (D : FileSt) : PCheck → Nat → Prop
  | .range _ _ _, _ => True
  | .conds _ caps conds, w => ∃ D0 P0 slots, FileOk D0 ∧ FileLe D0 D ∧ CapsProg P0 slots caps.size ∧ CondsRun D0 slots conds.toList P0 {} w

theorem CheckFits.move {D D' : FileSt} (hl : FileLe D D') {ch : PCheck} {w : Nat} (h : CheckFits D ch w) : CheckFits D' ch w := by
  cases ch with
  | range => trivial
  | conds t caps conds => obtain ⟨D0, P0, slots, h1, h2, h3⟩ := h; exact ⟨D0, P0, slots, h1, h2.trans hl, h3⟩

theorem CheckFits.shift {D : FileSt} {ch : PCheck} {w : Nat} (n : Nat) (h : CheckFits D ch w) : CheckFits D (ch.shift n) w := by
  cases ch with
  | range => trivial
  | conds t caps conds =>
    obtain ⟨D0, P0, slots, h1, h2, h3, h4⟩ := h
    exact ⟨D0, P0, slots, h1, h2, by simpa using h3, h4⟩

/-- **Compiled again** (`useConds`): the same steps, and for each value made and each condition what finding it takes. -/
theorem useConds_runs {D0 D : FileSt} (hD : FileOk D0) (hl : FileLe D0 D) {A : Nat} (u o : Nat) {slots0 slots : Array Nat} : ∀ (pcs : List PCond) {P0 : Prog} {calls0 calls : Calls} {w : Nat} {c : CSt} {φ : Nat → Nat}
    {roots : Array (Root × Option String)} {s : LoadSt FileSt}, CondsRun D0 slots0 pcs P0 calls0 w → Both P0 c.P φ → SameCalls P0 φ calls0 calls → MapOf P0 φ slots0 slots → StOk c → s.data = D →
    4 + lookupSteps (c.P.vals.size + 2 * w) ≤ A →
    Exec (useConds slots u o pcs c calls roots) s
      (fun a t => StOk a.2 ∧ a.2.P.vals.size ≤ c.P.vals.size + 2 * w ∧ c.P.vals.size ≤ a.2.P.vals.size ∧ Uses (A * unfound c.P c.seen + (2 + 2 * A) * w) (A * unfound a.2.P a.2.seen) s t)
      fun _ t => Uses (A * unfound c.P c.seen + (2 + 2 * A) * w) 0 s t
  | [], P0, calls0, calls, w, c, φ, roots, s, h, hB, hC, hS, hc, hs, hA => by
    cases h
    unfold useConds
    exact Exec.pure ⟨hc, Nat.le_add_right _ _, Nat.le_refl _, .refl _ (Nat.le_add_right _ _)⟩
  | pc :: pcs, P0, calls0, calls, w, c, φ, roots, s, h, hB, hC, hS, hc, hs, hA => by
    cases h with
    | @cons _ _ _ _ u0 o0 w1 a s0 t0 k1 k2 k3 k4 =>
    unfold useConds
    dsimp only
    have hw0 := (valueLoop_grows u0 o0 true _ _ _ _ s0).ok k3
    have fr : SameFrames D0 P0 φ [{ call := none, body := pc.body, free := pc.free, slots := slots0 }] [{ call := none, body := pc.body, free := pc.free, slots }] :=
      .cons ⟨rfl, rfl, rfl, hS, ⟨by simp, by simp⟩, k2, .inl ⟨rfl, rfl⟩⟩ .nil
    have run := valueLoop_same hD hl u0 o0 u o true _ (s' := s) k1 hs hB hC fr k3
    refine Exec.bind ((run.and (valueLoop_grows u o false _ _ _ _ s)).known.mono ?_ fun _ _ h => h.1.elim)
    rintro ⟨r, P, calls'⟩ t1 ⟨⟨⟨h1, φ', h2, h3, h4, h5⟩, h6, h7, h8⟩, hr⟩
    dsimp only at h2 h3 h7 h8 ⊢
    have hnc := valueLoop_caps _ hr
    generalize hW : t0.work - s0.work = W at h4 h5 hA ⊢
    have e4 := h4.data
    have hc1 : StOk { P, caps := c.caps, seen := c.seen, ops := c.ops, steps := c.steps } :=
      ⟨h2.both.right, Nat.le_trans hc.size h7, fun v i hv hk => by obtain ⟨g1, g2⟩ := hnc v i hv hk; exact hc.caps v i g1 g2⟩
    have hA1 : 4 + lookupSteps P.vals.size ≤ A := Nat.le_trans (Nat.add_le_add_left (lookupSteps_mono (by omega)) 4) hA
    have g1 := unfound_grow c.seen h7
    have g2 : A * unfound P c.seen ≤ A * unfound c.P c.seen + 2 * (A * W) := by
      have := Nat.mul_le_mul_left A (show unfound P c.seen ≤ unfound c.P c.seen + 2 * W by omega)
      rw [Nat.mul_add, Nat.mul_left_comm] at this; exact this
    have g3 : (2 + 2 * A) * (W + w1) = 2 * W + 2 * (A * W) + (2 + 2 * A) * w1 := by
      rw [Nat.mul_add, Nat.add_mul 2 (2 * A) W, Nat.mul_assoc 2 A W]
    have p1 : Uses (A * unfound c.P c.seen + (2 + 2 * A) * (W + w1)) (1 + A * unfound P c.seen + (2 + 2 * A) * w1) s t1 := ⟨W, h4, by omega⟩
    refine Exec.bind ((root_runs hc1 r hA1 t1).mono ?_ ?_)
    · rintro ⟨root, c2⟩ t2 ⟨i1, i2, i3⟩
      dsimp only at i1 i2 i3 ⊢
      rw [i2] at i3
      have e5 : t2.data = t1.data := by obtain ⟨_, j, _⟩ := i3; exact j.data
      have p2 := p1.trans (i3.mono (cr' := 1 + A * unfound P c.seen + (2 + 2 * A) * w1) (u' := A * unfound P c2.seen + (2 + 2 * A) * w1) (by omega))
      refine (useConds_runs (A := A) hD hl u o pcs k4 (c := c2) (φ := φ') (by rw [i2]; exact h2.both) h3 (hS.grow h2) i1 (e5.trans (e4.trans hs)) ?_).mono ?_ ?_
      · rw [i2]; exact Nat.le_trans (Nat.add_le_add_left (lookupSteps_mono (by omega)) 4) hA
      · rintro ⟨roots', c3⟩ t3 ⟨j1, j2, j3, j4⟩
        dsimp only at j1 j2 j3 j4 ⊢
        rw [i2] at j2 j3 j4
        exact ⟨j1, by omega, Nat.le_trans h7 j3, p2.trans j4⟩
      · intro _ t3 j4
        rw [i2] at j4
        exact p2.trans j4
    · intro _ t2 i3
      dsimp only at i3
      exact p1.trans (i3.mono (by omega))

/-! ## New captures -/

theorem addCaps_runs {origin : Option Nat} : ∀ (ivs : List (Option Iv)) {c c' : CSt} {vs vs' : Array Nat}, StOk c → c.addCaps origin ivs vs = (vs', c') →
    StOk c' ∧ c'.seen = c.seen ∧ c'.P.vals.size = c.P.vals.size + ivs.length ∧ vs'.size = vs.size + ivs.length ∧ (∀ i, i < vs.size → vs'[i]! = vs[i]!) ∧
      (∀ j, j < ivs.length → vs'[vs.size + j]! = c.P.vals.size + j) ∧ (∀ v, v < c.P.vals.size → c'.P.vals[v]! = c.P.vals[v]!) ∧
      ∀ j, j < ivs.length → (∃ i, c'.P.vals[c.P.vals.size + j]!.key = .cap i) ∧ c'.P.vals[c.P.vals.size + j]!.u64 = false
  | [], c, c', vs, vs', h, hc => by
    cases hc
    exact ⟨h, rfl, rfl, rfl, fun _ _ => rfl, fun j hj => absurd hj (Nat.not_lt_zero _), fun _ _ => rfl, fun j hj => absurd hj (Nat.not_lt_zero _)⟩
  | iv :: ivs, c, c', vs, vs', h, hc => by
    unfold CSt.addCaps CSt.cap at hc
    dsimp only at hc
    generalize ha : c.P.add { key := .cap c.caps, iv, origin := if iv.isSome then none else origin } = x at hc
    obtain ⟨v1, P1⟩ := x
    dsimp only at hc
    have hnew : c.P.ids[Key.cap c.caps]? = none := by
      cases hi : c.P.ids[Key.cap c.caps]? with
      | none => rfl
      | some i =>
        obtain ⟨w, h1, h2⟩ := (h.keyed.ids _ _).mp hi
        have := h.caps i c.caps (lt_of_getElem? h1) (by rw [getElem!_of_getElem? h1]; exact h2)
        omega
    rcases add_cases ha with ⟨a1, _⟩ | ⟨_, rfl, rfl⟩
    · rw [hnew] at a1; cases a1
    have h1 : StOk { P := { c.P with ids := c.P.ids.insert (.cap c.caps) c.P.vals.size, vals := c.P.vals.push { key := .cap c.caps, iv, origin := if iv.isSome then none else origin } }, caps := c.caps + 1, seen := c.seen, ops := c.ops, steps := c.steps } := by
      refine ⟨h.keyed.push hnew (fun o ho => by cases ho) (fun hu => by cases hu), by have := h.size; simp; omega, fun v i hv hk => ?_⟩
      dsimp only at hv hk ⊢
      by_cases hv' : v < c.P.vals.size
      · rw [getElem!_push_lt hv'] at hk; have := h.caps v i hv' hk; omega
      · have : v = c.P.vals.size := by simp at hv; omega
        subst this; rw [getElem!_push_eq] at hk; cases hk; omega
    obtain ⟨k1, k2, k3, k4, k5, k6, k7, k8⟩ := addCaps_runs ivs h1 hc
    dsimp only at k1 k2 k3 k4 k5 k6 k7 k8
    simp only [Array.size_push] at k3 k4 k5 k6 k7 k8
    have at0 : c'.P.vals[c.P.vals.size]! = { key := .cap c.caps, iv, origin := if iv.isSome then none else origin } := by rw [k7 _ (by omega), getElem!_push_eq]
    refine ⟨k1, k2, by rw [k3, List.length_cons]; omega, by rw [k4, List.length_cons]; omega, fun i hi => by rw [k5 i (by omega), getElem!_push_lt hi], fun j hj => ?_, fun v hv => by rw [k7 v (by omega), getElem!_push_lt hv], fun j hj => ?_⟩
    · cases j with
      | zero => rw [Nat.add_zero, k5 _ (by omega), getElem!_push_eq]; rfl
      | succ j => rw [show vs.size + (j + 1) = vs.size + 1 + j by omega, k6 j (by simpa using hj)]; omega
    · cases j with
      | zero => rw [Nat.add_zero, at0]; exact ⟨⟨_, rfl⟩, rfl⟩
      | succ j => rw [show c.P.vals.size + (j + 1) = c.P.vals.size + 1 + j by omega]; exact k8 j (by simpa using hj)

/-! ## The checks of a use -/

/-- The checks of a pattern, compiled once in the steps `ws`. -/
abbrev AllFit (D : FileSt) (chs : List PCheck) (ws : List Nat) : Prop := Alike (CheckFits D) chs ws

/-- **The checks of a use** (`useChecks`): `1 + A` steps for each of their operations, and `2 + 2 A` for each step that their conditions took once. -/
theorem useChecks_runs {D : FileSt} {A : Nat} (origin : Option Nat) (u o : Nat) : ∀ (chs : List PCheck) {ws : List Nat} {c : CSt} {out : Array UCheck} {s : LoadSt FileSt}, AllFit D chs ws → StOk c → s.data = D →
    4 + lookupSteps (c.P.vals.size + ((chs.map PCheck.ops).sum + 2 * ws.sum)) ≤ A →
    Exec (useChecks origin u o chs c out) s
      (fun a t => StOk a.2 ∧ c.P.vals.size ≤ a.2.P.vals.size ∧ a.2.P.vals.size ≤ c.P.vals.size + ((chs.map PCheck.ops).sum + 2 * ws.sum) ∧
        Uses (A * unfound c.P c.seen + (1 + A) * (chs.map PCheck.ops).sum + (2 + 2 * A) * ws.sum) (A * unfound a.2.P a.2.seen) s t)
      fun _ t => Uses (A * unfound c.P c.seen + (1 + A) * (chs.map PCheck.ops).sum + (2 + 2 * A) * ws.sum) 0 s t
  | [], ws, c, out, s, h, hc, hs, hA => by
    cases h
    unfold useChecks
    exact Exec.pure ⟨hc, Nat.le_refl _, by simp, .refl _ (by simp)⟩
  | .range tg lo hi :: chs, ws, c, out, s, h, hc, hs, hA => by
    cases h with
    | @cons _ w _ ws h1 h2 =>
    have e : ((PCheck.range tg lo hi :: chs).map PCheck.ops).sum = 1 + (chs.map PCheck.ops).sum := by simp [PCheck.ops]
    have e2 : (w :: ws).sum = w + ws.sum := by simp
    rw [e, e2] at hA ⊢
    have m1 : (1 + A) * (1 + (chs.map PCheck.ops).sum) = 1 + A + (1 + A) * (chs.map PCheck.ops).sum := by rw [Nat.mul_add, Nat.mul_one]
    have m2 : (2 + 2 * A) * (w + ws.sum) = (2 + 2 * A) * w + (2 + 2 * A) * ws.sum := Nat.mul_add _ _ _
    unfold useChecks
    refine Exec.tick fun t ht => ?_
    have p : Uses (A * unfound c.P c.seen + (1 + A) * (1 + (chs.map PCheck.ops).sum) + (2 + 2 * A) * (w + ws.sum)) (A * unfound c.P c.seen + (1 + A) * (chs.map PCheck.ops).sum + (2 + 2 * A) * ws.sum) s t := ⟨1, ht, by omega⟩
    refine (useChecks_runs (A := A) origin u o chs h2 hc (ht.data.trans hs) (Nat.le_trans (Nat.add_le_add_left (lookupSteps_mono (by omega)) 4) hA)).mono ?_ fun _ _ g => p.trans g
    rintro a v ⟨g1, g2, g3, g4⟩
    exact ⟨g1, g2, by omega, p.trans g4⟩
  | .conds tg caps conds :: chs, ws, c, out, s, h, hc, hs, hA => by
    cases h with
    | @cons _ w _ ws h1 h2 =>
    obtain ⟨D0, P0, slots0, f1, f2, f3, f4⟩ := h1
    have e : ((PCheck.conds tg caps conds :: chs).map PCheck.ops).sum = 1 + caps.size + (chs.map PCheck.ops).sum := by simp [PCheck.ops]
    have e2 : (w :: ws).sum = w + ws.sum := by simp
    rw [e, e2] at hA ⊢
    have m1 : (1 + A) * (1 + caps.size + (chs.map PCheck.ops).sum) = 1 + A + caps.size + A * caps.size + (1 + A) * (chs.map PCheck.ops).sum := by
      rw [Nat.mul_add, Nat.mul_add, Nat.mul_one, Nat.add_mul 1 A caps.size, Nat.one_mul]; omega
    have m2 : (2 + 2 * A) * (w + ws.sum) = (2 + 2 * A) * w + (2 + 2 * A) * ws.sum := Nat.mul_add _ _ _
    unfold useChecks
    refine Exec.tick fun t ht => ?_
    dsimp only
    generalize ha : c.addCaps origin (caps.toList.map (·.2)) #[] = x
    obtain ⟨slots, c1⟩ := x
    obtain ⟨a1, a2, a3, a4, _, a6, _, a8⟩ := addCaps_runs _ hc ha
    simp only [List.length_map, Array.length_toList, Array.size_empty, Nat.zero_add] at a3 a4 a6 a8
    dsimp only
    -- The captures of the pattern are the first values of its program; here they are the last ones.
    have hB : Both P0 c1.P (fun i => c.P.vals.size + i) := by
      refine ⟨f3.keyed, a1.keyed, fun v hv => ?_, fun v w _ _ h => by simpa using h, fun v hv => ?_, fun v hv => ?_⟩
      · rw [f3.size] at hv; omega
      · rw [f3.size] at hv
        obtain ⟨⟨j, h1⟩, _⟩ := f3.keys v hv
        rw [h1]; exact (a8 v hv).1
      · rw [f3.size] at hv
        rw [(f3.keys v hv).2, (a8 v hv).2]
    have hS : MapOf P0 (fun i => c.P.vals.size + i) slots0 slots := by
      obtain ⟨b1, b2⟩ := f3.slots
      refine ⟨Array.ext (by simp [a4, b1]) fun i h1 h2 => ?_, fun v hv => ?_⟩
      · have hi : i < caps.size := by omega
        have := a6 i hi
        have h3 := b2 i hi
        rw [getElem!_pos slots i h1] at this
        rw [getElem!_pos slots0 i (by omega)] at h3
        simp [this, h3]
      · obtain ⟨i, hi, rfl⟩ := Array.mem_iff_getElem.mp hv
        have h3 := b2 i (by omega)
        rw [getElem!_pos slots0 i hi] at h3
        rw [h3, f3.size]; omega
    have g1 : A * unfound c1.P c1.seen ≤ A * unfound c.P c.seen + A * caps.size := by
      rw [← Nat.mul_add, a2]
      have := unfound_grow (P := c.P) (P' := c1.P) c.seen (by omega)
      exact Nat.mul_le_mul_left _ (by omega)
    have p : Uses (A * unfound c.P c.seen + (1 + A) * (1 + caps.size + (chs.map PCheck.ops).sum) + (2 + 2 * A) * (w + ws.sum))
        (A * unfound c1.P c1.seen + (2 + 2 * A) * w + ((1 + A) * (chs.map PCheck.ops).sum + (2 + 2 * A) * ws.sum)) s t := ⟨1, ht, by omega⟩
    refine Exec.bind ((useConds_runs (A := A) f1 f2 u o conds.toList f4 hB (.empty _ _) hS a1 (ht.data.trans hs) (Nat.le_trans (Nat.add_le_add_left (lookupSteps_mono (by omega)) 4) hA)).mono ?_ ?_)
    · rintro ⟨roots, c2⟩ t2 ⟨b1, b2, b3, b4⟩
      dsimp only at b1 b2 b3 b4 ⊢
      have e5 : t2.data = t.data := by obtain ⟨_, j, _⟩ := b4; exact j.data
      have p2 := p.trans (b4.mono (cr' := A * unfound c1.P c1.seen + (2 + 2 * A) * w + ((1 + A) * (chs.map PCheck.ops).sum + (2 + 2 * A) * ws.sum)) (u' := A * unfound c2.P c2.seen + (1 + A) * (chs.map PCheck.ops).sum + (2 + 2 * A) * ws.sum) (by omega))
      refine (useChecks_runs (A := A) origin u o chs h2 b1 (e5.trans (ht.data.trans hs)) (Nat.le_trans (Nat.add_le_add_left (lookupSteps_mono (by omega)) 4) hA)).mono ?_ fun _ _ g => p2.trans g
      rintro a v ⟨g1, g2, g3, g4⟩
      exact ⟨g1, by omega, by omega, p2.trans g4⟩
    · intro _ t2 b4
      exact p.trans (b4.mono (by omega))

/-! ## A named pattern, for all its uses -/

/-- The checks of a named pattern took few steps for what a use of it is charged. -/
def PatFits (D : FileSt) (P : PDef) : Prop := ∃ ws, AllFit D P.checks.toList ws ∧ (P.facts.condEntries < 2 ^ 26 → ws.sum ≤ 1000 * P.facts.condEntries)
def EnvFits (D : FileSt) (pats : Array PDef) : Prop := ∀ (q : Nat) P, pats[q]? = some P → PatFits D P

theorem AllFit.move {D D' : FileSt} (hl : FileLe D D') {chs : List PCheck} {ws : List Nat} (h : AllFit D chs ws) : AllFit D' chs ws := h.imp fun _ _ h => h.move hl

theorem EnvFits.move {D D' : FileSt} (hl : FileLe D D') {pats : Array PDef} (h : EnvFits D pats) : EnvFits D' pats := fun q P hP => by
  obtain ⟨ws, h1, h2⟩ := h q P hP
  exact ⟨ws, h1.move hl, h2⟩

theorem AllFit.shift {D : FileSt} (n : Nat) {chs : List PCheck} {ws : List Nat} (h : AllFit D chs ws) : AllFit D (chs.map (·.shift n)) ws := by
  induction h with
  | nil => exact .nil
  | cons h _ ih => exact .cons (h.shift n) ih

/-- **The checks of a pattern that is built**: compiling their conditions took at most 1000 steps for each entry the pattern counts for them. -/
theorem buildPat_fits {D : FileSt} {env : Env} (hE : EnvFits D env.pats) {p : Pat} {bound bound' : Std.HashSet String} {off : Nat} {s s' t t' : LoadSt FileSt} {facts : Array PFacts} {caps : Array Cap}
    (h1 : scopePat env p bound off s = .ok (facts, caps, bound') s') (hf : facts.back!.condEntries < 2 ^ 26) {ranges : Array (Option (Int × Int))} {first : Nat} {B : Built} (h2 : buildPat env p ranges first t = .ok B t') :
    ∃ ws, AllFit D B.checks.toList ws ∧ ws.sum ≤ 1000 * facts.back!.condEntries := by
  have hsum := names_entries h1 hf
  have key : ∀ (ns : List PNode) (cores : Array Core) (next : Nat) (checks : Array PCheck) (caps : Array Nat) (ws : List Nat) (t : LoadSt FileSt), AllFit D checks.toList ws → (ns.map (nameEntries env)).sum < 2 ^ 26 →
      buildPat.go env ranges ns cores next checks caps t = .ok B t' → ∃ ws', AllFit D B.checks.toList ws' ∧ ws'.sum ≤ ws.sum + 1000 * (ns.map (nameEntries env)).sum := by
    intro ns
    induction ns with
    | nil => intro cores next checks caps ws t hc _ h; unfold buildPat.go at h; obtain ⟨rfl, _⟩ := pure_ok h; exact ⟨ws, hc, by simp⟩
    | cons n ns ih =>
      intro cores next checks caps ws t hc hlt h
      simp only [List.map_cons, List.sum_cons] at hlt ⊢
      unfold buildPat.go at h
      obtain ⟨_, t1, _, h2⟩ := bind_ok h
      obtain ⟨⟨a, b, c⟩, t2, h3, h4⟩ := bind_ok h2
      have step : ∃ ws', AllFit D b.toList ws' ∧ ws'.sum ≤ ws.sum + 1000 * nameEntries env n := by
        have same : b = checks → ∃ ws', AllFit D b.toList ws' ∧ ws'.sum ≤ ws.sum + 1000 * nameEntries env n := fun e => ⟨ws, e ▸ hc, Nat.le_add_right _ _⟩
        cases n with
        | lit s => obtain ⟨_, t3, _, h6⟩ := bind_ok h3; obtain ⟨h7, _⟩ := pure_ok h6; cases h7; exact same rfl
        | name n =>
          unfold buildNode at h3
          dsimp only at h3
          cases hx : env.find? n with
          | none => rw [hx] at h3; obtain ⟨h7, _⟩ := pure_ok h3; cases h7; exact same rfl
          | some x =>
            rw [hx] at h3
            cases x with
            | chars _ _ _ => obtain ⟨h7, _⟩ := pure_ok h3; cases h7; exact same rfl
            | pat q =>
              obtain ⟨_, t3, _, h6⟩ := bind_ok h3
              obtain ⟨h7, _⟩ := pure_ok h6
              cases h7
              have e : nameEntries env (.name n) = env.pats[q]!.facts.condEntries := by simp only [nameEntries, hx]
              have hq : PatFits D env.pats[q]! := by
                cases hp : env.pats[q]? with
                | none =>
                  rw [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, hp]
                  exact ⟨[], .nil, fun _ => Nat.zero_le _⟩
                | some P => rw [getElem!_of_getElem? hp]; exact hE q P hp
              obtain ⟨ws2, k1, k2⟩ := hq
              refine ⟨ws ++ ws2, ?_, ?_⟩
              · rw [Array.toList_append, Array.toList_map]; exact Alike.append hc (k1.shift _)
              · rw [List.sum_append_nat, e]; rw [e] at hlt; exact Nat.add_le_add_left (k2 (by omega)) _
        | cap x a r =>
          obtain ⟨h7, _⟩ := pure_ok h3
          simp only [Prod.mk.injEq] at h7
          obtain ⟨_, rfl, rfl⟩ := h7
          split
          · refine ⟨ws ++ [0], ?_, by simp⟩
            rw [Array.toList_push]; exact Alike.append hc (.cons trivial .nil)
          · exact ⟨ws, hc, Nat.le_add_right _ _⟩
        | _ => obtain ⟨h7, _⟩ := pure_ok h3; cases h7; exact same rfl
      obtain ⟨ws1, k1, k2⟩ := step
      obtain ⟨ws2, k3, k4⟩ := ih _ _ _ _ ws1 _ k1 (by omega) h4
      exact ⟨ws2, k3, by omega⟩
  unfold buildPat at h2
  obtain ⟨ws, k1, k2⟩ := key p.toList _ first #[] #[] [] t .nil (by omega) h2
  exact ⟨ws, k1, by simp only [List.sum_nil] at k2; omega⟩

/-- The conditions of a named pattern in the loop that charges and compiles them. -/
theorem condsLoop_run {D : FileSt} (hD : FnsFit D) {vs : Array Nat} {u o : Nat} {f : PCond × Nat → Prog × Calls → RM (ForInStep (Prog × Calls))}
    (hf : ∀ x b s r s', f x b s = .ok r s' → ∃ (a : Nat × Prog × Calls) (s1 : LoadSt FileSt) (c : Unit), charge x.2 u o s = .ok c s1 ∧ valueOf b.1 b.2 x.1.body x.1.free vs u o true s1 = .ok a s' ∧ r = .yield (a.2.1, a.2.2)) :
    ∀ (l : List (PCond × Nat)) (b b' : Prog × Calls) (s s' : LoadSt FileSt), s.data = D → (∀ x ∈ l, EndOk D.fns.size x.1.body x.2 ∧ ∃ nf, BodyWF D nf vs.size x.1.body) → (forIn l b f : RM (Prog × Calls)) s = .ok b' s' →
      ∃ w, CondsRun D vs (l.map (·.1)) b.1 b.2 w ∧ w + 1000 * s.entries ≤ 1000 * s'.entries
  | [], b, b', s, s', _, _, h => by
    rw [List.forIn_nil] at h
    obtain ⟨_, rfl⟩ := pure_ok h
    exact ⟨0, .nil, by omega⟩
  | x :: l, b, b', s, s', hs, hx, h => by
    rw [List.forIn_cons] at h
    obtain ⟨r, t, h1, h2⟩ := bind_ok h
    obtain ⟨a, s1, c, h3, h4, rfl⟩ := hf x b s r t h1
    obtain ⟨⟨e1, e2, e3⟩, e4⟩ := hx x List.mem_cons_self
    have d1 : s1.data = D := (charge_data h3).trans hs
    have w1 : s1.work = s.work ∧ s1.entries = s.entries + x.2 := by
      simp only [charge, Bind.bind, EStateM.bind, MonadState.get, getThe, MonadStateOf.get, EStateM.get] at h3
      split at h3 <;> cases h3; exact ⟨rfl, rfl⟩
    have d2 : t.data = s1.data := valueLoop_data _ h4
    have g1 := ((valueOf_costs (n := D.fns.size) (k := 300 * x.2) ⟨e3, e1⟩ b.1 b.2 x.1.free vs u o) s1 (by rw [d1]; exact hD) (by rw [d1]; exact Nat.le_refl _)).ok h4
    have g2 := ((valueLoop_later u o true _ _ b.1 b.2 s1).ok h4).2
    have g3 := g1.2.work; have g4 := g1.2.later.entries
    rw [d2, g2] at g3
    obtain ⟨w, k1, k2⟩  := condsLoop_run hD hf l _ b' t s' (d2.trans d1) (fun y hy => hx y (List.mem_cons_of_mem _ hy)) h2
    exact ⟨_, .cons d1 e4 h4 k1, by omega⟩

/-- The captures of a named pattern, the first values of its program. -/
theorem caps_loop {ivs : Nat → Option Iv} {f : Nat → Prog × Array Nat → RM (ForInStep (Prog × Array Nat))}
    (hf : ∀ i b s r s', f i b s = .ok r s' → r = .yield ((b.1.add { key := .cap i, iv := ivs i }).2, b.2.push (b.1.add { key := .cap i, iv := ivs i }).1) ∧ s' = s) :
    ∀ (k i : Nat) (b b' : Prog × Array Nat) (s s' : LoadSt FileSt), CapsProg b.1 b.2 i → (∀ j, j < i → b.1.vals[j]!.key = .cap j) → (forIn (List.range' i k) b f : RM (Prog × Array Nat)) s = .ok b' s' → CapsProg b'.1 b'.2 (i + k) ∧ s' = s
  | 0, i, b, b', s, s', h, _, hr => by
    rw [List.range'_zero, List.forIn_nil] at hr
    obtain ⟨rfl, rfl⟩ := pure_ok hr; exact ⟨h, rfl⟩
  | k + 1, i, b, b', s, s', h, hk, hr => by
    rw [List.range'_succ, List.forIn_cons] at hr
    obtain ⟨r, t, h1, h2⟩ := bind_ok hr
    obtain ⟨rfl, rfl⟩ := hf i b s r t h1
    generalize ha : b.1.add { key := .cap i, iv := ivs i } = x at h2
    obtain ⟨v, P'⟩ := x
    have hsz := h.size
    rcases add_cases ha with ⟨a1, _⟩ | ⟨a1, rfl, rfl⟩
    · obtain ⟨w, b1, b2⟩ := (h.keyed.ids _ _).mp a1
      have hv := lt_of_getElem? b1
      have := hk v (by omega)
      rw [getElem!_of_getElem? b1, b2] at this
      cases this; omega
    · rw [show i + (k + 1) = i + 1 + k by omega]
      refine caps_loop hf k (i + 1) _ b' _ s' ⟨h.keyed.push a1 (fun o ho => by cases ho) (fun hu => by cases hu), by simp [hsz], ⟨by simp [h.slots.1], fun j hj => ?_⟩, fun j hj => ?_⟩ (fun j hj => ?_) h2
      · dsimp only
        by_cases hj' : j < i
        · rw [getElem!_push_lt (by rw [h.slots.1]; exact hj')]; exact h.slots.2 j hj'
        · have e : j = b.2.size := by have := h.slots.1; omega
          subst e; rw [getElem!_push_eq, hsz, h.slots.1]
      · dsimp only
        by_cases hj' : j < i
        · rw [getElem!_push_lt (by omega)]; exact h.keys j hj'
        · have e : j = b.1.vals.size := by omega
          subst e; rw [getElem!_push_eq]; exact ⟨⟨_, rfl⟩, rfl⟩
      · dsimp only
        by_cases hj' : j < i
        · rw [getElem!_push_lt (by omega)]; exact hk j hj'
        · have e : j = b.1.vals.size := by omega
          subst e; rw [getElem!_push_eq, hsz]

section
variable {call : Nat → List Inl → Inl}

/-- **A named pattern's conditions are paid for every use of it**, by the entries that each use is charged. -/
theorem loadPat_fits {env : Env} {callN : String → List Inl → Inl} {off : Nat} {body : Pat} {conds : Array Cond} {P : PDef} {u : Use} {t t' : LoadSt FileSt}
    (hM : Means t.data call callN env.fns) (hp : PatsOk t.data call (strOf t.data) env.pats) (hE : EnvFits t.data env.pats) (hs : FnsFit t.data) {L : Nat} (hL : PatSets L body) (hc : CondSets L conds)
    (h : loadPat env off body conds t = .ok (P, u) t') : PatFits t'.data P := by
  obtain ⟨m1, m2, m3, m4⟩ := loadPat_means hM hp h
  have hE' := hE.move m2
  unfold loadPat at h
  obtain ⟨⟨facts, caps, taken⟩, t1, h1, h⟩ := bind_ok h
  dsimp only at h
  obtain ⟨cs, t2, h2, h⟩ := bind_ok h
  obtain ⟨_, t3, h3, h⟩ := bind_ok h
  obtain ⟨_, t4, h4, h⟩ := bind_ok h
  obtain ⟨⟨ranges, unfit, own⟩, t5, h5, h⟩ := bind_ok h
  dsimp only at h
  obtain ⟨b0, t6, h6, k1⟩ := bind_ok h
  obtain ⟨rfl, rfl⟩ := get_ok h6
  obtain ⟨⟨P1, vs⟩, t7, h7, k2⟩ := bind_ok k1
  obtain ⟨⟨P2, calls⟩, t9, h8, k3⟩ := bind_ok k2
  obtain ⟨b2, t91, h91, k4⟩ := bind_ok k3
  obtain ⟨rfl, rfl⟩ := get_ok h91
  clear h k1 k2 k3
  have h := k4
  clear k4
  dsimp only at h
  have hfns : FnsThere t.data.fns.size env := hM.fns.lt
  have f1 := ((scopePat_costs hfns body {} off hL) t hs (Nat.le_refl _)).ok h1
  have f2 := ((patConds_costs hfns _ conds.toList #[] (fun c hc' => hc c (Array.mem_toList_iff.mp hc')) (by simp)) t1 f1.2.fit f1.2.fns).ok h2
  obtain ⟨d5, d6, d7⟩ := sizePat_data h5
  rw [Std.Legacy.Range.forIn_eq_forIn_range'] at h7
  have start : CapsProg {} #[] 0 := ⟨⟨fun k i => by simp, fun i v o h => by simp at h, fun i v h => by simp at h⟩, rfl, ⟨rfl, fun i h => absurd h (Nat.not_lt_zero _)⟩, fun i h => absurd h (Nat.not_lt_zero _)⟩
  obtain ⟨c1, rfl⟩ := caps_loop (ivs := fun i => capIv (ranges.getD i none)) (fun i b s r s' hr => by obtain ⟨h1, h2⟩ := pure_ok hr; exact ⟨h1.symm, h2.symm⟩) _ 0 _ _ _ _ start (fun j h => absurd h (Nat.not_lt_zero _)) h7
  simp only [Nat.zero_add, Std.Legacy.Range.size, Nat.sub_zero, Nat.add_sub_cancel, Nat.div_one] at c1
  have e2 : t7.data = t2.data := d5.trans ((textsShort_data h4).trans (textsOk_data h3))
  have hb := sizePat_charged h5
  simp only [entryWeight, loadBudget] at hb
  generalize (unfit <|> P2.unfit : Option String) = uf at h
  cases uf with
  | some e => exact (badRule_bind h).elim
  | none =>
    obtain ⟨B, t10, h10, h⟩ := bind_ok h
    obtain ⟨⟨Au, width⟩, t11, h11, h⟩ := bind_ok h
    obtain ⟨h12, rfl⟩ := pure_ok h
    simp only [Prod.mk.injEq] at h12
    obtain ⟨rfl, _⟩ := h12
    obtain ⟨ws, w1, w2⟩ := buildPat_fits hE' h1 (by omega) h10
    have e8 : t91.data = t7.data := by
      rw [← Array.forIn_toList] at h8
      refine forIn_data (fun a b s r s' hr => ?_) _ _ _ _ _ h8
      obtain ⟨_, s1, k1, k2⟩ := bind_ok hr
      obtain ⟨⟨_, _, _⟩, s2, k3, k4⟩ := bind_ok k2
      obtain ⟨_, rfl⟩ := pure_ok k4
      exact (valueLoop_data _ k3).trans (charge_data k1)
    have e10 : t11.data = t2.data := (autoOf_data h11).trans ((buildPat_data h10).trans (e8.trans e2))
    cases hm : conds.isEmpty with
    | true =>
      refine ⟨ws, by simpa [hm] using w1, fun hlt => ?_⟩
      dsimp only at hlt ⊢
      rw [sat_lt hlt]; omega
    | false =>
      obtain ⟨g1, g2⟩ := buildPat_checks (call := call) (str := strOf t11.data) (D := t11.data) (fun q P hP ch hch => by
        obtain ⟨m, hm⟩ := hp q P hP ch hch
        exact ⟨m, hm.move m2 m1.file m1.sem (fun _ _ => rfl) fun i hi => strOf_le m2 hi⟩) h10
      have hcsz : B.caps.size = caps.size := g2.trans (scopePat_count h1).symm
      -- Each condition is a body over the captures.
      have hwf : ∀ x ∈ cs.toList, ∃ nf, BodyWF t11.data nf caps.size x.1.body := by
        have hlast := m4 (.conds 0 (B.caps.mapIdx fun i t => (t, capIv (ranges.getD i none))) (cs.map (·.1))) (by simp [hm])
        obtain ⟨m, hlast⟩ := hlast
        cases hlast with
        | @conds _ _ _ mcaps xs may k1 k2 k3 =>
        have hl : (mcaps.map (·.2.2)).length = caps.size := by
          have := congrArg List.length k1
          simp only [List.length_map, Array.length_toList, Array.size_mapIdx] at this ⊢
          omega
        intro x hx
        obtain ⟨i, hi⟩ := List.mem_iff_getElem?.mp hx
        have hi' : (cs.map (·.1)).toList[i]? = some x.1 := by simp only [Array.toList_map, List.getElem?_map, hi, Option.map_some]
        obtain ⟨q1, q2⟩ := k3.get
        have hlt : i < xs.length := by have := (List.getElem?_eq_some_iff.mp hi').1; omega
        obtain ⟨⟨nf, slotsK, ks, C, _⟩, _⟩ := q2 i _ _ hi' (List.getElem?_eq_getElem hlt)
        exact ⟨nf, by have := C.wf; rw [hl] at this; exact this⟩
      rw [← Array.forIn_toList] at h8
      obtain ⟨w, r1, r2⟩ := condsLoop_run (D := t11.data) (vs := vs) (u := env.unit) (o := off) (by rw [e10]; exact f2.2.fit) (fun x b s r s' hr => by
          obtain ⟨c, s1, k1, k2⟩ := bind_ok hr
          obtain ⟨a, s2, k3, k4⟩ := bind_ok k2
          obtain ⟨k5, rfl⟩ := pure_ok k4
          exact ⟨a, s1, c, k1, k3, k5.symm⟩) _ _ _ _ _ (e2.trans e10.symm) (fun x hx => ⟨by rw [m3]; exact f2.1 x (Array.mem_toList_iff.mp hx), by rw [c1.slots.1]; exact hwf x hx⟩) h8
      refine ⟨ws ++ [w], ?_, fun hlt => ?_⟩
      · simp only [Bool.not_false, ite_true, Array.toList_push]
        refine Alike.append w1 (.cons ⟨t11.data, P1, vs, m1.file, .refl _, ?_, ?_⟩ .nil)
        · rw [Array.size_mapIdx, hcsz]; exact c1
        · rw [Array.toList_map]; exact r1
      · dsimp only at hlt ⊢
        rw [sat_lt hlt, List.sum_append_nat]
        simp only [List.sum_cons, List.sum_nil]; omega

end

end Haus.Compiled
