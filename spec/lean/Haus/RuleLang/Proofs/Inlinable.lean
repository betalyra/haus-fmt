import Haus.RuleLang.Proofs.Intervals

/-!
# Function bodies, as step 3 leaves them

A function body names only its parameters, and has no `??` and no `has(…)`
(rules.md §6.4; `scopeFn`). `Expr.Inlinable ps` states it; it is what
inlining a call needs (`Haus.RuleLang.Proofs.Inline`).
-/

namespace Haus.RuleLang
open Haus

/-- Every name of `e` is one of `ps`, and `e` has no `??` and no `has(…)`. -/
def Expr.Inlinable (ps : List String) : Expr → Prop
  | .var x => x ∈ ps
  | .num _ | .str _ => True
  | .dflt _ _ => False
  | .paren a | .neg a | .not a | .set a _ => a.Inlinable ps
  | .bin _ a b | .cmp _ a b | .and a b | .or a b => a.Inlinable ps ∧ b.Inlinable ps
  | .range a b c | .ite a b c => a.Inlinable ps ∧ b.Inlinable ps ∧ c.Inlinable ps
  | .call f as => f ≠ "has" ∧ ∀ a (_ : a ∈ as), a.Inlinable ps
termination_by e => sizeOf e
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

theorem bind_unit_ok {m : Load Unit} {f : Unit → Load Unit} {u : Unit} (h : (m >>= f) = .ok u) :
    m = .ok () ∧ f () = .ok u := by
  obtain ⟨v, h1, h2⟩ := bind_ok h
  cases v; exact ⟨h1, h2⟩

/-- **Step 3 leaves function bodies inlinable.** -/
theorem scopeFn_inlinable (env : Env) (ps : List String) : ∀ (e : Expr), scopeFn env ps e = .ok () → e.Inlinable ps
  | .num _, _ => by rw [Expr.Inlinable]; trivial
  | .str _, _ => by rw [Expr.Inlinable]; trivial
  | .var x, h => by
    rw [scopeFn] at h; rw [Expr.Inlinable]
    unfold check at h; split at h
    · next hx => simpa using hx
    · cases h
  | .dflt _ _, h => by rw [scopeFn] at h; cases h
  | .paren a, h | .neg a, h | .not a, h | .set a _, h => by
    rw [scopeFn] at h; rw [Expr.Inlinable]; exact scopeFn_inlinable env ps a h
  | .bin op a b, h => by
    have key : scopeFn env ps a = .ok () ∧ scopeFn env ps b = .ok () := by
      rw [scopeFn.eq_def] at h
      simp only at h
      obtain ⟨h1, h⟩ := bind_unit_ok h
      exact ⟨h1, (bind_unit_ok h).1⟩
    rw [Expr.Inlinable]
    exact ⟨scopeFn_inlinable env ps a key.1, scopeFn_inlinable env ps b key.2⟩
  | .cmp _ a b, h | .and a b, h | .or a b, h => by
    rw [scopeFn] at h; rw [Expr.Inlinable]
    obtain ⟨h1, h2⟩ := bind_unit_ok h
    exact ⟨scopeFn_inlinable env ps a h1, scopeFn_inlinable env ps b h2⟩
  | .range a b c, h | .ite a b c, h => by
    rw [scopeFn] at h; rw [Expr.Inlinable]
    obtain ⟨h1, h⟩ := bind_unit_ok h
    obtain ⟨h2, h3⟩ := bind_unit_ok h
    exact ⟨scopeFn_inlinable env ps a h1, scopeFn_inlinable env ps b h2, scopeFn_inlinable env ps c h3⟩
  | .call f as, h => by
    by_cases hf : f = "has"
    · subst hf; rw [scopeFn] at h; cases h
    · rw [scopeFn.eq_def] at h
      simp only at h
      rw [Expr.Inlinable]
      have hall : as.attach.forM (fun x => match x with | ⟨a, _⟩ => scopeFn env ps a) = .ok () := by
        split at h
        · exact (bind_unit_ok h).2
        · split at h
          · exact (bind_unit_ok h).2
          · obtain ⟨h1, _⟩ := bind_unit_ok h; cases h1
      refine ⟨hf, fun a ha => ?_⟩
      have := forM_ok' _ _ hall ⟨a, ha⟩ (List.mem_attach _ _)
      exact scopeFn_inlinable env ps a this
termination_by e => sizeOf e
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega
where
  forM_ok' {α : Type} (f : α → Load Unit) : ∀ (l : List α), l.forM f = .ok () → ∀ x ∈ l, f x = .ok ()
    | [], _, _, hx => by cases hx
    | a :: l, h, x, hx => by
      simp only [List.forM_eq_forM, List.forM_cons] at h
      obtain ⟨h1, h2⟩ := bind_unit_ok h
      rcases List.mem_cons.mp hx with rfl | hx
      · exact h1
      · exact forM_ok' f l h2 x hx

/-- A loaded function's body is inlinable. -/
theorem loadFn_inlinable {env : Env} {ps : List String} {body : Expr} {F : FnEntry} (h : loadFn env ps body = .ok F) :
    F.body.Inlinable F.params := by
  unfold loadFn at h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨u, h1, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  cases u; cases h
  exact scopeFn_inlinable env ps body h1

end Haus.RuleLang
