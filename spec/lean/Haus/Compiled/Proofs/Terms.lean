import Haus.Compiled.Proofs.Sizing

/-!
# Terms and instances (core §14, "Instances")

What holds while the instances are made (`TSt.Ok`, and `Cur` within one of
them): a term stands at a place that is no parameter, and has as many
`Secret`s around it as its key says, so a term that is found again has the
right number; what a name stands for in an instance has the terms of its
arguments there; and an instance's arguments are terms made before it.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

/-! ## `Secret`s -/

/-- The `Secret`s directly around a place, as `follow` found them for its node (`S`) and for the argument they lead to. -/
def secOf (S : Array Follow) (st : TSt) (p : Pos) : Nat :=
  (S[p.node]!).secrets + match (S[p.node]!).param with
    | some q => (st.terms[(st.insts[p.inst]!).args[q]!]!).secrets
    | none => 0

/-- Those a term of this key has: its key is what it is made of. -/
def keySecrets (R : Resolved) (S : Array Follow) (st : TSt) : TermKey → Nat
  | .wrap .secret a => (st.terms[a]!).secrets + 1
  | .inst k => secOf S st ⟨(R.defs[(st.insts[k]!).d]!).root, k⟩
  | _ => 0

/-- The node `v` is of the kind that the key says. -/
def Fits (R : Resolved) : TermKey → Nat → Prop
  | .prim p, v => R.nodes[v]! = .prim p
  | .wrap w _, v => ∃ a, R.nodes[v]! = .wrap w a
  | .result _ _, v => ∃ e a, R.nodes[v]! = .result e a
  | .inst _, v => ∃ e args, R.nodes[v]! = .named e args
  | .inline u _, v => v = u ∧ ((∃ c ms, R.nodes[v]! = .record c ms) ∨ ∃ c ms, R.nodes[v]! = .variant c ms)

theorem Fits.no_param {R : Resolved} {key : TermKey} {v q : Nat} (h : Fits R key v) : R.nodes[v]! ≠ .param q := by
  intro hn
  cases key <;> simp only [Fits, hn] at h <;> simp at h

/-- A place that is there. -/
def Valid (R : Resolved) (st : TSt) (p : Pos) : Prop := p.inst < st.insts.size ∧ (R.defs[(st.insts[p.inst]!).d]!).Has p.node

/-- `st'` has all that `st` has, and more. -/
structure Grows (st st' : TSt) : Prop where
  insts : st.insts.size ≤ st'.insts.size
  inst : ∀ i, i < st.insts.size → st'.insts[i]! = st.insts[i]!
  terms : st.terms.size ≤ st'.terms.size
  term : ∀ t, t < st.terms.size → st'.terms[t]! = st.terms[t]!
  map : ∀ (key : TermKey) (t : Nat), st.termMap[key]? = some t → st'.termMap[key]? = some t

theorem Grows.refl (st : TSt) : Grows st st := ⟨Nat.le_refl _, fun _ _ => rfl, Nat.le_refl _, fun _ _ => rfl, fun _ _ h => h⟩

theorem Grows.trans {a b c : TSt} (h : Grows a b) (h' : Grows b c) : Grows a c :=
  ⟨Nat.le_trans h.insts h'.insts, fun i hi => (h'.inst i (Nat.lt_of_lt_of_le hi h.insts)).trans (h.inst i hi),
    Nat.le_trans h.terms h'.terms, fun t ht => (h'.term t (Nat.lt_of_lt_of_le ht h.terms)).trans (h.term t ht), fun key t hk => h'.map key t (h.map key t hk)⟩

/-- An instance: a definition with as many arguments as it takes, all of them terms that were there before it. -/
structure InstOk (R : Resolved) (st : TSt) (i : Nat) : Prop where
  d : (st.insts[i]!).d < R.defs.size
  arity : (st.insts[i]!).args.size = (R.defs[(st.insts[i]!).d]!).arity
  args : ∀ a ∈ (st.insts[i]!).args, a < st.terms.size
  old : ∀ a ∈ (st.insts[i]!).args, ∀ k, st.termMap[TermKey.inst k]? = some a → k < i

structure TermOk (R : Resolved) (S : Array Follow) (st : TSt) (t : Nat) : Prop where
  valid : Valid R st (st.terms[t]!).pos
  secrets : (st.terms[t]!).secrets = secOf S st (st.terms[t]!).pos
  most : (st.terms[t]!).secrets ≤ maxSecrets
  key : ∃ key, st.termMap[key]? = some t ∧ Fits R key (st.terms[t]!).pos.node

structure MapOk (R : Resolved) (S : Array Follow) (st : TSt) (key : TermKey) (t : Nat) : Prop where
  lt : t < st.terms.size
  inst : ∀ k, key = .inst k → k < st.insts.size
  wrap : ∀ w a, key = .wrap w a → a < st.terms.size
  secrets : (st.terms[t]!).secrets = keySecrets R S st key
  fits : Fits R key (st.terms[t]!).pos.node

/-- `t` is the term of the node `a` in the instance `i`, whose names stand for `refs`. -/
structure TermAt (R : Resolved) (S : Array Follow) (st : TSt) (i : Nat) (refs : Array Nat) (a t : Nat) : Prop where
  lt : t < st.terms.size
  secrets : (st.terms[t]!).secrets = secOf S st ⟨a, i⟩
  same : (∃ q, R.nodes[a]! = .param q ∧ t = (st.insts[i]!).args[q]!) ∨
    ∃ key, st.termMap[key]? = some t ∧ Fits R key a ∧ ∀ k, key = .inst k → refs[a - (R.defs[(st.insts[i]!).d]!).base]! = k + 1

/-- Each name among the nodes of the instance `i` before `w` stands for an instance of its definition, with the terms of its arguments. -/
def RefsOk (R : Resolved) (S : Array Follow) (st : TSt) (i w : Nat) (refs : Array Nat) : Prop :=
  ∀ u, (R.defs[(st.insts[i]!).d]!).Has u → u < w → ∀ e args, R.nodes[u]! = .named e args →
    ∃ k, refs[u - (R.defs[(st.insts[i]!).d]!).base]! = k + 1 ∧ k < st.insts.size ∧ (st.insts[k]!).d = e ∧ (st.insts[k]!).args.size = args.size ∧
      ∀ j, j < args.size → TermAt R S st i refs args[j]! (st.insts[k]!).args[j]!

/-- What holds when the first `n` instances are made. -/
structure TSt.Ok (R : Resolved) (S : Array Follow) (n : Nat) (st : TSt) : Prop where
  insts : ∀ i, i < st.insts.size → InstOk R st i
  terms : ∀ t, t < st.terms.size → TermOk R S st t
  map : ∀ (key : TermKey) (t : Nat), st.termMap[key]? = some t → MapOk R S st key t
  instMap : ∀ (d : Nat) (args : Array Nat) (i : Nat), st.instMap[(d, args)]? = some i → i < st.insts.size ∧ (st.insts[i]!).d = d ∧ (st.insts[i]!).args = args
  done : ∀ i, i < n → ∀ w, RefsOk R S st i w (st.insts[i]!).refs
  secrets : ∀ i, i < n → ∀ u, (R.defs[(st.insts[i]!).d]!).Has u → secOf S st ⟨u, i⟩ ≤ maxSecrets
  /-- A term that is a name stands for the instance of its key. -/
  names : ∀ (k t : Nat), st.termMap[TermKey.inst k]? = some t → (st.terms[t]!).pos.inst < n →
    ((st.insts[(st.terms[t]!).pos.inst]!).refs)[(st.terms[t]!).pos.node - (R.defs[(st.insts[(st.terms[t]!).pos.inst]!).d]!).base]! = k + 1

/-- What holds while the instance `i` is made: `terms` are those of its nodes before `v`, `refs` what the names among those before `w` stand for. -/
structure Cur (R : Resolved) (S : Array Follow) (inArg : Array Bool) (i v w : Nat) (terms refs : Array Nat) (st : TSt) : Prop where
  lt : i < st.insts.size
  ok : st.Ok R S i
  refsSize : refs.size = w - (R.defs[(st.insts[i]!).d]!).base
  termsSize : terms.size = v - (R.defs[(st.insts[i]!).d]!).base
  part : ∀ u, (R.defs[(st.insts[i]!).d]!).Has u → u < v → (inArg[u]! = true ∨ ∃ q, R.nodes[u]! = .param q) → TermAt R S st i refs u terms[u - (R.defs[(st.insts[i]!).d]!).base]!
  names : RefsOk R S st i w refs
  secrets : ∀ u, (R.defs[(st.insts[i]!).d]!).Has u → u < v → secOf S st ⟨u, i⟩ ≤ maxSecrets
  here : ∀ t, t < st.terms.size → (st.terms[t]!).pos.inst ≤ i ∧ ((st.terms[t]!).pos.inst = i → (st.terms[t]!).pos.node < w ∧
    ∀ k, st.termMap[TermKey.inst k]? = some t → refs[(st.terms[t]!).pos.node - (R.defs[(st.insts[i]!).d]!).base]! = k + 1)

/-! ## Nothing of it changes as more is made -/

/-- The parameter that a node leads to is one of its definition. -/
theorem followed_param {R : Resolved} (hR : R.Good) {thru : Bool} {v : Nat} {f : Follow} (h : Followed R thru v f) :
    ∀ {k q : Nat}, k < R.defs.size → R.defs[k]!.Has v → f.param = some q → q < R.defs[k]!.arity := by
  induction h with
  | param hn => intro k q hk hv hf; cases hf; exact (hR.node hk hv).param _ hn
  | ends hn _ hp => intro k q hk hv hf; rw [hp] at hf; cases hf
  | @arg v d i args f g hn _ hp _ ih1 ih2 =>
    intro k q hk hv hf
    have h1 := (hR.node hk hv).named _ _ hn
    have h2 := (hR.upto.defs d h1.1).root
    -- The argument is one that is there.
    by_cases hi : i < args.size
    · refine ih2 hk (hR.part hk hv ?_).1 hf
      rw [hn]
      simp only [Node.parts]
      rw [getElem!_pos args i hi]; simp
    · exact absurd (ih1 h1.1 h2 hp) (by rw [← h1.2]; exact hi)
  | secret _ hn _ ih => intro k q hk hv hf; exact ih hk (hR.part hk hv (by rw [hn]; simp [Node.parts])).1 hf
  | here _ _ _ => intro k q hk hv hf; cases hf

/-- What the proofs below know of the nodes and of `S`. -/
structure Known2 (R : Resolved) (S : Array Follow) : Prop where
  good : R.Good
  followed : ∀ v, v < R.nodes.size → Followed R true v S[v]!

theorem Known2.param {R : Resolved} {S : Array Follow} (h : Known2 R S) {k v q : Nat} (hk : k < R.defs.size) (hv : R.defs[k]!.Has v) (hq : (S[v]!).param = some q) : q < R.defs[k]!.arity :=
  followed_param h.good (h.followed v (h.good.inside hk hv)) hk hv hq

theorem mem_args {args : Array Nat} {q : Nat} (h : q < args.size) : args[q]! ∈ args := by rw [getElem!_pos args q h]; exact Array.getElem_mem h

variable {R : Resolved} {S : Array Follow} {st st' : TSt}

theorem secOf_grows (hK : Known2 R S) (h : Grows st st') {p : Pos} (hp : Valid R st p) (hi : InstOk R st p.inst) : secOf S st' p = secOf S st p := by
  unfold secOf
  rw [h.inst _ hp.1]
  split
  · next q hq =>
    have := hK.param hi.d hp.2 hq
    rw [h.term _ (hi.args _ (mem_args (by rw [hi.arity]; exact this)))]
  · rfl

theorem Valid.grows (h : Grows st st') {p : Pos} (hp : Valid R st p) : Valid R st' p := by
  unfold Valid at *
  rw [h.inst _ hp.1]; exact ⟨Nat.lt_of_lt_of_le hp.1 h.insts, hp.2⟩

theorem keySecrets_grows (hK : Known2 R S) (h : Grows st st') {key : TermKey} (h1 : ∀ k, key = .inst k → k < st.insts.size ∧ InstOk R st k) (h2 : ∀ w a, key = .wrap w a → a < st.terms.size) :
    keySecrets R S st' key = keySecrets R S st key := by
  cases key with
  | wrap w a =>
    cases w <;> simp only [keySecrets]
    rw [h.term a (h2 _ _ rfl)]
  | inst k =>
    obtain ⟨h3, h4⟩ := h1 k rfl
    simp only [keySecrets]
    rw [h.inst k h3]
    exact secOf_grows hK h ⟨h3, hK.good.root h4.d⟩ h4
  | _ => rfl

theorem TermAt.grows (hK : Known2 R S) (h : Grows st st') {i a t : Nat} {refs refs' : Array Nat} (hi : InstOk R st i) (hv : Valid R st ⟨a, i⟩)
    (hr : refs'[a - (R.defs[(st.insts[i]!).d]!).base]! = refs[a - (R.defs[(st.insts[i]!).d]!).base]!) (ht : TermAt R S st i refs a t) : TermAt R S st' i refs' a t := by
  refine ⟨Nat.lt_of_lt_of_le ht.lt h.terms, by rw [h.term t ht.lt, secOf_grows hK h hv hi]; exact ht.secrets, ?_⟩
  rw [h.inst i hv.1]
  refine ht.same.imp id fun ⟨key, h1, h2, h3⟩ => ⟨key, h.map key t h1, h2, fun k hk => by rw [hr]; exact h3 k hk⟩

theorem RefsOk.grows (hK : Known2 R S) (h : Grows st st') {i w : Nat} {refs refs' : Array Nat} (hi : InstOk R st i) (hlt : i < st.insts.size)
    (hr : ∀ j, j < w - (R.defs[(st.insts[i]!).d]!).base → refs'[j]! = refs[j]!) (ht : RefsOk R S st i w refs) : RefsOk R S st' i w refs' := by
  unfold RefsOk at *
  rw [h.inst i hlt]
  intro u hu huw e args hn
  obtain ⟨k, k1, k2, k3, k4, k5⟩ := ht u hu huw e args hn
  refine ⟨k, by rw [hr _ (by have := hu.1; omega)]; exact k1, Nat.lt_of_lt_of_le k2 h.insts, by rw [h.inst k k2]; exact k3, by rw [h.inst k k2]; exact k4, fun j hj => ?_⟩
  rw [h.inst k k2]
  have hp := hK.good.part hi.d hu (a := args[j]!) (by rw [hn]; simpa [Node.parts] using mem_args hj)
  exact (k5 j hj).grows hK h hi ⟨hlt, hp.1⟩ (hr _ (by have := hp.1.1; have := hp.2; omega))

/-- What the instances made before keep. -/
theorem done_grows (hK : Known2 R S) (h : Grows st st') {n : Nat} (hn : n ≤ st.insts.size) (ho : st.Ok R S n) :
    (∀ i, i < n → ∀ w, RefsOk R S st' i w (st'.insts[i]!).refs) ∧ (∀ i, i < n → ∀ u, (R.defs[(st'.insts[i]!).d]!).Has u → secOf S st' ⟨u, i⟩ ≤ maxSecrets) := by
  refine ⟨fun i hi w => ?_, fun i hi u hu => ?_⟩
  · have hi' : i < st.insts.size := by omega
    rw [h.inst i hi']
    exact (ho.done i hi w).grows hK h (ho.insts i hi') hi' fun _ _ => rfl
  · have hi' : i < st.insts.size := by omega
    rw [h.inst i hi'] at hu
    rw [secOf_grows hK h ⟨hi', hu⟩ (ho.insts i hi')]; exact ho.secrets i hi u hu

theorem TermOk.grows (hK : Known2 R S) (h : Grows st st') {t : Nat} (ht : t < st.terms.size) (hi : ∀ i, i < st.insts.size → InstOk R st i) (ho : TermOk R S st t) : TermOk R S st' t := by
  obtain ⟨h1, h2, h3, key, h4, h5⟩ := ho
  refine ⟨by rw [h.term t ht]; exact h1.grows h, by rw [h.term t ht, secOf_grows hK h h1 (hi _ h1.1)]; exact h2, by rw [h.term t ht]; exact h3, key, h.map _ _ h4, by rw [h.term t ht]; exact h5⟩

theorem MapOk.grows (hK : Known2 R S) (h : Grows st st') {key : TermKey} {t : Nat} (hi : ∀ i, i < st.insts.size → InstOk R st i) (ho : MapOk R S st key t) : MapOk R S st' key t :=
  ⟨Nat.lt_of_lt_of_le ho.lt h.terms, fun k hk => Nat.lt_of_lt_of_le (ho.inst k hk) h.insts, fun w a hk => Nat.lt_of_lt_of_le (ho.wrap w a hk) h.terms, by
    rw [h.term t ho.lt, keySecrets_grows hK h (fun k hk => ⟨ho.inst k hk, hi k (ho.inst k hk)⟩) ho.wrap]; exact ho.secrets, by rw [h.term t ho.lt]; exact ho.fits⟩

/-! ## An instance more -/

def pushInst (st : TSt) (d : Nat) (args : Array Nat) : TSt :=
  { st with insts := st.insts.push { d, args }, instMap := st.instMap.insert (d, args) st.insts.size }

theorem pushInst_grows (st : TSt) (d : Nat) (args : Array Nat) : Grows st (pushInst st d args) :=
  ⟨by simp [pushInst], fun i hi => push_lt hi, Nat.le_refl _, fun _ _ => rfl, fun _ _ h => h⟩

theorem InstOk.grows (h : Grows st st') (hnew : ∀ (k t : Nat), st'.termMap[TermKey.inst k]? = some t → t < st.terms.size → st.termMap[TermKey.inst k]? = some t) {i : Nat} (hlt : i < st.insts.size)
    (ho : InstOk R st i) : InstOk R st' i := by
  refine ⟨?_, ?_, ?_, ?_⟩ <;> rw [h.inst i hlt]
  · exact ho.d
  · exact ho.arity
  · exact fun a ha => Nat.lt_of_lt_of_le (ho.args a ha) h.terms
  · exact fun a ha k hk => ho.old a ha k (hnew k a hk (ho.args a ha))

theorem TSt.Ok.pushInst (hK : Known2 R S) {n : Nat} (hn : n ≤ st.insts.size) (ho : st.Ok R S n) {d : Nat} {args : Array Nat} (hd : d < R.defs.size) (ha : args.size = R.defs[d]!.arity)
    (hargs : ∀ a ∈ args, a < st.terms.size) : (pushInst st d args).Ok R S n := by
  have h := pushInst_grows st d args
  have hnew : (Compiled.pushInst st d args).insts[st.insts.size]! = { d, args } := push_size
  obtain ⟨d1, d2⟩ := done_grows hK h hn ho
  refine ⟨fun i hi => ?_, fun t ht => (ho.terms t ht).grows hK h ht ho.insts, fun key t hk => (ho.map key t hk).grows hK h ho.insts, fun d' args' i hi => ?_, d1, d2, fun k t hk hp => ?_⟩
  · by_cases hi' : i < st.insts.size
    · exact (ho.insts i hi').grows h (fun _ _ h _ => h) hi'
    · have : i = st.insts.size := by simp [Compiled.pushInst] at hi; omega
      subst this
      refine ⟨by rw [hnew]; exact hd, by rw [hnew]; exact ha, by rw [hnew]; exact hargs, ?_⟩
      intro a _ k hk
      exact (ho.map _ _ hk).inst k rfl
  · simp only [Compiled.pushInst] at hi
    rw [Std.HashMap.getElem?_insert] at hi
    split at hi
    · next he =>
      have he := beq_iff_eq.mp he
      cases hi; cases he
      exact ⟨by simp [Compiled.pushInst], by rw [hnew], by rw [hnew]⟩
    · obtain ⟨h1, h2, h3⟩ := ho.instMap d' args' i hi
      rw [h.inst i h1]; exact ⟨Nat.lt_of_lt_of_le h1 h.insts, h2, h3⟩
  · have := ho.names k t hk hp
    rw [h.inst _ (Nat.lt_of_lt_of_le hp hn)]; exact this

/-! ## A term more -/

def pushTerm (st : TSt) (key : TermKey) (pos : Pos) (secrets : Nat) : TSt :=
  { st with terms := st.terms.push { pos, secrets }, termMap := st.termMap.insert key st.terms.size }

theorem pushTerm_grows {key : TermKey} (h : st.termMap[key]? = none) (pos : Pos) (secrets : Nat) : Grows st (pushTerm st key pos secrets) := by
  refine ⟨Nat.le_refl _, fun _ _ => rfl, by simp [pushTerm], fun t ht => push_lt ht, fun key' t hk => ?_⟩
  simp only [pushTerm]
  rw [Std.HashMap.getElem?_insert]
  split
  · next he => have := beq_iff_eq.mp he; subst this; rw [h] at hk; cases hk
  · exact hk

theorem pushTerm_map {key key' : TermKey} {pos : Pos} {secrets t : Nat} (hk : (pushTerm st key pos secrets).termMap[key']? = some t) :
    (key' = key ∧ t = st.terms.size) ∨ st.termMap[key']? = some t := by
  simp only [pushTerm] at hk
  rw [Std.HashMap.getElem?_insert] at hk
  split at hk
  · next he => have := beq_iff_eq.mp he; cases hk; exact .inl ⟨this.symm, rfl⟩
  · exact .inr hk

theorem TSt.Ok.pushTerm (hK : Known2 R S) {n : Nat} (hn : n ≤ st.insts.size) (ho : st.Ok R S n) {key : TermKey} (h0 : st.termMap[key]? = none) {pos : Pos} {secrets : Nat}
    (hp : Valid R st pos) (hpn : pos.inst = n) (hs : secrets = secOf S st pos) (hm : secrets ≤ maxSecrets) (hf : Fits R key pos.node) (hk : secrets = keySecrets R S st key)
    (h1 : ∀ k, key = .inst k → k < st.insts.size) (h2 : ∀ w a, key = .wrap w a → a < st.terms.size) : (pushTerm st key pos secrets).Ok R S n := by
  have h := pushTerm_grows h0 pos secrets
  have hnew : (Compiled.pushTerm st key pos secrets).terms[st.terms.size]! = { pos, secrets } := push_size
  have hmap : (Compiled.pushTerm st key pos secrets).termMap[key]? = some st.terms.size := by simp [Compiled.pushTerm]
  have hold : ∀ (key' : TermKey) t, (Compiled.pushTerm st key pos secrets).termMap[key']? = some t → t < st.terms.size → st.termMap[key']? = some t := fun key' t hk ht => by
    rcases pushTerm_map hk with ⟨_, rfl⟩ | hk
    · omega
    · exact hk
  obtain ⟨d1, d2⟩ := done_grows hK h hn ho
  refine ⟨fun i hi => (ho.insts i hi).grows h (fun k t => hold _ t) hi, fun t ht => ?_, fun key' t hk' => ?_, ho.instMap, d1, d2, fun k t hk' hp' => ?_⟩
  · by_cases ht' : t < st.terms.size
    · exact (ho.terms t ht').grows hK h ht' ho.insts
    · have : t = st.terms.size := by simp [Compiled.pushTerm] at ht; omega
      subst this
      refine ⟨by rw [hnew]; exact hp.grows h, by rw [hnew, secOf_grows hK h hp (ho.insts _ hp.1)]; exact hs, by rw [hnew]; exact hm, key, hmap, by rw [hnew]; exact hf⟩
  · rcases pushTerm_map hk' with ⟨rfl, rfl⟩ | hk'
    · refine ⟨by simp [Compiled.pushTerm], h1, fun w a he => Nat.lt_of_lt_of_le (h2 w a he) h.terms, ?_, by rw [hnew]; exact hf⟩
      rw [hnew, keySecrets_grows hK h (fun k hk => ⟨h1 k hk, ho.insts k (h1 k hk)⟩) h2]; exact hk
    · exact (ho.map key' t hk').grows hK h ho.insts
  · rcases pushTerm_map hk' with ⟨_, rfl⟩ | hk''
    · rw [hnew] at hp'; simp only at hp'; omega
    · have ht := (ho.map _ t hk'').lt
      rw [h.term t ht] at hp' ⊢
      exact ho.names k t hk'' hp'

end Haus.Compiled
