import Haus.Compiled.Proofs.Compile
import Haus.Compiled.Proofs.Needs
import Haus.Compiled.Proofs.Loop

/-!
# A program compiled again (rules.md §7.2, §7.3)

The conditions of a named pattern are compiled for the pattern itself, and
again for each use of it, into a program that has values already. Both runs do
the same: what a value of the one program is, is in the other under another
number, and two values never get one number (`Ren`). So the second run makes
as many distinct calls as the first, and takes as many steps
(`valueLoop_same`); the first was charged for them.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-! ## Programs and their numbers -/

/-- A program finds each value by what it is; operands are made before what is made of them. -/
structure Keyed (P : Prog) : Prop where
  ids : ∀ k (i : Nat), P.ids[k]? = some i ↔ ∃ v, P.vals[i]? = some v ∧ v.key = k
  ops : ∀ (i : Nat) v o, P.vals[i]? = some v → v.key = .op o → ∀ a ∈ o.operands, a < i
  u64 : ∀ (i : Nat) v, P.vals[i]? = some v → v.u64 = true → ∃ a, v.key = .arg a

theorem ProgOk.keyed {D : FileSt} {P : Prog} (h : ProgOk D P) (hu : ∀ (i : Nat) v, P.vals[i]? = some v → v.u64 = true → ∃ a, v.key = .arg a) : Keyed P :=
  ⟨h.ids, fun i v o hv ho a ha => by have := h.info i v hv; unfold InfoOk at this; rw [ho] at this; exact this.1 a ha, hu⟩

/-- `k'` is what `k` is, its operands numbered by `φ`; a capture is some capture. -/
def KeyRel (φ : Nat → Nat) : Key → Key → Prop
  | .op o, k => k = .op (o.map φ)
  | .num d, k => k = .num d
  | .str i, k => k = .str i
  | .cap _, k => ∃ j, k = .cap j
  | .arg i, k => k = .arg i

/-- The values of `P` are in `Q`, the value `v` as `φ v`, no two as one. -/
structure Ren (P Q : Prog) (φ : Nat → Nat) : Prop where
  lt : ∀ v, v < P.vals.size → φ v < Q.vals.size
  inj : ∀ v w, v < P.vals.size → w < P.vals.size → φ v = φ w → v = w
  key : ∀ v, v < P.vals.size → KeyRel φ P.vals[v]!.key Q.vals[φ v]!.key
  u64 : ∀ v, v < P.vals.size → P.vals[v]!.u64 = Q.vals[φ v]!.u64

structure Both (P Q : Prog) (φ : Nat → Nat) : Prop where
  left : Keyed P
  right : Keyed Q
  ren : Ren P Q φ

theorem op_map_inj {φ : Nat → Nat} {n : Nat} (hφ : ∀ v w, v < n → w < n → φ v = φ w → v = w) {o o' : Op} (h : ∀ a ∈ o.operands, a < n) (h' : ∀ a ∈ o'.operands, a < n) (he : o.map φ = o'.map φ) : o = o' := by
  cases o <;> cases o' <;> simp only [Op.map, reduceCtorEq, Op.has.injEq, Op.dflt.injEq, Op.len.injEq, Op.neg.injEq, Op.not.injEq, Op.bin.injEq, Op.cmp.injEq, Op.and.injEq, Op.or.injEq, Op.range.injEq, Op.set.injEq, Op.ite.injEq] at he ⊢ <;>
    simp only [Op.operands, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp, forall_eq] at h h'
  · exact hφ _ _ h h' he
  · exact ⟨hφ _ _ h.1 h'.1 he.1, hφ _ _ h.2 h'.2 he.2⟩
  · exact ⟨hφ _ _ h h' he.1, he.2⟩
  · exact hφ _ _ h h' he
  · exact hφ _ _ h h' he
  · exact ⟨he.1, hφ _ _ h.1 h'.1 he.2.1, hφ _ _ h.2 h'.2 he.2.2⟩
  · exact ⟨he.1, hφ _ _ h.1 h'.1 he.2.1, hφ _ _ h.2 h'.2 he.2.2.1, he.2.2.2⟩
  · exact ⟨hφ _ _ h.1 h'.1 he.1, hφ _ _ h.2 h'.2 he.2⟩
  · exact ⟨hφ _ _ h.1 h'.1 he.1, hφ _ _ h.2 h'.2 he.2⟩
  · exact ⟨hφ _ _ h.1 h'.1 he.1, hφ _ _ h.2.1 h'.2.1 he.2.1, hφ _ _ h.2.2 h'.2.2 he.2.2.1, he.2.2.2⟩
  · exact ⟨hφ _ _ h h' he.1, he.2⟩
  · exact ⟨hφ _ _ h.1 h'.1 he.1, hφ _ _ h.2.1 h'.2.1 he.2.1, hφ _ _ h.2.2 h'.2.2 he.2.2⟩

theorem KeyRel.congr {φ φ' : Nat → Nat} {k k' : Key} (h : KeyRel φ k k') (hk : ∀ o, k = .op o → ∀ a ∈ o.operands, φ' a = φ a) : KeyRel φ' k k' := by
  cases k with
  | op o => show k' = _; rw [Haus.Compiled.map_congr (hk o rfl)]; exact h
  | _ => exact h

/-- What the key of one tells of the other: which, unless it is a capture. -/
theorem KeyRel.right_eq {φ : Nat → Nat} {k k1 k2 : Key} (h1 : KeyRel φ k k1) (h2 : KeyRel φ k k2) (hc : ∀ i, k ≠ .cap i) : k1 = k2 := by
  cases k with
  | cap i => exact absurd rfl (hc i)
  | _ => exact Eq.trans h1 (Eq.symm h2)

theorem KeyRel.left_eq {φ : Nat → Nat} {n : Nat} (hφ : ∀ v w, v < n → w < n → φ v = φ w → v = w) {k1 k2 k : Key} (h1 : KeyRel φ k1 k) (h2 : KeyRel φ k2 k) (hc : ∀ i, k2 ≠ .cap i)
    (ho1 : ∀ o, k1 = .op o → ∀ a ∈ o.operands, a < n) (ho2 : ∀ o, k2 = .op o → ∀ a ∈ o.operands, a < n) : k1 = k2 := by
  cases k2 with
  | cap i => exact absurd rfl (hc i)
  | arg d => cases h2; cases k1 <;> simp only [KeyRel, reduceCtorEq, exists_false, Key.arg.injEq] at h1 ⊢; exact h1.symm
  | num d => cases h2; cases k1 <;> simp only [KeyRel, reduceCtorEq, exists_false, Key.num.injEq] at h1 ⊢; exact h1.symm
  | str d => cases h2; cases k1 <;> simp only [KeyRel, reduceCtorEq, exists_false, Key.str.injEq] at h1 ⊢; exact h1.symm
  | op o =>
    cases h2
    cases k1 <;> simp only [KeyRel, reduceCtorEq, exists_false, Key.op.injEq] at h1 ⊢
    exact (op_map_inj hφ (ho2 _ rfl) (ho1 _ rfl) h1).symm

theorem add_cases {P P' : Prog} {v : VInfo} {r : Nat} (h : P.add v = (r, P')) :
    (P.ids[v.key]? = some r ∧ P' = P) ∨ (P.ids[v.key]? = none ∧ r = P.vals.size ∧ P' = { P with ids := P.ids.insert v.key P.vals.size, vals := P.vals.push v }) := by
  unfold Prog.add at h
  rw [Std.HashMap.get?_eq_getElem?] at h
  cases hs : P.ids[v.key]? with
  | some i => rw [hs] at h; cases h; exact .inl ⟨rfl, rfl⟩
  | none => rw [hs] at h; cases h; exact .inr ⟨rfl, rfl, rfl⟩

theorem Keyed.push {P : Prog} (h : Keyed P) {v : VInfo} (hs : P.ids[v.key]? = none) (ho : ∀ o, v.key = .op o → ∀ a ∈ o.operands, a < P.vals.size) (hu : v.u64 = true → ∃ a, v.key = .arg a) :
    Keyed { P with ids := P.ids.insert v.key P.vals.size, vals := P.vals.push v } := by
  refine ⟨fun k i => ?_, fun i w o hw hk => ?_, fun i w hw hk => ?_⟩
  · dsimp only
    rw [Std.HashMap.getElem?_insert, Array.getElem?_push]
    split
    · next he =>
      rw [beq_iff_eq] at he; subst he
      split
      · next hi => subst hi; exact ⟨fun _ => ⟨v, rfl, rfl⟩, fun _ => rfl⟩
      · next hi =>
        refine ⟨fun h => absurd (Option.some.inj h).symm hi, fun hx => ?_⟩
        have := (h.ids _ _).mpr hx; rw [hs] at this; cases this
    · next he =>
      rw [h.ids]
      split
      · next hi =>
        subst hi
        refine ⟨fun ⟨w, h1, _⟩ => ?_, fun ⟨w, h1, h2⟩ => ?_⟩
        · have := lt_of_getElem? h1; omega
        · cases h1; exact absurd (beq_iff_eq.mpr h2) he
      · exact Iff.rfl
  · dsimp only at hw
    rw [Array.getElem?_push] at hw
    split at hw
    · next hi => subst hi; cases hw; exact ho o hk
    · exact h.ops i w o hw hk
  · dsimp only at hw
    rw [Array.getElem?_push] at hw
    split at hw
    · cases hw; exact hu hk
    · exact h.u64 i w hw hk

theorem Keyed.op_lt {P : Prog} (h : Keyed P) {v : Nat} (hv : v < P.vals.size) : ∀ o, P.vals[v]!.key = .op o → ∀ a ∈ o.operands, a < v :=
  fun o ho a ha => h.ops v _ o (getElem?_of_lt hv) ho a ha

/-- What one step of both programs gives: the numbers known stay, and the new value is the new value. -/
structure Stepped (P Q P' Q' : Prog) (φ φ' : Nat → Nat) (r r' : Nat) : Prop where
  both : Both P' Q' φ'
  same : ∀ v, v < P.vals.size → φ' v = φ v
  le : P.vals.size ≤ P'.vals.size
  lt : r < P'.vals.size
  val : r' = φ' r

theorem Stepped.trans {P Q P' Q' P'' Q'' : Prog} {φ φ' φ'' : Nat → Nat} {r r' q q' : Nat} (h : Stepped P Q P' Q' φ φ' r r') (h' : Stepped P' Q' P'' Q'' φ' φ'' q q') : Stepped P Q P'' Q'' φ φ'' q q' :=
  ⟨h'.both, fun v hv => (h'.same v (Nat.lt_of_lt_of_le hv h.le)).trans (h.same v hv), Nat.le_trans h.le h'.le, h'.lt, h'.val⟩

/-- **A value added to both.** -/
theorem Both.add {P Q P' Q' : Prog} {φ : Nat → Nat} (h : Both P Q φ) {v w : VInfo} (hk : KeyRel φ v.key w.key) (hc : ∀ i, v.key ≠ .cap i) (hva : ∀ i, v.key ≠ .arg i) (ho : ∀ o, v.key = .op o → ∀ a ∈ o.operands, a < P.vals.size)
    (hu : v.u64 = false) (hu' : w.u64 = false) {r r' : Nat} (h1 : P.add v = (r, P')) (h2 : Q.add w = (r', Q')) : ∃ φ', Stepped P Q P' Q' φ φ' r r' := by
  have hwo : ∀ o, w.key = .op o → ∀ a ∈ o.operands, a < Q.vals.size := fun o hw a ha => by
    cases hv : v.key with
    | op o' =>
      rw [hv] at hk
      have : o = o'.map φ := by have := hw.symm.trans hk; cases this; rfl
      subst this
      have : ∃ b ∈ o'.operands, a = φ b := by cases o' <;> simp only [Op.map, Op.operands, List.mem_cons, List.not_mem_nil, or_false, exists_eq_or_imp, exists_eq_left] at ha ⊢ <;> exact ha
      obtain ⟨b, hb, rfl⟩ := this
      exact h.ren.lt b (ho o' hv b hb)
    | cap i => exact absurd hv (hc i)
    | arg i => rw [hv] at hk; cases hw.symm.trans hk
    | num d => rw [hv] at hk; cases hw.symm.trans hk
    | str d => rw [hv] at hk; cases hw.symm.trans hk
  -- What the second program has of the new value, the first has.
  have back : ∀ i, i < P.vals.size → Q.vals[φ i]!.key = w.key → P.vals[i]!.key = v.key := fun i hi he => by
    have h3 := h.ren.key i hi
    rw [he] at h3
    exact h3.left_eq h.ren.inj hk hc (fun o hx a ha => Nat.lt_trans (h.left.op_lt hi o hx a ha) hi) ho
  rcases add_cases h1 with ⟨a1, rfl⟩ | ⟨a1, rfl, rfl⟩
  · obtain ⟨x, x1, x2⟩ := (h.left.ids _ _).mp a1
    have hr := lt_of_getElem? x1
    have h3 := h.ren.key r hr
    rw [getElem!_of_getElem? x1, x2] at h3
    have h4 := h3.right_eq hk hc
    have h5 : Q.ids[w.key]? = some (φ r) := (h.right.ids _ _).mpr ⟨_, getElem?_of_lt (h.ren.lt r hr), h4⟩
    rcases add_cases h2 with ⟨b1, rfl⟩ | ⟨b1, _⟩
    · rw [h5] at b1; cases b1
      exact ⟨φ, h, fun _ _ => rfl, Nat.le_refl _, hr, rfl⟩
    · rw [h5] at b1; cases b1
  · have hP := h.left.push a1 ho fun hx => by rw [hu] at hx; cases hx
    let φ' : Nat → Nat := fun i => if i = P.vals.size then r' else φ i
    have old : ∀ i, i < P.vals.size → φ' i = φ i := fun i hi => ite_eq_right (by omega)
    have hnew : φ' P.vals.size = r' := ite_eq_left rfl
    -- Whatever the second program does, it has the value then, and none of the others is it.
    have fin : Keyed Q' → r' < Q'.vals.size → Q'.vals[r']!.key = w.key → Q'.vals[r']!.u64 = false → (∀ i, i < Q.vals.size → i < Q'.vals.size ∧ Q'.vals[i]! = Q.vals[i]!) → (∀ i, i < P.vals.size → φ i ≠ r') →
        ∃ φ', Stepped P Q { P with ids := P.ids.insert v.key P.vals.size, vals := P.vals.push v } Q' φ φ' P.vals.size r' := fun hQ hlt hkey h64 hold hne => by
      refine ⟨φ', ⟨hP, hQ, ?_, ?_, ?_, ?_⟩, old, by simp, by simp, hnew.symm⟩
      · intro i hi
        by_cases he : i = P.vals.size
        · subst he; rw [hnew]; exact hlt
        · have : i < P.vals.size := by simp at hi; omega
          rw [old i this]; exact (hold _ (h.ren.lt i this)).1
      · intro i j hi hj he
        have hi : i < P.vals.size + 1 := by simpa using hi
        have hj : j < P.vals.size + 1 := by simpa using hj
        by_cases h3 : i = P.vals.size <;> by_cases h4 : j = P.vals.size
        · omega
        · subst h3; rw [hnew, old j (by omega)] at he; exact absurd he.symm (hne j (by omega))
        · subst h4; rw [hnew, old i (by omega)] at he; exact absurd he (hne i (by omega))
        · rw [old i (by omega), old j (by omega)] at he; exact h.ren.inj i j (by omega) (by omega) he
      · intro i hi
        have hi : i < P.vals.size + 1 := by simpa using hi
        dsimp only
        by_cases he : i = P.vals.size
        · subst he
          rw [getElem!_push_eq, hnew, hkey]
          exact hk.congr fun o hx a ha => old a (ho o hx a ha)
        · have hi : i < P.vals.size := by omega
          rw [getElem!_push_lt hi, old i hi, (hold _ (h.ren.lt i hi)).2]
          exact (h.ren.key i hi).congr fun o hx a ha => old a (Nat.lt_trans (h.left.op_lt hi o hx a ha) hi)
      · intro i hi
        have hi : i < P.vals.size + 1 := by simpa using hi
        dsimp only
        by_cases he : i = P.vals.size
        · subst he
          rw [getElem!_push_eq, hnew, h64]; exact hu
        · have hi : i < P.vals.size := by omega
          rw [getElem!_push_lt hi, old i hi, (hold _ (h.ren.lt i hi)).2]
          exact h.ren.u64 i hi
    rcases add_cases h2 with ⟨b1, rfl⟩ | ⟨b1, rfl, rfl⟩
    · obtain ⟨y, y1, y2⟩ := (h.right.ids _ _).mp b1
      refine fin h.right (lt_of_getElem? y1) (by rw [getElem!_of_getElem? y1]; exact y2) ?_ (fun i hi => ⟨hi, rfl⟩) ?_
      rotate_left
      · intro i hi he
        have := back i hi (by rw [he, getElem!_of_getElem? y1]; exact y2)
        have := (h.left.ids _ i).mpr ⟨_, getElem?_of_lt hi, this⟩
        rw [a1] at this; cases this
      rw [getElem!_of_getElem? y1]
      cases hy : y.u64 with
      | false => rfl
      | true =>
        obtain ⟨a, ha⟩ := h.right.u64 _ y y1 hy
        rw [← y2, ha] at hk
        exfalso
        cases hv : v.key <;> rw [hv] at hk <;> simp only [KeyRel, reduceCtorEq, exists_false] at hk
        exact absurd hv (hva _)
    · refine fin (h.right.push b1 hwo fun hx => by rw [hu'] at hx; cases hx) (by simp) (by dsimp only; rw [getElem!_push_eq]) (by dsimp only; rw [getElem!_push_eq]; exact hu') (fun i hi => ⟨by simp; omega, getElem!_push_lt hi⟩) fun i hi he => ?_
      have := h.ren.lt i hi; omega

/-- Two programs that differ only in what they say of an integer that doesn't fit. -/
def SameVals (P P0 : Prog) : Prop := P0.vals = P.vals ∧ P0.ids = P.ids

theorem Both.congr {P Q P0 Q0 : Prog} {φ : Nat → Nat} (h : Both P Q φ) (hP : SameVals P P0) (hQ : SameVals Q Q0) : Both P0 Q0 φ := by
  obtain ⟨p1, p2⟩ := hP; obtain ⟨q1, q2⟩ := hQ
  exact ⟨⟨by rw [p1, p2]; exact h.left.ids, by rw [p1]; exact h.left.ops, by rw [p1]; exact h.left.u64⟩, ⟨by rw [q1, q2]; exact h.right.ids, by rw [q1]; exact h.right.ops, by rw [q1]; exact h.right.u64⟩,
    ⟨by rw [p1, q1]; exact h.ren.lt, by rw [p1]; exact h.ren.inj, by rw [p1, q1]; exact h.ren.key, by rw [p1, q1]; exact h.ren.u64⟩⟩

theorem op_add {sets : Array PSet} {P P' : Prog} {o : Op} {r : Nat} (h : P.op sets o = (r, P')) : ∃ P0 v, SameVals P P0 ∧ v.key = .op o ∧ v.u64 = false ∧ P0.add v = (r, P') := by
  cases hi : P.ids[Key.op o]? with
  | some i =>
    refine ⟨P, P.made sets o, ⟨rfl, rfl⟩, rfl, rfl, ?_⟩
    unfold Prog.op at h
    unfold Prog.add
    rw [Std.HashMap.get?_eq_getElem?, hi] at h
    rw [show (P.made sets o).key = .op o from rfl, Std.HashMap.get?_eq_getElem?, hi]
    exact h
  | none =>
    rw [Prog.op_new hi] at h
    refine ⟨_, P.made sets o, ?_, rfl, rfl, h⟩
    split
    · split <;> exact ⟨rfl, rfl⟩
    · exact ⟨rfl, rfl⟩

theorem num_add {P P' : Prog} {d : Dec} {free : Bool} {r : Nat} (h : P.num d free = (r, P')) : ∃ P0 v, SameVals P P0 ∧ v.key = .num d.dnum ∧ v.u64 = false ∧ P0.add v = (r, P') := by
  refine ⟨_, _, ?_, ?_, ?_, h⟩
  · split <;> exact ⟨rfl, rfl⟩
  · rfl
  · rfl

theorem Both.op {P Q P' Q' : Prog} {φ : Nat → Nat} (h : Both P Q φ) {o : Op} (ho : ∀ a ∈ o.operands, a < P.vals.size) {sets sets' : Array PSet} {r r' : Nat} (h1 : P.op sets o = (r, P')) (h2 : Q.op sets' (o.map φ) = (r', Q')) :
    ∃ φ', Stepped P Q P' Q' φ φ' r r' := by
  obtain ⟨P0, v, a1, a2, a3, a4⟩ := op_add h1
  obtain ⟨Q0, w, b1, b2, b3, b4⟩ := op_add h2
  obtain ⟨φ', c⟩ := (h.congr a1 b1).add (v := v) (w := w) (by rw [a2, b2]; rfl) (fun i hi => by rw [a2] at hi; cases hi) (fun i hi => by rw [a2] at hi; cases hi) (fun o' hx a ha => by rw [a2] at hx; cases hx; rw [a1.1]; exact ho a ha) a3 b3 a4 b4
  exact ⟨φ', c.both, by rw [← a1.1]; exact c.same, by rw [← a1.1]; exact c.le, c.lt, c.val⟩

theorem Both.num {P Q P' Q' : Prog} {φ : Nat → Nat} (h : Both P Q φ) {d : Dec} {f f' : Bool} {r r' : Nat} (h1 : P.num d f = (r, P')) (h2 : Q.num d f' = (r', Q')) : ∃ φ', Stepped P Q P' Q' φ φ' r r' := by
  obtain ⟨P0, v, a1, a2, a3, a4⟩ := num_add h1
  obtain ⟨Q0, w, b1, b2, b3, b4⟩ := num_add h2
  obtain ⟨φ', c⟩ := (h.congr a1 b1).add (v := v) (w := w) (by rw [a2, b2]; rfl) (fun i hi => by rw [a2] at hi; cases hi) (fun i hi => by rw [a2] at hi; cases hi) (fun o' hx a ha => by rw [a2] at hx; cases hx) a3 b3 a4 b4
  exact ⟨φ', c.both, by rw [← a1.1]; exact c.same, by rw [← a1.1]; exact c.le, c.lt, c.val⟩

theorem Both.str {P Q P' Q' : Prog} {φ : Nat → Nat} (h : Both P Q φ) {id : Nat} {s s' : String × Nat} {r r' : Nat} (h1 : P.str id s = (r, P')) (h2 : Q.str id s' = (r', Q')) : ∃ φ', Stepped P Q P' Q' φ φ' r r' :=
  h.add (by rfl) (fun i hi => by cases hi) (fun i hi => by cases hi) (fun o' hx => by cases hx) rfl rfl h1 h2

/-- What the operations ask of a value, whether it is an argument and one of 64 bits, is the same of both. -/
theorem Both.flags {P Q : Prog} {φ : Nat → Nat} (h : Both P Q φ) {v : Nat} (hv : v < P.vals.size) : Q.isArg (φ v) = P.isArg v ∧ Q.isU64 (φ v) = P.isU64 v := by
  refine ⟨?_, (h.ren.u64 v hv).symm⟩
  have hk := h.ren.key v hv
  unfold Prog.isArg
  cases hp : P.vals[v]!.key <;> rw [hp] at hk <;> simp only [KeyRel] at hk
  case cap => obtain ⟨j, hk⟩ := hk; rw [hk]
  all_goals rw [hk]

/-- A program is in itself. -/
theorem Both.refl {P : Prog} (h : Keyed P) : Both P P id := by
  refine ⟨h, h, fun _ h => h, fun _ _ _ _ h => h, fun v _ => ?_, fun _ _ => rfl⟩
  show KeyRel id P.vals[v]!.key P.vals[v]!.key
  cases P.vals[v]!.key with
  | cap i => exact ⟨i, rfl⟩
  | op o => show Key.op o = Key.op (o.map id); cases o <;> rfl
  | _ => rfl

/-! ## A node -/

/-- The values `xs'` are the values `xs`, renumbered. -/
def MapOf (P : Prog) (φ : Nat → Nat) (xs xs' : Array Nat) : Prop := xs' = xs.map φ ∧ ∀ v ∈ xs, v < P.vals.size

theorem MapOf.get {P : Prog} {φ : Nat → Nat} {xs xs' : Array Nat} (h : MapOf P φ xs xs') {i : Nat} (hi : i < xs.size) : xs'[i]! = φ xs[i]! ∧ xs[i]! < P.vals.size := by
  obtain ⟨rfl, h2⟩ := h
  exact ⟨by simp [hi], by rw [getElem!_pos xs i hi]; exact h2 _ (Array.getElem_mem hi)⟩

theorem MapOf.grow {P Q P' Q' : Prog} {φ φ' : Nat → Nat} {r r' : Nat} (g : Stepped P Q P' Q' φ φ' r r') {xs xs' : Array Nat} (h : MapOf P φ xs xs') : MapOf P' φ' xs xs' :=
  ⟨h.1.trans (Array.map_congr_left fun v hv => (g.same v (h.2 v hv)).symm), fun v hv => Nat.lt_of_lt_of_le (h.2 v hv) g.le⟩

theorem nodeValue_same {D : FileSt} {nf : Nat} {P Q P' Q' : Prog} {φ : Nat → Nat} (h : Both P Q φ) {slots slots' vals vals' : Array Nat} (hs : MapOf P φ slots slots') (hv : MapOf P φ vals vals')
    {body : Array RNode} {n : RNode} (hn : n.WF D nf slots.size body) (hk : ∀ a ∈ n.kids, a < vals.size) (hc : n.call? = none) {sets sets' : Array PSet} {strs strs' : Array (String × Nat)} {f f' : Bool} {r r' : Nat}
    (h1 : nodeValue sets strs P slots vals f n = (r, P')) (h2 : nodeValue sets' strs' Q slots' vals' f' n = (r', Q')) : ∃ φ', Stepped P Q P' Q' φ φ' r r' := by
  cases n with
  | num d => exact h.num h1 h2
  | str id => exact h.str h1 h2
  | slot i | name i =>
    obtain ⟨e1, e2⟩ := hs.get hn
    cases h1; cases h2
    exact ⟨φ, h, fun _ _ => rfl, Nat.le_refl _, e2, e1⟩
  | paren a =>
    obtain ⟨e1, e2⟩ := hv.get (hk a (by simp [RNode.kids]))
    cases h1; cases h2
    exact ⟨φ, h, fun _ _ => rfl, Nat.le_refl _, e2, e1⟩
  | has i =>
    obtain ⟨e1, e2⟩ := hs.get hn
    simp only [nodeValue] at h1 h2
    rw [e1] at h2
    exact h.op (o := .has slots[i]!) (by simpa [Op.operands] using e2) h1 h2
  | dflt i d id =>
    obtain ⟨e1, e2⟩ := hs.get hn.1
    simp only [nodeValue] at h1 h2
    obtain ⟨φ1, g1⟩ : ∃ φ1, Stepped P Q (litValue strs P id d).2 (litValue strs' Q id d).2 φ φ1 (litValue strs P id d).1 (litValue strs' Q id d).1 := by
      cases d with
      | num d => exact h.num rfl rfl
      | str s => exact h.str rfl rfl
    rw [e1, ← g1.same _ e2, g1.val] at h2
    obtain ⟨φ2, g2⟩ := g1.both.op (o := .dflt slots[i]! (litValue strs P id d).1) (by simp only [Op.operands, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp, forall_eq]; exact ⟨Nat.lt_of_lt_of_le e2 g1.le, g1.lt⟩) h1 h2
    exact ⟨φ2, g1.trans g2⟩
  | len a =>
    obtain ⟨e1, e2⟩ := hv.get (hk a (by simp [RNode.kids]))
    obtain ⟨f1, _⟩ := h.flags e2
    simp only [nodeValue] at h1 h2
    rw [e1, f1] at h2
    exact h.op (o := .len vals[a]! (P.isArg vals[a]!)) (by simpa [Op.operands] using e2) h1 h2
  | neg a | not a =>
    obtain ⟨e1, e2⟩ := hv.get (hk a (by simp [RNode.kids]))
    simp only [nodeValue] at h1 h2
    rw [e1] at h2
    first
      | exact h.op (o := .neg vals[a]!) (by simpa [Op.operands] using e2) h1 h2
      | exact h.op (o := .not vals[a]!) (by simpa [Op.operands] using e2) h1 h2
  | bin o a b =>
    obtain ⟨e1, e2⟩ := hv.get (hk a (by simp [RNode.kids])); obtain ⟨e3, e4⟩ := hv.get (hk b (by simp [RNode.kids]))
    simp only [nodeValue] at h1 h2
    rw [e1, e3] at h2
    exact h.op (o := .bin o vals[a]! vals[b]!) (by simpa [Op.operands] using ⟨e2, e4⟩) h1 h2
  | cmp o a b =>
    obtain ⟨e1, e2⟩ := hv.get (hk a (by simp [RNode.kids])); obtain ⟨e3, e4⟩ := hv.get (hk b (by simp [RNode.kids]))
    obtain ⟨_, f1⟩ := h.flags e2; obtain ⟨_, f2⟩ := h.flags e4
    simp only [nodeValue] at h1 h2
    rw [e1, e3, f1, f2] at h2
    exact h.op (o := .cmp o vals[a]! vals[b]! (P.isU64 vals[a]! || P.isU64 vals[b]!)) (by simpa [Op.operands] using ⟨e2, e4⟩) h1 h2
  | and a b | or a b =>
    obtain ⟨e1, e2⟩ := hv.get (hk a (by simp [RNode.kids])); obtain ⟨e3, e4⟩ := hv.get (hk b (by simp [RNode.kids]))
    simp only [nodeValue] at h1 h2
    rw [e1, e3] at h2
    first
      | exact h.op (o := .and vals[a]! vals[b]!) (by simpa [Op.operands] using ⟨e2, e4⟩) h1 h2
      | exact h.op (o := .or vals[a]! vals[b]!) (by simpa [Op.operands] using ⟨e2, e4⟩) h1 h2
  | set a ls s =>
    obtain ⟨e1, e2⟩ := hv.get (hk a (by simp [RNode.kids]))
    simp only [nodeValue] at h1 h2
    rw [e1] at h2
    -- The check of the literals changes neither program's values.
    have a1 : SameVals P (P.checkSet vals[a]! sets[s]?) := checkSet_same _ _ _
    have b1 : SameVals Q (Q.checkSet (φ vals[a]!) sets'[s]?) := checkSet_same _ _ _
    obtain ⟨φ', c⟩ := (h.congr a1 b1).op (o := .set vals[a]! s ls.size) (by rw [a1.1]; simpa [Op.operands] using e2) h1 h2
    exact ⟨φ', c.both, by rw [← a1.1]; exact c.same, by rw [← a1.1]; exact c.le, c.lt, c.val⟩
  | range a b c =>
    obtain ⟨e1, e2⟩ := hv.get (hk a (by simp [RNode.kids])); obtain ⟨e3, e4⟩ := hv.get (hk b (by simp [RNode.kids])); obtain ⟨e5, e6⟩ := hv.get (hk c (by simp [RNode.kids]))
    obtain ⟨_, f1⟩ := h.flags e2
    simp only [nodeValue] at h1 h2
    rw [e1, e3, e5, f1] at h2
    exact h.op (o := .range vals[a]! vals[b]! vals[c]! (P.isU64 vals[a]!)) (by simpa [Op.operands] using ⟨e2, e4, e6⟩) h1 h2
  | ite a b c =>
    obtain ⟨e1, e2⟩ := hv.get (hk a (by simp [RNode.kids])); obtain ⟨e3, e4⟩ := hv.get (hk b (by simp [RNode.kids])); obtain ⟨e5, e6⟩ := hv.get (hk c (by simp [RNode.kids]))
    simp only [nodeValue] at h1 h2
    rw [e1, e3, e5] at h2
    exact h.op (o := .ite vals[a]! vals[b]! vals[c]!) (by simpa [Op.operands] using ⟨e2, e4, e6⟩) h1 h2
  | call f as => cases hc

/-! ## The loop -/

/-- The calls made so far are the same calls. -/
structure SameCalls (P : Prog) (φ : Nat → Nat) (calls calls' : Calls) : Prop where
  left : ∀ (f : Nat) (as : Array Nat) r, calls[(f, as)]? = some r → (∀ a ∈ as, a < P.vals.size) ∧ r < P.vals.size ∧ calls'[(f, as.map φ)]? = some (φ r)
  right : ∀ (f : Nat) (bs : Array Nat) r, calls'[(f, bs)]? = some r → ∃ (as : Array Nat) (r' : Nat), bs = as.map φ ∧ (∀ a ∈ as, a < P.vals.size) ∧ calls[(f, as)]? = some r'

theorem SameCalls.empty (P : Prog) (φ : Nat → Nat) : SameCalls P φ {} {} := ⟨fun f as r h => by simp at h, fun f as r h => by simp at h⟩

theorem SameCalls.grow {P Q P' Q' : Prog} {φ φ' : Nat → Nat} {r r' : Nat} (g : Stepped P Q P' Q' φ φ' r r') {calls calls' : Calls} (h : SameCalls P φ calls calls') : SameCalls P' φ' calls calls' := by
  have e : ∀ {as : Array Nat}, (∀ a ∈ as, a < P.vals.size) → as.map φ' = as.map φ := fun ha => Array.map_congr_left fun v hv => g.same v (ha v hv)
  refine ⟨fun f as r hr => ?_, fun f bs r hr => ?_⟩
  · obtain ⟨h1, h2, h3⟩ := h.left f as r hr
    exact ⟨fun a ha => Nat.lt_of_lt_of_le (h1 a ha) g.le, Nat.lt_of_lt_of_le h2 g.le, by rw [e h1, g.same r h2]; exact h3⟩
  · obtain ⟨as, r', h1, h2, h3⟩ := h.right f bs r hr
    exact ⟨as, r', by rw [e h2]; exact h1, fun a ha => Nat.lt_of_lt_of_le (h2 a ha) g.le, h3⟩

theorem map_inj_of {n : Nat} {φ : Nat → Nat} (hφ : ∀ v w, v < n → w < n → φ v = φ w → v = w) {as bs : Array Nat} (ha : ∀ a ∈ as, a < n) (hb : ∀ a ∈ bs, a < n) (h : as.map φ = bs.map φ) : as = bs := by
  have hs : as.size = bs.size := by have := congrArg Array.size h; simpa using this
  refine Array.ext hs fun i h1 h2 => hφ _ _ (ha _ (Array.getElem_mem h1)) (hb _ (Array.getElem_mem h2)) ?_
  have : (as.map φ)[i]? = (bs.map φ)[i]? := by rw [h]
  simpa [h1, h2] using this

theorem SameCalls.none {P Q : Prog} {φ : Nat → Nat} (hR : Ren P Q φ) {calls calls' : Calls} (h : SameCalls P φ calls calls') {f : Nat} {as : Array Nat} (ha : ∀ a ∈ as, a < P.vals.size) (hn : calls[(f, as)]? = none) : calls'[(f, as.map φ)]? = none := by
  cases hc : calls'[(f, as.map φ)]? with
  | none => rfl
  | some r =>
    obtain ⟨bs, r', h1, h2, h3⟩ := h.right f _ r hc
    rw [map_inj_of hR.inj ha h2 h1, h3] at hn; cases hn

theorem SameCalls.insert {P Q : Prog} {φ : Nat → Nat} (hR : Ren P Q φ) {calls calls' : Calls} (h : SameCalls P φ calls calls') {f : Nat} {as : Array Nat} (ha : ∀ a ∈ as, a < P.vals.size) {r : Nat} (hr : r < P.vals.size) :
    SameCalls P φ (calls.insert (f, as) r) (calls'.insert (f, as.map φ) (φ r)) := by
  refine ⟨fun g bs q hq => ?_, fun g bs q hq => ?_⟩
  · rw [Std.HashMap.getElem?_insert] at hq
    split at hq
    · next he =>
      simp only [beq_iff_eq, Prod.mk.injEq] at he
      obtain ⟨rfl, rfl⟩ := he
      cases hq
      exact ⟨ha, hr, by simp⟩
    · next he =>
      obtain ⟨h1, h2, h3⟩ := h.left g bs q hq
      refine ⟨h1, h2, ?_⟩
      rw [Std.HashMap.getElem?_insert, ite_eq_right ?_]
      · exact h3
      · intro hx
        simp only [beq_iff_eq, Prod.mk.injEq] at hx he
        exact he ⟨hx.1, map_inj_of hR.inj ha h1 hx.2⟩
  · rw [Std.HashMap.getElem?_insert] at hq
    split at hq
    · next he =>
      simp only [beq_iff_eq, Prod.mk.injEq] at he
      obtain ⟨rfl, rfl⟩ := he
      exact ⟨as, r, rfl, ha, by simp⟩
    · obtain ⟨cs, r', h1, h2, h3⟩ := h.right g bs q hq
      refine ⟨cs, (if (f, as) == (g, cs) then r else r'), h1, h2, ?_⟩
      rw [Std.HashMap.getElem?_insert]
      split <;> first | rfl | exact h3

/-- The same frame, at the same node. -/
structure SameFrame (D : FileSt) (P : Prog) (φ : Nat → Nat) (fr fr' : VFrame) : Prop where
  body : fr'.body = fr.body
  at_ : fr'.at_ = fr.at_
  here : fr.vals.size = fr.at_
  slots : MapOf P φ fr.slots fr'.slots
  vals : MapOf P φ fr.vals fr'.vals
  wf : ∃ nf, BodyWF D nf fr.slots.size fr.body
  call : (fr.call = none ∧ fr'.call = none) ∨ ∃ f as, fr.call = some (f, as) ∧ fr'.call = some (f, as.map φ) ∧ ∀ a ∈ as, a < P.vals.size

theorem SameFrame.grow {D : FileSt} {P Q P' Q' : Prog} {φ φ' : Nat → Nat} {r r' : Nat} (g : Stepped P Q P' Q' φ φ' r r') {fr fr' : VFrame} (h : SameFrame D P φ fr fr') : SameFrame D P' φ' fr fr' := by
  refine ⟨h.body, h.at_, h.here, h.slots.grow g, h.vals.grow g, h.wf, ?_⟩
  rcases h.call with h1 | ⟨f, as, h1, h2, h3⟩
  · exact .inl h1
  · exact .inr ⟨f, as, h1, by rw [Array.map_congr_left fun v hv => g.same v (h3 v hv)]; exact h2, fun a ha => Nat.lt_of_lt_of_le (h3 a ha) g.le⟩

theorem SameFrame.next {D : FileSt} {P : Prog} {φ : Nat → Nat} {fr fr' : VFrame} (h : SameFrame D P φ fr fr') {r : Nat} (hr : r < P.vals.size) : SameFrame D P φ (fr.next r) (fr'.next (φ r)) := by
  refine ⟨h.body, congrArg (· + 1) h.at_, by simp [VFrame.next, h.here], h.slots, ⟨?_, fun v hv => ?_⟩, h.wf, h.call⟩
  · simp only [VFrame.next, Array.map_push, h.vals.1]
  · rcases Array.mem_push.mp hv with hv | rfl
    · exact h.vals.2 v hv
    · exact hr

inductive SameFrames (D : FileSt) (P : Prog) (φ : Nat → Nat) : List VFrame → List VFrame → Prop
  | nil : SameFrames D P φ [] []
  | cons {fr fr' : VFrame} {rest rest' : List VFrame} : SameFrame D P φ fr fr' → SameFrames D P φ rest rest' → SameFrames D P φ (fr :: rest) (fr' :: rest')

theorem SameFrames.grow {D : FileSt} {P Q P' Q' : Prog} {φ φ' : Nat → Nat} {r r' : Nat} (g : Stepped P Q P' Q' φ φ' r r') : ∀ {l l' : List VFrame}, SameFrames D P φ l l' → SameFrames D P' φ' l l'
  | _, _, .nil => .nil
  | _, _, .cons h1 h2 => .cons (h1.grow g) (h2.grow g)

/-- What the second run gives, for what the first gave: the same steps. -/
def SameEnd (P Q : Prog) (φ : Nat → Nat) (w : Nat) (a : Nat × Prog × Calls) (s' : LoadSt FileSt) (b : Nat × Prog × Calls) (t' : LoadSt FileSt) : Prop :=
  ∃ φ', Stepped P Q a.2.1 b.2.1 φ φ' a.1 b.1 ∧ SameCalls a.2.1 φ' a.2.2 b.2.2 ∧ Took w s' t' ∧ t'.work = s'.work + w

theorem Exec.ticked {σ β : Type} {n : Nat} {f : Unit → M σ β} {s : LoadSt σ} {R : β → LoadSt σ → Prop} {E : Err → LoadSt σ → Prop} (h : Exec (f ()) { s with work := s.work + n } R E) :
    Exec (Compiled.tick n >>= f) s R E := h

theorem valueLoop_same {D D' : FileSt} (hD : FileOk D) (hl : FileLe D D') (u o u' o' : Nat) (c : Bool) : ∀ (m : Nat) {frs frs' : List VFrame} {P Q : Prog} {φ : Nat → Nat} {calls calls' : Calls} {a : Nat × Prog × Calls} {s t s' : LoadSt FileSt},
    s.data = D → s'.data = D' → Both P Q φ → SameCalls P φ calls calls' → SameFrames D P φ frs frs' → valueLoop u o c m frs P calls s = .ok a t →
    Exec (valueLoop u' o' false m frs' Q calls') s' (fun b t' => s.work ≤ t.work ∧ SameEnd P Q φ (t.work - s.work) a s' b t') fun _ _ => False
  | 0, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, h => by unfold valueLoop at h; cases h
  | m + 1, [], _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, h => by unfold valueLoop at h; cases h
  | m + 1, fr :: rest, frs', P, Q, φ, calls, calls', a, s, t, s', hs, hs', hB, hC, hF, h => by
    cases hF with
    | @cons _ fr' _ rest' hf hrest =>
    unfold valueLoop at h
    obtain ⟨_, t1, h1, h2⟩ := bind_ok h
    clear h
    have w1 : t1.work = s.work + 1 := by cases h1; rfl
    have e1 : t1.data = D := (tick_ok h1).trans hs
    unfold valueLoop
    refine Exec.ticked ?_
    -- What the rest takes, after `k` steps of both.
    have go : ∀ {frs2 frs2' : List VFrame} {P2 Q2 : Prog} {φ2 : Nat → Nat} {calls2 calls2' : Calls} {t2 s2 : LoadSt FileSt} {k r r' : Nat}, t2.data = D → t2.work = s.work + k → s2 = { s' with work := s'.work + k } → Stepped P Q P2 Q2 φ φ2 r r' →
        SameCalls P2 φ2 calls2 calls2' → SameFrames D P2 φ2 frs2 frs2' → valueLoop u o c m frs2 P2 calls2 t2 = .ok a t →
        Exec (valueLoop u' o' false m frs2' Q2 calls2') s2 (fun b t' => s.work ≤ t.work ∧ SameEnd P Q φ (t.work - s.work) a s' b t') fun _ _ => False := by
      intro frs2 frs2' P2 Q2 φ2 calls2 calls2' t2 s2 k r r' g1 g2 g3 g4 g5 g6 g7
      subst g3
      refine (valueLoop_same hD hl u o u' o' c m (s' := { s' with work := s'.work + k }) g1 (show (_ : FileSt) = D' from hs') g4.both g5 g6 g7).mono (fun b v hb => ?_) fun _ _ h => h
      obtain ⟨b1, φ', b2, b3, b4, b5⟩ := hb
      dsimp only at b5
      have x1 := b4.entries; have x2 := b4.pairs; have x3 := b4.data
      exact ⟨by omega, φ', g4.trans b2, b3, ⟨by omega, x1, x2, x3⟩, by omega⟩
    obtain ⟨nf, hwf⟩ := hf.wf
    by_cases hlt : fr.at_ < fr.body.size
    · have hlt' : fr'.at_ < fr'.body.size := by rw [hf.at_, hf.body]; exact hlt
      have hnode : fr'.body[fr'.at_] = fr.body[fr.at_] := by
        have : fr'.body[fr'.at_]? = fr.body[fr.at_]? := by rw [hf.at_, hf.body]
        simpa [hlt, hlt'] using this
      rw [dite_eq_left hlt] at h2
      rw [dite_eq_left hlt']
      obtain ⟨d, t2, h3, h4⟩ := bind_ok h2
      cases h3
      refine Exec.get ?_
      dsimp only at h4 ⊢
      rw [hnode]
      have hw := hwf.node fr.at_ hlt
      have hk := hwf.tree.kids fr.at_ hlt
      rw [getElem!_pos fr.body fr.at_ hlt] at hw hk
      have hkids : ∀ a ∈ fr.body[fr.at_].kids, a < fr.vals.size := fun a ha => by rw [hf.here]; exact (hk a ha).1
      cases hcall : fr.body[fr.at_].call? with
      | some x =>
        obtain ⟨f, as⟩ := x
        have hn : fr.body[fr.at_] = .call f as := by cases hx : fr.body[fr.at_] <;> rw [hx] at hcall <;> cases hcall; rfl
        rw [hcall] at h4
        dsimp only at h4 ⊢
        obtain ⟨_, t3, h5, h6⟩ := bind_ok h4
        have w3 : t3.work = s.work + (1 + as.size) := by cases h5; dsimp only; omega
        have e3 : t3.data = D := (tick_ok h5).trans e1
        refine Exec.ticked ?_
        dsimp only
        rw [show s'.work + 1 + as.size = s'.work + (1 + as.size) by omega]
        have hargs : MapOf P φ (as.map fun a => fr.vals[a]!) (as.map fun a => fr'.vals[a]!) := by
          refine ⟨?_, fun v hv => ?_⟩
          · rw [Array.map_map]
            exact Array.map_congr_left fun a ha => (hf.vals.get (hkids a (by rw [hn]; simpa [RNode.kids] using ha))).1
          · obtain ⟨a, ha, rfl⟩ := Array.mem_map.mp hv
            exact (hf.vals.get (hkids a (by rw [hn]; simpa [RNode.kids] using ha))).2
        rw [Std.HashMap.get?_eq_getElem?] at h6 ⊢
        rw [hargs.1]
        cases hg : calls[(f, as.map fun a => fr.vals[a]!)]? with
        | some r =>
          rw [hg] at h6
          obtain ⟨c1, c2, c3⟩ := hC.left _ _ _ hg
          rw [c3]
          exact go e3 w3 rfl ⟨hB, fun _ _ => rfl, Nat.le_refl _, c2, rfl⟩ hC (.cons (hf.next c2) hrest) h6
        | none =>
          rw [hg] at h6
          rw [hC.none hB.ren hargs.2 hg]
          dsimp only at h6 ⊢
          rw [hn] at hw
          obtain ⟨_, F, hF, har⟩ := hw
          obtain ⟨F', hF', hbody, _, _⟩ := hl.fns f F hF
          rw [e1, getElem!_of_getElem? hF] at h6
          have : ({ s' with work := s'.work + 1 } : LoadSt FileSt).data.fns[f]! = F' := getElem!_of_getElem? (by rw [show ({ s' with work := s'.work + 1 } : LoadSt FileSt).data = D' from hs']; exact hF')
          rw [this]
          -- The new frame is the body of the call.
          have fresh : SameFrame D P φ { call := some (f, as.map fun a => fr.vals[a]!), body := F.body, free := F.free, slots := as.map fun a => fr.vals[a]! }
              { call := some (f, (as.map fun a => fr.vals[a]!).map φ), body := F'.body, free := F'.free, slots := (as.map fun a => fr.vals[a]!).map φ } :=
            ⟨hbody, rfl, rfl, ⟨rfl, hargs.2⟩, ⟨by simp, by simp⟩, ⟨f, by have := hD.wf f F hF; rw [← har] at this; simpa using this⟩, .inr ⟨f, _, rfl, rfl, hargs.2⟩⟩
          have run : ∀ {t4 : LoadSt FileSt}, t4.data = D → t4.work = s.work + (1 + as.size) →
              valueLoop u o c m ({ call := some (f, as.map fun a => fr.vals[a]!), body := F.body, free := F.free, slots := as.map fun a => fr.vals[a]! } :: fr :: rest) P calls t4 = .ok a t →
              Exec (valueLoop u' o' false m ({ call := some (f, (as.map fun a => fr.vals[a]!).map φ), body := F'.body, free := F'.free, slots := (as.map fun a => fr.vals[a]!).map φ } :: fr' :: rest') Q calls') { s' with work := s'.work + (1 + as.size) }
                (fun b t' => s.work ≤ t.work ∧ SameEnd P Q φ (t.work - s.work) a s' b t') fun _ _ => False := by
            intro t4 k1 k2 k3
            refine (valueLoop_same hD hl u o u' o' c m (s' := { s' with work := s'.work + (1 + as.size) }) k1 (show (_ : FileSt) = D' from hs') hB hC (.cons fresh (.cons hf hrest)) k3).mono (fun b v hb => ?_) fun _ _ h => h
            obtain ⟨b1, φ', b2, b3, b4, b5⟩ := hb
            dsimp only at b5
            have x1 := b4.entries; have x2 := b4.pairs; have x3 := b4.data
            exact ⟨by omega, φ', b2, b3, ⟨by omega, x1, x2, x3⟩, by omega⟩
          cases c with
          | false => exact run e3 w3 h6
          | true =>
            simp only [ite_true] at h6
            obtain ⟨_, t4, h7, h8⟩ := bind_ok h6
            have w4 : t4.work = t3.work := by
              simp only [charge, Bind.bind, EStateM.bind, MonadState.get, getThe, MonadStateOf.get, EStateM.get] at h7
              split at h7 <;> cases h7; rfl
            exact run ((charge_data h7).trans e3) (w4.trans w3) h8
      | none =>
        rw [hcall] at h4
        dsimp only at h4 ⊢
        rw [hf.at_]
        obtain ⟨φ2, g⟩ := nodeValue_same hB hf.slots hf.vals hw hkids hcall (r := (nodeValue t1.data.psets t1.data.strs P fr.slots fr.vals fr.free[fr.at_]! fr.body[fr.at_]).1) (P' := (nodeValue t1.data.psets t1.data.strs P fr.slots fr.vals fr.free[fr.at_]! fr.body[fr.at_]).2)
          (r' := (nodeValue ({ s' with work := s'.work + 1 } : LoadSt FileSt).data.psets ({ s' with work := s'.work + 1 } : LoadSt FileSt).data.strs Q fr'.slots fr'.vals fr'.free[fr.at_]! fr.body[fr.at_]).1)
          (Q' := (nodeValue ({ s' with work := s'.work + 1 } : LoadSt FileSt).data.psets ({ s' with work := s'.work + 1 } : LoadSt FileSt).data.strs Q fr'.slots fr'.vals fr'.free[fr.at_]! fr.body[fr.at_]).2) rfl rfl
        refine go e1 w1 rfl g (hC.grow g) (.cons ?_ (hrest.grow g)) h4
        rw [g.val]
        exact (hf.grow g).next g.lt
    · have hlt' : ¬fr'.at_ < fr'.body.size := by rw [hf.at_, hf.body]; exact hlt
      rw [dite_eq_right hlt] at h2
      rw [dite_eq_right hlt']
      dsimp only at h2 ⊢
      have hpos : 0 < fr.vals.size := by have := hwf.tree.pos; have := hf.here; omega
      have hb : fr'.vals.back! = φ fr.vals.back! ∧ fr.vals.back! < P.vals.size := by
        have hsz : fr'.vals.size = fr.vals.size := by rw [hf.vals.1, Array.size_map]
        rw [back!_eq, back!_eq, hsz]
        exact hf.vals.get (by omega)
      rcases hf.call with ⟨c1, c2⟩ | ⟨f, as, c1, c2, c3⟩
      · rw [c1] at h2; rw [c2]
        obtain ⟨rfl, rfl⟩ := pure_ok h2
        exact Exec.pure ⟨by omega, φ, ⟨hB, fun _ _ => rfl, Nat.le_refl _, hb.2, hb.1⟩, hC, ⟨by dsimp only; omega, rfl, rfl, rfl⟩, by dsimp only; omega⟩
      · rw [c1] at h2; rw [c2]
        dsimp only at h2 ⊢
        rw [hb.1]
        exact go e1 w1 rfl ⟨hB, fun _ _ => rfl, Nat.le_refl _, hb.2, rfl⟩ (hC.insert hB.ren c3 hb.2) hrest h2

end Haus.Compiled
