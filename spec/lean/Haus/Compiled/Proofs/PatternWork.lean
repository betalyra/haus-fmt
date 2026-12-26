import Haus.Compiled.Proofs.ProgramWork
import Haus.Compiled.Proofs.Patterns

/-!
# The work of loading patterns (rules.md §5, §7.3, §9.6)

`loadPat_costs`: loading a named pattern takes a constant number of steps for
what it was written with, and for what it is charged: its scope and kinds, the
ends of its captures' ranges, its conditions, its core (`sizePat` counts the
nodes it charged), and its automaton, whose rows are paid by the pairs
charged (`Gains`).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

variable {α β : Type} {n k m : Nat} {P : α → Prop} {Q : β → Prop}

/-- What is known of an answer: that it is one. -/
theorem Costs.known {x : RM α} (h : Costs n x k P) : Costs n x k fun a => P a ∧ ∃ s t, x s = .ok a t := fun s hs hn => by
  have := h s hs hn
  unfold Exec at *
  cases hx : x s with
  | ok a t => rw [hx] at this; exact ⟨⟨this.1, s, t, hx⟩, this.2⟩
  | error e t => rw [hx] at this; exact this

/-- `x` charges so much that `c` steps are left for what comes after it. -/
def Gains (n : Nat) (x : RM α) (c : Nat) (P : α → Prop) : Prop :=
  ∀ s, FnsFit s.data → n ≤ s.data.fns.size → Exec x s (fun a t => P a ∧ (t.work + unkinded t.data + 1000 * (s.entries + s.pairs) + c ≤ s.work + unkinded s.data + 1000 * (t.entries + t.pairs)) ∧ FnsFit t.data ∧ s.data.fns.size ≤ t.data.fns.size ∧ Later s t)
    (fun _ t => Spent 0 s t)

theorem Gains.known {x : RM α} {c : Nat} (h : Gains n x c P) : Gains n x c fun a => P a ∧ ∃ s t, x s = .ok a t := fun s hs hn => by
  have := h s hs hn
  unfold Exec at *
  cases hx : x s with
  | ok a t => rw [hx] at this; exact ⟨⟨this.1, s, t, hx⟩, this.2⟩
  | error e t => rw [hx] at this; exact this

theorem Gains.bind {x : RM α} {f : α → RM β} {c : Nat} (hx : Gains n x c P) (hf : ∀ a, P a → Costs n (f a) (m + c) Q) : Costs n (x >>= f) m Q := fun s hs hn =>
  Exec.bind <| (hx s hs hn).mono (fun a t h => (hf a h.1 t h.2.2.1 (Nat.le_trans hn h.2.2.2.1)).mono
      (fun _ _ h' => ⟨h'.1, by have := h.2.1; have := h'.2.work; omega, h'.2.fit, Nat.le_trans h.2.2.2.1 h'.2.fns, h.2.2.2.2.trans h'.2.later⟩) fun _ _ h' => by have := h.2.1; have := h.2.2.2.2.entries; have := h.2.2.2.2.pairs; unfold Spent at *; omega)
    fun _ _ h => h.mono (Nat.zero_le _)

theorem Costs.tick_pure {i : Nat} {a : α} (h : P a) : Costs n (Compiled.tick i >>= fun _ => Pure.pure a) i P := (Costs.tick (f := fun _ => Pure.pure a) (m := 0) (Costs.pure h)).le (Nat.le_refl _)

/-- A use's charges: the entries pay for the `m` steps of what comes after both, and four steps for each pair are left. -/
theorem chargeBoth_gains {i j u o u' o' : Nat} {f : Unit → RM β} (h : Costs n (f ()) m Q) (hm : m ≤ 1000 * i) :
    Gains n (Compiled.charge i u o >>= fun _ => Compiled.chargePairs j u' o' >>= f) (4 * j) Q := fun s hs hn => by
  refine Exec.charge (fun _ _ => (PaidBy.refl hs).spent) fun hb => Exec.bind ?_
  unfold chargePairs
  have hs1 : Spent 0 s { s with entries := s.entries + i } := by
    unfold Spent; dsimp only; omega
  refine Exec.get (Exec.ite (fun _ => Exec.throw hs1) fun hc => ?_)
  refine show Exec (f ()) { s with entries := s.entries + i, pairs := s.pairs + j } _ _ from
    (h { s with entries := s.entries + i, pairs := s.pairs + j } hs hn).mono (fun _ _ h' => ⟨h'.1, ?_, h'.2.fit, h'.2.fns, (Later.charge hb).trans (Later.trans (t := { s with entries := s.entries + i, pairs := s.pairs + j }) ⟨Nat.le_refl _, Nat.le_add_right _ _, fun _ => Nat.le_of_not_lt hc⟩ h'.2.later)⟩) fun _ _ h' => ?_
  · have := h'.2.work; dsimp only at this; omega
  · unfold Spent at *; dsimp only at h'; omega

theorem sum_zero {γ : Type} (xs : List γ) : (xs.map fun _ => 0).sum = 0 := by induction xs <;> simp_all

/-- A loop whose rounds are paid for by what they charge. -/
theorem Costs.forIn0 {γ : Type} {xs : List γ} {f : γ → β → RM (ForInStep β)} (hf : ∀ x ∈ xs, ∀ b, Costs n (f x b) 0 fun r => ∃ b', r = .yield b' ∧ True) (b : β) : Costs n (ForIn.forIn xs b f) 0 :=
  (Costs.forIn (c := fun _ => 0) (fun _ => True) (fun x hx b _ => hf x hx b) trivial).le (by rw [sum_zero]; exact Nat.le_refl _)

/-! ## Scope and kinds -/

/-- The sets of an expression, of a pattern's ranges: `L` is at least the logarithm of each. -/
def ExpSets (L : Nat) (e : Exp) : Prop := ∀ x ∈ e, SetsWithin L x
def PatSets (L : Nat) (p : Pat) : Prop := ∀ x ∈ p, ∀ c a lo hi, x = .cap c a (some (lo, hi)) → ExpSets L lo ∧ ExpSets L hi

/-- A body that its charge pays for. -/
def EndOk (n : Nat) (body : Array RNode) (w : Nat) : Prop := CallsBelow n body ∧ 1 ≤ stepsOf body ∧ stepsOf body ≤ 300 * w
where CallsBelow (n : Nat) (body : Array RNode) : Prop := ∀ r ∈ body, ∀ f as, r.call? = some (f, as) → f < n

theorem IsSmall.ok {e : Exp} {body : Array RNode} {w : Nat} (h : IsSmall n e body w) : EndOk n body w := ⟨h.fits.calls, h.pos, h.small⟩

def CapsOk (n : Nat) (caps : Array Cap) : Prop := ∀ c ∈ caps, ∀ lo hi, c.range = some (lo, hi) → EndOk n lo.body lo.weight ∧ EndOk n hi.body hi.weight

/-- The functions of an environment are there. -/
def FnsThere (n : Nat) (env : Env) : Prop := ∀ (f : String) i, env.fns.get? f = some i → i < n

theorem scopeNode_costs {env : Env} (he : FnsThere n env) (rep opt : Array Bool) (off : Nat) (facts : Array PFacts) {caps : Array Cap} (hc : CapsOk n caps) (bound : Std.HashSet String) (i : Nat) (x : PNode) {L : Nat}
    (hL : ∀ c a lo hi, x = .cap c a (some (lo, hi)) → ExpSets L lo ∧ ExpSets L hi) :
    Costs n (scopeNode env rep opt off facts caps bound i x) (x.weight * (L + 6)) fun r => CapsOk n r.1 := by
  have nd : ∀ (b : Bool) (r : String), Costs n (if b then pure () else badRule env.unit off r : RM Unit) 0 := fun b r => .ite (fun _ => .pure trivial) fun _ => .bad
  unfold scopeNode
  dsimp only
  cases x with
  | lit x => exact (Costs.tick_pure hc).le (by simp only [PNode.weight, Nat.add_mul, Nat.mul_add]; omega)
  | range a b => exact (nd _ _).bind0 fun _ _ => .pure hc
  | name y =>
    dsimp only
    split
    · exact .pure hc
    · exact (nd _ _).bind0 fun _ _ => .pure hc
    · exact .bad
  | count a lo hi => exact (nd _ _).bind0 fun _ _ => .pure hc
  | cap c a r =>
    refine (nd _ _).bind0 fun _ _ => (nd _ _).bind0 fun _ _ => ?_
    -- An end of the range.
    have one : ∀ e : Exp, ExpSets L e → Costs n (do
        let (body, weight) ← resolveExp { slots := {}, fns := env.fns } e env.unit off
        let (k, free) ← kindOf body #[] env.unit off
        let _ ← (if k == .int then pure () else badRule env.unit off s!"the range of {c} isn't two integers" : RM Unit)
        return ({ body, free, weight } : End)) (e.weight * (L + 4) + 1) fun E => EndOk n E.body E.weight := fun e hE =>
      ((resolveExp_costs (sc := { slots := {}, fns := env.fns }) he e env.unit off hE).bind (m := 2 * e.weight + 1) fun r hr => by
        obtain ⟨body, w⟩ := r
        refine ((kindOf_costs hr.fits #[] env.unit off).bind (m := 0) fun k _ => ?_).le (Nat.le_refl _)
        obtain ⟨k, free⟩ := k
        exact (nd _ _).bind0 fun _ _ => .pure hr.ok).le (by simp only [Nat.mul_add]; omega)
    have done : ∀ (range : Option (End × End)), (∀ lo hi, range = some (lo, hi) → EndOk n lo.body lo.weight ∧ EndOk n hi.body hi.weight) → CapsOk n (caps.push { name := c, node := i, present := !opt[i]!, range, long := r.isSome && !((facts[a]!).longest.any (· ≤ maxDigits)) }) := fun range hr d hd lo hi h => by
      rcases Array.mem_push.mp hd with hd | rfl
      · exact hc d hd lo hi h
      · exact hr lo hi h
    cases r with
    | none => exact (Costs.pure (P := fun r : Option (End × End) => r = none) rfl).bind0 fun r hr => .pure (done r fun _ _ h => by rw [hr] at h; cases h)
    | some r =>
      obtain ⟨lo, hi⟩ := r
      obtain ⟨h1, h2⟩ := hL c a lo hi rfl
      dsimp only
      refine Costs.le (k := (lo.weight * (L + 4) + 1) + (hi.weight * (L + 4) + 1)) ?_ (by simp only [PNode.weight, Nat.add_mul, Nat.mul_add]; omega)
      refine Costs.bind0 (nd _ _) fun _ _ => (nd _ _).bind0 fun _ _ => ?_
      exact (one lo h1).bind fun a ha => ((one hi h2).bind (m := 0) fun b hb => (Costs.pure (P := fun r : Option (End × End) => r = some (a, b)) rfl).bind0 fun r hr => by
        refine .pure ?_
        exact done r fun _ _ h => by rw [hr] at h; cases h; exact ⟨ha, hb⟩).le (Nat.le_refl _)
  | _ => exact .pure hc

theorem PNode.weight_pos (x : PNode) : 1 ≤ x.weight := by
  cases x with
  | cap c a r => cases r <;> simp only [PNode.weight] <;> omega
  | _ => simp only [PNode.weight] <;> omega

theorem scopeGo_costs {env : Env} (he : FnsThere n env) (rep opt : Array Bool) (off : Nat) {L : Nat} : ∀ (ns : List PNode) (i : Nat) (facts : Array PFacts) (caps : Array Cap) (bound : Std.HashSet String),
    CapsOk n caps → (∀ x ∈ ns, ∀ c a lo hi, x = .cap c a (some (lo, hi)) → ExpSets L lo ∧ ExpSets L hi) → Costs n (scopePat.go env off rep opt ns i facts caps bound) ((ns.map PNode.weight).sum * (L + 7)) fun r => CapsOk n r.2.1
  | [], _, _, _, _, hc, _ => .pure hc
  | x :: ns, i, facts, caps, bound, hc, hL => by
    have := x.weight_pos
    unfold scopePat.go
    refine (Costs.tick ((scopeNode_costs he rep opt off facts hc bound i x (hL x List.mem_cons_self)).bind (m := (ns.map PNode.weight).sum * (L + 7)) fun r hr =>
      scopeGo_costs he rep opt off ns (i + 1) _ r.1 r.2 hr fun y hy => hL y (List.mem_cons_of_mem _ hy))).le ?_
    simp only [List.map_cons, List.sum_cons, Nat.add_mul, Nat.mul_add]; omega

theorem scopeMarks_costs (p : Pat) : Costs n (scopeMarks p) p.size := by
  unfold scopeMarks
  simp only [Std.Legacy.Range.forIn_eq_forIn_range']
  refine ((Costs.forIn (c := fun _ => 1) (fun _ => True) (fun i _ b _ => Costs.tick_pure ⟨_, rfl, trivial⟩) trivial).bind (m := 0) fun _ _ => .ite (fun _ => .pure trivial) fun _ => .throw).le ?_
  rw [sum_map_one]; simp [Std.Legacy.Range.size]

/-- **Scope and kinds of a pattern**: a constant for each node, character and node of its ranges. -/
theorem scopePat_costs {env : Env} (he : FnsThere n env) (p : Pat) (bound : Std.HashSet String) (off : Nat) {L : Nat} (hL : PatSets L p) : Costs n (scopePat env p bound off) (p.weight * (L + 8)) fun r => CapsOk n r.2.1 := by
  have h1 := sumOf_size PNode.weight PNode.weight_pos p
  unfold scopePat
  refine ((scopeMarks_costs p).bind (m := p.weight * (L + 7)) fun r _ => scopeGo_costs he r.1 r.2 off p.toList 0 _ #[] bound (fun c hc => absurd hc (by simp)) fun x hx => hL x (Array.mem_toList_iff.mp hx)).le ?_
  unfold Pat.weight
  simp only [Nat.mul_add]; omega

/-! ## Size, core and automaton -/

/-- **The charge of a use** pays for its ranges and the nodes of its core, and leaves four steps for each pair. -/
theorem sizePat_gains (env : Env) (f : PFacts) {caps : Array Cap} (hc : CapsOk n caps) (off : Nat) : Gains n (sizePat env f caps off) (4 * f.pairs) fun _ => True := by
  have one : ∀ E : End, EndOk n E.body E.weight → Costs n (constant E.body E.free E.weight env.unit off) 0 := fun E h => constant_costs (k := stepsOf E.body) ⟨Nat.le_refl _, h.1⟩ E.free h.2.1 h.2.2 env.unit off
  intro s hs hn
  unfold sizePat
  refine Exec.ite (fun _ => Exec.bind (Exec.throw (PaidBy.refl hs).spent)) fun _ => ?_
  refine chargeBoth_gains (m := f.nodes) ?_ (by omega) s hs hn
  refine (Costs.tick (m := 0) ?_).le (Nat.le_refl _)
  refine Costs.get fun s0 => ?_
  rw [← Array.forIn_toList]
  refine Costs.bind0 (P := fun _ => True) (Costs.forIn0 (fun c hcm b => ?_) _) fun st _ => Costs.get fun s1 => Costs.pure trivial
  cases hr : c.range with
  | none => exact .pure ⟨_, rfl, trivial⟩
  | some lh =>
    obtain ⟨lo, hi⟩ := lh
    obtain ⟨h1, h2⟩ := hc c (Array.mem_toList_iff.mp hcm) lo hi hr
    refine (one lo h1).bind0 fun a _ => (one hi h2).bind0 fun b _ => ?_
    dsimp only
    repeat' split
    all_goals exact .pure ⟨_, rfl, trivial⟩

theorem buildNode_costs (env : Env) (ranges : Array (Option (Int × Int))) (next : Nat) (checks : Array PCheck) (caps : Array Nat) (x : PNode) : Costs n (buildNode env ranges next checks caps x) x.weight := by
  cases x with
  | lit x => exact (Costs.tick_pure trivial).le (by simp only [PNode.weight]; omega)
  | name y =>
    unfold buildNode
    dsimp only
    split
    · exact Costs.tick_pure trivial
    · exact .pure trivial
  | _ => exact .pure trivial

theorem buildPat_costs (env : Env) (p : Pat) (ranges : Array (Option (Int × Int))) (first : Nat) : Costs n (buildPat env p ranges first) (2 * p.weight) := by
  have go : ∀ (ns : List PNode) (cores : Array Core) (next : Nat) (checks : Array PCheck) (caps : Array Nat), Costs n (buildPat.go env ranges ns cores next checks caps) (2 * (ns.map PNode.weight).sum) := by
    intro ns
    induction ns with
    | nil => intros; exact .pure trivial
    | cons x ns ih =>
      intro cores next checks caps
      have := x.weight_pos
      unfold buildPat.go
      exact (Costs.tick ((buildNode_costs env ranges next checks caps x).bind fun r _ => ih _ _ _ _)).le (by simp only [List.map_cons, List.sum_cons]; omega)
  exact go _ _ _ _ _

/-- **The automaton of a use** is paid by its pairs. -/
theorem autoOf_costs {B : Built} {p r : Nat} (h : B.core.sets.length ≤ p) (u o : Nat) : Costs n (autoOf B u o) (4 * (p * (p + r)) + 1) := by
  unfold autoOf
  split
  · next x hx =>
    refine (Costs.tick_pure trivial).le ?_
    have hA : x.1 = B.core.auto := by obtain ⟨A, w⟩ := x; exact (patAuto_ok hx).1
    have hs : x.1.size ≤ p := by rw [hA, auto_size]; exact h
    refine Nat.le_trans (Nat.mul_le_mul (Nat.succ_le_succ hs) (Nat.succ_le_succ hs)) ?_
    show (p + 1) * (p + 1) ≤ _
    have h1 : p * p ≤ p * (p + r) := Nat.mul_le_mul_left _ (Nat.le_add_right _ _)
    have h2 : p ≤ p * p := by cases p with
      | zero => exact Nat.le_refl _
      | succ p => exact Nat.le_mul_of_pos_left _ (Nat.succ_pos _)
    simp only [Nat.add_mul, Nat.mul_add, Nat.one_mul, Nat.mul_one] at *; omega
  · exact .bad
  · exact .throw

/-! ## Named patterns -/

/-- The sets of conditions. -/
def CondSets (L : Nat) (cs : Array Cond) : Prop := ∀ c ∈ cs, match c.body with
  | .is _ p => PatSets L p
  | .expr e => ExpSets L e

theorem Cond.weight_pos (c : Cond) : 1 ≤ c.weight := by unfold Cond.weight; omega

theorem patConds_costs {env : Env} (he : FnsThere n env) (k : Names) {L : Nat} : ∀ (conds : List Cond) (cs : Array (PCond × Nat)), (∀ c ∈ conds, match c.body with
      | .is _ p => PatSets L p
      | .expr e => ExpSets L e) → (∀ x ∈ cs, EndOk n x.1.body x.2) →
    Costs n (patConds env k conds cs) ((conds.map Cond.weight).sum * (L + 5)) fun r => ∀ x ∈ r, EndOk n x.1.body x.2
  | [], _, _, h => .pure h
  | c :: conds, cs, hL, h => by
    have hw := c.weight_pos
    have hc := hL c List.mem_cons_self
    unfold patConds
    split
    · exact .bad
    · next e hb =>
      rw [hb] at hc
      have hwe : e.weight + 1 ≤ c.weight := by unfold Cond.weight; rw [hb]; show e.weight + 1 ≤ 1 + e.weight + _; omega
      refine ((resolveExp_costs (sc := { slots := k.names, fns := env.fns }) he e env.unit c.off hc).bind (m := 2 * e.weight + 1 + (conds.map Cond.weight).sum * (L + 5)) fun r hr => ?_).le ?_
      · obtain ⟨b, w⟩ := r
        refine (kindOf_costs hr.fits k.slots env.unit c.off).bind fun r _ => ?_
        obtain ⟨kd, free⟩ := r
        exact Costs.need.bind0 fun _ _ => patConds_costs he k conds _ (fun d hd => hL d (List.mem_cons_of_mem _ hd)) fun x hx => by
          rcases Array.mem_push.mp hx with hx | rfl
          · exact h x hx
          · exact hr.ok
      · have := Nat.mul_le_mul_right (L + 5) hwe
        simp only [List.map_cons, List.sum_cons, Nat.add_mul, Nat.mul_add] at *; omega

theorem condTexts_weight (cs : Array Cond) : sumOf String.length (condTexts cs) ≤ sumOf Cond.weight cs := by
  have : ∀ l : List Cond, ((l.filterMap (·.msg)).map String.length).sum ≤ (l.map Cond.weight).sum := by
    intro l
    induction l with
    | nil => exact Nat.le_refl _
    | cons c l ih =>
      simp only [List.filterMap_cons, List.map_cons, List.sum_cons]
      split
      · omega
      · next m hm =>
        have : m.length ≤ c.weight := by unfold Cond.weight; rw [hm]; show _ ≤ _ + (1 + m.length); omega
        simp only [List.map_cons, List.sum_cons]; omega
  unfold sumOf condTexts
  rw [Array.toList_filterMap]; exact this _

/-- **A named pattern**: a constant for what it was written with, the sorting of its sets included, and for what it is charged. -/
theorem loadPat_costs {env : Env} {named : Array PTree} (hn : EnvOk env named) (he : FnsThere n env) (off : Nat) (body : Pat) (conds : Array Cond) {L : Nat} (hL : PatSets L body) (hc : CondSets L conds) :
    Costs n (loadPat env off body conds) (body.weight * (L + 10) + sumOf Cond.weight conds * (L + 6) + 1) := by
  unfold loadPat
  refine ((scopePat_costs he body {} off hL).known.bind (m := 2 * body.weight + sumOf Cond.weight conds * (L + 6) + 1) fun r hr => ?_).le (by simp only [Nat.mul_add]; omega)
  obtain ⟨facts, caps, taken⟩ := r
  obtain ⟨hcaps, s1, t1, h1⟩ := hr
  dsimp only at hcaps ⊢
  refine ((patConds_costs he _ conds.toList #[] (fun c hc' => hc c (Array.mem_toList_iff.mp hc')) (by simp)).bind (m := 2 * body.weight + sumOf Cond.weight conds + 1) fun cs hcs => ?_).le (by unfold sumOf; simp only [Nat.mul_add]; omega)
  refine (((textsOk_costs (condTexts conds) env.unit off).le (condTexts_weight conds)).bind (m := 2 * body.weight + 1) fun _ _ => (textsShort_costs _ _ _).bind0 fun _ _ => ?_).le (by omega)
  refine (sizePat_gains env facts.back! hcaps off).known.bind fun r hr => ?_
  obtain ⟨ranges, unfit, own⟩ := r
  obtain ⟨_, s2, t2, h2⟩ := hr
  dsimp only
  refine .get fun s0 => ?_
  simp only [Std.Legacy.Range.forIn_eq_forIn_range']
  refine (Costs.forIn0 (fun i _ b => .pure ⟨_, rfl, trivial⟩) _).bind0 fun st _ => ?_
  rw [← Array.forIn_toList]
  refine (Costs.forIn0 (fun x hx b => ?_) _).bind0 fun st' _ => .get fun s1 => ?_
  · -- The nodes charged for a condition pay for compiling it.
    have hx' := hcs x (Array.mem_toList_iff.mp hx)
    refine Costs.charge (((valueOf_costs (k := 300 * x.2) ⟨hx'.2.2, hx'.1⟩ _ _ _ _ _ _).bind (m := 0) fun _ _ => .pure ⟨_, rfl, trivial⟩).le ?_)
    have := hx'.2.1; have := hx'.2.2; omega
  · have tail : ∀ (g : Built → Auto × Nat → PDef × Use), Costs n (do
        let B ← buildPat env body ranges (if (!conds.isEmpty) = true then 1 else 0)
        let r ← autoOf B env.unit off
        pure (g B r) : RM (PDef × Use)) (2 * body.weight + 1 + 4 * facts.back!.pairs) := fun g => by
      refine ((buildPat_costs env body ranges _).known.bind (m := 4 * facts.back!.pairs + 1) fun B hB => ?_).le (by omega)
      obtain ⟨_, s3, t3, h3⟩ := hB
      obtain ⟨_, u2, u3, u4, _⟩ := use_counts hn h1 h2 h3
      exact ((autoOf_costs (r := facts.back!.runs) (Nat.le_trans u4 (Nat.le_of_eq u2.symm)) env.unit off).bind (m := 0) fun _ _ => .pure trivial).le (Nat.le_refl _)
    split
    · exact .bad_bind
    · exact tail _

end Haus.Compiled
