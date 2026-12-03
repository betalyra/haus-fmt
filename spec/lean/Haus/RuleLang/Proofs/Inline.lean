import Haus.RuleLang.Proofs.EndToEnd
import Haus.RuleLang.Proofs.Fuel

/-!
# Inlining (rules.md §6.4, "as if inlined")

`evalExpr` evaluates a call by evaluating its arguments and then the body
with the parameters bound to their values. rules.md checks every call "as
if the body were written there with each parameter replaced by its
argument". `eval_inline`: the two agree: with fuel enough for the call, the
body with each parameter replaced by its argument (`Expr.subst`) evaluates,
at any fuel from twice the call's on, to the call's value. Every function
of a loaded file has a body this applies to (`load_inlinable`).
-/

namespace Haus.RuleLang
open Haus

/-- `e` with each name of `σ` replaced by its expression. -/
def Expr.subst (σ : List (String × Expr)) : Expr → Expr
  | .var x => (σ.lookup x).getD (.var x)
  | .num n => .num n
  | .str s => .str s
  | .dflt x d => .dflt x d
  | .paren a => .paren (a.subst σ)
  | .neg a => .neg (a.subst σ)
  | .not a => .not (a.subst σ)
  | .set a ls => .set (a.subst σ) ls
  | .bin op a b => .bin op (a.subst σ) (b.subst σ)
  | .cmp op a b => .cmp op (a.subst σ) (b.subst σ)
  | .and a b => .and (a.subst σ) (b.subst σ)
  | .or a b => .or (a.subst σ) (b.subst σ)
  | .range a b c => .range (a.subst σ) (b.subst σ) (c.subst σ)
  | .ite c a b => .ite (c.subst σ) (a.subst σ) (b.subst σ)
  | .call f as => .call f (as.attach.map fun ⟨a, _⟩ => a.subst σ)
termination_by e => sizeOf e
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

theorem subst_call (σ : List (String × Expr)) (f : String) (as : List Expr) :
    (Expr.call f as).subst σ = .call f (as.map (·.subst σ)) := by
  rw [Expr.subst]; simp

theorem inlinable_call {ps : List String} {f : String} {as : List Expr} (h : (Expr.call f as).Inlinable ps) :
    f ≠ "has" ∧ ∀ a ∈ as, a.Inlinable ps := by
  rw [Expr.Inlinable] at h; exact ⟨h.1, fun a ha => h.2 a ha⟩

theorem lookup_zip_map {β : Type} (g : Expr → β) : ∀ (ps : List String) (as : List Expr) (x : String),
    (ps.zip (as.map g)).lookup x = ((ps.zip as).lookup x).map g
  | [], _, _ => rfl
  | _ :: _, [], _ => rfl
  | p :: ps, a :: as, x => by
    simp only [List.map_cons, List.zip_cons_cons, List.lookup_cons]
    split
    · rfl
    · exact lookup_zip_map g ps as x

theorem lookup_zip_mem : ∀ (ps : List String) (as : List Expr) (x : String), as.length = ps.length → x ∈ ps →
    ∃ a ∈ as, (ps.zip as).lookup x = some a
  | [], _, _, _, hx => by cases hx
  | _ :: _, [], _, hl, _ => by simp at hl
  | p :: ps, a :: as, x, hl, hx => by
    simp only [List.zip_cons_cons, List.lookup_cons]
    split
    · exact ⟨a, List.mem_cons_self, rfl⟩
    · next hne =>
      have hx' : x ∈ ps := by
        rcases List.mem_cons.mp hx with rfl | hx
        · simp at hne
        · exact hx
      obtain ⟨b, hb, h⟩ := lookup_zip_mem ps as x (by simpa using hl) hx'
      exact ⟨b, List.mem_cons_of_mem _ hb, h⟩

/--
**Substituting the arguments**: a body that names only its parameters,
evaluated with fuel `k` that suffices and the parameters bound to the
arguments' values, has the value of the body with each parameter replaced
by its argument, at every fuel from `k + n` on (`n` the arguments' fuel).
-/
theorem eval_subst (fns : Fns) (env : List (String × Val)) (ps : List String) (as : List Expr) (n : Nat)
    (hlen : as.length = ps.length) (hargs : ∀ a ∈ as, Enough fns n env a) :
    ∀ (k : Nat) (b : Expr), b.Inlinable ps → Enough fns k (ps.zip (as.map (evalExpr fns n env))) b →
      ∀ m, k + n ≤ m → evalExpr fns m env (b.subst (ps.zip as)) =
        evalExpr fns k (ps.zip (as.map (evalExpr fns n env))) b
  | 0, _, _, h, _, _ => h.elim
  | k + 1, b, hb, hE, m, hm => by
    obtain ⟨m', rfl⟩ : ∃ m', m = m' + 1 := ⟨m - 1, by omega⟩
    have ih : ∀ e, e.Inlinable ps → Enough fns k (ps.zip (as.map (evalExpr fns n env))) e →
        evalExpr fns m' env (e.subst (ps.zip as)) = evalExpr fns k (ps.zip (as.map (evalExpr fns n env))) e :=
      fun e he hEe => eval_subst fns env ps as n hlen hargs k e he hEe m' (by omega)
    match b with
    | .num _ => rw [Expr.subst]; rfl
    | .str _ => rw [Expr.subst]; rfl
    | .var x =>
      have hx : x ∈ ps := by rw [Expr.Inlinable] at hb; exact hb
      obtain ⟨a, ha, hl⟩ := lookup_zip_mem ps as x hlen hx
      rw [Expr.subst, hl, Option.getD_some, evalExpr_stable fns n (m' + 1) env a (hargs a ha) (by omega)]
      simp only [evalExpr, lookup_zip_map, hl, Option.map_some, Option.getD_some]
    | .dflt _ _ => rw [Expr.Inlinable] at hb; exact hb.elim
    | .paren a => rw [Expr.subst]; rw [Expr.Inlinable] at hb; exact ih a hb hE
    | .neg a => rw [Expr.subst]; rw [Expr.Inlinable] at hb; simp only [evalExpr]; rw [ih a hb hE]
    | .not a => rw [Expr.subst]; rw [Expr.Inlinable] at hb; simp only [evalExpr]; rw [ih a hb hE]
    | .set a _ => rw [Expr.subst]; rw [Expr.Inlinable] at hb; simp only [evalExpr]; rw [ih a hb hE]
    | .bin _ a b =>
      rw [Expr.subst]; rw [Expr.Inlinable] at hb; simp only [evalExpr]; rw [ih a hb.1 hE.1, ih b hb.2 hE.2]
    | .cmp _ a b =>
      rw [Expr.subst]; rw [Expr.Inlinable] at hb; simp only [evalExpr]; rw [ih a hb.1 hE.1, ih b hb.2 hE.2]
    | .and a b =>
      rw [Expr.subst]; rw [Expr.Inlinable] at hb; simp only [evalExpr]; rw [ih a hb.1 hE.1, ih b hb.2 hE.2]
    | .or a b =>
      rw [Expr.subst]; rw [Expr.Inlinable] at hb; simp only [evalExpr]; rw [ih a hb.1 hE.1, ih b hb.2 hE.2]
    | .range a b c =>
      rw [Expr.subst]; rw [Expr.Inlinable] at hb; simp only [evalExpr]
      rw [ih a hb.1 hE.1, ih b hb.2.1 hE.2.1, ih c hb.2.2 hE.2.2]
    | .ite c a b =>
      rw [Expr.subst]; rw [Expr.Inlinable] at hb
      obtain ⟨hc, hab⟩ := hE
      simp only [evalExpr]
      rw [ih c hb.1 hc]
      split
      · next h => simp only [h, ite_true] at hab; exact ih a hb.2.1 hab
      · next h => simp only [h, Bool.false_eq_true, ite_false] at hab; exact ih b hb.2.2 hab
    | .call f bs =>
      obtain ⟨h1, hbs⟩ := inlinable_call hb
      rw [subst_call]
      have hargs' : ∀ (h : ∀ a ∈ bs, Enough fns k (ps.zip (as.map (evalExpr fns n env))) a),
          (bs.map (·.subst (ps.zip as))).map (evalExpr fns m' env) =
            bs.map (evalExpr fns k (ps.zip (as.map (evalExpr fns n env)))) := fun h => by
        rw [List.map_map]; exact List.map_congr_left fun a ha => ih a (hbs a ha) (h a ha)
      by_cases h2 : f = "len"
      · subst h2
        by_cases ha : ∃ a, bs = [a]
        · obtain ⟨a, rfl⟩ := ha
          simp only [List.map_cons, List.map_nil]
          rw [eval_len, eval_len, ih a (hbs a List.mem_cons_self) hE]
        · have ha' : ∀ a, bs ≠ [a] := fun a h => ha ⟨a, h⟩
          have ha'' : ∀ a, bs.map (·.subst (ps.zip as)) ≠ [a] := fun a h => by
            cases bs with
            | nil => simp at h
            | cons b bs' => cases bs' with
              | nil => exact ha' b rfl
              | cons _ _ => simp at h
          have hE' := (enough_len_other fns k _ bs ha').mp hE
          rw [eval_len_other fns m' env _ ha'', eval_len_other fns k _ bs ha', hargs' hE'.1]
          split
          · next qs gb hf => rw [hf] at hE'; exact evalExpr_stable fns k m' _ gb hE'.2 (by omega)
          · rfl
      · have hE' := (enough_call fns k _ f bs h1 h2).mp hE
        rw [eval_call fns m' env f _ h1 h2, eval_call fns k _ f bs h1 h2, hargs' hE'.1]
        split
        · next qs gb hf => rw [hf] at hE'; exact evalExpr_stable fns k m' _ gb hE'.2 (by omega)
        · rfl

/--
**Inlining preserves meaning.** A call to a function whose body names only
its parameters (with as many arguments as parameters) has, with fuel `n + 1`
enough for it, the value of the body with each parameter replaced by its
argument, evaluated in the call's place with any fuel from `2n` on: a call
means what rules.md §6.4's "as if inlined" says.
-/
theorem eval_inline (fns : Fns) (env : List (String × Val)) {f : String} {ps : List String} {body : Expr}
    {as : List Expr} (hf : fns.lookup f = some (ps, body)) (h1 : f ≠ "has") (h2 : f ≠ "len")
    (hb : body.Inlinable ps) (hlen : as.length = ps.length) (n : Nat) (hE : Enough fns (n + 1) env (.call f as)) :
    ∀ m, 2 * n ≤ m → evalExpr fns m env (body.subst (ps.zip as)) = evalExpr fns (n + 1) env (.call f as) := by
  intro m hm
  have hE' := (enough_call fns n env f as h1 h2).mp hE
  rw [hf] at hE'
  rw [eval_call fns n env f as h1 h2, hf]
  exact eval_subst fns env ps as n hlen hE'.1 n body hb hE'.2 m (by omega)

/-- **Every function of a loaded file can be inlined**: its body names only its parameters, with no `??` or `has`. -/
theorem load_inlinable {input : Text} {R : Rules} (h : load input = .ok R) :
    ∀ f ps body, R.fns.lookup f = some (ps, body) → body.Inlinable ps := by
  obtain ⟨_, env, _, _, hfns, henv, _, _⟩ := load_spec h
  intro f ps body hl
  rw [hfns] at hl
  obtain ⟨F, hF, rfl, rfl⟩ := (mem_fns.mp (mem_of_lookup hl))
  exact henv.ok _ hF
