import Haus.RuleLang.Proofs.EvalCost
import Haus.RuleLang.Proofs.LoadLoops
import Haus.RuleLang.Proofs.Inlinable

/-!
# Nothing is evaluated before step 4 has checked its size

Loading evaluates capture ranges' ends and computes the intervals of ranges'
ends and conditions (steps 5 and 6, through `LoadEval`). Such an evaluation
costs what the expression is after inlining, which can be exponential in the
text (`fn f_i(x) = f_(i−1)(x) + f_(i−1)(x)`). Step 4 counts that size first
and rejects anything over 4096 nodes or 128 levels; the order of the steps
is what keeps loading cheap. Until 2026-12-03 range ends were not counted,
and every engine, this model included, did 2^60 work on `0..f60(0)`.

`load_sized` states the order as a property of `load` itself: loading with
an evaluator that refuses every expression over the limits, or in
definitions not built as loading builds them (`LoadEval.sized`), gives
exactly what `load` gives. So `load` never needs to evaluate anything step 4
has not checked; an evaluation moved before step 4, or a range end left out
of its count, makes the theorem false (with the doubling chain, `sized`
reports a range that isn't constant where `load` reports `rule-too-large`).
With `evalConst_cost` and `ivOf_cost` (`Proofs/EvalCost.lean`), each
evaluation loading performs takes at most `4096 · 258` steps
(`load_eval_cheap`).

The pieces: the range ends of a pattern (`Pat.rangeEnds`, those `capRanges`,
`capIv` and `expand` evaluate) are within the pattern's condition nodes and
nesting (`rangeEnds_sized`, using step 3: no capture in a repetition); the
evaluating steps depend on the evaluator only at those ends
(`capRanges_congr`, `capIv_congr`, `expand_congr`); `loadPat` and `loadType`
reach them only after step 4 passed (`loadPat_sized`, `loadType_sized`); and
the definitions `loadDefs` passes on are `GoodEnv` (`loadDefs_sized`).
-/

namespace Haus.RuleLang
open Haus

/-! ## An evaluator that refuses what step 4 hasn't checked -/

/-- The error `LoadEval.sized` reports for an expression over the limits; `load` never reports it (`load_sized`). -/
def unsizedError : LoadError := ⟨.tooLarge, "evaluated before step 4 checked its size"⟩

/--
`evalConst` and `ivOf`, but only for an expression within the limits of
§7.4 and §7.5 (`Sized`) in definitions loading built (`GoodEnv`): there each
costs at most `4096 · 258` steps (`evalConst_cost`, `ivOf_cost`). Anything
else is refused without evaluating it: no value, or `unsizedError`.
-/
@[reducible] noncomputable def LoadEval.sized : LoadEval := by
  classical exact
  { const := fun env fuel e => if Sized env e ∧ GoodEnv env then evalConst env.fns fuel e else none
    iv := fun env fuel ctx e => if Sized env e ∧ GoodEnv env then ivOf env fuel ctx e else .error unsizedError }

/-- Two evaluators agree on `e`. -/
def EvalAgree (I J : LoadEval) (env : Env) (fuel : Nat) (e : Expr) : Prop :=
  I.const env fuel e = J.const env fuel e ∧ ∀ ctx, I.iv env fuel ctx e = J.iv env fuel ctx e

theorem sized_agree {env : Env} (fuel : Nat) {e : Expr} (hs : Sized env e) (hg : GoodEnv env) :
    EvalAgree LoadEval.sized LoadEval.std env fuel e := by
  refine ⟨?_, fun ctx => ?_⟩
  · unfold LoadEval.sized; dsimp only; split
    · rfl
    · next h => exact absurd ⟨hs, hg⟩ h
  · unfold LoadEval.sized; dsimp only; split
    · rfl
    · next h => exact absurd ⟨hs, hg⟩ h

/-! ## The range ends of a pattern -/

/-- Both ends of every capture range `capRanges`, `capIv` and `expand` evaluate (not those inside named patterns). -/
def Pat.rangeEnds : Pat → List Expr
  | .group p | .opt p | .star p | .count p _ _ => p.rangeEnds
  | .cap _ p r => (match r with | some (lo, hi) => [lo, hi] | none => []) ++ p.rangeEnds
  | .seq ps | .alt ps => ps.attach.flatMap fun ⟨p, _⟩ => p.rangeEnds
  | _ => []
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

theorem rangeEnds_cap (x : String) (p : Pat) (r : Option (Expr × Expr)) :
    (Pat.cap x p r).rangeEnds = (match r with | some (lo, hi) => [lo, hi] | none => []) ++ p.rangeEnds := by
  rw [Pat.rangeEnds.eq_def]

theorem rangeEnds_seq (ps : List Pat) : (Pat.seq ps).rangeEnds = ps.flatMap Pat.rangeEnds := by
  rw [Pat.rangeEnds]; simp

theorem rangeEnds_alt (ps : List Pat) : (Pat.alt ps).rangeEnds = ps.flatMap Pat.rangeEnds := by
  rw [Pat.rangeEnds]; simp

/-- In a repetition there is no capture (step 3), so no range end. -/
theorem rangeEnds_rep {env : Env} : ∀ {p : Pat}, PatWF env true p → p.rangeEnds = []
  | _, .lit => by simp [Pat.rangeEnds]
  | _, .range _ => by simp [Pat.rangeEnds]
  | _, .cls _ => by simp [Pat.rangeEnds]
  | _, .pat _ _ _ => by simp [Pat.rangeEnds]
  | _, .group h => by rw [Pat.rangeEnds]; exact rangeEnds_rep h
  | _, .opt h => by rw [Pat.rangeEnds]; exact rangeEnds_rep h
  | _, .star h => by rw [Pat.rangeEnds]; exact rangeEnds_rep h
  | _, .count h _ => by rw [Pat.rangeEnds]; exact rangeEnds_rep h
  | _, .seq (ps := ps) h => by
    rw [rangeEnds_seq, List.flatMap_eq_nil_iff]; exact fun p hp => rangeEnds_rep (h p hp)
  | _, .alt (ps := ps) h => by
    rw [rangeEnds_alt, List.flatMap_eq_nil_iff]; exact fun p hp => rangeEnds_rep (h p hp)

theorem foldl_cond (g : PatFacts → PatFacts → PatFacts)
    (hg : ∀ a f, (g a f).condNodes = a.condNodes + f.condNodes ∧ (g a f).depth = max a.depth f.depth) :
    ∀ (fs : List PatFacts) (a : PatFacts),
      a.condNodes ≤ (fs.foldl g a).condNodes ∧ a.depth ≤ (fs.foldl g a).depth ∧
      ∀ f ∈ fs, f.condNodes ≤ (fs.foldl g a).condNodes ∧ f.depth ≤ (fs.foldl g a).depth
  | [], a => ⟨Nat.le_refl _, Nat.le_refl _, fun _ h => by cases h⟩
  | f :: fs, a => by
    obtain ⟨h1, h2, h3⟩ := foldl_cond g hg fs (g a f)
    simp only [List.foldl_cons]
    have := (hg a f).1; have := (hg a f).2
    refine ⟨by omega, by omega, fun f' hf' => ?_⟩
    rcases List.mem_cons.mp hf' with rfl | hf'
    · omega
    · exact h3 f' hf'

theorem seqFacts_le (fs : List PatFacts) : ∀ f ∈ fs, f.condNodes ≤ (seqFacts fs).condNodes ∧ f.depth ≤ (seqFacts fs).depth := by
  unfold seqFacts
  refine (foldl_cond _ ?_ fs _).2.2
  intro a f; exact ⟨rfl, rfl⟩

theorem altFacts_le (fs : List PatFacts) : ∀ f ∈ fs, f.condNodes ≤ (altFacts fs).condNodes ∧ f.depth ≤ (altFacts fs).depth := by
  cases fs with
  | nil => intro f h; cases h
  | cons f0 fs =>
    unfold altFacts
    have h := foldl_cond (fun a f => ⟨a.nodes + f.nodes, a.positions + f.positions, a.caps + f.caps,
      max a.depth f.depth, maxO a.longest f.longest, maxO a.bound f.bound, a.nullable || f.nullable,
      a.digits && f.digits, a.condNodes + f.condNodes, a.tagged || f.tagged⟩) (fun _ _ => ⟨rfl, rfl⟩) fs
      { f0 with nodes := f0.nodes + 1 }
    intro f hf
    rcases List.mem_cons.mp hf with rfl | hf
    · exact ⟨h.1, h.2.1⟩
    · exact h.2.2 f hf

/-- **A pattern's range ends are within its condition nodes and its nesting** (step 3 passed: no capture in a repetition). -/
theorem rangeEnds_sized {env : Env} : ∀ {p : Pat}, PatWF env false p →
    ∀ e ∈ p.rangeEnds, exprNodes env e ≤ (patFacts env p).condNodes ∧ exprDepth env e ≤ (patFacts env p).depth
  | _, .lit => by simp [Pat.rangeEnds]
  | _, .range _ => by simp [Pat.rangeEnds]
  | _, .cls _ => by simp [Pat.rangeEnds]
  | _, .pat _ _ _ => by simp [Pat.rangeEnds]
  | _, .group h => fun e he => by
    rw [Pat.rangeEnds] at he; rw [patFacts]
    have := rangeEnds_sized h e he; simp only; omega
  | _, .opt h => fun e he => by
    rw [Pat.rangeEnds] at he; rw [patFacts]; exact rangeEnds_sized h e he
  | _, .star h => fun e he => by
    rw [Pat.rangeEnds, rangeEnds_rep h] at he; cases he
  | _, .count h _ => fun e he => by
    rw [Pat.rangeEnds, rangeEnds_rep h] at he; cases he
  | _, .cap (x := x) (p := p) (r := r) h => fun e he => by
    rw [rangeEnds_cap] at he
    have ih := rangeEnds_sized h
    cases r with
    | none =>
      simp only [patFacts, List.nil_append] at he ⊢
      have := ih e he; omega
    | some lohi =>
      obtain ⟨lo, hi⟩ := lohi
      simp only [patFacts]
      rcases List.mem_append.mp he with he | he
      · simp only [List.mem_cons, List.not_mem_nil, or_false] at he
        rcases he with rfl | rfl <;> omega
      · have := ih e he; omega
  | _, .seq (ps := ps) h => fun e he => by
    rw [rangeEnds_seq, List.mem_flatMap] at he
    obtain ⟨p, hp, he⟩ := he
    rw [patFacts_seq]
    have := rangeEnds_sized (h p hp) e he
    have := seqFacts_le (ps.map (patFacts env)) (patFacts env p) (List.mem_map.mpr ⟨p, hp, rfl⟩)
    omega
  | _, .alt (ps := ps) h => fun e he => by
    rw [rangeEnds_alt, List.mem_flatMap] at he
    obtain ⟨p, hp, he⟩ := he
    rw [patFacts_alt]
    have := rangeEnds_sized (h p hp) e he
    have := altFacts_le (ps.map (patFacts env)) (patFacts env p) (List.mem_map.mpr ⟨p, hp, rfl⟩)
    omega



/-! ## The evaluating steps depend on the evaluator only at the range ends -/

theorem mem_rangeEnds_of {p : Pat} {e : Expr} (q : Pat) (hq : q.rangeEnds = p.rangeEnds) (he : e ∈ p.rangeEnds) :
    e ∈ q.rangeEnds := hq ▸ he

theorem rangeEnds_group (p : Pat) : (Pat.group p).rangeEnds = p.rangeEnds := by rw [Pat.rangeEnds.eq_def]
theorem rangeEnds_opt (p : Pat) : (Pat.opt p).rangeEnds = p.rangeEnds := by rw [Pat.rangeEnds.eq_def]
theorem rangeEnds_star (p : Pat) : (Pat.star p).rangeEnds = p.rangeEnds := by rw [Pat.rangeEnds.eq_def]
theorem rangeEnds_count (p : Pat) (lo : Nat) (hi : Option Nat) : (Pat.count p lo hi).rangeEnds = p.rangeEnds := by
  rw [Pat.rangeEnds.eq_def]

theorem capRanges_congr (I J : LoadEval) (env : Env) (fuel : Nat) :
    ∀ p : Pat, (∀ e ∈ p.rangeEnds, EvalAgree I J env fuel e) → @capRanges I env fuel p = @capRanges J env fuel p
  | .lit _, _ | .range _ _, _ | .name _, _ => by simp only [capRanges]
  | .group p, h => by
    simp only [capRanges]; exact capRanges_congr I J env fuel p fun e he => h e (by rw [rangeEnds_group]; exact he)
  | .opt p, h => by
    simp only [capRanges]; exact capRanges_congr I J env fuel p fun e he => h e (by rw [rangeEnds_opt]; exact he)
  | .star p, h => by
    simp only [capRanges]; exact capRanges_congr I J env fuel p fun e he => h e (by rw [rangeEnds_star]; exact he)
  | .count p _ _, h => by
    simp only [capRanges]; exact capRanges_congr I J env fuel p fun e he => h e (by rw [rangeEnds_count]; exact he)
  | .cap x p r, h => by
    have ih := capRanges_congr I J env fuel p fun e he => h e (by rw [rangeEnds_cap]; exact List.mem_append_right _ he)
    cases r with
    | none => simp only [capRanges, ih]
    | some lohi =>
      obtain ⟨lo, hi⟩ := lohi
      simp only [capRanges]
      have hlo := h lo (by rw [rangeEnds_cap]; simp)
      have hhi := h hi (by rw [rangeEnds_cap]; simp)
      simp only [hlo.1, hhi.1, hlo.2, hhi.2, ih]
  | .seq ps, h => by
    simp only [capRanges]
    congr 1; funext ⟨q, hq⟩
    exact capRanges_congr I J env fuel q fun e he => h e (by rw [rangeEnds_seq]; exact List.mem_flatMap.mpr ⟨q, hq, he⟩)
  | .alt ps, h => by
    simp only [capRanges]
    congr 1; funext ⟨q, hq⟩
    exact capRanges_congr I J env fuel q fun e he => h e (by rw [rangeEnds_alt]; exact List.mem_flatMap.mpr ⟨q, hq, he⟩)
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

theorem capIv_congr (I J : LoadEval) (env : Env) (fuel : Nat) :
    ∀ p : Pat, (∀ e ∈ p.rangeEnds, EvalAgree I J env fuel e) → @capIv I env fuel p = @capIv J env fuel p
  | .lit _, _ | .range _ _, _ | .name _, _ => by simp only [capIv]
  | .group p, h => by
    simp only [capIv]; exact capIv_congr I J env fuel p fun e he => h e (by rw [rangeEnds_group]; exact he)
  | .opt p, h => by
    simp only [capIv]; exact capIv_congr I J env fuel p fun e he => h e (by rw [rangeEnds_opt]; exact he)
  | .star p, h => by
    simp only [capIv]; exact capIv_congr I J env fuel p fun e he => h e (by rw [rangeEnds_star]; exact he)
  | .count p _ _, h => by
    simp only [capIv]; exact capIv_congr I J env fuel p fun e he => h e (by rw [rangeEnds_count]; exact he)
  | .cap x p r, h => by
    have ih := capIv_congr I J env fuel p fun e he => h e (by rw [rangeEnds_cap]; exact List.mem_append_right _ he)
    cases r with
    | none => simp only [capIv, ih]
    | some lohi =>
      obtain ⟨lo, hi⟩ := lohi
      simp only [capIv]
      have hlo := h lo (by rw [rangeEnds_cap]; simp)
      have hhi := h hi (by rw [rangeEnds_cap]; simp)
      simp only [hlo.1, hhi.1, ih]
  | .seq ps, h => by
    simp only [capIv]
    congr 1; funext ⟨q, hq⟩
    exact capIv_congr I J env fuel q fun e he => h e (by rw [rangeEnds_seq]; exact List.mem_flatMap.mpr ⟨q, hq, he⟩)
  | .alt ps, h => by
    simp only [capIv]
    congr 1; funext ⟨q, hq⟩
    exact capIv_congr I J env fuel q fun e he => h e (by rw [rangeEnds_alt]; exact List.mem_flatMap.mpr ⟨q, hq, he⟩)
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

theorem expand_congr (I J : LoadEval) (env : Env) (fuel : Nat) :
    ∀ (p : Pat), (∀ e ∈ p.rangeEnds, EvalAgree I J env fuel e) → ∀ k, @expand I env fuel k p = @expand J env fuel k p
  | .lit _, _, _ | .range _ _, _, _ | .name _, _, _ => by simp only [expand]
  | .group p, h, k => by
    simp only [expand]; exact expand_congr I J env fuel p (fun e he => h e (by rw [rangeEnds_group]; exact he)) k
  | .opt p, h, k => by
    simp only [expand]; rw [expand_congr I J env fuel p (fun e he => h e (by rw [rangeEnds_opt]; exact he)) k]
  | .star p, h, k => by
    simp only [expand]; rw [expand_congr I J env fuel p (fun e he => h e (by rw [rangeEnds_star]; exact he)) k]
  | .count p _ _, h, k => by
    simp only [expand]; rw [expand_congr I J env fuel p (fun e he => h e (by rw [rangeEnds_count]; exact he)) k]
  | .cap x p r, h, k => by
    have ih := expand_congr I J env fuel p fun e he => h e (by rw [rangeEnds_cap]; exact List.mem_append_right _ he)
    cases r with
    | none => simp only [expand, ih]
    | some lohi =>
      obtain ⟨lo, hi⟩ := lohi
      simp only [expand]
      have hlo := h lo (by rw [rangeEnds_cap]; simp)
      have hhi := h hi (by rw [rangeEnds_cap]; simp)
      simp only [hlo.1, hhi.1, ih]
  | .seq ps, h, k => by
    have ih : ∀ q ∈ ps, ∀ k, @expand I env fuel k q = @expand J env fuel k q := fun q hq =>
      expand_congr I J env fuel q fun e he => h e (by rw [rangeEnds_seq]; exact List.mem_flatMap.mpr ⟨q, hq, he⟩)
    simp only [expand]
    have hf : ∀ (acc : List Core × List PostCheck × List CapInfo × Nat) (y : {q // q ∈ ps}),
        @expand I env fuel acc.2.2.2 y.1 = @expand J env fuel acc.2.2.2 y.1 := fun acc y => ih y.1 y.2 _
    simp only [hf]
  | .alt ps, h, k => by
    have ih : ∀ q ∈ ps, ∀ k, @expand I env fuel k q = @expand J env fuel k q := fun q hq =>
      expand_congr I J env fuel q fun e he => h e (by rw [rangeEnds_alt]; exact List.mem_flatMap.mpr ⟨q, hq, he⟩)
    simp only [expand]
    have hf : ∀ (acc : List Core × List PostCheck × List CapInfo × Nat) (y : {q // q ∈ ps}),
        @expand I env fuel acc.2.2.2 y.1 = @expand J env fuel acc.2.2.2 y.1 := fun acc y => ih y.1 y.2 _
    simp only [hf]
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

theorem compilePat_congr (I J : LoadEval) (env : Env) (fuel : Nat) (p : Pat)
    (h : ∀ e ∈ p.rangeEnds, EvalAgree I J env fuel e) (k : Nat) :
    @compilePat I env fuel p k = @compilePat J env fuel p k := by
  unfold compilePat
  rw [expand_congr I J env fuel p h k]


/-! ## Loading reaches them only after step 4 -/

theorem bind_congr' {ε α β : Type} {m : Except ε α} {f g : α → Except ε β} (h : ∀ a, m = .ok a → f a = g a) :
    m >>= f = m >>= g := by
  cases m with
  | error e => rfl
  | ok a => exact h a rfl

theorem bind_congr2 {ε α β : Type} {m m' : Except ε α} {f g : α → Except ε β} (hm : m = m')
    (h : ∀ a, m' = .ok a → f a = g a) : m >>= f = m' >>= g := by
  subst hm; exact bind_congr' h

theorem forIn_congr_mem {α σ : Type} (l : List α) (init : σ) (f g : α → σ → Load (ForInStep σ))
    (h : ∀ a ∈ l, ∀ s, f a s = g a s) : forIn l init f = forIn l init g := by
  induction l generalizing init with
  | nil => rfl
  | cons a l ih =>
    simp only [List.forIn_cons]
    rw [h a (by simp) init]
    refine bind_congr' fun r _ => ?_
    cases r with
    | done s => rfl
    | yield s => exact ih s fun b hb => h b (by simp [hb])

theorem check_ok {b : Bool} {code : ErrCode} {reason : String} {u : Unit} (h : check b code reason = .ok u) :
    b = true := by
  unfold check at h; split at h
  · assumption
  · cases h

theorem patLimits_depth {env : Env} {f : PatFacts} {p : Pat} {u : Unit} (h : patLimits env f p = .ok u) :
    f.depth ≤ maxNesting := by
  unfold patLimits at h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  simpa using check_ok h

theorem le_foldl_add (g : Expr → Nat) : ∀ (l : List Expr) (n : Nat),
    n ≤ l.foldl (fun n e => n + g e) n ∧ ∀ e ∈ l, g e ≤ l.foldl (fun n e => n + g e) n
  | [], _ => ⟨Nat.le_refl _, fun _ h => by cases h⟩
  | a :: l, n => by
    obtain ⟨h1, h2⟩ := le_foldl_add g l (n + g a)
    simp only [List.foldl_cons]
    refine ⟨by omega, fun e he => ?_⟩
    rcases List.mem_cons.mp he with rfl | he
    · omega
    · exact h2 e he

/-- A loop of checks that passed: each check passed. -/
theorem forIn_checks {l : List Expr} {P : Expr → Bool} {code : ErrCode} {reason : String} {u : PUnit}
    (h : forIn l PUnit.unit (fun e (_ : PUnit) => do check (P e) code reason; pure (ForInStep.yield PUnit.unit)) = .ok u) :
    ∀ e ∈ l, P e = true :=
  forIn_inv l _ (fun pre _ => ∀ e ∈ pre, P e = true)
    (fun pre a rest s r _ hI hf => by
      obtain ⟨_, h1, h2⟩ := bind_ok hf
      cases h2
      refine ⟨_, rfl, fun e he => ?_⟩
      rcases List.mem_append.mp he with he | he
      · exact hI e he
      · simp only [List.mem_singleton] at he; subst he; exact check_ok h1)
    _ (fun _ h => by cases h) _ h

/-- **A named pattern**: `loadPat` evaluates only what its step 4 checked. -/
theorem loadPat_sized (env : Env) (hg : GoodEnv env) (fuel : Nat) (tbl : KState) (spent : Nat) (body : Pat)
    (conds : List Cond) :
    @loadPat LoadEval.sized env fuel tbl spent body conds = loadPat env fuel tbl spent body conds := by
  unfold loadPat
  refine bind_congr' fun r h3 => ?_
  -- step 3: the body is well scoped
  obtain ⟨caps, t1, h3a, _⟩ := kbind_ok h3
  have hwf := scopePat_wf env fuel body false [] tbl caps t1 h3a
  obtain ⟨ctx, t⟩ := r
  dsimp only
  refine bind_congr' fun _ _ => ?_
  -- step 4
  refine bind_congr' fun u hp => ?_
  refine bind_congr' fun u' hc => ?_
  refine bind_congr' fun u'' hd => ?_
  refine bind_congr' fun _ _ => ?_
  refine bind_congr' fun _ _ => ?_
  have hdep := patLimits_depth hp
  have hcn := check_ok hc
  simp only [decide_eq_true_eq] at hcn hdep
  have hes := forIn_checks hd
  have hown := (le_foldl_add (exprNodes env) (condExprs conds) 0).2
  -- what step 5 and 6 evaluate is within the limits
  have hends : ∀ e ∈ body.rangeEnds, EvalAgree LoadEval.sized LoadEval.std env fuel e := fun e he => by
    have := rangeEnds_sized hwf e he
    exact sized_agree fuel ⟨by omega, by omega⟩ hg
  have hconds : ∀ e ∈ condExprs conds, EvalAgree LoadEval.sized LoadEval.std env fuel e := fun e he => by
    have := hown e he
    exact sized_agree fuel ⟨by omega, by simpa using hes e he⟩ hg
  rw [capIv_congr _ _ env fuel body hends, compilePat_congr _ _ env fuel body hends]
  refine bind_congr2 (capRanges_congr _ _ env fuel body hends) fun _ _ => ?_
  refine bind_congr2 (forIn_congr_mem _ _ _ _ fun e he s => ?_) fun _ _ => rfl
  rw [(hconds e he).2]


/-- What steps 3 and 4 establish for a pattern: well scoped, within the nesting and the condition nodes. -/
def PatSized (env : Env) (p : Pat) : Prop :=
  PatWF env false p ∧ (patFacts env p).depth ≤ maxNesting ∧ (patFacts env p).condNodes ≤ maxCondNodes

theorem PatSized.agree {env : Env} {p : Pat} (h : PatSized env p) (hg : GoodEnv env) (fuel : Nat) :
    ∀ e ∈ p.rangeEnds, EvalAgree LoadEval.sized LoadEval.std env fuel e := fun e he => by
  have := rangeEnds_sized h.1 e he
  exact sized_agree fuel ⟨by have := h.2.2; omega, by have := h.2.1; omega⟩ hg

/-- What steps 3 and 4 establish for a condition of a clause. -/
def CondSized (env : Env) (cd : Cond) : Prop :=
  match cd.body with
  | .is _ p => PatSized env p
  | .expr e => Sized env e

/-- What steps 3 and 4 establish for a clause. -/
def ClauseSized (env : Env) : Clause → Prop
  | .tag p _ => PatSized env p
  | .case _ conds => ∀ cd ∈ conds, CondSized env cd

/-- Step 3 for a condition, the part this file needs: its pattern is well scoped. -/
def CondWF (env : Env) (cd : Cond) : Prop :=
  match cd.body with
  | .is _ p => PatWF env false p
  | .expr _ => True

theorem loadType_sized (env : Env) (hg : GoodEnv env) (types : Types) (fuel : Nat) (tbl : KState) (spent : Nat)
    (name : String) (ps : List String) (body : Ty) (r : Rule) :
    @loadType LoadEval.sized env types fuel tbl spent name ps body r =
      loadType env types fuel tbl spent name ps body r := by
  unfold loadType
  split
  rotate_left
  · dsimp only; exact bind_congr' fun _ h => by cases h
  dsimp only
  refine bind_congr' fun cases hcases => ?_
  refine bind_congr' fun _ _ => ?_
  refine bind_congr' fun _ _ => ?_
  refine bind_congr' fun _ _ => ?_
  refine bind_congr' fun _ _ => ?_
  refine bind_congr' fun st2 h2 => ?_
  refine bind_congr' fun r3 h3 => ?_
  refine bind_congr' fun _ _ => ?_
  refine bind_congr' fun _ h4 => ?_
  refine bind_congr' fun _ _ => ?_
  refine bind_congr' fun _ _ => ?_
  refine bind_congr' fun _ _ => ?_
  -- step 2: one binding list per clause
  have H2 := forIn_inv _ _ (fun pre (st : List String × List (List (String × String))) => st.2.length = pre.length)
    ?s2 _ rfl _ h2
  case s2 =>
    intro pre a rest s rr _ hI hf
    cases a with
    | case b conds =>
      obtain ⟨_, _, hf⟩ := bind_ok hf
      split at hf
      · obtain ⟨_, _, hf⟩ := bind_ok hf -- no payload beside a tag clause
        obtain ⟨bs, _, hf⟩ := bind_ok hf
        cases hf; exact ⟨_, rfl, by simp [hI]⟩
      · obtain ⟨_, h', _⟩ := bind_ok hf; cases h'
    | tag p msg =>
      obtain ⟨_, _, hf⟩ := bind_ok hf
      cases hf; exact ⟨_, rfl, by simp [hI]⟩
  -- step 3: every pattern is well scoped
  obtain ⟨_, t3', h3, _⟩ := kbind_ok h3
  have H3 := forIn_inv_k _ _ (fun pre _ _ => ∀ cb ∈ pre, match cb.1 with
      | .tag p _ => PatWF env false p
      | .case _ conds => ∀ cd ∈ conds, CondWF env cd) ?s3 _ _ (fun _ h => by cases h) _ _ h3
  case s3 =>
    intro pre a rest s t rr t' _ hI hf
    obtain ⟨c, bs⟩ := a
    cases c with
    | tag p msg =>
      obtain ⟨caps, t1, h1, hf⟩ := kbind_ok hf
      cases hf
      refine ⟨_, rfl, fun cb hcb => ?_⟩
      rcases List.mem_append.mp hcb with hcb | hcb
      · exact hI cb hcb
      · simp only [List.mem_singleton] at hcb; subst hcb
        exact scopePat_wf env fuel p false [] t caps _ h1
    | case b conds =>
      obtain ⟨_, t1, h1, hf⟩ := kbind_ok hf
      obtain ⟨ctx', t2, h2', hf⟩ := kbind_ok hf
      cases hf
      have H := forIn_inv_k _ _ (fun pre _ _ => ∀ cd ∈ pre, CondWF env cd) ?s3' _ _ (fun _ h => by cases h) _ _ h2'
      case s3' =>
        intro pre' cd rest' ctx u r' u' _ hJ hg'
        obtain ⟨body', msg'⟩ := cd
        cases body' with
        | expr e =>
          obtain ⟨_, u1, _, hg'⟩ := kbind_ok hg'
          cases hg'
          refine ⟨_, rfl, fun cd' hcd => ?_⟩
          rcases List.mem_append.mp hcd with hcd | hcd
          · exact hJ cd' hcd
          · simp only [List.mem_singleton] at hcd; subst hcd; trivial
        | is x p =>
          dsimp only at hg'
          split at hg'
          · obtain ⟨_, u1, _, hg'⟩ := kbind_ok hg'
            obtain ⟨caps, u2, g2, hg'⟩ := kbind_ok hg'
            cases hg'
            refine ⟨_, rfl, fun cd' hcd => ?_⟩
            rcases List.mem_append.mp hcd with hcd | hcd
            · exact hJ cd' hcd
            · simp only [List.mem_singleton] at hcd; subst hcd
              exact scopePat_wf env fuel p false _ u1 caps _ g2
          · obtain ⟨_, _, g1, _⟩ := kbind_ok hg'
            exact (bad_ok g1).elim
      refine ⟨_, rfl, fun cb hcb => ?_⟩
      rcases List.mem_append.mp hcb with hcb | hcb
      · exact hI cb hcb
      · simp only [List.mem_singleton] at hcb; subst hcb
        exact H
  -- step 4: every clause within the limits
  have H4 := forIn_inv _ _ (fun pre _ => ∀ c ∈ pre, match c with
      | .tag p _ => (patFacts env p).depth ≤ maxNesting ∧ (patFacts env p).condNodes ≤ maxCondNodes
      | .case _ conds => ∀ cd ∈ conds, match cd.body with
        | .is _ p => (patFacts env p).depth ≤ maxNesting ∧ (patFacts env p).condNodes ≤ maxCondNodes
        | .expr e => Sized env e) ?s4 _ (fun _ h => by cases h) _ h4
  case s4 =>
    intro pre a rest _ rr _ hI hf
    cases a with
    | tag p msg =>
      obtain ⟨_, h1, hf⟩ := bind_ok hf
      obtain ⟨_, h2', hf⟩ := bind_ok hf
      cases hf
      refine ⟨_, rfl, fun c hc => ?_⟩
      rcases List.mem_append.mp hc with hc | hc
      · exact hI c hc
      · simp only [List.mem_singleton] at hc; subst hc
        exact ⟨patLimits_depth h1, by simpa using check_ok h2'⟩
    | case b conds =>
      obtain ⟨_, _, hf⟩ := bind_ok hf
      obtain ⟨⟨n, _⟩, hn, hf⟩ := bind_ok hf
      obtain ⟨_, hcn, hf⟩ := bind_ok hf
      cases hf
      have hcn' : n ≤ maxCondNodes := by simpa using check_ok hcn
      have H := forIn_inv _ _ (fun pre' (s : Nat × Nat) => ∀ cd ∈ pre', match cd.body with
          | .is _ p => (patFacts env p).depth ≤ maxNesting ∧ (patFacts env p).condNodes ≤ s.1
          | .expr e => exprDepth env e ≤ maxNesting ∧ exprNodes env e ≤ s.1) ?s4' _ (fun _ h => by cases h) _ hn
      case s4' =>
        intro pre' cd rest' s r'' _ hJ hg'
        obtain ⟨body', msg'⟩ := cd
        cases body' with
        | is x p =>
          obtain ⟨_, _, hg'⟩ := bind_ok hg'
          obtain ⟨_, g1, hg'⟩ := bind_ok hg'
          cases hg'
          refine ⟨_, rfl, fun cd' hcd => ?_⟩
          rcases List.mem_append.mp hcd with hcd | hcd
          · have := hJ cd' hcd
            revert this; cases cd'.body <;> simp only <;> intro this <;> omega
          · simp only [List.mem_singleton] at hcd; subst hcd
            exact ⟨patLimits_depth g1, by omega⟩
        | expr e =>
          obtain ⟨_, g1, hg'⟩ := bind_ok hg'
          cases hg'
          refine ⟨_, rfl, fun cd' hcd => ?_⟩
          rcases List.mem_append.mp hcd with hcd | hcd
          · have := hJ cd' hcd
            revert this; cases cd'.body <;> simp only <;> intro this <;> omega
          · simp only [List.mem_singleton] at hcd; subst hcd
            exact ⟨by simpa using check_ok g1, by omega⟩
      refine ⟨_, rfl, fun c hc => ?_⟩
      rcases List.mem_append.mp hc with hc | hc
      · exact hI c hc
      · simp only [List.mem_singleton] at hc; subst hc
        intro cd hcd
        have := H cd hcd
        revert this; cases cd.body <;> simp only <;> intro this
        · exact ⟨this.1, by omega⟩
        · exact ⟨by omega, this.1⟩
  -- so every clause is sized
  have HS : ∀ c ∈ r.clauses, ClauseSized env c := by
    intro c hc
    obtain ⟨bs, hbs⟩ := mem_zip_of_length (Nat.le_of_eq H2.symm) hc
    have h3c := H3 _ hbs
    have h4c := H4 c hc
    cases c with
    | tag p _ => exact ⟨h3c, h4c⟩
    | case _ conds =>
      intro cd hcd
      have a3 := h3c cd hcd
      have a4 := h4c cd hcd
      unfold CondSized; unfold CondWF at a3
      revert a3 a4; cases cd.body <;> simp only <;> intro a3 a4
      · exact ⟨a3, a4⟩
      · exact a4
  -- step 5: capture ranges and conditions, each sized
  refine bind_congr2 (forIn_congr_mem _ _ _ _ fun x hx s => ?_) fun _ _ => ?_
  · obtain ⟨c, bs⟩ := x
    have hc := HS c (List.of_mem_zip hx).1
    cases c with
    | tag p msg =>
      exact bind_congr2 (capRanges_congr _ _ env fuel p (PatSized.agree hc hg fuel)) fun _ _ => rfl
    | case b conds =>
      refine bind_congr2 (forIn_congr_mem _ _ _ _ fun cd hcd s' => ?_) fun _ _ => rfl
      have hcs := hc cd hcd
      obtain ⟨body', msg'⟩ := cd
      cases body' with
      | is x p =>
        have ha := PatSized.agree hcs hg fuel
        dsimp only
        rw [capIv_congr _ _ env fuel p ha, expand_congr _ _ env fuel p ha]
        exact bind_congr2 (capRanges_congr _ _ env fuel p ha) fun _ _ => rfl
      | expr e =>
        dsimp only
        rw [(sized_agree fuel hcs hg).2]
  -- step 6: the patterns, each sized
  refine bind_congr2 (forIn_congr_mem _ _ _ _ fun c hc s => ?_) fun _ _ => rfl
  have hcs := HS c hc
  cases c with
  | tag p msg =>
    dsimp only
    rw [compilePat_congr _ _ env fuel p (PatSized.agree hcs hg fuel)]
  | case b conds =>
    refine bind_congr2 (forIn_congr_mem _ _ _ _ fun cd hcd s' => ?_) fun _ _ => rfl
    have hcd' := hcs cd hcd
    obtain ⟨body', msg'⟩ := cd
    cases body' with
    | is x p =>
      dsimp only
      rw [compilePat_congr _ _ env fuel p (PatSized.agree hcd' hg fuel)]
    | expr e => rfl


/-! ## The definitions loading builds are `GoodEnv` -/

/-- **Step 3 for a function body**: it calls only functions defined before it. -/
theorem scopeFn_calls (env : Env) (ps : List String) :
    ∀ (e : Expr), scopeFn env ps e = .ok () → AllCalls (fun g => (env.fn? g).isSome) e
  | .num _, _ | .str _, _ | .var _, _ | .dflt _ _, _ => by simp [AllCalls]
  | .paren a, h | .neg a, h | .not a, h | .set a _, h => by
    rw [scopeFn] at h; simp only [AllCalls]; exact scopeFn_calls env ps a h
  | .bin op a b, h => by
    have key : scopeFn env ps a = .ok () ∧ scopeFn env ps b = .ok () := by
      rw [scopeFn.eq_def] at h
      simp only at h
      obtain ⟨h1, h⟩ := bind_unit_ok h
      exact ⟨h1, (bind_unit_ok h).1⟩
    simp only [AllCalls]
    exact ⟨scopeFn_calls env ps a key.1, scopeFn_calls env ps b key.2⟩
  | .cmp _ a b, h | .and a b, h | .or a b, h => by
    rw [scopeFn] at h; simp only [AllCalls]
    obtain ⟨h1, h2⟩ := bind_unit_ok h
    exact ⟨scopeFn_calls env ps a h1, scopeFn_calls env ps b h2⟩
  | .range a b c, h | .ite a b c, h => by
    rw [scopeFn] at h; simp only [AllCalls]
    obtain ⟨h1, h⟩ := bind_unit_ok h
    obtain ⟨h2, h3⟩ := bind_unit_ok h
    exact ⟨scopeFn_calls env ps a h1, scopeFn_calls env ps b h2, scopeFn_calls env ps c h3⟩
  | .call f as, h => by
    by_cases hf : f = "has"
    · subst hf; rw [scopeFn] at h; cases h
    have facts : (∀ a ∈ as, scopeFn env ps a = .ok ()) ∧ (f = "len" → as.length = 1) ∧
        (f ≠ "len" → (env.fn? f).isSome) := by
      rw [scopeFn.eq_def] at h
      simp only at h
      split at h
      · next hl =>
        obtain ⟨h1, h2⟩ := bind_unit_ok h
        refine ⟨fun a ha => scopeFn_inlinable.forM_ok' _ _ h2 ⟨a, ha⟩ (List.mem_attach _ _), fun _ => ?_,
          fun hne => absurd (by simpa using hl) hne⟩
        simpa using check_ok h1
      · next hl =>
        split at h
        · next F hF =>
          obtain ⟨_, h2⟩ := bind_unit_ok h
          exact ⟨fun a ha => scopeFn_inlinable.forM_ok' _ _ h2 ⟨a, ha⟩ (List.mem_attach _ _),
            fun he => absurd (by simp [he]) hl, fun _ => by rw [hF]; rfl⟩
        · obtain ⟨h1, _⟩ := bind_unit_ok h; cases h1
    have ih : ∀ a ∈ as, AllCalls (fun g => (env.fn? g).isSome) a := fun a ha => scopeFn_calls env ps a (facts.1 a ha)
    rcases call_cases f as with ⟨rfl, x, rfl⟩ | ⟨rfl, a, rfl⟩ | hg
    · exact absurd rfl hf
    · simp only [AllCalls]; exact ih a (by simp)
    · rw [allCalls_call hg]
      refine ⟨?_, ih⟩
      by_cases hl : f = "len"
      · subst hl
        obtain ⟨a, rfl⟩ : ∃ a, as = [a] := by
          have := facts.2.1 rfl
          match as, this with
          | [a], _ => exact ⟨a, rfl⟩
        exact absurd ⟨rfl, a, rfl⟩ hg.2
      · exact facts.2.2 hl
termination_by e => sizeOf e
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

theorem fresh_lookup {env : Env} {n : String} {u : Unit} (h : fresh env n = .ok u) : env.lookup n = none := by
  unfold fresh at h; simpa using check_ok h

theorem not_mem_keys {env : Env} {n : String} (h : env.lookup n = none) : n ∉ env.map (·.1) := by
  induction env with
  | nil => simp
  | cons x env ih =>
    obtain ⟨m, e⟩ := x
    simp only [List.lookup_cons] at h
    by_cases hm : n = m
    · subst hm; simp at h
    · have : (n == m) = false := by simpa using hm
      rw [this] at h
      simp only [List.map_cons, List.mem_cons, not_or]
      exact ⟨hm, ih h⟩

theorem goodEnv_cons {env : Env} {n : String} {x : Entry} (hg : GoodEnv env) (hn : env.lookup n = none)
    (hx : match x with
      | .fn F => F.size = sizeForm env F.params F.body ∧ F.depth = depthForm env F.params F.body ∧
          AllCalls (fun g => (env.fn? g).isSome) F.body
      | _ => True) :
    GoodEnv ((n, x) :: env) := by
  refine ⟨?_, ?_⟩
  · simp only [List.map_cons, List.nodup_cons]; exact ⟨not_mem_keys hn, hg.1⟩
  · cases x with
    | fn F => exact ⟨hg.2, hx⟩
    | _ => exact hg.2

/-- **The definitions**: `loadDefs` evaluates only what step 4 checked, in definitions that stay `GoodEnv`. -/
theorem loadDefs_sized (types : Types) (fuel : Nat) :
    ∀ (ds : List Def) (env : Env) (acc : List CType) (seen : List String) (tbl : KState) (spent : Nat), GoodEnv env →
      @loadDefs LoadEval.sized types fuel env acc seen tbl spent ds = loadDefs types fuel env acc seen tbl spent ds
  | [], _, _, _, _, _, _ => rfl
  | d :: ds, env, acc, seen, tbl, spent, hg => by
    simp only [loadDefs]
    cases d with
    | cls n items =>
      refine bind_congr' fun _ hf => bind_congr' fun s _ => ?_
      exact loadDefs_sized types fuel ds _ acc seen tbl spent (goodEnv_cons hg (fresh_lookup hf) trivial)
    | fn n ps body =>
      refine bind_congr' fun _ hf => bind_congr' fun F hF => ?_
      unfold loadFn at hF
      obtain ⟨_, _, hF⟩ := bind_ok hF
      obtain ⟨u, h1, hF⟩ := bind_ok hF
      obtain ⟨_, _, hF⟩ := bind_ok hF
      cases u; cases hF
      exact loadDefs_sized types fuel ds _ acc seen tbl spent
        (goodEnv_cons hg (fresh_lookup hf) ⟨rfl, rfl, scopeFn_calls env ps body h1⟩)
    | pat n body conds =>
      refine bind_congr' fun _ hf => bind_congr2 (loadPat_sized env hg fuel tbl spent body conds) fun P _ => ?_
      exact loadDefs_sized types fuel ds _ acc seen _ _ (goodEnv_cons hg (fresh_lookup hf) trivial)
    | type n ps body r =>
      refine bind_congr' fun _ _ => ?_
      cases r with
      | some r =>
        refine bind_congr2 (loadType_sized env hg types fuel tbl spent n ps body r) fun t _ => ?_
        exact loadDefs_sized types fuel ds env _ _ _ _ hg
      | none => exact loadDefs_sized types fuel ds env _ _ _ _ hg
    | imp => exact loadDefs_sized types fuel ds env acc seen tbl spent hg

/--
**Nothing is evaluated before step 4 has checked its size.** Loading with
an evaluator that refuses every expression over 4096 nodes or 128 levels
(after inlining, as step 4 counts them), or in definitions not built as
loading builds them, gives exactly what `load` gives, for every text.
-/
theorem load_sized (input : Text) : @load LoadEval.sized input = load input := by
  unfold load
  refine bind_congr' fun ds _ => bind_congr' fun _ _ => ?_
  refine bind_congr2 (loadDefs_sized _ _ ds [] [] [] [] 0 ⟨List.nodup_nil, trivial⟩) fun _ _ => rfl


/--
**Loading can't do unbounded work evaluating.** `load` gives what loading
with `LoadEval.sized` gives (`load_sized`), and `LoadEval.sized` evaluates
an expression only when it is within the limits in definitions loading
built; there each evaluation (`evalConst`, with its steps `evalExprC`) and
each interval (`ivOf`, with its steps `ivOfC`) takes at most
`4096 · (2 · 128 + 2) = 1,056,768` steps, whatever the fuel.
-/
theorem load_eval_cheap (input : Text) :
    @load LoadEval.sized input = load input ∧
    ∀ (env : Env) (fuel : Nat) (e : Expr), Sized env e ∧ GoodEnv env →
      (evalExprC env.fns fuel [] e).2 ≤ maxEvalSteps ∧ ∀ ctx, (ivOfC env fuel ctx e).2 ≤ maxEvalSteps :=
  ⟨load_sized input, fun env fuel e h =>
    ⟨Nat.le_trans (evalConst_cost env h.2 fuel e) (sized_cost h.1),
     fun ctx => Nat.le_trans (ivOf_cost env h.2 fuel ctx e) (sized_cost h.1)⟩⟩

end Haus.RuleLang
