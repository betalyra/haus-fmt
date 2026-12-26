import Haus.Compiled.Proofs.Terms

/-!
# Making the instances (core §14, "Instances")

`expand_runs`: the names of one instance are made, with steps in proportion
to its nodes, each instance that they need charged for before it is there;
`TSt.Ok` holds for one instance more.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

variable {R : Resolved} {S : Array Follow}

/-! ## `Secret`s of a name, and of a wrapped type -/

theorem sat_le {n m : Nat} (h : sat n + m ≤ maxSecrets) : sat n = n := by unfold sat maxSecrets at *; omega

/-- `follow` gives one answer for a node. -/
theorem Followed.unique {u : Nat} {f g : Follow} (h : Followed R true u f) : Followed R true u g → f = g := by
  induction h generalizing g with
  | param hn => intro h'; cases h' <;> simp_all
  | ends hn h1 hp ih =>
    intro h'
    cases h' with
    | ends hn' h1' hp' => rw [hn] at hn'; cases hn'; exact ih h1'
    | arg hn' h1' hp' h2' => rw [hn] at hn'; cases hn'; have := ih h1'; subst this; rw [hp] at hp'; cases hp'
    | param hn' => rw [hn] at hn'; cases hn'
    | secret _ hn' => rw [hn] at hn'; cases hn'
    | here _ h2 _ => exact absurd hn (h2 _ _)
  | arg hn h1 hp h2 ih1 ih2 =>
    intro h'
    cases h' with
    | ends hn' h1' hp' => rw [hn] at hn'; cases hn'; have := ih1 h1'; subst this; rw [hp] at hp'; cases hp'
    | arg hn' h1' hp' h2' =>
      rw [hn] at hn'; cases hn'; have := ih1 h1'; subst this; rw [hp] at hp'; cases hp'
      have := ih2 h2'; subst this; rfl
    | param hn' => rw [hn] at hn'; cases hn'
    | secret _ hn' => rw [hn] at hn'; cases hn'
    | here _ h2 _ => exact absurd hn (h2 _ _)
  | secret ht hn h1 ih =>
    intro h'
    cases h' with
    | secret _ hn' h1' => rw [hn] at hn'; cases hn'; have := ih h1'; subst this; rfl
    | param hn' => rw [hn] at hn'; cases hn'
    | ends hn' => rw [hn] at hn'; cases hn'
    | arg hn' => rw [hn] at hn'; cases hn'
    | here _ _ h3 => exact absurd hn (h3 rfl _)
  | here h1 h2 h3 =>
    intro h'
    cases h' with
    | param hn' => exact absurd hn' (h1 _)
    | ends hn' => exact absurd hn' (h2 _ _)
    | arg hn' => exact absurd hn' (h2 _ _)
    | secret _ hn' => exact absurd hn' (h3 rfl _)
    | here => rfl

/-- A name has the `Secret`s of the type of its instance. -/
theorem sec_named (hK : Known2 R S) {st : TSt} {i v e k : Nat} {args : Array Nat} (hi : InstOk R st i) (hv : Valid R st ⟨v, i⟩) (hn : R.nodes[v]! = .named e args) (hm : secOf S st ⟨v, i⟩ ≤ maxSecrets)
    (hd : (st.insts[k]!).d = e) (ha : ∀ j, j < args.size → (st.terms[(st.insts[k]!).args[j]!]!).secrets = secOf S st ⟨args[j]!, i⟩) :
    secOf S st ⟨(R.defs[(st.insts[k]!).d]!).root, k⟩ = secOf S st ⟨v, i⟩ := by
  have hf := hK.followed v (hK.good.inside hi.d hv.2)
  have hne := (hK.good.node hi.d hv.2).named e args hn
  have hroot := hK.good.root hne.1
  rw [hd]
  have hr := hK.followed _ (hK.good.inside hne.1 hroot)
  generalize hF : S[v]! = F at hf
  cases hf with
  | ends hn' h1 hp =>
    rw [hn] at hn'; cases hn'
    have := h1.unique hr
    unfold secOf
    simp only [hF, ← this, hp]
  | @arg _ _ q _ f g hn' h1 hp h2 =>
    rw [hn] at hn'; cases hn'
    have e1 := h1.unique hr
    have hq : q < args.size := by rw [hne.2]; exact hK.param hne.1 hroot (by rw [← e1]; exact hp)
    have hav := (hK.good.part hi.d hv.2 (a := args[q]!) (by rw [hn]; simpa [Node.parts] using mem_args hq)).1
    have e2 := h2.unique (hK.followed _ (hK.good.inside hi.d hav))
    have e3 := ha q hq
    unfold secOf at hm e3 ⊢
    simp only [hF] at hm ⊢
    simp only [← e1, hp, e3, ← e2]
    rw [sat_le hm, Nat.add_comm g.secrets f.secrets, Nat.add_assoc]
  | param hn' => rw [hn] at hn'; cases hn'
  | secret _ hn' => rw [hn] at hn'; cases hn'
  | here _ h2 _ => exact absurd hn (h2 _ _)

theorem sec_param (hK : Known2 R S) {st : TSt} {i v q : Nat} (hv : v < R.nodes.size) (hn : R.nodes[v]! = .param q) : secOf S st ⟨v, i⟩ = (st.terms[(st.insts[i]!).args[q]!]!).secrets := by
  have := (Followed.param (R := R) (thru := true) hn).unique (hK.followed v hv)
  unfold secOf; simp only [← this]; omega

theorem sec_secret (hK : Known2 R S) {st : TSt} {i v a : Nat} (hv : v < R.nodes.size) (hn : R.nodes[v]! = .wrap .secret a) (hm : secOf S st ⟨v, i⟩ ≤ maxSecrets) :
    secOf S st ⟨v, i⟩ = secOf S st ⟨a, i⟩ + 1 := by
  have := (Followed.secret rfl hn (hK.followed a (hK.good.bounded.wrap v _ _ hv hn))).unique (hK.followed v hv)
  unfold secOf at hm ⊢
  simp only [← this] at hm ⊢
  rw [sat_le hm]; omega

theorem sec_here (hK : Known2 R S) {st : TSt} {i v : Nat} (hv : v < R.nodes.size) (h1 : ∀ q, R.nodes[v]! ≠ .param q) (h2 : ∀ e args, R.nodes[v]! ≠ .named e args) (h3 : ∀ a, R.nodes[v]! ≠ .wrap .secret a) :
    secOf S st ⟨v, i⟩ = 0 := by
  have := (Followed.here h1 h2 fun _ => h3).unique (hK.followed v hv)
  unfold secOf; simp only [← this]

/-! ## One node more of an instance -/

variable {inArg : Array Bool} {i v w : Nat} {terms refs : Array Nat} {st st' : TSt}

theorem Cur.valid (h : Cur R S inArg i v w terms refs st) (hv : (R.defs[(st.insts[i]!).d]!).Has v) : Valid R st ⟨v, i⟩ := ⟨h.lt, hv⟩

theorem Cur.grows (hK : Known2 R S) (hg : Grows st st') (h : Cur R S inArg i v w terms refs st) (ho : st'.Ok R S i)
    (hh : ∀ t, t < st'.terms.size → (st'.terms[t]!).pos.inst ≤ i ∧ ((st'.terms[t]!).pos.inst = i → (st'.terms[t]!).pos.node < w ∧
      ∀ k, st'.termMap[TermKey.inst k]? = some t → refs[(st'.terms[t]!).pos.node - (R.defs[(st.insts[i]!).d]!).base]! = k + 1)) : Cur R S inArg i v w terms refs st' := by
  have hi := h.ok.insts i h.lt
  have e := hg.inst i h.lt
  refine ⟨Nat.lt_of_lt_of_le h.lt hg.insts, ho, by rw [e]; exact h.refsSize, by rw [e]; exact h.termsSize, ?_, h.names.grows hK hg hi h.lt fun _ _ => rfl, ?_, by rw [e]; exact hh⟩
  · rw [e]; exact fun u hu huv hx => (h.part u hu huv hx).grows hK hg hi ⟨h.lt, hu⟩ rfl
  · rw [e]; exact fun u hu huv => by rw [secOf_grows hK hg ⟨h.lt, hu⟩ hi]; exact h.secrets u hu huv

/-- What the node `v` stands for, if it is a name. -/
theorem Cur.ref (hK : Known2 R S) (h : Cur R S inArg i v v terms refs st) (hv : (R.defs[(st.insts[i]!).d]!).Has v) {ref : Nat}
    (hr : ∀ e args, R.nodes[v]! = .named e args → ∃ k, ref = k + 1 ∧ k < st.insts.size ∧ (st.insts[k]!).d = e ∧ (st.insts[k]!).args.size = args.size ∧
      ∀ j, j < args.size → TermAt R S st i refs args[j]! (st.insts[k]!).args[j]!) : Cur R S inArg i v (v + 1) terms (refs.push ref) st := by
  have hi := h.ok.insts i h.lt
  have hs := h.refsSize
  have get : ∀ j, j < v - (R.defs[(st.insts[i]!).d]!).base → (refs.push ref)[j]! = refs[j]! := fun j hj => push_lt (by omega)
  have hv1 := hv.1
  refine ⟨h.lt, h.ok, by rw [Array.size_push]; omega, h.termsSize, fun u hu huv hx => (h.part u hu huv hx).grows hK (.refl st) hi ⟨h.lt, hu⟩ (get _ (by have := hu.1; omega)), ?_, h.secrets, ?_⟩
  · intro u hu huw e args hn
    by_cases huv : u < v
    · exact h.names.grows hK (.refl st) hi h.lt get u hu huv e args hn
    · have : u = v := by omega
      subst this
      obtain ⟨k, k1, k2, k3, k4, k5⟩ := hr e args hn
      refine ⟨k, by rw [← hs, push_size]; exact k1, k2, k3, k4, fun j hj => ?_⟩
      have hp := hK.good.part hi.d hu (a := args[j]!) (by rw [hn]; simpa [Node.parts] using mem_args hj)
      exact (k5 j hj).grows hK (.refl st) hi ⟨h.lt, hp.1⟩ (get _ (by have := hp.1.1; have := hp.2; omega))
  · intro t ht
    obtain ⟨h1, h2⟩ := h.here t ht
    refine ⟨h1, fun he => ?_⟩
    obtain ⟨h3, h4⟩ := h2 he
    refine ⟨by omega, fun k hk => ?_⟩
    have hb := (h.ok.terms t ht).valid.2.1
    rw [he] at hb
    rw [get _ (by omega)]; exact h4 k hk

/-- The term of the node `v`. -/
theorem Cur.next (h : Cur R S inArg i v (v + 1) terms refs st) (hv : (R.defs[(st.insts[i]!).d]!).Has v) (hs : secOf S st ⟨v, i⟩ ≤ maxSecrets) {t : Nat}
    (ht : (inArg[v]! = true ∨ ∃ q, R.nodes[v]! = .param q) → TermAt R S st i refs v t) : Cur R S inArg i (v + 1) (v + 1) (terms.push t) refs st := by
  have hz := h.termsSize
  have hv1 := hv.1
  refine ⟨h.lt, h.ok, h.refsSize, by rw [Array.size_push]; omega, fun u hu huv hx => ?_, h.names, fun u hu huv => ?_, h.here⟩
  · by_cases huv' : u < v
    · rw [push_lt (by have := hu.1; omega)]; exact h.part u hu huv' hx
    · have : u = v := by omega
      subst this; rw [← hz, push_size]; exact ht hx
  · by_cases huv' : u < v
    · exact h.secrets u hu huv'
    · have : u = v := by omega
      subst this; exact hs

theorem Cur.pushInst (hK : Known2 R S) (h : Cur R S inArg i v w terms refs st) {d : Nat} {args : Array Nat} (hd : d < R.defs.size) (ha : args.size = R.defs[d]!.arity)
    (hargs : ∀ a ∈ args, a < st.terms.size) : Cur R S inArg i v w terms refs (Compiled.pushInst st d args) :=
  h.grows hK (pushInst_grows st d args) (h.ok.pushInst hK (Nat.le_of_lt h.lt) hd ha hargs) h.here

theorem Cur.pushTerm (hK : Known2 R S) (h : Cur R S inArg i v (v + 1) terms refs st) (hv : (R.defs[(st.insts[i]!).d]!).Has v) {key : TermKey} (h0 : st.termMap[key]? = none) {secrets : Nat}
    (hs : secrets = secOf S st ⟨v, i⟩) (hm : secrets ≤ maxSecrets) (hf : Fits R key v) (hk : secrets = keySecrets R S st key)
    (h1 : ∀ k, key = .inst k → k < st.insts.size ∧ refs[v - (R.defs[(st.insts[i]!).d]!).base]! = k + 1) (h2 : ∀ w a, key = .wrap w a → a < st.terms.size) :
    Cur R S inArg i v (v + 1) terms refs (Compiled.pushTerm st key ⟨v, i⟩ secrets) ∧ TermAt R S (Compiled.pushTerm st key ⟨v, i⟩ secrets) i refs v st.terms.size := by
  have hg := pushTerm_grows h0 (⟨v, i⟩ : Pos) secrets
  have hnew : (Compiled.pushTerm st key ⟨v, i⟩ secrets).terms[st.terms.size]! = { pos := ⟨v, i⟩, secrets } := push_size
  have hi := h.ok.insts i h.lt
  refine ⟨h.grows hK hg (h.ok.pushTerm hK (Nat.le_of_lt h.lt) h0 ⟨h.lt, hv⟩ rfl hs hm hf hk (fun k hk => (h1 k hk).1) h2) fun t ht => ?_, ?_⟩
  · by_cases ht' : t < st.terms.size
    · rw [hg.term t ht']
      obtain ⟨h3, h4⟩ := h.here t ht'
      refine ⟨h3, fun he => ⟨(h4 he).1, fun k hk' => ?_⟩⟩
      rcases pushTerm_map hk' with ⟨_, rfl⟩ | hk'
      · omega
      · exact (h4 he).2 k hk'
    · have : t = st.terms.size := by simp [Compiled.pushTerm] at ht; omega
      subst this
      rw [hnew]
      refine ⟨Nat.le_refl _, fun _ => ⟨Nat.lt_succ_self _, fun k hk' => ?_⟩⟩
      rcases pushTerm_map hk' with ⟨hk', _⟩ | hk'
      · exact (h1 k hk'.symm).2
      · have := (h.ok.map _ _ hk').lt; omega
  · refine ⟨by simp [Compiled.pushTerm], by rw [hnew, secOf_grows hK hg ⟨h.lt, hv⟩ hi]; exact hs, .inr ⟨key, by simp [Compiled.pushTerm], hf, fun k hk => (h1 k hk).2⟩⟩

/-- A term that is found again. -/
theorem Cur.found (h : Cur R S inArg i v (v + 1) terms refs st) {key : TermKey} {t secrets : Nat} (h0 : st.termMap[key]? = some t)
    (hs : secrets = secOf S st ⟨v, i⟩) (hf : Fits R key v) (hk : secrets = keySecrets R S st key)
    (h1 : ∀ k, key = .inst k → k < st.insts.size ∧ refs[v - (R.defs[(st.insts[i]!).d]!).base]! = k + 1) : TermAt R S st i refs v t := by
  have := h.ok.map _ _ h0
  exact ⟨this.lt, by rw [this.secrets, ← hk]; exact hs, .inr ⟨key, h0, hf, fun k hk => (h1 k hk).2⟩⟩

/-! ## The instance is made -/

def setRefs (st : TSt) (i : Nat) (refs : Array Nat) : TSt := { st with insts := st.insts.modify i fun x => { x with refs } }

theorem setRefs_get (st : TSt) (i : Nat) (refs : Array Nat) (j : Nat) : ((setRefs st i refs).insts[j]!).d = (st.insts[j]!).d ∧ ((setRefs st i refs).insts[j]!).args = (st.insts[j]!).args ∧
    (j ≠ i → ((setRefs st i refs).insts[j]!).refs = (st.insts[j]!).refs) ∧ (i < st.insts.size → j = i → ((setRefs st i refs).insts[j]!).refs = refs) := by
  unfold setRefs
  by_cases hj : j < st.insts.size
  · simp only [getElem!_pos st.insts j hj, getElem!_pos (st.insts.modify i fun x => { x with refs }) j (by simpa using hj), Array.getElem_modify]
    by_cases hji : i = j
    · rw [ite_eq_left hji]; exact ⟨rfl, rfl, fun h => absurd hji.symm h, fun _ _ => rfl⟩
    · rw [ite_eq_right hji]; exact ⟨rfl, rfl, fun _ => rfl, fun _ h => absurd h.symm hji⟩
  · simp only [getElem!_neg st.insts j hj, getElem!_neg (st.insts.modify i fun x => { x with refs }) j (by simpa using hj)]
    exact ⟨trivial, trivial, fun _ => trivial, fun h he => by omega⟩

theorem Cur.made (h : Cur R S inArg i v v terms refs st) (hv : v = (R.defs[(st.insts[i]!).d]!).base + (R.defs[(st.insts[i]!).d]!).count) : (setRefs st i refs).Ok R S (i + 1) := by
  have gd := fun j => (setRefs_get st i refs j).1
  have ga := fun j => (setRefs_get st i refs j).2.1
  have hsize : (setRefs st i refs).insts.size = st.insts.size := by simp [setRefs]
  have sec : ∀ p, secOf S (setRefs st i refs) p = secOf S st p := fun p => by unfold secOf; rw [ga]; rfl
  have ksec : ∀ key, keySecrets R S (setRefs st i refs) key = keySecrets R S st key := fun key => by
    cases key with
    | inst k => simp only [keySecrets, gd, sec]
    | wrap w a => cases w <;> rfl
    | _ => rfl
  have at_ : ∀ {j : Nat} {refs' : Array Nat} {a t : Nat}, TermAt R S st j refs' a t → TermAt R S (setRefs st i refs) j refs' a t := fun ht =>
    ⟨ht.lt, by rw [sec]; exact ht.secrets, by simp only [gd, ga]; exact ht.same⟩
  have refsOk : ∀ {j w : Nat} {refs' : Array Nat}, RefsOk R S st j w refs' → RefsOk R S (setRefs st i refs) j w refs' := fun hr => by
    intro u hu huw e args hn
    rw [gd] at hu ⊢
    obtain ⟨k, k1, k2, k3, k4, k5⟩ := hr u hu huw e args hn
    exact ⟨k, k1, by rw [hsize]; exact k2, by rw [gd]; exact k3, by rw [ga]; exact k4, fun j hj => by rw [ga]; exact at_ (k5 j hj)⟩
  refine ⟨fun j hj => ?_, fun t ht => ?_, fun key t hk => ?_, fun d args j hj => ?_, fun j hj w => ?_, fun j hj u hu => ?_, fun k t hk hp => ?_⟩
  · have := h.ok.insts j (by rw [← hsize]; exact hj)
    exact ⟨by rw [gd]; exact this.d, by rw [gd, ga]; exact this.arity, by rw [ga]; exact this.args, by rw [ga]; exact this.old⟩
  · have := h.ok.terms t ht
    exact ⟨⟨by rw [hsize]; exact this.valid.1, by rw [gd]; exact this.valid.2⟩, by rw [sec]; exact this.secrets, this.most, this.key⟩
  · have := h.ok.map key t hk
    exact ⟨this.lt, by rw [hsize]; exact this.inst, this.wrap, by rw [ksec]; exact this.secrets, this.fits⟩
  · rw [hsize, gd, ga]; exact h.ok.instMap d args j hj
  · by_cases hji : j = i
    · subst hji
      rw [(setRefs_get st j refs j).2.2.2 h.lt rfl]
      refine refsOk fun u hu _ e args hn => h.names u hu (by rw [hv]; exact hu.2) e args hn
    · rw [(setRefs_get st i refs j).2.2.1 hji]
      exact refsOk (h.ok.done j (by omega) w)
  · rw [sec]
    rw [gd] at hu
    by_cases hji : j = i
    · subst hji; exact h.secrets u hu (by rw [hv]; exact hu.2)
    · exact h.ok.secrets j (by omega) u hu
  · have ht := (h.ok.map _ t hk).lt
    have ht' : (setRefs st i refs).terms = st.terms := rfl
    simp only [ht', gd] at hp ⊢
    obtain ⟨h1, h2⟩ := h.here t ht
    by_cases hji : (st.terms[t]!).pos.inst = i
    · rw [(setRefs_get st i refs _).2.2.2 h.lt hji, hji]; exact (h2 hji).2 k hk
    · rw [(setRefs_get st i refs _).2.2.1 hji]
      exact h.ok.names k t hk (by omega)

end Haus.Compiled
