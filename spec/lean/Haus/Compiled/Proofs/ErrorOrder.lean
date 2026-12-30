import Haus.Compiled.Proofs.Expansion
import Haus.Compiled.Proofs.RuleMeaning

/-!
# Ambiguity comes before the steps for each character (rules.md §8.2)

The patterns of *every* clause of a type's rule are checked (step 5) before
the steps for each character of any clause are compared with the limit (step
6). So a rule with an ambiguous pattern, wherever it stands, is
`rule-invalid`, never `rule-too-large`, once steps 1 to 4 have passed
(`loadRule_ambiguous`). Ambiguity is that of rules.md §5.5: two readings of
one text in the expansion of the pattern as it is written.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-! ## The steps of a rule -/

/-- Steps 1 to 4 of a type's rule: its place; scope and kinds; sizes; intervals. They leave its clauses compiled. -/
def rulePlaced (env : Env) (T : Types) (k : Nat) (td : TypeDef) (r : Rule) : RM (Array KClause × Array SClause) := do
  let binds ← placeRule T env.unit k td r
  let mut kinded : Array KClause := #[]
  for (c, bs) in r.clauses.zip binds do
    let items ← kindClause env c bs
    kinded := kinded.push { clause := c, binds := bs, items }
  let texts := r.clauses.foldl (fun ts c => match c with
    | .tag _ m _ => ts ++ m.toArray
    | .case _ cs _ => ts ++ condTexts cs) #[r.source]
  textsOk texts env.unit r.off
  textsShort texts env.unit r.off
  let mut compiled : Array SClause := #[]
  for kc in kinded do
    let sc ← sizeClause env td.off kc
    compiled := compiled.push sc
  if let some e := compiled.foldl (fun (u : Option String) sc => u <|> sc.unfit) none then badRule env.unit td.off e
  return (kinded, compiled)

/-- Steps 5 and 6: the patterns of every clause, then the steps for each character of every clause. -/
def rulePatterns (env : Env) (k : Nat) (r : Rule) (kinded : Array KClause) (compiled : Array SClause) : RM TRule := do
  let tagOps := compiled.foldl (fun n sc => if sc.clause matches .tag _ _ _ then sc.st.ops else n) 0
  let caseOps := compiled.foldl (fun n sc => if sc.clause matches .tag _ _ _ then n else max n sc.st.ops) 0
  let mut st : TRule × Array Nat := ({ d := k, ops := max tagOps caseOps }, #[])
  for sc in compiled do st ← addClause env st sc
  let (rule, widths) := st
  ownSteps rule env.unit r.clauses
  let offs := r.clauses.foldl (fun (m : Std.HashMap String Nat) c => match c with | .case b _ off => m.insert b.tag off | .tag _ _ _ => m) {}
  return { rule with uses := usesOf kinded widths, offs }

/-- `loadRule` is these steps, one after the other. -/
theorem loadRule_steps (env : Env) (T : Types) (k : Nat) (td : TypeDef) (r : Rule) :
    loadRule env T k td r = rulePlaced env T k td r >>= fun x => rulePatterns env k r x.1 x.2 := by
  unfold loadRule rulePlaced
  dsimp only
  simp only [bind_assoc]
  refine bind_congr fun binds => bind_congr fun kinded => bind_congr fun _ => bind_congr fun _ => bind_congr fun compiled => ?_
  generalize Array.foldl (fun (u : Option String) (sc : SClause) => u <|> sc.unfit) none compiled = u
  cases u with
  | none => rfl
  | some e => simp only [bind_assoc]; rfl

/-! ## Errors -/

/-- Every error of `x` has a code of `S`. -/
def Raises {σ α : Type} (S : Code → Prop) (x : M σ α) : Prop := ∀ s e s', x s = .error e s' → S e.code

theorem Raises.pure {σ α : Type} {S : Code → Prop} {a : α} : Raises S (Pure.pure a : M σ α) := fun _ _ _ h => by cases h
theorem Raises.tick {σ : Type} {S : Code → Prop} {n : Nat} : Raises S (tick n : M σ Unit) := fun _ _ _ h => by cases h
theorem Raises.bad {σ α : Type} {S : Code → Prop} (h : S .ruleInvalid) {u o : Nat} {r : String} : Raises S (badRule u o r : M σ α) :=
  fun _ _ _ h' => by cases h'; exact h

theorem Raises.bind {σ α β : Type} {S : Code → Prop} {x : M σ α} {f : α → M σ β} (hx : Raises S x) (hf : ∀ a, Raises S (f a)) : Raises S (x >>= f) := by
  intro s e s' h
  simp only [Bind.bind, EStateM.bind] at h
  cases hr : x s with
  | ok a t => rw [hr] at h; exact hf a _ _ _ h
  | error e' t => rw [hr] at h; cases h; exact hx _ _ _ hr

theorem Raises.ite {σ α : Type} {S : Code → Prop} {c : Prop} [Decidable c] {x y : M σ α} (hx : Raises S x) (hy : Raises S y) : Raises S (if c then x else y) := by
  split
  · exact hx
  · exact hy

theorem Raises.forIn {σ α β : Type} {S : Code → Prop} {f : α → β → M σ (ForInStep β)} (hf : ∀ a b, Raises S (f a b)) :
    ∀ (l : List α) (b : β), Raises S (ForIn.forIn l b f : M σ β)
  | [], b => by rw [List.forIn_nil]; exact .pure
  | a :: l, b => by
    rw [List.forIn_cons]
    refine .bind (hf a b) fun r => ?_
    cases r with
    | done b => exact .pure
    | yield b => exact Raises.forIn hf l b

/-- The codes of step 5: a pattern that is ambiguous or no tag, or one that isn't well formed, which never comes (`patAuto`). -/
def PatternCode (c : Code) : Prop := c = .ruleInvalid ∨ c = .outOfFuel

theorem autoOf_raises (B : Built) (u o : Nat) : Raises PatternCode (autoOf B u o) := by
  unfold autoOf
  split
  · exact .bind .tick fun _ => .pure
  · exact .bad (.inl rfl)
  · exact fun _ _ _ h => by cases h; exact .inr rfl

theorem patClause_raises (env : Env) (sc : SClause) : Raises PatternCode (patClause env sc) := by
  unfold patClause
  dsimp only
  rw [← Array.forIn_toList]
  refine .bind (.forIn (fun it st => .bind .tick fun _ => ?_) _ _) fun _ => .pure
  cases it with
  | expr _ _ _ => exact .pure
  | is a B _ _ _ _ =>
    have inv : PatternCode .ruleInvalid := Or.inl rfl
    refine .bind (autoOf_raises _ _ _) fun r => ?_
    repeat' split
    all_goals first
      | exact .pure
      | exact .bind (.bad inv) fun _ => .pure

theorem addClause_raises (env : Env) (st : TRule × Array Nat) (sc : SClause) : Raises PatternCode (addClause env st sc) := by
  unfold addClause
  refine .bind (patClause_raises _ _) fun r => ?_
  dsimp only
  have fin : ∀ c its ms ns tk, Raises PatternCode (finish c its ms ns tk) := fun _ _ _ _ _ => by
    unfold finish; exact .bind .tick fun _ => .pure
  split <;> exact .bind (fin _ _ _ _ _) fun _ => .pure

/-! ## Every pattern of a rule comes to step 5 -/

/-- A clause has `p` among the patterns it is matched with: expanded, in the names `env`. -/
def Expands (env : Env) (out : Array CItem') (p : Pat) : Prop :=
  ∃ a B b cs co m, CItem'.is a B b cs co m ∈ out ∧ ∃ ranges s s', buildPat env p ranges 0 s = .ok B s'

theorem Expands.mono {env : Env} {out out' : Array CItem'} {p : Pat} (h : Expands env out p) (hs : ∀ x ∈ out, x ∈ out') : Expands env out' p := by
  obtain ⟨a, B, b, cs, co, m, h1, h2⟩ := h
  exact ⟨a, B, b, cs, co, m, hs _ h1, h2⟩

theorem sizeItem_out {env : Env} {isTag : Bool} {sz sz' : SizeSt} {it : KItem} {s s' : LoadSt FileSt}
    (h : sizeItem env isTag sz it s = .ok sz' s') : (∀ x ∈ sz.out, x ∈ sz'.out) ∧ ∀ x, it.use? = some x → Expands env sz'.out x.1 := by
  cases it with
  | expr body free w fs msg off =>
    simp only [sizeItem] at h
    obtain ⟨_, _, _, h⟩ := bind_ok h
    obtain ⟨_, _, _, h⟩ := bind_ok h
    obtain ⟨_, _, _, h⟩ := bind_ok h
    obtain ⟨rfl, _⟩ := pure_ok h
    exact ⟨fun x hx => Array.mem_push_of_mem _ hx, fun x hx => by simp [KItem.use?] at hx⟩
  | is a p f caps bound msg off =>
    have key : ∀ {t : LoadSt FileSt}, (do
        let (ranges, e, _) ← sizePat env f caps off
        if sz.st.ops + f.ops + 1 > maxOps isTag then tooLarge env.unit off s!"more than {maxOps isTag} operations for one value"
        let B ← buildPat env p ranges
        if B.checks.foldl (fun n ch => n + ch.ops) caps.size > f.ops then
          throw { code := .outOfFuel, reason := "operations of a match", unit := env.unit, off }
        let st := { sz.st with ops := sz.st.ops + f.ops + 1 }
        let (vs, st) := st.addCaps (some a) ((List.range caps.size).map fun i => capIv (ranges.getD i none)) #[]
        let own := (caps.zip vs).mapIdx fun i (c, v) => (B.caps[i]!, c.range.isSome, v)
        let (checks, st) ← useChecks (some a) env.unit off B.checks.toList st #[]
        let out := sz.out.push (.is sz.slots[a]! B bound checks own msg)
        return { unfit := sz.unfit <|> e, st, slots := sz.slots ++ vs, calls := sz.calls, out } : RM SizeSt) t = .ok sz' s' →
        (∀ x ∈ sz.out, x ∈ sz'.out) ∧ Expands env sz'.out p := by
      intro t h
      obtain ⟨⟨ranges, e, _⟩, _, _, h⟩ := bind_ok h
      replace h := tooLarge_ite h
      obtain ⟨B, _, hB, h⟩ := bind_ok h
      by_cases hc : B.checks.foldl (fun n ch => n + ch.ops) caps.size > f.ops
      · rw [ite_eq_left hc] at h; obtain ⟨_, _, h, _⟩ := bind_ok h; cases h
      rw [ite_eq_right hc] at h
      obtain ⟨_, _, _, h⟩ := bind_ok h
      obtain ⟨rfl, _⟩ := pure_ok h
      exact ⟨fun x hx => Array.mem_push_of_mem _ hx, ⟨_, B, _, _, _, _, Array.mem_push_self, ranges, _, _, hB⟩⟩
    have fin : (∀ x ∈ sz.out, x ∈ sz'.out) ∧ Expands env sz'.out p := by
      simp only [sizeItem] at h
      split at h
      · obtain ⟨_, _, _, h⟩ := bind_ok h; exact key h
      · exact key h
    exact ⟨fin.1, fun x hx => by simp only [KItem.use?, Option.some.injEq] at hx; subst hx; exact fin.2⟩

theorem sizeClause_out {env : Env} {tdOff : Nat} {kc : KClause} {s s' : LoadSt FileSt} {sc : SClause}
    (h : sizeClause env tdOff kc s = .ok sc s') : ∀ x ∈ itemUses kc.items.toList, Expands env sc.out x.1 := by
  have key : ∀ (its : List KItem) {b b' : SizeSt} {isTag : Bool} {s s' : LoadSt FileSt}, sizeItems env isTag tdOff its b s = .ok b' s' →
      (∀ x ∈ b.out, x ∈ b'.out) ∧ ∀ x ∈ itemUses its, Expands env b'.out x.1 := by
    intro its
    induction its with
    | nil =>
      intro b b' isTag s s' h
      obtain ⟨rfl, _⟩ := pure_ok h
      exact ⟨fun _ h => h, fun x hx => by simp [itemUses] at hx⟩
    | cons it its ih =>
      intro b b' isTag s s' hr
      unfold sizeItems at hr
      obtain ⟨_, _, _, hr⟩ := bind_ok hr
      obtain ⟨sz, _, h1, hr⟩ := bind_ok hr
      obtain ⟨g1, g2⟩ := sizeItem_out h1
      obtain ⟨g3, g4⟩ := ih (tooLarge_ite hr)
      refine ⟨fun x hx => g3 x (g1 x hx), fun x hx => ?_⟩
      rw [show it :: its = [it] ++ its from rfl, itemUses_append] at hx
      rcases List.mem_append.mp hx with hx | hx
      · simp only [itemUses, List.mem_filterMap, List.mem_singleton] at hx
        obtain ⟨y, rfl, hu⟩ := hx
        exact (g2 x hu).mono g3
      · exact g4 x hx
  unfold sizeClause at h
  dsimp only at h
  obtain ⟨sz, _, h1, h⟩ := bind_ok h
  obtain ⟨rfl, _⟩ := pure_ok (tooLarge_ite h)
  exact (key _ h1).2

/-- After steps 1 to 4 every pattern that a rule uses is expanded in one of its clauses. -/
theorem rulePlaced_expands {env : Env} {T : Types} {k : Nat} {td : TypeDef} {r : Rule} {s s' : LoadSt FileSt} {kinded : Array KClause} {compiled : Array SClause}
    (h : rulePlaced env T k td r s = .ok (kinded, compiled) s') : ∀ p ∈ r.patterns, ∃ sc ∈ compiled, Expands env sc.out p := by
  unfold rulePlaced at h
  dsimp only at h
  obtain ⟨binds, _, h1, h⟩ := bind_ok h
  have hsz := placeRule_size h1
  obtain ⟨kinded', _, h2, h⟩ := bind_ok h
  obtain ⟨_, _, _, h⟩ := bind_ok h
  obtain ⟨_, _, _, h⟩ := bind_ok h
  obtain ⟨compiled', _, h3, h⟩ := bind_ok h
  have e : kinded' = kinded ∧ compiled' = compiled := by
    generalize Array.foldl (fun (u : Option String) (sc : SClause) => u <|> sc.unfit) none compiled' = u at h
    cases u with
    | some e => exact (badRule_bind h).elim
    | none => obtain ⟨h, _⟩ := pure_ok h; simp only [Prod.mk.injEq] at h; exact h
  obtain ⟨rfl, rfl⟩ := e
  have k2 : kinded'.toList.map (fun kc => (kc.clause, kc.binds)) = (r.clauses.zip binds).toList ∧
      ∀ kc ∈ kinded', (itemUses kc.items.toList).map (·.1) = kc.clause.patterns := by
    refine forIn_array_inv (Inv := fun pre (ks : Array KClause) => ks.toList.map (fun kc => (kc.clause, kc.binds)) = pre ∧
      ∀ kc ∈ ks, (itemUses kc.items.toList).map (·.1) = kc.clause.patterns) ?_ ⟨rfl, by simp⟩ h2
    rintro pre ⟨c, bs⟩ ks s r s' ⟨hi1, hi2⟩ hr
    obtain ⟨items, _, h4, hr⟩ := bind_ok hr
    obtain ⟨rfl, -⟩ := pure_ok hr
    refine ⟨_, rfl, by simp [hi1], fun kc hkc => ?_⟩
    rcases Array.mem_push.mp hkc with hkc | rfl
    · exact hi2 kc hkc
    · exact (kindClause_ok h4).1
  have k3 : ∀ kc ∈ kinded'.toList, ∃ sc ∈ compiled', ∀ x ∈ itemUses kc.items.toList, Expands env sc.out x.1 := by
    refine forIn_array_inv (Inv := fun pre (cs : Array SClause) => ∀ kc ∈ pre, ∃ sc ∈ cs, ∀ x ∈ itemUses kc.items.toList, Expands env sc.out x.1) ?_ (by simp) h3
    intro pre kc cs s r s' hi hr
    obtain ⟨sc, _, h4, hr⟩ := bind_ok hr
    obtain ⟨rfl, -⟩ := pure_ok hr
    refine ⟨_, rfl, fun kc' hkc => ?_⟩
    rcases List.mem_append.mp hkc with hkc | hkc
    · obtain ⟨sc', g1, g2⟩ := hi kc' hkc; exact ⟨sc', Array.mem_push_of_mem _ g1, g2⟩
    · rw [List.mem_singleton.mp hkc]; exact ⟨sc, Array.mem_push_self, sizeClause_out h4⟩
  have hclauses : kinded'.toList.map (·.clause) = r.clauses.toList := by
    have := congrArg (List.map Prod.fst) k2.1
    rw [List.map_map] at this
    rw [show (fun kc : KClause => kc.clause) = Prod.fst ∘ fun kc => (kc.clause, kc.binds) from rfl, this, Array.toList_zip,
      List.map_fst_zip (by simp [hsz])]
  intro p hp
  unfold Rule.patterns at hp
  rw [← hclauses, List.mem_flatMap] at hp
  obtain ⟨c, hc, hp⟩ := hp
  obtain ⟨kc, hkc, rfl⟩ := List.mem_map.mp hc
  rw [← k2.2 kc (Array.mem_toList_iff.mp hkc)] at hp
  obtain ⟨x, hx, rfl⟩ := List.mem_map.mp hp
  obtain ⟨sc, g1, g2⟩ := k3 kc hkc
  exact ⟨sc, g1, g2 x hx⟩

/-- A clause passes step 5 only when its patterns are unambiguous. -/
theorem patClause_unambiguous {env : Env} {sc : SClause} {s s' : LoadSt FileSt} {x : Array Matcher × Std.HashMap Nat Nat × Array Nat}
    (h : patClause env sc s = .ok x s') {p : Pat} (hp : Expands env sc.out p) : Unambiguous (Spec.expansion env p 0).numbered := by
  obtain ⟨a, B, b, cs, co, m, h1, ranges, t, t', hB⟩ := hp
  unfold patClause at h
  dsimp only at h
  obtain ⟨st, _, h2, _⟩ := bind_ok h
  have key : ∀ it ∈ sc.out.toList, ∀ a B b cs co m, it = .is a B b cs co m → ∃ r, patAuto B = .ok r := by
    refine forIn_array_inv (Inv := fun pre _ => ∀ it ∈ pre, ∀ a B b cs co m, it = .is a B b cs co m → ∃ r, patAuto B = .ok r) ?_ (by simp) h2
    intro pre it st s r s' hi hr
    obtain ⟨_, _, _, hr⟩ := bind_ok hr
    have more : (∀ a B b cs co m, it = CItem'.is a B b cs co m → ∃ r, patAuto B = .ok r) →
        ∀ x ∈ pre ++ [it], ∀ a B b cs co m, x = .is a B b cs co m → ∃ r, patAuto B = .ok r := by
      intro hit x hx
      rcases List.mem_append.mp hx with hx | hx
      · exact hi x hx
      · rw [List.mem_singleton.mp hx]; exact hit
    cases it with
    | expr r fl msg =>
      obtain ⟨rfl, _⟩ := pure_ok hr
      exact ⟨_, rfl, more fun _ _ _ _ _ _ h => by cases h⟩
    | is a B b cs co m =>
      dsimp only at hr
      obtain ⟨⟨A, w⟩, _, h3, hr⟩ := bind_ok hr
      have hB : ∀ a' B' b' cs' co' m', CItem'.is a B b cs co m = .is a' B' b' cs' co' m' → ∃ r, patAuto B' = .ok r := by
        intro _ _ _ _ _ _ h; cases h; exact ⟨_, autoOf_ok h3⟩
      dsimp only at hr
      cases hcl : sc.clause with
      | case _ _ _ => rw [hcl] at hr; obtain ⟨rfl, _⟩ := pure_ok hr; exact ⟨_, rfl, more hB⟩
      | tag _ _ _ => rw [hcl] at hr; obtain ⟨rfl, _⟩ := pure_ok (badRule_ite hr); exact ⟨_, rfl, more hB⟩
  obtain ⟨⟨A, w⟩, h3⟩ := key _ (Array.mem_toList_iff.mpr h1) _ _ _ _ _ _ rfl
  exact patAuto_expansion hB h3

/--
**Ambiguity first** (rules.md §8.2): when steps 1 to 4 of a type's rule pass
and a pattern of any of its clauses is ambiguous, two readings of one text in
its expansion (§5.5), loading the rule fails with an error of step 5, never
with `rule-too-large`: whatever the steps for each character of any clause
are. The error is `rule-invalid`; the other code says that a pattern isn't
well formed, a check of the model on itself (`patAuto`).
-/
theorem loadRule_ambiguous {env : Env} {T : Types} {k : Nat} {td : TypeDef} {r : Rule} {s s1 : LoadSt FileSt} {x : Array KClause × Array SClause}
    (h : rulePlaced env T k td r s = .ok x s1) {p : Pat} (hp : p ∈ r.patterns) (ha : ¬ Unambiguous (Spec.expansion env p 0).numbered) :
    ∃ e s', loadRule env T k td r s = .error e s' ∧ (e.code = .ruleInvalid ∨ e.code = .outOfFuel) := by
  obtain ⟨kinded, compiled⟩ := x
  obtain ⟨sc, h1, h2⟩ := rulePlaced_expands h p hp
  rw [loadRule_steps]
  simp only [bind, EStateM.bind, h]
  unfold rulePatterns
  dsimp only
  rw [← Array.forIn_toList]
  generalize hst : (({ d := k, ops := _ }, #[]) : TRule × Array Nat) = st0
  have loop : ∃ e s', (forIn compiled.toList st0 (fun sc st => do let st ← addClause env st sc; pure (ForInStep.yield st)) : RM (TRule × Array Nat)) s1 = .error e s' ∧ PatternCode e.code := by
    cases hr : (forIn compiled.toList st0 (fun sc st => do let st ← addClause env st sc; pure (ForInStep.yield st)) : RM (TRule × Array Nat)) s1 with
    | error e s' => exact ⟨e, s', rfl, Raises.forIn (fun sc st => .bind (addClause_raises env st sc) fun _ => .pure) _ _ _ _ _ hr⟩
    | ok st' s' =>
      -- The loop ends only when each of its patterns has passed.
      exfalso
      refine ha ?_
      have key := forIn_mem (Inv := fun pre _ _ => ∀ sc ∈ pre, ∃ t x t', patClause env sc t = .ok x t') (fun pre sc _ st t r t' hi hr => by
        obtain ⟨st1, _, h3, hr⟩ := bind_ok hr
        obtain ⟨rfl, _⟩ := pure_ok hr
        refine ⟨_, rfl, fun sc' hsc => ?_⟩
        rcases List.mem_append.mp hsc with hsc | hsc
        · exact hi sc' hsc
        · rw [List.mem_singleton.mp hsc]
          unfold addClause at h3
          obtain ⟨y, t1, h4, _⟩ := bind_ok h3
          exact ⟨_, y, t1, h4⟩) (by simp) hr
      obtain ⟨t, y, t', h3⟩ := key sc (Array.mem_toList_iff.mpr h1)
      exact patClause_unambiguous h3 h2
  obtain ⟨e, s', h3, h4⟩ := loop
  exact ⟨e, s', by simp only [bind, EStateM.bind] at h3 ⊢; rw [h3], h4⟩

end Haus.Compiled
