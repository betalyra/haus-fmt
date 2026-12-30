import Haus.Compiled.Load
import Haus.Compiled.Proofs.Counts

/-!
# The counts of a file's patterns (rules.md §7.3)

`Counts.lean` says what `scopePat`, `sizePat` and `buildPat` count, for names
that stand for what they should (`EnvOk`). Here: `loadRules`, the function
that loads the rules of a file, only ever has such names.

* `loadChars_maximal`: a character set defined has its maximal runs;
* `FileEnv`: the names after the first definitions of a file, and the trees
  of its named patterns, each read with the names before it;
  `FileEnv.ok`: they are `EnvOk`;
* `loadRule_counts`: the uses of a type's rule that loads, one for each
  pattern its clauses use, have the counts of rules.md §7.3;
* `loadRules_counts`: so do all uses of a file whose rules load, those of
  its named patterns and those of its types' rules.
-/

namespace Haus.Compiled
open Haus Haus.RuleLang

/-- What a loop that never stops early keeps: `Inv` of the elements taken and what it has built. -/
theorem forIn_inv {σ α β : Type} {f : α → β → M σ (ForInStep β)} (Inv : List α → β → Prop)
    (hf : ∀ pre a b s r s', Inv pre b → f a b s = .ok r s' → ∃ b', r = .yield b' ∧ Inv (pre ++ [a]) b') :
    ∀ (l pre : List α) (b b' : β) (s s' : LoadSt σ), Inv pre b → (forIn l b f : M σ β) s = .ok b' s' → Inv (pre ++ l) b'
  | [], pre, b, b', s, s', h, hr => by
    rw [List.forIn_nil] at hr
    obtain ⟨rfl, -⟩ := pure_ok hr
    simpa using h
  | a :: l, pre, b, b', s, s', h, hr => by
    rw [List.forIn_cons] at hr
    obtain ⟨r, t, h1, hr⟩ := bind_ok hr
    obtain ⟨c, rfl, h2⟩ := hf pre a b s r t h h1
    have := forIn_inv Inv hf l (pre ++ [a]) c b' t s' h2 hr
    simpa using this

theorem forIn_array_inv {σ α β : Type} {f : α → β → M σ (ForInStep β)} (Inv : List α → β → Prop)
    (hf : ∀ pre a b s r s', Inv pre b → f a b s = .ok r s' → ∃ b', r = .yield b' ∧ Inv (pre ++ [a]) b')
    {xs : Array α} {b b' : β} {s s' : LoadSt σ} (h : Inv [] b) (hr : (forIn xs b f : M σ β) s = .ok b' s') :
    Inv xs.toList b' := by
  rw [← Array.forIn_toList] at hr
  exact forIn_inv Inv hf xs.toList [] b b' s s' h hr

theorem runOf_proper {a b : String} {r : Nat × Nat} (h : runOf a b = some r) : r.1 ≤ r.2 := by
  unfold runOf at h
  split at h
  · dsimp only at h
    split at h
    · next hc =>
      cases h
      simp only [Bool.and_eq_true, decide_eq_true_eq] at hc
      exact Char.le_def.mp hc.2
    · cases h
  · cases h

/-- **A character set that loads has the maximal runs of what its items hold.** -/
theorem loadChars_maximal {env : Env} {named : Array PTree} (he : EnvOk env named) {items : Array CItem} {off : Nat}
    {s s' : LoadSt FileSt} {S : CharSet} (h : loadChars env items off s = .ok S s') : Maximal S := by
  unfold loadChars at h
  dsimp only at h
  obtain ⟨⟨parts, runs⟩, _, h1, h⟩ := bind_ok h
  obtain ⟨_, _, _, h⟩ := bind_ok h
  obtain ⟨_, _, _, h⟩ := bind_ok h
  obtain ⟨rfl, -⟩ := pure_ok h
  have key := forIn_array_inv (Inv := fun _ (st : Array CharSet × Nat) => ∀ p ∈ st.1, ∀ r ∈ p, r.1 ≤ r.2) ?_ (by simp) h1
  · exact (mergeRuns_spec _ (fun r hr => by
      obtain ⟨p, hp, hr⟩ := List.mem_flatten.mp hr
      exact key p (Array.mem_toList_iff.mp hp) r hr)).1
  · intro pre it st s r s' hi hr
    obtain ⟨_, _, _, hr⟩ := bind_ok hr
    have fin : ∀ {p : CharSet} {k : Nat} {t t'}, (pure (ForInStep.yield (st.1.push p, k)) : RM (ForInStep (Array CharSet × Nat))) t = .ok r t' →
        (∀ r ∈ p, r.1 ≤ r.2) → ∃ b', r = .yield b' ∧ ∀ p ∈ b'.1, ∀ r ∈ p, r.1 ≤ r.2 := by
      intro p k t t' hr hp
      obtain ⟨rfl, -⟩ := pure_ok hr
      refine ⟨_, rfl, fun q hq => ?_⟩
      rcases Array.mem_push.mp hq with hq | rfl
      · exact hi q hq
      · exact hp
    have bad : ∀ {α β : Type} {reason : String} {f : α → RM β} {t t'} {x : β},
        ((badRule env.unit off reason : RM α) >>= f) t ≠ .ok x t' := by
      intro α β reason f t t' x h
      obtain ⟨_, _, h1, _⟩ := bind_ok h; cases h1
    cases it with
    | char c =>
      match hc : c.toList with
      | [x] => simp only [hc] at hr; exact fin hr (by simp)
      | [] => simp only [hc] at hr; exact absurd hr bad
      | _ :: _ :: _ => simp only [hc] at hr; exact absurd hr bad
    | range a b =>
      cases hc : runOf a b with
      | some r' => simp only [hc] at hr; exact fin hr (by simpa using runOf_proper hc)
      | none => simp only [hc] at hr; exact absurd hr bad
    | name n =>
      cases hf : env.find? n with
      | none => simp only [hf] at hr; exact absurd hr bad
      | some e => cases e with
        | chars S k d => simp only [hf] at hr; exact fin hr (he.chars n S k d hf).2.proper
        | pat q => simp only [hf] at hr; exact absurd hr bad

/--
`FileEnv u ds env named`: after the definitions `ds` of the file `u`,
loading has the names `env`, and `named` are the trees of its named
patterns, each read with the names before it.
-/
inductive FileEnv (u : Nat) : List Def → Env → Array PTree → Prop
  | nil : FileEnv u [] { unit := u } #[]
  | chars {ds : List Def} {env : Env} {named : Array PTree} {n : String} {off : Nat} {items : Array CItem}
      {S : CharSet} {s s' : LoadSt FileSt} : FileEnv u ds env named → loadChars env items off s = .ok S s' →
      FileEnv u (ds ++ [.chars n off items]) { env with names := env.names.insert n (charsEntry S) } named
  | fn {ds : List Def} {env : Env} {named : Array PTree} {n : String} {off i : Nat} {params : Array String} {body : Exp} :
      FileEnv u ds env named → FileEnv u (ds ++ [.fn n off params body]) { env with fns := env.fns.insert n i } named
  | pat {ds : List Def} {env : Env} {named : Array PTree} {n : String} {off : Nat} {body : Pat} {conds : Array Cond}
      {P : PDef} {use : Use} {s s' : LoadSt FileSt} : FileEnv u ds env named →
      loadPat env off body conds s = .ok (P, use) s' →
      FileEnv u (ds ++ [.pat n off body conds])
        { env with names := env.names.insert n (.pat env.pats.size), pats := env.pats.push P } (named.push (treeOf env named body))
  | type {ds : List Def} {env : Env} {named : Array PTree} {d : TypeDef} :
      FileEnv u ds env named → FileEnv u (ds ++ [.type d]) env named

/-- The names a file has at any place of it stand for what they should. -/
theorem FileEnv.ok {u : Nat} {ds : List Def} {env : Env} {named : Array PTree} (h : FileEnv u ds env named) : EnvOk env named := by
  induction h with
  | nil => exact .empty u {}
  | chars _ hs ih => exact ih.addChars _ (loadChars_maximal ih hs)
  | fn _ ih => exact ih.addFn _
  | pat _ hp ih => exact ih.addPat _ _ (loadPat_ok ih hp).1 (loadPat_ok ih hp).2.1
  | type _ ih => exact ih

/-- The three counts of a use. -/
def Use.counts (u : Use) : Nat × Nat × Nat := (u.nodes, u.positions, u.runs)

/-- `N`, `P` and `R` of rules.md §7.3, on the expansion. -/
def PTree.counts (t : PTree) : Nat × Nat × Nat := (t.counted.nodes, t.counted.positions, t.counted.runs)

/-- A condition that matches a pattern. -/
def Cond.pattern? (c : Cond) : Option Pat := match c.body with
  | .is _ p => some p
  | .expr _ => none

/-- The patterns a clause uses, in source order: that of a tag clause, or that of each `is` (rules.md §7.3). -/
def Clause.patterns : Clause → List Pat
  | .tag p _ _ => [p]
  | .case _ conds _ => conds.toList.filterMap Cond.pattern?

/-- The patterns a rule uses, in source order. -/
def Rule.patterns (r : Rule) : List Pat := r.clauses.toList.flatMap Clause.patterns

/-- The patterns of a clause's conditions, with the facts found for each. -/
def itemUses (items : List KItem) : List (Pat × PFacts) := items.filterMap KItem.use?

/-- `f` is what `scopePat` found for `p` with the names `env`. -/
def Scoped (env : Env) (x : Pat × PFacts) : Prop :=
  ∃ bound bound' off s s' facts caps, scopePat env x.1 bound off s = .ok (facts, caps, bound') s' ∧ x.2 = facts.back!

/-- What the load budget allowed. -/
def Paid (x : Pat × PFacts) : Prop := entryWeight * x.2.nodes ≤ loadBudget ∧ x.2.pairs ≤ loadBudget

theorem itemUses_append (l l' : List KItem) : itemUses (l ++ l') = itemUses l ++ itemUses l' := by simp [itemUses]

/-- A step that rejects gives no result. -/
theorem badRule_bind {σ α β : Type} {unit off : Nat} {reason : String} {f : α → M σ β} {s s' : LoadSt σ} {x : β}
    (h : ((badRule unit off reason : M σ α) >>= f) s = .ok x s') : False := by
  obtain ⟨_, _, h1, _⟩ := bind_ok h; cases h1

/-- A test that rejects, before what comes after it. -/
theorem badRule_ite {σ α β : Type} {c : Prop} [Decidable c] {unit off : Nat} {reason : String} {f : α → M σ β} {g : M σ β}
    {s s' : LoadSt σ} {x : β}
    (h : (if c then ((badRule unit off reason : M σ α) >>= f) else g) s = .ok x s') : g s = .ok x s' := by
  by_cases hc : c
  · rw [ite_eq_left hc] at h; exact (badRule_bind h).elim
  · rw [ite_eq_right hc] at h; exact h

/-- What the conditions so far have given. -/
def KindsOk (env : Env) (conds : List Cond) (items : Array KItem) : Prop :=
  (itemUses items.toList).map (·.1) = conds.filterMap Cond.pattern? ∧ ∀ x ∈ itemUses items.toList, Scoped env x

theorem KindsOk.expr {env : Env} {pre : List Cond} {items : Array KItem} (h : KindsOk env pre items) {cd : Cond}
    (hc : cd.pattern? = none) {it : KItem} (hi : it.use? = none) : KindsOk env (pre ++ [cd]) (items.push it) := by
  refine ⟨?_, ?_⟩
  · simp only [Array.toList_push, itemUses_append, List.map_append, h.1, List.filterMap_append]
    simp [itemUses, hi, hc]
  · intro x hx
    rw [Array.toList_push, itemUses_append] at hx
    rcases List.mem_append.mp hx with hx | hx
    · exact h.2 x hx
    · simp [itemUses, hi] at hx

theorem KindsOk.is {env : Env} {pre : List Cond} {items : Array KItem} (h : KindsOk env pre items) {cd : Cond} {p : Pat}
    {f : PFacts} (hc : cd.pattern? = some p) {it : KItem} (hi : it.use? = some (p, f)) (hs : Scoped env (p, f)) :
    KindsOk env (pre ++ [cd]) (items.push it) := by
  refine ⟨?_, ?_⟩
  · simp only [Array.toList_push, itemUses_append, List.map_append, h.1, List.filterMap_append]
    simp [itemUses, hi, hc]
  · intro x hx
    rw [Array.toList_push, itemUses_append] at hx
    rcases List.mem_append.mp hx with hx | hx
    · exact h.2 x hx
    · simp only [itemUses, List.filterMap_cons, hi, List.filterMap_nil, List.mem_singleton] at hx
      subst hx; exact hs

theorem kindClause_ok {env : Env} {c : Clause} {bs : Array Bound} {s s' : LoadSt FileSt} {items : Array KItem}
    (h : kindClause env c bs s = .ok items s') :
    (itemUses items.toList).map (·.1) = c.patterns ∧ ∀ x ∈ itemUses items.toList, Scoped env x := by
  cases c with
  | tag p msg off =>
    simp only [kindClause] at h
    obtain ⟨⟨facts, caps, bound⟩, t, h1, h⟩ := bind_ok h
    obtain ⟨rfl, -⟩ := pure_ok h
    refine ⟨rfl, fun x hx => ?_⟩
    simp only [itemUses, KItem.use?, List.filterMap_cons, List.filterMap_nil, List.mem_singleton] at hx
    subst hx
    exact ⟨_, _, _, _, _, _, _, h1, rfl⟩
  | case b conds off =>
    simp only [kindClause] at h
    obtain ⟨⟨k, floats⟩, t, _, h⟩ := bind_ok h
    obtain ⟨_, t, _, h⟩ := bind_ok h
    generalize lenBounds conds = lens at h
    have key : ∀ (cs pre : List Cond) (k : Names) (its : Array KItem) (t : LoadSt FileSt), KindsOk env pre its →
        kindConds env lens floats cs k its t = .ok items s' → KindsOk env (pre ++ cs) items := by
      intro cs
      induction cs with
      | nil => intro pre k its t hi hr; obtain ⟨rfl, -⟩ := pure_ok hr; simpa using hi
      | cons cd cs ih =>
        intro pre k its t hi hr
        rw [show pre ++ cd :: cs = pre ++ [cd] ++ cs by simp]
        unfold kindConds at hr
        obtain ⟨_, _, _, hr⟩ := bind_ok hr
        cases hb : cd.body with
        | is x p =>
          simp only [hb] at hr
          have hc : cd.pattern? = some p := by simp only [Cond.pattern?, hb]
          cases hn : k.names.get? x with
          | none => simp only [hn] at hr; cases hr
          | some a =>
            simp only [hn] at hr
            replace hr := badRule_ite hr
            obtain ⟨⟨facts, caps, bound'⟩, _, h2, hr⟩ := bind_ok hr
            exact ih _ _ _ _ (hi.is hc rfl ⟨_, _, _, _, _, _, _, h2, rfl⟩) hr
        | expr e =>
          simp only [hb] at hr
          have hc : cd.pattern? = none := by simp only [Cond.pattern?, hb]
          obtain ⟨_, _, _, hr⟩ := bind_ok hr
          obtain ⟨_, _, _, hr⟩ := bind_ok hr
          exact ih _ _ _ _ (hi.expr hc rfl) (badRule_ite hr)
    exact key conds.toList [] k #[] t ⟨rfl, by simp [itemUses]⟩ h

theorem sizeItem_ok {env : Env} {isTag : Bool} {sz sz' : SizeSt} {it : KItem} {s s' : LoadSt FileSt}
    (h : sizeItem env isTag sz it s = .ok sz' s') : ∀ x, it.use? = some x → Paid x := by
  cases it with
  | expr => intro x hx; simp [KItem.use?] at hx
  | is a p f caps bound msg off =>
    intro x hx
    simp only [KItem.use?, Option.some.injEq] at hx
    subst hx
    simp only [sizeItem] at h
    split at h
    · obtain ⟨_, _, _, h⟩ := bind_ok h
      obtain ⟨_, _, h1, _⟩ := bind_ok h
      exact sizePat_within h1
    · obtain ⟨_, _, h1, _⟩ := bind_ok h
      exact sizePat_within h1

/-- A test that the budget or a limit rejects, before what comes after it. -/
theorem tooLarge_guard {σ α β : Type} {c : Prop} [Decidable c] {unit off : Nat} {reason : String} {f : α → M σ β} {g : M σ β}
    {s s' : LoadSt σ} {x : β}
    (h : (if c then ((tooLarge unit off reason : M σ α) >>= f) else g) s = .ok x s') : ¬ c ∧ g s = .ok x s' := by
  by_cases hc : c
  · rw [ite_eq_left hc] at h
    obtain ⟨_, _, h1, _⟩ := bind_ok h; cases h1
  · rw [ite_eq_right hc] at h; exact ⟨hc, h⟩

theorem tooLarge_ite {σ α β : Type} {c : Prop} [Decidable c] {unit off : Nat} {reason : String} {f : α → M σ β} {g : M σ β}
    {s s' : LoadSt σ} {x : β}
    (h : (if c then ((tooLarge unit off reason : M σ α) >>= f) else g) s = .ok x s') : g s = .ok x s' := by
  by_cases hc : c
  · rw [ite_eq_left hc] at h
    obtain ⟨_, _, h1, _⟩ := bind_ok h; cases h1
  · rw [ite_eq_right hc] at h; exact h

theorem sizeClause_ok {env : Env} {tdOff : Nat} {kc : KClause} {s s' : LoadSt FileSt} {sc : SClause}
    (h : sizeClause env tdOff kc s = .ok sc s') : ∀ x ∈ itemUses kc.items.toList, Paid x := by
  have key : ∀ (its : List KItem) {b b' : SizeSt} {isTag : Bool} {s s' : LoadSt FileSt}, sizeItems env isTag tdOff its b s = .ok b' s' →
      ∀ x ∈ itemUses its, Paid x := by
    intro its
    induction its with
    | nil => intro b b' isTag s s' _ x hx; simp [itemUses] at hx
    | cons it its ih =>
      intro b b' isTag s s' hr x hx
      unfold sizeItems at hr
      obtain ⟨_, _, _, hr⟩ := bind_ok hr
      obtain ⟨sz, _, h1, hr⟩ := bind_ok hr
      have h2 := tooLarge_ite hr
      rw [show it :: its = [it] ++ its from rfl, itemUses_append] at hx
      rcases List.mem_append.mp hx with hx | hx
      · simp only [itemUses, List.mem_filterMap, List.mem_singleton] at hx
        obtain ⟨y, hy, hu⟩ := hx
        exact sizeItem_ok h1 x (hy ▸ hu)
      · exact ih h2 x hx
  unfold sizeClause at h
  dsimp only at h
  obtain ⟨_, _, h1, _⟩ := bind_ok h
  exact key _ h1

/-- Each clause has its binder's names. -/
theorem placeRule_size {T : Types} {unit k : Nat} {td : TypeDef} {r : Rule} {s s' : LoadSt FileSt} {binds : Array (Array Bound)}
    (h : placeRule T unit k td r s = .ok binds s') : binds.size = r.clauses.size := by
  unfold placeRule at h
  dsimp only at h
  match hn : T.nodes[T.defs[k]!.root]! with
  | .variant closed written =>
    simp only [hn] at h
    replace h := badRule_ite h
    replace h := badRule_ite h
    replace h := badRule_ite h
    replace h := badRule_ite h
    replace h := badRule_ite h
    obtain ⟨st, _, h1, h⟩ := bind_ok h
    obtain ⟨rfl, -⟩ := pure_ok h
    have := forIn_array_inv (Inv := fun pre (st : Std.HashSet String × Bool × Array (Array Bound)) =>
      st.2.2.size = pre.length) ?_ rfl h1
    · simpa using this
    · intro pre c st s r s' hi hr
      obtain ⟨_, _, _, hr⟩ := bind_ok hr
      cases c with
      | case b conds off =>
        replace hr := badRule_ite hr
        generalize Option.filter _ (T.case? k b.tag) = a at hr
        cases a with
        | none => exact (badRule_bind hr).elim
        | some args =>
          replace hr := badRule_ite hr
          obtain ⟨_, _, _, hr⟩ := bind_ok hr
          obtain ⟨rfl, -⟩ := pure_ok hr
          exact ⟨_, rfl, by simp [hi]⟩
      | tag p msg off =>
        replace hr := badRule_ite hr
        obtain ⟨rfl, -⟩ := pure_ok hr
        exact ⟨_, rfl, by simp [hi]⟩
  | .param _ | .prim _ | .wrap _ _ | .result _ _ | .named _ _ | .record _ _ =>
    simp only [hn] at h; cases h

/--
**The counts of a rule that loads** (rules.md §7.3): for each pattern its
clauses use, in source order, the use has `N`, `P` and `R` of the pattern's
expansion. They are what the load cost takes (`sizePat`) and what the
compile report prints.
-/
theorem loadRule_counts {env : Env} {named : Array PTree} (he : EnvOk env named) {T : Types} {k : Nat} {td : TypeDef}
    {r : Rule} {s s' : LoadSt FileSt} {R : TRule} (h : loadRule env T k td r s = .ok R s') :
    R.uses.toList.map Use.counts = r.patterns.map fun p => (treeOf env named p).counts := by
  unfold loadRule at h
  dsimp only at h
  obtain ⟨binds, _, h1, h⟩ := bind_ok h
  have hsz := placeRule_size h1
  obtain ⟨kinded, _, h2, h⟩ := bind_ok h
  obtain ⟨_, _, _, h⟩ := bind_ok h
  obtain ⟨_, _, _, h⟩ := bind_ok h
  obtain ⟨compiled, _, h3, h⟩ := bind_ok h
  have fin : ∃ widths, R.uses = usesOf kinded widths := by
    generalize Array.foldl (fun (u : Option String) (sc : SClause) => u <|> sc.unfit) none compiled = u at h
    cases u with
    | some e => exact (badRule_bind h).elim
    | none =>
      obtain ⟨⟨rule, widths⟩, _, _, h⟩ := bind_ok h
      obtain ⟨_, _, _, h⟩ := bind_ok h
      obtain ⟨rfl, -⟩ := pure_ok h
      exact ⟨widths, rfl⟩
  obtain ⟨widths, hu⟩ := fin
  -- The clauses with their conditions, in order.
  have k2 : kinded.toList.map (fun kc => (kc.clause, kc.binds)) = (r.clauses.zip binds).toList ∧
      ∀ kc ∈ kinded, (itemUses kc.items.toList).map (·.1) = kc.clause.patterns ∧ ∀ x ∈ itemUses kc.items.toList, Scoped env x := by
    refine forIn_array_inv (Inv := fun pre (ks : Array KClause) => ks.toList.map (fun kc => (kc.clause, kc.binds)) = pre ∧
      ∀ kc ∈ ks, (itemUses kc.items.toList).map (·.1) = kc.clause.patterns ∧ ∀ x ∈ itemUses kc.items.toList, Scoped env x)
      ?_ ⟨rfl, by simp⟩ h2
    rintro pre ⟨c, bs⟩ ks s r s' ⟨hi1, hi2⟩ hr
    obtain ⟨items, _, h4, hr⟩ := bind_ok hr
    obtain ⟨rfl, -⟩ := pure_ok hr
    refine ⟨_, rfl, by simp [hi1], fun kc hkc => ?_⟩
    rcases Array.mem_push.mp hkc with hkc | rfl
    · exact hi2 kc hkc
    · exact kindClause_ok h4
  have k3 : ∀ kc ∈ kinded.toList, ∀ x ∈ itemUses kc.items.toList, Paid x := by
    refine forIn_array_inv (Inv := fun pre _ => ∀ kc ∈ pre, ∀ x ∈ itemUses kc.items.toList, Paid x) ?_ (by simp) h3
    intro pre kc cs s r s' hi hr
    obtain ⟨sc, _, h4, hr⟩ := bind_ok hr
    obtain ⟨rfl, -⟩ := pure_ok hr
    refine ⟨_, rfl, fun kc' hkc => ?_⟩
    rcases List.mem_append.mp hkc with hkc | hkc
    · exact hi kc' hkc
    · rw [List.mem_singleton.mp hkc]; exact sizeClause_ok h4
  have hclauses : kinded.toList.map (·.clause) = r.clauses.toList := by
    have := congrArg (List.map Prod.fst) k2.1
    rw [List.map_map] at this
    rw [show (fun kc : KClause => kc.clause) = Prod.fst ∘ fun kc => (kc.clause, kc.binds) from rfl, this, Array.toList_zip,
      List.map_fst_zip (by simp [hsz])]
  rw [hu]
  have hm : ∀ (l : List (Pat × PFacts)), (l.mapIdx fun i x =>
      (⟨x.2.nodes, x.2.positions, x.2.runs, widths[i]!⟩ : Use)).map Use.counts = l.map fun x => (x.2.nodes, x.2.positions, x.2.runs) := by
    intro l; apply List.ext_getElem <;> simp [Use.counts]
  simp only [usesOf]
  rw [Rule.patterns, ← hclauses, hm]
  have hl : ∀ (l : List KClause), (∀ kc ∈ l, kc ∈ kinded.toList) →
      (l.flatMap fun kc => itemUses kc.items.toList).map (fun x => (x.2.nodes, x.2.positions, x.2.runs)) =
        ((l.map (·.clause)).flatMap Clause.patterns).map fun p => (treeOf env named p).counts := by
    intro l
    induction l with
    | nil => intro _; rfl
    | cons kc l ih =>
      intro hl
      have hkc := hl kc List.mem_cons_self
      obtain ⟨p1, p2⟩ := k2.2 kc (Array.mem_toList_iff.mp hkc)
      simp only [List.flatMap_cons, List.map_append, List.map_cons, ih fun kc h => hl kc (List.mem_cons_of_mem _ h), ← p1,
        List.map_map]
      congr 1
      refine List.map_congr_left fun x hx => ?_
      obtain ⟨_, _, _, _, _, facts, _, h5, h6⟩ := p2 x hx
      obtain ⟨h7, h8⟩ := k3 kc hkc x hx
      have hc := scopePat_counts he h5
      rw [← h6] at hc
      obtain ⟨e1, e2, e3⟩ := hc.exact h7 h8
      simp only [Function.comp_apply, PTree.counts, PTree.nodes_counted, PTree.positions_counted, PTree.runs_counted, e1, e2, e3]
  exact hl kinded.toList fun _ h => h

/--
A type's rule, loaded after the definitions `ds`: the type is one of them,
the names are those of the definitions before it, and the uses of the rule's
patterns, in source order, have the counts of rules.md §7.3.
-/
def RuleFrom (u : Nat) (ds : List Def) (R : TRule) : Prop :=
  ∃ (pre : List Def) (d : TypeDef) (r : Rule) (env : Env) (named : Array PTree),
    pre ++ [.type d] <+: ds ∧ d.rule = some r ∧ FileEnv u pre env named ∧
      R.uses.toList.map Use.counts = r.patterns.map fun p => (treeOf env named p).counts

/-- What `loadDefs` keeps after the definitions `ds`. -/
structure DefsOk (u : Nat) (ds : List Def) (st : Defined) (named : Array PTree) : Prop where
  env : FileEnv u ds { unit := u, names := st.names, fns := st.fns, pats := st.defs } named
  pats : st.pats.toList.map (fun p => p.2.counts) = named.toList.map PTree.counts
  rules : ∀ R ∈ st.rules, RuleFrom u ds R

theorem RuleFrom.more {u : Nat} {ds : List Def} {R : TRule} (h : RuleFrom u ds R) (d : Def) :
    RuleFrom u (ds ++ [d]) R := by
  obtain ⟨pre, t, r, env, named, h1, h2⟩ := h
  exact ⟨pre, t, r, env, named, h1.trans (List.prefix_append _ _), h2⟩

theorem loadTypeRule_ok {T : Types} {u : Nat} {file : File} {skip : Std.HashSet Nat}
    {ids : Std.HashMap Nat Nat} {k : Nat} {d : TypeDef} {ds : List Def} {st st' : Defined} {named : Array PTree}
    (h : DefsOk u ds st named) {s s' : LoadSt FileSt} (hr : loadTypeRule T u file skip ids k d st s = .ok st' s') :
    DefsOk u (ds ++ [.type d]) st' named := by
  have base : DefsOk u (ds ++ [.type d]) st named := ⟨.type h.env, h.pats, fun R hR => (h.rules R hR).more _⟩
  have key : ∀ {s s'}, (match d.rule with
      | none => return st
      | some r => do
        let some id := ids.get? k | badRule u d.off "the type isn't resolved"
        let { names, fns, defs, taken, rules, pats, own } := st
        let R ← loadRule { unit := u, names, fns, pats := defs } T id d r
        let own := R.args.foldl (fun (own : Own) a => if a.steps > 0 then own.insert (id, a.path) (own.getD (id, a.path) 0 + a.steps) else own) own
        let closed := T.closed[id]!
        for e in r.examples do
          let got := decode T {} ⟨T.defs[id]!.root, closed - 1⟩ e.value {}
          tick (1 + decodeSteps got)
          match got with
          | .ok _ _ => pure ()
          | .error x _ => badRule u e.off s!"an example that is no value of the type: {x.reason} at {x.place}"
        return { names, fns, defs, taken, rules := rules.push { R with sets := #[] }, pats, own } : RM Defined) s = .ok st' s' →
      DefsOk u (ds ++ [.type d]) st' named := by
    intro s s' hr
    cases hd : d.rule with
    | none =>
      simp only [hd] at hr
      obtain ⟨rfl, -⟩ := pure_ok hr
      exact base
    | some r =>
      cases hi : ids.get? k with
      | some id =>
        simp only [hd, hi] at hr
        obtain ⟨R, t, hR, hr⟩ := bind_ok hr
        obtain ⟨_, _, _, hr⟩ := bind_ok hr
        obtain ⟨rfl, -⟩ := pure_ok hr
        refine ⟨base.env, base.pats, fun R' hR' => ?_⟩
        rcases Array.mem_push.mp hR' with hR' | rfl
        · exact base.rules R' hR'
        · have hc := loadRule_counts h.env.ok hR
          exact ⟨ds, d, r, _, named, List.prefix_rfl, hd, h.env, hc⟩
      | none => simp only [hd, hi] at hr; cases hr
  unfold loadTypeRule at hr
  split at hr
  · split at hr
    · obtain ⟨_, _, h1, _⟩ := bind_ok hr
      cases h1
    · exact key hr
  · exact key hr

theorem loadDef_ok {T : Types} {u : Nat} {file : File} {skip : Std.HashSet Nat}
    {ids : Std.HashMap Nat Nat} {k : Nat} {d : Def} {ds : List Def} {st st' : Defined} {named : Array PTree}
    (h : DefsOk u ds st named) {s s' : LoadSt FileSt} (hr : loadDef T u file skip ids k d st s = .ok st' s') :
    ∃ named', DefsOk u (ds ++ [d]) st' named' := by
  cases d with
  | chars n off items =>
    simp only [loadDef] at hr
    obtain ⟨S, t, h1, hr⟩ := bind_ok hr
    obtain ⟨rfl, -⟩ := pure_ok hr
    exact ⟨named, .chars h.env h1, h.pats, fun R hR => (h.rules R hR).more _⟩
  | fn n off params body =>
    simp only [loadDef] at hr
    obtain ⟨i, t, h1, hr⟩ := bind_ok hr
    obtain ⟨rfl, -⟩ := pure_ok hr
    exact ⟨named, .fn h.env, h.pats, fun R hR => (h.rules R hR).more _⟩
  | pat n off body conds =>
    simp only [loadDef] at hr
    obtain ⟨⟨P, use⟩, t, h1, hr⟩ := bind_ok hr
    obtain ⟨rfl, -⟩ := pure_ok hr
    obtain ⟨-, -, u1, u2, u3⟩ := loadPat_ok h.env.ok h1
    refine ⟨_, .pat h.env h1, ?_, fun R hR => (h.rules R hR).more _⟩
    rw [Array.toList_push, Array.toList_push, List.map_append, List.map_append, h.pats]
    simp only [List.map_cons, List.map_nil, Use.counts, PTree.counts, u1, u2, u3]
  | type d =>
    exact ⟨named, loadTypeRule_ok h hr⟩

theorem loadDefs_ok' {T : Types} {u : Nat} {file : File} {skip : Std.HashSet Nat}
    {ids : Std.HashMap Nat Nat} : ∀ (ds pre : List Def) (k : Nat) (st st' : Defined) (named : Array PTree) (s s' : LoadSt FileSt),
    DefsOk u pre st named → loadDefs T u file skip ids ds k st s = .ok st' s' → ∃ named', DefsOk u (pre ++ ds) st' named'
  | [], pre, k, st, st', named, s, s', h, hr => by
    obtain ⟨rfl, -⟩ := pure_ok hr
    exact ⟨named, by simpa using h⟩
  | d :: ds, pre, k, st, st', named, s, s', h, hr => by
    unfold loadDefs at hr
    obtain ⟨_, t, _, hr⟩ := bind_ok hr
    have key : ∀ {taken : Std.HashSet String} {t}, (loadDef T u file skip ids k d { st with taken := taken } >>= fun st =>
        loadDefs T u file skip ids ds (k + 1) st) t = .ok st' s' → ∃ named', DefsOk u (pre ++ d :: ds) st' named' := by
      intro taken t hr
      obtain ⟨st1, t1, h1, hr⟩ := bind_ok hr
      obtain ⟨named', h2⟩ := loadDef_ok (st := { st with taken := taken }) ⟨h.env, h.pats, h.rules⟩ h1
      obtain ⟨named'', h3⟩ := loadDefs_ok' ds (pre ++ [d]) (k + 1) st1 st' named' _ _ h2 hr
      exact ⟨named'', by simpa using h3⟩
    dsimp only at hr
    cases hn : d.named with
    | none => simp only [hn] at hr; exact key hr
    | some x =>
      simp only [hn] at hr
      obtain ⟨_, _, _, hr⟩ := bind_ok hr
      exact key hr

/--
**The counts of a file whose rules load** (rules.md §7.3). `named` are the
trees of the file's named patterns, in order: the use that `loadRules` gives
for each has `N`, `P` and `R` of its expansion. And so has, for every type
with a rule, each use of its clauses (`RuleFrom`). These are the uses that
the load cost takes and that the compile report prints.
-/
theorem loadRules_counts {T : Types} {u : Nat} {file : File} {skip : Std.HashSet Nat}
    {ids : Std.HashMap Nat Nat} {own own' : Own} {s s' : LoadSt FileSt} {rules : Array TRule} {pats : Array (String × Use)}
    (h : loadRules T u file skip ids own s = .ok (rules, pats, own') s') :
    ∃ env named, FileEnv u file.defs.toList env named ∧
      pats.toList.map (fun p => p.2.counts) = named.toList.map PTree.counts ∧
      ∀ R ∈ rules, RuleFrom u file.defs.toList R := by
  unfold loadRules at h
  obtain ⟨st, t, h1, h⟩ := bind_ok h
  obtain ⟨named, hd⟩ := loadDefs_ok' file.defs.toList [] 0 { own } st #[] _ _ ⟨.nil, rfl, by simp⟩ h1
  obtain ⟨_, _, _, h⟩ := bind_ok h
  obtain ⟨_, _, _, h⟩ := bind_ok h
  obtain ⟨h2, -⟩ := pure_ok h
  simp only [Prod.mk.injEq] at h2
  obtain ⟨rfl, rfl, -⟩ := h2
  rw [List.nil_append] at hd
  refine ⟨_, named, hd.env, hd.pats, fun R hR => ?_⟩
  obtain ⟨R', hR', rfl⟩ := Array.mem_map.mp hR
  exact hd.rules R' hR'

end Haus.Compiled
