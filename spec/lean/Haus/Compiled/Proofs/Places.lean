import Haus.Compiled.Proofs.Members

/-!
# Every place leads to places that are there (core §9 item 8, §14)

`buildTypes_runs`: whatever the files are, as long as they are what the
parser gives (`File.Parsed`), the compiled types are as decoding relies on
(`Types.sound`), no loop ends by its fuel, and the steps are at most a
constant for each character's worth of types (`allWeight`) and each entry that
was charged, also when loading fails.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

variable {σ : Type} {R : Resolved} {S : Array Follow} {defs : Array TDef} {st : TSt}

/-! ## The members of all definitions -/

theorem total_full {g : Nat → Nat} : ∀ (m v : Nat), (∀ u, g u ≤ 1) → total g m v = m → ∀ u, v ≤ u → u < v + m → g u = 1
  | 0, v, _, _, u, h1, h2 => by omega
  | m + 1, v, hg, h, u, h1, h2 => by
    simp only [total] at h
    have a := hg v
    have b := total_le (f := g) (g := fun _ => 1) m (v + 1) fun u _ _ => hg u
    rw [total_const] at b
    by_cases huv : u = v
    · subst huv; omega
    · exact total_full m (v + 1) hg (by omega) u (by omega) (by omega)

/-- The order has only definitions, each at most once. -/
theorem Orders.members {n : Nat} {order : Array Nat} (h : Orders n order) : (∀ k ∈ order.toList, k < n) ∧ ∀ k, k < n → (order.toList.map fun x => if x = k then 1 else 0).sum ≤ 1 := by
  refine ⟨fun k hk => ?_, fun k hk => ?_⟩
  · have h1 := h.once (fun k => if k < n then 1 else 0) (by simp)
    have h2 : total (fun k => if k < n then 1 else 0) n 0 = n := by
      have := total_const 1 n 0
      rw [Nat.one_mul] at this
      refine Eq.trans ?_ this
      exact Nat.le_antisymm (total_le _ _ fun u _ hu => by rw [ite_eq_left (by omega)]; exact Nat.le_refl _) (total_le _ _ fun u _ hu => by rw [ite_eq_left (by omega)]; exact Nat.le_refl _)
    obtain ⟨i, hi, he⟩ := List.getElem_of_mem hk
    have hi' : i < order.size := by simpa using hi
    have h3 := total_full n 0 (g := fun i => if order[i]! < n then 1 else 0) (fun u => by split <;> omega) (h1.trans h2) i (Nat.zero_le _) (by rw [h.size] at hi'; omega)
    have e : order[i]! = k := by rw [getElem!_pos order i hi']; simpa using he
    rw [e] at h3
    refine Decidable.byContradiction fun hc => ?_
    rw [ite_eq_right hc] at h3; cases h3
  · rw [total_array (fun x => if x = k then 1 else 0) order, h.size, h.once (fun x => if x = k then 1 else 0) (by simp; omega)]
    have := total_set (f := fun _ => 0) (f' := fun x => if x = k then 1 else 0) (u := k) (fun v hv => by simp [hv]) n 0 (Nat.zero_le _) (by omega)
    rw [total_const] at this
    simp only [ite_true] at this; omega

theorem sizeDefs_other (R : Resolved) (F : Array Follow) {k : Nat} : ∀ (ks : List Nat) (count out : Array Nat), k ∉ ks → (sizeDefs R F ks count out)[k]! = out[k]!
  | [], _, _, _ => rfl
  | j :: ks, count, out, h => by
    unfold sizeDefs
    dsimp only
    rw [sizeDefs_other R F ks _ _ fun hc => h (List.mem_cons_of_mem _ hc)]
    have hjk : j ≠ k := fun hc => h (by rw [hc]; exact List.mem_cons_self)
    simp only [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, Array.set!_eq_setIfInBounds]
    rw [Array.getElem?_setIfInBounds_ne hjk]

theorem Orders.has {n : Nat} {order : Array Nat} (h : Orders n order) {k : Nat} (hk : k < n) : k ∈ order.toList := by
  refine Decidable.byContradiction fun hc => ?_
  have h1 := h.once (fun x => if x = k then 1 else 0) (by simp; omega)
  have h2 := total_set (f := fun _ => 0) (f' := fun x => if x = k then 1 else 0) (u := k) (fun v hv => by simp [hv]) n 0 (Nat.zero_le _) (by omega)
  rw [total_const] at h2
  simp only [ite_true] at h2
  have h3 : (order.toList.map fun x => if x = k then 1 else 0).sum = 0 := by
    have : ∀ l : List Nat, k ∉ l → (l.map fun x => if x = k then 1 else 0).sum = 0 := by
      intro l
      induction l with
      | nil => intro _; rfl
      | cons a l ih =>
        intro hl
        have : a ≠ k := fun e => hl (e ▸ List.mem_cons_self)
        simp only [List.map_cons, List.sum_cons, ite_eq_right this, ih fun hc => hl (List.mem_cons_of_mem _ hc)]
    exact this _ hc
  rw [total_array (fun x => if x = k then 1 else 0) order, h.size, h1] at h3
  omega

/-! ### The members of a definition are part of its size -/

/-- The members of all nodes after the definitions `ks`: what `sizeDefs` counts with. -/
def countDefs (R : Resolved) (F : Array Follow) : List Nat → Array Nat → Array Nat
  | [], count => count
  | k :: ks, count => countDefs R F ks (sizeNodes R F (R.defs[k]!).count (R.defs[k]!).base count (R.defs[k]!).count).1

/-- The members that `count` has for a node that can hold some. -/
def held (R : Resolved) (count : Array Nat) (v : Nat) : Nat := if (R.nodes[v]!).members = [] then 0 else count[v]!

theorem set_other {xs : Array Nat} {v u x : Nat} (h : u ≠ v) : (xs.set! v x)[u]! = xs[u]! := by
  simp only [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, Array.set!_eq_setIfInBounds]
  rw [Array.getElem?_setIfInBounds_ne (Ne.symm h)]

theorem sizeNodes_other (R : Resolved) (F : Array Follow) {u : Nat} : ∀ (m v : Nat) (count : Array Nat) (size : Nat), u < v ∨ v + m ≤ u →
    (sizeNodes R F m v count size).1[u]! = count[u]! ∧ (sizeNodes R F m v count size).1.size = count.size
  | 0, _, _, _, _ => ⟨rfl, rfl⟩
  | m + 1, v, count, size, h => by
    unfold sizeNodes
    split
    · next ms _ =>
      have := sizeNodes_other (u := u) R F m (v + 1) (count.set! v (membersOf R F count ms.toList)) (sat (size + membersOf R F count ms.toList)) (by omega)
      exact ⟨this.1.trans (set_other (by omega)), this.2.trans (by simp)⟩
    · next ms _ =>
      have := sizeNodes_other (u := u) R F m (v + 1) (count.set! v (membersOf R F count ms.toList)) (sat (size + membersOf R F count ms.toList)) (by omega)
      exact ⟨this.1.trans (set_other (by omega)), this.2.trans (by simp)⟩
    · exact sizeNodes_other R F m (v + 1) count size (by omega)

/-- Below the saturation, a size has every member that was counted. -/
theorem sizeNodes_held (R : Resolved) (F : Array Follow) : ∀ (m v : Nat) (count : Array Nat) (size : Nat), v + m ≤ count.size → (sizeNodes R F m v count size).2 < 2 ^ 26 →
    size + total (held R (sizeNodes R F m v count size).1) m v ≤ (sizeNodes R F m v count size).2
  | 0, _, _, _, _, _ => Nat.le_refl _
  | m + 1, v, count, size, hv, hs => by
    have step : ∀ n : Nat, (sizeNodes R F m (v + 1) (count.set! v n) (sat (size + n))).2 < 2 ^ 26 →
        size + total (held R (sizeNodes R F m (v + 1) (count.set! v n) (sat (size + n))).1) (m + 1) v ≤ (sizeNodes R F m (v + 1) (count.set! v n) (sat (size + n))).2 := fun n hs => by
      have h1 := sizeNodes_held R F m (v + 1) (count.set! v n) (sat (size + n)) (by simp; omega) hs
      have h2 := sizeNodes_ge R F m (v + 1) (count.set! v n) (sat (size + n))
      have h3 : held R (sizeNodes R F m (v + 1) (count.set! v n) (sat (size + n))).1 v ≤ n := by
        unfold held
        split
        · exact Nat.zero_le _
        · rw [(sizeNodes_other R F m (v + 1) _ _ (.inl (Nat.lt_succ_self v))).1, state_set (by omega), ite_eq_left rfl]; exact Nat.le_refl _
      simp only [total, sat] at *; omega
    unfold sizeNodes at hs ⊢
    cases hn : R.nodes[v]! with
    | record c ms => simp only [hn] at hs ⊢; exact step _ hs
    | variant c ms => simp only [hn] at hs ⊢; exact step _ hs
    | _ =>
      have h0 : (R.nodes[v]!).members = [] := by rw [hn]; rfl
      simp only [hn] at hs ⊢
      have h1 := sizeNodes_held R F m (v + 1) count size (by omega) hs
      have h2 : held R (sizeNodes R F m (v + 1) count size).1 v = 0 := ite_eq_left h0
      simp only [total, h2]; omega

theorem countDefs_other {R : Resolved} (F : Array Follow) {v : Nat} : ∀ (ks : List Nat) (count : Array Nat), (∀ k ∈ ks, ¬(R.defs[k]!).Has v) → (countDefs R F ks count)[v]! = count[v]!
  | [], _, _ => rfl
  | k :: ks, count, h => by
    have := h k List.mem_cons_self
    unfold countDefs
    rw [countDefs_other F ks _ fun j hj => h j (List.mem_cons_of_mem _ hj)]
    exact (sizeNodes_other R F _ _ _ _ (by unfold TDef.Has at this; omega)).1

/-- The size of a definition has its nodes and the members of all of them. -/
theorem sizeDefs_held {R : Resolved} (hR : R.Good) (F : Array Follow) {k : Nat} (hk : k < R.defs.size) : ∀ (ks : List Nat) (count out : Array Nat), count.size = R.nodes.size → out.size = R.defs.size →
    (∀ j ∈ ks, j < R.defs.size) → k ∈ ks → (sizeDefs R F ks count out)[k]! < 2 ^ 26 →
    (R.defs[k]!).count + total (held R (countDefs R F ks count)) (R.defs[k]!).count (R.defs[k]!).base ≤ (sizeDefs R F ks count out)[k]!
  | [], _, _, _, _, _, h, _ => nomatch h
  | j :: ks, count, out, hc, ho, hlt, h, hs => by
    have hc' : (sizeNodes R F (R.defs[j]!).count (R.defs[j]!).base count (R.defs[j]!).count).1.size = R.nodes.size := by
      rw [(sizeNodes_other R F (u := (R.defs[j]!).base + (R.defs[j]!).count) _ _ _ _ (.inr (Nat.le_refl _))).2, hc]
    unfold sizeDefs countDefs at *
    dsimp only at *
    by_cases hm : k ∈ ks
    · exact sizeDefs_held hR F hk ks _ _ hc' (by simp [ho]) (fun i hi => hlt i (List.mem_cons_of_mem _ hi)) hm hs
    · have : k = j := (List.mem_cons.mp h).resolve_right hm
      subst this
      rw [sizeDefs_other R F ks _ _ hm, state_set (by rw [ho]; exact hk), ite_eq_left rfl] at hs ⊢
      have hr := (hR.upto.defs k hk).range
      refine Nat.le_trans (Nat.add_le_add_left (total_le _ _ fun u h1 h2 => ?_) _) (sizeNodes_held R F _ _ count _ (by omega) hs)
      unfold held
      rw [countDefs_other F ks _ fun i hi hu => hm (by
        have := hR.owner (hlt i (List.mem_cons_of_mem _ hi)) hu
        rw [hR.owner hk ⟨h1, h2⟩] at this
        exact this ▸ hi)]
      exact Nat.le_refl _

/-- Every definition's nodes and their members are at most its size. -/
def SizedBy (R : Resolved) (shapes : Array Shape) (sizes : Array Nat) : Prop := ∀ k, k < R.defs.size →
  (R.defs[k]!).count + total (fun v => (shapes[v]!).len) (R.defs[k]!).count (R.defs[k]!).base ≤ sizes[k]!

theorem defsOf_takes {F : Array Follow} {K : Copying} (hK : K.Ok R F) : ∀ (ks : List Nat) (shapes : Array Shape) (count out : Array Nat), Fewer R K.insts shapes count → out.size = R.defs.size →
    (∀ k ∈ ks, k < R.defs.size) → (∀ k, k < R.defs.size → (ks.map fun x => if x = k then 1 else 0).sum ≤ 1) → (∀ k ∈ ks, (sizeDefs R F ks count out)[k]! < 2 ^ 26) →
    StepsLe (K.defsOf ks shapes : M σ _) (ks.length + (ks.map fun k => total (nodeCost R) (R.defs[k]!).count (R.defs[k]!).base).sum + (ks.map fun k => (sizeDefs R F ks count out)[k]!).sum) fun shapes' =>
      Fewer R K.insts shapes' (countDefs R F ks count)
  | [], _, _, _, h, _, _, _, _ => .pure h
  | k :: ks, shapes, count, out, h, ho, hlt, hone, hs => by
    have hk := hlt k List.mem_cons_self
    have hnot : k ∉ ks := fun hc => by
      have h1 := hone k hk
      have : ∀ l : List Nat, k ∈ l → 1 ≤ (l.map fun x => if x = k then 1 else 0).sum := by
        intro l
        induction l with
        | nil => intro h; cases h
        | cons a l ih =>
          intro h
          simp only [List.map_cons, List.sum_cons]
          rcases List.mem_cons.mp h with rfl | h
          · simp
          · have := ih h; omega
      have := this ks hc
      simp only [List.map_cons, List.sum_cons, ite_true] at h1; omega
    have e : (sizeDefs R F (k :: ks) count out)[k]! = (sizeNodes R F (R.defs[k]!).count (R.defs[k]!).base count (R.defs[k]!).count).2 := by
      unfold sizeDefs; dsimp only
      rw [sizeDefs_other R F ks _ _ hnot, state_set (by rw [ho]; exact hk), ite_eq_left rfl]
    have hsk := hs k List.mem_cons_self
    have hrest : ∀ j ∈ ks, (sizeDefs R F ks (sizeNodes R F (R.defs[k]!).count (R.defs[k]!).base count (R.defs[k]!).count).1 (out.set! k (sizeNodes R F (R.defs[k]!).count (R.defs[k]!).base count (R.defs[k]!).count).2))[j]! < 2 ^ 26 :=
      fun j hj => hs j (List.mem_cons_of_mem _ hj)
    obtain ⟨d1, d2, _, _⟩ := hK.defs.same k hk
    unfold Copying.defsOf
    rw [d1, d2]
    rw [e] at hsk
    refine (StepsLe.tick ((nodes_copied hK K.defs[k]! hk _ _ shapes count (R.defs[k]!).count h (Nat.le_refl _) (Nat.le_refl _) hsk).bind
      (m := ks.length + (ks.map fun k => total (nodeCost R) (R.defs[k]!).count (R.defs[k]!).base).sum + (ks.map fun j => (sizeDefs R F (k :: ks) count out)[j]!).sum) fun shapes' h' =>
        defsOf_takes hK ks shapes' _ (out.set! k (sizeNodes R F (R.defs[k]!).count (R.defs[k]!).base count (R.defs[k]!).count).2) h' (by simp [ho]) (fun j hj => hlt j (List.mem_cons_of_mem _ hj))
          (fun j hj => by have := hone j hj; simp only [List.map_cons, List.sum_cons] at this; omega) hrest)).le ?_
    simp only [List.length_cons, List.map_cons, List.sum_cons, e]
    omega

theorem sizeDefs_size (R : Resolved) (F : Array Follow) : ∀ (ks : List Nat) (count out : Array Nat), (sizeDefs R F ks count out).size = out.size
  | [], _, _ => rfl
  | k :: ks, count, out => by unfold sizeDefs; dsimp only; rw [sizeDefs_size R F ks]; simp

/-- The sizes of all definitions together. -/
def sizesSum (sizes : Array Nat) (n : Nat) : Nat := total (fun k => sizes[k]!) n 0

theorem members_runs {F : Array Follow} {closed order : Array Nat} {s : LoadSt TSt} (hK : Copying.Ok R F { R, defs, heads := F, insts := s.data.insts, closed }) (ho : Orders R.defs.size order)
    (hs : ∀ k, k < R.defs.size → (sizeDefs R F order.toList (Array.replicate R.nodes.size 0) (Array.replicate R.defs.size 0))[k]! < 2 ^ 26) :
    Exec (members R defs F closed order) s (fun shapes t => ((∃ count, Fewer R s.data.insts shapes count) ∧
          SizedBy R shapes (sizeDefs R F order.toList (Array.replicate R.nodes.size 0) (Array.replicate R.defs.size 0))) ∧
        Took (R.defs.size + R.weight + sizesSum (sizeDefs R F order.toList (Array.replicate R.nodes.size 0) (Array.replicate R.defs.size 0)) R.defs.size) s t)
      (fun e t => e.code ≠ .outOfFuel ∧ Took (R.defs.size + R.weight + sizesSum (sizeDefs R F order.toList (Array.replicate R.nodes.size 0) (Array.replicate R.defs.size 0)) R.defs.size) s t) := by
  have hR := hK.good
  obtain ⟨m1, m2⟩ := ho.members
  have g0 : ∀ v : Nat, (Array.replicate R.nodes.size Shape.none)[v]! = Shape.none := fun v => by
    simp only [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, Array.getElem?_replicate]
    split <;> rfl
  have h0 : Fewer R s.data.insts (Array.replicate R.nodes.size .none) (Array.replicate R.nodes.size 0) :=
    ⟨by simp, by simp, fun _ _ v _ => by rw [g0]; trivial, fun v => by rw [g0]; exact Nat.zero_le _, fun v _ => by rw [g0]; rfl, fun v => by rw [g0]; exact Nat.zero_le _⟩
  have hz : (sizeDefs R F order.toList (Array.replicate R.nodes.size 0) (Array.replicate R.defs.size 0))[R.defs.size]! = 0 := by
    rw [getElem!_neg _ _ (by rw [sizeDefs_size]; simp)]; rfl
  have hsum : (order.toList.map fun k => (sizeDefs R F order.toList (Array.replicate R.nodes.size 0) (Array.replicate R.defs.size 0))[k]!).sum =
      sizesSum (sizeDefs R F order.toList (Array.replicate R.nodes.size 0) (Array.replicate R.defs.size 0)) R.defs.size := by
    rw [total_array (fun k => (sizeDefs R F order.toList (Array.replicate R.nodes.size 0) (Array.replicate R.defs.size 0))[k]!) order, ho.size]
    exact ho.once (fun k => (sizeDefs R F order.toList (Array.replicate R.nodes.size 0) (Array.replicate R.defs.size 0))[k]!) hz
  have key := defsOf_takes (σ := TSt) hK order.toList (Array.replicate R.nodes.size .none) (Array.replicate R.nodes.size 0) (Array.replicate R.defs.size 0) h0 (by simp) m1 m2 fun k hk => hs k (m1 k hk)
  rw [hsum, ho.sum hR, ← weight_total, Array.length_toList, ho.size] at key
  unfold members
  refine Exec.get ((key s).mono (fun shapes t h => ⟨⟨⟨_, h.1⟩, fun k hk => ?_⟩, h.2⟩) fun _ _ h => h)
  refine Nat.le_trans (Nat.add_le_add_left (total_le _ _ fun v _ _ => ?_) _) (sizeDefs_held hR F hk order.toList _ _ (by simp) (by simp) m1 (ho.has hk) (hs k hk))
  unfold held
  split
  · next h0 => rw [h.1.none v h0]; exact Nat.zero_le _
  · exact h.1.few v

/-! ## The charge of all definitions -/

theorem chargeAll_runs : ∀ (ds : List TDef) (s : LoadSt TSt), s.cost ≤ loadBudget →
    Exec (chargeAll ds) s (fun _ t => t.work ≤ s.work + ds.length ∧ t.data = s.data ∧ t.pairs = s.pairs ∧ t.entries = s.entries + (ds.map TDef.size).sum ∧ t.cost ≤ loadBudget)
      (fun e t => e.code ≠ .outOfFuel ∧ t.work ≤ s.work + ds.length ∧ t.cost ≤ loadBudget)
  | [], s, h => Exec.pure ⟨Nat.le_refl _, rfl, rfl, rfl, h⟩
  | d :: ds, s, h => by
    unfold chargeAll
    refine Exec.tick fun t ht => Exec.charge (fun e he => ⟨by rw [he]; exact nofun, by have := ht.work; simp only [List.length_cons]; omega, by rw [ht.cost]; exact h⟩) fun hb => ?_
    refine (chargeAll_runs ds { t with entries := t.entries + d.size } hb).mono ?_ ?_
    · rintro _ u ⟨h1, h2, h3, h4, h5⟩
      exact ⟨by have := ht.work; simp only [List.length_cons] at *; omega, h2.trans ht.data, h3.trans ht.pairs, by rw [h4]; simp only [List.map_cons, List.sum_cons, ht.entries]; omega, h5⟩
    · rintro e u ⟨h1, h2, h3⟩
      exact ⟨h1, by have := ht.work; simp only [List.length_cons] at *; omega, h3⟩

/-! ## What decoding relies on -/

/-- What the steps before leave, and `Types.sound` asks for. -/
structure Laid (R : Resolved) (S F : Array Follow) (defs : Array TDef) (st st' : TSt) (closed : Array Nat) (shapes : Array Shape) : Prop where
  made : AllMade R S defs st
  size : defs.size = R.defs.size
  headed : Headed R defs st st'
  there : ClosedOk R st closed
  zero : ∀ e, e < R.defs.size → closed[e]! ≠ 0 → (R.defs[e]!).arity = 0
  sized : ∀ k, k < R.defs.size → (R.defs[k]!).count + total (fun v => (shapes[v]!).len) (R.defs[k]!).count (R.defs[k]!).base ≤ (defs[k]!).size
  shapes : ∃ count, Fewer R st'.insts shapes count

/-- The compiled types that the steps before give. -/
def Laid.types (R : Resolved) (defs : Array TDef) (st' : TSt) (closed : Array Nat) (shapes : Array Shape) : Types :=
  { defs, nodes := R.nodes, owner := R.owner, shapes, insts := st'.insts, terms := st'.terms, closed, syms := R.syms }

variable {F : Array Follow} {st' : TSt} {closed : Array Nat} {shapes : Array Shape}

theorem Laid.isAt (h : Laid R S F defs st st' closed shapes) {p : Pos} (hp : Valid R st p) : (Laid.types R defs st' closed shapes).isAt p = true := by
  obtain ⟨d1, d2, _, _⟩ := h.made.defs.same _ (h.made.ok.insts _ hp.1).d
  simp only [Types.isAt, Laid.types, (h.headed.same p.inst).1, d1, d2, h.headed.insts, Bool.and_eq_true, decide_eq_true_eq]
  exact ⟨⟨hp.1, hp.2.1⟩, hp.2.2⟩

theorem Laid.secretsAt (h : Laid R S F defs st st' closed shapes) (p : Pos) : (Laid.types R defs st' closed shapes).secretsAt S p = secOf S st p := by
  unfold Types.secretsAt secOf Laid.types
  simp only [(h.headed.same p.inst).2.1, h.headed.terms]
  rfl

theorem Laid.head (h : Laid R S F defs st st' closed shapes) {k : Nat} (hk : k < st.insts.size) : Valid R st (st'.insts[k]!).head ∧ secOf S st (st'.insts[k]!).head = secOf S st (rootOf defs st k) := by
  obtain ⟨l, hc⟩ := h.headed.heads k hk
  exact h.made.chain_ok hc (h.made.valid_root hk)

/-- A name is followed to the end of its chain, with as many `Secret`s around it. -/
theorem Laid.named (h : Laid R S F defs st st' closed shapes) {p : Pos} (hp : Valid R st p) {e : Nat} {args : Array Nat} (hn : R.nodes[p.node]! = .named e args) :
    ∃ k, k < st.insts.size ∧ (st.insts[k]!).d = e ∧ (let i := (Laid.types R defs st' closed shapes).insts[p.inst]!
      (Laid.types R defs st' closed shapes).insts[i.refs[p.node - ((Laid.types R defs st' closed shapes).defs[i.d]!).base]! - 1]!.head) = (st'.insts[k]!).head ∧ secOf S st (rootOf defs st k) = secOf S st p := by
  obtain ⟨k, h1, h2, h3, h4, _⟩ := h.made.next_named hp hn
  refine ⟨k, h3, h4, ?_, (h.made.next_ok hp h1).2.1⟩
  dsimp only [Laid.types]
  rw [(h.headed.same p.inst).1, (h.headed.same p.inst).2.2, (h.made.defs.same _ (h.made.ok.insts _ hp.1).d).1, h2, Nat.add_sub_cancel]

theorem Laid.whnf (h : Laid R S F defs st st' closed shapes) {p : Pos} (hp : Valid R st p) : Valid R st ((Laid.types R defs st' closed shapes).whnf p) ∧ secOf S st ((Laid.types R defs st' closed shapes).whnf p) = secOf S st p := by
  -- From a place that is no parameter.
  have go : ∀ {q : Pos}, Valid R st q → secOf S st q = secOf S st p → Valid R st (match (Laid.types R defs st' closed shapes).nodes[q.node]! with
      | .named _ _ => let i := (Laid.types R defs st' closed shapes).insts[q.inst]!; (Laid.types R defs st' closed shapes).insts[i.refs[q.node - ((Laid.types R defs st' closed shapes).defs[i.d]!).base]! - 1]!.head
      | _ => q) ∧ secOf S st (match (Laid.types R defs st' closed shapes).nodes[q.node]! with
      | .named _ _ => let i := (Laid.types R defs st' closed shapes).insts[q.inst]!; (Laid.types R defs st' closed shapes).insts[i.refs[q.node - ((Laid.types R defs st' closed shapes).defs[i.d]!).base]! - 1]!.head
      | _ => q) = secOf S st p := fun {q} hq hs => by
    have e : (Laid.types R defs st' closed shapes).nodes = R.nodes := rfl
    rw [e]
    split
    · next d args hn =>
      obtain ⟨k, h1, _, h3, h4⟩ := h.named hq hn
      rw [h3]
      have := h.head h1
      exact ⟨this.1, this.2.trans (h4.trans hs)⟩
    · exact ⟨hq, hs⟩
  unfold Types.whnf
  dsimp only
  cases hn : (Laid.types R defs st' closed shapes).nodes[p.node]! with
  | param q =>
    have hn' : R.nodes[p.node]! = .param q := hn
    have hx := h.made.next_ok hp (h.made.next_param hn')
    have e : ((Laid.types R defs st' closed shapes).terms[((Laid.types R defs st' closed shapes).insts[p.inst]!).args[q]!]!).pos = (st.terms[(st.insts[p.inst]!).args[q]!]!).pos := by
      dsimp only [Laid.types]; rw [(h.headed.same p.inst).2.1, h.headed.terms]
    simp only [e]
    exact go hx.1 hx.2.1
  | named d args => have := go hp rfl; simp only [hn] at this ⊢; exact this
  | _ => have := go hp rfl; simp only [hn] at this ⊢; exact this

/-- **Decoding goes from places that are there to places that are there.** -/
theorem Laid.sound (h : Laid R S F defs st st' closed shapes) : (Laid.types R defs st' closed shapes).sound S = true := by
  have hK := h.made.known
  have hsize : (Laid.types R defs st' closed shapes).insts.size = st.insts.size := h.headed.insts
  unfold Types.sound
  simp only [Bool.and_eq_true, List.all_eq_true, List.mem_range, Bool.or_eq_true, beq_iff_eq]
  refine ⟨fun i hi j hj => ?_, fun k hk => ?_⟩
  · rw [hsize] at hi
    have hio := h.made.ok.insts i hi
    obtain ⟨d1, d2, _, _⟩ := h.made.defs.same _ hio.d
    have e1 : ((Laid.types R defs st' closed shapes).defs[((Laid.types R defs st' closed shapes).insts[i]!).d]!).base = (R.defs[(st.insts[i]!).d]!).base := by dsimp only [Laid.types]; rw [(h.headed.same i).1, d1]
    have e2 : ((Laid.types R defs st' closed shapes).defs[((Laid.types R defs st' closed shapes).insts[i]!).d]!).count = (R.defs[(st.insts[i]!).d]!).count := by dsimp only [Laid.types]; rw [(h.headed.same i).1, d2]
    rw [e2] at hj
    rw [e1]
    generalize hvd : (R.defs[(st.insts[i]!).d]!).base + j = v
    have hv : (R.defs[(st.insts[i]!).d]!).Has v := ⟨by omega, by omega⟩
    have hp : Valid R st ⟨v, i⟩ := ⟨hi, hv⟩
    have hvn := hK.good.inside hio.d hv
    have hmost := h.made.ok.secrets i hi v hv
    have hw := h.whnf hp
    have part : ∀ a ∈ (R.nodes[v]!).parts, Valid R st ⟨a, i⟩ := fun a ha => ⟨hi, (hK.good.part hio.d hv ha).1⟩
    unfold Types.placeOk
    simp only [Bool.and_eq_true, decide_eq_true_eq, h.secretsAt]
    refine ⟨⟨hmost, ?_⟩, ?_⟩
    · have en : (Laid.types R defs st' closed shapes).nodes = R.nodes := rfl
      simp only [en]
      cases hn : R.nodes[v]! with
      | param q => simp only [Bool.and_eq_true, decide_eq_true_eq]; exact ⟨h.isAt hw.1, Nat.le_of_eq hw.2⟩
      | named e args =>
        simp only [Bool.and_eq_true, decide_eq_true_eq]
        refine ⟨⟨h.isAt hw.1, Nat.le_of_eq hw.2⟩, ?_⟩
        -- A variant written as the whole type of a definition is where its name ends.
        obtain ⟨k, k1, k2, k3, _⟩ := h.named hp hn
        have hne := (hK.good.node hio.d hv).named e args hn
        have er : ((Laid.types R defs st' closed shapes).defs[e]!).root = (R.defs[e]!).root := (h.made.defs.same e hne.1).2.2.1
        rw [er]
        cases hroot : R.nodes[(R.defs[e]!).root]! with
        | variant c ms =>
          have hwn : (Laid.types R defs st' closed shapes).whnf ⟨v, i⟩ = (st'.insts[k]!).head := by
            unfold Types.whnf
            simp only [en, hn]
            exact k3
          obtain ⟨l, hc⟩ := h.headed.heads k k1
          have hr : rootOf defs st k = ⟨(R.defs[e]!).root, k⟩ := by unfold rootOf; rw [h.made.root k1, k2]
          have hstop : nextPos R defs st (rootOf defs st k) = none := h.made.next_none (by rw [hr]; simp [hroot]) (by rw [hr]; simp [hroot])
          have := (hc.unique (.stop hstop)).2
          rw [hwn, this, hr]
          have ed : ((Laid.types R defs st' closed shapes).insts[k]!).d = e := by dsimp only [Laid.types]; rw [(h.headed.same k).1, k2]
          simp [ed]
        | _ => simp
      | wrap w a =>
        have ha := part a (by rw [hn]; simp [Node.parts])
        cases w with
        | secret =>
          simp only [Bool.and_eq_true, decide_eq_true_eq]
          exact ⟨h.isAt ha, Nat.le_of_eq (sec_secret hK hvn hn hmost).symm⟩
        | _ => exact h.isAt ha
      | result e a => simp only [Bool.and_eq_true]; exact ⟨h.isAt (part e (by rw [hn]; simp [Node.parts])), h.isAt (part a (by rw [hn]; simp [Node.parts]))⟩
      | _ => rfl
    · -- The members.
      obtain ⟨count, hF⟩ := h.shapes
      have hs := hF.ok _ hio.d v hv
      have home : ∀ {env : Option Nat} {ty : Nat}, Home R st'.insts (st.insts[i]!).d env ty → (Laid.types R defs st' closed shapes).isAt ⟨ty, env.getD i⟩ = true := fun {env ty} hh => by
        cases env with
        | none => exact h.isAt ⟨hi, hh⟩
        | some j => unfold Home at hh; simp only at hh; rw [h.headed.insts, (h.headed.same j).1] at hh; exact h.isAt hh
      have es : (Laid.types R defs st' closed shapes).shapes = shapes := rfl
      simp only [es]
      cases hsh : shapes[v]! with
      | none => rfl
      | record cl fs index rq =>
        rw [hsh] at hs
        simp only [Bool.and_eq_true, Array.all_eq_true', List.all_eq_true, decide_eq_true_eq]
        refine ⟨fun f hf => home (hs.1 f hf), fun x hx => ?_⟩
        exact hs.2 x.1 x.2 (Std.HashMap.mem_toList_iff_getElem?_eq_some.mp hx)
      | variant cl cs index =>
        rw [hsh] at hs
        simp only [Array.all_eq_true', Bool.and_eq_true, Bool.or_eq_true, beq_iff_eq]
        intro c hc
        obtain ⟨c1, c2⟩ := hs c hc
        refine ⟨?_, fun a ha => home (c2 a ha)⟩
        cases hr : c.recordCase with
        | false => exact .inl rfl
        | true => exact .inr (c1 hr)
  · have hk' : k < R.defs.size := by rw [← h.size]; exact hk
    by_cases hc : closed[k]! = 0
    · exact .inl hc
    · right
      obtain ⟨c, h1, h2, h3, _⟩ := h.there k hk' (h.zero k hk' hc)
      have e : (Laid.types R defs st' closed shapes).closed[k]! - 1 = c := by dsimp only [Laid.types]; rw [h1, Nat.add_sub_cancel]
      rw [e]
      have : ((Laid.types R defs st' closed shapes).defs[k]!).root = (rootOf defs st c).node := by dsimp only [Laid.types, rootOf]; rw [h3]
      rw [this]
      exact h.isAt (h.made.valid_root h2)

end Haus.Compiled
