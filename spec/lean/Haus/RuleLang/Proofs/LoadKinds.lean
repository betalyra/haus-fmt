import Haus.RuleLang.Proofs.LoadPatterns
import Haus.RuleLang.Proofs.Cost

/-!
# Loading checks kinds: step 3 gives `HasKind`, and the functions agree

`kindOf` checks an expression's kinds at load, functions at each call with
the kinds of their arguments, keeping a table of the calls it has checked.
`kindOf_hasKind`: when it accepts an expression, the expression satisfies
`HasKind` (the kind rules the interval proofs rest on) with the functions
`Env.fns` evaluation reads, every entry of the table too. The text literals'
limit (core §7, which the parser enforces) is the one hypothesis: `LitsOk`.

`agreeFns`: when every name is defined once (which `fresh` checks), the
functions `evalExpr` reads (`Env.fns`) are the ones `kindOf` and `ivOf`
read (`Env.fn?`).
-/

namespace Haus.RuleLang
open Haus

/-! ## Text literals -/

/-- The text literals of an expression (`"…"` and the default of `x ?? "…"`). -/
def Expr.texts : Expr → List String
  | .str s => [s]
  | .dflt _ (.str s) => [s]
  | .call _ as => as.attach.flatMap fun ⟨a, _⟩ => a.texts
  | .paren a | .neg a | .not a | .set a _ => a.texts
  | .bin _ a b | .cmp _ a b | .and a b | .or a b => a.texts ++ b.texts
  | .range a b c | .ite a b c => a.texts ++ b.texts ++ c.texts
  | _ => []
termination_by e => sizeOf e
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/-- Every text literal is within the string limit of core §7 (the parser's `basicString` checks it). -/
def Expr.LitsOk (e : Expr) : Prop := ∀ s ∈ e.texts, s.length ≤ maxText

theorem Expr.texts_call (f : String) (as : List Expr) : (Expr.call f as).texts = as.flatMap Expr.texts := by
  rw [Expr.texts]; simp

theorem litsOk_arg {f : String} {as : List Expr} {a : Expr} (h : (Expr.call f as).LitsOk) (ha : a ∈ as) : a.LitsOk :=
  fun s hs => h s (by rw [Expr.texts_call]; exact List.mem_flatMap.mpr ⟨a, ha, hs⟩)

theorem litsOk_left {e a : Expr} (h : e.LitsOk) (hs : ∀ s ∈ a.texts, s ∈ e.texts) : a.LitsOk :=
  fun s h' => h s (hs s h')

/-! ## The functions, one per name -/

theorem lookup_eq_of_mem {β : Type} : ∀ {l : List (String × β)} {a : String} {b : β},
    (l.map (·.1)).Nodup → (a, b) ∈ l → l.lookup a = some b
  | [], _, _, _, h => by cases h
  | (a', b') :: l, a, b, hnd, h => by
    simp only [List.map_cons, List.nodup_cons] at hnd
    simp only [List.lookup_cons]
    rcases List.mem_cons.mp h with he | h'
    · cases he; simp
    · have hne : a ≠ a' := fun he => hnd.1 (by subst he; exact List.mem_map.mpr ⟨(a, b), h', rfl⟩)
      have : (a == a') = false := by simpa using hne
      rw [this]
      exact lookup_eq_of_mem hnd.2 h'

/-- The functions of the definitions, as evaluation reads them. -/
theorem mem_fns {env : Env} {f : String} {ps : List String} {body : Expr} :
    (f, ps, body) ∈ env.fns ↔ ∃ F, (f, Entry.fn F) ∈ env ∧ F.params = ps ∧ F.body = body := by
  unfold Env.fns
  simp only [List.mem_filterMap, List.mem_reverse]
  constructor
  · rintro ⟨⟨n, e⟩, he, h⟩
    cases e with
    | fn F => cases h; exact ⟨F, he, rfl, rfl⟩
    | _ => cases h
  · rintro ⟨F, hF, rfl, rfl⟩
    exact ⟨_, hF, rfl⟩

theorem fns_names_nodup {env : Env} (hnd : (env.map (·.1)).Nodup) : (env.fns.map (·.1)).Nodup := by
  unfold Env.fns
  have hsub : ((env.reverse.filterMap fun (n, e) => match e with
      | .fn F => some (n, F.params, F.body)
      | _ => none).map (·.1)).Sublist (env.reverse.map (·.1)) := by
    rw [List.map_filterMap]
    induction env.reverse with
    | nil => exact List.Sublist.slnil
    | cons x l ih =>
      obtain ⟨n, e⟩ := x
      cases e <;> simp only [List.filterMap_cons, List.map_cons] <;>
        first | exact ih.cons_cons _ | exact ih.cons _
  rw [List.map_reverse] at hsub
  exact List.Nodup.sublist hsub (Auto.nodup_reverse.mpr hnd)

theorem fn?_mem {env : Env} {f : String} {F : FnEntry} (h : env.fn? f = some F) : (f, Entry.fn F) ∈ env := by
  unfold Env.fn? at h
  split at h
  · next F' hl => cases h; exact mem_of_lookup hl
  · cases h

theorem fn?_of_mem {env : Env} (hnd : (env.map (·.1)).Nodup) {f : String} {F : FnEntry}
    (h : (f, Entry.fn F) ∈ env) : env.fn? f = some F := by
  unfold Env.fn?; rw [lookup_eq_of_mem hnd h]

/-- A function `Env.fn?` finds is the one evaluation calls. -/
theorem fns_lookup {env : Env} (hnd : (env.map (·.1)).Nodup) {f : String} {F : FnEntry}
    (h : env.fn? f = some F) : env.fns.lookup f = some (F.params, F.body) :=
  lookup_eq_of_mem (fns_names_nodup hnd) (mem_fns.mpr ⟨F, fn?_mem h, rfl, rfl⟩)

/-- **The functions agree**: with each name defined once, evaluation calls the functions the checks read. -/
theorem agreeFns {env : Env} (hnd : (env.map (·.1)).Nodup) : AgreeFns env env.fns := by
  intro f ps body h
  obtain ⟨F, hF, rfl, rfl⟩ := mem_fns.mp (mem_of_lookup h)
  exact ⟨F, fn?_of_mem hnd hF, rfl, rfl⟩

/-! ## Kinds -/

/-- The kinds of the names. -/
def kinds (ctx : List (String × Var)) : List (String × Kind) := ctx.map fun (x, v) => (x, v.kind)

theorem lookup_kinds (ctx : List (String × Var)) (x : String) :
    (kinds ctx).lookup x = (ctx.lookup x).map (·.kind) := by
  induction ctx with
  | nil => rfl
  | cons p ctx ih =>
    obtain ⟨y, v⟩ := p
    simp only [kinds, List.map_cons, List.lookup_cons] at ih ⊢
    split <;> simp_all

theorem kinds_args (ps : List String) (ks : List Kind) :
    kinds (ps.zip (ks.map fun kd => ({ kind := kd } : Var))) = ps.zip ks := by
  induction ps generalizing ks with
  | nil => rfl
  | cons p ps ih =>
    cases ks with
    | nil => rfl
    | cons k ks => simp only [kinds, List.map_cons, List.zip_cons_cons] at ih ⊢; rw [ih]

/-- The calls `kindOf` has checked: each a function of the definitions, its body kinded with the arguments' kinds. -/
def TableOk (env : Env) (tbl : KState) : Prop :=
  ∀ f ks r, ((f, ks), r) ∈ tbl → f ≠ "has" ∧ f ≠ "len" ∧
    ∃ F, env.fn? f = some F ∧ ks.length = F.params.length ∧ HasKind env.fns (F.params.zip ks) F.body r

theorem mapM_inv {α β : Type} (f : α → KindM β) (P : KState → Prop) (Q : α → β → Prop) :
    ∀ (as : List α) (s : KState) (bs : List β) (s' : KState),
      (∀ a ∈ as, ∀ s b s', P s → (f a).run s = .ok (b, s') → P s' ∧ Q a b) → P s →
      (as.mapM f).run s = .ok (bs, s') →
      P s' ∧ bs.length = as.length ∧ ∀ (j : Nat) (a : α) (b : β), as[j]? = some a → bs[j]? = some b → Q a b
  | [], s, bs, s', _, hs, h => by
    simp only [List.mapM_nil] at h; cases h; exact ⟨hs, rfl, fun _ _ _ h => by cases h⟩
  | a :: as, s, bs, s', hf, hs, h => by
    simp only [List.mapM_cons] at h
    obtain ⟨b, t, h1, h⟩ := kbind_ok h
    obtain ⟨bs', t', h2, h⟩ := kbind_ok h
    cases h
    obtain ⟨ht, hq⟩ := hf a List.mem_cons_self s b t hs h1
    obtain ⟨ht', hl, hm⟩ := mapM_inv f P Q as t bs' _ (fun a ha => hf a (List.mem_cons_of_mem _ ha)) ht h2
    refine ⟨ht', by simp [hl], fun j a' b' ha hb => ?_⟩
    cases j with
    | zero => simp only [List.getElem?_cons_zero, Option.some.injEq] at ha hb; subst ha hb; exact hq
    | succ j => exact hm j a' b' (by simpa using ha) (by simpa using hb)

theorem isLit_hasKind {fns : Fns} {Γ : List (String × Kind)} {e : Expr} (h : (isLit e).isSome = true) :
    HasKind fns Γ e .int := by
  match e, h with
  | .num _, _ => exact .num
  | .neg (.num _), _ => exact .neg .num

theorem kstate_get (s : KState) : (get : KindM KState).run s = .ok (s, s) := rfl

/--
**Step 3 gives `HasKind`.** When `kindOf` accepts an expression whose text
literals are within the limit (and so are the functions'), from a table of
checked calls, the expression has that kind in `HasKind`'s rules, with the
functions evaluation calls, and the table it leaves is still one of checked calls.
-/
theorem kindOf_hasKind (env : Env) (hnd : (env.map (·.1)).Nodup)
    (hfl : ∀ f F, env.fn? f = some F → F.body.LitsOk) :
    ∀ (n : Nat) (ctx : List (String × Var)) (e : Expr) (s : KState) (r : Kind) (s' : KState),
      TableOk env s → e.LitsOk → (kindOf env n ctx e).run s = .ok (r, s') →
      TableOk env s' ∧ HasKind env.fns (kinds ctx) e r
  | 0, _, _, _, _, _, _, _, h => by simp only [kindOf] at h; cases h
  | n + 1, ctx, e, s, r, s', hs, hl, h => by
    have ih := kindOf_hasKind env hnd hfl n
    match e with
    | .num _ => simp only [kindOf] at h; cases h; subst_vars; exact ⟨hs, .num⟩
    | .str _ => simp only [kindOf] at h; cases h; subst_vars; exact ⟨hs, .str (hl _ (by simp [Expr.texts]))⟩
    | .var x =>
      simp only [kindOf] at h
      split at h
      · next v hv =>
        obtain ⟨_, _, h1, h⟩ := kbind_ok h
        cases h; cases (need_ok h1).2
        subst_vars; exact ⟨hs, .var (by rw [lookup_kinds, hv]; rfl)⟩
      · exact (bad_ok h).elim
    | .paren a =>
      simp only [kindOf] at h
      obtain ⟨hs', ha⟩ := ih ctx a s r s' hs (litsOk_left hl fun _ h => by simpa [Expr.texts] using h) h
      exact ⟨hs', .paren ha⟩
    | .neg a =>
      simp only [kindOf] at h
      obtain ⟨ka, t, h1, h⟩ := kbind_ok h
      obtain ⟨ht, ha⟩ := ih ctx a s ka t hs (litsOk_left hl fun _ h => by simpa [Expr.texts] using h) h1
      obtain ⟨_, t', h2, h⟩ := kbind_ok h
      cases h
      obtain ⟨hk, h2_s⟩ := need_ok h2
      have : ka = .int := by simpa using hk
      subst this
      subst_vars; exact ⟨ht, .neg ha⟩
    | .bin op a b =>
      have hla : a.LitsOk := litsOk_left hl fun _ h => by simp [Expr.texts, h]
      have hlb : b.LitsOk := litsOk_left hl fun _ h => by simp [Expr.texts, h]
      cases op
      all_goals
        simp only [kindOf] at h
        obtain ⟨ka, t1, h1, h⟩ := kbind_ok h
        obtain ⟨kb, t2, h2, h⟩ := kbind_ok h
        obtain ⟨ht1, ha⟩ := ih ctx a s ka t1 hs hla h1
        obtain ⟨ht2, hb⟩ := ih ctx b t1 kb t2 ht1 hlb h2
        obtain ⟨_, t3, h3, h⟩ := kbind_ok h
        obtain ⟨hk, h3_s⟩ := need_ok h3
        simp only [Bool.and_eq_true, beq_iff_eq] at hk
        obtain ⟨hka, hkb⟩ := hk
      · cases h; subst_vars; exact ⟨ht2, .add ha hb⟩
      · cases h; subst_vars; exact ⟨ht2, .sub ha hb⟩
      · obtain ⟨_, t4, h4, h⟩ := kbind_ok h
        cases h
        obtain ⟨hm, h4_s⟩ := need_ok h4
        simp only [Bool.or_eq_true] at hm
        subst_vars; exact ⟨ht2, .mul ha hb hm⟩
      · obtain ⟨_, t4, h4, h⟩ := kbind_ok h
        cases h
        obtain ⟨hm, h4_s⟩ := need_ok h4
        split at hm
        · subst_vars; exact ⟨ht2, .div ha (by simpa using hm)⟩
        · cases hm
      · obtain ⟨_, t4, h4, h⟩ := kbind_ok h
        cases h
        obtain ⟨hm, h4_s⟩ := need_ok h4
        split at hm
        · subst_vars; exact ⟨ht2, .mod ha (by simpa using hm)⟩
        · cases hm
    | .cmp op a b =>
      simp only [kindOf] at h
      obtain ⟨ka, t1, h1, h⟩ := kbind_ok h
      obtain ⟨kb, t2, h2, h⟩ := kbind_ok h
      obtain ⟨ht1, ha⟩ := ih ctx a s ka t1 hs (litsOk_left hl fun _ h => by simp [Expr.texts, h]) h1
      obtain ⟨ht2, hb⟩ := ih ctx b t1 kb t2 ht1 (litsOk_left hl fun _ h => by simp [Expr.texts, h]) h2
      obtain ⟨_, t3, h3, h⟩ := kbind_ok h
      obtain ⟨_, h3_s⟩ := need_ok h3
      cases h
      subst_vars; exact ⟨ht2, .cmp ha hb⟩
    | .range a lo hi =>
      simp only [kindOf] at h
      obtain ⟨ka, t1, h1, h⟩ := kbind_ok h
      obtain ⟨ht1, ha⟩ := ih ctx a s ka t1 hs (litsOk_left hl fun _ h => by simp [Expr.texts, h]) h1
      have hllo : lo.LitsOk := litsOk_left hl fun _ h => by simp [Expr.texts, h]
      have hlhi : hi.LitsOk := litsOk_left hl fun _ h => by simp [Expr.texts, h]
      split at h
      · obtain ⟨kl, t3, h3, h⟩ := kbind_ok h
        obtain ⟨kh, t4, h4, h⟩ := kbind_ok h
        obtain ⟨ht3, hlo⟩ := ih ctx lo t1 kl t3 ht1 hllo h3
        obtain ⟨ht4, hhi⟩ := ih ctx hi t3 kh t4 ht3 hlhi h4
        obtain ⟨_, t5, h5, h⟩ := kbind_ok h
        obtain ⟨_, h5_s⟩ := need_ok h5
        cases h
        subst_vars; exact ⟨ht4, .range ha hlo hhi⟩
      · obtain ⟨_, t2, h2, h⟩ := kbind_ok h
        obtain ⟨hk, h2_s⟩ := need_ok h2
        cases h
        simp only [Bool.and_eq_true, Option.any_eq_true] at hk
        obtain ⟨⟨_, hlo, _⟩, ⟨_, hhi, _⟩⟩ := hk
        subst_vars; exact ⟨ht1, .range ha (isLit_hasKind (by simp [hlo])) (isLit_hasKind (by simp [hhi]))⟩
      · obtain ⟨_, _, h, _⟩ := kbind_ok h
        exact (bad_ok h).elim
    | .set a ls =>
      simp only [kindOf] at h
      obtain ⟨ka, t1, h1, h⟩ := kbind_ok h
      obtain ⟨ht1, ha⟩ := ih ctx a s ka t1 hs (litsOk_left hl fun _ h => by simpa [Expr.texts] using h) h1
      obtain ⟨_, t2, h2, h⟩ := kbind_ok h
      obtain ⟨_, h2_s⟩ := need_ok h2
      cases h
      subst_vars; exact ⟨ht1, .set ha⟩
    | .not a =>
      simp only [kindOf] at h
      obtain ⟨ka, t1, h1, h⟩ := kbind_ok h
      obtain ⟨ht1, ha⟩ := ih ctx a s ka t1 hs (litsOk_left hl fun _ h => by simpa [Expr.texts] using h) h1
      obtain ⟨_, t2, h2, h⟩ := kbind_ok h
      obtain ⟨_, h2_s⟩ := need_ok h2
      cases h
      subst_vars; exact ⟨ht1, .not ha⟩
    | .and a b | .or a b =>
      simp only [kindOf] at h
      obtain ⟨ka, t1, h1, h⟩ := kbind_ok h
      obtain ⟨kb, t2, h2, h⟩ := kbind_ok h
      obtain ⟨ht1, ha⟩ := ih ctx a s ka t1 hs (litsOk_left hl fun _ h => by simp [Expr.texts, h]) h1
      obtain ⟨ht2, hb⟩ := ih ctx b t1 kb t2 ht1 (litsOk_left hl fun _ h => by simp [Expr.texts, h]) h2
      obtain ⟨_, t3, h3, h⟩ := kbind_ok h
      obtain ⟨_, h3_s⟩ := need_ok h3
      cases h
      subst_vars; first | exact ⟨ht2, .and ha hb⟩ | exact ⟨ht2, .or ha hb⟩
    | .ite c a b =>
      simp only [kindOf] at h
      obtain ⟨kc, t1, h1, h⟩ := kbind_ok h
      obtain ⟨ht1, hc⟩ := ih ctx c s kc t1 hs (litsOk_left hl fun _ h => by simp [Expr.texts, h]) h1
      obtain ⟨_, t2, h2, h⟩ := kbind_ok h
      obtain ⟨_, h2_s⟩ := need_ok h2
      have ht2 : TableOk env t2 := by rw [h2_s]; exact ht1
      obtain ⟨ka, t3, h3, h⟩ := kbind_ok h
      obtain ⟨kb, t4, h4, h⟩ := kbind_ok h
      obtain ⟨ht3, ha⟩ := ih ctx a t2 ka t3 ht2 (litsOk_left hl fun _ h => by simp [Expr.texts, h]) h3
      obtain ⟨ht4, hb⟩ := ih ctx b t3 kb t4 ht3 (litsOk_left hl fun _ h => by simp [Expr.texts, h]) h4
      obtain ⟨_, t5, h5, h⟩ := kbind_ok h
      obtain ⟨hk, h5_s⟩ := need_ok h5
      cases h
      simp only [Bool.and_eq_true, beq_iff_eq] at hk
      obtain ⟨hkab, _⟩ := hk
      subst_vars; exact ⟨ht4, .ite hc ha hb⟩
    | .dflt x d =>
      simp only [kindOf] at h
      split at h
      · next v m hv =>
        obtain ⟨_, t, h1, h⟩ := kbind_ok h
        cases h
        obtain ⟨hk, h1_s⟩ := need_ok h1
        simp only [Bool.and_eq_true, beq_iff_eq] at hk
        subst_vars; exact ⟨hs, .dfltNum (by simp [lookup_kinds, hv, hk.2])⟩
      · next v str hv =>
        obtain ⟨_, t, h1, h⟩ := kbind_ok h
        cases h
        obtain ⟨hk, h1_s⟩ := need_ok h1
        simp only [Bool.and_eq_true, beq_iff_eq] at hk
        subst_vars; exact ⟨hs, .dfltStr (by simp [lookup_kinds, hv, hk.2]) (hl _ (by simp [Expr.texts]))⟩
      · exact (bad_ok h).elim
    | .call f as =>
      by_cases h1 : f = "has"
      · subst h1
        simp only [kindOf] at h
        split at h
        · split at h
          · obtain ⟨_, t, h2, h⟩ := kbind_ok h
            cases h; cases (need_ok h2).2
            subst_vars; exact ⟨hs, .has⟩
          · exact (bad_ok h).elim
        · exact (bad_ok h).elim
      by_cases h2 : f = "len"
      · subst h2
        simp only [kindOf] at h
        split at h
        · next a =>
          obtain ⟨ka, t1, h3, h⟩ := kbind_ok h
          obtain ⟨_, t2, h4, h⟩ := kbind_ok h
          cases h
          obtain ⟨hk, h4_s⟩ := need_ok h4
          obtain ⟨ht1, ha⟩ := ih ctx a s ka t1 hs (litsOk_arg hl (List.mem_singleton_self a)) h3
          simp only [Bool.or_eq_true, beq_iff_eq] at hk
          subst_vars; exact ⟨ht1, .len ha hk⟩
        · exact (bad_ok h).elim
      simp only [kindOf] at h
      split at h
      · next F hF =>
        obtain ⟨_, t1, h3, h⟩ := kbind_ok h
        obtain ⟨hlen, h3_s⟩ := need_ok h3
        have ht1 : TableOk env t1 := by rw [h3_s]; exact hs
        obtain ⟨ks, t2, h4, h⟩ := kbind_ok h
        obtain ⟨tbl, t3, h5, h⟩ := kbind_ok h
        rw [kstate_get] at h5
        cases h5
        obtain ⟨ht2, hkl, hka⟩ := mapM_inv (kindOf env n ctx) (TableOk env)
          (fun a ka => HasKind env.fns (kinds ctx) a ka) as t1 ks t2
          (fun a ha s b s' hs h => ih ctx a s b s' hs (litsOk_arg hl ha) h) ht1 h4
        have hlen' : as.length = F.params.length := by simpa using hlen
        have hcall : ∀ k, HasKind env.fns (F.params.zip ks) F.body k →
            HasKind env.fns (kinds ctx) (.call f as) k := fun k hb =>
          .call h1 h2 (fns_lookup hnd hF) hkl (fun j a ka ha hk => hka j a ka ha hk) hb
        split at h
        · next k hk =>
          obtain ⟨_, _, F', hF', _, hb⟩ := ht2 f ks k (mem_of_lookup hk)
          rw [hF] at hF'; cases hF'
          have := hcall k hb
          cases h
          exact ⟨ht2, this⟩
        · obtain ⟨k, t4, h6, h⟩ := kbind_ok h
          obtain ⟨ht4, hb⟩ := ih _ F.body t2 k t4 ht2 (hfl f F hF) h6
          rw [kinds_args] at hb
          have hc := hcall k hb
          have htab : TableOk env (((f, ks), k) :: t4) := by
            intro g ks' k' hm
            rcases List.mem_cons.mp hm with he | hm
            · cases he
              exact ⟨h1, h2, F, hF, by rw [hkl, hlen'], hb⟩
            · exact ht4 g ks' k' hm
          obtain ⟨_, t5, h7, h⟩ := kbind_ok h
          simp only [modify, modifyGet, StateT.run] at h7
          cases h7
          cases h
          exact ⟨htab, hc⟩
      · exact (bad_ok h).elim

/-! ## Patterns: the capture ranges' ends -/

/-- The text literals of a pattern: those of its capture ranges' ends. -/
def Pat.texts : Pat → List String
  | .cap _ p r => p.texts ++ (match r with | some (lo, hi) => lo.texts ++ hi.texts | none => [])
  | .group p | .opt p | .star p | .count p _ _ => p.texts
  | .seq ps | .alt ps => ps.attach.flatMap fun ⟨p, _⟩ => p.texts
  | _ => []
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

def Pat.LitsOk (p : Pat) : Prop := ∀ s ∈ p.texts, s.length ≤ maxText

theorem Pat.texts_seq (ps : List Pat) : (Pat.seq ps).texts = ps.flatMap Pat.texts := by rw [Pat.texts]; simp
theorem Pat.texts_alt (ps : List Pat) : (Pat.alt ps).texts = ps.flatMap Pat.texts := by rw [Pat.texts]; simp

theorem Pat.litsOk_sub {p q : Pat} (h : p.LitsOk) (hs : ∀ s ∈ q.texts, s ∈ p.texts) : q.LitsOk :=
  fun s h' => h s (hs s h')

theorem foldlM_inv_k {α β : Type} (f : β → α → KindM β) (P : KState → Prop) :
    ∀ (l : List α) (b : β) (s : KState) (r : β) (s' : KState),
      (∀ x ∈ l, ∀ b t r t', P t → (f b x).run t = .ok (r, t') → P t') → P s →
      (l.foldlM f b).run s = .ok (r, s') → P s'
  | [], _, s, _, _, _, hs, h => by simp only [List.foldlM_nil] at h; cases h; exact hs
  | a :: l, b, s, r, s', hf, hs, h => by
    simp only [List.foldlM_cons] at h
    obtain ⟨b', t, h1, h⟩ := kbind_ok h
    exact foldlM_inv_k f P l b' t r s' (fun x hx => hf x (List.mem_cons_of_mem _ hx))
      (hf a List.mem_cons_self b s b' t hs h1) h

/-- **Scoping a pattern keeps the table of checked calls**, and kinds its capture ranges' ends. -/
theorem scopePat_table (env : Env) (fuel : Nat) (hnd : (env.map (·.1)).Nodup)
    (hfl : ∀ f F, env.fn? f = some F → F.body.LitsOk) :
    ∀ (p : Pat) (rep : Bool) (bound : List String) (s : KState) (r : List (String × Bool)) (s' : KState),
      TableOk env s → p.LitsOk → (scopePat env fuel rep bound p).run s = .ok (r, s') → TableOk env s'
  | .lit _, _, _, s, r, s', hs, _, h => by rw [scopePat] at h; cases h; exact hs
  | .range lo hi, rep, bound, s, r, s', hs, _, h => by
    rw [scopePat] at h
    obtain ⟨_, t, h1, h2⟩ := kbind_ok h
    obtain ⟨_, ht⟩ := need_ok h1
    cases h2; rw [ht]; exact hs
  | .name n, rep, bound, s, r, s', hs, _, h => by
    rw [scopePat] at h
    split at h
    · cases h; exact hs
    · split at h
      · obtain ⟨_, t, h1, h2⟩ := kbind_ok h
        obtain ⟨_, ht⟩ := need_ok h1
        cases h2; rw [ht]; exact hs
      · exact (bad_ok h).elim
      · exact (bad_ok h).elim
  | .group p, rep, bound, s, r, s', hs, hl, h => by
    rw [scopePat] at h
    exact scopePat_table env fuel hnd hfl p rep bound s r s' hs (Pat.litsOk_sub hl fun _ h => by rw [Pat.texts]; exact h) h
  | .opt p, rep, bound, s, r, s', hs, hl, h => by
    rw [scopePat] at h
    exact scopePat_table env fuel hnd hfl p rep bound s r s' hs (Pat.litsOk_sub hl fun _ h => by rw [Pat.texts]; exact h) h
  | .star p, rep, bound, s, r, s', hs, hl, h => by
    rw [scopePat] at h
    exact scopePat_table env fuel hnd hfl p true bound s r s' hs (Pat.litsOk_sub hl fun _ h => by rw [Pat.texts]; exact h) h
  | .count p lo hi, rep, bound, s, r, s', hs, hl, h => by
    rw [scopePat] at h
    obtain ⟨_, t, h1, h2⟩ := kbind_ok h
    obtain ⟨_, ht⟩ := need_ok h1
    exact scopePat_table env fuel hnd hfl p true bound t r s' (by rw [ht]; exact hs)
      (Pat.litsOk_sub hl fun _ h => by rw [Pat.texts]; exact h) h2
  | .cap x p none, rep, bound, s, r, s', hs, hl, h => by
    have hlp : p.LitsOk := Pat.litsOk_sub hl fun _ h => by rw [Pat.texts]; simpa using h
    rw [scopePat] at h
    obtain ⟨_, t1, h1, h⟩ := kbind_ok h
    obtain ⟨_, t2, h2, h⟩ := kbind_ok h
    obtain ⟨inner, t3, h3, h⟩ := kbind_ok h
    obtain ⟨_, e1⟩ := need_ok h1
    obtain ⟨_, e2⟩ := need_ok h2
    have ht3 := scopePat_table env fuel hnd hfl p rep _ t2 inner t3 (by rw [e2, e1]; exact hs) hlp h3
    cases h; exact ht3
  | .cap x p (some (lo, hi)), rep, bound, s, r, s', hs, hl, h => by
    have hlp : p.LitsOk := Pat.litsOk_sub hl fun _ h => by rw [Pat.texts]; exact List.mem_append_left _ h
    have hrl : ∀ s ∈ lo.texts ++ hi.texts, s.length ≤ maxText := fun s h' =>
      hl s (by rw [Pat.texts]; exact List.mem_append_right _ h')
    rw [scopePat] at h
    obtain ⟨_, t1, h1, h⟩ := kbind_ok h
    obtain ⟨_, t2, h2, h⟩ := kbind_ok h
    obtain ⟨inner, t3, h3, h⟩ := kbind_ok h
    obtain ⟨_, e1⟩ := need_ok h1
    obtain ⟨_, e2⟩ := need_ok h2
    have ht3 := scopePat_table env fuel hnd hfl p rep _ t2 inner t3 (by rw [e2, e1]; exact hs) hlp h3
    obtain ⟨_, t4, h4, h⟩ := kbind_ok h
    obtain ⟨_, t5, h5, h⟩ := kbind_ok h
    obtain ⟨klo, t6, h6, h⟩ := kbind_ok h
    obtain ⟨khi, t7, h7, h⟩ := kbind_ok h
    obtain ⟨_, t8, h8, h⟩ := kbind_ok h
    obtain ⟨_, e4⟩ := need_ok h4
    obtain ⟨_, e5⟩ := need_ok h5
    obtain ⟨_, e8⟩ := need_ok h8
    obtain ⟨ht6, _⟩ := kindOf_hasKind env hnd hfl fuel [] lo t5 klo t6 (by rw [e5, e4]; exact ht3)
      (fun s h' => hrl s (List.mem_append_left _ h')) h6
    obtain ⟨ht7, _⟩ := kindOf_hasKind env hnd hfl fuel [] hi t6 khi t7 ht6
      (fun s h' => hrl s (List.mem_append_right _ h')) h7
    cases h; rw [e8]; exact ht7
  | .seq ps, rep, bound, s, r, s', hs, hl, h => by
    rw [scopePat] at h
    refine foldlM_inv_k _ (TableOk env) _ _ _ _ _ (fun q hq b t r t' ht hq' => ?_) hs h
    have hmem : q.1 ∈ ps := q.2
    obtain ⟨inner, t'', h2, h3⟩ := kbind_ok hq'
    cases h3
    exact scopePat_table env fuel hnd hfl q.1 rep _ t inner _ ht (Pat.litsOk_sub hl fun _ h => by
      rw [Pat.texts_seq]; exact List.mem_flatMap.mpr ⟨q.1, q.2, h⟩) h2
  | .alt ps, rep, bound, s, r, s', hs, hl, h => by
    rw [scopePat] at h
    refine foldlM_inv_k _ (TableOk env) _ _ _ _ _ (fun q hq b t r t' ht hq' => ?_) hs h
    have hmem : q.1 ∈ ps := q.2
    obtain ⟨inner, t'', h2, h3⟩ := kbind_ok hq'
    cases h3
    exact scopePat_table env fuel hnd hfl q.1 rep _ t inner _ ht (Pat.litsOk_sub hl fun _ h => by
      rw [Pat.texts_alt]; exact List.mem_flatMap.mpr ⟨q.1, q.2, h⟩) h2
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

end Haus.RuleLang
