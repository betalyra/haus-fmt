import Haus.Compiled.Proofs.TypePieces

/-!
# The types of every schema are as decoding relies on (core §9 item 8, §14)

`buildTypes_runs`: for all files that the parser gives (`File.Parsed`), the
compiled types satisfy `Types.sound`, which was a check at the end of
`compileTypes` before this was proven; no loop ends by its fuel; and the
steps are at most `6400` for each definition, parameter, node, member, argument
and imported name written (`allWeight`) and `270` for each entry of the load
cost, whether loading ends or fails.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

variable {σ : Type} {R : Resolved} {S F : Array Follow} {defs : Array TDef}

/-! ## `follow` builds nothing -/

/-- Nothing is charged and nothing built. -/
def Still {α : Type} (x : M σ α) : Prop := ∀ s, Exec x s (fun _ t => t.entries = s.entries ∧ t.pairs = s.pairs ∧ t.data = s.data) (fun _ t => t.entries = s.entries ∧ t.pairs = s.pairs ∧ t.data = s.data)

theorem Still.pure {α : Type} {a : α} : Still (Pure.pure a : M σ α) := fun _ => ⟨rfl, rfl, rfl⟩
theorem Still.throw {α : Type} {e : Err} : Still (throw e : M σ α) := fun _ => ⟨rfl, rfl, rfl⟩
theorem Still.tick {n : Nat} : Still (tick n : M σ Unit) := fun _ => ⟨rfl, rfl, rfl⟩
theorem Still.bind {α β : Type} {x : M σ α} {f : α → M σ β} (hx : Still x) (hf : ∀ a, Still (f a)) : Still (x >>= f) := fun s =>
  Exec.bind ((hx s).mono (fun a t h => (hf a t).mono (fun _ _ h' => ⟨h'.1.trans h.1, h'.2.1.trans h.2.1, h'.2.2.trans h.2.2⟩) (fun _ _ h' => ⟨h'.1.trans h.1, h'.2.1.trans h.2.1, h'.2.2.trans h.2.2⟩)) (fun _ _ h => h))
theorem Still.ite {α : Type} {c : Prop} [Decidable c] {x y : M σ α} (hx : Still x) (hy : Still y) : Still (if c then x else y) := by
  split
  · exact hx
  · exact hy

theorem follow_still (R : Resolved) (thru : Bool) : Still (follow R thru : M σ _) := by
  have loop : ∀ m stack s, Still (followLoop R thru m stack s : M σ _) := by
    intro m
    induction m with
    | zero =>
      intro stack s
      cases stack with
      | nil => exact .pure
      | cons => exact .throw
    | succ m ih =>
      intro stack s
      cases stack with
      | nil => exact .pure
      | cons v stack =>
        unfold followLoop
        refine .bind .tick fun _ => ?_
        split
        · exact ih _ _
        · exact .ite .throw (ih _ _)
  have all : ∀ vs s, Still (followAll R thru vs s : M σ _) := by
    intro vs
    induction vs with
    | nil => intro s; exact .pure
    | cons v vs ih =>
      intro s
      unfold followAll
      exact .bind .tick fun _ => .ite (ih _) (.bind (loop _ _ _) fun _ => ih _)
  unfold follow
  exact .bind (all _ _) fun _ => .pure

theorem follow_takes (hR : R.Good) (thru : Bool) : StepsLe (follow R thru : M σ _) (3 * R.nodes.size) fun out => ∀ v, v < R.nodes.size → Followed R thru v out[v]! := fun s => by
  have h1 := follow_ok (σ := σ) (thru := thru) hR.bounded s
  have h2 := follow_still (σ := σ) R thru s
  unfold Exec at *
  cases he : follow R thru s with
  | ok out t => rw [he] at h1 h2; exact ⟨h1.2.1, h1.2.2.1, h2.1, h2.2.1, h2.2.2⟩
  | error e t => rw [he] at h1 h2; exact ⟨h1.1, h1.2.1, h2.1, h2.2.1, h2.2.2⟩

/-! ## The sizes that were charged -/

theorem sizeDefs_ge (R : Resolved) (F : Array Follow) {k : Nat} (hk : k < R.defs.size) : ∀ (ks : List Nat) (count out : Array Nat), out.size = R.defs.size → k ∈ ks →
    (R.defs[k]!).count ≤ (sizeDefs R F ks count out)[k]! ∨ 2 ^ 26 ≤ (sizeDefs R F ks count out)[k]!
  | [], _, _, _, h => nomatch h
  | j :: ks, count, out, ho, h => by
    unfold sizeDefs
    dsimp only
    by_cases hm : k ∈ ks
    · exact sizeDefs_ge R F hk ks _ _ (by simp [ho]) hm
    · have : k = j := (List.mem_cons.mp h).resolve_right hm
      subst this
      rw [sizeDefs_other R F ks _ _ hm, state_set (by rw [ho]; exact hk), ite_eq_left rfl]
      exact sizeNodes_ge R F _ _ _ _

/-- After the charge every size is small, so nothing was saturated. -/
theorem sizes_charged {order : Array Nat} (ho : Orders R.defs.size order) {sizes : Array Nat} (hs : sizes = sizeDefs R F order.toList (Array.replicate R.nodes.size 0) (Array.replicate R.defs.size 0))
    (hd : WithSizes R sizes defs) (hsum : entryWeight * (defs.toList.map TDef.size).sum ≤ loadBudget) :
    SameDefs R defs ∧ (∀ k, k < R.defs.size → sizes[k]! < 2 ^ 26) ∧ sizesSum sizes R.defs.size = (defs.toList.map TDef.size).sum := by
  have e : sizesSum sizes R.defs.size = (defs.toList.map TDef.size).sum := by
    rw [total_array TDef.size defs, hd.size]
    exact Nat.le_antisymm (total_le _ _ fun u _ hu => by rw [hd.get u (by omega)]; exact Nat.le_refl _) (total_le _ _ fun u _ hu => by rw [hd.get u (by omega)]; exact Nat.le_refl _)
  have small : ∀ k, k < R.defs.size → sizes[k]! < 2 ^ 26 := fun k hk => by
    have : sizes[k]! ≤ sizesSum sizes R.defs.size := by
      have := total_part (fun k => sizes[k]!) (m := R.defs.size) (v := 0) (m' := 1) (v' := k) (Nat.zero_le _) (by omega)
      simp only [total, Nat.add_zero] at this; exact this
    simp only [entryWeight, loadBudget] at hsum; omega
  refine ⟨⟨fun k hk => by rw [hd.get k hk]; exact ⟨rfl, rfl, rfl, rfl⟩, fun k hk => ?_⟩, small, e⟩
  rw [hd.get k hk]
  have := sizeDefs_ge R F hk order.toList (Array.replicate R.nodes.size 0) (Array.replicate R.defs.size 0) (by simp) (ho.has hk)
  rw [← hs] at this
  have := small k hk
  show (R.defs[k]!).count ≤ sizes[k]!
  omega

theorem nodes_le_weight (R : Resolved) : R.nodes.size ≤ R.weight := by
  rw [weight_total]
  have := total_le (f := fun _ => 1) (g := nodeCost R) R.nodes.size 0 fun u _ _ => by unfold nodeCost; omega
  rw [total_const] at this; omega

theorem Exec.rises {α : Type} {x : TM α} {s : LoadSt TSt} {Q : α → LoadSt TSt → Prop} {E : Err → LoadSt TSt → Prop} (h : Exec x s Q E) (hx : Rising x) :
    Exec x s (fun a t => Q a t ∧ s.entries ≤ t.entries) (fun e t => E e t ∧ s.entries ≤ t.entries) := by
  have := hx s
  unfold Exec at *
  cases hr : x s <;> rw [hr] at h this <;> exact ⟨h, this⟩

theorem instances_rising (R : Resolved) (defs : Array TDef) (F : Facts) : Rising (instances R defs F) := by
  have first : ∀ ds k closed, Rising (closedInsts ds k closed) := by
    intro ds
    induction ds with
    | nil => intro _ _; exact .pure
    | cons d ds ih =>
      intro k closed
      unfold closedInsts
      exact .bind .tick fun _ => .ite (.bind (fun _ => Nat.le_refl _) fun _ => ih _ _) (ih _ _)
  have rest : ∀ closed m i, Rising (expandFrom R defs F closed m i) := by
    intro closed m
    induction m with
    | zero => intro _; exact .throw
    | succ m ih =>
      intro i
      unfold expandFrom
      exact .bind .tick fun _ => .get fun _ => .ite .pure (.bind (expand_rising _ _ _ _ _) fun _ => ih _)
  unfold instances
  exact .bind (first _ _ _) fun _ => .bind (rest _ _ _) fun _ => .pure

/-! ## All of it -/

/-- How `buildTypes` ends or fails, from `s` on, with files that weigh `W`: the steps are paid by the files and the load cost. -/
structure PaidFor (W : Nat) (s t : LoadSt TSt) : Prop where
  work : t.work ≤ s.work + 6400 * W + 270 * t.entries + 1
  cost : t.cost ≤ loadBudget

/-- What the compiled types are made of, when they are there. -/
def Types.Made (T : Types) (S : Array Follow) (t : LoadSt TSt) : Prop :=
  ∃ (R : Resolved) (F : Array Follow) (defs : Array TDef) (st st' : TSt) (closed : Array Nat) (shapes : Array Shape), T = Laid.types R defs st' closed shapes ∧ Laid R S F defs st st' closed shapes ∧
    made R st ≤ R.nodes.size + t.entries ∧ sizesIn defs st' ≤ t.entries

theorem buildTypes_runs {units : Array SUnit} (hp : ∀ u ∈ units, u.file.Parsed) (lenient : Bool) {s : LoadSt TSt} (h0 : s.data = {}) (hc : s.cost ≤ loadBudget) :
    Exec (buildTypes units lenient) s (fun r t => (r.1.Made r.2 t ∧ r.1.defs.size ≤ allWeight units ∧ r.1.pieces ≤ 3160 * allWeight units + 1050 * t.entries + 4) ∧ PaidFor (allWeight units) s t) (fun e t => e.code ≠ .outOfFuel ∧ PaidFor (allWeight units) s t) := by
  have bad : ∀ {k : Nat} (e : Err) (t : LoadSt TSt), k ≤ 6400 * allWeight units → e.code ≠ .outOfFuel → Took k s t → e.code ≠ .outOfFuel ∧ PaidFor (allWeight units) s t := fun e t hk he ht =>
    ⟨he, by have := ht.work; omega, by rw [ht.cost]; exact hc⟩
  unfold buildTypes
  refine Exec.takes (declare_takes hp) (fun e t he ht => bad e t (by omega) he ht) fun r t1 h1 k1 => ?_
  obtain ⟨defs0, scopes⟩ := r
  obtain ⟨a1, a2, a3, a4⟩ := h1
  dsimp only at a1 a2 a3 a4 ⊢
  refine Exec.takes ((resolve_takes a1 a2 a4).makes (resolve_makes _ _ _ _)) (fun e t he ht => bad e t (by omega) he (k1.trans ht)) fun R t2 h2 k2 => ?_
  obtain ⟨⟨hR, b1, b2, b3⟩, p2⟩ := h2
  have hn := nodes_le_weight R
  have k2 := (k1.trans k2).mono (m := 4 * allWeight units) (by omega)
  refine Exec.takes (follow_takes hR true) (fun e t he ht => bad e t (by omega) he (k2.trans ht)) fun S t3 hS k3 => ?_
  have k3 := (k2.trans k3).mono (m := 13 * allWeight units) (by omega)
  refine Exec.takes (follow_takes hR false) (fun e t he ht => bad e t (by omega) he (k3.trans ht)) fun F t4 hF k4 => ?_
  have k4 := (k3.trans k4).mono (m := 22 * allWeight units) (by omega)
  refine Exec.takes (starts_takes R) (fun e t he ht => bad e t (by omega) he (k4.trans ht)) fun first t5 hf k5 => ?_
  have k5 := (k4.trans k5).mono (m := 25 * allWeight units) (by omega)
  have e1 : (6 * maxDepth + 3) * R.nodes.size = 1551 * R.nodes.size := rfl
  have e2 : maxDepth * R.nodes.size = 258 * R.nodes.size := rfl
  refine Exec.takes (checkGrowth_takes hR hf.2 b3) (fun e t he ht => bad e t (by omega) he (k5.trans ht)) fun _ t6 _ k6 => ?_
  have k6 := (k5.trans k6).mono (m := 4690 * allWeight units) (by omega)
  refine Exec.takes (spreadOrder_takes hR F) (fun e t he ht => bad e t (by omega) he (k6.trans ht)) fun order t7 ho k7 => ?_
  have k7 := (k6.trans k7).mono (m := 4720 * allWeight units) (by omega)
  refine Exec.takes (sizes_takes hR F ho) (fun e t he ht => bad e t (by omega) he (k7.trans ht)) fun defs t8 hd k8 => ?_
  have k8 := (k7.trans k8).mono (m := 4730 * allWeight units) (by omega)
  have hds : defs.toList.length = R.defs.size := by rw [Array.length_toList]; exact hd.size
  -- The charge.
  refine Exec.bind (((chargeAll_runs defs.toList t8 (by rw [k8.cost]; exact hc)).mono ?_ ?_))
  rotate_left
  · rintro e t ⟨g1, g2, g3⟩
    exact ⟨g1, by have := k8.work; omega, g3⟩
  rintro _ t9 ⟨g1, g2, g3, g4, g5⟩
  obtain ⟨hD, hsmall, hsum⟩ := sizes_charged ho rfl hd (by have := g5; simp only [LoadSt.cost, g4, Nat.mul_add] at this; omega)
  have hK : Known2 R S := ⟨hR, hS⟩
  have w8 := k8.work
  refine Exec.takes (facts_takes hR hf.2 S) (fun e t he ht => ⟨he, by have := ht.work; have := ht.entries; omega, by rw [ht.cost]; exact g5⟩) fun Fa t10 hFa k10 => ?_
  have w10 := k10.work
  -- The instances.
  have h10 : t10.data = {} := by rw [k10.data, g2, k8.data]; exact h0
  refine Exec.bind ((((instances_runs hK hf.2 hd.size hD hFa h10 (by rw [k10.cost]; exact g5)).rises (instances_rising _ _ _)).and
    ((instances_paid (defs := defs) R Fa h10 (by rw [k10.entries, g4]; exact Nat.le_add_left _ _)).and (instances_makes R defs Fa t10))).mono ?_ ?_)
  rotate_left
  · rintro e t ⟨⟨⟨c1, c2, c3⟩, _⟩, _, _⟩
    have : (maxDepth + 2) * (R.nodes.size + t.entries) = 260 * R.nodes.size + 260 * t.entries := Nat.mul_add 260 _ _
    exact ⟨c1, by omega, c3⟩
  rintro closed t11 ⟨⟨⟨c1, c2, c3, c4⟩, c5⟩, c6, _, p11⟩
  have p0 : t10.data.pieces = 0 := by rw [h10]; rfl
  have e3 : (maxDepth + 2) * (R.nodes.size + t11.entries) = 260 * R.nodes.size + 260 * t11.entries := Nat.mul_add 260 _ _
  have hM : AllMade R S defs t11.data := ⟨hK, hD, c1.ok⟩
  have hB := c1.bank
  have hfew := hB.insts
  refine Exec.bind ((instHeads_runs hM hF).mono ?_ ?_)
  rotate_left
  · rintro e t ⟨d1, d2, d3, d4⟩
    exact ⟨d1, by omega, by simp only [LoadSt.cost, d3, d4]; exact hB.cost⟩
  rintro _ t12 ⟨d1, d2, d3, d4⟩
  -- The members.
  have hcop : Copying.Ok R F { R, defs, heads := F, insts := t12.data.insts, closed } := by
    refine ⟨rfl, hR, hD, rfl, fun e he ha => ?_⟩
    obtain ⟨c, j1, j2, j3, _⟩ := c1.closed e he ha
    have eh : Copying.head { R, defs, heads := F, insts := t12.data.insts, closed } e = (t12.data.insts[c]!).head := by unfold Copying.head; dsimp only; rw [j1, Nat.add_sub_cancel]
    rw [eh]
    obtain ⟨l, hch⟩ := d1.heads c j2
    have hv := (hM.chain_ok hch (hM.valid_root j2)).1
    refine ⟨by rw [d1.insts]; exact hv.1, by dsimp only; rw [(d1.same _).1]; exact hv.2, ?_⟩
    have er : rootOf defs t11.data c = ⟨(R.defs[e]!).root, c⟩ := by unfold rootOf; rw [hM.root j2, j3]
    have hvr : Valid R t11.data ⟨(R.defs[e]!).root, c⟩ := er ▸ hM.valid_root j2
    have hfr := hF _ (hR.inside he (hR.root he))
    obtain ⟨l', e', hch', hal⟩ := (hM.follow_chain hfr hvr).1 (by
      cases hq : (F[(R.defs[e]!).root]!).param with
      | none => rfl
      | some q => have := followed_param hR hfr he (hR.root he) hq; omega)
    rw [er] at hch
    rw [(hch.unique hch').2]; exact hal
  have hle : (defs.toList.map TDef.size).sum ≤ t12.entries := by have := k10.entries; omega
  refine Exec.bind (((members_runs hcop ho hsmall).and (members_makes R defs F closed order t12)).mono ?_ ?_)
  rotate_left
  · rintro e t ⟨⟨f1, f2⟩, _⟩
    rw [hsum] at f2
    have := f2.work; have := f2.entries
    exact ⟨f1, by omega, by rw [f2.cost]; simp only [LoadSt.cost, d3, d4]; exact hB.cost⟩
  rintro shapes t13 ⟨⟨⟨⟨count, f1⟩, f3⟩, f2⟩, _, p13⟩
  rw [hsum] at f2
  have w13 := f2.work; have e13 := f2.entries
  refine Exec.get (Exec.pure ⟨⟨⟨R, F, defs, t11.data, t12.data, closed, shapes, by unfold Laid.types; rw [f2.data], ⟨hM, hd.size, d1, c1.closed, c3, fun k hk => by rw [hd.get k hk]; exact f3 k hk, ⟨count, f1⟩⟩, by have := hB.made; omega,
    by rw [sizesIn_same d1.insts fun k => (d1.same k).1]; omega⟩, by show defs.size ≤ _; rw [hd.size]; omega, ?_⟩, by omega, ?_⟩)
  · -- The pieces.
    have q1 := d1.pieces
    have q2 : t13.data = t12.data := f2.data
    have q3 := hd.size
    rw [q2] at p13
    unfold Resolved.pieces at p2
    unfold TSt.pieces at q1 p11 p13 p0
    show defs.size + piecesOf Node.pieces R.nodes + R.owner.size + piecesOf Shape.pieces shapes + piecesOf Inst.pieces t13.data.insts + t13.data.terms.size + closed.size + R.syms.size ≤ _
    rw [q2]
    omega
  rw [f2.cost]; simp only [LoadSt.cost, d3, d4]; exact hB.cost

end Haus.Compiled
