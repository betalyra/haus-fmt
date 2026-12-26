import Haus.Compiled.Proofs.Cost

/-!
# Checking a value stays within the budget (core §15, §9 item 8; rules.md §7.4, §7.5)

`decode` pays from what the values and characters it meets bring in: 101
steps for each value, 65 for each character. `Safe c x P g` says that `x`,
given `c` steps to spend, ends without the meter's word and leaves `g` more
than it found.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang Haus.Schema

/-! ## Spending and earning -/

/--
`x` never ends with `step-budget` when at least `c` steps are left, and has
never taken more than the bound; what it gives is as `P` says, and it leaves
at least `g` steps, beside those of the `c` that it didn't need.
-/
def Safe {α : Type} (c : Nat) (x : DM α) (P : α → Prop) (g : α → Nat) : Prop :=
  ∀ m : Met, m.steps + c ≤ m.bound → match x m with
    | .ok a m' => P a ∧ m'.steps + m.bound + g a ≤ m'.bound + m.steps + c
    | .error e m' => e.code ≠ .stepBudget ∧ m'.steps ≤ m'.bound

section
variable {α β : Type}

theorem Safe.mono {c c' : Nat} {x : DM α} {P P' : α → Prop} {g g' : α → Nat} (h : Safe c x P g) (hc : c ≤ c')
    (hg : ∀ a, P a → P' a ∧ g' a + c ≤ g a + c') : Safe c' x P' g' := by
  intro m hm
  have := h m (by omega)
  cases hx : x m with
  | error e m' => rw [hx] at this; exact this
  | ok a m' =>
    rw [hx] at this
    obtain ⟨h1, h2⟩ := this
    obtain ⟨h3, h4⟩ := hg a h1
    exact ⟨h3, by omega⟩

theorem Safe.pure (a : α) : Safe 0 (Pure.pure a : DM α) (· = a) (fun _ => 0) := by
  intro m _
  exact ⟨rfl, by dsimp only; omega⟩

theorem Safe.ret {a : α} {c : Nat} {P : α → Prop} {g : α → Nat} (hP : P a) (h : g a ≤ c) : Safe c (Pure.pure a : DM α) P g :=
  (Safe.pure a).mono (Nat.zero_le _) fun b hb => by subst hb; exact ⟨hP, by omega⟩

theorem Safe.throw {e : DErr} (h : e.code ≠ .stepBudget) (c : Nat) (P : α → Prop) (g : α → Nat) : Safe c (throw e : DM α) P g :=
  fun m hm => ⟨h, show m.steps ≤ m.bound by omega⟩

theorem Safe.reject {code : Code} {reason : String} (h : code ≠ .stepBudget) (c : Nat) (P : α → Prop) (g : α → Nat) :
    Safe c (Compiled.reject code reason : DM α) P g := fun m hm => ⟨h, show m.steps ≤ m.bound by omega⟩

theorem Safe.meet (v c : Nat) : Safe 0 (Compiled.meet v c) (fun _ => True) (fun _ => 100 * v + 64 * c) := by
  intro m hm
  simp only [Compiled.meet, Compiled.spend, bind, EStateM.bind, modify, modifyGet, MonadStateOf.modifyGet, EStateM.modifyGet, get, getThe, MonadStateOf.get,
    EStateM.get, set]
  rw [ite_eq_right (by simp only [Met.bound] at hm ⊢; omega)]
  refine ⟨trivial, ?_⟩
  simp only [Met.bound] at hm ⊢; omega

theorem Safe.spend (n : Nat) : Safe n (Compiled.spend n) (fun _ => True) (fun _ => 0) := by
  intro m hm
  rw [Gives.spend n m hm]
  refine ⟨trivial, ?_⟩
  simp only [Met.bound] at hm ⊢; omega

theorem Safe.gives {x : DM α} {a : α} {n c : Nat} (h : Gives x a n) (hn : n ≤ c) : Safe c x (· = a) (fun _ => 0) := by
  intro m hm
  rw [h m (by omega)]
  refine ⟨rfl, ?_⟩
  simp only [Met.bound] at hm ⊢; omega

theorem Safe.bind {c c' : Nat} {x : DM α} {f : α → DM β} {P : α → Prop} {Q : β → Prop} {g : α → Nat} {h : β → Nat} (hx : Safe c x P g)
    (hf : ∀ a, P a → Safe (g a + c') (f a) Q h) : Safe (c + c') (x >>= f) Q h := by
  intro m hm
  have h1 := hx m (by omega)
  simp only [Bind.bind, EStateM.bind]
  cases he : x m with
  | error e m1 => rw [he] at h1; exact h1
  | ok a m1 =>
    rw [he] at h1
    obtain ⟨hp, h1⟩ := h1
    have h2 := hf a hp m1 (by omega)
    dsimp only
    cases he2 : f a m1 with
    | error e m2 => rw [he2] at h2; exact h2
    | ok b m2 =>
      rw [he2] at h2
      obtain ⟨hq, h2⟩ := h2
      exact ⟨hq, by omega⟩

/-- `Safe.bind` for something that needs no steps of its own. -/
theorem Safe.andThen {c : Nat} {x : DM α} {f : α → DM β} {P : α → Prop} {Q : β → Prop} {g : α → Nat} {h : β → Nat} (hx : Safe 0 x P g)
    (hf : ∀ a, P a → Safe (g a + c) (f a) Q h) : Safe c (x >>= f) Q h := by
  have := hx.bind (c' := c) hf
  rwa [Nat.zero_add] at this

theorem Safe.under {c : Nat} {x : DM α} {P : α → Prop} {g : α → Nat} (s : Haus.Schema.Seg) (h : Safe c x P g) : Safe c (Compiled.under s x) P g := by
  intro m hm
  have := h m hm
  unfold Compiled.under
  cases hx : x m with
  | error e m' => rw [hx] at this; exact this
  | ok a m' => rw [hx] at this; exact this

end

/-! ## What the rules around a value read of it -/

mutual
/-- `w` for each character of the part of a value at each path: what the rules of the types around it read of it. -/
def demand (w : List Nat → Nat) : Typed → Nat
  | .case _ ys => demandList w 0 ys
  | .uuid s => w [0] * s.length
  | .str s => w [] * typedChars (.str s)
  | .int n => w [] * typedChars (.int n)
  | .decimal l => w [] * typedChars (.decimal l)
  | _ => 0
/-- The same for arguments from the `i`-th on. -/
def demandList (w : List Nat → Nat) : Nat → List Typed → Nat
  | _, [] => 0
  | i, y :: ys => demand (fun p => w (i :: p)) y + demandList w (i + 1) ys
end

mutual
theorem demand_add (w w' : List Nat → Nat) : ∀ x, demand (fun p => w p + w' p) x = demand w x + demand w' x
  | .case _ ys => by simp only [demand]; exact demandList_add w w' 0 ys
  | .uuid s => by simp only [demand, Nat.add_mul]
  | .str s | .int s | .decimal s => by simp only [demand, Nat.add_mul]
  | .float _ _ | .bytes _ | .time _ _ | .any _ | .secret _ | .arr _ | .map _ | .record _ | .unknown _ _ => by simp only [demand]
theorem demandList_add (w w' : List Nat → Nat) : ∀ (i : Nat) (ys : List Typed), demandList (fun p => w p + w' p) i ys = demandList w i ys + demandList w' i ys
  | _, [] => by simp only [demandList]
  | i, y :: ys => by
    simp only [demandList]
    rw [demand_add (fun p => w (i :: p)) (fun p => w' (i :: p)) y, demandList_add w w' (i + 1) ys]; omega
end

mutual
theorem demand_zero {w : List Nat → Nat} (h : ∀ p, w p = 0) : ∀ x, demand w x = 0
  | .case _ ys => by simp only [demand]; exact demandList_zero (fun i p => h _) 0 ys
  | .uuid s => by simp only [demand, h, Nat.zero_mul]
  | .str s | .int s | .decimal s => by simp only [demand, h, Nat.zero_mul]
  | .float _ _ | .bytes _ | .time _ _ | .any _ | .secret _ | .arr _ | .map _ | .record _ | .unknown _ _ => by simp only [demand]
theorem demandList_zero {w : List Nat → Nat} (h : ∀ i p, w (i :: p) = 0) : ∀ (i : Nat) (ys : List Typed), demandList w i ys = 0
  | _, [] => by simp only [demandList]
  | i, y :: ys => by
    simp only [demandList]
    rw [demand_zero (h i) y, demandList_zero h (i + 1) ys]
end

theorem typedChars_default : typedChars default = 0 := by decide

theorem typedAt_default : ∀ p, typedChars (typedAt default p) = 0 := by
  intro p
  induction p with
  | nil => exact typedChars_default
  | cons i p ih => exact ih

/-- What is read at one path is part of the demand. -/
theorem demand_at : ∀ (p : List Nat) (x : Typed) (w : List Nat → Nat), w p * typedChars (typedAt x p) ≤ demand w x := by
  intro p
  induction p with
  | nil =>
    intro x w
    cases x <;> simp only [typedAt, demand] <;> first | exact Nat.le_refl _ | (rw [show typedChars _ = 0 from rfl]; exact Nat.zero_le _)
  | cons i p ih =>
    intro x w
    have hd : w (i :: p) * typedChars (typedAt default p) ≤ demand w x := by rw [typedAt_default]; exact Nat.zero_le _
    cases x with
    | case tag ys =>
      have key : ∀ (ys : List Typed) (k i : Nat), w ((k + i) :: p) * typedChars (typedAt (ys.toArray.getD i default) p) ≤ demandList w k ys := by
        intro ys
        induction ys with
        | nil => intro k i; rw [show (([] : List Typed).toArray.getD i default) = default by simp, typedAt_default]; exact Nat.zero_le _
        | cons y ys ihl =>
          intro k i
          simp only [demandList]
          cases i with
          | zero => exact Nat.le_trans (ih y fun p => w (k :: p)) (Nat.le_add_right _ _)
          | succ i =>
            have := ihl (k + 1) i
            rw [show k + 1 + i = k + (i + 1) by omega] at this
            refine Nat.le_trans ?_ (Nat.le_trans this (Nat.le_add_left _ _))
            simp
      have := key ys 0 i
      rw [Nat.zero_add] at this
      simpa only [typedAt, demand] using this
    | uuid s =>
      cases i with
      | succ i => simpa [typedAt] using hd
      | zero =>
        cases p with
        | nil => simp only [demand]; exact Nat.le_refl _
        | cons j q =>
          have : typedAt (.uuid s) (0 :: j :: q) = typedAt default q := rfl
          rw [this, typedAt_default]; exact Nat.zero_le _
    | _ => exact hd

theorem demandList_at (w : List Nat → Nat) : ∀ (xs : List Typed) (p : List Nat), p ≠ [] → w p * charsAt xs p ≤ demandList w 0 xs := by
  intro xs p hp
  cases p with
  | nil => exact absurd rfl hp
  | cons i p => have := demand_at (i :: p) (.case "" xs) w; simp only [demand] at this; exact this

/-- The steps for each character that a rule's clause for `tag` takes at a path. -/
def TRule.stepsAt (r : TRule) (tag : String) (path : List Nat) : Nat :=
  ((r.args.toList.filter fun a => a.tag == tag && a.path == path).map (·.steps)).sum

/-- What a rule reads is what it demands of the arguments. -/
theorem TRule.reads_le (r : TRule) (tag : String) (xs : List Typed) (h : ∀ a ∈ r.args, a.path ≠ []) : r.reads tag xs ≤ demandList (r.stepsAt tag) 0 xs := by
  unfold TRule.reads TRule.stepsAt
  have hl : ∀ a ∈ r.args.toList, a.path ≠ [] := fun a ha => h a (Array.mem_toList_iff.mp ha)
  generalize r.args.toList = l at hl
  induction l with
  | nil => exact Nat.zero_le _
  | cons a l ih =>
    have ih := ih fun b hb => hl b (List.mem_cons_of_mem _ hb)
    by_cases ht : (a.tag == tag) = true
    · rw [List.filter_cons_of_pos (by exact ht), List.map_cons, List.sum_cons]
      have e : (fun path => (((a :: l).filter fun a => a.tag == tag && a.path == path).map (·.steps)).sum) =
          fun path => (if a.path == path then a.steps else 0) + ((l.filter fun a => a.tag == tag && a.path == path).map (·.steps)).sum := by
        funext path
        rw [List.filter_cons, ht, Bool.true_and]
        split <;> simp
      rw [e, demandList_add]
      refine Nat.add_le_add ?_ ih
      have := demandList_at (fun path => if a.path == path then a.steps else 0) xs a.path (hl a List.mem_cons_self)
      simpa using this
    · rw [List.filter_cons_of_neg (by simpa using ht)]
      have e : (fun path => (((a :: l).filter fun a => a.tag == tag && a.path == path).map (·.steps)).sum) =
          fun path => ((l.filter fun a => a.tag == tag && a.path == path).map (·.steps)).sum := by
        funext path
        rw [List.filter_cons_of_neg (by simp [show (a.tag == tag) = false by simpa using ht])]
      rw [e]; exact ih

/-! ## The types on the way -/

/--
The types from the node `n` along `path` take `s` steps in all for each
character there: those whose binders lead on (`own`), and `std/uuid`'s
`Uuid` (`uuid`). There is a sum only where a nested binder can lead.
-/
inductive Leads (T : Types) (own : Nat → List Nat → Nat) (uuid : Nat) : Nat → List Nat → Nat → Prop
  | here (n : Nat) : Leads T own uuid n [] 0
  | uuid {n : Nat} : T.nodes[n]! = .prim .uuid → Leads T own uuid n [0] uuid
  | into {n e i s : Nat} {closed : Bool} {ms : Array Member} {cases : Array CCase} {index : Std.HashMap Nat Nat} {path : List Nat} :
      T.nodes[n]! = .named e #[] → T.nodes[T.defs[e]!.root]! = .variant closed ms → T.shapes[T.defs[e]!.root]! = .variant true cases index → cases.size = 1 →
      i < cases[0]!.args.size → Leads T own uuid cases[0]!.args[i]! path s → Leads T own uuid n (i :: path) (own e (i :: path) + s)

/-- What decoding needs of the rules it checks: each keeps to its steps, and those of all rules that read one text are at most 64. -/
structure RulesOk (T : Types) (R : Ruled) (own : Nat → List Nat → Nat) (uuid : Nat) : Prop where
  root : ∀ d r, R.rule d = some r → ∃ closed ms, T.nodes[T.defs[d]!.root]! = .variant closed ms
  cost : ∀ d r, R.rule d = some r → ∀ tag xs, ∃ res n, Gives (r.check tag xs) res n ∧ n ≤ maxCaseOps + maxSteps * tag.length + r.reads tag xs
  args : ∀ d r, R.rule d = some r → (∀ a ∈ r.args, ∃ cc i p s, T.case? d a.tag = some cc ∧ a.path = i :: p ∧ i < cc.args.size ∧
    Leads T own uuid cc.args[i]! p s ∧ a.steps + s ≤ maxSteps)
  once : ∀ d r, R.rule d = some r → ∀ tag, ((r.args.toList.filter (·.tag == tag)).map (·.path)).Nodup
  own : ∀ d r, R.rule d = some r → ∀ a ∈ r.args, a.steps ≤ own d a.path
  time : ∀ n r, R.time n = some r → ∀ x, ∃ res k, Gives (r.check n [.str x]) res k ∧ k ≤ maxCaseOps + maxSteps * n.length + maxSteps * x.length
  uuidRule : ∀ r, R.uuid = some r → ∀ x, ∃ res k, Gives (r.check "Uuid" [.str x]) res k ∧ k ≤ maxCaseOps + maxSteps * "Uuid".length + uuid * x.length
  uuidLe : uuid ≤ maxSteps

/-- What outer rules read of a value of the type at the node `n` keeps, with what the types on the way take, to 64 steps. -/
def Fine (T : Types) (own : Nat → List Nat → Nat) (uuid : Nat) (w : List Nat → Nat) (n : Nat) : Prop :=
  ∀ p, w p ≠ 0 → ∃ s, Leads T own uuid n p s ∧ w p + s ≤ maxSteps

theorem Fine.zero {T : Types} {own : Nat → List Nat → Nat} {uuid : Nat} {w : List Nat → Nat} {n : Nat} (h : ∀ p, w p = 0) : Fine T own uuid w n :=
  fun p hp => absurd (h p) hp

theorem Fine.root {T : Types} {own : Nat → List Nat → Nat} {uuid : Nat} {w : List Nat → Nat} {n : Nat} (h : Fine T own uuid w n) : w [] ≤ maxSteps := by
  by_cases hw : w [] = 0
  · omega
  · obtain ⟨s, _, h⟩ := h [] hw; omega

/-- A place read twice by no rule is read as one of its arguments says. -/
theorem stepsAt_eq {r : TRule} {tag : String} {p : List Nat} (hn : ((r.args.toList.filter (·.tag == tag)).map (·.path)).Nodup) (h : r.stepsAt tag p ≠ 0) :
    ∃ a ∈ r.args, a.tag = tag ∧ a.path = p ∧ r.stepsAt tag p = a.steps := by
  unfold TRule.stepsAt at h ⊢
  have e : (r.args.toList.filter fun a => a.tag == tag && a.path == p) = (r.args.toList.filter (·.tag == tag)).filter (·.path == p) := by
    rw [List.filter_filter]; congr 1; funext a; exact Bool.and_comm _ _
  have hm : ∀ a ∈ r.args.toList.filter (·.tag == tag), a ∈ r.args ∧ a.tag = tag := fun a ha => by
    obtain ⟨h1, h2⟩ := List.mem_filter.mp ha; exact ⟨Array.mem_toList_iff.mp h1, by simpa using h2⟩
  rw [e] at h ⊢
  clear e
  generalize r.args.toList.filter (·.tag == tag) = l at *
  induction l with
  | nil => exact absurd rfl h
  | cons a l ih =>
    rw [List.map_cons, List.nodup_cons] at hn
    by_cases hp : a.path = p
    · have hnil : l.filter (·.path == p) = [] := by
        rw [List.filter_eq_nil_iff]
        intro b hb he
        exact hn.1 (List.mem_map.mpr ⟨b, hb, by rw [hp]; simpa using he⟩)
      obtain ⟨h1, h2⟩ := hm a List.mem_cons_self
      exact ⟨a, h1, h2, hp, by rw [List.filter_cons_of_pos (by simpa using hp), hnil]; simp⟩
    · rw [List.filter_cons_of_neg (by simpa using hp)] at h ⊢
      exact ih hn.2 h fun b hb => hm b (List.mem_cons_of_mem _ hb)

/-! ## Places -/

theorem Types.placeOk_of {T : Types} {F : Array Follow} (h : T.sound F = true) {p : Pos} (hp : T.isAt p = true) : T.placeOk F p = true := by
  unfold Types.sound at h
  rw [Bool.and_eq_true] at h
  unfold Types.isAt at hp
  simp only [Bool.and_eq_true, decide_eq_true_eq] at hp
  obtain ⟨⟨h1, h2⟩, h3⟩ := hp
  have := List.all_eq_true.mp h.1 p.inst (List.mem_range.mpr h1)
  have := List.all_eq_true.mp this (p.node - T.defs[T.insts[p.inst]!.d]!.base) (List.mem_range.mpr (by omega))
  rwa [show T.defs[T.insts[p.inst]!.d]!.base + (p.node - T.defs[T.insts[p.inst]!.d]!.base) = p.node by omega] at this

/-- Where names lead is a place, with no more `Secret`s around it. -/
theorem Types.whnf_ok {T : Types} {F : Array Follow} (h : T.sound F = true) {p : Pos} (hp : T.isAt p = true) :
    T.isAt (T.whnf p) = true ∧ T.secretsAt F (T.whnf p) ≤ T.secretsAt F p := by
  have h1 := Types.placeOk_of h hp
  unfold Types.placeOk at h1
  simp only [Bool.and_eq_true, decide_eq_true_eq] at h1
  obtain ⟨⟨_, h2⟩, _⟩ := h1
  have same : (∀ i, T.nodes[p.node]! ≠ .param i) → (∀ e as, T.nodes[p.node]! ≠ .named e as) → T.whnf p = p := by
    intro h3 h4
    unfold Types.whnf
    cases hn : T.nodes[p.node]! with
    | param i => exact absurd hn (h3 i)
    | named e as => exact absurd hn (h4 e as)
    | _ => simp only [hn]
  cases hn : T.nodes[p.node]! with
  | param i => rw [hn] at h2; simp only [Bool.and_eq_true, decide_eq_true_eq] at h2; exact h2
  | named e as => rw [hn] at h2; simp only [Bool.and_eq_true, decide_eq_true_eq] at h2; exact h2.1
  | _ => rw [same (by rw [hn]; simp) (by rw [hn]; simp)]; exact ⟨hp, Nat.le_refl _⟩

/-- **At most 4 `Secret`s stand directly around a value** (core §14), and the type in them is a place. -/
theorem Types.secrets_ok {T : Types} {F : Array Follow} (h : T.sound F = true) : ∀ (n : Nat) {p : Pos}, T.isAt p = true →
    (T.secrets n p).1 ≤ T.secretsAt F p ∧ T.isAt (T.secrets n p).2 = true ∧ ((T.secrets n p).1 = 0 → n ≠ 0 → (T.secrets n p).2 = T.whnf p) := by
  intro n
  induction n with
  | zero => intro p hp; exact ⟨Nat.zero_le _, hp, fun _ h => absurd rfl h⟩
  | succ n ih =>
    intro p hp
    obtain ⟨h1, h2⟩ := Types.whnf_ok h hp
    unfold Types.secrets
    dsimp only
    split
    · next a ha =>
      have h3 := Types.placeOk_of h h1
      unfold Types.placeOk at h3
      rw [ha] at h3
      simp only [Bool.and_eq_true, decide_eq_true_eq] at h3
      obtain ⟨⟨_, h4, h5⟩, _⟩ := h3
      obtain ⟨g1, g2, _⟩ := ih h4
      exact ⟨by omega, g2, fun h => by omega⟩
    · exact ⟨Nat.zero_le _, h1, fun _ _ => rfl⟩

theorem Types.secrets_le {T : Types} {F : Array Follow} (h : T.sound F = true) {p : Pos} (hp : T.isAt p = true) (n : Nat) : (T.secrets n p).1 ≤ maxSecrets := by
  have h1 := Types.placeOk_of h hp
  unfold Types.placeOk at h1
  simp only [Bool.and_eq_true, decide_eq_true_eq] at h1
  exact Nat.le_trans (Types.secrets_ok h n hp).1 h1.1.1

/-! ## Numbers -/

theorem dropWhile_le {α : Type} (f : α → Bool) (l : List α) : (l.dropWhile f).length ≤ l.length := (List.dropWhile_sublist f).length_le

theorem make_digits (neg : Bool) (ds : List Char) (e : Int) : (DNum.make neg ds e).digits.length ≤ ds.length := by
  unfold DNum.make
  dsimp only
  split
  · exact Nat.zero_le _
  · rw [String.length_ofList, List.length_reverse]
    refine Nat.le_trans (dropWhile_le _ _) ?_
    rw [List.length_reverse]; exact dropWhile_le _ _

/-- The digits that a `Decimal` is compared by are among those of its literal. -/
theorem ofLiteral_digits (a : String) : (DNum.ofLiteral a).digits.length ≤ a.length := by
  unfold DNum.ofLiteral
  have key : ∀ (neg : Bool) (t : List Char), t.length ≤ a.length → ∀ e : Int,
      (DNum.make neg ((t.takeWhile (· != 'e')).takeWhile (· != '.') ++ ((t.takeWhile (· != 'e')).dropWhile (· != '.')).drop 1) e).digits.length ≤ a.length := by
    intro neg t ht e
    refine Nat.le_trans (make_digits _ _ _) (Nat.le_trans ?_ ht)
    rw [List.length_append, List.length_drop]
    have h1 := congrArg List.length (List.takeWhile_append_dropWhile (p := (· != '.')) (l := t.takeWhile (· != 'e')))
    rw [List.length_append] at h1
    have h2 := (List.takeWhile_sublist (p := (· != 'e')) (l := t)).length_le
    omega
  have hl := String.length_toList (s := a)
  dsimp only
  split
  · next t ht => exact key _ _ (by rw [ht, List.length_cons] at hl; dsimp only; omega) _
  · exact key _ _ (by dsimp only; omega) _

theorem digits_lt (ds : List Char) (h : ds.all isDigit = true) : digitsValue 10 ds < 10 ^ ds.length :=
  Haus.RoundTrip.digitsValue_lt fun c hc => (Compiled.hexValue_digit (List.all_eq_true.mp h c hc)).1

theorem toDigits_length {n k : Nat} (hk : 0 < k) (h : n < 10 ^ k) : (Nat.toDigits 10 n).length ≤ k := (Nat.length_toDigits_le_iff (by decide) hk).mpr h

/-- The digits that an `Int` is compared by are among those of its literal. -/
theorem wholeLit_digits {a : String} {n : Int} (h : Schema.wholeLit a.toList = some n) : (DNum.ofInt n).digits.length ≤ a.length := by
  have hl := String.length_toList (s := a)
  refine Nat.le_trans (make_digits _ _ _) ?_
  have key : ∀ (ds : List Char), wholeDigits ds = true → ds.length ≤ a.length → (Nat.toDigits 10 (digitsValue 10 ds)).length ≤ a.length := by
    intro ds h1 h2
    unfold wholeDigits at h1
    simp only [Bool.and_eq_true, bne_iff_ne, ne_eq] at h1
    refine Nat.le_trans (toDigits_length ?_ (digits_lt ds h1.1.2)) h2
    exact List.length_pos_iff.mpr h1.1.1
  unfold Schema.wholeLit at h
  split at h
  · next ds hd =>
    split at h
    · next hw => cases h; rw [Int.natAbs_neg, Int.natAbs_natCast]; exact key ds hw (by rw [hd, List.length_cons] at hl; omega)
    · cases h
  · split at h
    · next hw => cases h; rw [Int.natAbs_natCast]; exact key _ hw (by omega)
    · cases h

/-! ## Decoding -/

section
variable {T : Types} {R : Ruled} {F : Array Follow} {own : Nat → List Nat → Nat} {uuid : Nat}

/-- Decoding `v` never needs more steps than it brings in, and leaves what the rules around it read of it. -/
def DecodeSafe (T : Types) (R : Ruled) (own : Nat → List Nat → Nat) (uuid : Nat) (v : Value) : Prop :=
  ∀ (p : Pos) (w : List Nat → Nat), T.isAt p = true → Fine T own uuid w p.node → Safe 0 (decode T R p v) (fun _ => True) (demand w)

/-- The characters of the tag of a decoded value, which a tag clause can read. -/
def tagChars : Typed → Nat
  | .case t _ | .unknown t _ => t.length
  | _ => 0

theorem items_safe {p : Pos} (hp : T.isAt p = true) : ∀ (xs : List Value) (i : Nat), (∀ x ∈ xs, DecodeSafe T R own uuid x) →
    Safe 0 (items T R p i xs) (fun _ => True) (fun _ => 0) := by
  intro xs
  induction xs with
  | nil => intro i _; rw [items]; exact Safe.ret trivial (Nat.le_refl _)
  | cons x xs ih =>
    intro i h
    rw [items]
    refine ((h x List.mem_cons_self p (fun _ => 0) hp (.zero fun _ => rfl)).under _).andThen fun y _ => ?_
    refine ((ih (i + 1) fun y hy => h y (List.mem_cons_of_mem _ hy)).mono (Nat.zero_le _) (g' := fun _ => 0) (P' := fun _ => True) (c' := _) fun _ _ => ⟨trivial, by omega⟩).bind (c' := 0) fun ys _ => ?_
    exact Safe.ret trivial (Nat.zero_le _)

theorem entries_safe {p : Pos} (hp : T.isAt p = true) : ∀ (fs : List (String × Value)), (∀ f ∈ fs, DecodeSafe T R own uuid f.2) →
    Safe 0 (entries T R p fs) (fun _ => True) (fun _ => 0) := by
  intro fs
  induction fs with
  | nil => intro _; rw [entries]; exact Safe.ret trivial (Nat.le_refl _)
  | cons f fs ih =>
    obtain ⟨k, x⟩ := f
    intro h
    rw [entries]
    refine (Safe.meet 0 k.length).andThen fun _ _ => ?_
    refine (((h _ List.mem_cons_self p (fun _ => 0) hp (.zero fun _ => rfl)).under _).mono (Nat.zero_le _) (g' := fun _ => 0) (P' := fun _ => True) (c' := _) fun _ _ => ⟨trivial, by omega⟩).bind (c' := 0) fun y _ => ?_
    refine ((ih fun y hy => h y (List.mem_cons_of_mem _ hy)).mono (Nat.zero_le _) (g' := fun _ => 0) (P' := fun _ => True) (c' := _) fun _ _ => ⟨trivial, by omega⟩).bind (c' := 0) fun ys _ => ?_
    exact Safe.ret trivial (Nat.zero_le _)

theorem recordFields_safe {inst : Nat} {closed : Bool} {fields : Array CField} {index : Std.HashMap Nat Nat}
    (hf : ∀ i, i < fields.size → T.isAt ⟨fields[i]!.ty, fields[i]!.env.getD inst⟩ = true) (hi : ∀ (k i : Nat), index[k]? = some i → i < fields.size) :
    ∀ (fs : List (String × Value)), (∀ f ∈ fs, DecodeSafe T R own uuid f.2) →
    Safe 0 (recordFields T R inst closed fields index fs) (fun _ => True) (fun _ => 0) := by
  intro fs
  induction fs with
  | nil => intro _; rw [recordFields]; exact Safe.ret trivial (Nat.le_refl _)
  | cons f fs ih =>
    obtain ⟨k, x⟩ := f
    intro h
    have ih := ih fun y hy => h y (List.mem_cons_of_mem _ hy)
    rw [recordFields]
    refine (Safe.meet 0 k.length).andThen fun _ _ => ?_
    split
    · next i hix =>
      have hlt : i < fields.size := by
        rw [Option.bind_eq_some_iff] at hix
        obtain ⟨s, _, h2⟩ := hix
        exact hi s i h2
      refine (((h _ List.mem_cons_self _ (fun _ => 0) (hf i hlt) (.zero fun _ => rfl)).under _).mono (Nat.zero_le _) (g' := fun _ => 0) (P' := fun _ => True) (c' := _) fun _ _ => ⟨trivial, by omega⟩).bind (c' := 0) fun y _ => ?_
      refine (ih.mono (Nat.zero_le _) (g' := fun _ => 0) (P' := fun _ => True) (c' := _) fun _ _ => ⟨trivial, by omega⟩).bind (c' := 0) fun ys _ => ?_
      exact Safe.ret trivial (Nat.zero_le _)
    · cases closed with
      | true => exact Safe.throw (by simp) _ _ _
      | false => exact ih.mono (Nat.zero_le _) fun _ _ => ⟨trivial, by omega⟩

theorem arguments_safe {tag : String} {types : Array Nat} {inst : Nat} {w : List Nat → Nat} : ∀ (xs : List Value) (i : Nat),
    (∀ x ∈ xs, DecodeSafe T R own uuid x) → i + xs.length = types.size → (∀ j, j < types.size → T.isAt ⟨types[j]!, inst⟩ = true) →
    (∀ j, j < types.size → Fine T own uuid (fun p => w (j :: p)) types[j]!) →
    Safe 0 (arguments T R tag types inst i xs) (fun _ => True) (demandList w i) := by
  intro xs
  induction xs with
  | nil => intro i _ _ _ _; rw [arguments]; exact Safe.ret trivial (by simp only [demandList]; exact Nat.le_refl _)
  | cons x xs ih =>
    intro i h hl ha hf
    rw [List.length_cons] at hl
    rw [arguments]
    refine ((h x List.mem_cons_self _ (fun p => w (i :: p)) (ha i (by omega)) (hf i (by omega))).under _).andThen fun y _ => ?_
    refine Safe.mono (c := 0 + demand (fun p => w (i :: p)) y) (P := fun _ => True) (g := demandList w i) ?_ (by omega) fun _ _ => ⟨trivial, by omega⟩
    refine (ih (i + 1) (fun y hy => h y (List.mem_cons_of_mem _ hy)) (by omega) ha hf).bind fun ys _ => ?_
    exact Safe.ret trivial (by simp only [demandList]; omega)

/-- What a shape decoded that has a tag has that of the value. -/
def TagOf (v : Value) (x : Typed) : Prop := ∀ t, (∃ xs, x = .case t xs) ∨ (∃ vs, x = .unknown t vs) → ∃ args, v = .variant t args

theorem allThere_safe (c : Nat) (fields : Array CField) (index : Std.HashMap Nat Nat) (required : Nat) (fs : List (String × Value)) :
    Safe c (allThere T fields index required fs) (fun _ => True) (fun _ => c) := by
  unfold allThere
  split
  · exact Safe.ret trivial (Nat.le_refl _)
  · exact Safe.reject (by simp) _ _ _

/-- The fields of a record are places, found by their numbers. -/
theorem shapeFields {fields : Array CField} {index : Std.HashMap Nat Nat} {inst : Nat}
    (h : ((fields.all fun f => T.isAt ⟨f.ty, f.env.getD inst⟩) && index.toList.all fun x => decide (x.2 < fields.size)) = true) :
    (∀ i, i < fields.size → T.isAt ⟨fields[i]!.ty, fields[i]!.env.getD inst⟩ = true) ∧ ∀ (k i : Nat), index[k]? = some i → i < fields.size := by
  rw [Bool.and_eq_true] at h
  refine ⟨fun i hi => ?_, fun k i hk => ?_⟩
  · have := Array.all_eq_true.mp h.1 i hi
    simpa [hi] using this
  · have := List.all_eq_true.mp h.2 (k, i) (Std.HashMap.mem_toList_iff_getElem?_eq_some.mpr hk)
    simpa using this

theorem sizeOf_field {fs : List (String × Value)} {f : String × Value} (h : f ∈ fs) : sizeOf f.2 < sizeOf (Value.record fs) := by
  have h1 := List.sizeOf_lt_of_mem h
  have h2 : sizeOf f.2 < sizeOf f := by obtain ⟨k, x⟩ := f; simp; omega
  simp; omega

theorem shape_safe (hT : T.sound F = true) (hR : RulesOk T R own uuid) {v : Value} (IH : ∀ x : Value, sizeOf x < sizeOf v → DecodeSafe T R own uuid x)
    {p : Pos} (hp : T.isAt p = true) {w : List Nat → Nat} (S1 : w [] ≤ 64) (S2 : T.nodes[p.node]! = .prim .uuid → w [0] + uuid ≤ 64)
    (S3 : ∀ tag args closed cases index i, v = .variant tag args → (∃ c ms, T.nodes[p.node]! = .variant c ms) → T.shapes[p.node]! = .variant closed cases index → (T.syms.get? tag).bind (index.get? ·) = some i →
      ∀ j, j < cases[i]!.args.size → Fine T own uuid (fun q => w (j :: q)) cases[i]!.args[j]!)
    (S4 : (∀ c ms, T.nodes[p.node]! ≠ .variant c ms) → T.nodes[p.node]! ≠ .prim .uuid → ∀ i q, w (i :: q) = 0) :
    Safe 0 (shape T R p v) (TagOf v) (fun x => demand w x + 64 * tagChars x) := by
  have hpl := Types.placeOk_of hT hp
  unfold Types.placeOk at hpl
  simp only [Bool.and_eq_true] at hpl
  obtain ⟨⟨_, hnode⟩, hshape⟩ := hpl
  -- What has no tag.
  have plain : ∀ {x : Typed}, (∀ t xs, x ≠ .case t xs) → (∀ t vs, x ≠ .unknown t vs) → TagOf v x := by
    intro x h1 h2 t h
    rcases h with ⟨xs, h⟩ | ⟨vs, h⟩
    · exact absurd h (h1 t xs)
    · exact absurd h (h2 t vs)
  have rej : ∀ {P : Typed → Prop} {g : Typed → Nat} (s : String), Safe 0 (Compiled.reject .typeMismatch s : DM Typed) P g := fun _ => Safe.reject (by simp) _ _ _
  rw [shape.eq_def]
  dsimp only
  generalize hnd : T.nodes[p.node]! = nd at hnode S2 S3 S4 ⊢
  cases nd with
  | param _ | named _ _ => cases v <;> exact rej _
  | prim q =>
    cases q with
    | string =>
      cases v with
      | str x =>
        refine (Safe.meet 0 _).andThen fun _ _ => Safe.ret (plain (by simp) (by simp)) ?_
        simp only [demand, tagChars]
        have := Nat.mul_le_mul_right (typedChars (.str x)) S1
        have e : typedChars (.str x) = (x).length := rfl
        rw [e] at this ⊢; omega
      | _ => exact rej _
    | bytes =>
      cases v with
      | bytes bs =>
        refine (Safe.meet 0 _).andThen fun _ _ => Safe.ret (plain (by simp) (by simp)) ?_
        simp only [demand, tagChars]; omega
      | _ => exact rej _
    | int k =>
      cases v with
      | num a =>
        refine (Safe.meet 0 _).andThen fun _ _ => ?_
        split
        · next n hn =>
          split
          · refine Safe.ret (plain (by simp) (by simp)) ?_
            simp only [demand, tagChars]
            have h1 := wholeLit_digits hn
            have : w [] * typedChars (.int n) ≤ 64 * a.length := Nat.mul_le_mul S1 h1
            omega
          · exact Safe.reject (by simp) _ _ _
        · exact Safe.reject (by simp) _ _ _
      | _ => exact rej _
    | float k =>
      cases v with
      | num a =>
        refine (Safe.meet 0 _).andThen fun _ _ => ?_
        split
        · exact Safe.ret (plain (by simp) (by simp)) (by simp only [demand, tagChars]; omega)
        · exact Safe.reject (by simp) _ _ _
      | variant tag args =>
        cases args with
        | cons _ _ => exact rej _
        | nil =>
          refine (Safe.meet 0 _).andThen fun _ _ => ?_
          split
          · exact Safe.ret (plain (by simp) (by simp)) (by simp only [demand, tagChars]; omega)
          · exact Safe.reject (by simp) _ _ _
      | _ => exact rej _
    | decimal =>
      cases v with
      | num a =>
        refine (Safe.meet 0 _).andThen fun _ _ => Safe.ret (plain (by simp) (by simp)) ?_
        simp only [demand, tagChars]
        have : w [] * typedChars (.decimal a) ≤ 64 * a.length := Nat.mul_le_mul S1 (ofLiteral_digits _)
        omega
      | _ => exact rej _
    | any =>
      refine (Safe.meet _ _).andThen fun _ _ => Safe.ret (plain (by simp) (by simp)) ?_
      simp only [demand, tagChars]; omega
    | time k =>
      cases v with
      | variant tag args =>
        match args with
        | [.str x] =>
          refine (Safe.meet 1 _).andThen fun _ _ => ?_
          split
          · exact Safe.reject (by simp) _ _ _
          · cases hr : R.time tag with
            | none =>
              dsimp only
              refine Safe.andThen (P := (· = none)) (g := fun _ => 0) ((Safe.pure none).mono (Nat.le_refl _) fun _ h => ⟨h, Nat.le_refl _⟩) fun m hm => ?_
              subst hm
              exact Safe.ret (plain (by simp) (by simp)) (by simp only [demand, tagChars]; omega)
            | some r =>
              dsimp only
              obtain ⟨res, n, g1, g2⟩ := hR.time tag r hr x
              have g2 : n ≤ 96 + 64 * tag.length + 64 * x.length := g2
              refine (Safe.bind (c := n) (c' := 100 * 1 + 64 * (tag.length + x.length) - n) (Safe.gives g1 (Nat.le_refl _)) fun m _ => ?_).mono (by omega)
                (P := TagOf (.variant tag [.str x])) (g := fun x => demand w x + 64 * tagChars x) fun _ h => ⟨h, by omega⟩
              split
              · exact (Safe.reject (by simp) _ _ _).under _
              · exact Safe.ret (plain (by simp) (by simp)) (by simp only [demand, tagChars]; omega)
        | [] | [.num _] | [.bytes _] | [.arr _] | [.record _] | [.variant _ _] => exact rej _
        | y :: _ :: _ => cases y <;> exact rej _
      | _ => exact rej _
    | uuid =>
      cases v with
      | variant tag args =>
        refine (Safe.meet _ _).andThen fun _ _ => ?_
        split
        · exact Safe.reject (by simp) _ _ _
        · next htag =>
          have htag : tag = "Uuid" := by simpa using htag
          subst htag
          split
          · next x =>
            refine Safe.bind (P := fun _ => True) (g := fun _ => 64 * x.length + (100 + 64 * "Uuid".length)) (c := 100 * [Value.str x].length + 64 * "Uuid".length) (c' := 0) ?_ fun _ _ => ?_
            · exact (Safe.meet 0 x.length).mono (Nat.zero_le _) fun _ _ => ⟨trivial, by simp only [List.length_singleton]; omega⟩
            · have h3 : w [0] * x.length + uuid * x.length ≤ 64 * x.length := by rw [← Nat.add_mul]; exact Nat.mul_le_mul_right _ (S2 rfl)
              cases hr : R.uuid with
              | none =>
                dsimp only
                refine Safe.andThen (P := (· = none)) (g := fun _ => 0) ((Safe.pure none).mono (Nat.le_refl _) fun _ h => ⟨h, Nat.le_refl _⟩) fun m hm => ?_
                subst hm
                exact Safe.ret (plain (by simp) (by simp)) (by simp only [demand, tagChars]; omega)
              | some r =>
                dsimp only
                obtain ⟨res, n, g1, g2⟩ := hR.uuidRule r hr x
                have g2 : n ≤ 96 + 64 * "Uuid".length + uuid * x.length := g2
                refine (Safe.bind (c := n) (c' := 64 * x.length + (100 + 64 * "Uuid".length) - n) (Safe.gives g1 (Nat.le_refl _)) fun m _ => ?_).mono (by omega)
                  (P := TagOf (.variant "Uuid" [.str x])) (g := fun x => demand w x + 64 * tagChars x) fun _ h => ⟨h, by omega⟩
                split
                · exact Safe.reject (by simp) _ _ _
                · exact Safe.ret (plain (by simp) (by simp)) (by simp only [demand, tagChars]; omega)
          · exact (Safe.reject (by simp) _ _ _).under _
          · exact Safe.reject (by simp) _ _ _
      | _ => exact rej _
    | bool =>
      cases v with
      | variant tag args =>
        refine (Safe.meet 0 _).andThen fun _ _ => ?_
        split
        · exact Safe.reject (by simp) _ _ _
        · split
          · exact Safe.reject (by simp) _ _ _
          · refine Safe.ret (fun t h => ?_) (by simp only [demand, demandList, tagChars]; omega)
            rcases h with ⟨xs, h⟩ | ⟨vs, h⟩ <;> cases h
            exact ⟨_, rfl⟩
      | _ => exact rej _
  | wrap k a =>
    cases k with
    | array =>
      cases v with
      | arr xs =>
        refine (items_safe hnode xs 0 fun x hx => IH x (by have := List.sizeOf_lt_of_mem hx; simp; omega)).andThen fun ys _ => ?_
        exact Safe.ret (plain (by simp) (by simp)) (by simp only [demand, tagChars]; omega)
      | _ => exact rej _
    | map =>
      cases v with
      | record fs =>
        refine (entries_safe hnode fs fun f hf => IH f.2 (by
          have := List.sizeOf_lt_of_mem hf
          have : sizeOf f.2 < sizeOf f := by obtain ⟨k, x⟩ := f; simp; omega
          simp; omega)).andThen fun ys _ => ?_
        exact Safe.ret (plain (by simp) (by simp)) (by simp only [demand, tagChars]; omega)
      | _ => exact rej _
    | maybe =>
      cases v with
      | variant tag args =>
        have hw := S4 (by simp) (by simp)
        refine (Safe.meet 0 _).andThen fun _ _ => ?_
        split
        · split
          · refine Safe.ret (fun t h => ?_) (by simp only [demand, demandList, tagChars]; omega)
            rcases h with ⟨xs, h⟩ | ⟨vs, h⟩ <;> cases h
            exact ⟨_, rfl⟩
          · exact Safe.reject (by simp) _ _ _
        · split
          · split
            · next x =>
              refine (((IH x (by simp; omega) _ (fun _ => 0) hnode (.zero fun _ => rfl)).under _).mono (Nat.zero_le _) (P' := fun _ => True) (g' := fun _ => 64 * tag.length) (c' := _)
                fun _ _ => ⟨trivial, by omega⟩).bind (c' := 0) fun y _ => ?_
              refine Safe.ret (fun t h => ?_) ?_
              · rcases h with ⟨xs, h⟩ | ⟨vs, h⟩ <;> cases h
                exact ⟨_, rfl⟩
              · simp only [demand, tagChars]; rw [demandList_zero hw]; omega
            · exact Safe.reject (by simp) _ _ _
          · exact Safe.reject (by simp) _ _ _
      | _ => exact rej _
    | secret => cases v <;> exact rej _
  | result e a =>
    cases v with
    | variant tag args =>
      simp only [Bool.and_eq_true] at hnode
      have hw := S4 (by simp) (by simp)
      refine (Safe.meet 0 _).andThen fun _ _ => ?_
      split
      · exact Safe.reject (by simp) _ _ _
      · split
        · next x =>
          refine (((IH x (by simp; omega) _ (fun _ => 0) (by split; exact hnode.1; exact hnode.2) (.zero fun _ => rfl)).under _).mono (Nat.zero_le _) (P' := fun _ => True) (g' := fun _ => 64 * tag.length) (c' := _)
            fun _ _ => ⟨trivial, by omega⟩).bind (c' := 0) fun y _ => ?_
          refine Safe.ret (fun t h => ?_) ?_
          · rcases h with ⟨xs, h⟩ | ⟨vs, h⟩ <;> cases h
            exact ⟨_, rfl⟩
          · simp only [demand, tagChars]; rw [demandList_zero hw]; omega
        · exact Safe.reject (by simp) _ _ _
    | _ => exact rej _
  | record cl ms =>
    cases v with
    | record fs =>
      dsimp only
      cases hs : T.shapes[p.node]! with
      | none => exact rej _
      | variant _ _ _ => exact rej _
      | record closed fields index required =>
        dsimp only
        rw [hs] at hshape
        refine (allThere_safe 0 fields index required fs).andThen fun _ _ => ?_
        refine (recordFields_safe (shapeFields hshape).1 (shapeFields hshape).2 fs fun f hf => IH f.2 (sizeOf_field hf)).andThen fun ys _ => ?_
        exact Safe.ret (plain (by simp) (by simp)) (by simp only [demand, tagChars]; omega)
    | _ => exact rej _
  | variant cl ms =>
    cases v with
    | variant tag args =>
      dsimp only
      refine (Safe.meet 0 _).andThen fun _ _ => ?_
      cases hs : T.shapes[p.node]! with
      | none => exact Safe.reject (by simp) _ _ _
      | record _ _ _ _ => exact Safe.reject (by simp) _ _ _
      | variant closed cases index =>
        dsimp only
        rw [hs] at hshape
        split
        · split
          · exact Safe.reject (by simp) _ _ _
          · refine Safe.bind (P := fun _ => True) (g := fun _ => 64 * tag.length) (c := 100 * 0 + 64 * tag.length) (c' := 0) ((Safe.meet _ _).mono (Nat.zero_le _) fun _ _ => ⟨trivial, by omega⟩) fun _ _ => ?_
            refine Safe.ret (fun t h => ?_) (by simp only [demand, tagChars]; omega)
            rcases h with ⟨xs, h⟩ | ⟨vs, h⟩ <;> cases h
            exact ⟨_, rfl⟩
        · next i hi =>
          have hcase : i < cases.size → (!cases[i]!.recordCase || cases[i]!.args.size == 1) = true ∧
              (cases[i]!.args.all fun a => T.isAt ⟨a, cases[i]!.env.getD p.inst⟩) = true := by
            intro hilt
            have h1 := Array.all_eq_true.mp hshape i hilt
            rw [getElem!_pos cases i hilt]
            exact (Bool.and_eq_true _ _).mp h1
          have hat : ∀ j, j < cases[i]!.args.size → T.isAt ⟨cases[i]!.args[j]!, cases[i]!.env.getD p.inst⟩ = true := by
            intro j hj
            have hilt : i < cases.size := by
              by_cases h : i < cases.size
              · exact h
              · rw [getElem!_neg cases i h] at hj; exact absurd hj (Nat.not_lt_zero _)
            have h2 := Array.all_eq_true.mp (hcase hilt).2 j hj
            rwa [getElem!_pos _ j hj]
          split
          · next hrc =>
            split
            · next fs =>
              split
              · next closed' fields index' required hs' =>
                have hq : T.isAt (T.whnf ⟨cases[i]!.args[0]!, cases[i]!.env.getD p.inst⟩) = true := by
                  have hilt : i < cases.size := by
                    by_cases h : i < cases.size
                    · exact h
                    · rw [getElem!_neg cases i h] at hrc; cases hrc
                  have h1 := (hcase hilt).1
                  rw [hrc] at h1
                  exact (Types.whnf_ok hT (hat 0 (by simp at h1; omega))).1
                have hql := Types.placeOk_of hT hq
                unfold Types.placeOk at hql
                rw [hs'] at hql
                simp only [Bool.and_eq_true] at hql
                have hfs := hql.2
                rw [← Bool.and_eq_true] at hfs
                refine Safe.bind (P := fun _ => True) (g := fun _ => 64 * tag.length) (c := 100 * 0 + 64 * tag.length) (c' := 0) ((Safe.meet _ _).mono (Nat.zero_le _) fun _ _ => ⟨trivial, by omega⟩) fun _ _ => ?_
                refine Safe.bind (P := fun _ => True) (g := fun _ => 64 * tag.length) (c := 64 * tag.length) (c' := 0) (allThere_safe _ fields index' required fs) fun _ _ => ?_
                refine Safe.bind (P := fun _ => True) (g := fun _ => 64 * tag.length) (c := 64 * tag.length) (c' := 0) ((recordFields_safe (shapeFields hfs).1 (shapeFields hfs).2 fs
                  fun f hf => IH f.2 (by have := sizeOf_field hf; simp at this ⊢; omega)).mono (Nat.zero_le _) fun _ _ => ⟨trivial, by omega⟩) fun ys _ => ?_
                refine Safe.ret (fun t h => ?_) (by simp only [demand, demandList, tagChars]; omega)
                rcases h with ⟨xs, h⟩ | ⟨vs, h⟩ <;> cases h
                exact ⟨_, rfl⟩
              · exact Safe.reject (by simp) _ _ _
            · exact Safe.reject (by simp) _ _ _
          · split
            · exact Safe.reject (by simp) _ _ _
            · next hlen =>
              have hlen : args.length = cases[i]!.args.size := by simpa using hlen
              refine Safe.bind (P := fun _ => True) (g := fun ys => demandList w 0 ys + 64 * tag.length) (c := 100 * 0 + 64 * tag.length) (c' := 0)
                ((arguments_safe (w := w) args 0 (fun x hx => IH x (by have := List.sizeOf_lt_of_mem hx; simp; omega)) (by omega) hat
                  (S3 tag args closed cases index i rfl ⟨_, _, rfl⟩ hs hi)).mono (Nat.zero_le _) fun _ _ => ⟨trivial, by omega⟩) fun ys _ => ?_
              refine Safe.ret (fun t h => ?_) (by simp only [demand, tagChars]; omega)
              rcases h with ⟨xs, h⟩ | ⟨vs, h⟩ <;> cases h
              exact ⟨_, rfl⟩
    | _ => exact rej _

/-- The whole variant that a name without arguments stands for is where decoding goes. -/
theorem Types.whnf_named (hT : T.sound F = true) {p : Pos} (hp : T.isAt p = true) {e : Nat} (hn : T.nodes[p.node]! = .named e #[]) {closed : Bool} {ms : Array Member}
    (hr : T.nodes[T.defs[e]!.root]! = .variant closed ms) : (T.whnf p).node = T.defs[e]!.root ∧ T.insts[(T.whnf p).inst]!.d = e := by
  have h1 := Types.placeOk_of hT hp
  unfold Types.placeOk at h1
  rw [hn] at h1
  simp only [Bool.and_eq_true, hr, Bool.or_eq_true, Bool.not_eq_true', beq_iff_eq] at h1
  rcases h1.1.2.2 with (h | h) | h
  · simp at h
  · cases h
  · exact h

theorem Types.whnf_same {p : Pos} (h1 : ∀ i, T.nodes[p.node]! ≠ .param i) (h2 : ∀ e as, T.nodes[p.node]! ≠ .named e as) : T.whnf p = p := by
  unfold Types.whnf
  cases hn : T.nodes[p.node]! with
  | param i => exact absurd hn (h1 i)
  | named e as => exact absurd hn (h2 e as)
  | _ => simp only [hn]

/--
**Decoding a value never needs more steps than its values and characters
bring in**: 101 for each value and 65 for each character. A value takes one
to meet it, at most 4 for the `Secret`s around it and at most 96 for the
operations of its rule; a character one, and at most 64 for all the rules
that read it.
-/
theorem decode_safe (hT : T.sound F = true) (hR : RulesOk T R own uuid) : ∀ v, DecodeSafe T R own uuid v := by
  have key : ∀ (n : Nat) (v : Value), sizeOf v < n → DecodeSafe T R own uuid v := by
    intro n
    induction n with
    | zero => intro v h; exact absurd h (Nat.not_lt_zero _)
    | succ n ih =>
      intro v hv p w hp hw
      rw [decode]
      cases hsec : T.secrets (maxSecrets + 1) p with
      | mk s q =>
      obtain ⟨k1, k2, k3⟩ := Types.secrets_ok hT (maxSecrets + 1) hp
      have k4 := Types.secrets_le hT hp (maxSecrets + 1)
      rw [hsec] at k1 k2 k3 k4
      dsimp only at k1 k2 k3 k4 ⊢
      have k4 : s ≤ 4 := k4
      -- The rules that read what is in the value: none through a `Secret`.
      obtain ⟨w', hw'⟩ : ∃ w' : List Nat → Nat, w' = if s = 0 then w else fun _ => 0 := ⟨_, rfl⟩
      have hf0 : w' [] ≤ 64 := by rw [hw']; split; exact hw.root; exact Nat.zero_le _
      -- Where a nested binder leads on, decoding is at the whole variant it leads into.
      have lead : ∀ i r, w' (i :: r) ≠ 0 → ∃ c, Leads T own uuid p.node (i :: r) c ∧ w' (i :: r) + c ≤ 64 ∧ q = T.whnf p := by
        intro i r hne
        rw [hw'] at hne ⊢
        split at hne
        · next h0 => rw [ite_eq_left h0]; obtain ⟨c, h1, h2⟩ := hw _ hne; exact ⟨c, h1, h2, k3 h0 (by omega)⟩
        · exact absurd rfl hne
      have uuidAt : ∀ i r, w' (i :: r) ≠ 0 → T.nodes[p.node]! = .prim .uuid → q = p := by
        intro i r hne hn
        obtain ⟨_, _, _, h⟩ := lead i r hne
        rw [h]; exact Types.whnf_same (by rw [hn]; simp) (by rw [hn]; simp)
      obtain ⟨tag, htagv⟩ : ∃ tag : String, ∀ t args, v = .variant t args → tag = t := by
        cases v with
        | variant t args => exact ⟨t, fun _ _ h => by cases h; rfl⟩
        | _ => exact ⟨"", fun _ _ h => by cases h⟩
      let rule : Option TRule := (T.defAt q).bind R.rule
      let own2 : List Nat → Nat := match rule with | some r => r.stepsAt tag | none => fun _ => 0
      -- What a rule of this value reads at a place.
      have ruled : ∀ r, rule = some r → ∃ d, T.insts[q.inst]!.d = d ∧ T.defs[d]!.root = q.node ∧ R.rule d = some r := by
        intro r hr
        simp only [rule, Option.bind_eq_some_iff] at hr
        obtain ⟨d, h1, h2⟩ := hr
        unfold Types.defAt at h1
        dsimp only at h1
        split at h1
        · next h => cases h1; exact ⟨_, rfl, by simpa using h, h2⟩
        · cases h1
      have own2ne : ∀ r, own2 r ≠ 0 → ∃ R' d a i p' c cc, rule = some R' ∧ T.insts[q.inst]!.d = d ∧ T.defs[d]!.root = q.node ∧ R.rule d = some R' ∧
          a ∈ R'.args ∧ own2 r = a.steps ∧ a.path = r ∧ T.case? d tag = some cc ∧ r = i :: p' ∧ i < cc.args.size ∧ Leads T own uuid cc.args[i]! p' c ∧ a.steps + c ≤ 64 := by
        intro r hne
        cases hr : rule with
        | none => simp only [own2, hr] at hne; exact absurd rfl hne
        | some R' =>
          simp only [own2, hr] at hne ⊢
          obtain ⟨d, h1, h2, h3⟩ := ruled R' hr
          obtain ⟨a, h4, h5, h6, h7⟩ := stepsAt_eq (hR.once d R' h3 tag) hne
          obtain ⟨cc, i, p', c, g1, g2, g3, g4, g5⟩ := hR.args d R' h3 a h4
          exact ⟨R', d, a, i, p', c, cc, rfl, h1, h2, h3, h4, h7, h6, by rw [← h5]; exact g1, by rw [← h6]; exact g2, g3, g4, g5⟩
      have hempty : own2 [] = 0 := by
        by_cases h : own2 [] = 0
        · exact h
        · obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, _, _, h, _⟩ := own2ne [] h; cases h
      have hshape : Safe 0 (shape T R q v) (TagOf v) (fun x => demand (fun r => w' r + own2 r) x + 64 * tagChars x) := by
        refine shape_safe hT hR (fun x hx => ih x (by omega)) k2 (by rw [hempty]; exact hf0) (fun hu => ?_) (fun tag' args closed cases index i hvt hnv hs hi j hj r hne => ?_)
          fun hnv hnu i r => ?_
        · -- `Uuid`: no rule of the schema is at a type of a standard module.
          have h0 : own2 [0] = 0 := by
            by_cases h : own2 [0] = 0
            · exact h
            · obtain ⟨R', d, _, _, _, _, _, _, _, h2, h3, _⟩ := own2ne _ h
              obtain ⟨_, _, h4⟩ := hR.root d R' h3
              rw [h2, hu] at h4; cases h4
          rw [h0]
          by_cases hz : w' [0] = 0
          · rw [hz]; have := hR.uuidLe; have : uuid ≤ 64 := this; omega
          · obtain ⟨c, h1, h2, h3⟩ := lead 0 [] hz
            cases h1 with
            | uuid _ => omega
            | into h4 h5 _ _ _ _ =>
              have := (Types.whnf_named hT hp h4 h5).1
              rw [← h3] at this; rw [this, h5] at hu; cases hu
        · -- A case of a variant.
          have htag : tag = tag' := htagv _ _ hvt
          dsimp only at hne ⊢
          have hcase : ∀ d, T.defs[d]!.root = q.node → T.case? d tag = some cases[i]! := by
            intro d hd
            unfold Types.case?
            rw [hd, hs]
            dsimp only
            rw [htag, hi]; rfl
          -- Through the types of the binders around it.
          have outer : w' (j :: r) ≠ 0 → ∃ e c, T.insts[q.inst]!.d = e ∧ Leads T own uuid cases[i]!.args[j]! r c ∧ w' (j :: r) + (own e (j :: r) + c) ≤ 64 := by
            intro hz
            obtain ⟨c, h1, h2, h3⟩ := lead j r hz
            cases h1 with
            | uuid hu =>
              exfalso
              obtain ⟨_, _, h4⟩ := hnv
              rw [uuidAt _ _ hz hu, hu] at h4; cases h4
            | @into _ e _ c' closed' ms cs index' _ h4 h5 h6 h7 h8 h9 =>
              obtain ⟨g1, g2⟩ := Types.whnf_named hT hp h4 h5
              rw [← h3] at g1 g2
              rw [g1, h6] at hs
              cases hs
              have hi0 : i = 0 := by
                by_cases h : i < cases.size
                · omega
                · rw [getElem!_neg cases i h] at hj; exact absurd hj (Nat.not_lt_zero _)
              subst hi0
              exact ⟨e, c', g2, h9, h2⟩
          by_cases hz : own2 (j :: r) = 0
          · rw [hz, Nat.add_zero] at hne ⊢
            obtain ⟨e, c, _, h1, h2⟩ := outer hne
            exact ⟨c, h1, show _ ≤ 64 by omega⟩
          · obtain ⟨R', d, a, i', p', c, cc, _, g1, g2, g3, g4, g5, g6, g7, g8, g9, g10, g11⟩ := own2ne _ hz
            cases g8
            rw [hcase d g2] at g7
            cases g7
            by_cases hz' : w' (j :: r) = 0
            · exact ⟨c, g10, show _ ≤ 64 by rw [hz', g5]; omega⟩
            · obtain ⟨e, c', h1, h2, h3⟩ := outer hz'
              have hde : d = e := by rw [← g1, ← h1]
              subst hde
              have := hR.own d R' g3 a g4
              rw [g6] at this
              exact ⟨c', h2, show _ ≤ 64 by rw [g5]; omega⟩
        · -- Nothing leads into any other type.
          have h1 : w' (i :: r) = 0 := by
            by_cases hz : w' (i :: r) = 0
            · exact hz
            · obtain ⟨c, h1, _, h3⟩ := lead i r hz
              cases h1 with
              | uuid hu => rw [uuidAt _ _ hz hu] at hnu; exact absurd hu hnu
              | into h4 h5 _ _ _ _ =>
                have := (Types.whnf_named hT hp h4 h5).1
                rw [← h3] at this; rw [this] at hnv; exact absurd h5 (hnv _ _)
          have h2 : own2 (i :: r) = 0 := by
            by_cases hz : own2 (i :: r) = 0
            · exact hz
            · obtain ⟨R', d, _, _, _, _, _, _, _, h2, h3, _⟩ := own2ne _ hz
              obtain ⟨_, _, h4⟩ := hR.root d R' h3
              rw [h2] at h4; exact absurd h4 (hnv _ _)
          omega
      -- The rule of the value.
      have hrule : ∀ x, TagOf v x → Safe (96 + 64 * tagChars x + demand own2 x) (ruleAt T R q x) (fun _ => True) (fun _ => 0) := by
        intro x hx
        unfold ruleAt
        cases hd : T.defAt q with
        | none => exact Safe.ret trivial (Nat.zero_le _)
        | some d =>
          dsimp only
          cases hr : R.rule d with
          | none => exact Safe.ret trivial (Nat.zero_le _)
          | some r =>
            dsimp only
            have hrl : rule = some r := by simp only [rule, hd, Option.bind_some, hr]
            have ho : own2 = r.stepsAt tag := by simp only [own2, hrl]
            have hne : ∀ a ∈ r.args, a.path ≠ [] := fun a ha => by
              obtain ⟨_, _, _, _, _, h, _⟩ := hR.args d r hr a ha; rw [h]; simp
            have check : ∀ (t : String) (xs : List Typed), t = tag → ∃ res n, Gives (r.check t xs) res n ∧ n ≤ 96 + 64 * t.length + demandList own2 0 xs := by
              intro t xs ht
              obtain ⟨res, n, h1, h2⟩ := hR.cost d r hr t xs
              have h2 : n ≤ 96 + 64 * t.length + r.reads t xs := h2
              have h3 := r.reads_le t xs hne
              rw [ho, ← ht]
              exact ⟨res, n, h1, by omega⟩
            have done : ∀ {c n : Nat} {y : DM (Option String)} {res : Option String}, Gives y res n → n ≤ c →
                Safe c (y >>= fun m => if let some m := m then throw { code := .ruleRejected, reason := m, rule := some d } else pure ()) (fun _ => True) (fun _ => 0) := by
              intro c n y res h1 h2
              refine (Safe.bind (c := n) (c' := 0) (Safe.gives h1 (Nat.le_refl _)) fun m _ => ?_).mono (by omega) (g := fun _ => 0) (P := fun _ => True) fun _ _ => ⟨trivial, by omega⟩
              cases m with
              | some m => exact Safe.throw (by simp) _ _ _
              | none => exact Safe.ret trivial (Nat.zero_le _)
            cases x with
            | case t xs =>
              obtain ⟨args, hva⟩ := hx t (.inl ⟨xs, rfl⟩)
              obtain ⟨res, n, h1, h2⟩ := check t xs (htagv _ _ hva).symm
              exact done h1 (by simp only [demand, tagChars]; exact h2)
            | unknown t vs =>
              obtain ⟨args, hva⟩ := hx t (.inr ⟨vs, rfl⟩)
              obtain ⟨res, n, h1, h2⟩ := check t (vs.map fun _ => .unknown "" []) (htagv _ _ hva).symm
              refine done h1 ?_
              have : ∀ (l : List Value) (i : Nat), demandList own2 i (l.map fun _ => Typed.unknown "" []) = 0 := by
                intro l
                induction l with
                | nil => intro i; simp only [List.map_nil, demandList]
                | cons y l ih => intro i; simp only [List.map_cons, demandList, demand, ih]
              rw [this] at h2
              simp only [demand, tagChars]; exact h2
            | _ => exact Safe.ret trivial (Nat.zero_le _)
      refine (Safe.meet 1 0).andThen fun _ _ => ?_
      refine Safe.bind (P := fun _ => True) (g := fun _ => 96) (c := 100 * 1 + 64 * 0) (c' := 0) ((Safe.spend s).mono (by omega) fun _ _ => ⟨trivial, by omega⟩) fun _ _ => ?_
      have hr : Safe 96 (do let x ← shape T R q v; ruleAt T R q x; return x : DM Typed) (fun _ => True) (demand w') := by
        refine hshape.andThen fun x hx => ?_
        refine Safe.bind (P := fun _ => True) (g := fun _ => demand w' x) (c := demand (fun r => w' r + own2 r) x + 64 * tagChars x + 96) (c' := 0) ((hrule x hx).mono ?_ fun _ _ => ⟨trivial, ?_⟩) fun _ _ => ?_
        · rw [demand_add]; omega
        · rw [demand_add]; omega
        · exact Safe.ret trivial (Nat.le_refl _)
      rw [Nat.add_zero]
      by_cases h0 : s = 0
      · simp only [show (s == 0) = true by simpa using h0, ↓reduceIte]
        rw [ite_eq_left h0] at hw'
        rw [← hw']; exact hr
      · simp only [show (s == 0) = false by simpa using h0, Bool.false_eq_true, ↓reduceIte]
        intro m hm
        have := hr m hm
        dsimp only
        cases hx : (do let x ← shape T R q v; ruleAt T R q x; return x : DM Typed) m with
        | ok x m' =>
          rw [hx] at this
          obtain ⟨_, h2⟩ := this
          refine ⟨trivial, ?_⟩
          cases s with
          | zero => exact absurd rfl h0
          | succ s => simp only [Typed.hide, demand]; omega
        | error e m' =>
          rw [hx] at this
          have hc : (e.code == Code.stepBudget) = false := by simpa using this.1
          simp only [hc, Bool.false_eq_true, ↓reduceIte]
          exact ⟨by simp, this.2⟩
  exact fun v => key _ v (Nat.lt_succ_self _)

end

end Haus.Compiled
