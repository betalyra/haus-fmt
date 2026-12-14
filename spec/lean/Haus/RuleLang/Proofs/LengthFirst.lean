import Haus.RuleLang.Proofs.IntsFit

/-!
# Length first is sound (rules.md §9.2)

Checking an `s is p` rejects a text longer than the `is`'s bound N before
matching it. Taking that step out (`Rules.noBounds`: every `s is p` matched,
then checked) changes no verdict: `checkCase` accepts a value exactly when
it accepts it without length first (`load_lengthFirst`). A text longer than
N is rejected either way, for either source of N:

* the pattern's bound (`patFacts`' `bound`): its longest text, or less where
  a named pattern's own `len(c) <= n` applies; a text that matches and
  passes the checks after the match is never longer (`expand_run_bound`,
  from `expand_bound`);
* a whole-text `len(c) <= n` of the clause, `c` the capture that is the
  whole pattern: it is a later condition of the clause (written before the
  `is`, `c` is not bound yet, and it fails), and it fails on such a text.
-/

namespace Haus.RuleLang
open Haus

/-! ## Matching, then checking -/

/-- `s is p` without length first. -/
def IsC.noBound (c : IsC) : IsC := { c with bound := none }

def CCond.noBound : CCond → CCond
  | .is c => .is c.noBound
  | .expr e m => .expr e m

def CType.noBounds (t : CType) : CType :=
  { t with cases := t.cases.map fun bc => (bc.1, bc.2.map CCond.noBound) }

/-- The rules without length first: every `s is p` matched, then checked. -/
def Rules.noBounds (R : Rules) : Rules := { R with types := R.types.map CType.noBounds }

@[simp] theorem Rules.noBounds_fns (R : Rules) : R.noBounds.fns = R.fns := rfl
@[simp] theorem Rules.noBounds_fuel (R : Rules) : R.noBounds.fuel = R.fuel := rfl

theorem postChecks_noBounds (R : Rules) (w : List Char) (caps : Caps) (msg : Option String) :
    ∀ L, postChecks R.noBounds w caps msg L = postChecks R w caps msg L
  | [] => rfl
  | .range _ _ _ :: L => by simp only [postChecks, postChecks_noBounds R w caps msg L]
  | .conds _ _ _ :: L => by
    simp only [postChecks, Rules.noBounds_fns, Rules.noBounds_fuel, postChecks_noBounds R w caps msg L]

theorem matchIt_noBounds (R : Rules) (env : List (String × Val)) (c : IsC) (w : List Char) :
    runIs.matchIt R.noBounds env c w = runIs.matchIt R env c w := by
  simp only [runIs.matchIt, postChecks_noBounds]

theorem runIs_noBounds (R : Rules) (env : List (String × Val)) (c : IsC) : runIs R.noBounds env c = runIs R env c := by
  simp only [runIs, matchIt_noBounds]

theorem runConds_noBounds (R : Rules) : ∀ (env : List (String × Val)) (cs : List CCond),
    runConds R.noBounds env cs = runConds R env cs
  | _, [] => rfl
  | env, .expr _ _ :: rest => by
    simp only [runConds, Rules.noBounds_fns, Rules.noBounds_fuel, runConds_noBounds R env rest]
  | env, .is c :: rest => by
    simp only [runConds, runIs_noBounds]
    cases runIs R env c with
    | ok env' => exact runConds_noBounds R env' rest
    | error _ => rfl

theorem runTag_noBounds (R : Rules) (c : IsC) (tag : String) : runTag R.noBounds c tag = runTag R c tag := by
  simp only [runTag, matchIt_noBounds]

/-- What `runIs` does with length first taken out: match, then check. -/
theorem runIs_noBound (R : Rules) (env : List (String × Val)) (c : IsC) :
    runIs R env c.noBound = match env.lookup c.arg with
      | some (.text s) => runIs.matchIt R env c s.toList
      | _ => .error (c.msg.getD noMatch) := by
  simp only [runIs, IsC.noBound]; rfl

/-- With length first, accepted; so without it too. -/
theorem runIs_noBound_of {R : Rules} {env : List (String × Val)} {c : IsC} {env' : List (String × Val)}
    (h : runIs R env c = .ok env') : runIs R env c.noBound = .ok env' := by
  rw [runIs_noBound]
  simp only [runIs] at h
  split at h
  · next s hs =>
    rw [hs]
    split at h
    · split at h
      · cases h
      · exact h
    · exact h
  · cases h

/-- Without length first, accepted, and the text within every bound: so with it too. -/
theorem runIs_of_noBound {R : Rules} {env : List (String × Val)} {c : IsC} {env' : List (String × Val)}
    (h : runIs R env c.noBound = .ok env')
    (hlen : ∀ s N, env.lookup c.arg = some (.text s) → c.bound = some N → s.length ≤ N) :
    runIs R env c = .ok env' := by
  rw [runIs_noBound] at h
  simp only [runIs]
  split at h
  · next s hs =>
    rw [hs]
    cases hb : c.bound with
    | none => exact h
    | some N =>
      have := hlen s N hs hb
      simp only [String.length_toList] at *
      simp only [show ¬ (s.length > N) by omega, ite_false]
      exact h
  · cases h

theorem runConds_noBound_of (R : Rules) : ∀ (env : List (String × Val)) (cs : List CCond),
    runConds R env cs = none → runConds R env (cs.map CCond.noBound) = none
  | _, [], _ => rfl
  | env, .expr e m :: rest, h => by
    simp only [runConds, List.map_cons, CCond.noBound] at h ⊢
    split at h
    · next ht => simp only [ht, ite_true]; exact runConds_noBound_of R env rest h
    · cases h
  | env, .is c :: rest, h => by
    simp only [runConds, List.map_cons, CCond.noBound] at h ⊢
    split at h
    · next env' he => rw [runIs_noBound_of he]; exact runConds_noBound_of R env' rest h
    · cases h

/-! ## The pattern's bound -/

theorem capsOf_getD {T : Nat} {u : List Ev} {j : Nat} (hj : j < 2 * T) :
    (capsOf T u).getD j none = Ev.offsets.go j u 0 := by
  simp only [capsOf, Array.getD_eq_getD_getElem?, List.getElem?_toArray, List.getElem?_map, List.getElem?_range hj]
  rfl

/-- What `run` reports is the tag offsets of a reading of the text. -/
theorem run_reading (e : Core) (hst : e.StarsUntagged) (T : Nat) (hnd : e.tagList.Nodup)
    (hlt : ∀ k ∈ e.tagList, k < T) {w : List Char} {caps : Caps} (hrun : e.auto.run T w = some caps) :
    ∃ u, Reads e.numbered u ∧ Ev.text u = w ∧ caps = capsOf T u := by
  obtain ⟨u, hp, hw, rfl⟩ := run_sound _ T w caps hrun
  have hu := (reads_iff_auto e hst u).mpr hp
  have hst' := (starsUntagged_numbered e).mpr hst
  have hsubl := reads_tgs_sublist hu hst'
  have hnd' : e.numbered.tagEvents.Nodup := tagEvents_nodup (by rw [tagList_numbered]; exact hnd)
  refine ⟨u, hu, hw, capsAfter_eq_capsOf T u (hnd'.sublist hsubl) fun t ht => ?_⟩
  exact tagEvents_lt (e := e.numbered) (by rw [tagList_numbered]; exact hlt) (hsubl.subset ht)

theorem capsOf_go {e : Core} {u : List Ev} (hu : Reads e.numbered u) (hst : e.StarsUntagged) {T : Nat}
    (hlt : ∀ k ∈ e.tagList, k < T) {j o : Nat} (h : Ev.offsets.go j u 0 = some o) :
    (capsOf T u).getD j none = some o := by
  have := tag_of_go hu ((starsUntagged_numbered e).mpr hst) h
  rw [tagList_numbered] at this
  have := hlt _ this
  rw [capsOf_getD (by omega)]; exact h

/--
**The pattern's bound holds of every match that passes its checks**: when
the automaton matches `w` and the checks after the match pass, `w` has at
most `(patFacts env p).bound` characters.
-/
theorem expand_run_bound {envL : Env} {fuel : Nat} {p : Pat} (henv : EnvOk envL) (hwf : PatWF envL false p)
    {R : Rules} (hf : 3 ≤ R.fuel) {w : List Char} {caps : Caps} {msg : Option String}
    (hrun : (expand envL fuel 0 p).core.auto.run (expand envL fuel 0 p).next w = some caps)
    (hpc : postChecks R w caps msg (expand envL fuel 0 p).checks = none) :
    ∀ n, (patFacts envL p).bound = some n → w.length ≤ n := by
  intro n hn
  have hx := (expand_ok envL fuel henv hwf).2 0
  have hlt : ∀ k ∈ (expand envL fuel 0 p).core.tagList, k < (expand envL fuel 0 p).next :=
    fun k hk => (hx.range k hk).2
  obtain ⟨u, hu, rfl, rfl⟩ := run_reading _ hx.stars _ hx.nodup hlt hrun
  obtain ⟨u', hu', hm⟩ := reads_erase hu (e' := (expand envL fuel 0 p).core) (by rw [Core.numbered, number_erase])
  have hgo : ∀ t i, Ev.offsets.go t u' i = Ev.offsets.go t u i := fun t i => by
    rw [← go_erase t u', hm, go_erase]
  have htext : Ev.text u' = Ev.text u := by rw [← text_map_erase u', hm, text_map_erase]
  rw [← htext]
  refine expand_bound envL fuel henv hwf 0 n hn u' hu' fun g t n' ⟨pc, hpcm, hj⟩ hg o o' ho ho' => ?_
  rw [hgo] at hg ho ho'
  obtain ⟨x, hx'⟩ := Option.isSome_iff_exists.mp hg
  refine hj R (Ev.text u) _ msg hf (postChecks_mem_none hpc pc hpcm) ?_ o o'
    (capsOf_go hu hx.stars hlt ho) (capsOf_go hu hx.stars hlt ho') ?_
  · rw [capsOf_go hu hx.stars hlt hx']; rfl
  · have := go_le _ u 0 o' ho'; simpa using this

/-! ## A capture that is the whole pattern -/

/-- A pattern `.tag 0 a` that matches `w` spans it: tag 0 opens at 0 and closes at `w`'s end. -/
theorem run_whole {a : Core} {T : Nat} (hst : (Core.tag 0 a).StarsUntagged) (hnd : (Core.tag 0 a).tagList.Nodup)
    (hlt : ∀ k ∈ (Core.tag 0 a).tagList, k < T) {w : List Char} {caps : Caps}
    (hrun : (Core.tag 0 a).auto.run T w = some caps) :
    caps.getD 0 none = some 0 ∧ caps.getD 1 none = some w.length := by
  obtain ⟨u, hu, rfl, rfl⟩ := run_reading _ hst T hnd hlt hrun
  have hT : 0 < T := hlt 0 List.mem_cons_self
  change Reads (.tag 0 (a.number 0).1) u at hu
  have h0 : 0 ∉ (a.number 0).1.tagList := by
    have : (a.number 0).1.tagList = a.tagList := by rw [← tagList_erase, number_erase, tagList_erase]
    rw [this]; exact (List.nodup_cons.mp hnd).1
  have hsta : (a.number 0).1.StarsUntagged := (erase_starsUntagged (number_erase a 0)).mpr hst
  cases hu with
  | @tag _ _ v hv =>
    have n1 : 1 ∉ Ev.tgs v := by simpa using (not_mem_tgs hv hsta h0).2
    refine ⟨?_, ?_⟩
    · rw [capsOf_getD (by omega)]; simp [Ev.offsets.go]
    · rw [capsOf_getD (by omega)]
      simp only [List.cons_append, Ev.offsets.go, Nat.mul_zero]
      rw [go_append, offsets_go_none v 0 1 n1, Option.none_or]
      simp [Ev.offsets.go]

/-- A later `len(x) <= n` that passes, with `x` bound now: `x` is a text (or bytes) of at most `n`. -/
theorem runConds_none_len (R : Rules) (hf : 3 ≤ R.fuel) : ∀ (cs : List CCond) (env : List (String × Val)),
    runConds R env cs = none → ∀ x n m, CCond.expr (lenCond x n) m ∈ cs → ∀ v, env.lookup x = some v →
      (∃ s, v = .text s ∧ s.length ≤ n) ∨ (∃ k, v = .bytes k ∧ k ≤ n)
  | [], _, _, _, _, _, hm, _, _ => by cases hm
  | .expr e m' :: rest, env, h, x, n, m, hm, v, hv => by
    simp only [runConds] at h
    split at h
    · next ht =>
      rcases List.mem_cons.mp hm with he | hm
      · cases he
        rcases eval_lenCond hf (Bool.and_eq_true_iff.mp ht).2 with ⟨s, hs, hsn⟩ | ⟨k, hk, hkn⟩
        · rw [hv] at hs; cases hs; exact .inl ⟨s, rfl, hsn⟩
        · rw [hv] at hk; cases hk; exact .inr ⟨k, rfl, hkn⟩
      · exact runConds_none_len R hf rest env h x n m hm v hv
    · cases h
  | .is c :: rest, env, h, x, n, m, hm, v, hv => by
    simp only [runConds] at h
    split at h
    · next env' he =>
      obtain ⟨s, caps, -, -, -, rfl⟩ := runIs_ok he
      rcases List.mem_cons.mp hm with he' | hm
      · cases he'
      · exact runConds_none_len R hf rest _ h x n m hm v (lookup_append_of_some hv)
    · cases h

/-! ## A clause -/

/-- The names of `env` are names of `ctx`. -/
def KeysSub (ctx : List (String × Var)) (env : List (String × Val)) : Prop :=
  ∀ x v, env.lookup x = some v → x ∈ ctx.map (·.1)

theorem keysSub_bindArgs {types : Types} {n : Nat} {tag : String} {subs : List Sub} {tys : List Ty}
    {bs : List (String × String)} (h : binderFits types (n + 1) (.mk tag subs) tys = .ok bs) (args : List Val) :
    KeysSub (ctx0 bs) (bindArgs subs args) := by
  intro x v hv
  obtain ⟨hlen, hn⟩ := binderFits_names h
  obtain ⟨j, hj, _⟩ := mem_bindArgs (mem_of_lookup hv)
  have hjl : j < tys.length := by have := (List.getElem?_eq_some_iff.mp hj).1; omega
  obtain ⟨t, _, _, hmem⟩ := hn j x tys[j] hj (List.getElem?_eq_getElem hjl)
  show x ∈ (ctx0 bs).map (·.1)
  simp only [ctx0, List.map_map]
  exact List.mem_map.mpr ⟨(x, t), hmem, rfl⟩

theorem minO_le {ℓ : Nat} : ∀ {A B : Option Nat} {N : Nat}, minO A B = some N →
    (∀ a, A = some a → ℓ ≤ a) → (∀ b, B = some b → ℓ ≤ b) → ℓ ≤ N
  | none, none, _, h, _, _ => by cases h
  | some a, none, N, h, hA, _ => by cases h; exact hA a rfl
  | none, some b, N, h, _, hB => by cases h; exact hB b rfl
  | some a, some b, N, h, hA, hB => by
    cases h; have := hA a rfl; have := hB b rfl; simp only [Nat.le_min]; omega

/--
**Length first changes no verdict of a clause**: if the clause's conditions
pass without length first, they pass with it. Step by step: an `s is p` that
matches and passes its checks has a text within its bound N, from the
pattern's bound (`expand_run_bound`) and from a whole-text `len(c) <= n`
(written later in the clause and passing; written earlier, `c` is not bound
yet and it failed).
-/
theorem condsLen (R : Rules) (hf : 3 ≤ R.fuel) (envL : Env) (henv : EnvOk envL) (fuel : Nat) (L : Prop)
    (c0 : List (String × Var)) (es : List Expr) :
    ∀ (conds : List Cond) (out : List CCond) (pre : List Cond) (env : List (String × Val)),
      es = condExprs (pre ++ conds) → Clause6 envL fuel es conds out →
      (∀ (i : Nat) cd, conds[i]? = some cd → Fact3 envL fuel L (ctxAt envL fuel c0 (pre ++ conds.take i)) cd) →
      KeysSub (ctxAt envL fuel c0 pre) env →
      (∀ x n m, (⟨.expr (lenCond x n), m⟩ : Cond) ∈ pre → ∃ v, env.lookup x = some v) →
      runConds R env (out.map CCond.noBound) = none → runConds R env out = none
  | [], out, _, _, _, h6, _, _, _, _ => by
    have : out = [] := List.eq_nil_of_length_eq_zero h6.1
    subst this; rfl
  | cd :: rest, out, pre, env, hes, h6, hf3, hK, hpast, hrun => by
    obtain ⟨hlen, hcomp⟩ := h6
    cases out with
    | nil => cases hlen
    | cons cc out' =>
      have hcd := hcomp 0 cd cc rfl rfl
      have h6' : Clause6 envL fuel es rest out' :=
        ⟨by simpa using hlen, fun i x y hx hy => hcomp (i + 1) x y (by simpa using hx) (by simpa using hy)⟩
      have hf0 := hf3 0 cd rfl
      simp only [List.take_zero, List.append_nil] at hf0
      have hf' : ∀ (i : Nat) cd', rest[i]? = some cd' →
          Fact3 envL fuel L (ctxAt envL fuel c0 ((pre ++ [cd]) ++ rest.take i)) cd' := by
        intro i cd' h'
        have := hf3 (i + 1) cd' (by simpa using h')
        simpa [List.take_succ_cons, List.append_assoc] using this
      have hes' : es = condExprs ((pre ++ [cd]) ++ rest) := by rw [hes]; simp
      have ih := condsLen R hf envL henv fuel L c0 es rest out' (pre ++ [cd])
      obtain ⟨body', msg'⟩ := cd
      cases body' with
      | expr e =>
        cases cc with
        | is _ => cases hcd
        | expr e' m =>
          cases hcd
          simp only [List.map_cons, CCond.noBound, runConds] at hrun ⊢
          split at hrun
          · next ht =>
            simp only [ht, ite_true]
            refine ih env hes' h6' hf' ?_ ?_ hrun
            · rw [ctxAt_snoc]; simpa [condCtx] using hK
            · intro x n m hm
              rcases List.mem_append.mp hm with hm | hm
              · exact hpast x n m hm
              · simp only [List.mem_singleton, Cond.mk.injEq, CondBody.expr.injEq] at hm
                obtain ⟨rfl, -⟩ := hm
                rcases eval_lenCond hf (Bool.and_eq_true_iff.mp ht).2 with ⟨s, hs, _⟩ | ⟨k, hk, _⟩
                · exact ⟨_, hs⟩
                · exact ⟨_, hk⟩
          · cases hrun
      | is x p =>
        cases cc with
        | expr _ _ => cases hcd
        | is c =>
          obtain ⟨harg, hchk, hcaps, hauto, htags, hbound⟩ := hcd
          obtain ⟨_, _, _, hfresh, hwf⟩ := hf0
          simp only [List.map_cons, CCond.noBound, runConds] at hrun ⊢
          split at hrun
          · next env' hrun1 =>
            have hok1 := hrun1
            obtain ⟨s, caps, hs, hm1, hpc, rfl⟩ := runIs_ok hrun1
            have hm1' : c.auto.run c.tags s.toList = some caps := hm1
            have hpc' : postChecks R s.toList caps c.msg c.checks = none := hpc
            have hs' : env.lookup c.arg = some (.text s) := hs
            have hlenOk : ∀ N, c.bound = some N → s.length ≤ N := by
              intro N hN
              rw [hbound] at hN
              rw [← String.length_toList]
              refine minO_le hN (fun a ha => ?_) (fun b hb => ?_)
              · exact expand_run_bound henv hwf hf (by rw [← hauto, ← htags]; exact hm1')
                  (by rw [← hchk]; exact hpc') a ha
              · cases p with
                | cap y q r =>
                  simp only [wholeBound] at hb
                  obtain ⟨e, he, hle⟩ := condsBound_some hb
                  have := lenBound_some hle; subst this
                  rw [hes'] at he
                  obtain ⟨cd', hcd', hce⟩ := List.mem_filterMap.mp he
                  have hcb : cd'.body = .expr (lenCond y b) := by
                    revert hce; cases cd'.body <;> simp
                  have hcaps0 : (expand envL fuel 0 (.cap y q r)).caps =
                      ⟨y, 0, r.isSome⟩ :: (expand envL fuel 1 q).caps := by
                    rcases r with _ | ⟨lo, hi⟩ <;> rw [expand]
                  have hy : y ∈ (expand envL fuel 0 (.cap y q r)).caps.map (·.name) := by rw [hcaps0]; simp
                  have hyenv : env.lookup y = none := by
                    cases hl : env.lookup y with
                    | none => rfl
                    | some v => exact absurd (hK y v hl) (hfresh y hy)
                  rcases List.mem_append.mp hcd' with hcd' | hcd'
                  · rcases List.mem_append.mp hcd' with hcd' | hcd'
                    · obtain ⟨v, hv⟩ := hpast y b cd'.msg (by
                        obtain ⟨b', m'⟩ := cd'; simp only at hcb; subst hcb; exact hcd')
                      rw [hyenv] at hv; cases hv
                    · simp only [List.mem_singleton] at hcd'; subst hcd'; simp at hcb
                  · obtain ⟨j, hj⟩ := List.mem_iff_getElem?.mp hcd'
                    have hjl : j < out'.length := by
                      rw [h6'.1]; exact (List.getElem?_eq_some_iff.mp hj).1
                    have hca := h6'.2 j cd' out'[j] hj (List.getElem?_eq_getElem hjl)
                    obtain ⟨m'', hcc⟩ : ∃ m'', out'[j] = .expr (lenCond y b) m'' := by
                      obtain ⟨b'', msg''⟩ := cd'
                      simp only at hcb; subst hcb
                      revert hca
                      cases out'[j] with
                      | is _ => simp [CompiledAs]
                      | expr e'' m'' => intro hca; cases hca; exact ⟨m'', rfl⟩
                    have hmem : CCond.expr (lenCond y b) m'' ∈ out'.map CCond.noBound :=
                      List.mem_map.mpr ⟨_, List.getElem_mem hjl, by rw [hcc]; rfl⟩
                    have hlook : (env ++ c.caps.map fun ci => (ci.name, capVal s.toList caps ci)).lookup y =
                        some (capVal s.toList caps ⟨y, 0, r.isSome⟩) := by
                      rw [lookup_append_of_none hyenv, hcaps, hcaps0]; simp
                    have hx := (expand_ok envL fuel henv hwf).2 0
                    have hcore : (expand envL fuel 0 (.cap y q r)).core = .tag 0 (expand envL fuel 1 q).core := by
                      rcases r with _ | ⟨lo, hi⟩ <;> rw [expand]
                    have hw := run_whole (a := (expand envL fuel 1 q).core) (T := c.tags) (by rw [← hcore]; exact hx.stars)
                      (by rw [← hcore]; exact hx.nodup)
                      (by rw [← hcore, htags]; exact fun k hk => (hx.range k hk).2)
                      (by rw [← hcore, ← hauto]; exact hm1')
                    rcases runConds_none_len R hf _ _ hrun y b m'' hmem _ hlook with ⟨s', hs'', hs'n⟩ | ⟨k, hk, _⟩
                    · simp only [capVal, Nat.mul_zero, Nat.zero_add, hw.1, hw.2] at hs''
                      cases hr : r.isSome
                      · simp only [hr, Bool.false_eq_true, ite_false, Val.text.injEq] at hs''
                        subst hs''
                        rw [String.length_toList]; simpa using hs'n
                      · simp [hr] at hs''
                    · simp only [capVal, Nat.mul_zero, Nat.zero_add, hw.1, hw.2] at hk
                      cases hr : r.isSome <;> simp [hr] at hk
                | _ => simp [wholeBound] at hb
            rw [runIs_of_noBound hok1 fun s0 N hs0 hN => by
              rw [hs'] at hs0; cases hs0; exact hlenOk N hN]
            refine ih _ hes' h6' hf' ?_ ?_ hrun
            · intro z v hz
              rw [ctxAt_snoc, List.map_append]
              cases hl : env.lookup z with
              | some v0 => exact List.mem_append_left _ (hK z v0 hl)
              | none =>
                rw [lookup_append_of_none hl] at hz
                have : z ∈ (c.caps.map fun ci => (ci.name, capVal s.toList caps ci)).map (·.1) := mem_keys_of_lookup hz
                refine List.mem_append_right _ ?_
                simp only [condCtx, isCtx, capCtx, List.map_map]
                rw [← hcaps]
                simpa [List.map_map, Function.comp_def] using this
            · intro z n m hm
              rcases List.mem_append.mp hm with hm | hm
              · obtain ⟨v, hv⟩ := hpast z n m hm
                exact ⟨v, lookup_append_of_some hv⟩
              · simp at hm
          · cases hrun

/-! ## End to end -/

theorem find?_noBounds (R : Rules) (type : String) :
    R.noBounds.types.find? (·.name == type) = (R.types.find? (·.name == type)).map CType.noBounds := by
  simp only [Rules.noBounds, List.find?_map]; rfl

theorem cases_noBounds (t : CType) (type : String) :
    t.noBounds.cases.find? (·.1.tag == type) =
      (t.cases.find? (·.1.tag == type)).map fun bc => (bc.1, bc.2.map CCond.noBound) := by
  simp only [CType.noBounds, List.find?_map]; rfl

/--
**Length first is sound.** For a rule author: in every rule that loads,
rejecting a text longer than an `is`'s bound N before matching it, as
rules.md §9.2 says, gives the verdict matching it and then checking gives
(`Rules.noBounds`, every bound taken out): `checkCase` accepts a value
exactly when it accepts it without length first. Only the message of a
rejection may differ ("longer than N characters"). Both sources of N are
covered: the pattern's bound (its longest text, or less by a named pattern's
own `len(c) <= n`), and a whole-text `len(c) <= n` condition of the clause.
-/
theorem load_lengthFirst {input : Text} {R : Rules} (h : load input = .ok R) (type : String) (args : List Val) :
    (checkCase R type args).isNone = (checkCase R.noBounds type args).isNone := by
  -- What loading established of every case clause
  have key : ∀ t ∈ R.types, ∀ b out, (b, out) ∈ t.cases → 3 ≤ R.fuel ∧
      (runConds R (bindArgs b.subs args) (out.map CCond.noBound) = none →
        runConds R (bindArgs b.subs args) out = none) := by
    unfold load at h
    obtain ⟨ds, _, h⟩ := bind_ok h
    obtain ⟨_, hlits, h⟩ := bind_ok h
    obtain ⟨⟨env, ts⟩, hdefs, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h
    cases h
    intro t ht b out hbo
    refine ⟨by simp only; omega, ?_⟩
    rcases loadDefs_fits _ _ ds [] [] [] [] 0 env ts ⟨List.nodup_nil, fun _ h => (by cases h)⟩
        (fun _ _ h => (by cases h)) (fun _ _ h => (by cases h)) (fun _ _ _ h => (by cases h)) (checkTexts_ok hlits)
        hdefs t ht with
      ht' | ⟨envT, more, rfl, hok⟩
    · cases ht'
    · obtain ⟨types, cs, L, conds, bs, tys, _, hbf, _, hlen, hcomp, hfacts⟩ := hok.loaded (b, out) hbo
      obtain ⟨tag, subs⟩ := b
      exact condsLen _ (by simp only; omega) envT hok.env _ L (ctx0 bs) (condExprs conds) conds out [] _
        (by simp) ⟨hlen, hcomp⟩ (fun i cd hcd => by simpa using (hfacts i cd hcd).1)
        (by simp only [ctxAt, List.flatMap_nil, List.append_nil]; exact keysSub_bindArgs hbf args) (fun _ _ _ h => (by cases h))
  unfold checkCase
  rw [find?_noBounds]
  cases hfind : R.types.find? (·.name == type) with
  | none => rfl
  | some t =>
    have hmem := List.mem_of_find?_eq_some hfind
    have hcl : (checkCase.clauses R type args t).isNone = (checkCase.clauses R.noBounds type args t.noBounds).isNone := by
      unfold checkCase.clauses
      rw [cases_noBounds]
      cases hc : t.cases.find? (·.1.tag == type) with
      | none => rfl
      | some bc =>
        obtain ⟨b, out⟩ := bc
        simp only [Option.map_some, runConds_noBounds]
        obtain ⟨_, hk⟩ := key t hmem b out (List.mem_of_find?_eq_some hc)
        cases h1 : runConds R (bindArgs b.subs args) out with
        | none => rw [runConds_noBound_of R _ out h1]
        | some m =>
          cases h2 : runConds R (bindArgs b.subs args) (out.map CCond.noBound) with
          | none => rw [hk h2] at h1; cases h1
          | some _ => rfl
    simp only [Option.map_some]
    show (match t.tagRule with
        | some c => if !args.isEmpty then some (c.msg.getD noMatch)
          else match runTag R c type with
            | some m => some m
            | none => checkCase.clauses R type args t
        | none => checkCase.clauses R type args t).isNone =
      (match t.tagRule with
        | some c => if !args.isEmpty then some (c.msg.getD noMatch)
          else match runTag R.noBounds c type with
            | some m => some m
            | none => checkCase.clauses R.noBounds type args t.noBounds
        | none => checkCase.clauses R.noBounds type args t.noBounds).isNone
    simp only [runTag_noBounds]
    cases t.tagRule with
    | none => exact hcl
    | some c =>
      simp only
      split
      · rfl
      · cases runTag R c type with
        | some _ => rfl
        | none => exact hcl

end Haus.RuleLang
