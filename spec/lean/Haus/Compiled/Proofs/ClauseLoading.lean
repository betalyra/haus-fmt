import Haus.Compiled.Proofs.ClauseWork

/-!
# The work of the steps of a clause (rules.md §8.2)

Each step of a type's rule, but for its size (`ClauseWork.lean`), takes at
most a constant for what is written: its place (`placeRule_costs`), scope and
kinds (`kindClause_costs`), and its automata and the clause as it runs, which
what `sizeItem` held pays (`addClause_costs`). `sizeClause_runs`: a clause
whole.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

variable {β γ : Type} {n : Nat}

/-- A loop: `I` holds of what it has built from the elements so far. -/
theorem Costs.forInG {f : γ → β → RM (ForInStep β)} {c : γ → Nat} (I : List γ → β → Prop) : ∀ (xs pre : List γ) (b : β),
    (∀ pre, ∀ x ∈ xs, ∀ b, I pre b → Costs n (f x b) (c x) fun r => ∃ b', r = .yield b' ∧ I (pre ++ [x]) b') → I pre b → Costs n (ForIn.forIn xs b f) (xs.map c).sum (I (pre ++ xs))
  | [], pre, b, _, h => by rw [List.forIn_nil]; exact .pure (by simpa using h)
  | x :: xs, pre, b, hf, h => by
    rw [List.forIn_cons]
    simp only [List.map_cons, List.sum_cons]
    refine (hf pre x List.mem_cons_self b h).bind fun r hr => ?_
    obtain ⟨b', rfl, hb'⟩ := hr
    have := Costs.forInG I xs (pre ++ [x]) b' (fun pre y hy => hf pre y (List.mem_cons_of_mem _ hy)) hb'
    simpa using this

/-! ## Binders -/

theorem subsWeight_eq : ∀ l : List Sub, subsWeight l = (l.map Sub.weight).sum
  | [] => by simp [subsWeight]
  | s :: l => by simp [subsWeight, subsWeight_eq l]

/-- The names bound: at most `w` more than before, none through more than `d` types. -/
def BoundsFit (d k : Nat) (bs : Array Bound) : Prop := bs.size ≤ k ∧ ∀ b ∈ bs, b.through.length ≤ d

theorem BoundsFit.push {d k : Nat} {bs : Array Bound} (h : BoundsFit d k bs) {b : Bound} (hb : b.through.length ≤ d) : BoundsFit d (k + 1) (bs.push b) := by
  refine ⟨by rw [Array.size_push]; exact Nat.succ_le_succ h.1, fun x hx => ?_⟩
  rcases Array.mem_push.mp hx with hx | rfl
  · exact h.2 x hx
  · exact hb

theorem BoundsFit.mono {d d' k k' : Nat} {bs : Array Bound} (h : BoundsFit d k bs) (h1 : k ≤ k') (h2 : d ≤ d') : BoundsFit d' k' bs :=
  ⟨Nat.le_trans h.1 h1, fun b hb => Nat.le_trans (h.2 b hb) h2⟩

/-- **A binder**: a step for each of its arguments, those of the binders in it included. -/
theorem bindersOf_costs (T : Types) (u o : Nat) : ∀ (m : Nat) (b : Binder) (args : Array Nat) (path : List Nat) (through : List (Option Nat)) (acc : Array Bound) {d k : Nat}, through.length + m ≤ d → BoundsFit d k acc →
    Costs n (bindersOf T u o m b args path through acc) b.weight (BoundsFit d (k + b.weight))
  | 0, _, _, _, _, _, _, _, _, _ => by unfold bindersOf; exact .bad
  | m + 1, .mk tag subs, args, path, through, acc, d, k, hd, ha => by
    unfold bindersOf
    dsimp only
    refine .ite (fun _ => .bad_bind) fun _ => ?_
    rw [Binder.weight, subsWeight_eq]
    refine Costs.le (k := (subs.map Sub.weight).sum + 0) ?_ (by omega)
    refine (Costs.forInG (c := Sub.weight) (fun pre (st : Array Bound × Nat) => BoundsFit d (k + (pre.map Sub.weight).sum) st.1) subs [] (acc, 0) (fun pre s _ st hst => ?_) (by simpa using ha)).bind fun st hst => .pure ?_
    rotate_left
    · rw [List.nil_append] at hst; exact hst.mono (by omega) (Nat.le_refl _)
    have go : ∀ {st' : Array Bound} {i w : Nat}, BoundsFit d (k + (pre.map Sub.weight).sum + w) st' → w ≤ s.weight → ∃ b', ForInStep.yield (st', i) = .yield b' ∧ BoundsFit d (k + ((pre ++ [s]).map Sub.weight).sum) b'.1 :=
      fun {st' i w} h hw => ⟨_, rfl, h.mono (by simp only [List.map_append, List.map_cons, List.map_nil, List.sum_append_nat, List.sum_cons, List.sum_nil]; omega) (Nat.le_refl _)⟩
    cases s with
    | skip => exact (Costs.tick_pure (go (w := 0) hst (Nat.zero_le _))).le (by simp only [Sub.weight]; omega)
    | name x =>
      refine (Costs.tick (m := 0) ?_).le (by simp only [Sub.weight]; omega)
      dsimp only
      split
      · exact .pure (go (hst.push (by dsimp only; omega)) (by simp only [Sub.weight]; omega))
      · exact .bad_bind
    | bind b =>
      refine Costs.tick (m := b.weight) ?_ |>.le (by simp only [Sub.weight]; omega)
      dsimp only
      split
      · split
        · split
          · exact .pure (go (hst.push (by simp only [List.length_append, List.length_cons, List.length_nil]; omega)) (by simp only [Sub.weight]; omega))
          · exact .pure (go (w := 0) hst (Nat.zero_le _))
          · exact .bad_bind
        · exact .bad_bind
      · refine .ite (fun _ => .bad_bind) fun _ => ?_
        split
        · refine .ite (fun _ => .bad_bind) fun _ => ?_
          refine Costs.le (k := b.weight + 0) ((bindersOf_costs T u o m b _ _ _ _ (d := d) (by simp only [List.length_append, List.length_cons, List.length_nil]; omega) hst).bind fun acc' h' => .pure (go h' (by simp only [Sub.weight]; omega))) (Nat.le_refl _)
        · exact .bad_bind
      · exact .bad_bind

/-- What a clause binds is written in it. -/
def BindFits (c : Clause) (bs : Array Bound) : Prop := BoundsFit 130 (match c with | .case b _ _ => b.weight | .tag _ _ _ => 0) bs

theorem Clause.weight_pos (c : Clause) : 1 ≤ c.weight := by cases c <;> simp only [Clause.weight] <;> omega

theorem BindFits.size {c : Clause} {bs : Array Bound} (h : BindFits c bs) : bs.size ≤ c.weight := by
  refine Nat.le_trans h.1 ?_
  cases c <;> simp only [Clause.weight] <;> omega

/-- **The place of a rule**: a step for each clause and each argument of its binder. -/
theorem placeRule_costs (T : Types) (u k : Nat) (td : TypeDef) (r : Rule) : Costs n (placeRule T u k td r) (sumOf Clause.weight r.clauses) fun binds => Alike BindFits r.clauses.toList binds.toList := by
  unfold placeRule
  dsimp only
  split
  · refine .ite (fun _ => .bad_bind) fun _ => .ite (fun _ => .bad_bind) fun _ => .ite (fun _ => .bad_bind) fun _ => .ite (fun _ => .bad_bind) fun _ => .ite (fun _ => .bad_bind) fun _ => ?_
    rw [← Array.forIn_toList]
    refine Costs.le (k := (r.clauses.toList.map Clause.weight).sum + 0) ?_ (Nat.le_refl _)
    refine (Costs.forInG (c := Clause.weight) (fun pre (st : Std.HashSet String × Bool × Array (Array Bound)) => Alike BindFits pre st.2.2.toList) r.clauses.toList [] ({}, false, #[]) (fun pre c _ st hst => ?_) .nil).bind fun st hst => .pure (by simpa using hst)
    cases c with
    | case b conds off =>
      refine (Costs.tick (m := b.weight) ?_).le (by simp only [Clause.weight]; omega)
      dsimp only
      refine .ite (fun _ => .bad_bind) fun _ => ?_
      split
      · refine .ite (fun _ => .bad_bind) fun _ => ?_
        refine Costs.le (k := b.weight + 0) ((bindersOf_costs T u off 130 b _ _ _ _ (d := 130) (k := 0) (by simp) ⟨by simp, by simp⟩).bind fun bs h => .pure ⟨_, rfl, ?_⟩) (Nat.le_refl _)
        rw [Array.toList_push]
        exact hst.append (.cons (h.mono (Nat.le_of_eq (Nat.zero_add _)) (Nat.le_refl _)) .nil)
      · exact .bad_bind
    | tag p msg off =>
      refine (Costs.tick (m := 0) ?_).le (by simp only [Clause.weight]; omega)
      dsimp only
      refine .ite (fun _ => .bad_bind) fun _ => .pure ⟨_, rfl, ?_⟩
      rw [Array.toList_push]
      exact hst.append (.cons ⟨by simp, by simp⟩ .nil)
  · exact .bad

/-! ## Scope and kinds -/

/-- What is known of a condition from what it cost: its charge will pay for its steps. -/
def ItemPaid (n : Nat) : KItem → Prop
  | .is _ _ _ caps _ _ _ => CapsOk n caps
  | .expr body _ w _ _ _ => EndOk n body w

/-- The conditions found so far, `k` what they were written with. -/
def KindPaid (n A k : Nat) (items : Array KItem) : Prop := (∀ it ∈ items, ItemPaid n it) ∧ items.size ≤ k ∧ (items.toList.map fun it => 1 + itemCost A it).sum ≤ k * (100 + 96 * A)

theorem KindPaid.push {A k w : Nat} {items : Array KItem} (h : KindPaid n A k items) {it : KItem} (hi : ItemPaid n it) (hw : 1 ≤ w) (hc : 1 + itemCost A it ≤ w * (100 + 96 * A)) : KindPaid n A (k + w) (items.push it) := by
  refine ⟨fun x hx => ?_, by rw [Array.size_push]; have := h.2.1; omega, ?_⟩
  · rcases Array.mem_push.mp hx with hx | rfl
    · exact h.1 x hx
    · exact hi
  · rw [Array.toList_push, List.map_append, List.sum_append_nat, Nat.add_mul]
    exact Nat.add_le_add h.2.2 (by simpa using hc)

theorem itemCost_le (A a : Nat) (p : Pat) (f : PFacts) (caps : Array Cap) (b : Len) (m : Option String) (o : Nat) {w : Nat} (hw : 1 + p.weight ≤ w) : 1 + itemCost A (.is a p f caps b m o) ≤ w * (100 + 96 * A) := by
  refine Nat.le_trans ?_ (Nat.mul_le_mul_right _ hw)
  simp only [itemCost, Nat.add_mul, Nat.mul_add]
  have : p.weight * 100 = 100 * p.weight := Nat.mul_comm _ _
  omega

theorem bindArgs_costs (u o : Nat) : ∀ (bs : List Bound) (k : Names) (fl : Std.HashMap String Nat), Costs n (bindArgs u o bs k fl) 0
  | [], _, _ => .pure trivial
  | b :: bs, k, fl => by
    unfold bindArgs
    dsimp only
    refine .ite (fun _ => .bad_bind) fun _ => bindArgs_costs u o bs _ _

theorem kindConds_costs {env : Env} (he : FnsThere n env) (lens fl : Std.HashMap String Nat) {L A : Nat} : ∀ (conds : List Cond) (k : Names) (items : Array KItem) {w : Nat}, (∀ c ∈ conds, match c.body with
      | .is _ p => PatSets L p
      | .expr e => ExpSets L e) → KindPaid n A w items → Costs n (kindConds env lens fl conds k items) ((conds.map Cond.weight).sum * (L + 9)) (KindPaid n A (w + (conds.map Cond.weight).sum))
  | [], _, _, _, _, h => .pure h
  | c :: conds, k, items, w, hL, h => by
    have hw := c.weight_pos
    have hc := hL c List.mem_cons_self
    have hL' := fun d hd => hL d (List.mem_cons_of_mem c hd)
    have hsum : c.weight * (L + 9) + (conds.map Cond.weight).sum * (L + 9) = ((c :: conds).map Cond.weight).sum * (L + 9) := by simp only [List.map_cons, List.sum_cons, Nat.add_mul]
    have hsum2 : w + c.weight + (conds.map Cond.weight).sum = w + ((c :: conds).map Cond.weight).sum := by simp only [List.map_cons, List.sum_cons]; omega
    unfold kindConds
    rw [← hsum, ← hsum2]
    split
    · next x p hb =>
      rw [hb] at hc
      have hwp : 1 + p.weight ≤ c.weight := by unfold Cond.weight; rw [hb]; show 1 + p.weight ≤ 1 + p.weight + _; omega
      have hm := Nat.mul_le_mul_right (L + 9) hwp
      refine (Costs.tick (m := p.weight * (L + 8) + (conds.map Cond.weight).sum * (L + 9)) ?_).le (by simp only [Nat.add_mul, Nat.mul_add] at *; omega)
      split
      · next a _ =>
        dsimp only
        refine .ite (fun _ => .bad_bind) fun _ => ?_
        refine (scopePat_costs he p _ c.off hc).bind fun r hr => ?_
        obtain ⟨facts, caps, taken⟩ := r
        exact kindConds_costs he lens fl conds _ _ hL' (h.push (it := .is a p facts.back! caps _ c.msg c.off) hr hw (itemCost_le A a p facts.back! caps _ c.msg c.off hwp))
      · exact .bad
    · next e hb =>
      rw [hb] at hc
      have hwe : 1 + e.weight ≤ c.weight := by unfold Cond.weight; rw [hb]; show 1 + e.weight ≤ 1 + e.weight + _; omega
      have hm := Nat.mul_le_mul_right (L + 9) hwe
      refine (Costs.tick (m := e.weight * (L + 2) + (2 * e.weight + 1 + (conds.map Cond.weight).sum * (L + 9))) ?_).le (by simp only [Nat.add_mul, Nat.mul_add] at *; omega)
      refine (resolveExp_costs (sc := { slots := k.names, fns := env.fns }) he e env.unit c.off hc).bind fun r hr => ?_
      obtain ⟨b, wt⟩ := r
      refine (kindOf_costs hr.fits k.slots env.unit c.off).bind fun r _ => ?_
      obtain ⟨kd, free⟩ := r
      dsimp only
      refine .ite (fun _ => .bad_bind) fun _ => ?_
      exact kindConds_costs he lens fl conds _ _ hL' (h.push (it := .expr b free wt _ c.msg c.off) hr.ok hw (by
        refine Nat.le_trans ?_ (Nat.mul_le_mul_right _ hw)
        simp only [itemCost]; omega))

/-- The sets of a clause: `L` is at least the logarithm of each. -/
def ClauseSets (L : Nat) : Clause → Prop
  | .case _ cs _ => CondSets L cs
  | .tag p _ _ => PatSets L p

/-- **Scope and kinds of a clause.** -/
theorem kindClause_costs {env : Env} (he : FnsThere n env) {c : Clause} (bs : Array Bound) {L A : Nat} (hL : ClauseSets L c) : Costs n (kindClause env c bs) (c.weight * (L + 10)) (KindPaid n A c.weight) := by
  unfold kindClause
  cases c with
  | tag p msg off =>
    refine Costs.le (k := p.weight * (L + 8) + 0) ((scopePat_costs he p {} off hL).bind fun r hr => ?_) (by simp only [Clause.weight, Nat.add_mul, Nat.mul_add]; omega)
    obtain ⟨facts, caps, taken⟩ := r
    have hw : 1 + p.weight ≤ (Clause.tag p msg off).weight := by simp only [Clause.weight]; omega
    refine .pure ?_
    have := (show KindPaid n A 0 #[] from ⟨by simp, by simp, by simp⟩).push (it := .is 0 p facts.back! caps none msg off) hr (Nat.le_trans (Nat.le_add_right _ _) hw) (itemCost_le A 0 p facts.back! caps none msg off hw)
    rw [Nat.zero_add] at this; exact this
  | case b conds off =>
    have h1 := sumOf_size Cond.weight Cond.weight_pos conds
    have hw : sumOf Cond.weight conds + 1 ≤ (Clause.case b conds off).weight := by simp only [Clause.weight]; omega
    have hm := Nat.mul_le_mul_right (L + 10) hw
    refine Costs.le (k := conds.size + sumOf Cond.weight conds * (L + 9)) ((bindArgs_costs env.unit off bs.toList {} {}).bind0 fun r _ => ?_) (by simp only [Nat.add_mul, Nat.mul_add] at *; omega)
    obtain ⟨k, fl⟩ := r
    refine Costs.tick ?_
    refine (kindConds_costs (A := A) he (lenBounds conds) fl conds.toList k #[] (w := 0) (fun c hc => hL c (Array.mem_toList_iff.mp hc)) ⟨by simp, by simp, by simp⟩).mono (Nat.le_refl _) fun items h => ?_
    rw [Nat.zero_add] at h
    refine ⟨h.1, Nat.le_trans h.2.1 (Nat.le_trans (Nat.le_succ _) hw), Nat.le_trans h.2.2 (Nat.mul_le_mul_right _ (Nat.le_trans (Nat.le_succ _) hw))⟩

/-! ## Automata, and the clause as it runs -/

theorem patClause_costs (env : Env) (sc : SClause) : Costs n (patClause env sc) (sc.out.toList.map fun it => heldBy it - 1).sum := by
  unfold patClause
  dsimp only
  rw [← Array.forIn_toList]
  refine Costs.le (k := (sc.out.toList.map fun it => heldBy it - 1).sum + 0) ((Costs.forIn (c := fun it => heldBy it - 1) (fun _ => True) (fun it _ st _ => ?_) trivial).bind fun st _ => .pure trivial) (Nat.le_refl _)
  · cases it with
    | is a B bound checks caps msg =>
      refine (Costs.tick (m := autoCost B) ?_).le (by simp only [heldBy]; omega)
      dsimp only
      refine Costs.le (k := autoCost B + 0) ((autoOf_costs (B := B) (r := 0) (Nat.le_refl _) env.unit _).bind fun r _ => ?_) (Nat.le_refl _)
      repeat' first
        | exact .pure ⟨_, rfl, trivial⟩
        | exact .bad_bind
        | split
    | expr r fs msg => exact (Costs.tick_pure ⟨_, rfl, trivial⟩).le (by simp only [heldBy]; omega)

/-- **The steps of each clause by itself**: compared for the arguments and clauses that `addClause` has made. -/
theorem ownSteps_costs (rule : TRule) (unit : Nat) (cs : Array Clause) : Costs n (ownSteps rule unit cs) 0 := by
  unfold ownSteps
  dsimp only
  refine Costs.bind0 (P := fun _ => True) ?_ fun _ _ => .pure trivial
  rw [← Array.forIn_toList]
  refine Costs.forIn0 (fun c _ b => ?_) _
  cases c <;> exact .ite (fun _ => .bind0 (P := fun _ => True) .throw fun _ _ => .pure ⟨_, rfl, trivial⟩) fun _ => .pure ⟨_, rfl, trivial⟩

/-- The arguments of a rule so far: at most `k`, none through more than 130 types. -/
def ArgsFit (k : Nat) (args : Array ArgSteps) : Prop := args.size ≤ k ∧ ∀ a ∈ args, a.through.length ≤ 130

/-- **The automata of a clause, and the clause as it runs**: what its conditions held pays. -/
theorem addClause_costs (env : Env) (st : TRule × Array Nat) (sc : SClause) {k : Nat} (hs : ArgsFit k st.1.args) (hb : ∀ b ∈ sc.binds, b.through.length ≤ 130) :
    Costs n (addClause env st sc) (sumOf heldBy sc.out) fun st' => ArgsFit (k + sc.binds.size) st'.1.args := by
  have hsum : (sc.out.toList.map fun it => heldBy it - 1).sum + sc.out.size ≤ sumOf heldBy sc.out := by
    have : ∀ l : List CItem', (l.map fun it => heldBy it - 1).sum + l.length ≤ (l.map heldBy).sum := by
      intro l
      induction l with
      | nil => exact Nat.le_refl _
      | cons it l ih =>
        have : 1 ≤ heldBy it := by cases it <;> simp only [heldBy] <;> omega
        simp only [List.map_cons, List.sum_cons, List.length_cons]; omega
    have := this sc.out.toList
    rw [Array.length_toList] at this; exact this
  refine Costs.le ?_ hsum
  unfold addClause
  dsimp only
  refine (patClause_costs env sc).bind fun r _ => ?_
  obtain ⟨matchers, steps, ws⟩ := r
  have fin : ∀ takes, Costs n (finish sc.st sc.out matchers sc.named takes) sc.out.size := fun takes => by
    unfold finish
    exact Costs.tick_pure trivial
  dsimp only
  split
  · exact ((fin _).bind (m := 0) fun cl _ => .pure ⟨Nat.le_trans hs.1 (Nat.le_add_right _ _), hs.2⟩).le (Nat.le_refl _)
  · refine ((fin _).bind (m := 0) fun cl _ => .pure ⟨?_, fun a ha => ?_⟩).le (Nat.le_refl _)
    · simp only [Array.size_append, argSteps, Array.size_mapIdx]; exact Nat.add_le_add_right hs.1 _
    · rcases Array.mem_append.mp ha with ha | ha
      · exact hs.2 a ha
      · obtain ⟨i, hi, rfl⟩ := Array.mem_mapIdx.mp ha
        exact hb _ (Array.getElem_mem hi)

/-! ## The size of a clause -/

theorem ItemsWritten.wf {D : FileSt} {env : Env} {call : Nat → List Inl → Inl} {str : Nat → String} {κ : String → Kind} {may : String → Bool} {callN : String → List Inl → Inl} {nA : Nat} : ∀ {its : List KItem} {names : List String} {cds : List Cond},
    ItemsWritten κ may D call str callN nA names cds its → (∀ it ∈ its, ItemPaid n it) → (∀ x ∈ itemUses its, Scoped env x) → ItemsWf D env n names.length its
  | [], _, _, _, _, _ => trivial
  | it :: its, names, [], h, _, _ => by cases it <;> exact h.elim
  | .expr body free w fs msg off :: its, names, cd :: cds, h, hp, hs => by
    obtain ⟨⟨e, _, nf, slotsK, ks, C, _⟩, _, _, h3⟩ := h
    exact ⟨⟨hp _ List.mem_cons_self, nf, C.wf⟩, h3.wf (fun it hi => hp it (List.mem_cons_of_mem _ hi)) hs⟩
  | .is a p f caps b msg off :: its, names, cd :: cds, h, hp, hs => by
    obtain ⟨_, _, _, h3⟩ := h
    refine ⟨⟨hp _ List.mem_cons_self, hs _ (by simp [itemUses, KItem.use?])⟩, ?_⟩
    have := h3.wf (fun it hi => hp it (List.mem_cons_of_mem _ hi)) fun x hx => hs x (by
      rw [show KItem.is a p f caps b msg off :: its = [.is a p f caps b msg off] ++ its from rfl, itemUses_append]; exact List.mem_append_right _ hx)
    simpa [capCount] using this

/-- What is known of a clause after scope and kinds. -/
theorem KcOk.wf {D : FileSt} {env : Env} {call : Nat → List Inl → Inl} {str : Nat → String} {callN : String → List Inl → Inl} {kc : KClause} (h : KcOk D call str callN kc) (hp : ∀ it ∈ kc.items, ItemPaid n it) (hs : ∀ x ∈ itemUses kc.items.toList, Scoped env x) :
    ItemsWf D env n (kc.clause.args kc.binds).length kc.items.toList := by
  obtain ⟨names, κ, may, g1, _, _, _, g3⟩ := h
  rw [g1]
  cases hc : kc.clause with
  | case b conds off => rw [hc] at g3; exact g3.2.wf (fun it hi => hp it (Array.mem_toList_iff.mp hi)) hs
  | tag p msg off =>
    rw [hc] at g3
    obtain ⟨n', f, caps, off', rfl, g4⟩ := g3
    rw [g4] at hp hs ⊢
    exact ⟨⟨hp (.is 0 p f caps none msg off') (by simp), hs _ (by simp [itemUses, KItem.use?])⟩, trivial⟩

/-- The names of a binder are the first values of its clause's program. -/
theorem argVals_runs : ∀ (bs : List Bound) (i : Nat) {P P' : Prog} {vs vs' : Array Nat}, Keyed P → (∀ v, v < P.vals.size → ∃ j, P.vals[v]!.key = .arg j) → (∀ v ∈ vs, v < P.vals.size) → argVals bs i P vs = (vs', P') →
    Keyed P' ∧ (∀ v, v < P'.vals.size → ∃ j, P'.vals[v]!.key = .arg j) ∧ (∀ v ∈ vs', v < P'.vals.size) ∧ P'.vals.size ≤ P.vals.size + bs.length ∧ vs'.size = vs.size + bs.length
  | [], i, P, P', vs, vs', h, hk, hv, hc => by cases hc; exact ⟨h, hk, hv, Nat.le_refl _, rfl⟩
  | b :: bs, i, P, P', vs, vs', h, hk, hv, hc => by
    unfold argVals at hc
    generalize ha : P.add { key := .arg i, iv := b.iv, origin := if b.reads then some i else none, u64 := b.kind == .cmp .uint64 } = x at hc
    obtain ⟨v1, P1⟩ := x
    dsimp only at hc
    have h1 : Keyed P1 ∧ (∀ v, v < P1.vals.size → ∃ j, P1.vals[v]!.key = .arg j) ∧ v1 < P1.vals.size ∧ P.vals.size ≤ P1.vals.size ∧ P1.vals.size ≤ P.vals.size + 1 := by
      rcases add_cases ha with ⟨a1, rfl⟩ | ⟨a1, rfl, rfl⟩
      · obtain ⟨w, b1, _⟩ := (h.ids _ _).mp a1
        exact ⟨h, hk, lt_of_getElem? b1, Nat.le_refl _, Nat.le_succ _⟩
      · refine ⟨h.push a1 (fun o ho => by cases ho) fun _ => ⟨i, rfl⟩, fun v hv => ?_, by simp, by simp, by simp⟩
        dsimp only at hv ⊢
        by_cases hlt : v < P.vals.size
        · rw [getElem!_push_lt hlt]; exact hk v hlt
        · have : v = P.vals.size := by simp at hv; omega
          subst this; rw [getElem!_push_eq]; exact ⟨i, rfl⟩
    obtain ⟨g1, g2, g3, g4, g5⟩ := h1
    obtain ⟨k1, k2, k3, k4, k5⟩ := argVals_runs bs (i + 1) g1 g2 (fun v hv' => by
      rcases Array.mem_push.mp hv' with hv' | rfl
      · exact Nat.lt_of_lt_of_le (hv v hv') g4
      · exact g3) hc
    exact ⟨k1, k2, k3, by rw [List.length_cons]; omega, by rw [k5, Array.size_push, List.length_cons]; omega⟩

section
variable {D : FileSt} {env : Env} {named : Array PTree} {A N : Nat}

theorem sizeItems_runs (hD : FileOk D) (hf : FnsFit D) (hn : n ≤ D.fns.size) (hE : EnvFits D env.pats) (hO : EnvOk env named) (hA : 4 + lookupSteps (N + 2000 * 2 ^ 24) ≤ A) (isTag : Bool) (tdOff : Nat) : ∀ (its : List KItem) {sz : SizeSt} {s : LoadSt FileSt},
    ItemsWf D env n sz.slots.size its → SzOk sz → s.data = D → s.cost ≤ loadBudget → sz.st.P.vals.size + 96 * its.length ≤ N + 2000 * charged s →
    Exec (sizeItems env isTag tdOff its sz) s (fun sz' t => t.data = D ∧ Settled (perEntry A) (holds A sz + (its.map fun it => 1 + itemCost A it).sum) (holds A sz') s t)
      fun _ t => Lost (perEntry A) (holds A sz + (its.map fun it => 1 + itemCost A it).sum) s t
  | [], sz, s, _, _, hs, _, _ => by
    unfold sizeItems
    exact Exec.pure ⟨hs, .refl (Nat.le_add_right _ _)⟩
  | it :: its, sz, s, hw, h, hs, hc, hN => by
    unfold sizeItems
    simp only [List.map_cons, List.sum_cons, List.length_cons] at hN ⊢
    refine Exec.tick fun t ht => ?_
    have p1 : Settled (perEntry A) (holds A sz + (1 + itemCost A it + (its.map fun it => 1 + itemCost A it).sum)) (holds A sz + itemCost A it + (its.map fun it => 1 + itemCost A it).sum) s t := (ht.settled (holds A sz + itemCost A it + (its.map fun it => 1 + itemCost A it).sum)).mono (by omega)
    have e1 : charged t = charged s := by unfold charged; rw [ht.entries, ht.pairs]
    refine Exec.bind ((sizeItem_runs hD hf hn hE hO hA isTag hw.1 h (ht.data.trans hs) (ht.later.cost hc) (by rw [e1]; omega)).mono ?_ fun _ _ g => p1.then (g.mono (by omega)))
    rintro sz' t2 ⟨g1, g2, g3, g4, g5⟩
    have p2 := p1.trans (g5.mono (cr' := holds A sz + itemCost A it + (its.map fun it => 1 + itemCost A it).sum) (u' := holds A sz' + (its.map fun it => 1 + itemCost A it).sum) (by omega))
    refine Exec.ite (fun _ => Exec.bind (Exec.throw p2.lost)) fun _ => ?_
    refine (sizeItems_runs hD hf hn hE hO hA isTag tdOff its (by rw [g3]; exact hw.2) g2 g1 (p2.later.cost hc) (by rw [e1] at g4; omega)).mono ?_ fun _ _ g => p2.then g
    exact fun sz2 t3 g => ⟨g.1, p2.trans g.2⟩

/-- **A clause compiled**, but for its automata: what it takes that isn't charged is written in it. -/
theorem sizeClause_runs (hD : FileOk D) (hf : FnsFit D) (hn : n ≤ D.fns.size) (hE : EnvFits D env.pats) (hO : EnvOk env named) (hA : 4 + lookupSteps (N + 2000 * 2 ^ 24) ≤ A) (tdOff : Nat) {kc : KClause} (hk : KindPaid n A kc.clause.weight kc.items) (hb : BindFits kc.clause kc.binds)
    (hw : ItemsWf D env n (kc.clause.args kc.binds).length kc.items.toList) (hN : 97 * kc.clause.weight ≤ N) {s : LoadSt FileSt} (hs : s.data = D) (hc : s.cost ≤ loadBudget) :
    Exec (sizeClause env tdOff kc) s (fun sc t => t.data = D ∧ sc.binds = kc.binds ∧ Settled (perEntry A) (kc.clause.weight * (100 + 97 * A)) (sumOf heldBy sc.out) s t)
      fun _ t => Lost (perEntry A) (kc.clause.weight * (100 + 97 * A)) s t := by
  have hargs : (kc.clause.args kc.binds).length ≤ kc.clause.weight := by
    have h1 := hb.size
    have h2 := kc.clause.weight_pos
    cases hcl : kc.clause with
    | case b cs o => rw [hcl] at h1; simpa [Clause.args] using h1
    | tag p m o => rw [hcl] at h2; simpa [Clause.args] using h2
  unfold sizeClause
  dsimp only
  generalize ha : argVals (kc.clause.args kc.binds) 0 {} #[] = x
  obtain ⟨named', P⟩ := x
  obtain ⟨a1, a2, a3, a4, a5⟩ := argVals_runs _ 0 ⟨fun k i => by simp, fun i v o h => by simp at h, fun i v h => by simp at h⟩ (fun v h => absurd h (Nat.not_lt_zero _)) (by simp) ha
  simp only [Array.size_empty, Nat.zero_add] at a4 a5
  dsimp only
  have h0 : ∀ ops, SzOk { st := { P, ops }, slots := named' } := fun ops => ⟨⟨a1, Nat.zero_le _, fun v i hv hk => by obtain ⟨j, hj⟩ := a2 v hv; rw [hj] at hk; cases hk⟩, a3, fun f as r h => by simp at h⟩
  have hlen : kc.items.toList.length ≤ kc.clause.weight := by rw [Array.length_toList]; exact hk.2.1
  have hcost : ∀ ops, holds A { st := { P, ops }, slots := named' } + (kc.items.toList.map fun it => 1 + itemCost A it).sum ≤ kc.clause.weight * (100 + 97 * A) := fun ops => by
    have h1 : A * unfound P #[] ≤ A * kc.clause.weight := Nat.mul_le_mul_left _ (by have := unfound_le P #[]; omega)
    have h2 := hk.2.2
    unfold holds
    dsimp only
    rw [sumOf_empty]
    rw [Nat.mul_comm A kc.clause.weight] at h1
    have h3 : kc.clause.weight * (100 + 97 * A) = kc.clause.weight * (100 + 96 * A) + kc.clause.weight * A := by rw [← Nat.mul_add]; congr 1; omega
    omega
  refine Exec.bind ((sizeItems_runs hD hf hn hE hO hA _ tdOff kc.items.toList (by dsimp only; rw [a5]; exact hw) (h0 _) hs hc (by dsimp only; omega)).mono ?_ fun _ _ g => g.mono (hcost _))
  rintro sz t ⟨g1, g2⟩
  refine Exec.ite (fun _ => Exec.bind (Exec.throw (g2.lost.mono (hcost _)))) fun _ => Exec.pure ⟨g1, rfl, g2.mono (Nat.add_le_add (hcost _) (Nat.le_add_left _ _))⟩

end

end Haus.Compiled
