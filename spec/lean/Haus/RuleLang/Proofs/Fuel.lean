import Haus.RuleLang.Proofs.Intervals

/-!
# Fuel: once enough, more changes nothing

`evalExpr` takes fuel. `Enough fns n env e` says that evaluating `e` with
fuel `n` never reaches the `0` case (the nodes it evaluates, the branch of
an `if` it takes, the bodies of the functions it calls).
`evalExpr_stable`: then any larger fuel gives the same value. So the
meaning of a condition doesn't depend on the fuel, once it suffices.

That the fuel `load` gives is enough for every condition of a loaded rule
is `ivOf_enough` (`Haus.RuleLang.Proofs.LoadFuel`) and, end to end,
`load_intsFit` (`Haus.RuleLang.Proofs.IntsFit`).
-/

namespace Haus.RuleLang
open Haus

/-- Evaluating `e` with fuel `n` never runs out. -/
def Enough (fns : Fns) : Nat → List (String × Val) → Expr → Prop
  | 0, _, _ => False
  | n + 1, env, e =>
    match e with
    | .num _ | .str _ | .var _ | .dflt _ _ => True
    | .paren a | .neg a | .not a | .set a _ => Enough fns n env a
    | .bin _ a b | .cmp _ a b | .and a b | .or a b => Enough fns n env a ∧ Enough fns n env b
    | .range a b c => Enough fns n env a ∧ Enough fns n env b ∧ Enough fns n env c
    | .ite c a b =>
      Enough fns n env c ∧ (if (evalExpr fns n env c).isTrue then Enough fns n env a else Enough fns n env b)
    | .call "has" [.var _] => True
    | .call "len" [a] => Enough fns n env a
    | .call f as =>
      (∀ a ∈ as, Enough fns n env a) ∧
      match fns.lookup f with
      | some (ps, body) => Enough fns n (ps.zip (as.map (evalExpr fns n env))) body
      | none => True

theorem enough_call (fns : Fns) (n : Nat) (env : List (String × Val)) (f : String) (as : List Expr)
    (h1 : f ≠ "has") (h2 : f ≠ "len") :
    Enough fns (n + 1) env (.call f as) ↔
      (∀ a ∈ as, Enough fns n env a) ∧
      match fns.lookup f with
      | some (ps, body) => Enough fns n (ps.zip (as.map (evalExpr fns n env))) body
      | none => True := by
  simp only [Enough]
  split <;> simp_all <;> rfl

theorem enough_has_other (fns : Fns) (n : Nat) (env : List (String × Val)) (as : List Expr)
    (h : ∀ x, as ≠ [.var x]) :
    Enough fns (n + 1) env (.call "has" as) ↔
      (∀ a ∈ as, Enough fns n env a) ∧
      match fns.lookup "has" with
      | some (ps, body) => Enough fns n (ps.zip (as.map (evalExpr fns n env))) body
      | none => True := by
  simp only [Enough]
  split <;> simp_all <;> rfl

theorem eval_has_other (fns : Fns) (n : Nat) (env : List (String × Val)) (as : List Expr)
    (h : ∀ x, as ≠ [.var x]) :
    evalExpr fns (n + 1) env (.call "has" as) =
      match fns.lookup "has" with
      | some (ps, body) => evalExpr fns n (ps.zip (as.map (evalExpr fns n env))) body
      | none => .other := by
  simp only [evalExpr]
  split <;> simp_all <;> rfl

theorem enough_len_other (fns : Fns) (n : Nat) (env : List (String × Val)) (as : List Expr)
    (h : ∀ a, as ≠ [a]) :
    Enough fns (n + 1) env (.call "len" as) ↔
      (∀ a ∈ as, Enough fns n env a) ∧
      match fns.lookup "len" with
      | some (ps, body) => Enough fns n (ps.zip (as.map (evalExpr fns n env))) body
      | none => True := by
  simp only [Enough]
  split <;> simp_all <;> rfl

theorem eval_len_other (fns : Fns) (n : Nat) (env : List (String × Val)) (as : List Expr)
    (h : ∀ a, as ≠ [a]) :
    evalExpr fns (n + 1) env (.call "len" as) =
      match fns.lookup "len" with
      | some (ps, body) => evalExpr fns n (ps.zip (as.map (evalExpr fns n env))) body
      | none => .other := by
  simp only [evalExpr]
  split <;> simp_all <;> rfl

/-- A call, its arguments evaluated with enough fuel: more fuel changes nothing. -/
theorem call_stable (fns : Fns) (k k' : Nat) (env : List (String × Val)) (f : String) (as : List Expr)
    (ih : ∀ env e, Enough fns k env e → evalExpr fns k' env e = evalExpr fns k env e)
    (hE : (∀ a ∈ as, Enough fns k env a) ∧
      match fns.lookup f with
      | some (ps, body) => Enough fns k (ps.zip (as.map (evalExpr fns k env))) body
      | none => True) :
    (match fns.lookup f with
      | some (ps, body) => evalExpr fns k' (ps.zip (as.map (evalExpr fns k' env))) body
      | none => Val.other) =
    (match fns.lookup f with
      | some (ps, body) => evalExpr fns k (ps.zip (as.map (evalExpr fns k env))) body
      | none => Val.other) := by
  have hargs : as.map (evalExpr fns k' env) = as.map (evalExpr fns k env) :=
    List.map_congr_left fun a ha => ih env a (hE.1 a ha)
  obtain ⟨_, hb⟩ := hE
  split
  · next ps body hf =>
    rw [hf] at hb
    rw [hargs]
    exact ih _ _ hb
  · rfl

/--
**More fuel changes nothing.** If evaluating `e` with fuel `n` never runs
out, every larger fuel gives the same value.
-/
theorem evalExpr_stable (fns : Fns) :
    ∀ (n n' : Nat) (env : List (String × Val)) (e : Expr), Enough fns n env e → n ≤ n' →
      evalExpr fns n' env e = evalExpr fns n env e
  | 0, _, _, _, h, _ => h.elim
  | k + 1, 0, _, _, _, hle => absurd hle (by omega)
  | k + 1, k' + 1, env, e, hE, hle => by
    have ih : ∀ env e, Enough fns k env e → evalExpr fns k' env e = evalExpr fns k env e :=
      fun env e h => evalExpr_stable fns k k' env e h (by omega)
    match e with
    | .num _ | .str _ | .var _ | .dflt _ _ => rfl
    | .paren a => exact ih env a hE
    | .neg a => simp only [evalExpr]; rw [ih env a hE]
    | .not a => simp only [evalExpr]; rw [ih env a hE]
    | .set a _ => simp only [evalExpr]; rw [ih env a hE]
    | .bin _ a b => simp only [evalExpr]; rw [ih env a hE.1, ih env b hE.2]
    | .cmp _ a b => simp only [evalExpr]; rw [ih env a hE.1, ih env b hE.2]
    | .and a b => simp only [evalExpr]; rw [ih env a hE.1, ih env b hE.2]
    | .or a b => simp only [evalExpr]; rw [ih env a hE.1, ih env b hE.2]
    | .range a b c => simp only [evalExpr]; rw [ih env a hE.1, ih env b hE.2.1, ih env c hE.2.2]
    | .ite c a b =>
      obtain ⟨hc, hab⟩ := hE
      simp only [evalExpr]
      rw [ih env c hc]
      split
      · next h => simp only [h, ite_true] at hab; exact ih env a hab
      · next h => simp only [h, Bool.false_eq_true, ite_false] at hab; exact ih env b hab
    | .call f as =>
      by_cases h1 : f = "has"
      · subst h1
        by_cases hv : ∃ x, as = [.var x]
        · obtain ⟨x, rfl⟩ := hv; rfl
        · have hv' : ∀ x, as ≠ [.var x] := fun x h => hv ⟨x, h⟩
          rw [eval_has_other fns k' env as hv', eval_has_other fns k env as hv']
          exact call_stable fns k k' env "has" as ih ((enough_has_other fns k env as hv').mp hE)
      by_cases h2 : f = "len"
      · subst h2
        by_cases ha : ∃ a, as = [a]
        · obtain ⟨a, rfl⟩ := ha
          rw [eval_len, eval_len, ih env a hE]
        · have ha' : ∀ a, as ≠ [a] := fun a h => ha ⟨a, h⟩
          rw [eval_len_other fns k' env as ha', eval_len_other fns k env as ha']
          exact call_stable fns k k' env "len" as ih ((enough_len_other fns k env as ha').mp hE)
      rw [eval_call fns k' env f as h1 h2, eval_call fns k env f as h1 h2]
      exact call_stable fns k k' env f as ih ((enough_call fns k env f as h1 h2).mp hE)

end Haus.RuleLang
