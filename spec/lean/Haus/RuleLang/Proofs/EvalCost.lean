import Haus.RuleLang.Proofs.LoadKinds

/-!
# What evaluating an expression costs

Loading evaluates capture ranges' ends (`evalConst`) and computes the
intervals of ranges' ends and conditions (`ivOf`), steps 5 and 6. Both walk
the expression with every function call inlined, so they cost what the
inlined expression's size is, which can be exponential in the text: with
`fn f1(x) = x` and `fn f_i(x) = f_(i−1)(x) + f_(i−1)(x)`, `f60(0)` is 2^60
nodes. Step 4 counts that size (`sizeForm`, `depthForm`, computed without
inlining); this file proves that the count bounds the work.

The cost model is explicit, as for the data parser (`Haus/Linear`):
`evalExprC` and `ivOfC` are `evalExpr` and `ivOf` with a step counted per
invocation (one per node visited, a call's body included), returning what
the originals return (`evalExprC_fst`, `ivOfC_fst`). Their steps are at
most `work` (`evalExprC_le`, `ivOfC_le`), a walk of the expression that
visits both branches of an `if` and every argument; and in the definitions
loading builds (`GoodEnv`), `work` is at most

  `nodes · (2 · depth + 2)`

(`work_le_nodes`), `nodes` and `depth` the node count and the nesting step 4
computes (`exprNodes`, `exprDepth`). Within the limits (4096 nodes, 128
levels), one evaluation takes at most `4096 · 258 = 1,056,768` steps
(`evalConst_cost`, `ivOf_cost`), whatever the fuel.
-/

namespace Haus.RuleLang
open Haus

/-! ## The walk -/

/-- A function lookup: its parameters and body. -/
abbrev Lookup := String → Option (List String × Expr)

/-- The functions of `env`, as `ivOf` and step 4 look them up. -/
def Env.look (env : Env) : Lookup := fun f => (env.fn? f).map fun F => (F.params, F.body)

/--
The nodes an evaluation visits, at most: every node once, both branches of
an `if`, every argument of a call and then the called body (with fuel `n`).
-/
def work (G : Lookup) : Nat → Expr → Nat
  | 0, _ => 1
  | n + 1, e =>
    match e with
    | .num _ | .str _ | .var _ | .dflt _ _ => 1
    | .paren a | .neg a | .not a | .set a _ => 1 + work G n a
    | .bin _ a b | .cmp _ a b | .and a b | .or a b => 1 + work G n a + work G n b
    | .range a b c | .ite a b c => 1 + work G n a + work G n b + work G n c
    | .call "has" [.var _] => 1
    | .call "len" [a] => 1 + work G n a
    | .call f as => 1 + (as.map (work G n)).sum + match G f with
      | some (_, body) => work G n body
      | none => 0

theorem one_le_work (G : Lookup) : ∀ n e, 1 ≤ work G n e
  | 0, _ => by simp [work]
  | n + 1, e => by
    unfold work
    split <;> omega

/-- A call `evalExpr` evaluates as a function call (not `has(x)` or `len(a)`). -/
def Gen (f : String) (as : List Expr) : Prop :=
  ¬(f = "has" ∧ ∃ x, as = [.var x]) ∧ ¬(f = "len" ∧ ∃ a, as = [a])

/-- Every call is `has(x)`, `len(a)` or a function call. -/
theorem call_cases (f : String) (as : List Expr) :
    (f = "has" ∧ ∃ x, as = [.var x]) ∨ (f = "len" ∧ ∃ a, as = [a]) ∨ Gen f as := by
  by_cases h1 : f = "has" ∧ ∃ x, as = [.var x]
  · exact .inl h1
  by_cases h2 : f = "len" ∧ ∃ a, as = [a]
  · exact .inr (.inl h2)
  exact .inr (.inr ⟨h1, h2⟩)

theorem Gen.has {f : String} {as : List Expr} (h : Gen f as) (hf : f = "has") : ∀ x, as ≠ [.var x] :=
  fun x hx => h.1 ⟨hf, x, hx⟩

theorem Gen.len {f : String} {as : List Expr} (h : Gen f as) (hf : f = "len") : ∀ a, as ≠ [a] :=
  fun a ha => h.2 ⟨hf, a, ha⟩

theorem work_call (G : Lookup) (n : Nat) (f : String) (as : List Expr) (h : Gen f as) :
    work G (n + 1) (.call f as) = 1 + (as.map (work G n)).sum + match G f with
      | some (_, body) => work G n body
      | none => 0 := by
  have h1 := h.has; have h2 := h.len
  simp only [work]
  split <;> simp_all

/-! ## Evaluation with its steps counted -/

/-- `evalExpr`, with the number of its invocations (one per node visited, called bodies included). -/
def evalExprC (fns : Fns) : Nat → List (String × Val) → Expr → Val × Nat
  | 0, _, _ => (.other, 1)
  | n + 1, env, e =>
    let ev := evalExprC fns n env
    match e with
    | .num k => (.int k, 1)
    | .str s => (.text s, 1)
    | .var x => ((env.lookup x).getD .other, 1)
    | .paren a => ((ev a).1, (ev a).2 + 1)
    | .neg a => ((match (ev a).1 with
      | .int x => .int (-x)
      | _ => .other), (ev a).2 + 1)
    | .bin op a b => ((match (ev a).1, (ev b).1 with
      | .int x, .int y => .int (op.int x y)
      | _, _ => .other), (ev a).2 + (ev b).2 + 1)
    | .cmp op a b => ((match (ev a).1, (ev b).1 with
      | .int x, .int y => .bool (op.int x y)
      | .text x, .text y => .bool (match op with | .eq => x == y | .ne => x != y | _ => false)
      | x, y => .bool (cmpNums op x y)), (ev a).2 + (ev b).2 + 1)
    | .range a lo hi => ((match (ev a).1, (ev lo).1, (ev hi).1 with
      | .int x, .int l, .int h => .bool (l ≤ x && x ≤ h)
      | x, l, h => .bool (inNums x l h)), (ev a).2 + (ev lo).2 + (ev hi).2 + 1)
    | .set a ls => ((match (ev a).1 with
      | .int x => .bool (ls.contains (.num x))
      | .text s => .bool (ls.contains (.str s))
      | x => .bool (inNumSet x ls)), (ev a).2 + 1)
    | .not a => (.bool !(ev a).1.isTrue, (ev a).2 + 1)
    | .and a b => (.bool ((ev a).1.isTrue && (ev b).1.isTrue), (ev a).2 + (ev b).2 + 1)
    | .or a b => (.bool ((ev a).1.isTrue || (ev b).1.isTrue), (ev a).2 + (ev b).2 + 1)
    | .ite c a b =>
      if (ev c).1.isTrue then ((ev a).1, (ev c).2 + (ev a).2 + 1) else ((ev b).1, (ev c).2 + (ev b).2 + 1)
    | .dflt x d => ((match env.lookup x with
      | some .absent | none => d.val
      | some v => v), 1)
    | .call "has" [.var x] => (.bool (match env.lookup x with | some .absent | none => false | _ => true), 1)
    | .call "len" [a] => ((match (ev a).1 with
      | .text s => .int s.length
      | .bytes k => .int k
      | _ => .other), (ev a).2 + 1)
    | .call f as => match fns.lookup f with
      | some (ps, body) =>
        let r := evalExprC fns n (ps.zip (as.map fun a => (ev a).1)) body
        (r.1, (as.map fun a => (ev a).2).sum + r.2 + 1)
      | none => (.other, 1)

theorem evalExprC_call (fns : Fns) (n : Nat) (env : List (String × Val)) (f : String) (as : List Expr)
    (h : Gen f as) :
    evalExprC fns (n + 1) env (.call f as) = match fns.lookup f with
      | some (ps, body) =>
        let r := evalExprC fns n (ps.zip (as.map fun a => (evalExprC fns n env a).1)) body
        (r.1, (as.map fun a => (evalExprC fns n env a).2).sum + r.2 + 1)
      | none => (.other, 1) := by
  have h1 := h.has; have h2 := h.len
  simp only [evalExprC]
  split <;> simp_all <;> rfl

theorem evalExpr_call' (fns : Fns) (n : Nat) (env : List (String × Val)) (f : String) (as : List Expr)
    (h : Gen f as) :
    evalExpr fns (n + 1) env (.call f as) =
      match fns.lookup f with
      | some (ps, body) => evalExpr fns n (ps.zip (as.map (evalExpr fns n env))) body
      | none => .other := by
  have h1 := h.has; have h2 := h.len
  simp only [evalExpr]
  split <;> simp_all <;> rfl

/-- `evalExprC` returns what `evalExpr` does. -/
theorem evalExprC_fst (fns : Fns) :
    ∀ n env e, (evalExprC fns n env e).1 = evalExpr fns n env e
  | 0, _, _ => rfl
  | n + 1, env, e => by
    have ih := evalExprC_fst fns n
    match e with
    | .num _ | .str _ | .var _ | .dflt _ _ => rfl
    | .paren a | .not a => simp only [evalExprC, evalExpr, ih]
    | .neg a | .set a _ => simp only [evalExprC, evalExpr, ih]; cases evalExpr fns n env a <;> rfl
    | .and a b | .or a b => simp only [evalExprC, evalExpr, ih]
    | .bin _ a b | .cmp _ a b =>
      simp only [evalExprC, evalExpr, ih]; cases evalExpr fns n env a <;> cases evalExpr fns n env b <;> rfl
    | .range a b c =>
      simp only [evalExprC, evalExpr, ih]
      cases evalExpr fns n env a <;> cases evalExpr fns n env b <;> cases evalExpr fns n env c <;> rfl
    | .ite c a b =>
      simp only [evalExprC, evalExpr]
      split <;> simp_all
    | .call f as =>
      rcases call_cases f as with ⟨rfl, x, rfl⟩ | ⟨rfl, a, rfl⟩ | h
      · rfl
      · simp only [evalExprC, evalExpr, ih]; cases evalExpr fns n env a <;> rfl
      · rw [evalExprC_call fns n env f as h, evalExpr_call' fns n env f as h]
        split
        · simp only [ih]
        · rfl

/-- Its steps are at most the walk's. -/
theorem evalExprC_le (fns : Fns) :
    ∀ n env e, (evalExprC fns n env e).2 ≤ work (fun f => fns.lookup f) n e
  | 0, _, _ => by simp [evalExprC, work]
  | n + 1, env, e => by
    have ih := evalExprC_le fns n
    match e with
    | .num _ | .str _ | .var _ | .dflt _ _ => simp [evalExprC, work]
    | .paren a | .neg a | .not a | .set a _ =>
      simp only [evalExprC, work]; have := ih env a; omega
    | .bin _ a b | .cmp _ a b | .and a b | .or a b =>
      simp only [evalExprC, work]; have := ih env a; have := ih env b; omega
    | .range a b c =>
      simp only [evalExprC, work]; have := ih env a; have := ih env b; have := ih env c; omega
    | .ite c a b =>
      simp only [evalExprC, work]
      have := ih env a; have := ih env b; have := ih env c
      split <;> simp only <;> omega
    | .call f as =>
      rcases call_cases f as with ⟨rfl, x, rfl⟩ | ⟨rfl, a, rfl⟩ | h
      · simp [evalExprC, work]
      · simp only [evalExprC, work]; have := ih env a; omega
      · rw [evalExprC_call fns n env f as h, work_call _ n f as h]
        have hs : (as.map fun a => (evalExprC fns n env a).2).sum ≤ (as.map (work (fun f => fns.lookup f) n)).sum :=
          sum_map_le fun a _ => ih env a
        split
        · next ps body hf =>
          have := ih (ps.zip (as.map fun a => (evalExprC fns n env a).1)) body
          dsimp only; omega
        · dsimp only; omega
where
  sum_map_le {l : List Expr} {f g : Expr → Nat} (h : ∀ a ∈ l, f a ≤ g a) : (l.map f).sum ≤ (l.map g).sum := by
    induction l with
    | nil => simp
    | cons a l ih =>
      simp only [List.map_cons, List.sum_cons]
      have := h a (by simp); have := ih fun b hb => h b (by simp [hb]); omega

/-! ## Intervals with their steps counted -/

/-- A computation of `Load` with its steps: the steps taken up to an error are kept. -/
abbrev LoadC (α : Type) := Load α × Nat

/-- Run `A`, then `f` on its result unless it failed; the steps add up. -/
def bindC {α β : Type} (A : LoadC α) (f : α → LoadC β) : LoadC β :=
  match A.1 with
  | .error err => (.error err, A.2)
  | .ok x => ((f x).1, A.2 + (f x).2)

theorem bindC_fst {α β : Type} (A : LoadC α) (f : α → LoadC β) : (bindC A f).1 = A.1 >>= fun x => (f x).1 := by
  unfold bindC; cases A.1 <;> rfl

theorem bindC_le {α β : Type} {A : LoadC α} {f : α → LoadC β} {N : Nat} (h : ∀ x, (f x).2 ≤ N) :
    (bindC A f).2 ≤ A.2 + N := by
  unfold bindC; split
  · simp
  · next x _ => have := h x; simp only; omega

/-- `List.mapM` with steps. -/
def mapMC {α : Type} (k : Expr → LoadC α) : List Expr → LoadC (List α)
  | [] => (pure [], 0)
  | a :: as => bindC (k a) fun x => bindC (mapMC k as) fun xs => (pure (x :: xs), 0)

theorem mapMC_fst {α : Type} (k : Expr → LoadC α) :
    ∀ as, (mapMC k as).1 = as.mapM fun a => (k a).1
  | [] => rfl
  | a :: as => by
    simp only [mapMC, bindC_fst, List.mapM_cons, mapMC_fst k as]

theorem mapMC_le {α : Type} (k : Expr → LoadC α) :
    ∀ as, (mapMC k as).2 ≤ (as.map fun a => (k a).2).sum
  | [] => by simp [mapMC]
  | a :: as => by
    simp only [mapMC, List.map_cons, List.sum_cons]
    have h := mapMC_le k as
    refine Nat.le_trans (bindC_le (N := (as.map fun a => (k a).2).sum) fun x => ?_) (Nat.le_refl _)
    refine Nat.le_trans (bindC_le (N := 0) fun _ => Nat.le_refl _) ?_
    omega

/-- One step more. -/
def tickC {α : Type} (A : LoadC α) : LoadC α := (A.1, A.2 + 1)

/-- `ivOf`, with the number of its invocations (one per node visited, called bodies included). -/
def ivOfC (env : Env) : Nat → List (String × Var) → Expr → LoadC (Option Iv)
  | 0, _, _ => (invalid "expressions nested too deep", 1)
  | n + 1, ctx, e =>
    let k := ivOfC env n ctx
    tickC <| match e with
    | .num m => (some <$> fitsOrFail (.point m), 0)
    | .str _ => (pure none, 0)
    | .var x => (pure ((ctx.lookup x).bind (·.iv)), 0)
    | .paren a => k a
    | .neg a => bindC (k a) fun r => (match r with
      | some i => some <$> fitsOrFail i.neg
      | none => pure none, 0)
    | .bin op a b => bindC (k a) fun ia => bindC (k b) fun ib => (match ia, ib with
      | some x, some y =>
        let r := match op with
          | .add => x.add y
          | .sub => x.sub y
          | .mul => match isLit b, isLit a with
            | some c, _ => x.scale c
            | none, some c => y.scale c
            | none, none => ⟨0, 0⟩
          | .div => match b with
            | .num c => x.fdiv c
            | _ => ⟨0, 0⟩
          | .mod => match b with
            | .num c => Iv.fmod c
            | _ => ⟨0, 0⟩
        some <$> fitsOrFail r
      | _, _ => pure none, 0)
    | .cmp _ a b | .and a b | .or a b => bindC (k a) fun _ => bindC (k b) fun _ => (pure none, 0)
    | .range a lo hi => bindC (k a) fun _ => bindC (k lo) fun _ => bindC (k hi) fun _ => (pure none, 0)
    | .set a ls => bindC (k a) fun i => (do setFits i ls; pure none, 0)
    | .not a => bindC (k a) fun _ => (pure none, 0)
    | .ite c a b => bindC (k c) fun _ => bindC (k a) fun x => bindC (k b) fun y => (match x, y with
      | some x, some y => pure (some (x.hull y))
      | _, _ => pure none, 0)
    | .dflt x d => (match (ctx.lookup x).bind (·.iv), d with
      | some i, .num m => do let p ← fitsOrFail (.point m); pure (some (i.hull p))
      | _, _ => pure none, 0)
    | .call "has" _ => (pure none, 0)
    | .call "len" as => bindC (mapMC k as) fun _ => (pure (some .len), 0)
    | .call f as => match env.fn? f with
      | some F => bindC (mapMC k as) fun ivs =>
        ivOfC env n (F.params.zip (ivs.map fun i => ({ kind := .int, iv := i } : Var))) F.body
      | none => (pure none, 0)

theorem ivOfC_call (env : Env) (n : Nat) (ctx : List (String × Var)) (f : String) (as : List Expr)
    (h1 : f ≠ "has") (h2 : f ≠ "len") :
    ivOfC env (n + 1) ctx (.call f as) = tickC (match env.fn? f with
      | some F => bindC (mapMC (ivOfC env n ctx) as) fun ivs =>
        ivOfC env n (F.params.zip (ivs.map fun i => ({ kind := .int, iv := i } : Var))) F.body
      | none => (pure none, 0)) := by
  first
  | simp only [ivOfC]; done
  | simp only [ivOfC]; split <;> simp_all

/-- `ivOfC` returns what `ivOf` does. -/
theorem ivOfC_fst (env : Env) :
    ∀ n ctx e, (ivOfC env n ctx e).1 = ivOf env n ctx e
  | 0, _, _ => rfl
  | n + 1, ctx, e => by
    have ih := ivOfC_fst env n
    have ihf : (fun a => (ivOfC env n ctx a).1) = ivOf env n ctx := funext (ih ctx)
    match e with
    | .num _ | .str _ | .var _ | .dflt _ _ => rfl
    | .paren a => simp only [ivOfC, ivOf, tickC, ih]
    | .neg a | .set a _ | .not a => simp only [ivOfC, ivOf, tickC, bindC_fst, ih]; try rfl
    | .cmp _ a b | .and a b | .or a b => simp only [ivOfC, ivOf, tickC, bindC_fst, ih]; try rfl
    | .range a b c => simp only [ivOfC, ivOf, tickC, bindC_fst, ih]; try rfl
    | .bin op a b => simp only [ivOfC, ivOf, tickC, bindC_fst, ih]; try rfl
    | .ite c a b => simp only [ivOfC, ivOf, tickC, bindC_fst, ih]; try rfl
    | .call f as =>
      by_cases h1 : f = "has"
      · subst h1; rfl
      by_cases h2 : f = "len"
      · subst h2; simp only [ivOfC, ivOf, tickC, bindC_fst, mapMC_fst, ihf]; try rfl
      rw [ivOfC_call env n ctx f as h1 h2, ivOf_call env n ctx f as h1 h2]
      simp only [tickC]
      cases env.fn? f with
      | some F => simp only [bindC_fst, mapMC_fst, ih]
      | none => rfl

theorem sum_map_le' {l : List Expr} {f g : Expr → Nat} (h : ∀ a ∈ l, f a ≤ g a) : (l.map f).sum ≤ (l.map g).sum :=
  evalExprC_le.sum_map_le h

/-- Its steps are at most the walk's, with the functions `env` has. -/
theorem ivOfC_le (env : Env) :
    ∀ n ctx e, (ivOfC env n ctx e).2 ≤ work env.look n e
  | 0, _, _ => by simp [ivOfC, work]
  | n + 1, ctx, e => by
    have ih := ivOfC_le env n
    have k0 : ∀ {β : Type} (x : β), ((pure x : Load β), 0).2 ≤ 0 := fun _ => Nat.le_refl _
    match e with
    | .num _ | .str _ | .var _ | .dflt _ _ => simp [ivOfC, work, tickC]
    | .paren a => simp only [ivOfC, work, tickC]; have := ih ctx a; omega
    | .neg a =>
      simp only [ivOfC, work, tickC]
      have := bindC_le (A := ivOfC env n ctx a) (N := 0)
        (f := fun r => (match r with | some i => some <$> fitsOrFail i.neg | none => pure none, 0)) fun _ => Nat.le_refl _
      have := ih ctx a; omega
    | .set a ls =>
      simp only [ivOfC, work, tickC]
      have := bindC_le (A := ivOfC env n ctx a) (N := 0) (f := fun i => ((do setFits i ls; pure none : Load (Option Iv)), 0))
        fun _ => Nat.le_refl _
      have := ih ctx a; omega
    | .not a =>
      simp only [ivOfC, work, tickC]
      have := bindC_le (A := ivOfC env n ctx a) (N := 0) (f := fun _ => ((pure none : Load (Option Iv)), 0))
        fun _ => Nat.le_refl _
      have := ih ctx a; omega
    | .cmp _ a b | .and a b | .or a b =>
      simp only [ivOfC, work, tickC]
      have hb := fun (_ : Option Iv) => bindC_le (A := ivOfC env n ctx b) (N := 0)
        (f := fun _ => ((pure none : Load (Option Iv)), 0)) fun _ => Nat.le_refl _
      have := bindC_le (A := ivOfC env n ctx a) (N := (ivOfC env n ctx b).2) hb
      have := ih ctx a; have := ih ctx b; omega
    | .range a b c =>
      simp only [ivOfC, work, tickC]
      have hc := fun (_ : Option Iv) => bindC_le (A := ivOfC env n ctx c) (N := 0)
        (f := fun _ => ((pure none : Load (Option Iv)), 0)) fun _ => Nat.le_refl _
      have hb := fun (_ : Option Iv) => bindC_le (A := ivOfC env n ctx b) (N := (ivOfC env n ctx c).2) hc
      have := bindC_le (A := ivOfC env n ctx a) (N := (ivOfC env n ctx b).2 + (ivOfC env n ctx c).2) hb
      have := ih ctx a; have := ih ctx b; have := ih ctx c; omega
    | .bin op a b =>
      simp only [ivOfC, work, tickC]
      refine Nat.le_trans (Nat.add_le_add_right (bindC_le (N := (ivOfC env n ctx b).2) fun ia =>
        Nat.le_trans (bindC_le (N := 0) fun ib => Nat.le_refl _) (by omega)) 1) ?_
      have := ih ctx a; have := ih ctx b; omega
    | .ite c a b =>
      simp only [ivOfC, work, tickC]
      refine Nat.le_trans (Nat.add_le_add_right (bindC_le (N := (ivOfC env n ctx a).2 + (ivOfC env n ctx b).2)
        fun _ => Nat.le_trans (bindC_le (N := (ivOfC env n ctx b).2) fun x =>
          Nat.le_trans (bindC_le (N := 0) fun y => Nat.le_refl _) (by omega)) (by omega)) 1) ?_
      have := ih ctx a; have := ih ctx b; have := ih ctx c; omega
    | .call f as =>
      have hm := mapMC_le (ivOfC env n ctx) as
      have hs : (as.map fun a => (ivOfC env n ctx a).2).sum ≤ (as.map (work env.look n)).sum :=
        sum_map_le' fun a _ => ih ctx a
      by_cases h1 : f = "has"
      · subst h1; simp only [ivOfC, tickC]; have := one_le_work env.look (n + 1) (.call "has" as); omega
      by_cases h2 : f = "len"
      · subst h2
        have hl : (ivOfC env (n + 1) ctx (.call "len" as)).2 ≤ 1 + (as.map (work env.look n)).sum := by
          simp only [ivOfC, tickC]
          have := bindC_le (A := mapMC (ivOfC env n ctx) as) (N := 0)
            (f := fun _ => ((pure (some Iv.len) : Load (Option Iv)), 0)) fun _ => Nat.le_refl _
          omega
        rcases call_cases "len" as with ⟨h, _⟩ | ⟨_, a, rfl⟩ | h
        · exact absurd h (by decide)
        · simp only [work]; simp at hl; omega
        · rw [work_call _ n _ as h]; omega
      have hg : Gen f as := ⟨fun h => h1 h.1, fun h => h2 h.1⟩
      rw [ivOfC_call env n ctx f as h1 h2, work_call _ n f as hg]
      simp only [tickC, Env.look]
      split
      · next F hF =>
        simp only [hF, Option.map_some]
        have := bindC_le (A := mapMC (ivOfC env n ctx) as) (N := work env.look n F.body)
          (f := fun ivs => ivOfC env n (F.params.zip (ivs.map fun i => ({ kind := .int, iv := i } : Var))) F.body)
          fun _ => ih _ _
        omega
      · next hF => simp only [hF, Option.map_none]; omega

/-! ## Step 4's forms on a call -/

theorem sizeForm_call (env : Env) (ps : List String) (f : String) (as : List Expr) (h : Gen f as) :
    sizeForm env ps (.call f as) =
      match env.fn? f with
      | some F =>
        (F.size.1 + ((List.range (max F.params.length as.length)).map fun j =>
            max 1 (F.size.2.getD j 0) * ((as.map (sizeForm env ps)).getD j (1, List.replicate ps.length 0)).1).sum,
         (List.range (max F.params.length as.length)).foldl (fun s j =>
            vadd s (((as.map (sizeForm env ps)).getD j (1, List.replicate ps.length 0)).2.map
              (max 1 (F.size.2.getD j 0) * ·))) (List.replicate ps.length 0))
      | none => (as.map (sizeForm env ps)).foldl (fun x y => (x.1 + y.1, vadd x.2 y.2))
          (1, List.replicate ps.length 0) := by
  have h1 := h.has; have h2 := h.len
  rw [sizeForm]
  split <;> simp_all
  · intro x hf ha; exact h1 hf x ha
  · intro a hf ha; exact h2 hf a ha

/-! ## Sums and vectors -/

section Sums
variable {α : Type}

theorem sum_le_sum {l : List α} {f g : α → Nat} (h : ∀ x ∈ l, f x ≤ g x) : (l.map f).sum ≤ (l.map g).sum := by
  induction l with
  | nil => simp
  | cons a l ih =>
    simp only [List.map_cons, List.sum_cons]
    have := h a (by simp); have := ih fun b hb => h b (by simp [hb]); omega

theorem sum_map_add (l : List α) (f g : α → Nat) :
    (l.map fun x => f x + g x).sum = (l.map f).sum + (l.map g).sum := by
  induction l with
  | nil => simp
  | cons a l ih => simp only [List.map_cons, List.sum_cons, ih]; omega

theorem sum_map_mul (l : List α) (c : Nat) (f : α → Nat) : (l.map fun x => c * f x).sum = c * (l.map f).sum := by
  induction l with
  | nil => simp
  | cons a l ih => simp only [List.map_cons, List.sum_cons, ih, Nat.mul_add]

theorem le_sum_of_mem {l : List α} {f : α → Nat} {x : α} (h : x ∈ l) : f x ≤ (l.map f).sum := by
  induction l with
  | nil => cases h
  | cons a l ih =>
    simp only [List.map_cons, List.sum_cons]
    rcases List.mem_cons.mp h with rfl | h
    · omega
    · have := ih h; omega

theorem sum_comm {β : Type} (I : List α) (J : List β) (f : α → β → Nat) :
    (I.map fun i => (J.map fun j => f i j).sum).sum = (J.map fun j => (I.map fun i => f i j).sum).sum := by
  induction I with
  | nil =>
    simp only [List.map_nil, List.sum_nil]
    induction J with
    | nil => rfl
    | cons b J ih => simp only [List.map_cons, List.sum_cons, ← ih]; rfl
  | cons a I ih =>
    simp only [List.map_cons, List.sum_cons, ih]
    rw [← sum_map_add]

theorem sum_range_mono (f : Nat → Nat) {m n : Nat} (h : m ≤ n) :
    ((List.range m).map f).sum ≤ ((List.range n).map f).sum := by
  induction n with
  | zero => rw [Nat.le_zero.mp h]; exact Nat.le_refl _
  | succ n ih =>
    rcases Nat.lt_or_ge m (n + 1) with h' | h'
    · have := ih (by omega)
      simp only [List.range_succ, List.map_append, List.sum_append]; omega
    · rw [Nat.le_antisymm h h']; exact Nat.le_refl _

/-- A list's sum, by index. -/
theorem sum_map_range {l : List α} (d : α) (f : α → Nat) :
    (l.map f).sum = ((List.range l.length).map fun j => f (l.getD j d)).sum := by
  induction l with
  | nil => simp
  | cons a l ih =>
    simp only [List.map_cons, List.sum_cons, List.length_cons, List.range_succ_eq_map, List.map_map, ih]
    simp [Function.comp_def]

end Sums

theorem getD_replicate {β : Type} (n i : Nat) (b : β) : (List.replicate n b).getD i b = b := by
  simp [List.getD_eq_getElem?_getD, List.getElem?_replicate]; split <;> rfl

theorem length_vadd (a b : List Nat) : (vadd a b).length = min a.length b.length := by
  simp [vadd]

theorem getD_vadd {a b : List Nat} {i : Nat} (ha : i < a.length) (hb : i < b.length) :
    (vadd a b).getD i 0 = a.getD i 0 + b.getD i 0 := by
  simp [vadd, List.getD_eq_getElem?_getD, List.getElem?_zipWith, List.getElem?_eq_getElem ha,
    List.getElem?_eq_getElem hb]

theorem getD_map_mul (l : List Nat) (c i : Nat) : (l.map (c * ·)).getD i 0 = c * l.getD i 0 := by
  simp only [List.getD_eq_getElem?_getD, List.getElem?_map]
  cases l[i]? <;> simp

theorem getD_zipWith_omax {a b : List (Option Nat)} {i : Nat} (ha : i < a.length) (hb : i < b.length) :
    (List.zipWith omax a b).getD i none = omax (a.getD i none) (b.getD i none) := by
  simp [List.getD_eq_getElem?_getD, List.getElem?_zipWith, List.getElem?_eq_getElem ha,
    List.getElem?_eq_getElem hb]

theorem getD_map_shift (l : List (Option Nat)) (s i : Nat) :
    (l.map (·.map (· + s))).getD i none = (l.getD i none).map (· + s) := by
  simp only [List.getD_eq_getElem?_getD, List.getElem?_map]
  cases l[i]? <;> simp

/-- `o'` is at least `o` plus `s`, wherever `o` is defined. -/
def Dom (s : Nat) (o o' : Option Nat) : Prop := ∀ x, o = some x → ∃ y, o' = some y ∧ x + s ≤ y

theorem dom_omax_left (s : Nat) (o o' : Option Nat) (h : Dom s o o') (o'' : Option Nat) : Dom s o (omax o' o'') := by
  intro x hx
  obtain ⟨y, rfl, hy⟩ := h x hx
  cases o'' with
  | none => exact ⟨y, rfl, hy⟩
  | some z => exact ⟨max y z, rfl, by omega⟩

theorem dom_omax_right (s : Nat) (o o' : Option Nat) (h : Dom s o o') (o'' : Option Nat) : Dom s o (omax o'' o') := by
  intro x hx
  obtain ⟨y, rfl, hy⟩ := h x hx
  cases o'' with
  | none => exact ⟨y, rfl, hy⟩
  | some z => exact ⟨max z y, rfl, by omega⟩

theorem dom_trans {s t : Nat} {o o' o'' : Option Nat} (h : Dom s o o') (h' : Dom t o' o'') : Dom (s + t) o o'' := by
  intro x hx
  obtain ⟨y, hy, hxy⟩ := h x hx
  obtain ⟨z, hz, hyz⟩ := h' y hy
  exact ⟨z, hz, by omega⟩

theorem dom_omax_l (o o' : Option Nat) : Dom 0 o (omax o o') := by
  intro x hx; subst hx; cases o' <;> simp [omax] <;> omega

theorem dom_omax_r (o o' : Option Nat) : Dom 0 o' (omax o o') := by
  intro x hx; subst hx; cases o <;> simp [omax] <;> omega

/-- The weight of a parameter standing at a depth (an unused one: 1). -/
def wt : Option Nat → Nat
  | none => 1
  | some x => 2 * x + 1

theorem wt_eq (o : Option Nat) : wt o = 2 * o.getD 0 + 1 := by cases o <;> rfl

theorem wt_dom {s : Nat} {o o' : Option Nat} (h : Dom s o o') (hs : o.isSome) : wt o + 2 * s ≤ wt o' := by
  obtain ⟨x, rfl⟩ := Option.isSome_iff_exists.mp hs
  obtain ⟨y, rfl, hy⟩ := h x rfl
  simp only [wt]; omega

theorem one_le_wt (o : Option Nat) : 1 ≤ wt o := by cases o <;> simp [wt]

theorem isSome_of_dom {s : Nat} {o o' : Option Nat} (h : Dom s o o') (hs : o.isSome) : o'.isSome := by
  obtain ⟨x, rfl⟩ := Option.isSome_iff_exists.mp hs
  obtain ⟨y, rfl, _⟩ := h x rfl
  rfl

/-- Vectors added up over indices. -/
theorem foldl_vadd {β : Type} (L : Nat) (v : β → List Nat) :
    ∀ (J : List β) (z : List Nat), z.length = L → (∀ j ∈ J, (v j).length = L) →
      (J.foldl (fun s j => vadd s (v j)) z).length = L ∧
      ∀ i < L, (J.foldl (fun s j => vadd s (v j)) z).getD i 0 = z.getD i 0 + (J.map fun j => (v j).getD i 0).sum
  | [], z, hz, _ => ⟨hz, fun i _ => by simp⟩
  | j :: J, z, hz, hv => by
    have hj := hv j (by simp)
    have hl : (vadd z (v j)).length = L := by rw [length_vadd]; omega
    obtain ⟨h1, h2⟩ := foldl_vadd L v J (vadd z (v j)) hl fun j' h => hv j' (by simp [h])
    refine ⟨h1, fun i hi => ?_⟩
    simp only [List.foldl_cons, List.map_cons, List.sum_cons]
    rw [h2 i hi, getD_vadd (by omega) (by omega)]; omega

/-- Depths joined over indices. -/
theorem foldl_omax {β : Type} (L : Nat) (w : β → List (Option Nat)) :
    ∀ (J : List β) (z : List (Option Nat)), z.length = L → (∀ j ∈ J, (w j).length = L) →
      (J.foldl (fun s j => List.zipWith omax s (w j)) z).length = L ∧
      ∀ i < L, Dom 0 (z.getD i none) ((J.foldl (fun s j => List.zipWith omax s (w j)) z).getD i none) ∧
        ∀ j ∈ J, Dom 0 ((w j).getD i none) ((J.foldl (fun s j => List.zipWith omax s (w j)) z).getD i none)
  | [], z, hz, _ => ⟨hz, fun i _ => ⟨fun x h => ⟨x, h, by omega⟩, fun _ h => by cases h⟩⟩
  | j :: J, z, hz, hv => by
    have hj := hv j (by simp)
    have hl : (List.zipWith omax z (w j)).length = L := by simp; omega
    obtain ⟨h1, h2⟩ := foldl_omax L w J _ hl fun j' h => hv j' (by simp [h])
    refine ⟨h1, fun i hi => ?_⟩
    simp only [List.foldl_cons]
    have key := (h2 i hi).1
    rw [getD_zipWith_omax (by omega) (by omega)] at key
    refine ⟨by simpa using dom_trans (dom_omax_l _ _) key, fun j' hj' => ?_⟩
    rcases List.mem_cons.mp hj' with rfl | hj'
    · simpa using dom_trans (dom_omax_r _ _) key
    · exact (h2 i hi).2 j' hj'

theorem depthForm_call (env : Env) (ps : List String) (f : String) (as : List Expr) (h : Gen f as) :
    depthForm env ps (.call f as) =
      match env.fn? f with
      | some F =>
        (1 + (List.range (max F.params.length as.length)).foldl (fun m j =>
            max m ((F.depth.2.getD j none).getD 0 +
              ((as.map (depthForm env ps)).getD j (0, List.replicate ps.length none)).1)) F.depth.1,
         (List.range (max F.params.length as.length)).foldl (fun s j =>
            List.zipWith omax s (((as.map (depthForm env ps)).getD j (0, List.replicate ps.length none)).2.map
              (·.map (· + (F.depth.2.getD j none).getD 0 + 1)))) (List.replicate ps.length none))
      | none =>
        (((as.map (depthForm env ps)).foldl (fun x y => (max x.1 y.1, List.zipWith omax x.2 y.2))
            (0, List.replicate ps.length none)).1 + 1,
         ((as.map (depthForm env ps)).foldl (fun x y => (max x.1 y.1, List.zipWith omax x.2 y.2))
            (0, List.replicate ps.length none)).2.map (·.map (· + 1))) := by
  have h1 := h.has; have h2 := h.len
  rw [depthForm]
  split <;> simp_all
  · intro x hf ha; exact h1 hf x ha
  · intro a hf ha; exact h2 hf a ha

theorem sizeForm_neg (env : Env) (ps : List String) (a : Expr) (h : ∀ n, a ≠ .num n) :
    sizeForm env ps (.neg a) = ((sizeForm env ps a).1 + 1, (sizeForm env ps a).2) := by
  rw [sizeForm]; all_goals first | exact fun n hn => h n hn | rfl

theorem depthForm_neg (env : Env) (ps : List String) (a : Expr) (h : ∀ n, a ≠ .num n) :
    depthForm env ps (.neg a) = ((depthForm env ps a).1 + 1, (depthForm env ps a).2.map (·.map (· + 1))) := by
  rw [depthForm]; all_goals first | exact fun n hn => h n hn | rfl

theorem getD_map_opt (l : List (Option Nat)) (g : Nat → Nat) (i : Nat) :
    (l.map (·.map g)).getD i none = (l.getD i none).map g := by
  simp only [List.getD_eq_getElem?_getD, List.getElem?_map]
  cases l[i]? <;> simp

theorem dom_map {s : Nat} {g : Nat → Nat} (hg : ∀ x, x + s ≤ g x) (o : Option Nat) : Dom s o (o.map g) := by
  intro x hx; subst hx; exact ⟨g x, rfl, hg x⟩

/-- A size form summed over pairs. -/
theorem foldl_size (L : Nat) : ∀ (l : List (Nat × List Nat)) (acc : Nat × List Nat), acc.2.length = L →
    (∀ x ∈ l, x.2.length = L) →
    (l.foldl (fun x y => (x.1 + y.1, vadd x.2 y.2)) acc).1 = acc.1 + (l.map (·.1)).sum ∧
    (l.foldl (fun x y => (x.1 + y.1, vadd x.2 y.2)) acc).2.length = L ∧
    ∀ i < L, (l.foldl (fun x y => (x.1 + y.1, vadd x.2 y.2)) acc).2.getD i 0 =
      acc.2.getD i 0 + (l.map fun x => x.2.getD i 0).sum
  | [], acc, h, _ => ⟨by simp, h, fun i _ => by simp⟩
  | y :: l, acc, h, hl => by
    have hy := hl y (by simp)
    obtain ⟨h1, h2, h3⟩ := foldl_size L l (acc.1 + y.1, vadd acc.2 y.2) (by simp [length_vadd]; omega)
      fun x hx => hl x (by simp [hx])
    refine ⟨?_, h2, fun i hi => ?_⟩
    · simp only [List.foldl_cons, List.map_cons, List.sum_cons]; rw [h1]; omega
    · simp only [List.foldl_cons, List.map_cons, List.sum_cons]; rw [h3 i hi, getD_vadd (by omega) (by omega)]; omega

/-- A depth form joined over pairs. -/
theorem foldl_depth (L : Nat) : ∀ (l : List (Nat × List (Option Nat))) (acc : Nat × List (Option Nat)),
    acc.2.length = L → (∀ x ∈ l, x.2.length = L) →
    (acc.1 ≤ (l.foldl (fun x y => (max x.1 y.1, List.zipWith omax x.2 y.2)) acc).1 ∧
      ∀ x ∈ l, x.1 ≤ (l.foldl (fun x y => (max x.1 y.1, List.zipWith omax x.2 y.2)) acc).1) ∧
    (l.foldl (fun x y => (max x.1 y.1, List.zipWith omax x.2 y.2)) acc).2.length = L ∧
    ∀ i < L, Dom 0 (acc.2.getD i none) ((l.foldl (fun x y => (max x.1 y.1, List.zipWith omax x.2 y.2)) acc).2.getD i none) ∧
      ∀ x ∈ l, Dom 0 (x.2.getD i none) ((l.foldl (fun x y => (max x.1 y.1, List.zipWith omax x.2 y.2)) acc).2.getD i none)
  | [], acc, h, _ => ⟨⟨Nat.le_refl _, fun _ h => by cases h⟩, h, fun _ _ => ⟨fun x h => ⟨x, h, by omega⟩, fun _ h => by cases h⟩⟩
  | y :: l, acc, h, hl => by
    have hy := hl y (by simp)
    obtain ⟨⟨h0, h1⟩, h2, h3⟩ := foldl_depth L l (max acc.1 y.1, List.zipWith omax acc.2 y.2) (by simp; omega)
      fun x hx => hl x (by simp [hx])
    simp only [List.foldl_cons]
    refine ⟨⟨by omega, fun x hx => ?_⟩, h2, fun i hi => ?_⟩
    · rcases List.mem_cons.mp hx with rfl | hx
      · omega
      · exact h1 x hx
    · have key := (h3 i hi).1
      rw [getD_zipWith_omax (by omega) (by omega)] at key
      refine ⟨by simpa using dom_trans (dom_omax_l _ _) key, fun x hx => ?_⟩
      rcases List.mem_cons.mp hx with rfl | hx
      · simpa using dom_trans (dom_omax_r _ _) key
      · exact (h3 i hi).2 x hx

/-! ## Facts of step 4's forms -/

/-- The sum of a vector's first `L` entries. -/
def ssum (L : Nat) (ks : List Nat) : Nat := ((List.range L).map fun i => ks.getD i 0).sum

/-- What every form step 4 computes satisfies, with `L` parameters: vectors of length `L`, a parameter
counted only where it stands at some depth, and at least one node or parameter. -/
structure FormsOk (L : Nat) (sf : Nat × List Nat) (df : Nat × List (Option Nat)) : Prop where
  slen : sf.2.length = L
  dlen : df.2.length = L
  supp : ∀ i < L, sf.2.getD i 0 ≠ 0 → (df.2.getD i none).isSome
  pos : 1 ≤ sf.1 + ssum L sf.2

/-- The stored forms of the functions of `E` satisfy it. -/
def StoredOk (E : Env) : Prop := ∀ f F, E.fn? f = some F → FormsOk F.params.length F.size F.depth

theorem getD_map_dite {β γ : Type} (l : List β) (g : β → γ) (j : Nat) (d : γ) :
    (l.map g).getD j d = if h : j < l.length then g l[j] else d := by
  simp only [List.getD_eq_getElem?_getD, List.getElem?_map]
  split
  · next h => simp [List.getElem?_eq_getElem h]
  · next h => simp [List.getElem?_eq_none (by omega : l.length ≤ j)]

theorem getD_range_map {β : Type} (L j : Nat) (g : Nat → β) (d : β) (h : j < L) :
    ((List.range L).map g).getD j d = g j := by
  simp [List.getD_eq_getElem?_getD, h]

theorem sum_congr {β : Type} {l : List β} {f g : β → Nat} (h : ∀ x ∈ l, f x = g x) : (l.map f).sum = (l.map g).sum := by
  rw [List.map_congr_left h]

theorem exists_ne_zero_of_sum {β : Type} {l : List β} {f : β → Nat} (h : (l.map f).sum ≠ 0) : ∃ x ∈ l, f x ≠ 0 := by
  induction l with
  | nil => simp at h
  | cons a l ih =>
    simp only [List.map_cons, List.sum_cons] at h
    by_cases ha : f a = 0
    · obtain ⟨x, hx, hx'⟩ := ih (by omega); exact ⟨x, by simp [hx], hx'⟩
    · exact ⟨a, by simp, ha⟩

theorem ssum_vadd {L : Nat} {a b : List Nat} (ha : a.length = L) (hb : b.length = L) :
    ssum L (vadd a b) = ssum L a + ssum L b := by
  unfold ssum; rw [← sum_map_add]
  exact sum_congr fun i hi => getD_vadd (by simp at hi; omega) (by simp at hi; omega)

theorem formsOk_leaf (L c d : Nat) (hc : 1 ≤ c) : FormsOk L (c, List.replicate L 0) (d, List.replicate L none) where
  slen := by simp
  dlen := by simp
  supp := fun i _ h => absurd (getD_replicate L i 0) h
  pos := by simp only; omega

theorem formsOk_unary {L c d : Nat} {k : List Nat} {ds : List (Option Nat)} (h : FormsOk L (c, k) (d, ds)) (c' d' : Nat)
    (hc : c ≤ c') : FormsOk L (c', k) (d', ds.map (·.map (· + 1))) where
  slen := h.slen
  dlen := by simp [h.dlen]
  supp := fun i hi hk => by rw [getD_map_opt]; simpa using h.supp i hi hk
  pos := by have := h.pos; simp only at this ⊢; omega

theorem formsOk_set {L c d : Nat} {k : List Nat} {ds : List (Option Nat)} (h : FormsOk L (c, k) (d, ds)) (c' : Nat)
    (hc : c ≤ c') : FormsOk L (c', k) (d, ds) where
  slen := h.slen
  dlen := h.dlen
  supp := h.supp
  pos := by have := h.pos; simp only at this ⊢; omega

theorem formsOk_binary {L : Nat} {sa sb : Nat × List Nat} {da db : Nat × List (Option Nat)}
    (ha : FormsOk L sa da) (hb : FormsOk L sb db) (c d : Nat) (hc : 1 ≤ c) :
    FormsOk L (c, vadd sa.2 sb.2) (d, List.zipWith omax da.2 db.2) where
  slen := by simp [length_vadd, ha.slen, hb.slen]
  dlen := by simp [ha.dlen, hb.dlen]
  supp := fun i hi hk => by
    simp only at hk ⊢
    rw [getD_vadd (by rw [ha.slen]; exact hi) (by rw [hb.slen]; exact hi)] at hk
    rw [getD_zipWith_omax (by rw [ha.dlen]; exact hi) (by rw [hb.dlen]; exact hi)]
    by_cases h0 : sa.2.getD i 0 = 0
    · exact isSome_of_dom (dom_omax_r _ _) (hb.supp i hi (by omega))
    · exact isSome_of_dom (dom_omax_l _ _) (ha.supp i hi h0)
  pos := by simp only; omega

theorem formsOk_map {L : Nat} {sf : Nat × List Nat} {df : Nat × List (Option Nat)} (h : FormsOk L sf df) (d : Nat) :
    FormsOk L sf (d, df.2.map (·.map (· + 1))) where
  slen := h.slen
  dlen := by simp [h.dlen]
  supp := fun i hi hk => by simp only; rw [getD_map_opt]; simpa using h.supp i hi hk
  pos := h.pos

/-- The forms of a call, from its arguments' (the call case of `forms_ok`). -/
theorem formsOk_call (E : Env) (hE : StoredOk E) (ps : List String) (f : String) (as : List Expr)
    (ih : ∀ a ∈ as, FormsOk ps.length (sizeForm E ps a) (depthForm E ps a)) :
    FormsOk ps.length
      (match E.fn? f with
      | some F =>
        (F.size.1 + ((List.range (max F.params.length as.length)).map fun j =>
            max 1 (F.size.2.getD j 0) * ((as.map (sizeForm E ps)).getD j (1, List.replicate ps.length 0)).1).sum,
         (List.range (max F.params.length as.length)).foldl (fun s j =>
            vadd s (((as.map (sizeForm E ps)).getD j (1, List.replicate ps.length 0)).2.map
              (max 1 (F.size.2.getD j 0) * ·))) (List.replicate ps.length 0))
      | none => (as.map (sizeForm E ps)).foldl (fun x y => (x.1 + y.1, vadd x.2 y.2))
          (1, List.replicate ps.length 0))
      (match E.fn? f with
      | some F =>
        (1 + (List.range (max F.params.length as.length)).foldl (fun m j =>
            max m ((F.depth.2.getD j none).getD 0 +
              ((as.map (depthForm E ps)).getD j (0, List.replicate ps.length none)).1)) F.depth.1,
         (List.range (max F.params.length as.length)).foldl (fun s j =>
            List.zipWith omax s (((as.map (depthForm E ps)).getD j (0, List.replicate ps.length none)).2.map
              (·.map (· + (F.depth.2.getD j none).getD 0 + 1)))) (List.replicate ps.length none))
      | none =>
        (((as.map (depthForm E ps)).foldl (fun x y => (max x.1 y.1, List.zipWith omax x.2 y.2))
            (0, List.replicate ps.length none)).1 + 1,
         ((as.map (depthForm E ps)).foldl (fun x y => (max x.1 y.1, List.zipWith omax x.2 y.2))
            (0, List.replicate ps.length none)).2.map (·.map (· + 1)))) := by
  generalize hL : ps.length = L at ih ⊢
  cases hF : E.fn? f with
  | none =>
    obtain ⟨hc, hlen, hget⟩ := foldl_size L (as.map (sizeForm E ps)) (1, List.replicate L 0) (by simp)
      fun x hx => by obtain ⟨a, ha, rfl⟩ := List.mem_map.mp hx; exact (ih a ha).slen
    obtain ⟨_, hdlen, hdom⟩ := foldl_depth L (as.map (depthForm E ps)) (0, List.replicate L none) (by simp)
      fun x hx => by obtain ⟨a, ha, rfl⟩ := List.mem_map.mp hx; exact (ih a ha).dlen
    refine ⟨hlen, by simp [hdlen], fun i hi hk => ?_, by rw [hc]; omega⟩
    rw [hget i hi, getD_replicate] at hk
    obtain ⟨x, hx, hx0⟩ := exists_ne_zero_of_sum (by omega : ((as.map (sizeForm E ps)).map fun x => x.2.getD i 0).sum ≠ 0)
    obtain ⟨a, ha, rfl⟩ := List.mem_map.mp hx
    have := isSome_of_dom ((hdom i hi).2 _ (List.mem_map.mpr ⟨a, ha, rfl⟩)) ((ih a ha).supp i hi hx0)
    simp only; rw [getD_map_opt]; simpa using this
  | some F =>
    have hj : ∀ j, FormsOk L ((as.map (sizeForm E ps)).getD j (1, List.replicate L 0))
        ((as.map (depthForm E ps)).getD j (0, List.replicate L none)) := by
      intro j
      rw [getD_map_dite, getD_map_dite]
      split
      · exact ih _ (List.getElem_mem _)
      · exact formsOk_leaf L 1 0 (Nat.le_refl _)
    obtain ⟨hlen, hget⟩ := foldl_vadd L (fun j => ((as.map (sizeForm E ps)).getD j (1, List.replicate L 0)).2.map
      (max 1 (F.size.2.getD j 0) * ·)) (List.range (max F.params.length as.length)) (List.replicate L 0) (by simp)
      fun j _ => by rw [List.length_map]; exact (hj j).slen
    obtain ⟨hdlen, hdom⟩ := foldl_omax L (fun j => ((as.map (depthForm E ps)).getD j (0, List.replicate L none)).2.map
      (·.map (· + (F.depth.2.getD j none).getD 0 + 1))) (List.range (max F.params.length as.length))
      (List.replicate L none) (by simp) fun j _ => by rw [List.length_map]; exact (hj j).dlen
    refine ⟨hlen, hdlen, fun i hi hk => ?_, ?_⟩
    · simp only at hk ⊢
      rw [hget i hi, getD_replicate, Nat.zero_add] at hk
      obtain ⟨j, hjm, hj0⟩ := exists_ne_zero_of_sum hk
      simp only [getD_map_mul] at hj0
      have h1 := (hj j).supp i hi (fun h0 => hj0 (by rw [h0]; simp))
      refine isSome_of_dom ((hdom i hi).2 j hjm) ?_
      simp only [getD_map_opt]; simpa using h1
    · simp only
      by_cases hJ : max F.params.length as.length = 0
      · have hp : F.params.length = 0 := by omega
        have := (hE f F hF).pos
        simp only [hp, ssum, List.range_zero, List.map_nil, List.sum_nil] at this
        omega
      · have h0 : 0 ∈ List.range (max F.params.length as.length) := List.mem_range.mpr (by omega)
        have hc := le_sum_of_mem (f := fun j => max 1 (F.size.2.getD j 0) *
          ((as.map (sizeForm E ps)).getD j (1, List.replicate L 0)).1) h0
        have hs : ssum L ((as.map (sizeForm E ps)).getD 0 (1, List.replicate L 0)).2 ≤
            ssum L ((List.range (max F.params.length as.length)).foldl (fun s j =>
              vadd s (((as.map (sizeForm E ps)).getD j (1, List.replicate L 0)).2.map
                (max 1 (F.size.2.getD j 0) * ·))) (List.replicate L 0)) := by
          unfold ssum
          refine sum_le_sum fun i hi => ?_
          rw [hget i (List.mem_range.mp hi), getD_replicate, Nat.zero_add]
          refine Nat.le_trans ?_ (le_sum_of_mem (f := fun j =>
            (((as.map (sizeForm E ps)).getD j (1, List.replicate L 0)).2.map (max 1 (F.size.2.getD j 0) * ·)).getD i 0) h0)
          simp only [getD_map_mul]
          exact Nat.le_mul_of_pos_left _ (by omega)
        have := (hj 0).pos
        have hm : ((as.map (sizeForm E ps)).getD 0 (1, List.replicate L 0)).1 ≤
            max 1 (F.size.2.getD 0 0) * ((as.map (sizeForm E ps)).getD 0 (1, List.replicate L 0)).1 :=
          Nat.le_mul_of_pos_left _ (by omega)
        omega

/-- **Step 4's forms are well formed**, for every expression, when the stored ones are. -/
theorem forms_ok (E : Env) (hE : StoredOk E) (ps : List String) :
    ∀ e, FormsOk ps.length (sizeForm E ps e) (depthForm E ps e)
  | .num _ | .str _ | .dflt _ _ => by simp only [sizeForm, depthForm]; exact formsOk_leaf _ 1 0 (Nat.le_refl _)
  | .var x => by
    simp only [sizeForm, depthForm]
    cases hi : ps.idxOf? x with
    | none => exact formsOk_leaf _ 1 0 (Nat.le_refl _)
    | some i =>
      obtain ⟨hlt, _⟩ := List.idxOf?_eq_some_iff.mp hi
      refine ⟨by simp [unitVec], by simp, fun j hj hk => ?_, ?_⟩
      · simp only [unitVec, getD_range_map _ _ _ _ hj] at hk ⊢
        split <;> simp_all
      · simp only [ssum, Nat.zero_add]
        refine Nat.le_trans ?_ (le_sum_of_mem (List.mem_range.mpr hlt))
        simp [unitVec, hlt]
  | .paren a => by
    simp only [sizeForm, depthForm]
    exact formsOk_unary (forms_ok E hE ps a) _ _ (Nat.le_refl _)
  | .not a => by
    simp only [sizeForm, depthForm]
    exact formsOk_unary (forms_ok E hE ps a) _ _ (Nat.le_succ _)
  | .neg a => by
    by_cases ha : ∃ n, a = .num n
    · obtain ⟨n, rfl⟩ := ha
      simp only [sizeForm, depthForm]; exact formsOk_leaf _ 1 0 (Nat.le_refl _)
    · have ha' : ∀ n, a ≠ .num n := fun n h => ha ⟨n, h⟩
      rw [sizeForm_neg E ps a ha', depthForm_neg E ps a ha']
      exact formsOk_unary (forms_ok E hE ps a) _ _ (Nat.le_succ _)
  | .set a ls => by
    simp only [sizeForm, depthForm]
    exact formsOk_set (forms_ok E hE ps a) _ (by omega)
  | .bin _ a b | .cmp _ a b | .and a b | .or a b => by
    simp only [sizeForm, depthForm]
    exact formsOk_binary (forms_ok E hE ps a) (forms_ok E hE ps b) _ _ (by omega)
  | .range a b c => by
    simp only [sizeForm, depthForm]
    exact formsOk_binary (forms_ok E hE ps a)
      (formsOk_binary (forms_ok E hE ps b) (forms_ok E hE ps c) _ 0 (Nat.le_refl 1)) _ _ (by omega)
  | .ite a b c => by
    simp only [sizeForm, depthForm]
    exact formsOk_map (formsOk_binary (forms_ok E hE ps a)
      (formsOk_binary (forms_ok E hE ps b) (forms_ok E hE ps c) _ 0 (Nat.le_refl 1)) _ 0 (by omega)) _
  | .call f as => by
    have ih : ∀ a ∈ as, FormsOk ps.length (sizeForm E ps a) (depthForm E ps a) := fun a _ => forms_ok E hE ps a
    rcases call_cases f as with ⟨rfl, x, rfl⟩ | ⟨rfl, a, rfl⟩ | h
    · simp only [sizeForm, depthForm]; exact formsOk_leaf _ 1 0 (Nat.le_refl _)
    · simp only [sizeForm, depthForm]
      exact formsOk_unary (ih a (by simp)) _ _ (Nat.le_succ _)
    · rw [sizeForm_call E ps f as h, depthForm_call E ps f as h]
      exact formsOk_call E hE ps f as ih
termination_by e => sizeOf e
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega


/-! ## The definitions loading builds -/

/-- Every function call in `e` (not `has(x)` or `len(a)`, not inside called bodies) satisfies `P`. -/
def AllCalls (P : String → Prop) : Expr → Prop
  | .num _ | .str _ | .var _ | .dflt _ _ => True
  | .paren a | .neg a | .not a | .set a _ => AllCalls P a
  | .bin _ a b | .cmp _ a b | .and a b | .or a b => AllCalls P a ∧ AllCalls P b
  | .range a b c | .ite a b c => AllCalls P a ∧ AllCalls P b ∧ AllCalls P c
  | .call "has" [.var _] => True
  | .call "len" [a] => AllCalls P a
  | .call f as => P f ∧ ∀ a (_ : a ∈ as), AllCalls P a
termination_by e => sizeOf e
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

theorem allCalls_call {P : String → Prop} {f : String} {as : List Expr} (h : Gen f as) :
    AllCalls P (.call f as) ↔ P f ∧ ∀ a ∈ as, AllCalls P a := by
  have h1 := h.has; have h2 := h.len
  rw [AllCalls]
  · intro x hf ha; exact h1 hf x ha
  · intro a hf ha; exact h2 hf a ha

theorem allCalls_mono {P Q : String → Prop} (hPQ : ∀ f, P f → Q f) : ∀ e, AllCalls P e → AllCalls Q e
  | .num _, _ | .str _, _ | .var _, _ | .dflt _ _, _ => by simp [AllCalls]
  | .paren a, h | .neg a, h | .not a, h | .set a _, h => by
    simp only [AllCalls] at h ⊢; exact allCalls_mono hPQ a h
  | .bin _ a b, h | .cmp _ a b, h | .and a b, h | .or a b, h => by
    simp only [AllCalls] at h ⊢; exact ⟨allCalls_mono hPQ a h.1, allCalls_mono hPQ b h.2⟩
  | .range a b c, h | .ite a b c, h => by
    simp only [AllCalls] at h ⊢
    exact ⟨allCalls_mono hPQ a h.1, allCalls_mono hPQ b h.2.1, allCalls_mono hPQ c h.2.2⟩
  | .call f as, h => by
    have ih : ∀ a ∈ as, AllCalls P a → AllCalls Q a := fun a _ => allCalls_mono hPQ a
    rcases call_cases f as with ⟨rfl, x, rfl⟩ | ⟨rfl, a, rfl⟩ | hg
    · simp [AllCalls]
    · simp only [AllCalls] at h ⊢; exact ih a (by simp) h
    · rw [allCalls_call hg] at h ⊢
      exact ⟨hPQ f h.1, fun a ha => ih a ha (h.2 a ha)⟩
termination_by e => sizeOf e
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/--
The functions of `E` are as `loadFn` stores them: each one's size and depth
are `sizeForm` and `depthForm` of its body in the definitions before it, and
its body calls only functions defined before it (`scopeFn` checks that).
-/
def FnsOk : Env → Prop
  | [] => True
  | (_, .fn F) :: E => FnsOk E ∧ F.size = sizeForm E F.params F.body ∧ F.depth = depthForm E F.params F.body ∧
      AllCalls (fun g => (Env.fn? E g).isSome) F.body
  | _ :: E => FnsOk E

/-- **The definitions loading builds**: every name once, every function stored as `loadFn` stores it. -/
def GoodEnv (env : Env) : Prop := (env.map (·.1)).Nodup ∧ FnsOk env

theorem fn?_cons (n f : String) (x : Entry) (E : Env) :
    Env.fn? ((n, x) :: E) f = if f = n then (match x with | .fn F => some F | _ => none) else E.fn? f := by
  unfold Env.fn?
  simp only [List.lookup_cons]
  by_cases h : f = n
  · subst h; cases x <;> simp
  · have : (f == n) = false := by simpa using h
    simp [this, h]

theorem fnsOk_tail {n : String} {x : Entry} {E : Env} (h : FnsOk ((n, x) :: E)) : FnsOk E := by
  cases x <;> simp only [FnsOk] at h <;> first | exact h | exact h.1

theorem fnsOk_suffix : ∀ (pre : List (String × Entry)) (E : Env), FnsOk (pre ++ E) → FnsOk E
  | [], _, h => h
  | (_, _) :: pre, E, h => fnsOk_suffix pre E (fnsOk_tail h)

/-- A function of `E` with the definitions before it. -/
theorem fnsOk_lookup : ∀ (E : Env), FnsOk E → ∀ f F, E.fn? f = some F →
    ∃ pre E', E = pre ++ E' ∧ FnsOk E' ∧ F.size = sizeForm E' F.params F.body ∧
      F.depth = depthForm E' F.params F.body ∧ AllCalls (fun g => (E'.fn? g).isSome) F.body
  | [], _, f, F, h => by simp [Env.fn?] at h
  | (n, x) :: E, hE, f, F, h => by
    rw [fn?_cons] at h
    by_cases hf : f = n
    · simp only [hf, ite_true] at h
      cases x with
      | fn G =>
        cases h
        simp only [FnsOk] at hE
        exact ⟨[(n, .fn F)], E, rfl, hE⟩
      | _ => cases h
    · simp only [hf, ite_false] at h
      obtain ⟨pre, E', rfl, h'⟩ := fnsOk_lookup E (fnsOk_tail hE) f F h
      exact ⟨(n, x) :: pre, E', rfl, h'⟩

theorem storedOk_of_fnsOk : ∀ (E : Env), FnsOk E → StoredOk E
  | [], _, f, F, h => by simp [Env.fn?] at h
  | (n, x) :: E, hE, f, F, h => by
    have hE' := fnsOk_tail hE
    rw [fn?_cons] at h
    by_cases hf : f = n
    · simp only [hf, ite_true] at h
      cases x with
      | fn G =>
        cases h
        simp only [FnsOk] at hE
        rw [hE.2.1, hE.2.2.1]
        exact forms_ok E (storedOk_of_fnsOk E hE') F.params F.body
      | _ => cases h
    · simp only [hf, ite_false] at h
      exact storedOk_of_fnsOk E hE' f F h

/-- With every name once, a function of a suffix is the function of the whole. -/
theorem fn?_of_suffix {Top E : Env} {pre : List (String × Entry)} (hnd : (Top.map (·.1)).Nodup)
    (hT : Top = pre ++ E) {f : String} {F : FnEntry} (h : E.fn? f = some F) : Top.fn? f = some F :=
  fn?_of_mem hnd (by rw [hT]; exact List.mem_append_right _ (fn?_mem h))

/-- With every name once, `Env.fns` (what evaluation reads) is `Env.look`. -/
theorem fns_lookup_look {env : Env} (hnd : (env.map (·.1)).Nodup) : (fun f => env.fns.lookup f) = env.look := by
  funext f
  unfold Env.look
  cases h : env.fn? f with
  | some F => exact fns_lookup hnd h
  | none =>
    cases h' : env.fns.lookup f with
    | none => rfl
    | some pb =>
      obtain ⟨F, hF, _⟩ := agreeFns hnd f pb.1 pb.2 h'
      rw [h] at hF; cases hF

/-! ## Dot products of forms -/

/-- Each parameter's count times its weight, over `L` parameters. -/
def dot (L : Nat) (ks : List Nat) (ds : List (Option Nat)) : Nat :=
  ((List.range L).map fun i => ks.getD i 0 * wt (ds.getD i none)).sum

/-- The bound: nodes times twice the depth plus two, and the parameters by their weights. -/
def bnd (L : Nat) (sf : Nat × List Nat) (df : Nat × List (Option Nat)) : Nat :=
  sf.1 * (2 * df.1 + 2) + dot L sf.2 df.2

theorem sum_mul_right {β : Type} (l : List β) (f : β → Nat) (c : Nat) :
    (l.map f).sum * c = (l.map fun x => f x * c).sum := by
  induction l with
  | nil => simp
  | cons a l ih => simp only [List.map_cons, List.sum_cons, Nat.add_mul, ih]

theorem ssum_le_dot (L : Nat) (k : List Nat) (ds : List (Option Nat)) : ssum L k ≤ dot L k ds :=
  sum_le_sum fun _ _ => Nat.le_mul_of_pos_right _ (one_le_wt _)

theorem sum_zero {β : Type} (l : List β) : (l.map fun _ => (0 : Nat)).sum = 0 := by
  induction l with
  | nil => rfl
  | cons a l ih => simp only [List.map_cons, List.sum_cons, ih]

theorem dot_zero (L : Nat) (ds : List (Option Nat)) : dot L (List.replicate L 0) ds = 0 := by
  unfold dot
  simp only [getD_replicate, Nat.zero_mul]
  exact sum_zero _

theorem dot_sum {β : Type} (L : Nat) (l : List β) (v : β → List Nat) (ks : List Nat) (ds : List (Option Nat))
    (h : ∀ i < L, ks.getD i 0 = (l.map fun x => (v x).getD i 0).sum) :
    dot L ks ds = (l.map fun x => dot L (v x) ds).sum := by
  unfold dot
  rw [← sum_comm]
  refine sum_congr fun i hi => ?_
  rw [h i (List.mem_range.mp hi), sum_mul_right]

theorem dot_mul (L c : Nat) (k : List Nat) (ds : List (Option Nat)) : dot L (k.map (c * ·)) ds = c * dot L k ds := by
  unfold dot
  rw [← sum_map_mul]
  refine sum_congr fun i _ => ?_
  rw [getD_map_mul, Nat.mul_assoc]

theorem dot_mono {L s : Nat} {sf : Nat × List Nat} {df : Nat × List (Option Nat)} (h : FormsOk L sf df)
    {ds' : List (Option Nat)} (hd : ∀ i < L, Dom s (df.2.getD i none) (ds'.getD i none)) :
    dot L sf.2 df.2 + 2 * s * ssum L sf.2 ≤ dot L sf.2 ds' := by
  unfold dot ssum
  rw [← sum_map_mul, ← sum_map_add]
  refine sum_le_sum fun i hi => ?_
  have hi := List.mem_range.mp hi
  by_cases hk : sf.2.getD i 0 = 0
  · rw [hk]; simp
  · have := wt_dom (hd i hi) (h.supp i hi hk)
    have := Nat.mul_le_mul_left (sf.2.getD i 0) this
    rw [Nat.mul_add] at this
    have e : 2 * s * sf.2.getD i 0 = sf.2.getD i 0 * (2 * s) := Nat.mul_comm _ _
    omega

theorem one_le_bnd {L : Nat} {sf : Nat × List Nat} {df : Nat × List (Option Nat)} (_h : FormsOk L sf df) :
    sf.1 + ssum L sf.2 ≤ bnd L sf df := by
  unfold bnd
  have := ssum_le_dot L sf.2 df.2
  have := Nat.le_mul_of_pos_right sf.1 (by omega : 0 < 2 * df.1 + 2)
  omega


/-! ## The bound, part by part -/

/-- Parts joined: their nodes added, their parameters added, their depths `s` deeper. -/
theorem bnd_join (L s : Nat) (parts : List ((Nat × List Nat) × (Nat × List (Option Nat)))) (c d : Nat)
    (ks : List Nat) (ds : List (Option Nat))
    (hok : ∀ x ∈ parts, FormsOk L x.1 x.2)
    (hc : (parts.map (·.1.1)).sum ≤ c)
    (hd : ∀ x ∈ parts, x.2.1 + s ≤ d)
    (hk : ∀ i < L, ks.getD i 0 = (parts.map fun x => x.1.2.getD i 0).sum)
    (hds : ∀ i < L, ∀ x ∈ parts, Dom s (x.2.2.getD i none) (ds.getD i none)) :
    (parts.map fun x => bnd L x.1 x.2 + 2 * s * (x.1.1 + ssum L x.1.2)).sum + (c - (parts.map (·.1.1)).sum) * (2 * d + 2)
      ≤ bnd L (c, ks) (d, ds) := by
  rw [show bnd L (c, ks) (d, ds) = c * (2 * d + 2) + dot L ks ds from rfl]
  rw [dot_sum L parts (·.1.2) ks ds hk]
  have hsplit : c * (2 * d + 2) = (parts.map (·.1.1)).sum * (2 * d + 2) + (c - (parts.map (·.1.1)).sum) * (2 * d + 2) := by
    rw [← Nat.add_mul]; congr 1; omega
  rw [hsplit, sum_mul_right]
  have key : (parts.map fun x => bnd L x.1 x.2 + 2 * s * (x.1.1 + ssum L x.1.2)).sum ≤
      (parts.map fun x => x.1.1 * (2 * d + 2)).sum + (parts.map fun x => dot L x.1.2 ds).sum := by
    rw [← sum_map_add]
    refine sum_le_sum fun x hx => ?_
    unfold bnd
    have h1 := dot_mono (hok x hx) (hds · · x hx)
    have h2 : x.1.1 * (2 * x.2.1 + 2) + x.1.1 * (2 * s) ≤ x.1.1 * (2 * d + 2) := by
      rw [← Nat.mul_add]; exact Nat.mul_le_mul_left _ (by have := hd x hx; omega)
    have e1 : 2 * s * (x.1.1 + ssum L x.1.2) = x.1.1 * (2 * s) + 2 * s * ssum L x.1.2 := by
      rw [Nat.mul_add, Nat.mul_comm (2 * s) x.1.1]
    omega
  omega

/-- A part counted once, `extra` nodes more, `s` levels deeper. -/
theorem bnd_one {L s : Nat} {sf : Nat × List Nat} {df : Nat × List (Option Nat)} (h : FormsOk L sf df) (c d : Nat)
    (ds : List (Option Nat)) (hc : sf.1 ≤ c) (hd : df.1 + s ≤ d) (hds : ∀ i < L, Dom s (df.2.getD i none) (ds.getD i none)) :
    bnd L sf df + 2 * s * (sf.1 + ssum L sf.2) + (c - sf.1) * (2 * d + 2) ≤ bnd L (c, sf.2) (d, ds) := by
  have := bnd_join L s [(sf, df)] c d sf.2 ds (by simpa using h) (by simpa using hc) (by simpa using hd)
    (fun i _ => by simp) (by simpa using hds)
  simpa using this

/-- Two parts. -/
theorem bnd_two {L s : Nat} {sa sb : Nat × List Nat} {da db : Nat × List (Option Nat)} (ha : FormsOk L sa da)
    (hb : FormsOk L sb db) (c d : Nat) (ds : List (Option Nat)) (hc : sa.1 + sb.1 ≤ c) (hda : da.1 + s ≤ d)
    (hdb : db.1 + s ≤ d) (hdsa : ∀ i < L, Dom s (da.2.getD i none) (ds.getD i none))
    (hdsb : ∀ i < L, Dom s (db.2.getD i none) (ds.getD i none)) :
    bnd L sa da + bnd L sb db + (c - sa.1 - sb.1) * (2 * d + 2) ≤ bnd L (c, vadd sa.2 sb.2) (d, ds) := by
  have := bnd_join L s [(sa, da), (sb, db)] c d (vadd sa.2 sb.2) ds
    (by intro x hx; simp at hx; rcases hx with rfl | rfl <;> assumption) (by simpa using hc)
    (by intro x hx; simp at hx; rcases hx with rfl | rfl <;> assumption)
    (fun i hi => by simp; exact getD_vadd (by rw [ha.slen]; exact hi) (by rw [hb.slen]; exact hi))
    (by intro i hi x hx; simp at hx; rcases hx with rfl | rfl <;> simp_all)
  simp only [List.map_cons, List.map_nil, List.sum_cons, List.sum_nil] at this
  have e : c - sa.1 - sb.1 = c - (sa.1 + (sb.1 + 0)) := by omega
  rw [e]; omega

theorem per_arg (m b t S k : Nat) (hm : 1 ≤ m) (hk : k ≤ m) (hS : 1 ≤ S) :
    b + k * (2 * t + 1) + 1 ≤ m * (b + (2 * t + 2) * S) := by
  have h1 : m * (2 * t + 2) ≤ m * ((2 * t + 2) * S) := Nat.mul_le_mul_left m (Nat.le_mul_of_pos_right _ hS)
  have h2 : k * (2 * t + 1) ≤ m * (2 * t + 1) := Nat.mul_le_mul_right _ hk
  have h3 : b ≤ m * b := Nat.le_mul_of_pos_left _ hm
  have h4 : m * (2 * t + 2) = m * (2 * t + 1) + m := Nat.mul_succ m (2 * t + 1)
  rw [Nat.mul_add m b]; omega

theorem foldl_max {β : Type} (g : β → Nat) : ∀ (J : List β) (m0 : Nat),
    m0 ≤ J.foldl (fun m j => max m (g j)) m0 ∧ ∀ j ∈ J, g j ≤ J.foldl (fun m j => max m (g j)) m0
  | [], _ => ⟨Nat.le_refl _, fun _ h => by cases h⟩
  | j :: J, m0 => by
    obtain ⟨h1, h2⟩ := foldl_max g J (max m0 (g j))
    simp only [List.foldl_cons]
    refine ⟨by omega, fun j' hj' => ?_⟩
    rcases List.mem_cons.mp hj' with rfl | hj'
    · omega
    · exact h2 j' hj'

/-- **The call case**: a call of `F` costs at most the bound of its forms, from its arguments' bounds and its body's. -/
theorem bnd_call (E : Env) (hS : StoredOk E) (ps : List String) (f : String) (as : List Expr) (F : FnEntry)
    (hF : E.fn? f = some F) (wa : Expr → Nat) (wb : Nat)
    (hwa : ∀ a ∈ as, wa a ≤ bnd ps.length (sizeForm E ps a) (depthForm E ps a))
    (hwb : wb ≤ bnd F.params.length F.size F.depth) :
    1 + (as.map wa).sum + wb ≤ bnd ps.length
      (F.size.1 + ((List.range (max F.params.length as.length)).map fun j =>
            max 1 (F.size.2.getD j 0) * ((as.map (sizeForm E ps)).getD j (1, List.replicate ps.length 0)).1).sum,
         (List.range (max F.params.length as.length)).foldl (fun s j =>
            vadd s (((as.map (sizeForm E ps)).getD j (1, List.replicate ps.length 0)).2.map
              (max 1 (F.size.2.getD j 0) * ·))) (List.replicate ps.length 0))
      (1 + (List.range (max F.params.length as.length)).foldl (fun m j =>
            max m ((F.depth.2.getD j none).getD 0 +
              ((as.map (depthForm E ps)).getD j (0, List.replicate ps.length none)).1)) F.depth.1,
         (List.range (max F.params.length as.length)).foldl (fun s j =>
            List.zipWith omax s (((as.map (depthForm E ps)).getD j (0, List.replicate ps.length none)).2.map
              (·.map (· + (F.depth.2.getD j none).getD 0 + 1)))) (List.replicate ps.length none)) := by
  have hFok := hS f F hF
  generalize hL : ps.length = L at hwa ⊢
  generalize hJ : List.range (max F.params.length as.length) = J
  have hmemJ : ∀ j, j ∈ J ↔ j < max F.params.length as.length := fun j => by rw [← hJ]; exact List.mem_range
  -- the arguments, by index (a missing one as a name)
  obtain ⟨fm, efm⟩ : ∃ fm : Nat → Nat × List Nat,
    ∀ j, (as.map (sizeForm E ps)).getD j (1, List.replicate L 0) = fm j := ⟨_, fun _ => rfl⟩
  obtain ⟨fd, efd⟩ : ∃ fd : Nat → Nat × List (Option Nat),
    ∀ j, (as.map (depthForm E ps)).getD j (0, List.replicate L none) = fd j := ⟨_, fun _ => rfl⟩
  obtain ⟨m, em⟩ : ∃ m : Nat → Nat, ∀ j, max 1 (F.size.2.getD j 0) = m j := ⟨_, fun _ => rfl⟩
  obtain ⟨dj, edj⟩ : ∃ dj : Nat → Nat, ∀ j, (F.depth.2.getD j none).getD 0 = dj j := ⟨_, fun _ => rfl⟩
  simp only [efm, efd, em, edj]
  have hj : ∀ j, FormsOk L (fm j) (fd j) := by
    intro j
    rw [← efm, ← efd, getD_map_dite, getD_map_dite]
    split
    · rw [← hL]; exact forms_ok E hS ps _
    · exact formsOk_leaf L 1 0 (Nat.le_refl _)
  -- (A) the arguments' work
  have hA : (as.map wa).sum ≤ (J.map fun j => bnd L (fm j) (fd j)).sum := by
    rw [sum_map_range (.num 0) wa, ← hJ]
    refine Nat.le_trans (sum_le_sum (g := fun j => bnd L (fm j) (fd j)) fun j hj' => ?_)
      (sum_range_mono _ (Nat.le_max_right _ _))
    have hj' := List.mem_range.mp hj'
    rw [← efm, ← efd, getD_map_dite, getD_map_dite]
    simp only [hj', ↓reduceDIte, List.getD_eq_getElem?_getD, List.getElem?_eq_getElem hj', Option.getD_some]
    exact hwa _ (List.getElem_mem _)
  -- (B) the body's work
  have hB : wb ≤ F.size.1 * (2 * F.depth.1 + 2) + (J.map fun j => F.size.2.getD j 0 * (2 * dj j + 1)).sum := by
    refine Nat.le_trans hwb ?_
    unfold bnd dot
    refine Nat.add_le_add_left (Nat.le_trans (Nat.le_of_eq (sum_congr fun i _ => ?_))
      (by rw [← hJ]; exact sum_range_mono _ (Nat.le_max_left _ _))) _
    rw [wt_eq, edj]
  -- (D) the depth
  obtain ⟨hD0, hDj⟩ := foldl_max (fun j => dj j + (fd j).1) J F.depth.1
  generalize hD : J.foldl (fun m j => max m (dj j + (fd j).1)) F.depth.1 = D at hD0 hDj
  -- (E) the counts
  obtain ⟨_, hget⟩ := foldl_vadd L (fun j => (fm j).2.map (m j * ·)) J (List.replicate L 0) (by simp)
    fun j _ => by rw [List.length_map]; exact (hj j).slen
  -- (F) the depths of the parameters
  obtain ⟨_, hdom⟩ := foldl_omax L (fun j => (fd j).2.map (·.map (· + dj j + 1))) J (List.replicate L none) (by simp)
    fun j _ => by rw [List.length_map]; exact (hj j).dlen
  have hF' : ∀ j ∈ J, ∀ i < L, Dom (dj j + 1) ((fd j).2.getD i none)
      ((J.foldl (fun s j => List.zipWith omax s ((fd j).2.map (·.map (· + dj j + 1)))) (List.replicate L none)).getD i none) := by
    intro j hjJ i hi
    have h2 := (hdom i hi).2 j hjJ
    rw [getD_map_opt] at h2
    have := dom_trans (dom_map (s := dj j + 1) (g := (· + dj j + 1)) (fun x => by omega) ((fd j).2.getD i none)) h2
    simpa using this
  generalize hds : J.foldl (fun s j => List.zipWith omax s ((fd j).2.map (·.map (· + dj j + 1)))) (List.replicate L none)
    = ds at hF'
  generalize hks : J.foldl (fun s j => vadd s ((fm j).2.map (m j * ·))) (List.replicate L 0) = ks at hget
  -- (G) the dot product, argument by argument
  have hG : dot L ks ds = (J.map fun j => m j * dot L (fm j).2 ds).sum := by
    rw [dot_sum L J (fun j => (fm j).2.map (m j * ·)) ks ds (fun i hi => by rw [hget i hi, getD_replicate, Nat.zero_add])]
    exact sum_congr fun j _ => dot_mul _ _ _ _
  -- per argument
  have hper : ∀ j ∈ J, bnd L (fm j) (fd j) + F.size.2.getD j 0 * (2 * dj j + 1) + 1 ≤
      m j * (fm j).1 * (2 * (1 + D) + 2) + m j * dot L (fm j).2 ds := by
    intro j hjJ
    have hmono := dot_mono (hj j) (hF' j hjJ)
    have hpos := (hj j).pos
    have hdd : (fd j).1 + dj j + 1 ≤ 1 + D := by have := hDj j hjJ; omega
    have hc : (fm j).1 * (2 * (fd j).1 + 2) + (fm j).1 * (2 * dj j + 2) ≤ (fm j).1 * (2 * (1 + D) + 2) := by
      rw [← Nat.mul_add]; exact Nat.mul_le_mul_left _ (by omega)
    have hb : bnd L (fm j) (fd j) + (2 * dj j + 2) * ((fm j).1 + ssum L (fm j).2) ≤
        (fm j).1 * (2 * (1 + D) + 2) + dot L (fm j).2 ds := by
      unfold bnd
      have e2 : 2 * dj j + 2 = 2 * (dj j + 1) := by omega
      have e : (2 * dj j + 2) * ((fm j).1 + ssum L (fm j).2) =
          (fm j).1 * (2 * dj j + 2) + 2 * (dj j + 1) * ssum L (fm j).2 := by
        rw [Nat.mul_add, Nat.mul_comm (2 * dj j + 2), e2]
      omega
    have hk : F.size.2.getD j 0 ≤ m j := by rw [← em]; exact Nat.le_max_right _ _
    have h1 : 1 ≤ m j := by rw [← em]; exact Nat.le_max_left _ _
    have := per_arg (m j) (bnd L (fm j) (fd j)) (dj j) ((fm j).1 + ssum L (fm j).2) (F.size.2.getD j 0) h1 hk hpos
    have := Nat.mul_le_mul_left (m j) hb
    have eR : m j * ((fm j).1 * (2 * (1 + D) + 2) + dot L (fm j).2 ds) =
        m j * (fm j).1 * (2 * (1 + D) + 2) + m j * dot L (fm j).2 ds := by
      rw [Nat.mul_add, Nat.mul_assoc]
    omega
  -- the sum
  unfold bnd
  simp only
  rw [hG, Nat.add_mul, sum_mul_right]
  have hsum := sum_le_sum hper
  rw [sum_map_add, sum_map_add, sum_map_add] at hsum
  have hFc : F.size.1 * (2 * F.depth.1 + 2) + 2 * F.size.1 ≤ F.size.1 * (2 * (1 + D) + 2) := by
    have : F.size.1 * (2 * F.depth.1 + 2) + F.size.1 * 2 ≤ F.size.1 * (2 * (1 + D) + 2) := by
      rw [← Nat.mul_add]; exact Nat.mul_le_mul_left _ (by omega)
    omega
  have hone : 1 ≤ 2 * F.size.1 + (J.map fun _ => 1).sum := by
    by_cases hN : max F.params.length as.length = 0
    · have hp : F.params.length = 0 := by omega
      have := hFok.pos
      simp only [hp, ssum, List.range_zero, List.map_nil, List.sum_nil] at this
      omega
    · have := le_sum_of_mem (f := fun _ => 1) ((hmemJ 0).mpr (by omega)); omega
  have e1 : (J.map fun j => m j * (fm j).1 * (2 * (1 + D) + 2)).sum = (J.map fun j => m j * (fm j).1).sum * (2 * (1 + D) + 2) := by
    rw [sum_mul_right]
  omega


theorem unary_le {L : Nat} {sf : Nat × List Nat} {df : Nat × List (Option Nat)} (h : FormsOk L sf df) {w : Nat}
    (hw : w ≤ bnd L sf df) (c : Nat) (hc : sf.1 ≤ c) :
    1 + w ≤ bnd L (c, sf.2) (df.1 + 1, df.2.map (·.map (· + 1))) := by
  have := bnd_one (s := 1) h c (df.1 + 1) (df.2.map (·.map (· + 1))) hc (Nat.le_refl _)
    (fun i _ => by rw [getD_map_opt]; exact dom_map (fun x => Nat.le_refl _) _)
  have := h.pos; omega

theorem set_le {L : Nat} {sf : Nat × List Nat} {df : Nat × List (Option Nat)} (h : FormsOk L sf df) {w : Nat}
    (hw : w ≤ bnd L sf df) (k : Nat) :
    1 + w ≤ bnd L (sf.1 + 1 + k, sf.2) (df.1, df.2) := by
  have := bnd_one (s := 0) h (sf.1 + 1 + k) df.1 df.2 (by omega) (Nat.le_refl _) (fun i _ x hx => ⟨x, hx, by omega⟩)
  have e : sf.1 + 1 + k - sf.1 = 1 + k := by omega
  rw [e, Nat.add_mul] at this
  omega

theorem binary_le {L : Nat} {sa sb : Nat × List Nat} {da db : Nat × List (Option Nat)} (ha : FormsOk L sa da)
    (hb : FormsOk L sb db) {wa wb : Nat} (hwa : wa ≤ bnd L sa da) (hwb : wb ≤ bnd L sb db) :
    1 + wa + wb ≤ bnd L (sa.1 + sb.1 + 1, vadd sa.2 sb.2) (max da.1 db.1, List.zipWith omax da.2 db.2) := by
  have := bnd_two (s := 0) ha hb (sa.1 + sb.1 + 1) (max da.1 db.1) (List.zipWith omax da.2 db.2) (by omega)
    (by omega) (by omega)
    (fun i hi => by rw [getD_zipWith_omax (by rw [ha.dlen]; exact hi) (by rw [hb.dlen]; exact hi)]; exact dom_omax_l _ _)
    (fun i hi => by rw [getD_zipWith_omax (by rw [ha.dlen]; exact hi) (by rw [hb.dlen]; exact hi)]; exact dom_omax_r _ _)
  have e : sa.1 + sb.1 + 1 - sa.1 - sb.1 = 1 := by omega
  rw [e, Nat.one_mul] at this
  omega

theorem ternary_le {L s : Nat} {sa sb sc : Nat × List Nat} {da db dc : Nat × List (Option Nat)}
    (ha : FormsOk L sa da) (hb : FormsOk L sb db) (hc : FormsOk L sc dc) {wa wb wc : Nat}
    (hwa : wa ≤ bnd L sa da) (hwb : wb ≤ bnd L sb db) (hwc : wc ≤ bnd L sc dc) (d : Nat)
    (hd : max da.1 (max db.1 dc.1) + s ≤ d) (ds : List (Option Nat))
    (hds : ∀ i < L, Dom s ((List.zipWith omax da.2 (List.zipWith omax db.2 dc.2)).getD i none) (ds.getD i none)) :
    1 + wa + wb + wc ≤ bnd L (sa.1 + sb.1 + sc.1 + 1, vadd sa.2 (vadd sb.2 sc.2)) (d, ds) := by
  have hz : ∀ i < L, (List.zipWith omax da.2 (List.zipWith omax db.2 dc.2)).getD i none =
      omax (da.2.getD i none) (omax (db.2.getD i none) (dc.2.getD i none)) := fun i hi => by
    rw [getD_zipWith_omax (by rw [ha.dlen]; exact hi) (by simp [hb.dlen, hc.dlen]; exact hi),
      getD_zipWith_omax (by rw [hb.dlen]; exact hi) (by rw [hc.dlen]; exact hi)]
  have := bnd_join L s [(sa, da), (sb, db), (sc, dc)] (sa.1 + sb.1 + sc.1 + 1) d (vadd sa.2 (vadd sb.2 sc.2)) ds
    (by intro x hx; simp at hx; rcases hx with rfl | rfl | rfl <;> assumption) (by simp; omega)
    (by intro x hx; simp at hx; rcases hx with rfl | rfl | rfl <;> simp <;> omega)
    (fun i hi => by
      simp only [List.map_cons, List.map_nil, List.sum_cons, List.sum_nil]
      rw [getD_vadd (by rw [ha.slen]; exact hi) (by simp [length_vadd, hb.slen, hc.slen]; exact hi),
        getD_vadd (by rw [hb.slen]; exact hi) (by rw [hc.slen]; exact hi)]
      omega)
    (by
      intro i hi x hx
      have h := hds i hi
      rw [hz i hi] at h
      simp at hx
      rcases hx with rfl | rfl | rfl
      · simpa using dom_trans (dom_omax_l _ _) h
      · simpa using dom_trans (dom_trans (dom_omax_l _ _) (dom_omax_r _ _)) h
      · simpa using dom_trans (dom_trans (dom_omax_r _ _) (dom_omax_r _ _)) h)
  simp only [List.map_cons, List.map_nil, List.sum_cons, List.sum_nil] at this
  have e : sa.1 + sb.1 + sc.1 + 1 - (sa.1 + (sb.1 + (sc.1 + 0))) = 1 := by omega
  rw [e, Nat.one_mul] at this
  omega

/-- A call of a function the definitions don't have: one node and its arguments. -/
theorem unknown_le {β : Type} {L : Nat} (l : List β) (sf : β → Nat × List Nat) (df : β → Nat × List (Option Nat))
    (hok' : ∀ a ∈ l, FormsOk L (sf a) (df a)) (w : β → Nat) (hw' : ∀ a ∈ l, w a ≤ bnd L (sf a) (df a)) :
    1 + (l.map w).sum ≤ bnd L
      ((l.map sf).foldl (fun x y => (x.1 + y.1, vadd x.2 y.2)) (1, List.replicate L 0))
      (((l.map df).foldl (fun x y => (max x.1 y.1, List.zipWith omax x.2 y.2)) (0, List.replicate L none)).1 + 1,
       ((l.map df).foldl (fun x y => (max x.1 y.1, List.zipWith omax x.2 y.2)) (0, List.replicate L none)).2.map
        (·.map (· + 1))) := by
  have e1 : l.map sf = (l.map fun a => (sf a, df a)).map (·.1) := by rw [List.map_map]; rfl
  have e2 : l.map df = (l.map fun a => (sf a, df a)).map (·.2) := by rw [List.map_map]; rfl
  have hwsum : (l.map w).sum ≤ ((l.map fun a => (sf a, df a)).map fun x =>
      bnd L x.1 x.2 + 2 * 1 * (x.1.1 + ssum L x.1.2)).sum := by
    rw [List.map_map]; exact sum_le_sum fun a ha => by have := hw' a ha; simp only [Function.comp_def]; omega
  have hok : ∀ x ∈ l.map (fun a => (sf a, df a)), FormsOk L x.1 x.2 := fun x hx => by
    obtain ⟨a, ha, rfl⟩ := List.mem_map.mp hx; exact hok' a ha
  rw [e1, e2]
  generalize l.map (fun a => (sf a, df a)) = parts at hwsum hok
  obtain ⟨hc, _, hget⟩ := foldl_size L (parts.map (·.1)) (1, List.replicate L 0) (by simp)
    fun x hx => by obtain ⟨y, hy, rfl⟩ := List.mem_map.mp hx; exact (hok y hy).slen
  obtain ⟨⟨_, hd⟩, _, hdom⟩ := foldl_depth L (parts.map (·.2)) (0, List.replicate L none) (by simp)
    fun x hx => by obtain ⟨y, hy, rfl⟩ := List.mem_map.mp hx; exact (hok y hy).dlen
  generalize (parts.map (·.1)).foldl (fun x y => (x.1 + y.1, vadd x.2 y.2)) (1, List.replicate L 0) = S at hc hget ⊢
  generalize (parts.map (·.2)).foldl (fun x y => (max x.1 y.1, List.zipWith omax x.2 y.2)) (0, List.replicate L none)
    = D at hd hdom ⊢
  have hsum : ((parts.map (·.1)).map (·.1)).sum = (parts.map (·.1.1)).sum := by rw [List.map_map]; rfl
  have := bnd_join L 1 parts S.1 (D.1 + 1) S.2 (D.2.map (·.map (· + 1))) hok
    (by rw [hc, hsum]; simp)
    (fun x hx => by have := hd x.2 (List.mem_map.mpr ⟨x, hx, rfl⟩); omega)
    (fun i hi => by rw [hget i hi, getD_replicate, Nat.zero_add, List.map_map]; rfl)
    (fun i hi x hx => by
      have h := (hdom i hi).2 x.2 (List.mem_map.mpr ⟨x, hx, rfl⟩)
      rw [getD_map_opt]
      have := dom_trans h (dom_map (s := 1) (g := (· + 1)) (fun _ => Nat.le_refl _) _)
      simpa using this)
  have e : S.1 - (parts.map (·.1.1)).sum = 1 := by rw [hc, hsum]; simp
  rw [e, Nat.one_mul] at this
  have : S = (S.1, S.2) := rfl
  rw [this]
  omega

/--
**The walk is within the bound** of step 4's forms: for an expression in
definitions `E` that loading built (a suffix of `Top`, whose functions it
calls), with parameters `ps`, whatever the fuel.
-/
theorem work_le_bnd (Top : Env) (hT : GoodEnv Top) :
    ∀ (n : Nat) (E : Env) (ps : List String) (e : Expr), (∃ pre, Top = pre ++ E) →
      AllCalls (fun f => Top.look f = E.look f) e →
      work Top.look n e ≤ bnd ps.length (sizeForm E ps e) (depthForm E ps e)
  | 0, E, ps, e, ⟨pre, hpre⟩, _ => by
    have hS := storedOk_of_fnsOk E (fnsOk_suffix pre E (hpre ▸ hT.2))
    have h := forms_ok E hS ps e
    have := one_le_bnd h; have := h.pos; simp only [work]; omega
  | n + 1, E, ps, e, ⟨pre, hpre⟩, hres => by
    have hS : StoredOk E := storedOk_of_fnsOk E (fnsOk_suffix pre E (hpre ▸ hT.2))
    have ok := forms_ok E hS ps
    have ih : ∀ e, AllCalls (fun f => Top.look f = E.look f) e →
        work Top.look n e ≤ bnd ps.length (sizeForm E ps e) (depthForm E ps e) :=
      fun e h => work_le_bnd Top hT n E ps e ⟨pre, hpre⟩ h
    have base : ∀ e, 1 ≤ bnd ps.length (sizeForm E ps e) (depthForm E ps e) := fun e => by
      have := one_le_bnd (ok e); have := (ok e).pos; omega
    match e with
    | .num _ | .str _ | .var _ | .dflt _ _ => simp only [work]; exact base _
    | .paren a =>
      simp only [AllCalls] at hres
      simp only [work, sizeForm, depthForm]
      exact unary_le (ok a) (ih a hres) _ (Nat.le_refl _)
    | .not a =>
      simp only [AllCalls] at hres
      simp only [work, sizeForm, depthForm]
      exact unary_le (ok a) (ih a hres) _ (Nat.le_succ _)
    | .neg a =>
      simp only [AllCalls] at hres
      by_cases ha : ∃ k, a = .num k
      · obtain ⟨k, rfl⟩ := ha
        simp only [sizeForm, depthForm, bnd, dot_zero]
        cases n <;> simp [work]
      · have ha' : ∀ k, a ≠ .num k := fun k h => ha ⟨k, h⟩
        rw [sizeForm_neg E ps a ha', depthForm_neg E ps a ha']
        simp only [work]
        exact unary_le (ok a) (ih a hres) _ (Nat.le_succ _)
    | .set a ls =>
      simp only [AllCalls] at hres
      simp only [work, sizeForm, depthForm]
      exact set_le (ok a) (ih a hres) _
    | .bin _ a b | .cmp _ a b | .and a b | .or a b =>
      simp only [AllCalls] at hres
      simp only [work, sizeForm, depthForm]
      have := binary_le (ok a) (ok b) (ih a hres.1) (ih b hres.2)
      omega
    | .range a b c =>
      simp only [AllCalls] at hres
      simp only [work, sizeForm, depthForm]
      have := ternary_le (s := 0) (ok a) (ok b) (ok c) (ih a hres.1) (ih b hres.2.1) (ih c hres.2.2) _ (Nat.le_refl _)
        _ (fun i _ x hx => ⟨x, hx, by omega⟩)
      omega
    | .ite a b c =>
      simp only [AllCalls] at hres
      simp only [work, sizeForm, depthForm]
      have := ternary_le (s := 1) (ok a) (ok b) (ok c) (ih a hres.1) (ih b hres.2.1) (ih c hres.2.2) _ (Nat.le_refl _)
        _ (fun i _ => by rw [getD_map_opt]; exact dom_map (fun _ => Nat.le_refl _) _)
      omega
    | .call f as =>
      have iha : ∀ a ∈ as, AllCalls (fun f => Top.look f = E.look f) a →
          work Top.look n a ≤ bnd ps.length (sizeForm E ps a) (depthForm E ps a) := fun a _ h => ih a h
      rcases call_cases f as with ⟨rfl, x, rfl⟩ | ⟨rfl, a, rfl⟩ | hg
      · simp only [work]; exact base _
      · simp only [AllCalls] at hres
        simp only [work, sizeForm, depthForm]
        exact unary_le (ok a) (iha a (by simp) hres) _ (Nat.le_succ _)
      · rw [allCalls_call hg] at hres
        rw [work_call _ n f as hg, sizeForm_call E ps f as hg, depthForm_call E ps f as hg, hres.1]
        unfold Env.look
        cases hF : E.fn? f with
        | none =>
          simp only [Option.map_none, Nat.add_zero]
          exact unknown_le as (sizeForm E ps) (depthForm E ps) (fun a _ => ok a) (work Top.look n)
            fun a ha => iha a ha (hres.2 a ha)
        | some F =>
          simp only [Option.map_some]
          obtain ⟨pre', E', hE, hok', hsz, hdp, hcalls⟩ := fnsOk_lookup E (fnsOk_suffix pre E (hpre ▸ hT.2)) f F hF
          have hbody : work Top.look n F.body ≤ bnd F.params.length F.size F.depth := by
            rw [hsz, hdp]
            refine work_le_bnd Top hT n E' F.params F.body ⟨pre ++ pre', by rw [hpre, hE, List.append_assoc]⟩ ?_
            refine allCalls_mono (fun g hg => ?_) _ hcalls
            obtain ⟨G, hG⟩ := Option.isSome_iff_exists.mp hg
            unfold Env.look
            rw [hG, fn?_of_suffix hT.1 (by rw [hpre, hE, List.append_assoc]) hG]
          exact bnd_call E hS ps f as F hF (work Top.look n) _ (fun a ha => iha a ha (hres.2 a ha)) hbody


theorem allCalls_of {P : String → Prop} (hP : ∀ f, P f) : ∀ e, AllCalls P e
  | .num _ | .str _ | .var _ | .dflt _ _ => by simp [AllCalls]
  | .paren a | .neg a | .not a | .set a _ => by simp only [AllCalls]; exact allCalls_of hP a
  | .bin _ a b | .cmp _ a b | .and a b | .or a b => by
    simp only [AllCalls]; exact ⟨allCalls_of hP a, allCalls_of hP b⟩
  | .range a b c | .ite a b c => by
    simp only [AllCalls]; exact ⟨allCalls_of hP a, allCalls_of hP b, allCalls_of hP c⟩
  | .call f as => by
    have ih : ∀ a ∈ as, AllCalls P a := fun a _ => allCalls_of hP a
    rcases call_cases f as with ⟨rfl, x, rfl⟩ | ⟨rfl, a, rfl⟩ | hg
    · simp [AllCalls]
    · simp only [AllCalls]; exact ih a (by simp)
    · rw [allCalls_call hg]; exact ⟨hP f, ih⟩
termination_by e => sizeOf e
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/-! ## Evaluation costs what step 4 counts -/

/--
**The walk is at most nodes times twice the depth plus two**, with the node
count and the nesting step 4 computes (`exprNodes`, `exprDepth`), in the
definitions loading builds, with any fuel.
-/
theorem work_le_nodes (env : Env) (h : GoodEnv env) (n : Nat) (e : Expr) :
    work env.look n e ≤ exprNodes env e * (2 * exprDepth env e + 2) := by
  have := work_le_bnd env h n env [] e ⟨[], rfl⟩ (allCalls_of (fun _ => rfl) e)
  simpa [bnd, dot, exprNodes, exprDepth] using this

/-- **Evaluating a constant costs what step 4 counts**: `evalConst`'s evaluation takes at most `nodes · (2 · depth + 2)` steps. -/
theorem evalConst_cost (env : Env) (h : GoodEnv env) (fuel : Nat) (e : Expr) :
    (evalExprC env.fns fuel [] e).2 ≤ exprNodes env e * (2 * exprDepth env e + 2) := by
  have := evalExprC_le env.fns fuel [] e
  rw [fns_lookup_look h.1] at this
  exact Nat.le_trans this (work_le_nodes env h fuel e)

/-- **Computing an interval costs what step 4 counts**: `ivOf` takes at most `nodes · (2 · depth + 2)` steps. -/
theorem ivOf_cost (env : Env) (h : GoodEnv env) (fuel : Nat) (ctx : List (String × Var)) (e : Expr) :
    (ivOfC env fuel ctx e).2 ≤ exprNodes env e * (2 * exprDepth env e + 2) :=
  Nat.le_trans (ivOfC_le env fuel ctx e) (work_le_nodes env h fuel e)

/-- Within the limits of §7.4 and §7.5: at most 4096 nodes and 128 levels, counted as step 4 counts them. -/
def Sized (env : Env) (e : Expr) : Prop := exprNodes env e ≤ maxCondNodes ∧ exprDepth env e ≤ maxNesting

/-- The work of one evaluation within the limits: `4096 · (2 · 128 + 2)`. -/
def maxEvalSteps : Nat := maxCondNodes * (2 * maxNesting + 2)

example : maxEvalSteps = 1056768 := rfl

theorem sized_cost {env : Env} {e : Expr} (h : Sized env e) :
    exprNodes env e * (2 * exprDepth env e + 2) ≤ maxEvalSteps :=
  Nat.mul_le_mul h.1 (by have := h.2; unfold maxNesting at this ⊢; omega)

end Haus.RuleLang
