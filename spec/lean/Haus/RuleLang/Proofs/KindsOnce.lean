import Haus.RuleLang.Proofs.EvalCost

/-!
# The kind step checks each function's body once

A function's parameters take the kinds of its arguments at its first call
(rules.md §6.4). `kindOf` keeps the functions called so far in its table
(`KState`), each with the kinds its first call fixed: a later call with the
same kinds is answered from the table, one with other kinds is
`rule-invalid`, and a body is checked only in the branch that then adds its
function's entry (the `none` case of the lookup, which ends in `modify`).
So the number of bodies checked is the number of entries added.

`kindOf_fresh`: in definitions as loading builds them (`GoodEnv`: each name
once, each function's body calling only functions defined before it), every
run of `kindOf` that succeeds only adds entries to the table, for functions
the expression reaches, and never two for one function: the table's names
stay distinct (`Fresh`). `scopePat_fresh`: the same for a pattern's capture
ranges' ends. `table_length_le`: a table with distinct names of functions of
the definitions has at most one entry per function. Together: over the whole
kind step, whose table goes from one definition to the next, each function's
body is checked at most once. The cost of one check (a walk of the body's
nodes, the table looked up at each call) is not counted here: see the README.
-/

namespace Haus.RuleLang
open Haus

/-- The names of the functions in a table. -/
def KState.names (s : KState) : List String := s.map (·.1.1)

/--
What a run of the kind step may do to the table: add entries in front (`new`),
each for a function of `E`, keeping the names distinct.
-/
def Fresh (E : Env) (s s' : KState) : Prop :=
  ∃ new : KState, s' = new ++ s ∧ (∀ x ∈ new, x.1.1 ∈ E.map (·.1)) ∧ (s.names.Nodup → s'.names.Nodup)

theorem Fresh.refl (E : Env) (s : KState) : Fresh E s s := ⟨[], rfl, fun _ h => (by cases h), id⟩

theorem Fresh.trans {E : Env} {s t u : KState} (h1 : Fresh E s t) (h2 : Fresh E t u) : Fresh E s u := by
  obtain ⟨n1, rfl, h1n, h1d⟩ := h1
  obtain ⟨n2, rfl, h2n, h2d⟩ := h2
  refine ⟨n2 ++ n1, by simp, fun x hx => ?_, fun h => h2d (h1d h)⟩
  rcases List.mem_append.mp hx with hx | hx
  · exact h2n x hx
  · exact h1n x hx

theorem Fresh.mono {E E' : Env} (hsub : ∀ x ∈ E.map (·.1), x ∈ E'.map (·.1)) {s t : KState} (h : Fresh E s t) :
    Fresh E' s t := by
  obtain ⟨n, rfl, hn, hd⟩ := h
  exact ⟨n, rfl, fun x hx => hsub _ (hn x hx), hd⟩

/-- Every run of `m` that succeeds is `Fresh`. -/
def Grows (E : Env) {α : Type} (m : KindM α) : Prop := ∀ s r s', m.run s = .ok (r, s') → Fresh E s s'

theorem grows_bind {E : Env} {α β : Type} {m : KindM α} {f : α → KindM β} (hm : Grows E m)
    (hf : ∀ a, Grows E (f a)) : Grows E (m >>= f) := by
  intro s r s' h
  obtain ⟨a, t, h1, h2⟩ := kbind_ok h
  exact (hm s a t h1).trans (hf a t r s' h2)

theorem grows_pure {E : Env} {α : Type} (a : α) : Grows E (pure a : KindM α) := by
  intro s r s' h; cases h; exact Fresh.refl E s

theorem grows_need {E : Env} (b : Bool) (reason : String) : Grows E (need b reason) := by
  intro s r s' h
  obtain ⟨_, e⟩ := need_ok h
  subst e; exact Fresh.refl E _

theorem grows_bad {E : Env} {α : Type} (reason : String) : Grows E (bad reason : KindM α) := by
  intro s r s' h; exact (bad_ok h).elim

theorem grows_mapM {E : Env} {α β : Type} (f : α → KindM β) :
    ∀ (as : List α), (∀ a ∈ as, Grows E (f a)) → Grows E (as.mapM f)
  | [], _ => by simp only [List.mapM_nil]; exact grows_pure _
  | a :: as, h => by
    simp only [List.mapM_cons]
    exact grows_bind (h a List.mem_cons_self) fun _ =>
      grows_bind (grows_mapM f as fun x hx => h x (List.mem_cons_of_mem _ hx)) fun _ => grows_pure _

/-! ## The definitions, each function with those before it -/

/-- A function of `E` stands in it with the definitions before it after it, and its body calls only those. -/
theorem fnsOk_split : ∀ (E : Env), FnsOk E → ∀ f F, E.fn? f = some F →
    ∃ (pre : List (String × Entry)) (E' : Env), E = pre ++ (f, .fn F) :: E' ∧
      AllCalls (fun g => (E'.fn? g).isSome) F.body
  | [], _, f, F, h => by simp [Env.fn?] at h
  | (n, x) :: E, hE, f, F, h => by
    rw [fn?_cons] at h
    by_cases hf : f = n
    · simp only [hf, ite_true] at h
      cases x with
      | fn G =>
        cases h
        simp only [FnsOk] at hE
        subst hf
        exact ⟨[], E, rfl, hE.2.2.2⟩
      | _ => cases h
    · simp only [hf, ite_false] at h
      obtain ⟨pre, E', rfl, h'⟩ := fnsOk_split E (fnsOk_tail hE) f F h
      exact ⟨(n, x) :: pre, E', rfl, h'⟩

/-- A function of a suffix is the one the whole definitions find, when every name is defined once. -/
theorem fn?_suffix : ∀ (pre : List (String × Entry)) (E : Env) {g : String} {G : FnEntry},
    ((pre ++ E).map (·.1)).Nodup → E.fn? g = some G → Env.fn? (pre ++ E) g = some G
  | [], _, _, _, _, h => h
  | (n, x) :: pre, E, g, G, hnd, h => by
    simp only [List.cons_append, List.map_cons, List.nodup_cons] at hnd
    have hin : g ∈ (pre ++ E).map (·.1) :=
      List.mem_map.mpr ⟨(g, .fn G), List.mem_append_right _ (fn?_mem h), rfl⟩
    have hne : g ≠ n := fun he => hnd.1 (he ▸ hin)
    show Env.fn? ((n, x) :: (pre ++ E)) g = some G
    rw [fn?_cons]; simp only [hne, ite_false]
    exact fn?_suffix pre E hnd.2 h

theorem names_suffix {pre : List (String × Entry)} {E : Env} : ∀ x ∈ E.map (·.1), x ∈ (pre ++ E).map (·.1) :=
  fun x hx => by rw [List.map_append]; exact List.mem_append_right _ hx

/-! ## The kind step -/

/--
**Each function's body is checked once.** In definitions as loading builds
them, a run of `kindOf` that succeeds on an expression calling only
functions of a suffix `E` of the definitions adds entries to the table only
for functions of `E`, and keeps the table's names distinct. The step that
matters is a call's `none` case: the check that no entry has the function's
name (a later call with other kinds) comes first, and the body, calling only
functions defined before it, can't add one.
-/
theorem kindOf_fresh (Top : Env) (hg : GoodEnv Top) :
    ∀ (n : Nat) (ctx : List (String × Var)) (e : Expr) (E : Env), (∃ pre, Top = pre ++ E) →
      (E = Top ∨ AllCalls (fun g => (E.fn? g).isSome) e) → Grows E (kindOf Top n ctx e)
  | 0, _, _, _, _, _ => by simp only [kindOf]; exact grows_bad _
  | n + 1, ctx, e, E, hE, hc => by
    have ih := kindOf_fresh Top hg n
    have k : ∀ e' a, (E = Top ∨ AllCalls (fun g => (E.fn? g).isSome) e') →
        (AllCalls (fun g => (E.fn? g).isSome) e' → AllCalls (fun g => (E.fn? g).isSome) a) →
        Grows E (kindOf Top n ctx a) :=
      fun _ a he hs => ih ctx a E hE (he.imp_right hs)
    match e with
    | .num _ => simp only [kindOf]; exact grows_pure _
    | .str _ => simp only [kindOf]; exact grows_pure _
    | .var x =>
      simp only [kindOf]
      split
      · exact grows_bind (grows_need _ _) fun _ => grows_pure _
      · exact grows_bad _
    | .paren a => simp only [kindOf]; exact k _ a hc fun h => by simpa [AllCalls] using h
    | .neg a =>
      have ha := k _ a hc fun h => by simpa [AllCalls] using h
      simp only [kindOf]
      exact grows_bind ha fun _ => grows_bind (grows_need _ _) fun _ => grows_pure _
    | .bin op a b =>
      have ha := k _ a hc fun h => by simp only [AllCalls] at h; exact h.1
      have hb := k _ b hc fun h => by simp only [AllCalls] at h; exact h.2
      cases op <;> simp only [kindOf] <;>
        exact grows_bind ha fun _ => grows_bind hb fun _ => grows_bind (grows_need _ _) fun _ =>
          by first
            | exact grows_pure _
            | exact grows_bind (grows_need _ _) fun _ => grows_pure _
    | .cmp op a b =>
      have ha := k _ a hc fun h => by simp only [AllCalls] at h; exact h.1
      have hb := k _ b hc fun h => by simp only [AllCalls] at h; exact h.2
      simp only [kindOf]
      exact grows_bind ha fun _ => grows_bind hb fun _ => grows_bind (grows_need _ _) fun _ => grows_pure _
    | .range a lo hi =>
      have ha := k _ a hc fun h => by simp only [AllCalls] at h; exact h.1
      have hlo := k _ lo hc fun h => by simp only [AllCalls] at h; exact h.2.1
      have hhi := k _ hi hc fun h => by simp only [AllCalls] at h; exact h.2.2
      simp only [kindOf]
      refine grows_bind ha fun ka => ?_
      split
      · exact grows_bind hlo fun _ => grows_bind hhi fun _ => grows_bind (grows_need _ _) fun _ => grows_pure _
      · exact grows_bind (grows_need _ _) fun _ => grows_pure _
      · exact grows_bind (grows_bad _) fun _ => grows_pure _
    | .set a ls =>
      have ha := k _ a hc fun h => by simpa [AllCalls] using h
      simp only [kindOf]
      exact grows_bind ha fun _ => grows_bind (grows_need _ _) fun _ => grows_pure _
    | .not a =>
      have ha := k _ a hc fun h => by simpa [AllCalls] using h
      simp only [kindOf]
      exact grows_bind ha fun _ => grows_bind (grows_need _ _) fun _ => grows_pure _
    | .and a b | .or a b =>
      have ha := k _ a hc fun h => by simp only [AllCalls] at h; exact h.1
      have hb := k _ b hc fun h => by simp only [AllCalls] at h; exact h.2
      simp only [kindOf]
      exact grows_bind ha fun _ => grows_bind hb fun _ => grows_bind (grows_need _ _) fun _ => grows_pure _
    | .ite c a b =>
      have hc' := k _ c hc fun h => by simp only [AllCalls] at h; exact h.1
      have ha := k _ a hc fun h => by simp only [AllCalls] at h; exact h.2.1
      have hb := k _ b hc fun h => by simp only [AllCalls] at h; exact h.2.2
      simp only [kindOf]
      exact grows_bind hc' fun _ => grows_bind (grows_need _ _) fun _ => grows_bind ha fun _ =>
        grows_bind hb fun _ => grows_bind (grows_need _ _) fun _ => grows_pure _
    | .dflt x d =>
      simp only [kindOf]
      split
      · exact grows_bind (grows_need _ _) fun _ => grows_pure _
      · exact grows_bind (grows_need _ _) fun _ => grows_pure _
      · exact grows_bad _
    | .call f as =>
      by_cases h1 : f = "has"
      · subst h1
        simp only [kindOf]
        split
        · split
          · exact grows_bind (grows_need _ _) fun _ => grows_pure _
          · exact grows_bad _
        · exact grows_bad _
      by_cases h2 : f = "len"
      · subst h2
        simp only [kindOf]
        split
        · next a =>
          exact grows_bind (k _ a hc fun h => by simpa [AllCalls] using h) fun _ =>
            grows_bind (grows_need _ _) fun _ => grows_pure _
        · exact grows_bad _
      have hgen : Gen f as := ⟨fun h => h1 h.1, fun h => h2 h.1⟩
      simp only [kindOf]
      split
      · next F hF =>
        -- The function, in `E`.
        obtain ⟨pre, hpre⟩ := hE
        have hG : E.fn? f = some F := by
          rcases hc with hc | hc
          · subst hc
            have : pre = [] := by simpa using congrArg List.length hpre
            subst this; exact hF
          · obtain ⟨G, hG⟩ := Option.isSome_iff_exists.mp ((allCalls_call hgen).mp hc).1
            have := fn?_suffix pre E (hpre ▸ hg.1) hG
            rw [← hpre, hF] at this; cases this; exact hG
        refine grows_bind (grows_need _ _) fun _ =>
          grows_bind (grows_mapM _ as fun a ha => k _ a hc fun h => ((allCalls_call hgen).mp h).2 a ha)
            fun ks => ?_
        intro s r s' h
        obtain ⟨cur, t, hcur, h⟩ := kbind_ok h
        rw [kstate_get] at hcur
        cases hcur
        split at h
        · cases h; exact Fresh.refl E _
        · -- The function's first call: no entry has its name; its body adds entries of earlier functions only.
          obtain ⟨cur, t3, hcur, h⟩ := kbind_ok h
          rw [kstate_get] at hcur
          cases hcur
          obtain ⟨_, t4, hfresh, h⟩ := kbind_ok h
          obtain ⟨hall, e4⟩ := need_ok hfresh
          subst t4
          obtain ⟨kb, t5, hbody, h⟩ := kbind_ok h
          obtain ⟨_, t6, hmod, h⟩ := kbind_ok h
          simp only [modify, modifyGet, StateT.run] at hmod
          cases hmod
          have hs' : s' = ((f, ks), kb) :: t5 := by cases h; rfl
          subst hs'
          subst hpre
          have hnd : (E.map (·.1)).Nodup := by
            have := hg.1; rw [List.map_append] at this; exact (List.nodup_append.mp this).2.1
          obtain ⟨pre', E', hsplit, hcalls⟩ := fnsOk_split E (fnsOk_suffix pre E hg.2) f F hG
          have hTop : ∃ p, pre ++ E = p ++ E' := ⟨pre ++ pre' ++ [(f, .fn F)], by simp [hsplit]⟩
          have hsub : ∀ x ∈ E'.map (·.1), x ∈ E.map (·.1) := fun x hx => by
            rw [hsplit, List.map_append, List.map_cons]
            exact List.mem_append_right _ (List.mem_cons_of_mem _ hx)
          have hnotin : f ∉ E'.map (·.1) := by
            rw [hsplit, List.map_append, List.map_cons] at hnd
            exact (List.nodup_cons.mp (List.nodup_append.mp hnd).2.1).1
          obtain ⟨nb, rfl, hnb, hdb⟩ := ih _ F.body E' hTop (.inr hcalls) _ kb t5 hbody
          refine ⟨((f, ks), kb) :: nb, rfl, fun x hx => ?_, fun hd => ?_⟩
          · rcases List.mem_cons.mp hx with rfl | hx
            · exact List.mem_map.mpr ⟨(f, .fn F), fn?_mem hG, rfl⟩
            · exact hsub _ (hnb x hx)
          · have hd' := hdb hd
            simp only [KState.names, List.map_cons, List.nodup_cons] at hd' ⊢
            refine ⟨fun hm => ?_, hd'⟩
            rw [List.map_append] at hm
            rcases List.mem_append.mp hm with hm | hm
            · obtain ⟨x, hx, hxf⟩ := List.mem_map.mp hm
              exact hnotin (hxf ▸ hnb x hx)
            · obtain ⟨x, hx, hxf⟩ := List.mem_map.mp hm
              have := List.all_eq_true.mp hall x hx
              simp [hxf] at this
      · exact grows_bad _

theorem grows_foldlM {E : Env} {α β : Type} (f : β → α → KindM β) :
    ∀ (l : List α) (b : β), (∀ x ∈ l, ∀ b, Grows E (f b x)) → Grows E (l.foldlM f b)
  | [], b, _ => by simp only [List.foldlM_nil]; exact grows_pure _
  | a :: l, b, h => by
    simp only [List.foldlM_cons]
    exact grows_bind (h a List.mem_cons_self b) fun b' =>
      grows_foldlM f l b' fun x hx => h x (List.mem_cons_of_mem _ hx)

/-- **A pattern's capture ranges' ends** (`scopePat`, step 3): the same, every function of the definitions. -/
theorem scopePat_fresh (Top : Env) (hg : GoodEnv Top) (fuel : Nat) :
    ∀ (p : Pat) (rep : Bool) (bound : List String), Grows Top (scopePat Top fuel rep bound p)
  | .lit _, _, _ => by rw [scopePat]; exact grows_pure _
  | .range lo hi, _, _ => by rw [scopePat]; exact grows_bind (grows_need _ _) fun _ => grows_pure _
  | .name n, rep, bound => by
    rw [scopePat]
    split
    · exact grows_pure _
    · split
      · exact grows_bind (grows_need _ _) fun _ => grows_pure _
      · exact grows_bad _
      · exact grows_bad _
  | .group p, rep, bound => by rw [scopePat]; exact scopePat_fresh Top hg fuel p rep bound
  | .opt p, rep, bound => by rw [scopePat]; exact scopePat_fresh Top hg fuel p rep bound
  | .star p, rep, bound => by rw [scopePat]; exact scopePat_fresh Top hg fuel p true bound
  | .count p lo hi, rep, bound => by
    rw [scopePat]; exact grows_bind (grows_need _ _) fun _ => scopePat_fresh Top hg fuel p true bound
  | .cap x p none, rep, bound => by
    rw [scopePat]
    exact grows_bind (grows_need _ _) fun _ => grows_bind (grows_need _ _) fun _ =>
      grows_bind (scopePat_fresh Top hg fuel p rep (x :: bound)) fun _ => grows_pure _
  | .cap x p (some (lo, hi)), rep, bound => by
    have top : ∀ e, Grows Top (kindOf Top fuel [] e) :=
      fun e => kindOf_fresh Top hg fuel [] e Top ⟨[], rfl⟩ (.inl rfl)
    rw [scopePat]
    exact grows_bind (grows_need _ _) fun _ => grows_bind (grows_need _ _) fun _ =>
      grows_bind (scopePat_fresh Top hg fuel p rep (x :: bound)) fun _ =>
        grows_bind (grows_need _ _) fun _ => grows_bind (grows_need _ _) fun _ =>
          grows_bind (top lo) fun _ => grows_bind (top hi) fun _ =>
            grows_bind (grows_need _ _) fun _ => grows_pure _
  | .seq ps, rep, bound => by
    rw [scopePat]
    refine grows_foldlM _ _ _ fun q _ acc => grows_bind ?_ fun _ => grows_pure _
    have := q.2
    exact scopePat_fresh Top hg fuel q.1 rep _
  | .alt ps, rep, bound => by
    rw [scopePat]
    refine grows_foldlM _ _ _ fun q _ acc => grows_bind ?_ fun _ => grows_pure _
    have := q.2
    exact scopePat_fresh Top hg fuel q.1 rep _
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/-- **The table has at most one entry per function**: its names are distinct functions of the definitions. -/
theorem table_length_le {E : Env} {s : KState} (hd : s.names.Nodup) (hin : ∀ x ∈ s, x.1.1 ∈ E.map (·.1)) :
    s.length ≤ E.length := by
  have hsub : s.names ⊆ E.map (·.1) := fun x hx => by
    obtain ⟨y, hy, rfl⟩ := List.mem_map.mp hx
    exact hin y hy
  have := List.Nodup.length_le_of_subset hd hsub
  simpa [KState.names] using this

end Haus.RuleLang
