import Haus.RuleLang.Proofs.Fuel

/-!
# The fuel `load` gives is enough

Step 5 (`ivOf`) runs with the fuel `load` gives evaluation (`Rules.fuel`),
and its recursion visits every node evaluation can: both branches of an
`if`, every argument, and the body of every function called, at the same
depth. So when `ivOf` accepts a kinded expression with fuel `n`, evaluating
it with fuel `n` never runs out, whatever the values of the names
(`ivOf_enough`); with `evalExpr_stable`, its value is then the one with
any larger fuel. More functions after the ones it calls change nothing
(`enough_append`).
-/

namespace Haus.RuleLang
open Haus

/-- **Step 5 accepting an expression means its fuel is enough.** -/
theorem ivOf_enough (env : Env) (fns : Fns) (hfns : AgreeFns env fns) :
    ∀ (n : Nat) (Γ : List (String × Kind)) (ctx : List (String × Var)) (e : Expr) (k : Kind) (r : Option Iv)
      (vs : List (String × Val)), HasKind fns Γ e k → ivOf env n ctx e = .ok r → Enough fns n vs e
  | 0, _, _, _, _, _, _, _, h => by simp [ivOf, invalid] at h
  | n + 1, Γ, ctx, e, k, r, vs, hk, h => by
    have ih := ivOf_enough env fns hfns n
    cases hk with
    | num | str _ | var _ | dfltNum _ | dfltStr _ _ | has => simp [Enough]
    | paren ha => exact ih _ _ _ _ _ vs ha h
    | neg ha | not ha | set ha =>
      obtain ⟨_, h1, _⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      exact ih _ _ _ _ _ vs ha h1
    | add ha hb | sub ha hb | mul ha hb _ | cmp ha hb | and ha hb | or ha hb =>
      obtain ⟨_, h1, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨_, h3, _⟩ := bind_ok h2
      exact ⟨ih _ _ _ _ _ vs ha h1, ih _ _ _ _ _ vs hb h3⟩
    | div ha _ | mod ha _ =>
      obtain ⟨_, h1, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨_, h3, _⟩ := bind_ok h2
      exact ⟨ih _ _ _ _ _ vs ha h1, ih Γ _ _ _ _ vs (.num (Γ := Γ)) h3⟩
    | range ha hb hc =>
      obtain ⟨_, h1, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨_, h3, h4⟩ := bind_ok h2
      obtain ⟨_, h5, _⟩ := bind_ok h4
      exact ⟨ih _ _ _ _ _ vs ha h1, ih _ _ _ _ _ vs hb h3, ih _ _ _ _ _ vs hc h5⟩
    | ite hc ha hb =>
      obtain ⟨_, h1, h2⟩ := bind_ok (show ivOf env n ctx _ >>= _ = _ from h)
      obtain ⟨_, h3, h4⟩ := bind_ok h2
      obtain ⟨_, h5, _⟩ := bind_ok h4
      refine ⟨ih _ _ _ _ _ vs hc h1, ?_⟩
      split
      · exact ih _ _ _ _ _ vs ha h3
      · exact ih _ _ _ _ _ vs hb h5
    | len ha _ =>
      obtain ⟨ivs, hm, _⟩ := bind_ok (show List.mapM _ _ >>= _ = _ from h)
      obtain ⟨_, hivs⟩ := mapM_ok hm
      obtain ⟨_, _, hra⟩ := hivs 0 _ rfl
      exact ih _ _ _ _ _ vs ha hra
    | @call _ f as ps body ks _ h1 h2 hf hl ha hb =>
      obtain ⟨F, hF, rfl, rfl⟩ := hfns f _ _ hf
      rw [ivOf_call env n ctx f as h1 h2, hF] at h
      obtain ⟨ivs, hm, h'⟩ := bind_ok h
      obtain ⟨_, hivs⟩ := mapM_ok hm
      rw [enough_call fns n vs f as h1 h2, hf]
      refine ⟨fun a hmem => ?_, ih _ _ _ _ _ _ hb h'⟩
      obtain ⟨j, haj⟩ := List.mem_iff_getElem?.mp hmem
      have : j < ks.length := by have := (List.getElem?_eq_some_iff.mp haj).1; omega
      obtain ⟨_, _, hra⟩ := hivs j a haj
      exact ih _ _ _ _ _ vs (ha j a ks[j] haj (List.getElem?_eq_getElem _)) hra

theorem lookup_append_some' {fns more : Fns} {f : String} {pb : List String × Expr} (h : fns.lookup f = some pb) :
    (fns ++ more).lookup f = some pb := by
  rw [List.lookup_append, h]; rfl

theorem eval_append' (fns more : Fns) :
    ∀ (m : Nat) (Γ : List (String × Kind)) (vs : List (String × Val)) (e : Expr) (k : Kind),
      HasKind fns Γ e k → evalExpr (fns ++ more) m vs e = evalExpr fns m vs e
  | 0, _, _, _, _, _ => rfl
  | m + 1, Γ, vs, e, k, hk => by
    have ih := eval_append' fns more m
    cases hk with
    | num | str _ | var _ | dfltNum _ | dfltStr _ _ | has => simp only [evalExpr]
    | paren ha => simp only [evalExpr]; exact ih _ _ _ _ ha
    | neg ha | not ha | set ha => simp only [evalExpr]; rw [ih _ _ _ _ ha]
    | add ha hb | sub ha hb | mul ha hb _ | cmp ha hb | and ha hb | or ha hb =>
      simp only [evalExpr]; rw [ih _ _ _ _ ha, ih _ _ _ _ hb]
    | div ha _ | mod ha _ => simp only [evalExpr]; rw [ih _ _ _ _ ha, ih Γ _ _ _ (.num (Γ := Γ))]
    | range ha hb hc => simp only [evalExpr]; rw [ih _ _ _ _ ha, ih _ _ _ _ hb, ih _ _ _ _ hc]
    | ite hc ha hb => simp only [evalExpr]; rw [ih _ _ _ _ hc, ih _ _ _ _ ha, ih _ _ _ _ hb]
    | len ha _ => rw [eval_len, eval_len, ih _ _ _ _ ha]
    | @call _ f as ps body ks _ h1 h2 hf hl ha hb =>
      rw [eval_call _ _ _ _ _ h1 h2, eval_call _ _ _ _ _ h1 h2, hf, lookup_append_some' hf]
      have hargs : as.map (evalExpr (fns ++ more) m vs) = as.map (evalExpr fns m vs) := by
        apply List.map_congr_left
        intro a hmem
        obtain ⟨j, haj⟩ := List.mem_iff_getElem?.mp hmem
        have : j < ks.length := by have := (List.getElem?_eq_some_iff.mp haj).1; omega
        exact ih _ _ _ _ (ha j a ks[j] haj (List.getElem?_eq_getElem _))
      dsimp only
      rw [hargs]
      exact ih _ _ _ _ hb

/-- More functions after the ones a kinded expression calls keep its fuel enough. -/
theorem enough_append (fns more : Fns) :
    ∀ (m : Nat) (Γ : List (String × Kind)) (vs : List (String × Val)) (e : Expr) (k : Kind),
      HasKind fns Γ e k → Enough fns m vs e → Enough (fns ++ more) m vs e
  | 0, _, _, _, _, _, h => h
  | m + 1, Γ, vs, e, k, hk, hf => by
    have ih := enough_append fns more m
    cases hk with
    | num | str _ | var _ | dfltNum _ | dfltStr _ _ | has => simp [Enough]
    | paren ha => exact ih _ _ _ _ ha hf
    | neg ha | not ha | set ha => exact ih _ _ _ _ ha hf
    | add ha hb | sub ha hb | mul ha hb _ | cmp ha hb | and ha hb | or ha hb =>
      exact ⟨ih _ _ _ _ ha hf.1, ih _ _ _ _ hb hf.2⟩
    | div ha _ | mod ha _ => exact ⟨ih _ _ _ _ ha hf.1, ih Γ _ _ _ (.num (Γ := Γ)) hf.2⟩
    | range ha hb hc => exact ⟨ih _ _ _ _ ha hf.1, ih _ _ _ _ hb hf.2.1, ih _ _ _ _ hc hf.2.2⟩
    | ite hc ha hb =>
      refine ⟨ih _ _ _ _ hc hf.1, ?_⟩
      have hf2 := hf.2
      simp only [eval_append' fns more m Γ vs _ _ hc]
      split
      · next h => simp only [h, ite_true] at hf2; exact ih _ _ _ _ ha hf2
      · next h => simp only [h, Bool.false_eq_true, ite_false] at hf2; exact ih _ _ _ _ hb hf2
    | len ha _ => exact ih _ _ _ _ ha hf
    | @call _ f as ps body ks _ h1 h2 hfl hl ha hb =>
      rw [enough_call _ _ _ _ _ h1 h2] at hf ⊢
      rw [hfl] at hf
      rw [lookup_append_some' hfl]
      have hka : ∀ a ∈ as, ∃ ka, HasKind fns Γ a ka := by
        intro a hmem
        obtain ⟨j, haj⟩ := List.mem_iff_getElem?.mp hmem
        have : j < ks.length := by have := (List.getElem?_eq_some_iff.mp haj).1; omega
        exact ⟨_, ha j a ks[j] haj (List.getElem?_eq_getElem _)⟩
      have hargs : as.map (evalExpr (fns ++ more) m vs) = as.map (evalExpr fns m vs) := by
        apply List.map_congr_left
        intro a hmem
        obtain ⟨ka, hka⟩ := hka a hmem
        exact eval_append' fns more m _ _ _ _ hka
      refine ⟨fun a hmem => ?_, ?_⟩
      · obtain ⟨ka, hka⟩ := hka a hmem
        exact ih _ _ _ _ hka (hf.1 a hmem)
      · dsimp only
        rw [hargs]
        exact ih _ _ _ _ hb hf.2

end Haus.RuleLang
