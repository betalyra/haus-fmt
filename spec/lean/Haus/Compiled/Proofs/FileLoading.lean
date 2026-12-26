import Haus.Compiled.Proofs.RuleLoading
import Haus.Compiled.Proofs.Checking

/-!
# The work of loading the rules of a file (rules.md §8)

`loadRules_runs`: the character sets, functions, named patterns and types with
rules of a file take at most a constant for each character of its text, with
the logarithm of sorting its sets, and `perEntry A` for each entry and pair
charged, whether loading ends or fails. The examples are paid by their values
(`Example.weight`), as decoding stays within its meter (`decode_steps`).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-! ## The examples -/

theorem decodeSteps_eq {α : Type} (r : EStateM.Result DErr Met α) : decodeSteps r = (metAfter r).steps := by cases r <;> rfl

/-- **An example**: decoding it takes at most 101 steps for each of its values and characters. -/
theorem example_steps (T : Types) (R : Ruled) (p : Pos) (e : Example) : 1 + decodeSteps (decode T R p e.value {}) ≤ 102 * e.weight := by
  rw [decodeSteps_eq]
  have := decode_steps T R p e.value
  unfold Example.weight; omega

/-! ## A definition -/

/-- The rules of a file so far: their arguments are at most `k`, none reached through more than 130 types. -/
def RulesFit (k : Nat) (rules : Array TRule) : Prop := (rules.toList.map fun R => R.args.size).sum ≤ k ∧ ∀ R ∈ rules, ∀ a ∈ R.args, a.through.length ≤ 130

theorem RulesFit.mono {k k' : Nat} {rules : Array TRule} (h : RulesFit k rules) (hk : k ≤ k') : RulesFit k' rules := ⟨Nat.le_trans h.1 hk, h.2⟩

/-- The sets of a definition: `L` is at least the logarithm of each; and what bounds the program of a clause. -/
def DefSets (L N : Nat) : Def → Prop
  | .type d => ∀ r, d.rule = some r → 97 * r.weight ≤ N ∧ ∀ c ∈ r.clauses, ClauseSets L c
  | .chars _ _ _ => True
  | .fn _ _ _ e => ExpSets L e
  | .pat _ _ p cs => PatSets L p ∧ CondSets L cs

/-- What loading takes for each character, node and value that a definition is written with. -/
def defRate (L A : Nat) : Nat := 1010 * (L + 120 + 97 * A)

section
variable {T : Types} {u : Nat} {file : File} {skip : Std.HashSet Nat} {ids : Std.HashMap Nat Nat} {L A N : Nat} {own0 : Own}

/-- A type with a rule. -/
theorem loadTypeRule_runs {td : TypeDef} {r : Rule} (hr : td.rule = some r) {pre : List Def} {st : Defined} {named : Array PTree} {k k0 : Nat} {s : LoadSt FileSt} (h : DefsOk u pre st named) (hm : DefsMean T own0 s.data pre st) (hE : EnvFits s.data st.defs)
    (hs : FnsFit s.data) (hc : s.cost ≤ loadBudget) (hR : RulesFit k0 st.rules) (hd : DefSets L N (.type td)) (hA : 4 + lookupSteps (N + 2000 * 2 ^ 24) ≤ A) :
    Exec (loadTypeRule T u file skip ids k td st) s (fun st' t => Settled (perEntry A) (r.weight * defRate L A) 0 s t ∧ FnsFit t.data ∧ EnvFits t.data st'.defs ∧ RulesFit (k0 + r.weight) st'.rules) fun _ t => Lost (perEntry A) (r.weight * defRate L A) s t := by
  obtain ⟨call, hM, hp⟩ := hm.means
  obtain ⟨hN, hL⟩ := hd r hr
  have hrate : r.weight * (L + 112 + 97 * A) + 102 * r.weight ≤ r.weight * defRate L A := by
    rw [Nat.mul_comm 102, ← Nat.mul_add]
    exact Nat.mul_le_mul_left _ (by unfold defRate; omega)
  have lost0 : ∀ {cr : Nat}, Lost (perEntry A) cr s s := (Settled.refl (Nat.zero_le _)).lost
  have hex : (r.examples.toList.map fun e => 102 * e.weight).sum ≤ 102 * r.weight := by
    have : ∀ l : List Example, (l.map fun e => 102 * e.weight).sum = 102 * (l.map Example.weight).sum := by
      intro l
      induction l with
      | nil => rfl
      | cons e l ih => simp only [List.map_cons, List.sum_cons, ih]; omega
    rw [this]
    refine Nat.mul_le_mul_left _ ?_
    unfold Rule.weight sumOf; omega
  have key : Exec (do
      let some id := ids.get? k | badRule u td.off "the type isn't resolved"
      let { names, fns, defs, taken, rules, pats, own } := st
      let R ← loadRule { unit := u, names, fns, pats := defs } T id td r
      let own := R.args.foldl (fun (own : Own) a => if a.steps > 0 then own.insert (id, a.path) (own.getD (id, a.path) 0 + a.steps) else own) own
      let closed := T.closed[id]!
      for e in r.examples do
        let got := decode T {} ⟨T.defs[id]!.root, closed - 1⟩ e.value {}
        tick (1 + decodeSteps got)
        match got with
        | .ok _ _ => pure ()
        | .error x _ => badRule u e.off s!"an example that is no value of the type: {x.reason} at {x.place}"
      return { names, fns, defs, taken, rules := rules.push { R with sets := #[] }, pats, own } : RM Defined) s
      (fun st' t => Settled (perEntry A) (r.weight * defRate L A) 0 s t ∧ FnsFit t.data ∧ EnvFits t.data st'.defs ∧ RulesFit (k0 + r.weight) st'.rules) fun _ t => Lost (perEntry A) (r.weight * defRate L A) s t := by
    cases ids.get? k with
    | none => exact Exec.throw lost0
    | some id =>
      dsimp only
      refine Exec.bind (((loadRule_runs (env := { unit := u, names := st.names, fns := st.fns, pats := st.defs }) (callN := callsOf pre) T id td r hM hE h.env.ok hs hc hL hA hN).known).mono ?_ fun _ _ g => g.mono (by omega))
      rintro R t1 ⟨⟨g1, g2, g3, g4⟩, e1⟩
      obtain ⟨_, a2, _, _⟩ := loadRule_parts (env := { unit := u, names := st.names, fns := st.fns, pats := st.defs }) hM hp e1
      have p1 : Settled (perEntry A) (r.weight * defRate L A) (102 * r.weight) s t1 := g1.mono (by omega)
      rw [← Array.forIn_toList]
      refine Exec.bind (((Costs.forIn (n := 0) (c := fun e : Example => 102 * e.weight) (fun _ => True) (fun e _ b _ => ?_) trivial t1 g2 (Nat.zero_le _)).known).mono ?_ fun _ _ g => p1.then ((g.lost perEntry_le).mono hex))
      · refine (Costs.tick (m := 0) ?_).le (example_steps T {} _ e)
        generalize decode T {} _ e.value {} = got
        cases got with
        | ok _ _ => exact .pure ⟨_, rfl, trivial⟩
        | error _ _ => exact .bad_bind
      · rintro _ t2 ⟨⟨_, g5⟩, e2⟩
        have d2 : t2.data = t1.data := by
          refine forIn_data (fun x b s r s' hr => ?_) _ _ _ _ _ e2
          obtain ⟨_, s1, k1, hr⟩ := bind_ok hr
          have e := tick_ok k1
          generalize decode T {} _ x.value {} = dec at hr
          cases dec with
          | ok _ _ => obtain ⟨_, rfl⟩ := pure_ok hr; exact e
          | error _ _ => exact (badRule_bind hr).elim
        refine Exec.pure ⟨p1.trans ((g5.settled perEntry_le 0).mono (by omega)), g5.fit, by rw [d2]; exact hE.move a2, ?_, fun R' hR' => ?_⟩
        · dsimp only
          rw [Array.toList_push, sum_append]
          have := hR.1; have := g4.1
          simp only [List.map_cons, List.map_nil, List.sum_cons, List.sum_nil]; omega
        · rcases Array.mem_push.mp hR' with hR' | rfl
          · exact hR.2 R' hR'
          · exact g4.2
  unfold loadTypeRule
  dsimp only
  rw [hr]
  split
  · split
    · exact Exec.bind (Exec.throw lost0)
    · exact key
  · exact key

/-- **A definition**, whatever it is. -/
theorem loadDef_all {d : Def} {pre : List Def} {st : Defined} {named : Array PTree} {k k0 : Nat} {s : LoadSt FileSt} (h : DefsOk u pre st named) (hm : DefsMean T own0 s.data pre st) (hE : EnvFits s.data st.defs)
    (hs : FnsFit s.data) (hc : s.cost ≤ loadBudget) (hR : RulesFit k0 st.rules) (hd : DefSets L N d) (hA : 4 + lookupSteps (N + 2000 * 2 ^ 24) ≤ A) :
    Exec (loadDef T u file skip ids k d st) s (fun st' t => Settled (perEntry A) (d.weight * defRate L A - 1) 0 s t ∧ FnsFit t.data ∧ EnvFits t.data st'.defs ∧ RulesFit (k0 + d.weight) st'.rules)
      fun _ t => Lost (perEntry A) (d.weight * defRate L A - 1) s t := by
  obtain ⟨call, hM, hp⟩ := hm.means
  have hw := d.weight_pos
  have hrate : defCost L d ≤ d.weight * defRate L A := by
    unfold defCost defRate
    rw [Nat.mul_left_comm]
    exact Nat.mul_le_mul_left _ (Nat.mul_le_mul_left _ (by omega))
  -- A definition that is no type with a rule.
  have plain : DefFits L d → (∀ st' t, loadDef T u file skip ids k d st s = .ok st' t → EnvFits t.data st'.defs ∧ st'.rules = st.rules) →
      Exec (loadDef T u file skip ids k d st) s (fun st' t => Settled (perEntry A) (d.weight * defRate L A - 1) 0 s t ∧ FnsFit t.data ∧ EnvFits t.data st'.defs ∧ RulesFit (k0 + d.weight) st'.rules)
        fun _ t => Lost (perEntry A) (d.weight * defRate L A - 1) s t := fun hf hx => by
    refine ((loadDef_runs h hs (fun f i hi => hM.fns.lt f i (by rw [← Std.HashMap.get?_eq_getElem?]; exact hi)) hf).known).mono ?_ fun _ _ g => (g.lost perEntry_le).mono (by omega)
    rintro st' t ⟨⟨g1, _⟩, e⟩
    obtain ⟨e1, e2⟩ := hx st' t e
    exact ⟨(g1.settled perEntry_le 0).mono (by omega), g1.fit, e1, by rw [e2]; exact hR.mono (Nat.le_add_right _ _)⟩
  cases d with
  | chars n off items =>
    refine plain trivial fun st' t hr => ?_
    simp only [loadDef] at hr
    obtain ⟨S, t1, h1, hr⟩ := bind_ok hr
    obtain ⟨rfl, rfl⟩ := pure_ok hr
    exact ⟨by rw [loadChars_data h1]; exact hE, rfl⟩
  | fn n off params body =>
    refine plain hd fun st' t hr => ?_
    simp only [loadDef] at hr
    obtain ⟨i, t1, h1, hr⟩ := bind_ok hr
    obtain ⟨rfl, rfl⟩ := pure_ok hr
    exact ⟨hE.move (loadFn_means (env := { unit := u, names := st.names, fns := st.fns, pats := st.defs }) hM h1).1, rfl⟩
  | pat n off body conds =>
    refine plain hd fun st' t hr => ?_
    simp only [loadDef] at hr
    obtain ⟨⟨P, use⟩, t1, h1, hr⟩ := bind_ok hr
    obtain ⟨rfl, rfl⟩ := pure_ok hr
    obtain ⟨_, a2, _, _⟩ := loadPat_means (env := { unit := u, names := st.names, fns := st.fns, pats := st.defs }) hM hp h1
    have hP := loadPat_fits (env := { unit := u, names := st.names, fns := st.fns, pats := st.defs }) hM hp hE hs hd.1 hd.2 h1
    refine ⟨fun q P' hq => ?_, rfl⟩
    dsimp only at hq
    rw [Array.getElem?_push] at hq
    split at hq
    · cases hq; exact hP
    · exact hE.move a2 q P' hq
  | type td =>
    cases hr : td.rule with
    | none =>
      refine plain hr fun st' t h1 => ?_
      unfold loadDef loadTypeRule at h1
      dsimp only at h1
      rw [hr] at h1
      split at h1
      · split at h1
        · exact (badRule_bind h1).elim
        · obtain ⟨rfl, rfl⟩ := pure_ok h1; exact ⟨hE, rfl⟩
      · obtain ⟨rfl, rfl⟩ := pure_ok h1; exact ⟨hE, rfl⟩
    | some r =>
      have hrw : r.weight + 1 ≤ (Def.type td).weight := by simp only [Def.weight, hr, ruleWeight]; omega
      have hle : r.weight * defRate L A ≤ (Def.type td).weight * defRate L A - 1 := by
        have h1 := Nat.mul_le_mul_right (defRate L A) hrw
        have h2 : 1 ≤ defRate L A := by unfold defRate; omega
        rw [Nat.add_mul] at h1; omega
      unfold loadDef
      refine (loadTypeRule_runs hr h hm hE hs hc hR hd hA).mono ?_ fun _ _ g => g.mono hle
      rintro st' t ⟨g1, g2, g3, g4⟩
      exact ⟨g1.mono (by omega), g2, g3, g4.mono (by omega)⟩

/-- **The definitions of a file**, in their order. -/
theorem loadDefs_all (hA : 4 + lookupSteps (N + 2000 * 2 ^ 24) ≤ A) : ∀ (ds pre : List Def) (k k0 : Nat) (st : Defined) (named : Array PTree) (s : LoadSt FileSt), DefsOk u pre st named → DefsMean T own0 s.data pre st → EnvFits s.data st.defs → FnsFit s.data →
    s.cost ≤ loadBudget → RulesFit k0 st.rules → (∀ d ∈ ds, DefSets L N d) →
    Exec (loadDefs T u file skip ids ds k st) s (fun st' t => Settled (perEntry A) ((ds.map Def.weight).sum * defRate L A) 0 s t ∧ FnsFit t.data ∧ RulesFit (k0 + (ds.map Def.weight).sum) st'.rules)
      fun _ t => Lost (perEntry A) ((ds.map Def.weight).sum * defRate L A) s t
  | [], _, _, _, _, _, s, _, _, _, hs, _, hR, _ => Exec.pure ⟨.refl (Nat.zero_le _), hs, hR⟩
  | d :: ds, pre, k, k0, st, named, s, h, hm, hE, hs, hc, hR, hd => by
    have hc1 : 1 ≤ d.weight * defRate L A := Nat.mul_pos d.weight_pos (by unfold defRate; omega)
    generalize hZ : ((d :: ds).map Def.weight).sum * defRate L A = Z
    have hZ' : d.weight * defRate L A + (ds.map Def.weight).sum * defRate L A = Z := by rw [← hZ, List.map_cons, List.sum_cons, Nat.add_mul]
    -- One definition, then the others.
    have go : ∀ (st0 : Defined), DefsOk u pre st0 named → DefsMean T own0 s.data pre st0 → st0.defs = st.defs → st0.rules = st.rules → ∀ t, Took 1 s t →
        Exec (loadDef T u file skip ids k d st0 >>= fun st => loadDefs T u file skip ids ds (k + 1) st) t (fun st' t => Settled (perEntry A) Z 0 s t ∧ FnsFit t.data ∧ RulesFit (k0 + ((d :: ds).map Def.weight).sum) st'.rules) (fun _ t => Lost (perEntry A) Z s t) := by
      intro st0 h0 hm0 e1 e2 t ht
      have p1 : Settled (perEntry A) Z (d.weight * defRate L A - 1 + (ds.map Def.weight).sum * defRate L A) s t := (ht.settled (d.weight * defRate L A - 1 + (ds.map Def.weight).sum * defRate L A)).mono (by omega)
      have hm1 : DefsMean T own0 t.data pre st0 := by rw [ht.data]; exact hm0
      refine Exec.bind (((loadDef_all (file := file) (skip := skip) (ids := ids) (k := k) h0 hm1 (by rw [ht.data, e1]; exact hE) (by rw [ht.data]; exact hs) (ht.later.cost hc) (by rw [e2]; exact hR) (hd d List.mem_cons_self) hA).known).mono ?_ fun _ _ g => p1.then (g.mono (by omega)))
      rintro st' t' ⟨⟨g1, g2, g3, g4⟩, e⟩
      obtain ⟨named', h'⟩ := loadDef_ok h0 e
      have p2 : Settled (perEntry A) Z ((ds.map Def.weight).sum * defRate L A) s t' := p1.trans (g1.mono (by omega))
      refine (loadDefs_all hA ds (pre ++ [d]) (k + 1) (k0 + d.weight) st' named' t' h' (loadDef_means hm1 e) g3 g2 (p2.later.cost hc) g4 fun e he => hd e (List.mem_cons_of_mem _ he)).mono ?_ fun _ _ g => p2.then g
      rintro st2 t2 ⟨q1, q2, q3⟩
      exact ⟨p2.trans q1, q2, q3.mono (by simp only [List.map_cons, List.sum_cons]; omega)⟩
    unfold loadDefs
    refine Exec.tick fun t ht => ?_
    obtain ⟨names, fns, defs, taken, rules, pats, own⟩ := st
    dsimp only
    cases hdn : d.named with
    | none => exact go _ ⟨h.env, h.pats, h.rules⟩ ⟨hm.means, hm.rules, hm.grown, hm.covered⟩ rfl rfl t ht
    | some x =>
      obtain ⟨n, off⟩ := x
      dsimp only
      unfold need
      split
      · exact go { names, fns, defs, taken := taken.insert n, rules, pats, own } ⟨h.env, h.pats, h.rules⟩ ⟨hm.means, hm.rules, hm.grown, hm.covered⟩ rfl rfl t ht
      · exact Exec.bind (Exec.throw ((ht.settled 0).mono (cr' := Z) (u' := 0) (by omega)).lost)

/-- **The rules of a file**, its tables empty at the start. -/
theorem loadRules_runs (hA : 4 + lookupSteps (N + 2000 * 2 ^ 24) ≤ A) (hd : ∀ d ∈ file.defs, DefSets L N d) (own : Own) {s : LoadSt FileSt} (h0 : s.data = {}) (hc : s.cost ≤ loadBudget) :
    Exec (loadRules T u file skip ids own) s (fun r t => Settled (perEntry A) (sumOf Def.weight file.defs * defRate L A) 0 s t ∧ RulesFit (sumOf Def.weight file.defs) r.1)
      fun _ t => Lost (perEntry A) (sumOf Def.weight file.defs * defRate L A) s t := by
  have hfit : FnsFit s.data := by rw [h0]; exact ⟨fun i F hF => by simp at hF, fun i F hF => by simp at hF⟩
  have hm : DefsMean T own s.data [] { own } := by
    rw [h0]
    refine ⟨⟨fun _ _ => default, ⟨⟨⟨by simp, by simp, by simp⟩, by simp, by simp⟩, ⟨by simp, by simp⟩, ⟨by simp, by simp⟩⟩, fun q P hP => by simp at hP⟩, by simp, fun _ => Nat.le_refl _, by simp⟩
  unfold loadRules
  refine Exec.bind ((loadDefs_all hA file.defs.toList [] 0 0 { own } #[] s ⟨.nil, rfl, by simp⟩ hm (fun q P hP => by simp at hP) hfit hc ⟨Nat.le_refl 0, by simp⟩ fun d h => hd d (Array.mem_toList_iff.mp h)).mono ?_ fun _ _ g => g)
  rintro ⟨names, fns, defs, taken, rules, pats, own'⟩ t ⟨g1, g2, g3⟩
  rw [Nat.zero_add] at g3
  dsimp only at g3 ⊢
  refine Exec.get ?_
  rw [← Array.forIn_toList]
  refine Exec.bind (((Costs.forIn0 (n := 0) (fun F _ b => ?_) _) t g2 (Nat.zero_le _)).mono ?_ fun _ _ g => g1.then (g.lost perEntry_le))
  · exact .ite (fun _ => .bad_bind) fun _ => .pure ⟨_, rfl, trivial⟩
  · rintro _ t2 ⟨_, g4⟩
    refine Exec.pure ⟨g1.trans (g4.settled perEntry_le 0), ?_, fun R hR => ?_⟩
    · rw [Array.toList_map, List.map_map]; exact g3.1
    · obtain ⟨R', hR', rfl⟩ := Array.mem_map.mp hR
      exact g3.2 R' hR'

/-- The steps of the types together, looked at once all files are read: one for each argument, and for each type it is reached through. -/
theorem stepsOk_costs {n : Nat} (own : Own) (uuid : Nat) (r : TRule) (off : Nat) (h : ∀ a ∈ r.args, a.through.length ≤ 130) : Costs n (stepsOk T own uuid r off) (131 * r.args.size) := by
  unfold stepsOk
  rw [← Array.forIn_toList]
  have hsum : (r.args.toList.map fun _ => 131).sum = 131 * r.args.size := by
    rw [← Array.length_toList]
    generalize r.args.toList = l
    induction l with
    | nil => rfl
    | cons a l ih => simp only [List.map_cons, List.sum_cons, List.length_cons, ih]; omega
  refine Costs.le (k := (r.args.toList.map fun _ => 131).sum + 0) ((Costs.forIn (c := fun _ => 131) (fun _ => True) (fun a ha b _ => ?_) trivial).bind fun _ _ => .pure trivial) (by omega)
  refine (Costs.tick (m := 0) ?_).le (by have := h a (Array.mem_toList_iff.mp ha); omega)
  exact .ite (fun _ => .bind0 (P := fun _ => True) .throw fun _ _ => .pure ⟨_, rfl, trivial⟩) fun _ => .pure ⟨_, rfl, trivial⟩

end

end Haus.Compiled
