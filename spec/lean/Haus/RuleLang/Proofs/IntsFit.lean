import Haus.RuleLang.Proofs.LoadCaptures
import Haus.RuleLang.Proofs.Loaded

/-!
# Every integer checking computes fits 64 bits

The end-to-end form of step 5's promise, for every rule `load` accepts.
-/

namespace Haus.RuleLang
open Haus

/-- Step 5's names for a pattern's captures are what loading knows of them. -/
theorem captureVars_iv (p : Pat) (ivs : List (String × Iv)) (cs : List CapInfo) :
    (captureVars p (cs.map CapInfo.key)).map (fun x => (x.fst, ({ kind := x.snd.kind, iv := ivs.lookup x.fst, capture := x.snd.capture, present := x.snd.present } : Var))) =
      capCtx ivs (present p) cs := by
  induction cs with
  | nil => rfl
  | cons c cs ih => simp only [List.map_cons, captureVars, capCtx, capVar, CapInfo.key] at ih ⊢; rw [ih]

theorem kinds_captureVars (p : Pat) (ivs : List (String × Iv)) (cs : List CapInfo) :
    kinds (captureVars p (cs.map CapInfo.key)) = kinds (capCtx ivs (present p) cs) := by
  induction cs with
  | nil => rfl
  | cons c cs ih => simp only [List.map_cons, captureVars, capCtx, capVar, CapInfo.key, kinds] at ih ⊢; rw [ih]

theorem names_nodup_of_keys {cs : List CapInfo} {r : List (String × Bool)} (h : cs.map CapInfo.key = r)
    (hnd : (r.map (·.1)).Nodup) : (cs.map (·.name)).Nodup := by
  subst h; simpa [List.map_map, CapInfo.key, Function.comp_def] using hnd

/-- The named patterns' checks compute only integers that fit. -/
def PatsFit (env : Env) (fuel : Nat) : Prop := ∀ n P, (n, Entry.pat P) ∈ env → ChecksFit env.fns fuel P.checks

/--
**A named pattern's checks compute only integers that fit**: its conditions
run after its body's range checks passed, so its captures hold what step 5
assumed, and step 5 accepted every condition.
-/
theorem loadPat_checksFit {env : Env} {fuel : Nat} {tbl tbl' : KState} {spent : Nat} {body : Pat}
    {conds : List Cond} {P : PatEntry} (henv : EnvOk env) (hpats : PatsFit env fuel) (ht0 : TableOk env tbl)
    (hL : (∀ f F, env.fn? f = some F → F.body.LitsOk) ∧ body.LitsOk ∧ ∀ cd ∈ conds, cd.LitsOk)
    (h : loadPat env fuel tbl spent body conds = .ok (P, tbl')) : ChecksFit env.fns fuel P.checks := by
  have hpat : ∀ n P, env.lookup n = some (.pat P) → ChecksFit env.fns fuel P.checks :=
    fun n P hl => hpats n P (mem_of_lookup hl)
  have hag := agreeFns henv.nodup
  unfold loadPat at h
  obtain ⟨⟨ctx, s⟩, h0, h⟩ := bind_ok h
  obtain ⟨a, t, h1, h1'⟩ := kbind_ok h0
  dsimp only at h1'
  obtain ⟨_, t', h2, h3⟩ := kbind_ok h1'
  cases h3
  have hcaps := scopePat_caps env fuel body false [] tbl a t h1
  have hrk := scopePat_ranges env fuel henv.nodup hL.1 body false [] tbl a t ht0 hL.2.1 h1
  have htt := scopePat_table env fuel henv.nodup hL.1 body false [] tbl a t ht0 hL.2.1 h1
  -- Step 3: every condition kinded
  have H3 := forIn_inv_k _ _ (fun pre _ u => TableOk env u ∧ ∀ cd ∈ pre, ∀ e, cd.body = .expr e →
      HasKind env.fns (kinds (captureVars body a)) e .bool) ?s3 _ _ ⟨htt, fun _ h => (by cases h)⟩ _ _ h2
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
      obtain ⟨hk, e3⟩ := need_ok g3
      obtain ⟨hu2, hke⟩ := kindOf_hasKind env henv.nodup hL.1 fuel _ e u k u2 hI.1 hlc g2
      have hkb : k = .bool := by simpa using hk
      refine ⟨_, rfl, by rw [e3]; exact hu2, fun cd' hcd e' he' => ?_⟩
      rcases List.mem_append.mp hcd with hcd | hcd
      · exact hI.2 cd' hcd e' he'
      · simp only [List.mem_singleton] at hcd; subst hcd
        cases he'; exact hkb ▸ hke
  dsimp only at h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨u, hcr, h⟩ := bind_ok h
  cases u
  obtain ⟨_, h5, h⟩ := bind_ok h
  -- Step 5: every condition's intervals accepted
  have H5 := forIn_inv _ _ (fun pre _ => ∀ e ∈ pre, ∃ r, ivOf env fuel
      ((captureVars body a).map fun x => (x.fst, ({ kind := x.snd.kind, iv := (capIv env fuel body).lookup x.fst, capture := x.snd.capture, present := x.snd.present } : Var))) e = .ok r)
    ?s5 _ (fun _ h => (by cases h)) _ h5
  case s5 =>
    intro pre e rest _ r hcl hI hf
    obtain ⟨r', g1, hf⟩ := bind_ok hf
    cases hf
    refine ⟨_, rfl, fun e' he' => ?_⟩
    rcases List.mem_append.mp he' with he' | he'
    · exact hI e' he'
    · simp only [List.mem_singleton] at he'; subst he'; exact ⟨r', g1⟩
  obtain ⟨x, hx, h⟩ := bind_ok h
  obtain ⟨rfl, -⟩ := compilePat_ok hx
  -- The checks
  have hfits := fun k => expand_checksFit env fuel hpat body k
  split at h
  · next hc =>
    cases h
    simp only [hc, ite_true] at *
    intro R more hR hRf w caps msg hw
    refine postFits_append R w caps msg _ _ (hfits 1 R more hR hRf w caps msg hw) fun hpc => ?_
    simp only [PostFits]
    split
    · refine ⟨fun ec hec => ?_, fun _ => trivial⟩
      obtain ⟨cd, hcd, hcde⟩ := List.mem_filterMap.mp hec
      obtain ⟨body', msg'⟩ := cd
      cases body' with
      | is _ _ => cases hcde
      | expr e =>
        cases hcde
        have hke := H3.2 _ hcd e rfl
        obtain ⟨r, hr⟩ := H5 e (List.mem_filterMap.mpr ⟨_, hcd, rfl⟩)
        obtain ⟨o1, o2, o3⟩ := own_ranges env fuel hag body hrk hcr 1
        have ha : (expand env fuel 1 body).caps.map CapInfo.key = a := hcaps.1 1
        obtain ⟨hrel, hivs⟩ := caps_envRel R w caps msg (expand env fuel 1 body).caps (expand env fuel 1 body).checks
          (capIv env fuel body) (present body) o1 (names_nodup_of_keys ha hcaps.2.1) o2 o3 hw hpc
        rw [← ha, captureVars_iv] at hr
        rw [← ha, kinds_captureVars body (capIv env fuel body)] at hke
        have hfit := intsFit env env.fns hag fuel R.fuel _ _ _ e .bool r hke (agree_of hrel hivs) hivs.fits hr
        refine ⟨by rw [hR]; exact intsFit_append env.fns more R.fuel _ _ e .bool hke hfit, ?_⟩
        rw [hR, hRf]
        exact enough_append env.fns more fuel _ _ e .bool hke (ivOf_enough env env.fns hag fuel _ _ e .bool r _ hke hr)
    · trivial
  · next hc =>
    cases h
    simp only [Bool.not_eq_true] at hc
    simp only [hc] at *
    exact hfits 0

/-! ## Lists read by index -/

theorem idx_snoc {α : Type} {P : List α → α → Prop} {pre : List α} {a : α}
    (hpre : ∀ (i : Nat) x, pre[i]? = some x → P (pre.take i) x) (ha : P pre a) :
    ∀ (i : Nat) x, (pre ++ [a])[i]? = some x → P ((pre ++ [a]).take i) x := by
  intro i x hx
  by_cases hi : i < pre.length
  · rw [List.getElem?_append_left hi] at hx
    rw [List.take_append_of_le_length (Nat.le_of_lt hi)]
    exact hpre i x hx
  · rw [List.getElem?_append_right (Nat.le_of_not_lt hi)] at hx
    have : i - pre.length = 0 := by
      cases h : i - pre.length with
      | zero => rfl
      | succ k => rw [h] at hx; simp at hx
    have hi' : i = pre.length := by omega
    rw [this] at hx
    simp only [List.getElem?_cons_zero, Option.some.injEq] at hx
    subst hx; subst hi'
    rw [List.take_left' rfl]
    exact ha

theorem pair_snoc {α β : Type} {R : α → β → Prop} {l : List α} {l' : List β} {a : α} {b : β}
    (hl : l'.length = l.length) (h : ∀ (i : Nat) x y, l[i]? = some x → l'[i]? = some y → R x y) (hab : R a b) :
    (l' ++ [b]).length = (l ++ [a]).length ∧
      ∀ (i : Nat) x y, (l ++ [a])[i]? = some x → (l' ++ [b])[i]? = some y → R x y := by
  refine ⟨by simp [hl], fun i x y hx hy => ?_⟩
  by_cases hi : i < l.length
  · rw [List.getElem?_append_left hi] at hx
    rw [List.getElem?_append_left (by omega)] at hy
    exact h i x y hx hy
  · rw [List.getElem?_append_right (Nat.le_of_not_lt hi)] at hx
    rw [List.getElem?_append_right (by omega)] at hy
    rw [hl] at hy
    cases hk : i - l.length with
    | zero => rw [hk] at hx hy; simp at hx hy; subst hx; subst hy; exact hab
    | succ k => rw [hk] at hx; simp at hx

/-! ## What loading knows at each condition of a clause -/

/-- The names an `s is p` adds after it. -/
def isCtx (env : Env) (fuel : Nat) (p : Pat) : List (String × Var) :=
  capCtx (capIv env fuel p) (present p) (expand env fuel 0 p).caps

def condCtx (env : Env) (fuel : Nat) (cd : Cond) : List (String × Var) :=
  match cd.body with
  | .is _ p => isCtx env fuel p
  | .expr _ => []

/-- The names before a condition: the binder's, then the captures of the `is` conditions before it. -/
def ctxAt (env : Env) (fuel : Nat) (c0 : List (String × Var)) (pre : List Cond) : List (String × Var) :=
  c0 ++ pre.flatMap (condCtx env fuel)

/-- The binder's names. -/
def ctx0 (bs : List (String × String)) : List (String × Var) := bs.map fun (x, t) => (x, argVar t)

/-- Step 3 for one condition, with the names before it. -/
def Fact3 (env : Env) (fuel : Nat) (L : Prop) (ctx : List (String × Var)) (cd : Cond) : Prop :=
  match cd.body with
  | .expr e => L → HasKind env.fns (kinds ctx) e .bool
  | .is x p => (∃ v, ctx.lookup x = some v ∧ v.kind = .text) ∧ (L → RangesKinded env.fns p) ∧
      ((expand env fuel 0 p).caps.map (·.name)).Nodup ∧ (∀ y ∈ (expand env fuel 0 p).caps.map (·.name), y ∉ ctx.map (·.1)) ∧
      PatWF env false p

/-- Step 5 for one condition, with the names before it. -/
def Fact5 (env : Env) (fuel : Nat) (ctx : List (String × Var)) (cd : Cond) : Prop :=
  match cd.body with
  | .expr e => ∃ r, ivOf env fuel ctx e = .ok r
  | .is _ p => capRanges env fuel p = .ok ()

/-- Step 6 for one condition, `es` the clause's condition expressions. -/
def CompiledAs (env : Env) (fuel : Nat) (es : List Expr) (cd : Cond) (cc : CCond) : Prop :=
  match cd.body, cc with
  | .expr e, .expr e' _ => e' = e
  | .is x p, .is c => c.arg = x ∧ c.checks = (expand env fuel 0 p).checks ∧ c.caps = (expand env fuel 0 p).caps ∧
      c.auto = (expand env fuel 0 p).core.auto ∧ c.tags = (expand env fuel 0 p).next ∧
      c.bound = minO (patFacts env p).bound (wholeBound p es)
  | _, _ => False

/-- A case clause, as loaded: its binder fits, and every condition passed steps 3, 5 and 6 with the names before it. -/
def ClauseLoaded (env : Env) (fuel : Nat) (types : Types) (cases : List (String × List Ty)) (L : Prop)
    (b : Binder) (conds : List Cond) (out : List CCond) : Prop :=
  ∃ bs args, cases.lookup b.tag = some args ∧ binderFits types (fuel + 1) b args = .ok bs ∧ (bs.map (·.1)).Nodup ∧
    out.length = conds.length ∧
    (∀ (i : Nat) cd cc, conds[i]? = some cd → out[i]? = some cc → CompiledAs env fuel (condExprs conds) cd cc) ∧
    ∀ (i : Nat) cd, conds[i]? = some cd →
      Fact3 env fuel L (ctxAt env fuel (ctx0 bs) (conds.take i)) cd ∧ Fact5 env fuel (ctxAt env fuel (ctx0 bs) (conds.take i)) cd

/-- The shape of the names: what step 3 and step 5 agree on (step 5 adds the intervals). -/
def shape (ctx : List (String × Var)) : List (String × Kind × Bool) := ctx.map fun p => (p.1, p.2.kind, p.2.capture)

theorem lookup_map_snd {β γ : Type} (h : β → γ) : ∀ (l : List (String × β)) (x : String),
    (l.map fun p => (p.1, h p.2)).lookup x = (l.lookup x).map h
  | [], _ => rfl
  | (y, b) :: l, x => by
    simp only [List.map_cons, List.lookup_cons]
    split <;> simp_all [lookup_map_snd h l x]

theorem kinds_of_shape {c d : List (String × Var)} (h : shape c = shape d) : kinds c = kinds d := by
  have : kinds c = (shape c).map fun p => (p.1, p.2.1) := by simp [kinds, shape, List.map_map]
  have h' : kinds d = (shape d).map fun p => (p.1, p.2.1) := by simp [kinds, shape, List.map_map]
  rw [this, h', h]

theorem keys_of_shape {c d : List (String × Var)} (h : shape c = shape d) : c.map (·.1) = d.map (·.1) := by
  have : c.map (·.1) = (shape c).map (·.1) := by simp [shape, List.map_map]
  have h' : d.map (·.1) = (shape d).map (·.1) := by simp [shape, List.map_map]
  rw [this, h', h]

theorem lookup_of_shape {c d : List (String × Var)} (h : shape c = shape d) (x : String) :
    (c.lookup x).map (fun v => (v.kind, v.capture)) = (d.lookup x).map (fun v => (v.kind, v.capture)) := by
  rw [← lookup_map_snd, ← lookup_map_snd]
  exact congrArg (fun l => List.lookup x l) h

theorem shape_captureVars (p : Pat) (ivs : List (String × Iv)) (cs : List CapInfo) :
    shape (captureVars p (cs.map CapInfo.key)) = shape (capCtx ivs (present p) cs) := by
  induction cs with
  | nil => rfl
  | cons c cs ih => simp only [List.map_cons, captureVars, capCtx, capVar, CapInfo.key, shape] at ih ⊢; rw [ih]

theorem shape_append (a b : List (String × Var)) : shape (a ++ b) = shape a ++ shape b := by simp [shape]

theorem ctxAt_snoc (env : Env) (fuel : Nat) (c0 : List (String × Var)) (pre : List Cond) (cd : Cond) :
    ctxAt env fuel c0 (pre ++ [cd]) = ctxAt env fuel c0 pre ++ condCtx env fuel cd := by
  simp [ctxAt, List.flatMap_append]

theorem mem_zip_idx {α β : Type} {l : List α} {l' : List β} {a : α} {b : β} (h : (a, b) ∈ l.zip l') :
    ∃ i : Nat, l[i]? = some a ∧ l'[i]? = some b := by
  obtain ⟨i, hi⟩ := List.mem_iff_getElem?.mp h
  exact ⟨i, (List.getElem?_zip_eq_some.mp hi)⟩

/-- Step 2 for one clause: a case clause's binder fits its case. -/
def BindOk (types : Types) (fuel : Nat) (cases : List (String × List Ty)) (c : Clause) (bs : List (String × String)) : Prop :=
  ∀ b conds, c = .case b conds → ∃ args, cases.lookup b.tag = some args ∧ binderFits types (fuel + 1) b args = .ok bs

/-- Step 3 for one clause, with its binder's names. -/
def Clause3 (env : Env) (fuel : Nat) (L : Prop) (cb : Clause × List (String × String)) : Prop :=
  ∀ b conds, cb.1 = .case b conds → (cb.2.map (·.1)).Nodup ∧
    ∀ (i : Nat) cd, conds[i]? = some cd → Fact3 env fuel L (ctxAt env fuel (ctx0 cb.2) (conds.take i)) cd

/-- Step 5 for one clause, with its binder's names. -/
def Clause5 (env : Env) (fuel : Nat) (cb : Clause × List (String × String)) : Prop :=
  ∀ b conds, cb.1 = .case b conds →
    ∀ (i : Nat) cd, conds[i]? = some cd → Fact5 env fuel (ctxAt env fuel (ctx0 cb.2) (conds.take i)) cd

/-- Step 6 for one clause. -/
def Clause6 (env : Env) (fuel : Nat) (es : List Expr) (conds : List Cond) (out : List CCond) : Prop :=
  out.length = conds.length ∧ ∀ (i : Nat) cd cc, conds[i]? = some cd → out[i]? = some cc → CompiledAs env fuel es cd cc

/-- **A type's rule, clause by clause**: what steps 2, 3, 5 and 6 established for each case clause. -/
theorem loadType_clauses {env : Env} {types : Types} {fuel : Nat} {tbl tbl' : KState} {spent : Nat} {name : String}
    {ps : List String} {body : Ty} {r : Rule} {T : CType} (hnd : (env.map (·.1)).Nodup) (htbl : TableOk env tbl)
    (h : loadType env types fuel tbl spent name ps body r = .ok (T, tbl')) :
    let L := (∀ f F, env.fn? f = some F → F.body.LitsOk) ∧ ∀ c ∈ r.clauses, c.LitsOk
    T.name = name ∧ ps = [] ∧ ∃ cl as ks, body = .variant cl as ks ∧
      ∀ bc ∈ T.cases, ∃ conds, Clause.case bc.1 conds ∈ r.clauses ∧
        ClauseLoaded env fuel types (caseArgs as ks) L bc.1 conds bc.2 := by
  intro L
  unfold loadType at h
  split at h
  · next as ks _ =>
    obtain ⟨cases, hc, h⟩ := bind_ok h
    cases hc
    dsimp only at h
    obtain ⟨_, hps, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h
    obtain ⟨st2, h2, h⟩ := bind_ok h
    obtain ⟨⟨_, kt⟩, h3, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h
    obtain ⟨_, h5, h⟩ := bind_ok h
    obtain ⟨st6, h6, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h
    cases h
    have hps' : ps = [] := by
      unfold check at hps; split at hps
      · next hp => simpa using hp
      · cases hps
    -- Step 2
    have H2 := forIn_inv _ _ (fun pre (st : List String × List (List (String × String))) =>
        st.2.length = pre.length ∧ ∀ (i : Nat) c bs, pre[i]? = some c → st.2[i]? = some bs →
          BindOk types fuel (caseArgs as ks) c bs)
      ?s2 _ ⟨rfl, fun _ _ _ h => (by cases h)⟩ _ h2
    case s2 =>
      intro pre a rest s rr hcl hI hf
      cases a with
      | case b conds =>
        obtain ⟨_, _, hf⟩ := bind_ok hf
        split at hf
        · next args hargs =>
          obtain ⟨_, _, hf⟩ := bind_ok hf -- no payload beside a tag clause
          obtain ⟨bs, hbs, hf⟩ := bind_ok hf
          cases hf
          exact ⟨_, rfl, pair_snoc hI.1 hI.2 (fun b' conds' he => by cases he; exact ⟨args, hargs, hbs⟩)⟩
        · obtain ⟨_, h', _⟩ := bind_ok hf; cases h'
      | tag p msg =>
        obtain ⟨_, _, hf⟩ := bind_ok hf
        cases hf
        exact ⟨_, rfl, pair_snoc hI.1 hI.2 (fun _ _ he => by cases he)⟩
    -- Step 3
    obtain ⟨_, kt', h3, _⟩ := kbind_ok h3
    have H3 := forIn_inv_k _ _ (fun pre _ t => (L → TableOk env t) ∧ ∀ cb ∈ pre, Clause3 env fuel L cb) ?s3 _ _
      ⟨fun _ => htbl, fun _ h => (by cases h)⟩ _ _ h3
    case s3 =>
      intro pre a rest s t rr t' hcl hI hf
      have hmem : a ∈ r.clauses.zip st2.2 := by rw [hcl]; simp
      have hla : L → a.1.LitsOk := fun hL => hL.2 a.1 (List.of_mem_zip hmem).1
      obtain ⟨c, bs⟩ := a
      cases c with
      | tag p msg =>
        obtain ⟨caps, t1, h1, hf⟩ := kbind_ok hf
        cases hf
        refine ⟨_, rfl, fun hL => scopePat_table env fuel hnd hL.1 p false [] t caps _ (hI.1 hL) (hla hL) h1,
          fun cb hcb => ?_⟩
        rcases List.mem_append.mp hcb with hcb | hcb
        · exact hI.2 cb hcb
        · simp only [List.mem_singleton] at hcb; subst hcb
          intro b conds he; cases he
      | case b conds =>
        obtain ⟨_, t1, h1, hf⟩ := kbind_ok hf
        obtain ⟨hnodup, e1⟩ := need_ok h1
        obtain ⟨ctx', t2, h2, hf⟩ := kbind_ok hf
        cases hf
        have H := forIn_inv_k _ _ (fun pre ctx t => (L → TableOk env t) ∧
            shape ctx = shape (ctxAt env fuel (ctx0 bs) pre) ∧
            ∀ (i : Nat) cd, pre[i]? = some cd → Fact3 env fuel L (ctxAt env fuel (ctx0 bs) (pre.take i)) cd) ?s3' _ _
          ⟨by rw [e1]; exact hI.1, by simp [ctxAt, ctx0], fun _ _ h => (by cases h)⟩ _ _ h2
        case s3' =>
          intro pre' cd rest' ctx u r' u' hconds hJ hg
          have hlc : L → cd.LitsOk := fun hL => hla hL cd (by rw [hconds]; simp)
          obtain ⟨body', msg'⟩ := cd
          cases body' with
          | expr e =>
            obtain ⟨_, u1, g1, hg⟩ := kbind_ok hg
            cases hg
            unfold condKind at g1
            obtain ⟨k, u2, g2, g3⟩ := kbind_ok g1
            obtain ⟨hk, e3⟩ := need_ok g3
            have hkb : k = .bool := by simpa using hk
            have hres := fun hL => kindOf_hasKind env hnd hL.1 fuel ctx e u k u2 (hJ.1 hL) (hlc hL) g2
            refine ⟨_, rfl, fun hL => by rw [e3]; exact (hres hL).1, ?_, idx_snoc (P := fun pre cd => Fact3 env fuel L (ctxAt env fuel (ctx0 bs) pre) cd) hJ.2.2 ?_⟩
            · rw [ctxAt_snoc]; simp [condCtx, hJ.2.1]
            · intro hL
              have := (hres hL).2
              rw [hkb, kinds_of_shape hJ.2.1] at this
              exact this
          | is x p =>
            dsimp only at hg
            split at hg
            · next v hv =>
              obtain ⟨_, u1, g1, hg⟩ := kbind_ok hg
              obtain ⟨hvk, e2⟩ := need_ok g1
              obtain ⟨caps, u2, g2, hg⟩ := kbind_ok hg
              have hu2 := fun hL => scopePat_table env fuel hnd hL.1 p false _ u1 caps u2
                (by rw [e2]; exact hJ.1 hL) (hlc hL) g2
              have hrk := fun hL => scopePat_ranges env fuel hnd hL.1 p false _ u1 caps u2
                (by rw [e2]; exact hJ.1 hL) (hlc hL) g2
              obtain ⟨hc1, hc2, hc3⟩ := scopePat_caps env fuel p false _ u1 caps u2 g2
              have hwfp := scopePat_wf env fuel p false _ u1 caps u2 g2
              cases hg
              have hkeys := keys_of_shape hJ.2.1
              refine ⟨_, rfl, hu2, ?_, idx_snoc (P := fun pre cd => Fact3 env fuel L (ctxAt env fuel (ctx0 bs) pre) cd) hJ.2.2 ?_⟩
              · rw [ctxAt_snoc, shape_append, shape_append, hJ.2.1, ← hc1 0]
                simp only [condCtx, isCtx]
                rw [shape_captureVars p (capIv env fuel p)]
              · have hl := lookup_of_shape hJ.2.1 x
                rw [hv] at hl
                simp only [Bool.and_eq_true, Bool.not_eq_true', beq_iff_eq] at hvk
                cases hl' : (ctxAt env fuel (ctx0 bs) pre').lookup x with
                | none => rw [hl'] at hl; cases hl
                | some v' =>
                  rw [hl'] at hl
                  simp only [Option.map_some, Option.some.injEq, Prod.mk.injEq] at hl
                  have hnames : ∀ y ∈ (expand env fuel 0 p).caps.map (·.name), y ∉ caps.map (·.1) → False := by
                    intro y hy hn; apply hn; rw [← hc1 0]; simpa [List.map_map, CapInfo.key] using hy
                  refine ⟨⟨v', hl', by rw [← hl.1]; exact hvk.2⟩, hrk, ?_, fun y hy hm => ?_,
                    hwfp⟩
                  · rw [← hc1 0] at hc2; simpa [List.map_map, CapInfo.key, Function.comp_def] using hc2
                  · have hy' : y ∈ caps.map (·.1) := by rw [← hc1 0]; simpa [List.map_map, CapInfo.key] using hy
                    exact hc3 y hy' (by rw [hkeys]; exact hm)
            · obtain ⟨_, _, g1, _⟩ := kbind_ok hg
              exact (bad_ok g1).elim
        refine ⟨_, rfl, H.1, fun cb hcb => ?_⟩
        rcases List.mem_append.mp hcb with hcb | hcb
        · exact hI.2 cb hcb
        · simp only [List.mem_singleton] at hcb; subst hcb
          intro b' conds' he; cases he
          exact ⟨by simpa using hnodup, H.2.2⟩
    -- Step 5
    have H5 := forIn_inv _ _ (fun pre _ => ∀ cb ∈ pre, Clause5 env fuel cb) ?s5 _ (fun _ h => (by cases h)) _ h5
    case s5 =>
      intro pre a rest _ rr hcl hI hf
      obtain ⟨c, bs⟩ := a
      cases c with
      | tag p msg =>
        obtain ⟨_, _, hf⟩ := bind_ok hf
        cases hf
        refine ⟨_, rfl, fun cb hcb => ?_⟩
        rcases List.mem_append.mp hcb with hcb | hcb
        · exact hI cb hcb
        · simp only [List.mem_singleton] at hcb; subst hcb
          intro b conds he; cases he
      | case b conds =>
        obtain ⟨ctx', h1, hf⟩ := bind_ok hf
        cases hf
        have H := forIn_inv _ _ (fun pre ctx => ctx = ctxAt env fuel (ctx0 bs) pre ∧
            ∀ (i : Nat) cd, pre[i]? = some cd → Fact5 env fuel (ctxAt env fuel (ctx0 bs) (pre.take i)) cd) ?s5' _
          ⟨by simp [ctxAt, ctx0], fun _ _ h => (by cases h)⟩ _ h1
        case s5' =>
          intro pre' cd rest' ctx r' hconds hJ hg
          obtain ⟨body', msg'⟩ := cd
          cases body' with
          | expr e =>
            obtain ⟨iv, g1, hg⟩ := bind_ok hg
            cases hg
            refine ⟨_, rfl, by rw [ctxAt_snoc, ← hJ.1]; simp [condCtx], idx_snoc (P := fun pre cd => Fact5 env fuel (ctxAt env fuel (ctx0 bs) pre) cd) hJ.2 ?_⟩
            rw [← hJ.1]; exact ⟨iv, g1⟩
          | is x p =>
            obtain ⟨u, g1, hg⟩ := bind_ok hg
            cases hg
            cases u
            refine ⟨_, rfl, ?_, idx_snoc (P := fun pre cd => Fact5 env fuel (ctxAt env fuel (ctx0 bs) pre) cd) hJ.2 g1⟩
            rw [ctxAt_snoc, ← hJ.1]
            simp only [condCtx, isCtx]
            exact congrArg (ctx ++ ·) (captureVars_iv p (capIv env fuel p) (expand env fuel 0 p).caps)
        refine ⟨_, rfl, fun cb hcb => ?_⟩
        rcases List.mem_append.mp hcb with hcb | hcb
        · exact hI cb hcb
        · simp only [List.mem_singleton] at hcb; subst hcb
          intro b' conds' he; cases he
          exact H.2
    -- Step 6
    have H6 := forIn_inv _ _ (fun pre (st : Option IsC × List (Binder × List CCond)) =>
      ∀ bc ∈ st.2, ∃ conds, Clause.case bc.1 conds ∈ pre ∧ Clause6 env fuel (condExprs conds) conds bc.2)
      ?s6 _ (fun _ h => (by cases h)) _ h6
    case s6 =>
      intro pre a rest s r' hcl hI hf
      cases a with
      | tag p msg =>
        obtain ⟨x, hx, hf⟩ := bind_ok hf
        obtain ⟨_, _, hf⟩ := bind_ok hf
        cases hf
        refine ⟨_, rfl, fun bc hbc => ?_⟩
        obtain ⟨conds, h1, h2⟩ := hI bc hbc
        exact ⟨conds, by simp [h1], h2⟩
      | case b conds =>
        obtain ⟨out, hout, hf⟩ := bind_ok hf
        cases hf
        have H := forIn_inv _ _ (fun pre' (out : List CCond) => Clause6 env fuel (condExprs conds) pre' out) ?s6' _
          ⟨rfl, fun _ _ _ h => (by cases h)⟩ _ hout
        case s6' =>
          intro pre' cd rest' out' r'' hconds hJ hg
          obtain ⟨body', msg'⟩ := cd
          cases body' with
          | expr e =>
            cases hg
            exact ⟨_, rfl, pair_snoc hJ.1 hJ.2 rfl⟩
          | is x p =>
            obtain ⟨ex, hex, hg⟩ := bind_ok hg
            cases hg
            have hA := compilePat_auto hex
            obtain ⟨rfl, _⟩ := compilePat_ok hex
            exact ⟨_, rfl, pair_snoc hJ.1 hJ.2 ⟨rfl, rfl, rfl, hA, rfl, rfl⟩⟩
        refine ⟨_, rfl, fun bc hbc => ?_⟩
        rcases List.mem_append.mp hbc with hbc | hbc
        · obtain ⟨conds', h1, h2⟩ := hI bc hbc
          exact ⟨conds', by simp [h1], h2⟩
        · simp only [List.mem_singleton] at hbc; subst hbc
          exact ⟨conds, by simp, H⟩
    refine ⟨rfl, hps', _, as, ks, rfl, fun bc hbc => ?_⟩
    obtain ⟨conds, hmem, h6c⟩ := H6 bc hbc
    obtain ⟨bs, hbs⟩ := mem_zip_of_length (Nat.le_of_eq H2.1.symm) hmem
    obtain ⟨i, hi1, hi2⟩ := mem_zip_idx hbs
    obtain ⟨args, hargs, hbf⟩ := H2.2 i _ bs hi1 hi2 bc.1 conds rfl
    obtain ⟨hnd', h3c⟩ := H3.2 _ hbs bc.1 conds rfl
    exact ⟨conds, hmem, bs, args, hargs, hbf, hnd', h6c.1, h6c.2,
      fun i cd hcd => ⟨h3c i cd hcd, H5 _ hbs bc.1 conds rfl i cd hcd⟩⟩
  · obtain ⟨_, h1, _⟩ := bind_ok h
    cases h1

/-! ## Checking a clause -/

/-- Every integer an `s is p` computes fits 64 bits: each integer capture's own value, and what the checks after its match compute. -/
def IsFits (R : Rules) (env : List (String × Val)) (c : IsC) : Prop :=
  ∀ s caps, env.lookup c.arg = some (.text s) → c.auto.run c.tags s.toList = some caps →
    CapsFit s.toList caps c.checks ∧ PostFits R s.toList caps c.msg c.checks

/--
**An integer capture's own value fits 64 bits**, before its range check:
matching reports offsets at most `maxDigits` apart for it (`run_span_le`,
with step 4's limit on its pattern's longest text), so its digits spell a
number below `2 · 10¹⁸`.
-/
theorem isC_capsFit {c : IsC} (hok : c.Ok) {w : List Char} {caps : Caps}
    (hrun : c.auto.run c.tags w = some caps) : CapsFit w caps c.checks := by
  obtain ⟨e, hA, hst, _, _, hnd, hlt, _, hrng⟩ := hok
  intro k lo hi hm
  obtain ⟨a, hsub, ha⟩ := hrng k lo hi hm
  rw [hA] at hrun
  exact capVal_fits fun o o' ho ho' => run_span_le e hst c.tags hnd hlt w caps hrun hsub ha ho ho'

/-- Every integer a clause's conditions compute, in the order `runConds` runs them, fits 64 bits, and their fuel is enough. -/
def CondsFit (R : Rules) : List (String × Val) → List CCond → Prop
  | _, [] => True
  | env, .expr e _ :: rest => IntsFit R.fns R.fuel env e ∧ Enough R.fns R.fuel env e ∧
      ((evalExpr R.fns R.fuel env e).isTrue → CondsFit R env rest)
  | env, .is c :: rest => IsFits R env c ∧ ∀ env', runIs R env c = .ok env' → CondsFit R env' rest

theorem matchIt_ok {R : Rules} {env : List (String × Val)} {c : IsC} {w : List Char} {env' : List (String × Val)}
    (h : runIs.matchIt R env c w = .ok env') :
    ∃ caps, c.auto.run c.tags w = some caps ∧ postChecks R w caps c.msg c.checks = none ∧
      env' = env ++ c.caps.map fun ci => (ci.name, capVal w caps ci) := by
  unfold runIs.matchIt at h
  split at h
  · cases h
  · next caps hcaps =>
    split at h
    · cases h
    · next hpc => cases h; exact ⟨caps, hcaps, hpc, rfl⟩

theorem runIs_ok {R : Rules} {env : List (String × Val)} {c : IsC} {env' : List (String × Val)}
    (h : runIs R env c = .ok env') :
    ∃ s caps, env.lookup c.arg = some (.text s) ∧ c.auto.run c.tags s.toList = some caps ∧
      postChecks R s.toList caps c.msg c.checks = none ∧
      env' = env ++ c.caps.map fun ci => (ci.name, capVal s.toList caps ci) := by
  unfold runIs at h
  split at h
  · next s hs =>
    have key : runIs.matchIt R env c s.toList = .ok env' := by
      split at h
      · dsimp only at h
        split at h
        · cases h
        · exact h
      · exact h
    obtain ⟨caps, h1, h2, h3⟩ := matchIt_ok key
    exact ⟨s, caps, hs, h1, h2, h3⟩
  · cases h

theorem text_len {ctx : List (String × Var)} {env : List (String × Val)} (hr : EnvRel ctx env) {x s : String}
    (h : env.lookup x = some (.text s)) : s.toList.length ≤ maxText := by
  obtain ⟨var, _, hh⟩ := hr x _ h
  have := hh.1
  simp only [ValOk] at this
  rw [String.length_toList]; exact this.2

/--
**Checking a clause computes only integers that fit**: given the names before
the remaining conditions agree with what loading knew of them, every
condition `runConds` evaluates computes only integers that fit 64 bits.
-/
theorem condsFit (R : Rules) (envL : Env) (fuel : Nat) (more : Fns) (hR : R.fns = envL.fns ++ more)
    (hRf : R.fuel = fuel)
    (hag : AgreeFns envL envL.fns) (hpat : ∀ n P, envL.lookup n = some (.pat P) → ChecksFit envL.fns fuel P.checks)
    (L : Prop) (hL : L) (c0 : List (String × Var)) (es : List Expr) :
    ∀ (conds : List Cond) (out : List CCond) (pre : List Cond) (env : List (String × Val)),
      (∀ c, CCond.is c ∈ out → c.Ok) → Clause6 envL fuel es conds out →
      (∀ (i : Nat) cd, conds[i]? = some cd →
        Fact3 envL fuel L (ctxAt envL fuel c0 (pre ++ conds.take i)) cd ∧
        Fact5 envL fuel (ctxAt envL fuel c0 (pre ++ conds.take i)) cd) →
      EnvRel (ctxAt envL fuel c0 pre) env → IvsOk (ctxAt envL fuel c0 pre) → CondsFit R env out
  | [], out, _, _, _, h6, _, _, _ => by
    have : out = [] := List.eq_nil_of_length_eq_zero h6.1
    subst this; trivial
  | cd :: rest, out, pre, env, hok, h6, hf, hrel, hivs => by
    obtain ⟨hlen, hcomp⟩ := h6
    cases out with
    | nil => cases hlen
    | cons cc out' =>
      have hcd := hcomp 0 cd cc rfl rfl
      have h6' : Clause6 envL fuel es rest out' :=
        ⟨by simpa using hlen, fun i x y hx hy => hcomp (i + 1) x y (by simpa using hx) (by simpa using hy)⟩
      have hf0 := hf 0 cd rfl
      simp only [List.take_zero, List.append_nil] at hf0
      have hf' : ∀ (i : Nat) cd', rest[i]? = some cd' →
          Fact3 envL fuel L (ctxAt envL fuel c0 ((pre ++ [cd]) ++ rest.take i)) cd' ∧
          Fact5 envL fuel (ctxAt envL fuel c0 ((pre ++ [cd]) ++ rest.take i)) cd' := by
        intro i cd' h'
        have := hf (i + 1) cd' (by simpa using h')
        simpa [List.take_succ_cons, List.append_assoc] using this
      have ih := condsFit R envL fuel more hR hRf hag hpat L hL c0 es rest out' (pre ++ [cd])
      obtain ⟨body', msg'⟩ := cd
      cases body' with
      | expr e =>
        cases cc with
        | is _ => cases hcd
        | expr e' m =>
          cases hcd
          obtain ⟨hk3, ⟨r, hr⟩⟩ := hf0
          have hk := hk3 hL
          have hfit := intsFit envL envL.fns hag fuel R.fuel _ _ _ e .bool r hk (agree_of hrel hivs) hivs.fits hr
          have hI : IntsFit R.fns R.fuel env e := by
            rw [hR]; exact intsFit_append envL.fns more R.fuel _ _ e .bool hk hfit
          have hE : Enough R.fns R.fuel env e := by
            rw [hR, hRf]
            exact enough_append envL.fns more fuel _ _ e .bool hk (ivOf_enough envL envL.fns hag fuel _ _ e .bool r env hk hr)
          refine ⟨hI, hE, fun _ => ?_⟩
          refine ih env (fun c hc => hok c (List.mem_cons_of_mem _ hc)) h6' hf' ?_ ?_
          · rw [ctxAt_snoc]; simpa [condCtx] using hrel
          · rw [ctxAt_snoc]; simpa [condCtx] using hivs
      | is x p =>
        cases cc with
        | expr _ _ => cases hcd
        | is c =>
          obtain ⟨harg, hchk, hcaps, -⟩ := hcd
          obtain ⟨⟨_, hrk, hnd, hdisj, -⟩, hcr⟩ := hf0
          refine ⟨fun s caps hs hrun => ⟨isC_capsFit (hok c List.mem_cons_self) hrun, ?_⟩, fun env' hrun => ?_⟩
          · rw [hchk]
            exact expand_checksFit envL fuel hpat p 0 R more hR hRf _ caps c.msg (text_len hrel hs)
          · obtain ⟨s, caps, hs, hrun', hpc, rfl⟩ := runIs_ok hrun
            rw [hchk] at hpc
            obtain ⟨o1, o2, o3⟩ := own_ranges envL fuel hag p (hrk hL) hcr 0
            obtain ⟨hrel', hivs'⟩ := caps_envRel R s.toList caps c.msg (expand envL fuel 0 p).caps
              (expand envL fuel 0 p).checks (capIv envL fuel p) (present p) o1 hnd o2 o3 (text_len hrel hs) hpc
            refine ih _ (fun c hc => hok c (List.mem_cons_of_mem _ hc)) h6' hf' ?_ ?_
            · rw [ctxAt_snoc, hcaps]
              refine EnvRel.append hrel hrel' fun y hy => ?_
              have : y ∈ (expand envL fuel 0 p).caps.map (·.name) := by simpa [List.map_map] using hy
              exact hdisj y this
            · rw [ctxAt_snoc]
              exact hivs.append hivs'

/-! ## The binder's names -/

/-- The arguments are values of the case's types: each scalar a binder can name holds what its type says. -/
def ArgsFit (args : List Val) (tys : List Ty) : Prop :=
  ∀ (j : Nat) v ty t, args[j]? = some v → tys[j]? = some ty → ty.strip = .ref t [] → (scalarKind? t).isSome = true →
    Holds (argVar t) v

theorem scalarKind_int {t : String} (h : scalarKind? t = some .int) : ∃ I, Iv.ofType? t = some I := by
  unfold scalarKind? at h
  split at h <;> simp_all [Iv.ofType?]

theorem argVar_ivs (t : String) :
    ((argVar t).kind = .int → ∃ I, (argVar t).iv = some I) ∧ ∀ J, (argVar t).iv = some J → J.fits = true := by
  unfold argVar
  split
  · exact ⟨fun h => (by cases h), fun _ h => (by cases h)⟩
  · next k _ _ =>
    refine ⟨fun h => ?_, fun J hJ => ofType_fits hJ⟩
    simp only at h; subst h
    exact scalarKind_int ‹scalarKind? t = some .int›
  · exact ⟨fun h => (by cases h), fun _ h => (by cases h)⟩

theorem foldlM_pre_e {α β : Type} (f : β → α → Load β) (l : List α) (I : List α → β → Prop)
    (hstep : ∀ pre a rest b r, l = pre ++ a :: rest → I pre b → f b a = .ok r → I (pre ++ [a]) r)
    (b0 : β) (h0 : I [] b0) (r : β) (h : l.foldlM f b0 = .ok r) : I l r := by
  suffices key : ∀ rest pre b, l = pre ++ rest → I pre b → rest.foldlM f b = .ok r → I l r from key l [] b0 rfl h0 h
  intro rest
  induction rest with
  | nil => intro pre b hl hb h; simp only [List.foldlM_nil] at h; cases h; simpa [hl] using hb
  | cons a rest ih =>
    intro pre b hl hb h
    simp only [List.foldlM_cons] at h
    obtain ⟨b', h1, h⟩ := bind_ok h
    exact ih (pre ++ [a]) b' (by simp [hl]) (hstep pre a rest b b' hl hb h1) h

/-- A binder's top-level names are the scalars it names, each with its argument's type. -/
theorem binderFits_names {types : Types} {n : Nat} {tag : String} {subs : List Sub} {tys : List Ty}
    {bs : List (String × String)} (h : binderFits types (n + 1) (.mk tag subs) tys = .ok bs) :
    subs.length = tys.length ∧ ∀ (j : Nat) x ty, subs[j]? = some (.name x) → tys[j]? = some ty →
      ∃ t, ty.strip = .ref t [] ∧ (scalarKind? t).isSome = true ∧ (x, t) ∈ bs := by
  unfold binderFits at h
  obtain ⟨_, hc, h⟩ := bind_ok h
  have hlen : subs.length = tys.length := by
    unfold check at hc; split at hc
    · next hb => simpa using hb
    · cases hc
  refine ⟨hlen, fun j x ty hx hty => ?_⟩
  have H := foldlM_pre_e _ _ (fun pre (acc : List (String × String)) => ∀ (j : Nat) x ty, pre[j]? = some (.name x, ty) →
      ∃ t, ty.strip = .ref t [] ∧ (scalarKind? t).isSome = true ∧ (x, t) ∈ acc) ?step _ (fun _ _ _ h => (by cases h)) _ h
  · exact H j x ty (List.getElem?_zip_eq_some.mpr ⟨hx, hty⟩)
  case step =>
    intro pre a rest acc r _ hI hf
    obtain ⟨s, ty'⟩ := a
    have grow : ∃ extra, r = acc ++ extra := by
      cases s with
      | skip => cases hf; exact ⟨[], by simp⟩
      | name y =>
        dsimp only at hf
        split at hf
        · split at hf
          · cases hf; exact ⟨_, rfl⟩
          · cases hf
        · cases hf
      | bind b =>
        dsimp only at hf
        split at hf
        · obtain ⟨more, _, hf⟩ := bind_ok hf; cases hf; exact ⟨_, rfl⟩
        · cases hf
    obtain ⟨extra, rfl⟩ := grow
    refine idx_snoc' hI ?_
    intro x' ty'' he
    cases he
    dsimp only at hf
    split at hf
    · next t ht =>
      split at hf
      · next hsc =>
        have hf' := List.append_cancel_left (Except.ok.inj hf)
        exact ⟨t, ht, hsc, by simp [← hf']⟩
      · cases hf
    · cases hf
where
  idx_snoc' {pre : List (Sub × Ty)} {a : Sub × Ty} {acc extra : List (String × String)}
      (hI : ∀ (j : Nat) x ty, pre[j]? = some (.name x, ty) →
        ∃ t, ty.strip = .ref t [] ∧ (scalarKind? t).isSome = true ∧ (x, t) ∈ acc)
      (ha : ∀ x ty, a = (.name x, ty) → ∃ t, ty.strip = .ref t [] ∧ (scalarKind? t).isSome = true ∧ (x, t) ∈ acc ++ extra) :
      ∀ (j : Nat) x ty, (pre ++ [a])[j]? = some (.name x, ty) →
        ∃ t, ty.strip = .ref t [] ∧ (scalarKind? t).isSome = true ∧ (x, t) ∈ acc ++ extra := by
    intro j x ty hj
    by_cases hlt : j < pre.length
    · rw [List.getElem?_append_left hlt] at hj
      obtain ⟨t, h1, h2, h3⟩ := hI j x ty hj
      exact ⟨t, h1, h2, List.mem_append_left _ h3⟩
    · rw [List.getElem?_append_right (Nat.le_of_not_lt hlt)] at hj
      cases hk : j - pre.length with
      | zero => rw [hk] at hj; simp at hj; exact ha x ty hj
      | succ k => rw [hk] at hj; simp at hj

theorem mem_bindArgs : ∀ {subs : List Sub} {args : List Val} {x : String} {v : Val},
    (x, v) ∈ bindArgs subs args → ∃ j : Nat, subs[j]? = some (.name x) ∧ args[j]? = some v
  | [], _, _, _, h => by simp [bindArgs] at h
  | _ :: _, [], _, _, h => by cases ‹Sub› <;> simp [bindArgs] at h
  | .name y :: ss, a :: as, x, v, h => by
    simp only [bindArgs, List.mem_cons, Prod.mk.injEq] at h
    rcases h with ⟨rfl, rfl⟩ | h
    · exact ⟨0, rfl, rfl⟩
    · obtain ⟨j, h1, h2⟩ := mem_bindArgs h
      exact ⟨j + 1, by simpa using h1, by simpa using h2⟩
  | .skip :: ss, a :: as, x, v, h => by
    simp only [bindArgs] at h
    obtain ⟨j, h1, h2⟩ := mem_bindArgs h
    exact ⟨j + 1, by simpa using h1, by simpa using h2⟩
  | .bind _ :: ss, a :: as, x, v, h => by
    simp only [bindArgs] at h
    obtain ⟨j, h1, h2⟩ := mem_bindArgs h
    exact ⟨j + 1, by simpa using h1, by simpa using h2⟩

/-- **The binder's names hold** what loading knew of them, for arguments of the case's types. -/
theorem args_envRel {types : Types} {n : Nat} {b : Binder} {tys : List Ty} {bs : List (String × String)}
    {args : List Val} (h : binderFits types (n + 1) b tys = .ok bs) (hnd : (bs.map (·.1)).Nodup)
    (hargs : ArgsFit args tys) : EnvRel (ctx0 bs) (bindArgs b.subs args) ∧ IvsOk (ctx0 bs) := by
  obtain ⟨tag, subs⟩ := b
  obtain ⟨hlen, hn⟩ := binderFits_names h
  have hnd0 : ((ctx0 bs).map (·.1)).Nodup := by simpa [ctx0, List.map_map, Function.comp_def] using hnd
  have hmem0 : ∀ x var, (ctx0 bs).lookup x = some var → ∃ t, var = argVar t := by
    intro x var hl
    obtain ⟨⟨y, t⟩, _, he⟩ := List.mem_map.mp (mem_of_lookup hl)
    exact ⟨t, (Prod.mk.inj he).2.symm⟩
  refine ⟨fun x v hv => ?_, fun x var hv hk => ?_, fun x var J hv hJ => ?_⟩
  · obtain ⟨j, hs, ha⟩ := mem_bindArgs (mem_of_lookup hv)
    have hj : j < tys.length := by have := (List.getElem?_eq_some_iff.mp hs).1; simp only [Binder.subs] at this; omega
    obtain ⟨t, hst, hsc, hxt⟩ := hn j x tys[j] hs (List.getElem?_eq_getElem hj)
    refine ⟨argVar t, lookup_eq_of_mem hnd0 (List.mem_map.mpr ⟨(x, t), hxt, rfl⟩), ?_⟩
    exact hargs j v tys[j] t ha (List.getElem?_eq_getElem hj) hst hsc
  · obtain ⟨t, rfl⟩ := hmem0 x var hv
    exact (argVar_ivs t).1 hk
  · obtain ⟨t, rfl⟩ := hmem0 x var hv
    exact (argVar_ivs t).2 J hJ

/-! ## A type's rule, and the file -/

/-- Every integer checking the case named `type` computes, under a compiled rule, fits 64 bits, and the fuel is enough. -/
def ClausesFit (R : Rules) (t : CType) (type : String) (args : List Val) : Prop :=
  ∀ b out, t.cases.find? (·.1.tag == type) = some (b, out) → CondsFit R (bindArgs b.subs args) out

/-- **A type's rule computes only integers that fit**, for arguments of its case's types. -/
theorem loadType_fits {env : Env} {types : Types} {fuel : Nat} {tbl tbl' : KState} {spent : Nat} {name : String}
    {ps : List String} {body : Ty} {r : Rule} {T : CType} (henv : EnvOk env) (hfl : FnLits env)
    (hpats : PatsFit env fuel) (htbl : TableOk env tbl)
    (hcl : ∀ c ∈ r.clauses, c.LitsOk) (h : loadType env types fuel tbl spent name ps body r = .ok (T, tbl')) :
    T.name = name ∧ ps = [] ∧ ∃ cl as ks, body = .variant cl as ks ∧
      ∀ (R : Rules) more, R.fns = env.fns ++ more → R.fuel = fuel → ∀ args,
        (∀ tys, (caseArgs as ks).lookup name = some tys → ArgsFit args tys) → ClausesFit R T name args := by
  obtain ⟨hname, hps, cl, as, ks, hb, hcases⟩ := loadType_clauses henv.nodup htbl h
  refine ⟨hname, hps, cl, as, ks, hb, fun R more hR hRf args hargs b out hfind => ?_⟩
  have hmem := List.mem_of_find?_eq_some hfind
  have htag : b.tag = name := by simpa using List.find?_some hfind
  obtain ⟨conds, _, bs, tys, hlook, hbf, hnd, hlen, hcomp, hfacts⟩ := hcases (b, out) hmem
  rw [htag] at hlook
  obtain ⟨hrel, hivs⟩ := args_envRel hbf hnd (hargs tys hlook)
  have hL : (∀ f F, env.fn? f = some F → F.body.LitsOk) ∧ ∀ c ∈ r.clauses, c.LitsOk := ⟨hfl.fn?, hcl⟩
  refine condsFit R env fuel more hR hRf (agreeFns henv.nodup) (fun n P hl => hpats n P (mem_of_lookup hl)) _ hL
    (ctx0 bs) _ conds out [] _ (fun c hc => (loadType_ok henv htbl h).is _ hmem c hc) ⟨hlen, hcomp⟩
    (fun i cd hcd => by simpa using hfacts i cd hcd) ?_ ?_
  · simpa [ctxAt] using hrel
  · simpa [ctxAt] using hivs

/--
Every integer a tag clause computes fits 64 bits, for a tag within the
string limit of core §7 (as every parsed tag is): its integer captures' own
values, and its named patterns' conditions after the match.
-/
def TagFits (R : Rules) (t : CType) (type : String) : Prop :=
  ∀ c, t.tagRule = some c → type.length ≤ maxText → ∀ caps, c.auto.run c.tags type.toList = some caps →
    CapsFit type.toList caps c.checks ∧ PostFits R type.toList caps c.msg c.checks

/-- **A tag clause loads as an `is` does**: well formed, its checks computing only integers that fit. -/
theorem loadType_tagFits {env : Env} {types : Types} {fuel : Nat} {tbl tbl' : KState} {spent : Nat} {name : String}
    {ps : List String} {body : Ty} {r : Rule} {T : CType} (henv : EnvOk env) (hpats : PatsFit env fuel)
    (htbl : TableOk env tbl) (h : loadType env types fuel tbl spent name ps body r = .ok (T, tbl')) :
    ∀ c, T.tagRule = some c → c.Ok ∧ ChecksFit env.fns fuel c.checks := by
  intro c hc
  refine ⟨(loadType_ok henv htbl h).tag c hc, ?_⟩
  obtain ⟨_, _, h6t, _⟩ := loadType_steps henv.nodup htbl h
  obtain ⟨p, _, _, _, _, _, hchk⟩ := h6t c hc
  rw [hchk]
  exact expand_checksFit env fuel (fun n P hl => hpats n P (mem_of_lookup hl)) p 0

theorem PatsFit.cons {env : Env} {fuel : Nat} {n : String} {e : Entry} (h : PatsFit env fuel)
    (he : ∀ P, e = .pat P → ChecksFit env.fns fuel P.checks) : PatsFit ((n, e) :: env) fuel := by
  have hf : Env.fns ((n, e) :: env) = env.fns ++ Env.fns [(n, e)] := fns_append [(n, e)] env
  intro n' P hm
  rw [hf]
  rcases List.mem_cons.mp hm with he' | hm
  · cases he'; exact (he P rfl).more _
  · exact (h n' P hm).more _

theorem FnLits.cons {env : Env} {n : String} {e : Entry} (h : FnLits env) (he : ∀ F, e = .fn F → F.body.LitsOk) :
    FnLits ((n, e) :: env) := by
  intro f F hm
  rcases List.mem_cons.mp hm with he' | hm
  · cases he'; exact he F rfl
  · exact h f F hm

/--
What a compiled type guarantees: its tag clause's checks and its rule's
integers fit, for arguments of the types of its definition; and, for later
claims, what loading established of each case clause.
-/
structure TypeFits (ds : List Def) (envT : Env) (fuel : Nat) (T : CType) : Prop where
  tag : ∀ c, T.tagRule = some c → c.Ok ∧ ChecksFit envT.fns fuel c.checks
  clauses : T.cases = [] ∨ ∃ cl as ks r, Def.type T.name [] (.variant cl as ks) (some r) ∈ ds ∧
    ∀ (R : Rules) more, R.fns = envT.fns ++ more → R.fuel = fuel → ∀ args,
      (∀ tys, (caseArgs as ks).lookup T.name = some tys → ArgsFit args tys) → ClausesFit R T T.name args
  env : EnvOk envT
  loaded : ∀ bc ∈ T.cases, ∃ (types : Types) (cs : List (String × List Ty)) (L : Prop) (conds : List Cond),
    ClauseLoaded envT fuel types cs L bc.1 conds bc.2

theorem TypeFits.sub {ds ds' : List Def} {envT : Env} {fuel : Nat} {T : CType} (h : TypeFits ds envT fuel T)
    (hs : ∀ d ∈ ds, d ∈ ds') : TypeFits ds' envT fuel T := by
  refine ⟨h.tag, ?_, h.env, h.loaded⟩
  rcases h.clauses with h | ⟨cl, as, ks, r, hm, h⟩
  · exact .inl h
  · exact .inr ⟨cl, as, ks, r, hs _ hm, h⟩

/-- **The definitions load with every rule's integers fitting**, each rule with the definitions before it. -/
theorem loadDefs_fits (types : Types) (fuel : Nat) :
    ∀ (ds : List Def) (env : Env) (acc : List CType) (seen : List String) (tbl : KState) (spent : Nat) (env' : Env)
      (ts : List CType),
      EnvOk env → FnLits env → PatsFit env fuel → TableOk env tbl → (∀ d ∈ ds, d.LitsOk) →
      loadDefs types fuel env acc seen tbl spent ds = .ok (env', ts) →
      ∀ T ∈ ts, T ∈ acc ∨ ∃ envT more, env' = more ++ envT ∧ TypeFits ds envT fuel T
  | [], env, acc, seen, tbl, _, env', ts, _, _, _, _, _, h => by
    simp only [loadDefs] at h; cases h
    exact fun T hT => .inl hT
  | d :: ds, env, acc, seen, tbl, spent, env', ts, henv, hfl, hpats, htbl, hl, h => by
    have ih := loadDefs_fits types fuel ds
    have hl' : ∀ d' ∈ ds, d'.LitsOk := fun d' hd' => hl d' (List.mem_cons_of_mem _ hd')
    have sub : ∀ d' ∈ ds, d' ∈ d :: ds := fun d' hd' => List.mem_cons_of_mem _ hd'
    have lift : ∀ env1 acc1 seen1 tbl1 spent1, EnvOk env1 → FnLits env1 → PatsFit env1 fuel → TableOk env1 tbl1 →
        (∃ more, env1 = more ++ env) →
        (∀ T ∈ acc1, T ∈ acc ∨ ∃ envT more, env1 = more ++ envT ∧ TypeFits (d :: ds) envT fuel T) →
        loadDefs types fuel env1 acc1 seen1 tbl1 spent1 ds = .ok (env', ts) →
        ∀ T ∈ ts, T ∈ acc ∨ ∃ envT more, env' = more ++ envT ∧ TypeFits (d :: ds) envT fuel T := by
      intro env1 acc1 seen1 tbl1 spent1 he1 hf1 hp1 ht1 ⟨m1, hm1⟩ hacc h' T hT
      rcases ih env1 acc1 seen1 tbl1 spent1 env' ts he1 hf1 hp1 ht1 hl' h' T hT with hT | ⟨envT, m2, hm2, hok⟩
      · rcases hacc T hT with hT | ⟨envT, m3, hm3, hok⟩
        · exact .inl hT
        · obtain ⟨m4, hm4⟩ := loadDefs_ext types fuel ds env1 acc1 seen1 tbl1 spent1 env' ts h'
          exact .inr ⟨envT, m4 ++ m3, by rw [hm4, hm3, List.append_assoc], hok⟩
      · exact .inr ⟨envT, m2, hm2, hok.sub sub⟩
    cases d with
    | cls n items =>
      simp only [loadDefs] at h
      obtain ⟨_, hfr, h⟩ := bind_ok h
      obtain ⟨cs, hcs, h⟩ := bind_ok h
      exact lift _ acc seen tbl _ (henv.cons (fresh_ok hfr) (show Entry.Ok (.cls cs) from loadClass_ok henv hcs))
        (hfl.cons fun _ h => (by cases h)) (hpats.cons fun _ h => (by cases h)) (htbl.cons (fresh_ok hfr))
        ⟨[_], rfl⟩ (fun T hT => .inl hT) h
    | fn n ps body =>
      simp only [loadDefs] at h
      obtain ⟨_, hfr, h⟩ := bind_ok h
      obtain ⟨F, hF, h⟩ := bind_ok h
      have hbody : F.body = body := by
        unfold loadFn at hF
        obtain ⟨_, _, hF⟩ := bind_ok hF
        obtain ⟨_, _, hF⟩ := bind_ok hF
        obtain ⟨_, _, hF⟩ := bind_ok hF
        cases hF; rfl
      exact lift _ acc seen tbl _ (henv.cons (fresh_ok hfr) (show Entry.Ok (.fn F) from loadFn_inlinable hF))
        (hfl.cons fun F' he => by cases he; rw [hbody]; exact hl _ List.mem_cons_self)
        (hpats.cons fun _ h => (by cases h)) (htbl.cons (fresh_ok hfr)) ⟨[_], rfl⟩ (fun T hT => .inl hT) h
    | pat n body conds =>
      simp only [loadDefs] at h
      obtain ⟨_, hfr, h⟩ := bind_ok h
      obtain ⟨⟨P, t⟩, hP, h⟩ := bind_ok h
      dsimp only at h
      have hlp : body.LitsOk ∧ ∀ cd ∈ conds, cd.LitsOk := hl _ List.mem_cons_self
      exact lift _ acc seen t _ (henv.cons (fresh_ok hfr) (show Entry.Ok (.pat P) from loadPat_ok henv hP))
        (hfl.cons fun _ h => (by cases h))
        (hpats.cons fun P' he => by cases he; exact loadPat_checksFit henv hpats htbl ⟨hfl.fn?, hlp⟩ hP)
        ((loadPat_table henv.nodup htbl ⟨hfl.fn?, hlp⟩ hP).cons (fresh_ok hfr))
        ⟨[_], rfl⟩ (fun T hT => .inl hT) h
    | type n ps body r =>
      simp only [loadDefs] at h
      obtain ⟨_, _, h⟩ := bind_ok h
      cases r with
      | some r =>
        simp only at h
        obtain ⟨⟨T, t⟩, hT, h⟩ := bind_ok h
        dsimp only at h
        have hcl : ∀ c ∈ r.clauses, c.LitsOk := hl (.type n ps body (some r)) List.mem_cons_self
        obtain ⟨hname, hps, cl, as, ks, hb, hfit⟩ := loadType_fits henv hfl hpats htbl hcl hT
        have ht := (loadType_steps henv.nodup htbl hT).2.2.2.2 ⟨hfl.fn?, hcl⟩
        refine lift env (acc ++ [T]) _ t _ henv hfl hpats ht ⟨[], rfl⟩ (fun T' hT' => ?_) h
        rcases List.mem_append.mp hT' with hT' | hT'
        · exact .inl hT'
        · simp only [List.mem_singleton] at hT'; subst hT'
          obtain ⟨_, _, _, _, _, _, hcls⟩ := loadType_clauses henv.nodup htbl hT
          refine .inr ⟨env, [], rfl, loadType_tagFits henv hpats htbl hT, .inr ⟨cl, as, ks, r, ?_, ?_⟩, henv,
            fun bc hbc => ?_⟩
          · rw [hname, ← hps, ← hb]; exact List.mem_cons_self
          · rw [hname]; exact hfit
          · obtain ⟨conds, _, hc⟩ := hcls bc hbc
            exact ⟨_, _, _, conds, hc⟩
      | none =>
        simp only at h
        refine lift env (acc ++ [⟨n, none, []⟩]) _ tbl _ henv hfl hpats htbl ⟨[], rfl⟩ (fun T' hT' => ?_) h
        rcases List.mem_append.mp hT' with hT' | hT'
        · exact .inl hT'
        · simp only [List.mem_singleton] at hT'; subst hT'
          exact .inr ⟨env, [], rfl, fun _ h => (by cases h), .inl rfl, henv, fun _ h => (by cases h)⟩
    | imp =>
      simp only [loadDefs] at h
      exact lift env acc seen tbl _ henv hfl hpats htbl ⟨[], rfl⟩ (fun T hT => .inl hT) h
where
  loadDefs_ext (types : Types) (fuel : Nat) :
      ∀ (ds : List Def) (env : Env) (acc : List CType) (seen : List String) (tbl : KState) (spent : Nat) (env' : Env)
        (ts : List CType),
        loadDefs types fuel env acc seen tbl spent ds = .ok (env', ts) → ∃ more, env' = more ++ env
    | [], env, acc, seen, tbl, _, env', ts, h => by simp only [loadDefs] at h; cases h; exact ⟨[], rfl⟩
    | d :: ds, env, acc, seen, tbl, spent, env', ts, h => by
      have step : ∀ env1, (∃ m, env1 = m ++ env) → ∀ acc1 seen1 tbl1 spent1,
          loadDefs types fuel env1 acc1 seen1 tbl1 spent1 ds = .ok (env', ts) → ∃ more, env' = more ++ env := by
        intro env1 ⟨m, hm⟩ acc1 seen1 tbl1 spent1 h'
        obtain ⟨m', hm'⟩ := loadDefs_ext types fuel ds env1 acc1 seen1 tbl1 spent1 env' ts h'
        exact ⟨m' ++ m, by rw [hm', hm, List.append_assoc]⟩
      cases d with
      | cls n items =>
        simp only [loadDefs] at h
        obtain ⟨_, _, h⟩ := bind_ok h
        obtain ⟨_, _, h⟩ := bind_ok h
        exact step _ ⟨[_], rfl⟩ _ _ _ _ h
      | fn n ps body =>
        simp only [loadDefs] at h
        obtain ⟨_, _, h⟩ := bind_ok h
        obtain ⟨_, _, h⟩ := bind_ok h
        exact step _ ⟨[_], rfl⟩ _ _ _ _ h
      | pat n body conds =>
        simp only [loadDefs] at h
        obtain ⟨_, _, h⟩ := bind_ok h
        obtain ⟨_, _, h⟩ := bind_ok h
        exact step _ ⟨[_], rfl⟩ _ _ _ _ h
      | type n ps body r =>
        simp only [loadDefs] at h
        obtain ⟨_, _, h⟩ := bind_ok h
        cases r with
        | some r =>
          simp only at h
          obtain ⟨_, _, h⟩ := bind_ok h
          exact step env ⟨[], rfl⟩ _ _ _ _ h
        | none => simp only at h; exact step env ⟨[], rfl⟩ _ _ _ _ h
      | imp => simp only [loadDefs] at h; exact step env ⟨[], rfl⟩ _ _ _ _ h

/--
**Every integer checking a value computes fits a signed 64-bit integer.**
For a rule author: in every rule that loads, checking a value of the rule's
type (each argument a value of its declared type: an integer within its
type's range, a text or bytes within the string limit) computes no integer
outside the signed 64-bit range: not in a condition, not inside a called
function, not in a named pattern's conditions after a match, at no node,
and not an integer capture's own value before its range check (its pattern
reads at most 18 digits: `isC_capsFit`).
A binding that evaluates in 64 bits never overflows, wraps or rounds.

**And checking never runs out of fuel**: every condition it evaluates is
`Enough` with the fuel `load` gives (`R.fuel`), because step 5 checked it
with that fuel along every path evaluation can take (`ivOf_enough`); with
`evalExpr_stable`, a condition's value is the one any larger fuel gives.

Stated for `checkCase R type args`: the compiled type it finds, its tag
clause (`runTag`, for a tag within the string limit), and the clause on the
case it checks (`runConds`, from the binder's names on).
-/
theorem load_intsFit {input : Text} {R : Rules} {ds : List Def} (h : load input = .ok R)
    (hds : parseFile input = .ok ds) (type : String) (args : List Val)
    (hargs : ∀ cl as ks r tys, Def.type type [] (.variant cl as ks) (some r) ∈ ds →
      (caseArgs as ks).lookup type = some tys → ArgsFit args tys) :
    ∀ t, R.types.find? (·.name == type) = some t → TagFits R t type ∧ ClausesFit R t type args := by
  unfold load at h
  obtain ⟨ds', hds', h⟩ := bind_ok h
  rw [hds] at hds'; cases hds'
  obtain ⟨_, hlits, h⟩ := bind_ok h
  obtain ⟨⟨env, ts⟩, hdefs, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  cases h
  intro t hfind
  have hmem := List.mem_of_find?_eq_some hfind
  have hname : t.name = type := by simpa using List.find?_some hfind
  rcases loadDefs_fits _ _ ds [] [] [] [] 0 env ts ⟨List.nodup_nil, fun _ h => (by cases h)⟩
      (fun _ _ h => (by cases h)) (fun _ _ h => (by cases h)) (fun _ _ _ h => (by cases h)) (checkTexts_ok hlits)
      hdefs t hmem with
    ht | ⟨envT, more, rfl, hok⟩
  · cases ht
  · refine ⟨fun c hc hlen caps hrun => ?_, ?_⟩
    · obtain ⟨hok', hchk⟩ := hok.tag c hc
      exact ⟨isC_capsFit hok' hrun, hchk _ _ (by simp only; rw [fns_append]) rfl _ caps c.msg
        (by rw [String.length_toList]; exact hlen)⟩
    rcases hok.clauses with hc | ⟨cl, as, ks, r, hdef, hfit⟩
    · intro b out hf
      rw [hc] at hf; cases hf
    · rw [← hname]
      refine hfit _ _ (by simp only; rw [fns_append]) rfl args fun tys htys => ?_
      rw [hname] at hdef htys
      exact hargs cl as ks r tys hdef htys

end Haus.RuleLang
