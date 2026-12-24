import Haus.RuleLang.Proofs.LoadLoops

/-!
# What `load` returns

The definitions `load` builds (`loadDefs`) keep `EnvOk` (each name once,
classes and named patterns well formed), and every compiled type's rule is
well formed (`CType.Ok`): each pattern a core with no tag in a repetition,
well-formed sets, distinct tags below its tag count, unambiguous; each
condition expression kinded (`HasKind`) with the functions evaluation
calls, which agree with the ones the checks read (`AgreeFns`).
-/

namespace Haus.RuleLang
open Haus

/-! ## Text literals of a file -/

def Def.LitsOk : Def → Prop
  | .fn _ _ body => body.LitsOk
  | .pat _ body conds => body.LitsOk ∧ ∀ cd ∈ conds, cd.LitsOk
  | .type _ _ _ (some r) => ∀ c ∈ r.clauses, c.LitsOk
  | _ => True

theorem Cond.litsOk_of {cd : Cond} (h : ∀ s ∈ cd.texts, s.length ≤ maxText) : cd.LitsOk := by
  obtain ⟨b, m⟩ := cd
  cases b <;> exact h

theorem Def.litsOk_of {d : Def} (h : ∀ s ∈ d.texts, s.length ≤ maxText) : d.LitsOk := by
  cases d with
  | fn _ _ body => exact h
  | pat _ body conds =>
    refine ⟨fun s hs => h s (List.mem_append_left _ hs), fun cd hcd => Cond.litsOk_of fun s hs => ?_⟩
    exact h s (List.mem_append_right _ (List.mem_flatMap.mpr ⟨cd, hcd, hs⟩))
  | type _ _ _ r =>
    cases r with
    | none => trivial
    | some r =>
      intro c hc
      have hc' : ∀ s, s ∈ (match c with | .tag p _ => p.texts | .case _ conds => conds.flatMap Cond.texts) →
          s.length ≤ maxText := fun s hs => h s (List.mem_flatMap.mpr ⟨c, hc, hs⟩)
      cases c with
      | tag p _ => exact hc'
      | case _ conds => exact fun cd hcd => Cond.litsOk_of fun s hs => hc' s (List.mem_flatMap.mpr ⟨cd, hcd, hs⟩)
  | cls | imp => trivial

/-- **The file's text literals are within the string limit**, read off `load`'s check (`checkTexts`). -/
theorem checkTexts_ok {ds : List Def} {u : Unit} (h : checkTexts ds = .ok u) : ∀ d ∈ ds, d.LitsOk := by
  unfold checkTexts check at h
  dsimp only at h
  split at h
  · next hall =>
    intro d hd
    refine Def.litsOk_of fun s hs => ?_
    have := List.all_eq_true.mp hall s (List.mem_flatMap.mpr ⟨d, hd, hs⟩)
    simpa [maxText] using this
  · cases h

/-- Every function body's text literals are within the limit. -/
def FnLits (env : Env) : Prop := ∀ f F, (f, Entry.fn F) ∈ env → F.body.LitsOk

theorem FnLits.fn? {env : Env} (h : FnLits env) : ∀ f F, env.fn? f = some F → F.body.LitsOk :=
  fun f F hf => h f F (fn?_mem hf)

/-! ## Compiled rules -/

/--
A compiled `s is p`: the automaton of a core with no tag in a repetition,
well-formed sets, distinct tags below `tags`, unambiguous; every capture
range it checks is on a tag whose body reads at most `maxDigits` characters.
-/
def IsC.Ok (c : IsC) : Prop :=
  ∃ e : Core, c.auto = e.auto ∧ e.StarsUntagged ∧ e.SetsOk ∧ e.SetsNonempty ∧ e.tagList.Nodup ∧ (∀ k ∈ e.tagList, k < c.tags) ∧
    c.auto.ambiguous = false ∧
    ∀ k lo hi, PostCheck.range k lo hi ∈ c.checks → ∃ a, TagSub k a e ∧ Within (some maxDigits) a

/-- A compiled type's rule: its patterns well formed, its condition expressions kinded (given the text literals' limit `L`). -/
structure CType.Ok (L : Prop) (fns : Fns) (T : CType) : Prop where
  tag : ∀ c, T.tagRule = some c → c.Ok
  is : ∀ bc ∈ T.cases, ∀ c, CCond.is c ∈ bc.2 → c.Ok
  expr : L → ∀ bc ∈ T.cases, ∀ e m, CCond.expr e m ∈ bc.2 → ∃ Γ, HasKind fns Γ e .bool

theorem CType.Ok.weaken {L L' : Prop} {fns : Fns} {T : CType} (h : T.Ok L fns) (hL : L' → L) : T.Ok L' fns :=
  ⟨h.tag, h.is, fun l => h.expr (hL l)⟩

/-- `HasKind` holds with more functions after the ones it calls. -/
theorem HasKind.append {fns : Fns} {Γ : List (String × Kind)} {e : Expr} {k : Kind} (h : HasKind fns Γ e k)
    (more : Fns) : HasKind (fns ++ more) Γ e k := by
  induction h with
  | num => exact .num
  | str h => exact .str h
  | var h => exact .var h
  | paren _ ih => exact .paren ih
  | neg _ ih => exact .neg ih
  | add _ _ ih1 ih2 => exact .add ih1 ih2
  | sub _ _ ih1 ih2 => exact .sub ih1 ih2
  | mul _ _ hl ih1 ih2 => exact .mul ih1 ih2 hl
  | div _ hm ih => exact .div ih hm
  | mod _ hm ih => exact .mod ih hm
  | cmp _ _ ih1 ih2 => exact .cmp ih1 ih2
  | range _ _ _ ih1 ih2 ih3 => exact .range ih1 ih2 ih3
  | set _ ih => exact .set ih
  | not _ ih => exact .not ih
  | and _ _ ih1 ih2 => exact .and ih1 ih2
  | or _ _ ih1 ih2 => exact .or ih1 ih2
  | ite _ _ _ ih1 ih2 ih3 => exact .ite ih1 ih2 ih3
  | dfltNum h => exact .dfltNum h
  | dfltStr h hs => exact .dfltStr h hs
  | has => exact .has
  | len _ hk ih => exact .len ih hk
  | call h1 h2 hf hl _ _ iha ihb =>
    exact .call h1 h2 (by rw [List.lookup_append, hf]; rfl) hl iha ihb

theorem fns_append (a b : Env) : (a ++ b).fns = b.fns ++ a.fns := by
  simp [Env.fns, List.reverse_append, List.filterMap_append]

theorem CType.Ok.append {L : Prop} {fns : Fns} {T : CType} (h : T.Ok L fns) (more : Fns) : T.Ok L (fns ++ more) :=
  ⟨h.tag, h.is, fun l bc hbc e m hm => let ⟨Γ, hk⟩ := h.expr l bc hbc e m hm; ⟨Γ, hk.append more⟩⟩

/-- The table of the functions called so far stays one of checked calls when a definition is added. -/
theorem TableOk.cons {env : Env} {n : String} {e : Entry} {tbl : KState} (h : TableOk env tbl)
    (hn : n ∉ env.map (·.1)) : TableOk ((n, e) :: env) tbl := by
  intro f ks r hm
  obtain ⟨h1, h2, F, hF, hl, hk⟩ := h f ks r hm
  have hne : f ≠ n := fun he => hn (he ▸ List.mem_map.mpr ⟨(f, .fn F), fn?_mem hF, rfl⟩)
  refine ⟨h1, h2, F, ?_, hl, ?_⟩
  · have hlk : ((n, e) :: env).lookup f = env.lookup f := by
      have : (f == n) = false := by simpa using hne
      simp [List.lookup_cons, this]
    unfold Env.fn? at hF ⊢; rw [hlk]; exact hF
  · rw [show ((n, e) :: env) = [(n, e)] ++ env from rfl, fns_append]
    exact hk.append _

/-- **A named pattern leaves a table of checked calls**: its step 3 kinds its conditions and capture ranges' ends. -/
theorem loadPat_table {env : Env} {fuel : Nat} {tbl tbl' : KState} {spent : Nat} {body : Pat} {conds : List Cond}
    {P : PatEntry} (hnd : (env.map (·.1)).Nodup) (htbl : TableOk env tbl)
    (hL : (∀ f F, env.fn? f = some F → F.body.LitsOk) ∧ body.LitsOk ∧ ∀ cd ∈ conds, cd.LitsOk)
    (h : loadPat env fuel tbl spent body conds = .ok (P, tbl')) : TableOk env tbl' := by
  unfold loadPat at h
  obtain ⟨⟨ctx, s⟩, h0, h⟩ := bind_ok h
  obtain ⟨a, t, h1, h1'⟩ := kbind_ok h0
  dsimp only at h1'
  obtain ⟨_, t', h2, h3⟩ := kbind_ok h1'
  cases h3
  have htt := scopePat_table env fuel hnd hL.1 body false [] tbl a t htbl hL.2.1 h1
  have H3 := forIn_inv_k _ _ (fun _ _ u => TableOk env u) ?s3 _ _ htt _ _ h2
  case s3 =>
    intro pre cd rest _ u r u' hcl hI hf
    have hlc : cd.LitsOk := hL.2.2 cd (by rw [hcl]; simp)
    obtain ⟨body', msg'⟩ := cd
    cases body' with
    | is x p =>
      obtain ⟨_, _, g1, _⟩ := kbind_ok hf
      exact (bad_ok g1).elim
    | expr e =>
      obtain ⟨_, u1, g1, hf⟩ := kbind_ok hf
      cases hf
      unfold condKind at g1
      obtain ⟨k, u2, g2, g3⟩ := kbind_ok g1
      obtain ⟨_, e3⟩ := need_ok g3
      obtain ⟨hu2, _⟩ := kindOf_hasKind env hnd hL.1 fuel _ e u k u2 hI hlc g2
      exact ⟨_, rfl, by rw [e3]; exact hu2⟩
  dsimp only at h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  split at h
  · cases h; exact H3
  · cases h; exact H3

/-- **A type's rule loads well formed.** -/
theorem loadType_ok {env : Env} {types : Types} {fuel : Nat} {tbl tbl' : KState} {spent : Nat} {name : String}
    {ps : List String} {body : Ty} {r : Rule} {T : CType} (henv : EnvOk env) (htbl : TableOk env tbl)
    (h : loadType env types fuel tbl spent name ps body r = .ok (T, tbl')) :
    T.Ok (FnLits env ∧ ∀ c ∈ r.clauses, c.LitsOk) env.fns := by
  obtain ⟨h3, h4, h6t, h6c, -⟩ := loadType_steps henv.nodup htbl h
  refine ⟨fun c hc => ?_, fun bc hbc c hc => ?_, fun hL bc hbc e m hm => ?_⟩
  · obtain ⟨p, msg, hmem, hauto, htags, hamb, hchk⟩ := h6t c hc
    have hwf : PatWF env false p := h3 _ hmem
    have hx := (expand_ok env fuel henv hwf).2 0
    refine ⟨_, hauto, hx.stars, hx.sets, hx.nonempty, hx.nodup, fun k hk => by rw [htags]; exact (hx.range k hk).2, hamb,
      fun k lo hi hm => ?_⟩
    rw [hchk] at hm
    exact expand_ranges env fuel henv hwf (h4 _ hmem) 0 k lo hi hm
  · obtain ⟨conds, hmem, hcc⟩ := h6c bc hbc
    obtain ⟨p, msg, hcd, hauto, htags, hamb, hchk⟩ := hcc _ hc
    have hwf : PatWF env false p := h3 _ hmem _ hcd
    have hx := (expand_ok env fuel henv hwf).2 0
    refine ⟨_, hauto, hx.stars, hx.sets, hx.nonempty, hx.nodup, fun k hk => by rw [htags]; exact (hx.range k hk).2, hamb,
      fun k lo hi hm => ?_⟩
    rw [hchk] at hm
    exact expand_ranges env fuel henv hwf (h4 _ hmem _ hcd) 0 k lo hi hm
  · obtain ⟨conds, hmem, hcc⟩ := h6c bc hbc
    obtain ⟨msg, hcd⟩ := hcc _ hm
    exact h3 _ hmem _ hcd ⟨hL.1.fn?, hL.2⟩

/-! ## Classes -/

theorem foldlM_inv_e {α β : Type} (f : β → α → Load β) (P : β → Prop) :
    ∀ (l : List α) (b r : β), (∀ x ∈ l, ∀ b r, P b → f b x = .ok r → P r) → P b → l.foldlM f b = .ok r → P r
  | [], b, r, _, hb, h => by simp only [List.foldlM_nil] at h; cases h; exact hb
  | a :: l, b, r, hf, hb, h => by
    simp only [List.foldlM_cons] at h
    obtain ⟨b', h1, h⟩ := bind_ok h
    exact foldlM_inv_e f P l b' r (fun x hx => hf x (List.mem_cons_of_mem _ hx)) (hf a List.mem_cons_self b b' hb h1) h

/-- A class loads as non-empty well-formed ranges. -/
theorem loadClass_ok {env : Env} {items : List CItem} {s : CharSet} (henv : EnvOk env)
    (h : loadClass env items = .ok s) : s.Ok ∧ s ≠ [] := by
  unfold loadClass at h
  cases items with
  | nil => simp [List.isEmpty] at h; cases h
  | cons a rest =>
    simp only [List.isEmpty, Bool.false_eq_true, ite_false] at h
    obtain ⟨s₀, h₀, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h
    cases h
    have step : ∀ (item : CItem) (acc r : CharSet), acc.Ok →
        ((match item with
          | .char s => match s.toList with
            | [c] => .ok (acc ++ [(c.toNat, c.toNat)])
            | _ => invalid "a character of a character set is one character"
          | .range lo hi => if rangeOk lo hi then .ok (acc ++ rangeSet lo hi) else invalid "a range of one kind, in order"
          | .name n => match env.class? n with
            | some s => .ok (acc ++ s)
            | none => invalid s!"{n} is not a character set defined before") : Load CharSet) = .ok r →
        r.Ok ∧ r ≠ [] := by
      intro item acc r hacc hr
      cases item with
      | char c =>
        simp only at hr
        split at hr
        · next d _ => cases hr; exact ⟨charSet_ok_append hacc (charSet_ok_single d), by simp⟩
        · cases hr
      | range lo hi =>
        simp only at hr
        split at hr
        · next hok =>
          cases hr
          exact ⟨charSet_ok_append hacc (rangeSet_ok hok), fun he => rangeSet_ne_nil hok (List.append_eq_nil_iff.mp he).2⟩
        · cases hr
      | name n =>
        simp only at hr
        split at hr
        · next cs hc =>
          cases hr
          exact ⟨charSet_ok_append hacc (henv.class hc), fun he => henv.class_ne_nil hc (List.append_eq_nil_iff.mp he).2⟩
        · cases hr
    simp only [List.foldlM_cons] at h₀
    obtain ⟨b₁, hb₁, hrest⟩ := bind_ok h₀
    have h1 := step a [] b₁ (fun _ h => by cases h) hb₁
    have hfinal := foldlM_inv_e _ (fun (x : CharSet) => x.Ok ∧ x ≠ []) rest b₁ s₀
      (fun item _ acc r hacc hr => step item acc r hacc.1 hr) h1 hrest
    exact ⟨charSet_ok_merged hfinal.1, charSet_merged_ne_nil hfinal.2⟩

/-! ## The definitions -/

theorem not_mem_of_lookup_none {β : Type} : ∀ {l : List (String × β)} {a : String},
    l.lookup a = none → a ∉ l.map (·.1)
  | [], _, _ => by simp
  | (b, v) :: l, a, h => by
    simp only [List.lookup_cons] at h
    split at h
    · cases h
    · next hne =>
      simp only [List.map_cons, List.mem_cons, not_or]
      exact ⟨fun e => by subst e; simp at hne, not_mem_of_lookup_none h⟩

theorem fresh_ok {env : Env} {n : String} {u : Unit} (h : fresh env n = .ok u) : n ∉ env.map (·.1) := by
  unfold fresh check at h
  split at h
  · next hn => exact not_mem_of_lookup_none (by simpa using hn)
  · cases h

theorem EnvOk.cons {env : Env} {n : String} {e : Entry} (henv : EnvOk env) (hn : n ∉ env.map (·.1)) (he : e.Ok) :
    EnvOk ((n, e) :: env) :=
  ⟨List.nodup_cons.mpr ⟨hn, henv.nodup⟩, fun ne hne => by
    rcases List.mem_cons.mp hne with rfl | hne
    · exact he
    · exact henv.ok ne hne⟩

/-- **The definitions load well formed**, each type's rule with the definitions before it. -/
theorem loadDefs_ok (types : Types) (fuel : Nat) :
    ∀ (ds : List Def) (env : Env) (acc : List CType) (seen : List String) (tbl : KState) (spent : Nat)
      (env' : Env) (ts : List CType),
      EnvOk env → FnLits env → TableOk env tbl → (∀ d ∈ ds, d.LitsOk) →
      loadDefs types fuel env acc seen tbl spent ds = .ok (env', ts) →
      EnvOk env' ∧ (∃ more, env' = more ++ env) ∧
      ((∀ d ∈ ds, d.LitsOk) → FnLits env → FnLits env') ∧
      ∀ T ∈ ts, T ∈ acc ∨ ∃ envT, (∃ more, env' = more ++ envT) ∧ EnvOk envT ∧
        T.Ok ((∀ d ∈ ds, d.LitsOk) ∧ FnLits envT) envT.fns
  | [], env, acc, seen, tbl, _, env', ts, henv, _, _, _, h => by
    simp only [loadDefs] at h; cases h
    exact ⟨henv, ⟨[], rfl⟩, fun _ h => h, fun T hT => .inl hT⟩
  | d :: ds, env, acc, seen, tbl, spent, env', ts, henv, hfl0, htbl, hl0, h => by
    have ih := loadDefs_ok types fuel ds
    have hd0 : d.LitsOk := hl0 d List.mem_cons_self
    have lift : ∀ env1 acc1 seen1 tbl1 spent1, EnvOk env1 → (∃ more, env1 = more ++ env) →
        (FnLits env → d.LitsOk → FnLits env1) → TableOk env1 tbl1 →
        (∀ T ∈ acc1, T ∈ acc ∨ ∃ envT, (∃ more, env1 = more ++ envT) ∧
          EnvOk envT ∧ T.Ok ((∀ d' ∈ d :: ds, d'.LitsOk) ∧ FnLits envT) envT.fns) →
        loadDefs types fuel env1 acc1 seen1 tbl1 spent1 ds = .ok (env', ts) →
        EnvOk env' ∧ (∃ more, env' = more ++ env) ∧
        ((∀ d' ∈ d :: ds, d'.LitsOk) → FnLits env → FnLits env') ∧
        ∀ T ∈ ts, T ∈ acc ∨ ∃ envT, (∃ more, env' = more ++ envT) ∧ EnvOk envT ∧
          T.Ok ((∀ d' ∈ d :: ds, d'.LitsOk) ∧ FnLits envT) envT.fns := by
      intro env1 acc1 seen1 tbl1 spent1 henv1 ⟨m1, hm1⟩ hfl1 htbl1 hacc1 h'
      obtain ⟨henv', ⟨m2, hm2⟩, hfl', hts⟩ := ih env1 acc1 seen1 tbl1 spent1 env' ts henv1 (hfl1 hfl0 hd0) htbl1
        (fun d' hd' => hl0 d' (List.mem_cons_of_mem _ hd')) h'
      refine ⟨henv', ⟨m2 ++ m1, by rw [hm2, hm1, List.append_assoc]⟩,
        fun hl hf => hfl' (fun d' hd' => hl d' (List.mem_cons_of_mem _ hd')) (hfl1 hf (hl d List.mem_cons_self)),
        fun T hT => ?_⟩
      rcases hts T hT with hT | ⟨envT, ⟨m3, hm3⟩, henvT, hok⟩
      · rcases hacc1 T hT with hT | ⟨envT, ⟨m3, hm3⟩, henvT, hok⟩
        · exact .inl hT
        · exact .inr ⟨envT, ⟨m2 ++ m3, by rw [hm2, hm3, List.append_assoc]⟩, henvT, hok⟩
      · exact .inr ⟨envT, ⟨m3, hm3⟩, henvT,
          hok.weaken fun ⟨hl, hf⟩ => ⟨fun d' hd' => hl d' (List.mem_cons_of_mem _ hd'), hf⟩⟩
    cases d with
    | cls n items =>
      simp only [loadDefs] at h
      obtain ⟨_, hfr, h⟩ := bind_ok h
      obtain ⟨cs, hcs, h⟩ := bind_ok h
      refine lift _ acc seen tbl _ (henv.cons (fresh_ok hfr) (show Entry.Ok (.cls cs) from loadClass_ok henv hcs))
        ⟨[_], rfl⟩ ?_ (htbl.cons (fresh_ok hfr)) (fun T hT => .inl hT) h
      intro hf _ f F hm
      rcases List.mem_cons.mp hm with he | hm
      · cases he
      · exact hf f F hm
    | fn n ps body =>
      simp only [loadDefs] at h
      obtain ⟨_, hfr, h⟩ := bind_ok h
      obtain ⟨F, hF, h⟩ := bind_ok h
      refine lift _ acc seen tbl _ (henv.cons (fresh_ok hfr) (show Entry.Ok (.fn F) from loadFn_inlinable hF))
        ⟨[_], rfl⟩ ?_ (htbl.cons (fresh_ok hfr)) (fun T hT => .inl hT) h
      intro hf hd f F' hm
      rcases List.mem_cons.mp hm with he | hm
      · cases he
        unfold loadFn at hF
        obtain ⟨_, _, hF⟩ := bind_ok hF
        obtain ⟨_, _, hF⟩ := bind_ok hF
        obtain ⟨_, _, hF⟩ := bind_ok hF
        cases hF
        exact hd
      · exact hf f F' hm
    | pat n body conds =>
      simp only [loadDefs] at h
      obtain ⟨_, hfr, h⟩ := bind_ok h
      obtain ⟨⟨P, t⟩, hP, h⟩ := bind_ok h
      dsimp only at h
      have ht := loadPat_table henv.nodup htbl ⟨hfl0.fn?, (hd0 : body.LitsOk ∧ ∀ cd ∈ conds, cd.LitsOk)⟩ hP
      refine lift _ acc seen t _ (henv.cons (fresh_ok hfr) (show Entry.Ok (.pat P) from loadPat_ok henv hP))
        ⟨[_], rfl⟩ ?_ (ht.cons (fresh_ok hfr)) (fun T hT => .inl hT) h
      intro hf _ f F hm
      rcases List.mem_cons.mp hm with he | hm
      · cases he
      · exact hf f F hm
    | type n ps body r =>
      simp only [loadDefs] at h
      obtain ⟨_, _, h⟩ := bind_ok h
      cases r with
      | some r =>
        simp only at h
        obtain ⟨⟨T, t⟩, hT, h⟩ := bind_ok h
        dsimp only at h
        have ht := (loadType_steps henv.nodup htbl hT).2.2.2.2
          ⟨hfl0.fn?, (hd0 : ∀ c ∈ r.clauses, c.LitsOk)⟩
        refine lift env (acc ++ [T]) _ t _ henv ⟨[], rfl⟩ (fun hf _ => hf) ht (fun T' hT' => ?_) h
        rcases List.mem_append.mp hT' with hT' | hT'
        · exact .inl hT'
        · simp only [List.mem_singleton] at hT'; subst hT'
          exact .inr ⟨env, ⟨[], rfl⟩, henv, (loadType_ok henv htbl hT).weaken fun ⟨hl, hf⟩ =>
            ⟨hf, (hl (.type n ps body (some r)) List.mem_cons_self : ∀ c ∈ r.clauses, c.LitsOk)⟩⟩
      | none =>
        simp only at h
        refine lift env (acc ++ [⟨n, none, []⟩]) _ tbl _ henv ⟨[], rfl⟩ (fun hf _ => hf) htbl (fun T' hT' => ?_) h
        rcases List.mem_append.mp hT' with hT' | hT'
        · exact .inl hT'
        · simp only [List.mem_singleton] at hT'; subst hT'
          exact .inr ⟨env, ⟨[], rfl⟩, henv, ⟨fun _ h => (by cases h), fun _ h => (by cases h),
            fun _ _ h => (by cases h)⟩⟩
    | imp =>
      simp only [loadDefs] at h
      exact lift env acc seen tbl _ henv ⟨[], rfl⟩ (fun hf _ => hf) htbl (fun T hT => .inl hT) h

end Haus.RuleLang
