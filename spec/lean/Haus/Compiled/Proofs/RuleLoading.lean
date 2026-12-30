import Haus.Compiled.Proofs.ClauseLoading

/-!
# The work of loading a type's rule (rules.md §8.2)

`loadRule_runs`: loading a rule takes at most a constant for what it is
written with, the logarithm of sorting its sets included, and `perEntry A` for
each entry and pair that it is charged.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-- A loop: `I` holds of the elements so far, of what is built and of the state. -/
theorem Exec.forInG {σ β γ : Type} {f : γ → β → M σ (ForInStep β)} {E : Err → LoadSt σ → Prop} (I : List γ → β → LoadSt σ → Prop) (all : List γ)
    (hf : ∀ pre x post b s, all = pre ++ x :: post → I pre b s → Exec (f x b) s (fun r t => ∃ b', r = .yield b' ∧ I (pre ++ [x]) b' t) E) : ∀ (xs pre : List γ) (b : β) (s : LoadSt σ), all = pre ++ xs → I pre b s →
    Exec (ForIn.forIn xs b f) s (I all) E
  | [], pre, b, s, h, hi => by rw [List.forIn_nil]; rw [List.append_nil] at h; exact Exec.pure (h ▸ hi)
  | x :: xs, pre, b, s, h, hi => by
    rw [List.forIn_cons]
    refine Exec.bind ((hf pre x xs b s h hi).mono ?_ fun _ _ h => h)
    rintro r t ⟨b', rfl, h'⟩
    exact Exec.forInG I all hf xs (pre ++ [x]) b' t (by simpa using h) h'

theorem sum_append {γ : Type} (c : γ → Nat) (xs ys : List γ) : ((xs ++ ys).map c).sum = (xs.map c).sum + (ys.map c).sum := by rw [List.map_append, List.sum_append_nat]

/-! ## Its texts -/

theorem ruleTexts_weight (r : Rule) : sumOf String.length (r.clauses.foldl (fun ts c => match c with
    | .tag _ m _ => ts ++ m.toArray
    | .case _ cs _ => ts ++ condTexts cs) #[r.source]) ≤ r.source.length + sumOf Clause.weight r.clauses := by
  have : ∀ (l : List Clause) (ts : Array String), sumOf String.length (l.foldl (fun ts c => match c with
      | .tag _ m _ => ts ++ m.toArray
      | .case _ cs _ => ts ++ condTexts cs) ts) ≤ sumOf String.length ts + (l.map Clause.weight).sum := by
    intro l
    induction l with
    | nil => intro ts; exact Nat.le_refl _
    | cons c l ih =>
      intro ts
      rw [List.foldl_cons]
      refine Nat.le_trans (ih _) ?_
      have app : ∀ a b : Array String, sumOf String.length (a ++ b) = sumOf String.length a + sumOf String.length b := fun a b => by unfold sumOf; rw [Array.toList_append, List.map_append, List.sum_append_nat]
      simp only [List.map_cons, List.sum_cons]
      cases c with
      | tag p m o =>
        dsimp only
        rw [app]
        have : sumOf String.length m.toArray ≤ textWeight m := by cases m <;> simp [sumOf, textWeight]
        simp only [Clause.weight]; omega
      | case b cs o =>
        dsimp only
        rw [app]
        have := condTexts_weight cs
        simp only [Clause.weight]; omega
  have h := this r.clauses.toList #[r.source]
  rw [Array.foldl_toList] at h
  exact Nat.le_trans h (by rw [sumOf_one]; exact Nat.le_refl _)

/-! ## The rule -/

section
variable {call : Nat → List Inl → Inl} {callN : String → List Inl → Inl} {env : Env} {named : Array PTree} {A N L : Nat}

/-- What scope and kinds leave of the clauses of a rule. -/
theorem kinded_ok {f : Clause × Array Bound → Array KClause → RM (ForInStep (Array KClause))} (hf : ∀ x ks s y s', f x ks s = .ok y s' → ∃ items, kindClause env x.1 x.2 s = .ok items s' ∧ y = .yield (ks.push { clause := x.1, binds := x.2, items }))
    {l : List (Clause × Array Bound)} {kinded : Array KClause} {s s' : LoadSt FileSt} (hM : Means s.data call callN env.fns) (h : (ForIn.forIn l #[] f : RM (Array KClause)) s = .ok kinded s') :
    Means s'.data call callN env.fns ∧ FileLe s.data s'.data ∧ s'.data.fns.size = s.data.fns.size ∧ ∀ kc ∈ kinded, KcOk s'.data call (strOf s'.data) callN kc ∧ ∀ x ∈ itemUses kc.items.toList, Scoped env x := by
  refine forIn_state (Inv := fun _ (ks : Array KClause) (t : LoadSt FileSt) => Means t.data call callN env.fns ∧ FileLe s.data t.data ∧
      t.data.fns.size = s.data.fns.size ∧ ∀ kc ∈ ks, KcOk t.data call (strOf t.data) callN kc ∧ ∀ x ∈ itemUses kc.items.toList, Scoped env x) ?_ l [] _ _ _ _ ⟨hM, .refl _, rfl, by simp⟩ h
  rintro pre x ks t y t' ⟨i1, i2, i3, i4⟩ hr
  obtain ⟨items, k1, rfl⟩ := hf x ks t y t' hr
  obtain ⟨a1, a2, a3, a4⟩ := kindClause_means i1 k1
  refine ⟨_, rfl, a1, i2.trans a2, a3.trans i3, fun kc hkc => ?_⟩
  rcases Array.mem_push.mp hkc with hkc | rfl
  · exact ⟨(i4 kc hkc).1.move a2 a1.file a1.sem (fun _ _ => rfl) fun i hi => strOf_le a2 hi, (i4 kc hkc).2⟩
  · exact ⟨a4, (kindClause_ok k1).2⟩

/-- What one clause takes to be compiled. -/
def clauseCost (A : Nat) (kc : KClause) : Nat := kc.clause.weight * (100 + 97 * A)

/-- **A type's rule**, but for its examples: a constant for what it is written with, and for what it is charged. -/
theorem loadRule_runs (T : Types) (k : Nat) (td : TypeDef) (r : Rule) {s : LoadSt FileSt} (hM : Means s.data call callN env.fns) (hE : EnvFits s.data env.pats) (hO : EnvOk env named) (hf : FnsFit s.data)
    (hc : s.cost ≤ loadBudget) (hL : ∀ c ∈ r.clauses, ClauseSets L c) (hA : 4 + lookupSteps (N + 2000 * 2 ^ 24) ≤ A) (hN : 97 * r.weight ≤ N) :
    Exec (loadRule env T k td r) s (fun R t => Settled (perEntry A) (r.weight * (L + 112 + 97 * A)) 0 s t ∧ FnsFit t.data ∧ s.data.fns.size ≤ t.data.fns.size ∧ ArgsFit r.weight R.args)
      fun _ t => Lost (perEntry A) (r.weight * (L + 112 + 97 * A)) s t := by
  generalize hW : sumOf Clause.weight r.clauses = W
  have hT := ruleTexts_weight r
  rw [hW] at hT
  have hWr : r.source.length + W + 1 ≤ r.weight := by unfold Rule.weight; omega
  -- What each step may take.
  have total : W + (W * (L + 10) + (r.source.length + W) + W * (100 + 97 * A)) ≤ r.weight * (L + 112 + 97 * A) := by
    have h1 := Nat.mul_le_mul_right (L + 112 + 97 * A) (show r.source.length + W ≤ r.weight by omega)
    refine Nat.le_trans ?_ h1
    have h2 : r.source.length ≤ r.source.length * (L + 112 + 97 * A) := Nat.le_mul_of_pos_right _ (by omega)
    have h3 : W * (L + 112 + 97 * A) = W * (L + 10) + W * (100 + 97 * A) + W * 2 := by rw [← Nat.mul_add, ← Nat.mul_add]; congr 1; omega
    rw [Nat.add_mul, h3]; omega
  generalize hB : r.weight * (L + 112 + 97 * A) = Z at total ⊢
  have hfns : FnsThere s.data.fns.size env := hM.fns.lt
  unfold loadRule
  dsimp only
  -- 1. Its place.
  refine Exec.bind (((placeRule_costs T env.unit k td r s hf (Nat.le_refl _)).known).mono ?_ fun _ _ g => (g.lost perEntry_le).mono (by omega))
  rintro binds t1 ⟨⟨hbinds, p1⟩, e1⟩
  have d1 := (placeRule_ok e1).1
  rw [hW] at p1
  have q1 := (p1.settled (K := perEntry A) perEntry_le (W * (L + 10) + (r.source.length + W) + W * (100 + 97 * A))).mono (cr' := Z) (u' := W * (L + 10) + (r.source.length + W) + W * (100 + 97 * A)) (by omega)
  have hzip : (r.clauses.zip binds).toList = r.clauses.toList.zip binds.toList := Array.toList_zip
  have hsz : r.clauses.toList.length = binds.toList.length := hbinds.get.1
  -- 2. Scope and kinds.
  rw [← Array.forIn_toList, hzip]
  have hzw : ((r.clauses.toList.zip binds.toList).map fun x => x.1.weight * (L + 10)).sum = W * (L + 10) := by
    rw [← hW]
    have : ∀ (cs : List Clause) (bs : List (Array Bound)), cs.length = bs.length → ((cs.zip bs).map fun x => x.1.weight * (L + 10)).sum = (cs.map Clause.weight).sum * (L + 10) := by
      intro cs
      induction cs with
      | nil => intro bs _; simp
      | cons c cs ih =>
        intro bs hl
        cases bs with
        | nil => simp at hl
        | cons b bs => simp only [List.zip_cons_cons, List.map_cons, List.sum_cons, Nat.add_mul, ih bs (by simpa using hl)]
    exact this _ _ hsz
  have hzb : ∀ x ∈ r.clauses.toList.zip binds.toList, x.1 ∈ r.clauses ∧ BindFits x.1 x.2 := fun x hx => by
    obtain ⟨i, hi⟩ := List.mem_iff_getElem?.mp hx
    obtain ⟨h1, h2⟩ := List.getElem?_zip_eq_some.mp hi
    exact ⟨Array.mem_toList_iff.mp (List.mem_of_getElem? h1), hbinds.get.2 i _ _ h1 h2⟩
  refine Exec.bind (((Costs.forInG (n := s.data.fns.size) (c := fun x : Clause × Array Bound => x.1.weight * (L + 10)) (fun pre (ks : Array KClause) => ks.toList.map (fun kc => (kc.clause, kc.binds)) = pre ∧ ∀ kc ∈ ks, KindPaid s.data.fns.size A kc.clause.weight kc.items)
    (r.clauses.toList.zip binds.toList) [] #[] ?_ ⟨rfl, by simp⟩ t1 p1.fit p1.fns).known).mono ?_ fun _ _ g => q1.then ((g.lost perEntry_le).mono (by rw [hzw]; omega)))
  · rintro pre ⟨c, bs⟩ hx ks ⟨i1, i2⟩
    refine Costs.le (k := c.weight * (L + 10) + 0) ((kindClause_costs (A := A) hfns bs (hL c (hzb _ hx).1)).bind fun items hi => .pure ⟨_, rfl, by simp [i1], fun kc hkc => ?_⟩) (Nat.le_refl _)
    rcases Array.mem_push.mp hkc with hkc | rfl
    · exact i2 kc hkc
    · exact hi
  rintro kinded t2 ⟨⟨⟨k1, k2⟩, p2⟩, e2⟩
  rw [List.nil_append] at k1
  rw [hzw] at p2
  rw [← d1] at hM
  obtain ⟨m1, m2, m3, m4⟩ := kinded_ok (env := env) (callN := callN) (call := call) (fun x ks s y s' hr => by
    obtain ⟨items, s1, h1, h2⟩ := bind_ok hr
    obtain ⟨rfl, rfl⟩ := pure_ok h2
    exact ⟨items, h1, rfl⟩) hM e2
  have q2 := q1.trans ((p2.settled (K := perEntry A) perEntry_le (r.source.length + W + W * (100 + 97 * A))).mono (cr' := W * (L + 10) + (r.source.length + W) + W * (100 + 97 * A)) (u' := r.source.length + W + W * (100 + 97 * A)) (by omega))
  have hE2 : EnvFits t2.data env.pats := hE.move (d1 ▸ m2)
  -- The texts.
  refine Exec.bind (((textsOk_costs (n := s.data.fns.size) _ env.unit r.off t2 p2.fit (Nat.le_trans p1.fns p2.fns)).known).mono ?_ fun _ _ g => q2.then ((g.lost perEntry_le).mono (Nat.le_trans (ruleTexts_weight r) (by omega))))
  rintro _ t3 ⟨⟨_, p3⟩, e3⟩
  have q3 := q2.trans ((p3.settled (K := perEntry A) perEntry_le (W * (100 + 97 * A))).mono (cr' := r.source.length + W + W * (100 + 97 * A)) (u' := W * (100 + 97 * A)) (Nat.add_le_add_right (Nat.add_le_add_right hT _) _))
  refine Exec.bind (((textsShort_costs (n := s.data.fns.size) _ env.unit r.off t3 p3.fit (Nat.le_trans p1.fns (Nat.le_trans p2.fns p3.fns))).known).mono ?_ fun _ _ g => q3.then ((g.lost perEntry_le).mono (Nat.zero_le _)))
  rintro _ t4 ⟨⟨_, p4⟩, e4⟩
  have q4 := q3.trans ((p4.settled (K := perEntry A) perEntry_le (W * (100 + 97 * A))).mono (cr' := W * (100 + 97 * A)) (u' := W * (100 + 97 * A)) (by omega))
  have d4 : t4.data = t2.data := (textsShort_data e4).trans (textsOk_data e3)
  -- 3. Its size.
  have hkw : (kinded.toList.map (clauseCost A)).sum = W * (100 + 97 * A) ∧ (kinded.toList.map fun kc => kc.clause.weight).sum = W := by
    have h1 : kinded.toList.map (·.clause) = r.clauses.toList := by
      have := congrArg (List.map Prod.fst) k1
      rw [List.map_map] at this
      rw [show (fun kc : KClause => kc.clause) = Prod.fst ∘ fun kc => (kc.clause, kc.binds) from rfl, this, List.map_fst_zip (by omega)]
    have h2 : (kinded.toList.map fun kc => kc.clause.weight).sum = W := by
      rw [← hW]; unfold sumOf; rw [← h1, List.map_map]; rfl
    refine ⟨?_, h2⟩
    rw [← h2]
    generalize kinded.toList = l
    induction l with
    | nil => simp
    | cons kc l ih => simp only [List.map_cons, List.sum_cons, ih, Nat.add_mul, clauseCost]
  have hkb : ∀ kc ∈ kinded, BindFits kc.clause kc.binds := fun kc hkc =>
    (hzb (kc.clause, kc.binds) (by rw [← k1]; exact List.mem_map.mpr ⟨kc, Array.mem_toList_iff.mpr hkc, rfl⟩)).2
  have hkl : ∀ kc ∈ kinded, kc.clause.weight ≤ W := fun kc hkc => by
    rw [← hkw.2]
    exact sumOf_mem (fun kc : KClause => kc.clause.weight) hkc
  rw [← Array.forIn_toList]
  refine Exec.bind ((Exec.forInG (E := fun _ t => Lost (perEntry A) Z s t) (fun pre (cs : Array SClause) t => t.data = t2.data ∧ (∀ sc ∈ cs, ∀ b ∈ sc.binds, b.through.length ≤ 130) ∧
      (cs.toList.map fun sc => sc.binds.size).sum ≤ (pre.map fun kc => kc.clause.weight).sum ∧
      ∃ post, kinded.toList = pre ++ post ∧ Settled (perEntry A) Z ((post.map (clauseCost A)).sum + (cs.toList.map fun sc => sumOf heldBy sc.out).sum) s t) kinded.toList ?_ kinded.toList [] #[] t4 rfl
      ⟨d4, by simp, by simp, kinded.toList, rfl, q4.mono (by rw [hkw.1]; simp)⟩).mono ?_ fun _ _ h => h)
  · rintro pre kc post cs t hall ⟨i1, i2, i3, post', i4, i5⟩
    obtain rfl : post' = kc :: post := List.append_cancel_left (i4.symm.trans hall)
    have hkc : kc ∈ kinded := Array.mem_toList_iff.mp (by rw [hall]; simp)
    have hfit : FnsFit t2.data := p2.fit
    refine Exec.bind ((sizeClause_runs (env := env) (named := named) (N := N) (n := s.data.fns.size) m1.file hfit (Nat.le_trans p1.fns p2.fns) hE2 hO hA td.off (k2 kc hkc) (hkb kc hkc) ((m4 kc hkc).1.wf (k2 kc hkc).1 (m4 kc hkc).2)
      (by have := hkl kc hkc; omega) i1 (i5.later.cost hc)).mono ?_ ?_)
    · rintro sc t' ⟨g1, g2, g3⟩
      refine Exec.pure ⟨_, rfl, g1, fun x hx => ?_, ?_, post, by simpa using hall, ?_⟩
      · rcases Array.mem_push.mp hx with hx | rfl
        · exact i2 x hx
        · rw [g2]; exact (hkb kc hkc).2
      · rw [Array.toList_push, sum_append, sum_append]
        have := (hkb kc hkc).size
        simp only [List.map_cons, List.map_nil, List.sum_cons, List.sum_nil, g2]; omega
      · refine i5.trans (g3.mono ?_)
        rw [Array.toList_push, sum_append]
        simp only [List.map_cons, List.map_nil, List.sum_cons, List.sum_nil, clauseCost]; omega
    · intro _ t' g
      refine i5.then (g.mono ?_)
      simp only [List.map_cons, List.sum_cons, clauseCost]; omega
  rintro compiled t5 ⟨n1, n2, n3, post, n4, n5⟩
  obtain rfl : post = [] := by simpa using n4
  rw [hkw.2] at n3
  simp only [List.map_nil, List.sum_nil, Nat.zero_add] at n5
  -- 4. Its integers.
  generalize Array.foldl (fun (u : Option String) (sc : SClause) => u <|> sc.unfit) none compiled = un
  cases un with
  | some e => exact Exec.bind (Exec.throw n5.lost)
  | none =>
    -- 5. Its patterns.
    dsimp only
    rw [← Array.forIn_toList]
    refine Exec.bind ((Costs.forInG (n := s.data.fns.size) (c := fun sc : SClause => sumOf heldBy sc.out) (fun pre (st : TRule × Array Nat) => ArgsFit (pre.map fun sc => sc.binds.size).sum st.1.args) compiled.toList [] _ ?_ ⟨by simp, by simp⟩ t5
      (by rw [n1]; exact p2.fit) (by rw [n1]; exact Nat.le_trans p1.fns p2.fns)).mono ?_ fun _ _ g => n5.then (g.lost perEntry_le))
    · intro pre sc hsc st hst
      refine Costs.le (k := sumOf heldBy sc.out + 0) ((addClause_costs env st sc hst fun b hb => n2 sc (Array.mem_toList_iff.mp hsc) b hb).bind fun st' h' => .pure ⟨st', rfl, ?_⟩) (Nat.le_refl _)
      rw [sum_append]; simpa using h'
    · rintro ⟨rule, widths⟩ t6 ⟨g1, g2⟩
      rw [List.nil_append] at g1
      -- 6. The steps of each clause by itself.
      dsimp only
      have g3 := n5.trans (g2.settled perEntry_le 0)
      have g4 := Nat.le_trans p1.fns (Nat.le_trans p2.fns (show t2.data.fns.size ≤ t6.data.fns.size by rw [← n1]; exact g2.fns))
      refine Exec.bind ((ownSteps_costs (n := s.data.fns.size) rule env.unit r.clauses t6 g2.fit g4).mono ?_ fun _ _ g => g3.then (g.lost perEntry_le))
      rintro _ t7 ⟨_, g5⟩
      exact Exec.pure ⟨g3.trans (g5.settled perEntry_le 0), g5.fit, Nat.le_trans g4 g5.fns, Nat.le_trans g1.1 (by omega), g1.2⟩

end

end Haus.Compiled
