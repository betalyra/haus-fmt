import Haus.RuleLang.Proofs.LoadKinds

/-!
# The loops of loading

`loadType` runs each step over the whole rule with `for` loops (in `Load`,
and step 3 in `KindM`, which threads the table of checked calls). These are
the two facts the proofs read off a loop that finished: an invariant indexed
by the elements done so far holds at the end (`forIn_inv`, `forIn_inv_k`).
-/

namespace Haus.RuleLang
open Haus

/-- A loop in `Load` whose body keeps an invariant (over the elements done) and never stops early. -/
theorem forIn_inv {α σ : Type} (l : List α) (f : α → σ → Load (ForInStep σ)) (I : List α → σ → Prop)
    (hstep : ∀ pre a rest s r, l = pre ++ a :: rest → I pre s → f a s = .ok r → ∃ s', r = .yield s' ∧ I (pre ++ [a]) s')
    (init : σ) (h0 : I [] init) (res : σ) (h : forIn l init f = .ok res) : I l res := by
  suffices key : ∀ rest pre s, l = pre ++ rest → I pre s → forIn rest s f = .ok res → I l res from
    key l [] init rfl h0 h
  intro rest
  induction rest with
  | nil =>
    intro pre s hl hs h
    simp only [List.forIn_nil] at h
    cases h; simpa [hl] using hs
  | cons a rest ih =>
    intro pre s hl hs h
    rw [List.forIn_cons] at h
    obtain ⟨r, hr, h⟩ := bind_ok h
    obtain ⟨s', rfl, hs'⟩ := hstep pre a rest s r hl hs hr
    exact ih (pre ++ [a]) s' (by simp [hl]) hs' h

/-- A loop in `KindM`: the same, the table threaded through. -/
theorem forIn_inv_k {α σ : Type} (l : List α) (f : α → σ → KindM (ForInStep σ)) (I : List α → σ → KState → Prop)
    (hstep : ∀ pre a rest s t r t', l = pre ++ a :: rest → I pre s t → (f a s).run t = .ok (r, t') →
      ∃ s', r = .yield s' ∧ I (pre ++ [a]) s' t')
    (init : σ) (t0 : KState) (h0 : I [] init t0) (res : σ) (t1 : KState)
    (h : (forIn l init f).run t0 = .ok (res, t1)) : I l res t1 := by
  suffices key : ∀ rest pre s t, l = pre ++ rest → I pre s t → (forIn rest s f).run t = .ok (res, t1) → I l res t1 from
    key l [] init t0 rfl h0 h
  intro rest
  induction rest with
  | nil =>
    intro pre s t hl hs h
    simp only [List.forIn_nil] at h
    cases h; simpa [hl] using hs
  | cons a rest ih =>
    intro pre s t hl hs h
    rw [List.forIn_cons] at h
    obtain ⟨r, t', hr, h⟩ := kbind_ok h
    obtain ⟨s', rfl, hs'⟩ := hstep pre a rest s t r t' hl hs hr
    exact ih (pre ++ [a]) s' t' (by simp [hl]) hs' h

/-! ## What step 3 and step 6 give for each clause -/

def Cond.LitsOk (cd : Cond) : Prop :=
  match cd.body with
  | .is _ p => p.LitsOk
  | .expr e => e.LitsOk

def Clause.LitsOk : Clause → Prop
  | .tag p _ => p.LitsOk
  | .case _ conds => ∀ cd ∈ conds, cd.LitsOk

/-- Step 3 for a condition: an `is` pattern is well scoped, an expression is kinded (when the text literals are within the limit, `L`). -/
def CondOk3 (env : Env) (L : Prop) (cd : Cond) : Prop :=
  match cd.body with
  | .is _ p => PatWF env false p
  | .expr e => L → ∃ Γ, HasKind env.fns Γ e .bool

/-- Step 3 for a clause. -/
def ClauseOk3 (env : Env) (L : Prop) : Clause → Prop
  | .tag p _ => PatWF env false p
  | .case _ conds => ∀ cd ∈ conds, CondOk3 env L cd

/-- Step 4 for a condition: an `is` pattern's own integer captures are short enough. -/
def CondOk4 (env : Env) (cd : Cond) : Prop :=
  match cd.body with
  | .is _ p => ownLimits env p = .ok ()
  | .expr _ => True

/-- Step 4 for a clause. -/
def ClauseOk4 (env : Env) : Clause → Prop
  | .tag p _ => ownLimits env p = .ok ()
  | .case _ conds => ∀ cd ∈ conds, CondOk4 env cd

theorem patLimits_own {env : Env} {f : PatFacts} {p : Pat} {u : Unit} (h : patLimits env f p = .ok u) :
    ownLimits env p = .ok () := by
  unfold patLimits at h; obtain ⟨u, h, _⟩ := bind_ok h; cases u; exact h

/-- Step 6 for a compiled condition: it comes from a condition of the clause, compiled from its pattern. -/
def CCondFrom (env : Env) (fuel : Nat) (conds : List Cond) : CCond → Prop
  | .is c => ∃ p msg, (⟨.is c.arg p, msg⟩ : Cond) ∈ conds ∧ c.auto = (expand env fuel 0 p).core.auto ∧
      c.tags = (expand env fuel 0 p).next ∧ c.auto.ambiguous = false ∧ c.checks = (expand env fuel 0 p).checks
  | .expr e _ => ∃ msg, (⟨.expr e, msg⟩ : Cond) ∈ conds

/-- Step 6 for a tag clause: compiled from its pattern as an `is` is. -/
def TagFrom (env : Env) (fuel : Nat) (clauses : List Clause) (c : IsC) : Prop :=
  ∃ p msg, Clause.tag p msg ∈ clauses ∧ c.auto = (expand env fuel 0 p).core.auto ∧
    c.tags = (expand env fuel 0 p).next ∧ c.auto.ambiguous = false ∧ c.checks = (expand env fuel 0 p).checks

theorem mem_zip_of_length {α β : Type} : ∀ {l : List α} {l' : List β} {a : α},
    l.length ≤ l'.length → a ∈ l → ∃ b, (a, b) ∈ l.zip l'
  | [], _, _, _, h => by cases h
  | _ :: _, [], _, hl, _ => by simp at hl
  | x :: l, y :: l', a, hl, h => by
    rcases List.mem_cons.mp h with rfl | h
    · exact ⟨y, by simp⟩
    · obtain ⟨b, hb⟩ := mem_zip_of_length (l' := l') (by simp at hl; omega) h
      exact ⟨b, by simp [hb]⟩

/-- **Steps 3 and 6 of a type's rule**: every clause passed step 3, and every compiled condition comes from one. -/
theorem loadType_steps {env : Env} {types : Types} {fuel : Nat} {tbl tbl' : KState} {spent : Nat} {name : String}
    {ps : List String} {body : Ty} {r : Rule} {T : CType} (hnd : (env.map (·.1)).Nodup) (htbl : TableOk env tbl)
    (h : loadType env types fuel tbl spent name ps body r = .ok (T, tbl')) :
    let L := (∀ f F, env.fn? f = some F → F.body.LitsOk) ∧ ∀ c ∈ r.clauses, c.LitsOk
    (∀ c ∈ r.clauses, ClauseOk3 env L c) ∧ (∀ c ∈ r.clauses, ClauseOk4 env c) ∧
    (∀ c, T.tagRule = some c → TagFrom env fuel r.clauses c) ∧
    (∀ bc ∈ T.cases, ∃ conds, Clause.case bc.1 conds ∈ r.clauses ∧ ∀ cc ∈ bc.2, CCondFrom env fuel conds cc) ∧
    (L → TableOk env tbl') := by
  intro L
  unfold loadType at h
  split at h
  · obtain ⟨cases, hc, h⟩ := bind_ok h
    cases hc
    dsimp only at h
    obtain ⟨_, _, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h
    obtain ⟨st2, h2, h⟩ := bind_ok h
    obtain ⟨⟨_, kt⟩, h3, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h -- the texts' characters
    obtain ⟨_, h4, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h -- the texts' length
    obtain ⟨_, _, h⟩ := bind_ok h -- the load budget
    obtain ⟨_, _, h⟩ := bind_ok h
    obtain ⟨st6, h6, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h
    cases h
    -- Step 4: every pattern's own integer captures
    have H4 := forIn_inv _ _ (fun pre _ => ∀ c ∈ pre, ClauseOk4 env c) ?s4 _ (fun _ h => (by cases h)) _ h4
    case s4 =>
      intro pre a rest _ rr _ hI hf
      cases a with
      | tag p msg =>
        obtain ⟨_, h1, hf⟩ := bind_ok hf
        obtain ⟨_, _, hf⟩ := bind_ok hf
        cases hf
        refine ⟨_, rfl, fun c hc => ?_⟩
        rcases List.mem_append.mp hc with hc | hc
        · exact hI c hc
        · simp only [List.mem_singleton] at hc; subst hc; exact patLimits_own h1
      | case b conds =>
        obtain ⟨_, _, hf⟩ := bind_ok hf
        obtain ⟨_, hn, hf⟩ := bind_ok hf
        obtain ⟨_, _, hf⟩ := bind_ok hf
        cases hf
        have H := forIn_inv _ _ (fun pre' _ => ∀ cd ∈ pre', CondOk4 env cd) ?s4' _ (fun _ h => (by cases h)) _ hn
        case s4' =>
          intro pre' cd rest' _ r'' _ hJ hg
          obtain ⟨body', msg'⟩ := cd
          cases body' with
          | is x p =>
            obtain ⟨_, _, hg⟩ := bind_ok hg
            obtain ⟨_, g1, hg⟩ := bind_ok hg
            cases hg
            refine ⟨_, rfl, fun cd' hcd => ?_⟩
            rcases List.mem_append.mp hcd with hcd | hcd
            · exact hJ cd' hcd
            · simp only [List.mem_singleton] at hcd; subst hcd; exact patLimits_own g1
          | expr e =>
            obtain ⟨_, _, hg⟩ := bind_ok hg
            cases hg
            refine ⟨_, rfl, fun cd' hcd => ?_⟩
            rcases List.mem_append.mp hcd with hcd | hcd
            · exact hJ cd' hcd
            · simp only [List.mem_singleton] at hcd; subst hcd; trivial
        refine ⟨_, rfl, fun c hc => ?_⟩
        rcases List.mem_append.mp hc with hc | hc
        · exact hI c hc
        · simp only [List.mem_singleton] at hc; subst hc; exact H
    -- Step 2: one binding list per clause
    have H2 := forIn_inv _ _ (fun pre (st : List String × List (List (String × String))) => st.2.length = pre.length)
      ?s2 _ rfl _ h2
    case s2 =>
      intro pre a rest s rr hcl hI hf
      cases a with
      | case b conds =>
        obtain ⟨_, _, hf⟩ := bind_ok hf
        split at hf
        · obtain ⟨_, _, hf⟩ := bind_ok hf -- no payload beside a tag clause
          obtain ⟨bs, _, hf⟩ := bind_ok hf
          cases hf; exact ⟨_, rfl, by simp [hI]⟩
        · obtain ⟨_, h', _⟩ := bind_ok hf; cases h'
      | tag p msg =>
        obtain ⟨_, _, hf⟩ := bind_ok hf
        cases hf; exact ⟨_, rfl, by simp [hI]⟩
    -- Step 3: every clause (paired with its bindings) is well scoped and kinded
    obtain ⟨_, kt', h3, hkt⟩ := kbind_ok h3
    cases hkt
    have H3 := forIn_inv_k _ _ (fun pre _ t => (L → TableOk env t) ∧ ∀ cb ∈ pre, ClauseOk3 env L cb.1) ?s3 _ _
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
        refine ⟨_, rfl, ?_, fun cb hcb => ?_⟩
        · exact fun hL => scopePat_table env fuel hnd hL.1 p false [] t caps _ (hI.1 hL) (hla hL) h1
        · rcases List.mem_append.mp hcb with hcb | hcb
          · exact hI.2 cb hcb
          · simp only [List.mem_singleton] at hcb; subst hcb
            exact scopePat_wf env fuel p false [] t caps _ h1
      | case b conds =>
        obtain ⟨_, t1, h1, hf⟩ := kbind_ok hf
        obtain ⟨_, e1⟩ := need_ok h1
        obtain ⟨ctx', t2, h2, hf⟩ := kbind_ok hf
        cases hf
        have H := forIn_inv_k _ _ (fun pre _ t => (L → TableOk env t) ∧ ∀ cd ∈ pre, CondOk3 env L cd) ?s3' _ _
          ⟨by rw [e1]; exact hI.1, fun _ h => (by cases h)⟩ _ _ h2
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
            refine ⟨_, rfl, fun hL => by rw [e3]; exact (hres hL).1, fun cd' hcd => ?_⟩
            rcases List.mem_append.mp hcd with hcd | hcd
            · exact hJ.2 cd' hcd
            · simp only [List.mem_singleton] at hcd; subst hcd
              exact fun hL => ⟨_, hkb ▸ (hres hL).2⟩
          | is x p =>
            dsimp only at hg
            split at hg
            · obtain ⟨_, u1, g1, hg⟩ := kbind_ok hg
              obtain ⟨_, e2⟩ := need_ok g1
              obtain ⟨caps, u2, g2, hg⟩ := kbind_ok hg
              have hu2 := fun hL => scopePat_table env fuel hnd hL.1 p false _ u1 caps u2
                (by rw [e2]; exact hJ.1 hL) (hlc hL) g2
              have hwf := scopePat_wf env fuel p false _ u1 caps u2 g2
              cases hg
              refine ⟨_, rfl, hu2, fun cd' hcd => ?_⟩
              rcases List.mem_append.mp hcd with hcd | hcd
              · exact hJ.2 cd' hcd
              · simp only [List.mem_singleton] at hcd; subst hcd
                exact hwf
            · obtain ⟨_, _, g1, _⟩ := kbind_ok hg
              exact (bad_ok g1).elim
        refine ⟨_, rfl, H.1, fun cb hcb => ?_⟩
        rcases List.mem_append.mp hcb with hcb | hcb
        · exact hI.2 cb hcb
        · simp only [List.mem_singleton] at hcb; subst hcb
          exact H.2
    refine ⟨fun c hc => ?_, H4, ?_⟩
    · obtain ⟨bs, hbs⟩ := mem_zip_of_length (Nat.le_of_eq H2.symm) hc
      exact H3.2 _ hbs
    -- Step 6: every compiled condition comes from its clause
    have H6 := forIn_inv _ _ (fun pre (st : Option IsC × List (Binder × List CCond)) =>
      (∀ c, st.1 = some c → TagFrom env fuel pre c) ∧
      (∀ bc ∈ st.2, ∃ conds, Clause.case bc.1 conds ∈ pre ∧ ∀ cc ∈ bc.2, CCondFrom env fuel conds cc))
      ?s6 _ ⟨fun _ h => (by cases h), fun _ h => by cases h⟩ _ h6
    case s6 =>
      intro pre a rest s r' hcl hI hf
      cases a with
      | tag p msg =>
        obtain ⟨x, hx, hf⟩ := bind_ok hf
        obtain ⟨_, _, hf⟩ := bind_ok hf
        cases hf
        have hA := compilePat_auto hx
        obtain ⟨rfl, hamb⟩ := compilePat_ok hx
        refine ⟨_, rfl, fun c hc => ?_, fun bc hbc => ?_⟩
        · cases hc
          exact ⟨p, msg, by simp, hA, rfl, by rw [hA]; exact hamb, rfl⟩
        · obtain ⟨conds, h1, h2⟩ := hI.2 bc hbc
          exact ⟨conds, by simp [h1], h2⟩
      | case b conds =>
        obtain ⟨out, hout, hf⟩ := bind_ok hf
        cases hf
        have H := forIn_inv _ _ (fun pre' (out : List CCond) => ∀ cc ∈ out, CCondFrom env fuel pre' cc) ?s6' _
          (fun _ h => by cases h) _ hout
        case s6' =>
          intro pre' cd rest' out' r'' hconds hJ hg
          have mono : ∀ cc ∈ out', CCondFrom env fuel (pre' ++ [cd]) cc := by
            intro cc hcc
            have := hJ cc hcc
            cases cc with
            | is c => obtain ⟨p, msg, h1, h2⟩ := this; exact ⟨p, msg, by simp [h1], h2⟩
            | expr e m => obtain ⟨msg, h1⟩ := this; exact ⟨msg, by simp [h1]⟩
          obtain ⟨body', msg'⟩ := cd
          cases body' with
          | expr e =>
            cases hg
            refine ⟨_, rfl, fun cc hcc => ?_⟩
            rcases List.mem_append.mp hcc with hcc | hcc
            · exact mono cc hcc
            · simp only [List.mem_singleton] at hcc; subst hcc
              exact ⟨msg', by simp⟩
          | is x p =>
            obtain ⟨ex, hex, hg⟩ := bind_ok hg
            cases hg
            have hA := compilePat_auto hex
            obtain ⟨rfl, hamb⟩ := compilePat_ok hex
            refine ⟨_, rfl, fun cc hcc => ?_⟩
            rcases List.mem_append.mp hcc with hcc | hcc
            · exact mono cc hcc
            · simp only [List.mem_singleton] at hcc; subst hcc
              exact ⟨p, msg', by simp, hA, rfl, by rw [hA]; exact hamb, rfl⟩
        refine ⟨_, rfl, fun c hc => ?_, fun bc hbc => ?_⟩
        · obtain ⟨p, msg, h1, h2⟩ := hI.1 c hc
          exact ⟨p, msg, by simp [h1], h2⟩
        · rcases List.mem_append.mp hbc with hbc | hbc
          · obtain ⟨conds', h1, h2⟩ := hI.2 bc hbc
            exact ⟨conds', by simp [h1], h2⟩
          · simp only [List.mem_singleton] at hbc; subst hbc
            exact ⟨conds, by simp, H⟩
    exact ⟨H6.1, H6.2, H3.1⟩
  · obtain ⟨_, h1, _⟩ := bind_ok h
    cases h1

end Haus.RuleLang
