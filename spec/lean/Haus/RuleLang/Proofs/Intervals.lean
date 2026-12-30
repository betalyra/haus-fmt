import Haus.RuleLang.Load

/-!
# Intervals are sound (draft, "Meaning"; "Compiling", step 5)

`ivOf` computes, at load, an interval for every integer expression and
rejects the rule when one doesn't fit 64 bits. This file proves:

* `ivOf_sound`: when `ivOf` accepts an expression, every integer
  `evalExpr` computes for it lies in the computed interval, provided each
  name's integer value lies in its declared interval (a capture in its
  range, an argument in its type's range);
* `ivOf_fits`: every interval `ivOf` accepts fits 64 bits;
* `intsFit`: hence **every intermediate integer** of the evaluation (every
  node, inside called functions too) fits a signed 64-bit integer, the
  step-5 promise;
* `ivOf_mod`, `ivOf_len`: the intervals of `mod k` and `len` are
  `0..k−1` and `0..16 Mi`, whatever the operand.

`ivOf` itself doesn't look at kinds; the claim needs them (an
`if c then 2^62 else "x"` has no interval, and adding `2^62` to it would
overflow unchecked). `HasKind` states the kind rules of step 3 that the
claim rests on: `*` with a literal side, `div` and `mod` by a positive
literal, `if` between two of one kind, `x ?? n` on an integer capture,
`len` of a text or bytes, functions checked at each call with the kinds of
the arguments; text literals within the string limit of core §7 (which
the parser enforces). Every rule that passes step 3 satisfies it; this
file does not prove that of `kindOf` (see the README).
-/

namespace Haus.RuleLang
open Haus

/-! ## The interval operations -/

namespace Iv

theorem point_mem (n : Int) : (point n).mem n := ⟨Int.le_refl _, Int.le_refl _⟩

theorem scale_mem {a : Iv} {x : Int} (k : Int) (hx : a.mem x) : (a.scale k).mem (x * k) := by
  simp only [mem, scale] at *
  split
  · exact ⟨Int.mul_le_mul_of_nonneg_right hx.1 (by omega), Int.mul_le_mul_of_nonneg_right hx.2 (by omega)⟩
  · exact ⟨Int.mul_le_mul_of_nonpos_right hx.2 (by omega), Int.mul_le_mul_of_nonpos_right hx.1 (by omega)⟩

theorem fdiv_mem {a : Iv} {x k : Int} (hk : 0 < k) (hx : a.mem x) : (a.fdiv k).mem (x.fdiv k) := by
  simp only [mem, fdiv] at *
  rw [Int.fdiv_eq_ediv_of_nonneg _ (by omega), Int.fdiv_eq_ediv_of_nonneg _ (by omega),
    Int.fdiv_eq_ediv_of_nonneg _ (by omega)]
  exact ⟨Int.ediv_le_ediv hk hx.1, Int.ediv_le_ediv hk hx.2⟩

theorem fmod_mem {x k : Int} (hk : 0 < k) : (fmod k).mem (x.fmod k) := by
  simp only [mem, fmod]
  have := Int.fmod_nonneg_of_pos x hk
  have := Int.fmod_lt_of_pos x hk
  omega

theorem fits_mem {a : Iv} {x : Int} (ha : a.fits = true) (hx : a.mem x) : i64.mem x := by
  simp only [fits, Bool.and_eq_true, decide_eq_true_eq] at ha
  exact ⟨Int.le_trans ha.1 hx.1, Int.le_trans hx.2 ha.2⟩

theorem hull_fits {a b : Iv} (ha : a.fits = true) (hb : b.fits = true) : (hull a b).fits = true := by
  simp only [fits, Bool.and_eq_true, decide_eq_true_eq] at *
  simp only [hull]
  omega

theorem len_fits : len.fits = true := by decide

end Iv

theorem fitsOrFail_ok {a b : Iv} (h : fitsOrFail a = .ok b) : b = a ∧ a.fits = true := by
  unfold fitsOrFail at h
  split at h
  · next hf => exact ⟨(Except.ok.inj h).symm, hf⟩
  · cases h

theorem bind_ok {ε α β : Type} {m : Except ε α} {f : α → Except ε β} {r : β} (h : m >>= f = .ok r) :
    ∃ x, m = .ok x ∧ f x = .ok r := by
  cases m with
  | error e => cases h
  | ok x => exact ⟨x, rfl, h⟩

theorem map_ok {ε α β : Type} {m : Except ε α} {f : α → β} {r : β} (h : f <$> m = .ok r) :
    ∃ x, m = .ok x ∧ r = f x := by
  cases m with
  | error e => cases h
  | ok x => exact ⟨x, rfl, (Except.ok.inj h).symm⟩

theorem mapM_ok {ε α β : Type} {f : α → Except ε β} :
    ∀ {as : List α} {bs : List β}, as.mapM f = .ok bs →
      bs.length = as.length ∧ ∀ (j : Nat) (a : α), as[j]? = some a → ∃ b, bs[j]? = some b ∧ f a = .ok b
  | [], bs, h => by
    simp only [List.mapM_nil] at h
    cases h; exact ⟨rfl, by simp⟩
  | a :: as, bs, h => by
    simp only [List.mapM_cons] at h
    obtain ⟨b, hb, h⟩ := bind_ok h
    obtain ⟨bs', hbs, h⟩ := bind_ok h
    cases h
    obtain ⟨hl, hm⟩ := mapM_ok hbs
    refine ⟨by simp [hl], fun j a' ha => ?_⟩
    cases j with
    | zero => simp only [List.getElem?_cons_zero, Option.some.injEq] at ha; subst ha; exact ⟨b, rfl, hb⟩
    | succ j => exact hm j a' (by simpa using ha)

theorem lookup_zip {β : Type} : ∀ (ps : List String) (l : List β) (x : String),
    (ps.zip l).lookup x = (ps.idxOf? x).bind (fun j => l[j]?)
  | [], _, _ => rfl
  | _ :: _, [], x => by
    simp only [List.zip_nil_right, List.lookup_nil]
    cases (List.idxOf? x _) <;> rfl
  | p :: ps, b :: l, x => by
    simp only [List.zip_cons_cons, List.lookup_cons, List.idxOf?_cons]
    by_cases h : x = p
    · subst h
      simp only [beq_self_eq_true, ite_true, Option.bind_some, List.getElem?_cons_zero]
    · have h' : (p == x) = false := beq_eq_false_iff_ne.mpr fun e => h e.symm
      have h'' : (x == p) = false := beq_eq_false_iff_ne.mpr h
      simp only [h', h'', ite_false, Bool.false_eq_true]
      rw [lookup_zip ps l x]
      cases List.idxOf? x ps with
      | none => rfl
      | some j => simp only [Option.map_some, Option.bind_some, List.getElem?_cons_succ]

/-! ## Kinds, as far as the intervals need them -/

/-- The string limit of core §7: what `len` can return. -/
def maxText : Nat := 16 * 1024 * 1024

/--
`HasKind fns Γ e k`: `e` has kind `k` with the names `Γ`, by the rules of
step 3 that the interval claim rests on.
-/
inductive HasKind (fns : Fns) : List (String × Kind) → Expr → Kind → Prop
  | num {Γ : List (String × Kind)} {n : Nat} : HasKind fns Γ (.num n) .int
  | str {Γ : List (String × Kind)} {s : String} : s.length ≤ maxText → HasKind fns Γ (.str s) .text
  | var {Γ : List (String × Kind)} {x : String} {k : Kind} : Γ.lookup x = some k → HasKind fns Γ (.var x) k
  | paren {Γ : List (String × Kind)} {a : Expr} {k : Kind} : HasKind fns Γ a k → HasKind fns Γ (.paren a) k
  | neg {Γ : List (String × Kind)} {a : Expr} : HasKind fns Γ a .int → HasKind fns Γ (.neg a) .int
  | add {Γ : List (String × Kind)} {a b : Expr} :
      HasKind fns Γ a .int → HasKind fns Γ b .int → HasKind fns Γ (.bin .add a b) .int
  | sub {Γ : List (String × Kind)} {a b : Expr} :
      HasKind fns Γ a .int → HasKind fns Γ b .int → HasKind fns Γ (.bin .sub a b) .int
  | mul {Γ : List (String × Kind)} {a b : Expr} : HasKind fns Γ a .int → HasKind fns Γ b .int →
      ((isLit a).isSome ∨ (isLit b).isSome) → HasKind fns Γ (.bin .mul a b) .int
  | div {Γ : List (String × Kind)} {a : Expr} {m : Nat} : HasKind fns Γ a .int → 0 < m →
      HasKind fns Γ (.bin .div a (.num m)) .int
  | mod {Γ : List (String × Kind)} {a : Expr} {m : Nat} : HasKind fns Γ a .int → 0 < m →
      HasKind fns Γ (.bin .mod a (.num m)) .int
  | cmp {Γ : List (String × Kind)} {op : CmpOp} {a b : Expr} {ka kb : Kind} :
      HasKind fns Γ a ka → HasKind fns Γ b kb → HasKind fns Γ (.cmp op a b) .bool
  | range {Γ : List (String × Kind)} {a lo hi : Expr} {ka kl kh : Kind} :
      HasKind fns Γ a ka → HasKind fns Γ lo kl → HasKind fns Γ hi kh → HasKind fns Γ (.range a lo hi) .bool
  | set {Γ : List (String × Kind)} {a : Expr} {ls : List Lit} {ka : Kind} :
      HasKind fns Γ a ka → HasKind fns Γ (.set a ls) .bool
  | not {Γ : List (String × Kind)} {a : Expr} {ka : Kind} : HasKind fns Γ a ka → HasKind fns Γ (.not a) .bool
  | and {Γ : List (String × Kind)} {a b : Expr} {ka kb : Kind} :
      HasKind fns Γ a ka → HasKind fns Γ b kb → HasKind fns Γ (.and a b) .bool
  | or {Γ : List (String × Kind)} {a b : Expr} {ka kb : Kind} :
      HasKind fns Γ a ka → HasKind fns Γ b kb → HasKind fns Γ (.or a b) .bool
  | ite {Γ : List (String × Kind)} {c a b : Expr} {kc k : Kind} :
      HasKind fns Γ c kc → HasKind fns Γ a k → HasKind fns Γ b k → HasKind fns Γ (.ite c a b) k
  | dfltNum {Γ : List (String × Kind)} {x : String} {m : Int} :
      Γ.lookup x = some .int → HasKind fns Γ (.dflt x (.num m)) .int
  | dfltStr {Γ : List (String × Kind)} {x s : String} :
      Γ.lookup x = some .text → s.length ≤ maxText → HasKind fns Γ (.dflt x (.str s)) .text
  | has {Γ : List (String × Kind)} {x : String} : HasKind fns Γ (.call "has" [.var x]) .bool
  | len {Γ : List (String × Kind)} {a : Expr} {ka : Kind} :
      HasKind fns Γ a ka → (ka = .text ∨ ka = .bytes) → HasKind fns Γ (.call "len" [a]) .int
  | call {Γ : List (String × Kind)} {f : String} {as : List Expr} {ps : List String} {body : Expr}
      {ks : List Kind} {k : Kind} :
      f ≠ "has" → f ≠ "len" → fns.lookup f = some (ps, body) → ks.length = as.length →
      (∀ (j : Nat) (a : Expr) (ka : Kind), as[j]? = some a → ks[j]? = some ka → HasKind fns Γ a ka) →
      HasKind fns (ps.zip ks) body k → HasKind fns Γ (.call f as) k

/-- A value of a kind (absent captures and values this model doesn't evaluate go with any). -/
def ValOk : Val → Kind → Prop
  | .int _, k => k = .int
  | .text s, k => k = .text ∧ s.length ≤ maxText
  | .bool _, k => k = .bool
  | .bytes n, k => k = .bytes ∧ n ≤ maxText
  | .num _, k => ∃ t, k = .cmp t
  | .absent, _ => True
  | .other, _ => True

/-- The names agree: values with kinds, integer names with intervals, integer values within them. -/
structure Agree (Γ : List (String × Kind)) (ctx : List (String × Var)) (env : List (String × Val)) : Prop where
  vals : ∀ x v k, env.lookup x = some v → Γ.lookup x = some k → ValOk v k
  ivs : ∀ x, Γ.lookup x = some .int → ∃ I, (ctx.lookup x).bind (·.iv) = some I
  mem : ∀ x z I, env.lookup x = some (.int z) → (ctx.lookup x).bind (·.iv) = some I → I.mem z

/-- The functions `evalExpr` calls are the ones `ivOf` reads, and none is named `has` or `len`. -/
def AgreeFns (env : Env) (fns : Fns) : Prop :=
  ∀ f ps body, fns.lookup f = some (ps, body) → ∃ F, env.fn? f = some F ∧ F.params = ps ∧ F.body = body

/-! ## Equations of `evalExpr` and `ivOf` on calls -/

theorem eval_call (fns : Fns) (n : Nat) (env : List (String × Val)) (f : String) (as : List Expr)
    (h1 : f ≠ "has") (h2 : f ≠ "len") :
    evalExpr fns (n + 1) env (.call f as) =
      match fns.lookup f with
      | some (ps, body) => evalExpr fns n (ps.zip (as.map (evalExpr fns n env))) body
      | none => .other := by
  simp only [evalExpr]
  split <;> simp_all <;> rfl

theorem ivOf_call (env : Env) (n : Nat) (ctx : List (String × Var)) (f : String) (as : List Expr)
    (h1 : f ≠ "has") (h2 : f ≠ "len") :
    ivOf env (n + 1) ctx (.call f as) =
      match env.fn? f with
      | some F => do
        let ivs ← as.mapM (ivOf env n ctx)
        ivOf env n (F.params.zip (ivs.map fun i => ({ kind := .int, iv := i } : Var))) F.body
      | none => pure none := by
  simp only [ivOf]
  split <;> simp_all <;> rfl

theorem eval_len (fns : Fns) (n : Nat) (env : List (String × Val)) (a : Expr) :
    evalExpr fns (n + 1) env (.call "len" [a]) =
      match evalExpr fns n env a with
      | .text s => .int s.length
      | .bytes k => .int k
      | _ => .other := rfl

theorem isLit_eval {fns : Fns} {m : Nat} {env : List (String × Val)} {b : Expr} {c y : Int}
    (hl : isLit b = some c) (he : evalExpr fns m env b = .int y) : y = c := by
  match b, m with
  | .num n, 0 | .neg _, 0 => simp [evalExpr] at he
  | .num n, m + 1 =>
    simp only [isLit, Option.some.injEq] at hl
    simp only [evalExpr, Val.int.injEq] at he
    omega
  | .neg (.num n), m + 1 =>
    simp only [isLit, Option.some.injEq] at hl
    cases m with
    | zero => simp [evalExpr] at he
    | succ m => simp only [evalExpr, Val.int.injEq] at he; omega
  | .str _, _ | .var _, _ | .call _ _, _ | .dflt _ _, _ | .paren _, _ | .bin _ _ _, _ | .cmp _ _ _, _
  | .range _ _ _, _ | .set _ _, _ | .not _, _ | .and _ _, _ | .or _ _, _ | .ite _ _ _, _ => simp [isLit] at hl
  | .neg (.str _), m + 1 | .neg (.var _), m + 1 | .neg (.call _ _), m + 1 | .neg (.dflt _ _), m + 1
  | .neg (.paren _), m + 1 | .neg (.neg _), m + 1 | .neg (.bin _ _ _), m + 1 | .neg (.cmp _ _ _), m + 1
  | .neg (.range _ _ _), m + 1 | .neg (.set _ _), m + 1 | .neg (.not _), m + 1 | .neg (.and _ _), m + 1
  | .neg (.or _ _), m + 1 | .neg (.ite _ _ _), m + 1 => simp [isLit] at hl

/-! ## Values have their kinds -/

/-- **Kinds hold**: the value of a kinded expression has its kind (texts within the string limit). -/
theorem eval_kind (fns : Fns) :
    ∀ (m : Nat) (Γ : List (String × Kind)) (env : List (String × Val)) (e : Expr) (k : Kind),
      HasKind fns Γ e k → (∀ x v k, env.lookup x = some v → Γ.lookup x = some k → ValOk v k) →
      ValOk (evalExpr fns m env e) k
  | 0, _, _, _, _, _, _ => trivial
  | m + 1, Γ, env, e, k, hk, hv => by
    have ih := eval_kind fns m
    cases hk with
    | num => rfl
    | str h => exact ⟨rfl, h⟩
    | var h =>
      simp only [evalExpr]
      cases he : env.lookup _ with
      | none => trivial
      | some v => exact hv _ v _ he h
    | paren h => exact ih _ _ _ _ h hv
    | neg h =>
      simp only [evalExpr]; split <;> trivial
    | add h1 h2 | sub h1 h2 | mul h1 h2 _ | div h1 _ | mod h1 _ =>
      simp only [evalExpr]; split <;> trivial
    | cmp h1 h2 => simp only [evalExpr]; split <;> rfl
    | range h1 h2 h3 => simp only [evalExpr]; split <;> rfl
    | set h => simp only [evalExpr]; split <;> rfl
    | not h | and h _ | or h _ => rfl
    | ite hc ha hb =>
      simp only [evalExpr]
      split
      · exact ih _ _ _ _ ha hv
      · exact ih _ _ _ _ hb hv
    | dfltNum h =>
      simp only [evalExpr]
      split
      · rfl
      · rfl
      · next v hv1 hv2 => exact hv _ _ _ (by assumption) h
    | dfltStr h hs =>
      simp only [evalExpr]
      split
      · exact ⟨rfl, hs⟩
      · exact ⟨rfl, hs⟩
      · exact hv _ _ _ (by assumption) h
    | has => rfl
    | len h _ =>
      show ValOk (match evalExpr fns m env _ with | .text s => .int s.length | .bytes k => .int k | _ => .other) _
      split <;> trivial
    | @call _ f as ps body ks _ h1 h2 hf hl ha hb =>
      rw [eval_call fns m env f as h1 h2, hf]
      refine ih _ _ _ _ hb fun x v k hx hk => ?_
      rw [lookup_zip] at hx hk
      cases hj : ps.idxOf? x with
      | none => simp [hj] at hx
      | some j =>
        simp only [hj, Option.bind_some, List.getElem?_map] at hx hk
        cases haj : as[j]? with
        | none => simp [haj] at hx
        | some a =>
          simp only [haj, Option.map_some, Option.some.injEq] at hx
          subst hx
          exact ih _ _ _ _ (ha j a k haj hk) hv

/-! ## Integer names have intervals -/

/-- An integer expression gets an interval. -/
theorem ivOf_some (env : Env) (fns : Fns) (hfns : AgreeFns env fns) :
    ∀ (n : Nat) (Γ : List (String × Kind)) (ctx : List (String × Var)) (e : Expr) (r : Option Iv),
      HasKind fns Γ e .int → (∀ x, Γ.lookup x = some .int → ∃ I, (ctx.lookup x).bind (·.iv) = some I) →
      ivOf env n ctx e = .ok r → ∃ I, r = some I
  | 0, _, _, _, _, _, _, h => by simp [ivOf, invalid] at h
  | n + 1, Γ, ctx, e, r, hk, hc, h => by
    have ih := ivOf_some env fns hfns n
    cases hk with
    | num =>
      obtain ⟨_, _, rfl⟩ := map_ok (show some <$> fitsOrFail _ = _ from h); exact ⟨_, rfl⟩
    | var hx =>
      simp only [ivOf] at h
      injection h with h
      obtain ⟨I, hI⟩ := hc _ hx
      exact ⟨I, by rw [← h, hI]⟩
    | paren ha => exact ih _ _ _ _ ha hc h
    | neg ha =>
      obtain ⟨ia, h1, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨I, rfl⟩ := ih _ _ _ _ ha hc h1
      obtain ⟨_, _, rfl⟩ := map_ok h2; exact ⟨_, rfl⟩
    | add ha hb | sub ha hb | mul ha hb _ =>
      obtain ⟨ia, h1, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨ib, h3, h4⟩ := bind_ok h2
      obtain ⟨I, rfl⟩ := ih _ _ _ _ ha hc h1
      obtain ⟨J, rfl⟩ := ih _ _ _ _ hb hc h3
      obtain ⟨_, _, rfl⟩ := map_ok h4; exact ⟨_, rfl⟩
    | div ha _ | mod ha _ =>
      obtain ⟨ia, h1, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨ib, h3, h4⟩ := bind_ok h2
      obtain ⟨I, rfl⟩ := ih _ _ _ _ ha hc h1
      cases n with
      | zero => simp [ivOf, invalid] at h3
      | succ n =>
        simp only [ivOf] at h3
        obtain ⟨_, _, rfl⟩ := map_ok h3
        obtain ⟨_, _, rfl⟩ := map_ok h4; exact ⟨_, rfl⟩
    | ite _ ha hb =>
      obtain ⟨_, _, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨ia, h3, h4⟩ := bind_ok h2
      obtain ⟨ib, h5, h6⟩ := bind_ok h4
      obtain ⟨I, rfl⟩ := ih _ _ _ _ ha hc h3
      obtain ⟨J, rfl⟩ := ih _ _ _ _ hb hc h5
      exact ⟨_, (Except.ok.inj h6).symm⟩
    | dfltNum hx =>
      obtain ⟨I, hI⟩ := hc _ hx
      simp only [ivOf, hI] at h
      obtain ⟨_, _, h2⟩ := bind_ok h
      exact ⟨_, (Except.ok.inj h2).symm⟩
    | len _ _ =>
      obtain ⟨_, _, h2⟩ := bind_ok (show List.mapM _ _ >>= _ = _ from h)
      exact ⟨_, (Except.ok.inj h2).symm⟩
    | @call _ f as ps body ks _ h1 h2 hf hl ha hb =>
      obtain ⟨F, hF, rfl, rfl⟩ := hfns f ps body hf
      rw [ivOf_call env n ctx f as h1 h2, hF] at h
      obtain ⟨ivs, hm, h'⟩ := bind_ok h
      obtain ⟨hlen, hivs⟩ := mapM_ok hm
      refine ih _ _ _ _ hb (fun x hx => ?_) h'
      rw [lookup_zip] at hx
      rw [lookup_zip]
      cases hj : F.params.idxOf? x with
      | none => simp [hj] at hx
      | some j =>
        simp only [hj, Option.bind_some] at hx ⊢
        have hjk : j < ks.length := by
          rcases List.getElem?_eq_some_iff.mp hx with ⟨hj, _⟩; exact hj
        obtain ⟨a, haj⟩ : ∃ a, as[j]? = some a := ⟨as[j]'(by omega), List.getElem?_eq_getElem _⟩
        obtain ⟨iv, hiv, hiva⟩ := hivs j a haj
        obtain ⟨I, rfl⟩ := ih _ _ _ _ (ha j a .int haj hx) hc hiva
        exact ⟨I, by simp [List.getElem?_map, hiv]⟩


/-! ## Soundness -/

/-- A name of a function's body, by its position among the parameters. -/
theorem lookup_zip_some {β : Type} {ps : List String} {l : List β} {x : String} {b : β}
    (h : (ps.zip l).lookup x = some b) : ∃ j, ps.idxOf? x = some j ∧ l[j]? = some b := by
  rw [lookup_zip] at h
  cases hj : ps.idxOf? x with
  | none => simp [hj] at h
  | some j => simp only [hj, Option.bind_some] at h; exact ⟨j, rfl, h⟩

theorem lookup_zip_at {β : Type} {ps : List String} {l : List β} {x : String} {j : Nat}
    (h : ps.idxOf? x = some j) : (ps.zip l).lookup x = l[j]? := by
  rw [lookup_zip, h]; rfl

/-- The names of a function's body agree when its arguments do: what a call passes on. -/
theorem agree_args {env : Env} {fns : Fns} {n m : Nat} {Γ : List (String × Kind)} {ctx : List (String × Var)}
    {vs : List (String × Val)} {as : List Expr} {ps : List String} {ks : List Kind} {ivs : List (Option Iv)}
    (hl : ks.length = as.length)
    (hivs : ∀ (j : Nat) (a : Expr), as[j]? = some a → ∃ iv, ivs[j]? = some iv ∧ ivOf env n ctx a = .ok iv)
    (ha : ∀ (j : Nat) (a : Expr) (ka : Kind), as[j]? = some a → ks[j]? = some ka → HasKind fns Γ a ka)
    (hsound : ∀ a ka r z, HasKind fns Γ a ka → ivOf env n ctx a = .ok r → evalExpr fns m vs a = .int z →
      ∃ I, r = some I ∧ I.mem z)
    (hsome : ∀ a r, HasKind fns Γ a .int → ivOf env n ctx a = .ok r → ∃ I, r = some I)
    (hkind : ∀ a ka, HasKind fns Γ a ka → ValOk (evalExpr fns m vs a) ka) :
    Agree (ps.zip ks) (ps.zip (ivs.map fun i => ({ kind := .int, iv := i } : Var)))
      (ps.zip (as.map (evalExpr fns m vs))) := by
  refine ⟨fun x v k' hx hk' => ?_, fun x hx => ?_, fun x z' I hx hI => ?_⟩
  · obtain ⟨j, hj, hv⟩ := lookup_zip_some hx
    rw [lookup_zip_at hj] at hk'
    simp only [List.getElem?_map] at hv
    cases haj : as[j]? with
    | none => simp [haj] at hv
    | some a =>
      simp only [haj, Option.map_some, Option.some.injEq] at hv
      subst hv
      exact hkind _ _ (ha j a k' haj hk')
  · obtain ⟨j, hj, hk'⟩ := lookup_zip_some hx
    rw [lookup_zip_at hj]
    have hjk : j < ks.length := (List.getElem?_eq_some_iff.mp hk').1
    obtain ⟨a, haj⟩ : ∃ a, as[j]? = some a := ⟨as[j]'(by omega), List.getElem?_eq_getElem _⟩
    obtain ⟨iv, hiv, hiva⟩ := hivs j a haj
    obtain ⟨I, rfl⟩ := hsome _ _ (ha j a .int haj hk') hiva
    exact ⟨I, by simp [List.getElem?_map, hiv]⟩
  · obtain ⟨j, hj, hv⟩ := lookup_zip_some hx
    rw [lookup_zip_at hj] at hI
    simp only [List.getElem?_map] at hv hI
    cases haj : as[j]? with
    | none => simp [haj] at hv
    | some a =>
      simp only [haj, Option.map_some, Option.some.injEq] at hv
      obtain ⟨iv, hiv, hiva⟩ := hivs j a haj
      simp only [hiv, Option.map_some, Option.bind_some] at hI
      subst hI
      have hjk : j < ks.length := by
        have := (List.getElem?_eq_some_iff.mp haj).1; omega
      obtain ⟨ka, hka⟩ : ∃ ka, ks[j]? = some ka := ⟨ks[j], List.getElem?_eq_getElem _⟩
      obtain ⟨I', h'', hI'⟩ := hsound _ _ _ _ (ha j a ka haj hka) hiva hv
      cases h''
      exact hI'

/--
**The intervals are sound.** When `ivOf` accepts a kinded expression, every
integer it evaluates to lies in the computed interval, provided the names
agree: each integer name's value lies in its interval (a capture in its
declared range, which the check of capture ranges before any condition
makes true; an argument in its type's range).
-/
theorem ivOf_sound (env : Env) (fns : Fns) (hfns : AgreeFns env fns) :
    ∀ (n m : Nat) (Γ : List (String × Kind)) (ctx : List (String × Var)) (vs : List (String × Val))
      (e : Expr) (k : Kind) (r : Option Iv) (z : Int),
      HasKind fns Γ e k → Agree Γ ctx vs → ivOf env n ctx e = .ok r → evalExpr fns m vs e = .int z →
      ∃ I, r = some I ∧ I.mem z
  | 0, _, _, _, _, _, _, _, _, _, _, h, _ => by simp [ivOf, invalid] at h
  | _, 0, _, _, _, _, _, _, _, _, _, _, he => by simp [evalExpr] at he
  | n + 1, m + 1, Γ, ctx, vs, e, k, r, z, hk, hag, h, he => by
    have ih := ivOf_sound env fns hfns n m
    have hsome := ivOf_some env fns hfns n
    have hkind := eval_kind fns m
    cases hk with
    | num =>
      obtain ⟨_, h1, rfl⟩ := map_ok (show some <$> fitsOrFail _ = _ from h)
      obtain ⟨rfl, _⟩ := fitsOrFail_ok h1
      simp only [evalExpr, Val.int.injEq] at he
      exact ⟨_, rfl, he ▸ Iv.point_mem _⟩
    | str => simp [evalExpr] at he
    | @var _ x _ hx =>
      simp only [ivOf] at h
      injection h with h
      simp only [evalExpr] at he
      cases hv : vs.lookup x with
      | none => simp [hv] at he
      | some v =>
        simp only [hv, Option.getD_some] at he
        subst he
        have hk : _ = Kind.int := hag.vals x _ _ hv hx
        subst hk
        obtain ⟨I, hI⟩ := hag.ivs x hx
        exact ⟨I, by rw [← h, hI], hag.mem x z I hv hI⟩
    | paren ha => exact ih _ _ _ _ _ _ _ ha hag h he
    | neg ha =>
      obtain ⟨ia, h1, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      simp only [evalExpr] at he
      split at he
      · next x hx =>
        simp only [Val.int.injEq] at he; subst he
        obtain ⟨I, rfl, hI⟩ := ih _ _ _ _ _ _ _ ha hag h1 hx
        obtain ⟨_, h3, rfl⟩ := map_ok h2
        obtain ⟨rfl, _⟩ := fitsOrFail_ok h3
        exact ⟨_, rfl, Iv.neg_mem hI⟩
      · cases he
    | add ha hb | sub ha hb =>
      obtain ⟨ia, h1, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨ib, h3, h4⟩ := bind_ok h2
      simp only [evalExpr] at he
      split at he
      · next x y hx hy =>
        simp only [Val.int.injEq, BinOp.int] at he; subst he
        obtain ⟨I, rfl, hI⟩ := ih _ _ _ _ _ _ _ ha hag h1 hx
        obtain ⟨J, rfl, hJ⟩ := ih _ _ _ _ _ _ _ hb hag h3 hy
        obtain ⟨_, h5, rfl⟩ := map_ok h4
        obtain ⟨rfl, _⟩ := fitsOrFail_ok h5
        first
        | exact ⟨_, rfl, Iv.add_mem hI hJ⟩
        | exact ⟨_, rfl, Iv.sub_mem hI hJ⟩
      · cases he
    | @mul _ a b ha hb hl =>
      obtain ⟨ia, h1, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨ib, h3, h4⟩ := bind_ok h2
      simp only [evalExpr] at he
      split at he
      · next x y hx hy =>
        simp only [Val.int.injEq, BinOp.int] at he; subst he
        obtain ⟨I, rfl, hI⟩ := ih _ _ _ _ _ _ _ ha hag h1 hx
        obtain ⟨J, rfl, hJ⟩ := ih _ _ _ _ _ _ _ hb hag h3 hy
        obtain ⟨_, h5, rfl⟩ := map_ok h4
        obtain ⟨rfl, _⟩ := fitsOrFail_ok h5
        refine ⟨_, rfl, ?_⟩
        cases hlb : isLit b with
        | some c =>
          rw [isLit_eval hlb hy]
          exact Iv.scale_mem c hI
        | none =>
          cases hla : isLit a with
          | some c =>
            rw [isLit_eval hla hx, Int.mul_comm]
            exact Iv.scale_mem c hJ
          | none => simp [hla, hlb] at hl
      · cases he
    | @div _ a q ha hq =>
      obtain ⟨ia, h1, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨ib, h3, h4⟩ := bind_ok h2
      simp only [evalExpr] at he
      split at he
      · next x y hx hy =>
        simp only [Val.int.injEq, BinOp.int] at he; subst he
        cases m with
        | zero => simp [evalExpr] at hy
        | succ m =>
          simp only [evalExpr, Val.int.injEq] at hy; subst hy
          obtain ⟨I, rfl, hI⟩ := ih _ _ _ _ _ _ _ ha hag h1 hx
          cases n with
          | zero => simp [ivOf, invalid] at h3
          | succ n =>
            obtain ⟨_, _, rfl⟩ := map_ok (show some <$> fitsOrFail _ = _ from h3)
            obtain ⟨_, h5, rfl⟩ := map_ok h4
            obtain ⟨rfl, _⟩ := fitsOrFail_ok h5
            exact ⟨_, rfl, Iv.fdiv_mem (by omega) hI⟩
      · cases he
    | @mod _ a q ha hq =>
      obtain ⟨ia, h1, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨ib, h3, h4⟩ := bind_ok h2
      simp only [evalExpr] at he
      split at he
      · next x y hx hy =>
        simp only [Val.int.injEq, BinOp.int] at he; subst he
        cases m with
        | zero => simp [evalExpr] at hy
        | succ m =>
          simp only [evalExpr, Val.int.injEq] at hy; subst hy
          obtain ⟨I, rfl, hI⟩ := ih _ _ _ _ _ _ _ ha hag h1 hx
          cases n with
          | zero => simp [ivOf, invalid] at h3
          | succ n =>
            obtain ⟨_, _, rfl⟩ := map_ok (show some <$> fitsOrFail _ = _ from h3)
            obtain ⟨_, h5, rfl⟩ := map_ok h4
            obtain ⟨rfl, _⟩ := fitsOrFail_ok h5
            exact ⟨_, rfl, Iv.fmod_mem (by omega)⟩
      · cases he
    | cmp _ _ => simp only [evalExpr] at he; split at he <;> cases he
    | range _ _ _ => simp only [evalExpr] at he; split at he <;> cases he
    | set _ => simp only [evalExpr] at he; split at he <;> cases he
    | not _ | and _ _ | or _ _ | has => cases he
    | ite hc ha hb =>
      obtain ⟨_, _, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨ia, h3, h4⟩ := bind_ok h2
      obtain ⟨ib, h5, h6⟩ := bind_ok h4
      simp only [evalExpr] at he
      split at he
      · obtain ⟨I, rfl, hI⟩ := ih _ _ _ _ _ _ _ ha hag h3 he
        have hk : k = Kind.int := by simpa [he, ValOk] using hkind _ _ _ _ ha hag.vals
        subst hk
        obtain ⟨J, rfl⟩ := hsome _ _ _ _ hb hag.ivs h5
        exact ⟨_, (Except.ok.inj h6).symm, Iv.hull_mem_left hI⟩
      · obtain ⟨J, rfl, hJ⟩ := ih _ _ _ _ _ _ _ hb hag h5 he
        have hk : k = Kind.int := by simpa [he, ValOk] using hkind _ _ _ _ hb hag.vals
        subst hk
        obtain ⟨I, rfl⟩ := hsome _ _ _ _ ha hag.ivs h3
        exact ⟨_, (Except.ok.inj h6).symm, Iv.hull_mem_right hJ⟩
    | @dfltNum _ x q hx =>
      obtain ⟨I, hI⟩ := hag.ivs _ hx
      simp only [ivOf, hI] at h
      obtain ⟨p, hp, h2⟩ := bind_ok h
      obtain ⟨rfl, _⟩ := fitsOrFail_ok hp
      refine ⟨_, (Except.ok.inj h2).symm, ?_⟩
      simp only [evalExpr] at he
      cases hl : vs.lookup x with
      | none =>
        simp only [hl, Lit.val, Val.int.injEq] at he; subst he; exact Iv.hull_mem_right (Iv.point_mem _)
      | some v =>
        cases v with
        | absent =>
          simp only [hl, Lit.val, Val.int.injEq] at he; subst he; exact Iv.hull_mem_right (Iv.point_mem _)
        | int z' =>
          simp only [hl, Val.int.injEq] at he; subst he; exact Iv.hull_mem_left (hag.mem x _ I hl hI)
        | text _ | bool _ | bytes _ | num _ | other => simp [hl] at he
    | @dfltStr _ x _ hx _ =>
      simp only [evalExpr] at he
      cases hl : vs.lookup x with
      | none => simp [hl, Lit.val] at he
      | some v =>
        cases v with
        | absent => simp [hl, Lit.val] at he
        | int z' => have := hag.vals _ _ _ hl hx; simp [ValOk] at this
        | text _ | bool _ | bytes _ | num _ | other => simp [hl] at he
    | len ha _ =>
      obtain ⟨_, _, h2⟩ := bind_ok (show List.mapM _ _ >>= _ = _ from h)
      refine ⟨_, (Except.ok.inj h2).symm, ?_⟩
      have hv := hkind _ _ _ _ ha hag.vals
      rw [eval_len] at he
      split at he
      · next s hs =>
        simp only [Val.int.injEq] at he; subst he
        rw [hs] at hv
        have := hv.2
        simp only [maxText] at this
        simp only [Iv.mem, Iv.len]
        omega
      · next b hb =>
        simp only [Val.int.injEq] at he; subst he
        rw [hb] at hv
        have := hv.2
        simp only [maxText] at this
        simp only [Iv.mem, Iv.len]
        omega
      · cases he
    | @call _ f as ps body ks _ h1 h2 hf hl ha hb =>
      obtain ⟨F, hF, rfl, rfl⟩ := hfns f _ _ hf
      rw [ivOf_call env n ctx f as h1 h2, hF] at h
      obtain ⟨ivs, hm, h'⟩ := bind_ok h
      obtain ⟨hlen, hivs⟩ := mapM_ok hm
      rw [eval_call fns m vs f as h1 h2, hf] at he
      exact ih _ _ _ _ _ _ _ hb (agree_args hl hivs ha (fun _ _ _ _ hk => ih _ _ _ _ _ _ _ hk hag)
        (fun _ _ hk => hsome _ _ _ _ hk hag.ivs) (fun _ _ hk => hkind _ _ _ _ hk hag.vals)) h' he

/-! ## Every interval fits 64 bits -/

/-- **Every interval `ivOf` accepts fits 64 bits**, given that the names' intervals do. -/
theorem ivOf_fits (env : Env) :
    ∀ (n : Nat) (ctx : List (String × Var)) (e : Expr) (I : Iv),
      (∀ x J, (ctx.lookup x).bind (·.iv) = some J → J.fits = true) →
      ivOf env n ctx e = .ok (some I) → I.fits = true
  | 0, _, _, _, _, h => by simp [ivOf, invalid] at h
  | n + 1, ctx, e, I, hc, h => by
    have ih := ivOf_fits env n
    match e with
    | .num _ =>
      obtain ⟨b, h1, h2⟩ := map_ok (show some <$> fitsOrFail _ = _ from h)
      cases h2
      obtain ⟨rfl, hf⟩ := fitsOrFail_ok h1
      exact hf
    | .str _ => simp only [ivOf] at h; cases h
    | .var x =>
      simp only [ivOf] at h
      injection h with h
      exact hc x I h
    | .paren a => exact ih _ _ _ hc h
    | .neg a =>
      obtain ⟨_, _, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      split at h2
      · obtain ⟨_, h3, h4⟩ := map_ok h2
        cases h4; obtain ⟨rfl, hf⟩ := fitsOrFail_ok h3; exact hf
      · cases h2
    | .bin op a b =>
      obtain ⟨_, _, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨_, _, h4⟩ := bind_ok h2
      split at h4
      · obtain ⟨_, h5, h6⟩ := map_ok h4
        cases h6; obtain ⟨rfl, hf⟩ := fitsOrFail_ok h5; exact hf
      · cases h4
    | .cmp _ a b | .and a b | .or a b =>
      obtain ⟨_, _, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨_, _, h4⟩ := bind_ok h2
      cases h4
    | .range a lo hi =>
      obtain ⟨_, _, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨_, _, h4⟩ := bind_ok h2
      obtain ⟨_, _, h6⟩ := bind_ok h4
      cases h6
    | .set a _ =>
      obtain ⟨_, _, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨_, _, h4⟩ := bind_ok h2
      cases h4
    | .not a =>
      obtain ⟨_, _, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      cases h2
    | .ite c a b =>
      obtain ⟨_, _, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨ia, h3, h4⟩ := bind_ok h2
      obtain ⟨ib, h5, h6⟩ := bind_ok h4
      split at h6
      · next x y =>
        cases h6
        exact Iv.hull_fits (ih _ _ _ hc h3) (ih _ _ _ hc h5)
      · cases h6
    | .dflt x d =>
      simp only [ivOf] at h
      split at h
      · next i q hi =>
        obtain ⟨p, hp, h2⟩ := bind_ok h
        cases h2
        obtain ⟨rfl, hf⟩ := fitsOrFail_ok hp
        exact Iv.hull_fits (hc x i hi) hf
      · cases h
    | .call f as =>
      by_cases h1 : f = "has"
      · subst h1; simp only [ivOf] at h; cases h
      by_cases h2 : f = "len"
      · subst h2
        obtain ⟨_, _, h3⟩ := bind_ok (show List.mapM _ _ >>= _ = _ from h)
        cases h3; exact Iv.len_fits
      rw [ivOf_call env n ctx f as h1 h2] at h
      split at h
      · next F _ =>
        obtain ⟨ivs, hm, h'⟩ := bind_ok h
        obtain ⟨hlen, hivs⟩ := mapM_ok hm
        refine ih _ _ _ (fun x J hx => ?_) h'
        cases hl : (F.params.zip (ivs.map fun i => ({ kind := .int, iv := i } : Var))).lookup x with
        | none => simp [hl] at hx
        | some v =>
          rw [hl, Option.bind_some] at hx
          obtain ⟨j, _, hv⟩ := lookup_zip_some hl
          simp only [List.getElem?_map] at hv
          cases hij : ivs[j]? with
          | none => simp [hij] at hv
          | some iv =>
            simp only [hij, Option.map_some, Option.some.injEq] at hv
            subst hv
            simp only at hx
            subst hx
            have hjl : j < as.length := by have := (List.getElem?_eq_some_iff.mp hij).1; omega
            obtain ⟨a, haj⟩ : ∃ a, as[j]? = some a := ⟨as[j], List.getElem?_eq_getElem _⟩
            obtain ⟨iv', hiv', hiva⟩ := hivs j a haj
            rw [hij] at hiv'
            cases hiv'
            exact ih _ _ _ hc hiva
      · cases h

/-! ## Every intermediate integer fits 64 bits -/

/-- Every integer the evaluation computes, at every node (inside called functions too), fits 64 bits. -/
def IntsFit (fns : Fns) : Nat → List (String × Val) → Expr → Prop
  | 0, _, _ => True
  | n + 1, vs, e =>
    (∀ z, evalExpr fns (n + 1) vs e = .int z → Iv.i64.mem z) ∧
    match e with
    | .num _ | .str _ | .var _ | .dflt _ _ => True
    | .paren a | .neg a | .not a | .set a _ => IntsFit fns n vs a
    | .bin _ a b | .cmp _ a b | .and a b | .or a b => IntsFit fns n vs a ∧ IntsFit fns n vs b
    | .range a b c | .ite a b c => IntsFit fns n vs a ∧ IntsFit fns n vs b ∧ IntsFit fns n vs c
    | .call "has" [.var _] => True
    | .call "len" [a] => IntsFit fns n vs a
    | .call f as =>
      (∀ a ∈ as, IntsFit fns n vs a) ∧
      match fns.lookup f with
      | some (ps, body) => IntsFit fns n (ps.zip (as.map (evalExpr fns n vs))) body
      | none => True

theorem intsFit_call (fns : Fns) (n : Nat) (vs : List (String × Val)) (f : String) (as : List Expr)
    (h1 : f ≠ "has") (h2 : f ≠ "len") :
    IntsFit fns (n + 1) vs (.call f as) ↔
      (∀ z, evalExpr fns (n + 1) vs (.call f as) = .int z → Iv.i64.mem z) ∧
      (∀ a ∈ as, IntsFit fns n vs a) ∧
      match fns.lookup f with
      | some (ps, body) => IntsFit fns n (ps.zip (as.map (evalExpr fns n vs))) body
      | none => True := by
  simp only [IntsFit]
  apply and_congr_right
  intro _
  split <;> simp_all <;> rfl

/--
**Every intermediate value fits 64 bits** (step 5): when `ivOf` accepts a
kinded expression and every name's interval fits, then every integer the
evaluation computes, at every node and inside every called function, is a
signed 64-bit integer. So a binding evaluating in 64 bits never overflows,
wraps or rounds.
-/
theorem intsFit (env : Env) (fns : Fns) (hfns : AgreeFns env fns) :
    ∀ (n m : Nat) (Γ : List (String × Kind)) (ctx : List (String × Var)) (vs : List (String × Val))
      (e : Expr) (k : Kind) (r : Option Iv),
      HasKind fns Γ e k → Agree Γ ctx vs → (∀ x J, (ctx.lookup x).bind (·.iv) = some J → J.fits = true) →
      ivOf env n ctx e = .ok r → IntsFit fns m vs e
  | 0, _, _, _, _, _, _, _, _, _, _, h => by simp [ivOf, invalid] at h
  | _, 0, _, _, _, _, _, _, _, _, _, _ => trivial
  | n + 1, m + 1, Γ, ctx, vs, e, k, r, hk, hag, hfit, h => by
    have node : ∀ z, evalExpr fns (m + 1) vs e = .int z → Iv.i64.mem z := by
      intro z hz
      obtain ⟨I, rfl, hI⟩ := ivOf_sound env fns hfns (n + 1) (m + 1) Γ ctx vs e k r z hk hag h hz
      exact Iv.fits_mem (ivOf_fits env (n + 1) ctx e I hfit h) hI
    have ih := intsFit env fns hfns n m
    have sub : ∀ a ka ra, HasKind fns Γ a ka → ivOf env n ctx a = .ok ra → IntsFit fns m vs a :=
      fun a ka ra hka hra => ih Γ ctx vs a ka ra hka hag hfit hra
    cases hk with
    | num | str | var _ | dfltNum _ | dfltStr _ _ | has => exact ⟨node, trivial⟩
    | paren ha => exact ⟨node, sub _ _ _ ha h⟩
    | neg ha | not ha | set ha =>
      obtain ⟨_, h1, _⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      exact ⟨node, sub _ _ _ ha h1⟩
    | add ha hb | sub ha hb | mul ha hb _ | cmp ha hb | and ha hb | or ha hb =>
      obtain ⟨_, h1, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨_, h3, _⟩ := bind_ok h2
      exact ⟨node, sub _ _ _ ha h1, sub _ _ _ hb h3⟩
    | div ha _ | mod ha _ =>
      obtain ⟨_, h1, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨_, h3, _⟩ := bind_ok h2
      exact ⟨node, sub _ _ _ ha h1, sub _ _ _ .num h3⟩
    | range ha hb hc =>
      obtain ⟨_, h1, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨_, h3, h4⟩ := bind_ok h2
      obtain ⟨_, h5, _⟩ := bind_ok h4
      exact ⟨node, sub _ _ _ ha h1, sub _ _ _ hb h3, sub _ _ _ hc h5⟩
    | ite hc ha hb =>
      obtain ⟨_, h1, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨_, h3, h4⟩ := bind_ok h2
      obtain ⟨_, h5, _⟩ := bind_ok h4
      exact ⟨node, sub _ _ _ hc h1, sub _ _ _ ha h3, sub _ _ _ hb h5⟩
    | len ha _ =>
      obtain ⟨ivs, hm, _⟩ := bind_ok (show List.mapM _ _ >>= _ = _ from h)
      obtain ⟨_, hivs⟩ := mapM_ok hm
      obtain ⟨_, _, hra⟩ := hivs 0 _ rfl
      exact ⟨node, sub _ _ _ ha hra⟩
    | @call _ f as ps body ks _ h1 h2 hf hl ha hb =>
      obtain ⟨F, hF, rfl, rfl⟩ := hfns f _ _ hf
      rw [ivOf_call env n ctx f as h1 h2, hF] at h
      obtain ⟨ivs, hm, h'⟩ := bind_ok h
      obtain ⟨hlen, hivs⟩ := mapM_ok hm
      have hka : ∀ (j : Nat) (a : Expr), as[j]? = some a → ∃ ka, ks[j]? = some ka := by
        intro j a haj
        have : j < ks.length := by have := (List.getElem?_eq_some_iff.mp haj).1; omega
        exact ⟨ks[j], List.getElem?_eq_getElem _⟩
      rw [intsFit_call fns m vs f as h1 h2, hf]
      refine ⟨node, fun a hmem => ?_, ?_⟩
      · obtain ⟨j, haj⟩ := List.mem_iff_getElem?.mp hmem
        obtain ⟨ka, hk⟩ := hka j a haj
        obtain ⟨_, _, hra⟩ := hivs j a haj
        exact sub _ _ _ (ha j a ka haj hk) hra
      · have hag' := agree_args (ps := F.params) hl hivs ha
          (fun _ _ _ _ hk hr he => ivOf_sound env fns hfns n m _ _ _ _ _ _ _ hk hag hr he)
          (fun _ _ hk hr => ivOf_some env fns hfns n _ _ _ _ hk hag.ivs hr)
          (fun _ _ hk => eval_kind fns m _ _ _ _ hk hag.vals)
        refine ih _ _ _ _ _ _ hb hag' (fun x J hx => ?_) h'
        cases hl' : (F.params.zip (ivs.map fun i => ({ kind := .int, iv := i } : Var))).lookup x with
        | none => simp [hl'] at hx
        | some v =>
          rw [hl', Option.bind_some] at hx
          obtain ⟨j, _, hv⟩ := lookup_zip_some hl'
          simp only [List.getElem?_map] at hv
          cases hij : ivs[j]? with
          | none => simp [hij] at hv
          | some iv =>
            simp only [hij, Option.map_some, Option.some.injEq] at hv
            subst hv
            simp only at hx
            subst hx
            have hjl : j < as.length := by have := (List.getElem?_eq_some_iff.mp hij).1; omega
            obtain ⟨a, haj⟩ : ∃ a, as[j]? = some a := ⟨as[j], List.getElem?_eq_getElem _⟩
            obtain ⟨iv', hiv', hiva⟩ := hivs j a haj
            rw [hij] at hiv'
            cases hiv'
            exact ivOf_fits env n ctx a J hfit hiva

/-! ## Where the names' intervals come from -/

/-- The range of an integer argument's type (`Int8` … `UInt32`) fits 64 bits. -/
theorem ofType_fits {t : String} {I : Iv} (h : Iv.ofType? t = some I) : I.fits = true := by
  unfold Iv.ofType? at h
  split at h <;> (try cases h) <;> decide

/--
A capture's range ends are constant expressions that `ivOf` accepted at
load: their values fit 64 bits, so the range `a..b` does too.
-/
theorem const_fits (env : Env) (fns : Fns) (hfns : AgreeFns env fns) (n fuel : Nat) (e : Expr) (r : Option Iv)
    (a : Int) (hk : HasKind fns [] e .int) (hiv : ivOf env n [] e = .ok r) (ha : evalConst fns fuel e = some a) :
    Iv.i64.mem a := by
  have hev : evalExpr fns fuel [] e = .int a := by
    unfold evalConst at ha
    split at ha
    · next h => cases ha; exact h
    · cases ha
  have hag : Agree [] [] [] := ⟨fun _ _ _ h => by simp at h, fun _ h => by simp at h, fun _ _ _ h => by simp at h⟩
  obtain ⟨I, rfl, hI⟩ := ivOf_sound env fns hfns n fuel [] [] [] e .int r a hk hag hiv hev
  exact Iv.fits_mem (ivOf_fits env n [] e I (fun _ _ h => by simp at h) hiv) hI

/-! ## The intervals the draft fixes -/

/-- `a mod k` always has the interval `0..k−1`, whatever `a`'s interval (decided: no tighter analysis). -/
theorem ivOf_mod (env : Env) (n : Nat) (ctx : List (String × Var)) (a : Expr) (k : Nat) (I : Iv)
    (h : ivOf env (n + 1) ctx (.bin .mod a (.num k)) = .ok (some I)) : I = ⟨0, k - 1⟩ := by
  obtain ⟨_, _, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
  obtain ⟨_, _, h4⟩ := bind_ok h2
  split at h4
  · obtain ⟨_, h5, h6⟩ := map_ok h4
    cases h6
    obtain ⟨rfl, _⟩ := fitsOrFail_ok h5
    rfl
  · cases h4

/-- `len(x)` always has the interval `0..16 Mi` (the string limit of core §7), whatever `x`. -/
theorem ivOf_len (env : Env) (n : Nat) (ctx : List (String × Var)) (a : Expr) (I : Iv)
    (h : ivOf env (n + 1) ctx (.call "len" [a]) = .ok (some I)) : I = ⟨0, 16 * 1024 * 1024⟩ := by
  obtain ⟨_, _, h2⟩ := bind_ok (show List.mapM _ _ >>= _ = _ from h)
  cases h2
  rfl

end Haus.RuleLang
