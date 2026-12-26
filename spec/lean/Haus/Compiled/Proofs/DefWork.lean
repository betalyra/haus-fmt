import Haus.Compiled.Proofs.PatternWork

/-!
# The work of loading the definitions of a file (rules.md §8.2)

`loadDefs_text`: the character sets, functions and named patterns of a file
take at most a constant number of steps for each character of its text, with
the logarithm of sorting its sets, and for what they are charged, whether
loading ends or fails. It is for files whose types have no rules; files with
rules are in `FileLoading.lean` (`loadRules_runs`).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

theorem Exec.known {σ α : Type} {x : M σ α} {s : LoadSt σ} {Q : α → LoadSt σ → Prop} {E : Err → LoadSt σ → Prop} (h : Exec x s Q E) : Exec x s (fun a t => Q a t ∧ x s = .ok a t) E := by
  unfold Exec at *
  cases hx : x s with
  | ok a t => rw [hx] at h; exact ⟨h, rfl⟩
  | error e t => rw [hx] at h; exact h

/-- The sets of a definition, and that it is no type with a rule. -/
def DefFits (L : Nat) : Def → Prop
  | .type d => d.rule = none
  | .chars _ _ _ => True
  | .fn _ _ _ e => ExpSets L e
  | .pat _ _ p cs => PatSets L p ∧ CondSets L cs

theorem Def.weight_pos (d : Def) : 1 ≤ d.weight := by cases d <;> simp only [Def.weight] <;> omega

/-- What loading a definition takes at most. -/
def defCost (L : Nat) (d : Def) : Nat := 1010 * (d.weight * (L + 12))

theorem CItem.weight_pos (x : CItem) : 1 ≤ x.weight := by cases x <;> simp only [CItem.weight] <;> omega

theorem loadDef_runs {T : Types} {u : Nat} {file : File} {skip : Std.HashSet Nat} {ids : Std.HashMap Nat Nat} {L k : Nat} {d : Def} {pre : List Def} {st : Defined} {named : Array PTree} (h : DefsOk u pre st named)
    {s : LoadSt FileSt} (hs : FnsFit s.data) (hf : ∀ (f : String) i, st.fns.get? f = some i → i < s.data.fns.size) (hd : DefFits L d) :
    Exec (loadDef T u file skip ids k d st) s (fun st' t => PaidBy (defCost L d - 1) s t ∧ ∀ (f : String) i, st'.fns.get? f = some i → i < t.data.fns.size) (fun _ t => Spent (defCost L d - 1) s t) := by
  have hw := d.weight_pos
  have hbig : 12 * d.weight + d.weight * L = d.weight * (L + 12) := by rw [Nat.mul_add, Nat.mul_comm d.weight 12]; omega
  cases d with
  | type d =>
    have hr : d.rule = none := hd
    unfold loadDef loadTypeRule
    dsimp only
    rw [hr]
    have done : Exec (pure st : RM Defined) s (fun st' t => PaidBy (defCost L (.type d) - 1) s t ∧ ∀ (f : String) i, st'.fns.get? f = some i → i < t.data.fns.size) (fun _ t => Spent (defCost L (.type d) - 1) s t) :=
      Exec.pure ⟨.refl hs, hf⟩
    split
    · split
      · exact Exec.bind (Exec.throw (PaidBy.refl hs).spent)
      · exact done
    · exact done
  | chars name off items =>
    have h1 := sumOf_size CItem.weight CItem.weight_pos items
    have hc : items.size + 1000 ≤ defCost L (.chars name off items) - 1 := by unfold defCost; simp only [Def.weight] at *; omega
    unfold loadDef
    refine Exec.bind ((loadChars_costs (n := 0) _ items off s hs (Nat.zero_le _)).mono (fun a t g => Exec.pure ⟨g.2.mono hc, fun f i hi => Nat.lt_of_lt_of_le (hf f i hi) g.2.fns⟩) fun _ _ g => g.mono hc)
  | fn name off ps e =>
    have hc : ps.size + e.weight * (L + 6) + 2 ≤ defCost L (.fn name off ps e) - 1 := by
      unfold defCost; simp only [Def.weight, Nat.add_mul, Nat.mul_add] at *; omega
    unfold loadDef
    refine Exec.bind ((loadFn_costs (n := s.data.fns.size) (env := { unit := u, names := st.names, fns := st.fns, pats := st.defs }) hf name off ps e hd hs (Nat.le_refl _)).mono (fun a t g => Exec.pure ⟨g.2.mono hc, fun f i hi => ?_⟩) fun _ _ g => g.mono hc)
    dsimp only at hi
    rw [Std.HashMap.get?_eq_getElem?, Std.HashMap.getElem?_insert] at hi
    split at hi
    · cases hi; exact g.1
    · exact Nat.lt_of_lt_of_le (hf f i (by rw [Std.HashMap.get?_eq_getElem?]; exact hi)) g.2.fns
  | pat name off body conds =>
    have hc : body.weight * (L + 10) + sumOf Cond.weight conds * (L + 6) + 1 ≤ defCost L (.pat name off body conds) - 1 := by
      unfold defCost; simp only [Def.weight, Nat.add_mul, Nat.mul_add] at *; omega
    unfold loadDef
    refine Exec.bind ((loadPat_costs (n := s.data.fns.size) (env := { unit := u, names := st.names, fns := st.fns, pats := st.defs }) h.env.ok hf off body conds hd.1 hd.2 s hs (Nat.le_refl _)).mono (fun a t g => ?_) fun _ _ g => g.mono hc)
    obtain ⟨P, use⟩ := a
    exact Exec.pure ⟨g.2.mono hc, fun f i hi => Nat.lt_of_lt_of_le (hf f i hi) g.2.fns⟩

/-- **The definitions of a file**, in their order. -/
theorem loadDefs_runs {T : Types} {u : Nat} {file : File} {skip : Std.HashSet Nat} {ids : Std.HashMap Nat Nat} {L : Nat} : ∀ (ds pre : List Def) (k : Nat) (st : Defined) (named : Array PTree) (s : LoadSt FileSt),
    DefsOk u pre st named → FnsFit s.data → (∀ (f : String) i, st.fns.get? f = some i → i < s.data.fns.size) → (∀ d ∈ ds, DefFits L d) →
    Exec (loadDefs T u file skip ids ds k st) s (fun _ t => PaidBy (ds.map (defCost L)).sum s t) (fun _ t => Spent (ds.map (defCost L)).sum s t)
  | [], _, _, _, _, s, _, hs, _, _ => Exec.pure (.refl hs)
  | d :: ds, pre, k, st, named, s, h, hs, hf, hd => by
    have hc : 1 ≤ defCost L d := by
      have : 0 < d.weight * (L + 12) := Nat.mul_pos d.weight_pos (Nat.succ_pos _)
      unfold defCost; omega
    -- One definition, then the others.
    have go : ∀ (st0 : Defined), DefsOk u pre st0 named → st0.fns = st.fns → ∀ t, Took 1 s t →
        Exec (loadDef T u file skip ids k d st0 >>= fun st => loadDefs T u file skip ids ds (k + 1) st) t (fun _ t => PaidBy ((d :: ds).map (defCost L)).sum s t) (fun _ t => Spent ((d :: ds).map (defCost L)).sum s t) := by
      intro st0 h0 hfns t ht
      have p1 : PaidBy 1 s t := ⟨by have := ht.work; rw [ht.data, ht.entries, ht.pairs]; omega, by rw [ht.data]; exact hs, by rw [ht.data]; exact Nat.le_refl _, ht.later⟩
      refine Exec.bind ((loadDef_runs h0 p1.fit (fun f i hi => by rw [ht.data]; exact hf f i (by rw [← hfns]; exact hi)) (hd d List.mem_cons_self)).known.mono (fun st' t' g => ?_) fun _ t' g => (p1.then g).mono (by simp only [List.map_cons, List.sum_cons]; omega))
      obtain ⟨⟨g1, g2⟩, g3⟩ := g
      obtain ⟨named', h'⟩ := loadDef_ok h0 g3
      refine (loadDefs_runs ds (pre ++ [d]) (k + 1) st' named' t' h' g1.fit g2 fun e he => hd e (List.mem_cons_of_mem _ he)).mono (fun _ v q => ?_) fun _ v q => ?_
      · exact ((p1.trans g1).trans q).mono (by simp only [List.map_cons, List.sum_cons]; omega)
      · exact ((p1.trans g1).then q).mono (by simp only [List.map_cons, List.sum_cons]; omega)
    unfold loadDefs
    refine Exec.tick fun t ht => ?_
    obtain ⟨names, fns, defs, taken, rules, pats, own⟩ := st
    have bad : Spent ((d :: ds).map (defCost L)).sum s t := by
      have := ht.work
      unfold Spent
      rw [ht.entries, ht.pairs]
      simp only [List.map_cons, List.sum_cons]; omega
    dsimp only
    cases hdn : d.named with
    | none => exact go _ ⟨h.env, h.pats, h.rules⟩ rfl t ht
    | some x =>
      obtain ⟨n, off⟩ := x
      dsimp only
      unfold need
      split
      · exact go { names, fns, defs, taken := taken.insert n, rules, pats, own } ⟨h.env, h.pats, h.rules⟩ rfl t ht
      · exact Exec.bind (Exec.throw bad)

/-! ## The logarithm, from the text -/

theorem lookupSteps_mono {a b : Nat} (h : a ≤ b) : lookupSteps a ≤ lookupSteps b := by
  unfold lookupSteps
  split
  · split <;> omega
  · split
    · omega
    · have h1 := Nat.log2_self_le (n := a - 1) (by omega)
      have h2 : (a - 1).log2 ≤ (b - 1).log2 := (Nat.le_log2 (by omega)).mpr (by omega)
      omega

theorem sumOf_mem {γ : Type} (f : γ → Nat) {xs : Array γ} {x : γ} (h : x ∈ xs) : f x ≤ sumOf f xs := by
  have : ∀ l : List γ, x ∈ l → f x ≤ (l.map f).sum := by
    intro l
    induction l with
    | nil => intro h; cases h
    | cons y l ih =>
      intro h
      simp only [List.map_cons, List.sum_cons]
      rcases List.mem_cons.mp h with rfl | h
      · omega
      · have := ih h; omega
  exact this _ (Array.mem_toList_iff.mpr h)

theorem expSets_weight {e : Exp} {W : Nat} (h : e.weight ≤ W) : ExpSets (lookupSteps W) e := fun x hx a ls hs => by
  subst hs
  have h1 := sumOf_mem ENode.weight hx
  have h2 := sumOf_size ELit.weight ELit.weight_pos ls
  simp only [ENode.weight] at h1
  unfold Exp.weight at h
  exact lookupSteps_mono (by omega)

theorem patSets_weight {p : Pat} {W : Nat} (h : p.weight ≤ W) : PatSets (lookupSteps W) p := fun x hx c a lo hi hs => by
  subst hs
  have h1 := sumOf_mem PNode.weight hx
  simp only [PNode.weight] at h1
  unfold Pat.weight at h
  exact ⟨expSets_weight (by omega), expSets_weight (by omega)⟩

theorem defFits_weight {d : Def} {W : Nat} (h : d.weight ≤ W) (hr : ∀ td, d = .type td → td.rule = none) : DefFits (lookupSteps W) d := by
  cases d with
  | type td => exact hr td rfl
  | chars => trivial
  | fn n o ps e => simp only [Def.weight] at h; exact expSets_weight (e := e) (by omega)
  | pat n o p cs =>
    simp only [Def.weight] at h
    refine ⟨patSets_weight (by omega), fun c hc => ?_⟩
    have h1 := sumOf_mem Cond.weight hc
    have h2 : c.body.weight ≤ c.weight := by unfold Cond.weight; omega
    cases hb : c.body with
    | is x q => rw [hb] at h2; exact patSets_weight (Nat.le_trans h2 (by omega))
    | expr e => rw [hb] at h2; exact expSets_weight (Nat.le_trans h2 (by omega))

/--
**The character sets, functions and named patterns of a file** (core §14, "The
work of loading"): with `W = 8 · characters + 1`, at most
`1010 · W · (lookupSteps W + 12)` steps, and 1000 for each entry and pair
that is charged, whether loading ends or fails; `lookupSteps W` is
`2 + log₂ (W − 1)`, for sorting the literals of a set (core §7.1). For files
whose types have no rules.
-/
theorem loadDefs_text {t : Text} {f : File} (hp : parse t = .ok f) (hr : ∀ td, Def.type td ∈ f.defs → td.rule = none) (T : Types) (u : Nat) (skip : Std.HashSet Nat) (ids : Std.HashMap Nat Nat) (own : Own) {s : LoadSt FileSt} (h0 : s.data = {}) :
    let W := 8 * t.length + 1
    let P := fun v : LoadSt FileSt => v.work + 1000 * (s.entries + s.pairs) ≤ s.work + 1010 * (W * (lookupSteps W + 12)) + 1000 * (v.entries + v.pairs)
    Exec (loadDefs T u f skip ids f.defs.toList 0 { own }) s (fun _ v => P v) (fun _ v => P v) := by
  intro W P
  have hw := parse_weighs hp
  have hsum : sumOf Def.weight f.defs ≤ W := by unfold File.weight at hw; omega
  have hfit : FnsFit s.data := by rw [h0]; exact ⟨fun i F hF => by simp at hF, fun i F hF => by simp at hF⟩
  have hu : unkinded s.data = 0 := by rw [h0]; rfl
  have hc : (f.defs.toList.map (defCost (lookupSteps W))).sum ≤ 1010 * (W * (lookupSteps W + 12)) := by
    have : ∀ l : List Def, (l.map (defCost (lookupSteps W))).sum = 1010 * ((l.map Def.weight).sum * (lookupSteps W + 12)) := by
      intro l
      induction l with
      | nil => simp
      | cons d l ih => rw [List.map_cons, List.sum_cons, ih, List.map_cons, List.sum_cons, Nat.add_mul d.weight, Nat.mul_add 1010]; rfl
    rw [this]
    exact Nat.mul_le_mul_left _ (Nat.mul_le_mul_right _ hsum)
  refine (loadDefs_runs (L := lookupSteps W) f.defs.toList [] 0 { own } #[] s ⟨.nil, rfl, by simp⟩ hfit (fun g i hi => by simp at hi) fun d hd => ?_).mono (fun _ v h => ?_) fun _ v h => ?_
  · have hd := Array.mem_toList_iff.mp hd
    exact defFits_weight (Nat.le_trans (sumOf_mem Def.weight hd) hsum) fun td e => hr td (e ▸ hd)
  · have := h.work; show _ ≤ _; omega
  · unfold Spent at h; show _ ≤ _; omega

end Haus.Compiled
