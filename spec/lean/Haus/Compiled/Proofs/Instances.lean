import Haus.Compiled.Proofs.Making

/-!
# All instances are made (core §14, "Instances")

`instances_runs`: every instance is made before the fuel ends, as each new one
was charged for; it takes at most `maxDepth + 2` steps for each node of each
instance, which are entries that were charged (`Bank`).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

variable {R : Resolved} {S : Array Follow} {first : Array Nat}

/-- The nodes of an instance, and those of all instances. -/
def Inst.nodes (R : Resolved) (i : Inst) : Nat := (R.defs[i.d]!).count
def made (R : Resolved) (st : TSt) : Nat := (st.insts.toList.map (Inst.nodes R)).sum

/-- Every instance was charged for: `c` stands for those of the definitions without parameters. -/
structure Bank (R : Resolved) (c : Nat) (s : LoadSt TSt) : Prop where
  made : made R s.data ≤ c + s.entries
  insts : s.data.insts.size ≤ R.defs.size + s.entries
  cost : s.cost ≤ loadBudget

/-- How it fails: not by the fuel, after `k` steps at most. -/
def Fails (R : Resolved) (c k : Nat) (s : LoadSt TSt) (e : Err) (t : LoadSt TSt) : Prop :=
  e.code ≠ .outOfFuel ∧ t.work ≤ s.work + k ∧ Bank R c t

/-- What the definitions with their sizes are to the instances. -/
structure SameDefs (R : Resolved) (defs : Array TDef) : Prop where
  same : ∀ k, k < R.defs.size → (defs[k]!).base = (R.defs[k]!).base ∧ (defs[k]!).count = (R.defs[k]!).count ∧ (defs[k]!).root = (R.defs[k]!).root ∧ (defs[k]!).arity = (R.defs[k]!).arity
  size : ∀ k, k < R.defs.size → (R.defs[k]!).count ≤ (defs[k]!).size

/-- Each definition without parameters has an instance. -/
def ClosedOk (R : Resolved) (st : TSt) (closed : Array Nat) : Prop := ∀ e, e < R.defs.size → (R.defs[e]!).arity = 0 →
  ∃ c, closed[e]! = c + 1 ∧ c < st.insts.size ∧ (st.insts[c]!).d = e ∧ (st.insts[c]!).args = #[]

structure Making.Ok (R : Resolved) (S : Array Follow) (first : Array Nat) (K : Making) (st : TSt) : Prop where
  nodes : K.R = R
  defs : SameDefs R K.defs
  F : Facts.Ok R first S K.F
  lt : K.i < st.insts.size
  d : (st.insts[K.i]!).d < R.defs.size
  base : K.d.base = (R.defs[(st.insts[K.i]!).d]!).base
  args : K.args = (st.insts[K.i]!).args
  closed : ClosedOk R st K.closed

theorem ClosedOk.grows {st st' : TSt} {closed : Array Nat} (hg : Grows st st') (h : ClosedOk R st closed) : ClosedOk R st' closed := fun e he ha => by
  obtain ⟨c, h1, h2, h3, h4⟩ := h e he ha
  exact ⟨c, h1, Nat.lt_of_lt_of_le h2 hg.insts, by rw [hg.inst c h2]; exact h3, by rw [hg.inst c h2]; exact h4⟩

theorem Making.Ok.grows {K : Making} {st st' : TSt} (hg : Grows st st') (h : K.Ok R S first st) : K.Ok R S first st' := by
  have e := hg.inst K.i h.lt
  exact ⟨h.nodes, h.defs, h.F, Nat.lt_of_lt_of_le h.lt hg.insts, by rw [e]; exact h.d, by rw [e]; exact h.base, by rw [e]; exact h.args, h.closed.grows hg⟩

theorem Exec.ite {σ α : Type} {c : Prop} [Decidable c] {x y : M σ α} {s : LoadSt σ} {Q : α → LoadSt σ → Prop} {E : Err → LoadSt σ → Prop} (hx : c → Exec x s Q E) (hy : ¬c → Exec y s Q E) :
    Exec (if c then x else y) s Q E := by
  split
  · next h => exact hx h
  · next h => exact hy h

/-! ## A term, an instance -/

theorem Making.secrets_runs {K : Making} {s : LoadSt TSt} (hM : K.Ok R S first s.data) (v : Nat) {c k : Nat} (hB : Bank R c s) :
    Exec (K.secrets v) s (fun r t => t = s ∧ r = secOf S s.data ⟨v, K.i⟩ ∧ r ≤ maxSecrets) (Fails R c k s) := by
  unfold Making.secrets
  dsimp only
  refine Exec.get ?_
  have e : ((K.F.secrets[v]!).secrets + match (K.F.secrets[v]!).param with
      | some p => (s.data.terms[K.args[p]!]!).secrets
      | none => 0) = secOf S s.data ⟨v, K.i⟩ := by rw [hM.F.secrets, hM.args]; rfl
  exact Exec.ite (fun _ => Exec.throw (E := Fails R c k s) ⟨nofun, Nat.le_add_right _ _, hB⟩) fun h => Exec.pure ⟨rfl, e, Nat.le_of_not_lt h⟩

/-- What a step of making an instance leaves: more terms and instances, which were charged for. -/
structure MadeMore (R : Resolved) (c k : Nat) (s t : LoadSt TSt) : Prop where
  grows : Grows s.data t.data
  bank : Bank R c t
  work : t.work ≤ s.work + k

theorem MadeMore.trans {c k m : Nat} {s t u : LoadSt TSt} (h : MadeMore R c k s t) (h' : MadeMore R c m t u) : MadeMore R c (k + m) s u :=
  ⟨h.grows.trans h'.grows, h'.bank, by have := h.work; have := h'.work; omega⟩

theorem Making.term_runs (hK : Known2 R S) {K : Making} {s : LoadSt TSt} {v c : Nat} {terms refs : Array Nat} (hB : Bank R c s)
    (hC : Cur R S K.F.inArg K.i v (v + 1) terms refs s.data) (hv : (R.defs[(s.data.insts[K.i]!).d]!).Has v) {secrets : Nat} {key : Unit → TermKey}
    (hs : secrets = secOf S s.data ⟨v, K.i⟩) (hm : secrets ≤ maxSecrets) (hf : Fits R (key ()) v)
    (hk : K.F.inArg[v]! = true → secrets = keySecrets R S s.data (key ()) ∧ (∀ w a, key () = .wrap w a → a < s.data.terms.size))
    (h1 : ∀ k, key () = .inst k → k < s.data.insts.size ∧ refs[v - (R.defs[(s.data.insts[K.i]!).d]!).base]! = k + 1) :
    Exec (K.term v secrets key) s (fun t s' => Cur R S K.F.inArg K.i (v + 1) (v + 1) (terms.push t) refs s'.data ∧ MadeMore R c 0 s s') (fun _ _ => False) := by
  have hsv := hs ▸ hm
  unfold Making.term
  split
  · next ha =>
    obtain ⟨hk, h2⟩ := hk ha
    unfold termOf
    refine Exec.get ?_
    simp only [Std.HashMap.get?_eq_getElem?]
    cases h0 : s.data.termMap[key ()]? with
    | some t => exact Exec.pure ⟨hC.next hv hsv fun _ => hC.found h0 hs hf hk h1, .refl _, hB, Nat.le_refl _⟩
    | none =>
      obtain ⟨c1, c2⟩ := hC.pushTerm hK hv h0 hs hm hf hk h1 h2
      have hg := pushTerm_grows h0 (⟨v, K.i⟩ : Pos) secrets
      have e := hg.inst K.i hC.lt
      refine show Cur R S K.F.inArg K.i (v + 1) (v + 1) (terms.push s.data.terms.size) refs (pushTerm s.data (key ()) ⟨v, K.i⟩ secrets) ∧ _ from ⟨c1.next (by rw [e]; exact hv) ?_ fun _ => c2, hg, ⟨hB.made, hB.insts, hB.cost⟩, Nat.le_refl _⟩
      rw [secOf_grows hK hg ⟨hC.lt, hv⟩ (hC.ok.insts _ hC.lt)]; exact hsv
  · next ha =>
    refine Exec.pure ⟨hC.next hv hsv ?_, .refl _, hB, Nat.le_refl _⟩
    rintro (h | ⟨q, hq⟩)
    · exact absurd h ha
    · exact absurd hq hf.no_param

theorem instOf_runs (hK : Known2 R S) {defs : Array TDef} (hD : SameDefs R defs) {s : LoadSt TSt} {inArg : Array Bool} {i v c d u o : Nat} {terms refs args : Array Nat} (hB : Bank R c s)
    (hC : Cur R S inArg i v v terms refs s.data) (hd : d < R.defs.size) (ha : args.size = R.defs[d]!.arity) (hargs : ∀ a ∈ args, a < s.data.terms.size) (m : Nat) :
    Exec (instOf defs d args u o) s (fun k t => Cur R S inArg i v v terms refs t.data ∧ MadeMore R c 0 s t ∧ k < t.data.insts.size ∧ (t.data.insts[k]!).d = d ∧ (t.data.insts[k]!).args = args)
      (Fails R c m s) := by
  unfold instOf
  refine Exec.get ?_
  simp only [Std.HashMap.get?_eq_getElem?]
  cases h0 : s.data.instMap[(d, args)]? with
  | some k => exact Exec.pure ⟨hC, ⟨.refl _, hB, Nat.le_refl _⟩, hC.ok.instMap d args k h0⟩
  | none =>
    refine Exec.charge (fun e he => ⟨by rw [he]; exact nofun, Nat.le_add_right _ _, hB⟩) fun hb => ?_
    have hsz := hD.size d hd
    have hpos : 0 < R.defs[d]!.count := by have h := hK.good.root hd; have := h.1; have := h.2; omega
    have hnew : (pushInst s.data d args).insts[s.data.insts.size]! = { d, args } := push_size
    show Cur R S inArg i v v terms refs (pushInst s.data d args) ∧ MadeMore R c 0 s { s with entries := s.entries + (defs[d]!).size, data := pushInst s.data d args } ∧ s.data.insts.size < (pushInst s.data d args).insts.size ∧ _
    refine ⟨hC.pushInst hK hd ha hargs, ⟨pushInst_grows _ _ _, ⟨?_, ?_, hb⟩, Nat.le_refl _⟩, by simp [pushInst], congrArg Inst.d hnew, congrArg Inst.args hnew⟩
    · have := hB.made
      have e : made R (pushInst s.data d args) = made R s.data + R.defs[d]!.count := by simp [made, pushInst, Inst.nodes]
      show made R (pushInst s.data d args) ≤ c + (s.entries + (defs[d]!).size)
      rw [e]; omega
    · have := hB.insts
      show (pushInst s.data d args).insts.size ≤ R.defs.size + (s.entries + (defs[d]!).size)
      simp only [pushInst, Array.size_push]; omega

/-! ## A node -/

theorem Making.node_runs (hK : Known2 R S) (hf : Firsts (fun v => R.nodes[v]!.parts) first R.nodes.size) {K : Making} {s : LoadSt TSt} (hM : K.Ok R S first s.data) {v c : Nat}
    {terms refs : Array Nat} (hB : Bank R c s) (hC : Cur R S K.F.inArg K.i v v terms refs s.data) (hv : (R.defs[(s.data.insts[K.i]!).d]!).Has v) :
    Exec (K.node terms v) s (fun r t => Cur R S K.F.inArg K.i (v + 1) (v + 1) (terms.push r.1) (refs.push r.2) t.data ∧ MadeMore R c (spanOf first v) s t) (Fails R c (spanOf first v) s) := by
  have hi := hC.ok.insts _ hC.lt
  have hvn := hK.good.inside hM.d hv
  have hparts := hK.good.partSpans hf hM.d hv
  have hocc := hM.F.occurs v hvn
  -- The terms of the parts that stand in arguments.
  have part : ∀ a ∈ (R.nodes[v]!).argParts K.F.inArg[v]!, TermAt R S s.data K.i refs a (K.part terms a) := fun a ha => by
    have hp := hK.good.part hM.d hv (argParts_sub ha)
    have := hC.part a hp.1 hp.2 (.inl (hM.F.args.parts v hvn a ha))
    unfold Making.part; rw [hM.base]; exact this
  unfold Making.node
  refine Exec.bind ((Making.secrets_runs hM v hB).mono ?_ fun _ _ h => h)
  rintro secrets t ⟨ht, hs, hm⟩
  subst t
  -- A node that is no name and no parameter.
  have plain : ∀ {k : Nat} {t : LoadSt TSt} {key : Unit → TermKey}, t.data = s.data → t.entries = s.entries → t.pairs = s.pairs → t.work ≤ s.work + k → k ≤ spanOf first v → (∀ e args, R.nodes[v]! ≠ .named e args) → Fits R (key ()) v →
      (∀ k, key () ≠ .inst k) → (K.F.inArg[v]! = true → secrets = keySecrets R S s.data (key ()) ∧ (∀ w a, key () = .wrap w a → a < s.data.terms.size)) →
      Exec (K.term v secrets key >>= fun t => pure (t, 0)) t (fun r t => Cur R S K.F.inArg K.i (v + 1) (v + 1) (terms.push r.1) (refs.push r.2) t.data ∧ MadeMore R c (spanOf first v) s t) (Fails R c (spanOf first v) s) := by
    intro k t key e1 e2 e3 hw hk hn hfit hnk h1
    rw [← e1] at hM hC hv hs h1
    have hB' : Bank R c t := ⟨by rw [e1, e2]; exact hB.made, by rw [e1, e2]; exact hB.insts, by simp only [LoadSt.cost, e2, e3]; exact hB.cost⟩
    refine Exec.bind ((K.term_runs hK hB' (hC.ref hK hv (ref := 0) fun e args h => absurd h (by rw [← e1] at *; exact hn e args)) hv hs hm hfit h1 fun k h => absurd h (hnk k)).mono ?_ fun _ _ h => h.elim)
    rintro r u ⟨h2, h3⟩
    exact Exec.pure ⟨h2, by rw [← e1]; exact h3.grows, h3.bank, by have := h3.work; omega⟩
  rw [hM.nodes]
  cases hn : R.nodes[v]! with
  | named e args =>
    rw [hn] at hparts part
    simp only [Node.parts, Node.argParts, Array.length_toList] at hparts part
    have hne := (hK.good.node hM.d hv).named e args hn
    dsimp only
    -- The instance, with the terms of the arguments.
    suffices after : ∀ (k : Nat) (t : LoadSt TSt), (Cur R S K.F.inArg K.i v v terms refs t.data ∧ MadeMore R c args.size s t ∧ k < t.data.insts.size ∧ (t.data.insts[k]!).d = e ∧ (t.data.insts[k]!).args = args.map (K.part terms)) →
        Exec (K.term v secrets (fun _ => .inst k) >>= fun t => pure (t, k + 1)) t (fun r t => Cur R S K.F.inArg K.i (v + 1) (v + 1) (terms.push r.1) (refs.push r.2) t.data ∧ MadeMore R c (spanOf first v) s t) (Fails R c (spanOf first v) s) by
      split
      · next he =>
        have h0 : args = #[] := by simpa using he
        obtain ⟨k, h1, h2, h3, h4⟩ := hM.closed e hne.1 (by rw [← hne.2, h0]; rfl)
        rw [h1]
        exact after k s ⟨hC, ⟨.refl _, hB, Nat.le_add_right _ _⟩, h2, h3, by rw [h4, h0]; simp⟩
      · refine Exec.tick fun t ht => ?_
        have hB' : Bank R c t := ⟨by rw [ht.data, ht.entries]; exact hB.made, by rw [ht.data, ht.entries]; exact hB.insts, by rw [ht.cost]; exact hB.cost⟩
        refine Exec.bind ((instOf_runs hK hM.defs hB' (by rw [ht.data]; exact hC) hne.1 (by rw [Array.size_map]; exact hne.2) (fun a ha => ?_) (spanOf first v - args.size)).mono ?_ ?_)
        · obtain ⟨b, hb, rfl⟩ := Array.mem_map.mp ha
          rw [ht.data]; exact (part b (by simpa using hb)).lt
        · rintro k u ⟨h1, h2, h3⟩
          exact after k u ⟨h1, ⟨by have := h2.grows; rw [ht.data] at this; exact this, h2.bank, by have := h2.work; have := ht.work; omega⟩, h3⟩
        · rintro e u ⟨h1, h2, h3⟩
          exact ⟨h1, by have := ht.work; omega, h3⟩
    · rintro k t ⟨h1, h2, h3, h4, h5⟩
      have hg := h2.grows
      have eq := hg.inst K.i hC.lt
      have hi' := h1.ok.insts _ h1.lt
      have hv' : (R.defs[(t.data.insts[K.i]!).d]!).Has v := by rw [eq]; exact hv
      have hsv : secOf S t.data ⟨v, K.i⟩ = secOf S s.data ⟨v, K.i⟩ := secOf_grows hK hg ⟨hC.lt, hv⟩ hi
      have hz : (t.data.insts[k]!).args.size = args.size := by rw [h5]; simp
      have terms_ : ∀ j, j < args.size → TermAt R S t.data K.i refs args[j]! (t.data.insts[k]!).args[j]! := fun j hj => by
        have hmem : args[j]! ∈ args.toList := by simpa using mem_args hj
        have e1 : (t.data.insts[k]!).args[j]! = K.part terms args[j]! := by
          rw [h5, getElem!_pos _ j (by simpa using hj), getElem!_pos args j hj]; simp
        rw [e1]
        have hp := hK.good.part hM.d hv (a := args[j]!) (by rw [hn]; exact hmem)
        exact (part _ hmem).grows hK hg hi ⟨hC.lt, hp.1⟩ rfl
      have hC' := h1.ref hK hv' (ref := k + 1) fun e' args' hn' => by
        rw [hn] at hn'; cases hn'
        exact ⟨k, rfl, h3, h4, hz, terms_⟩
      have hsk := sec_named hK hi' ⟨h1.lt, hv'⟩ hn (by rw [hsv, ← hs]; exact hm) h4 fun j hj => (terms_ j hj).secrets
      refine Exec.bind ((K.term_runs (key := fun _ => .inst k) hK h2.bank hC' hv' (hs.trans hsv.symm) hm ⟨e, args, hn⟩ (fun _ => ⟨?_, by simp⟩) fun k' hk' => ?_).mono ?_ fun _ _ h => h.elim)
      · simp only [keySecrets]; rw [hsk, hsv]; exact hs
      · cases hk'
        refine ⟨h3, ?_⟩
        rw [← h1.refsSize, push_size]
      · rintro r u ⟨h6, h7⟩
        exact Exec.pure ⟨h6, ⟨hg.trans h7.grows, h7.bank, by have := h7.work; have := h2.work; have := hparts.2; omega⟩⟩
  | param p =>
    refine Exec.pure ⟨?_, .refl _, hB, Nat.le_add_right _ _⟩
    have hp := (hK.good.node hM.d hv).param p hn
    refine (hC.ref hK hv (ref := 0) fun e args h => by rw [hn] at h; cases h).next hv (hs ▸ hm) fun _ => ?_
    rw [hM.args]
    exact ⟨hi.args _ (mem_args (by rw [hi.arity]; exact hp)), (sec_param hK hvn hn).symm, .inl ⟨p, hn, rfl⟩⟩
  | prim p =>
    exact plain (key := fun _ => .prim p) rfl rfl rfl (Nat.le_refl _) (Nat.zero_le _) (by simp [hn]) hn nofun fun _ => ⟨by rw [hs]; exact sec_here hK hvn (by simp [hn]) (by simp [hn]) (by simp [hn]), nofun⟩
  | wrap w a =>
    refine plain (key := fun _ => .wrap w (K.part terms a)) rfl rfl rfl (Nat.le_refl _) (Nat.zero_le _) (by simp [hn]) ⟨a, hn⟩ nofun fun ha => ?_
    have ht := part a (by rw [hn]; simp [Node.argParts, ha])
    refine ⟨?_, fun w' a' h => by cases h; exact ht.lt⟩
    cases w with
    | secret => simp only [keySecrets]; rw [ht.secrets, hs]; exact sec_secret hK hvn hn (hs ▸ hm)
    | _ => rw [hs]; exact sec_here hK hvn (by simp [hn]) (by simp [hn]) (by simp [hn])
  | result e a =>
    exact plain (key := fun _ => .result (K.part terms e) (K.part terms a)) rfl rfl rfl (Nat.le_refl _) (Nat.zero_le _) (by simp [hn]) ⟨e, a, hn⟩ nofun fun _ => ⟨by rw [hs]; exact sec_here hK hvn (by simp [hn]) (by simp [hn]) (by simp [hn]), nofun⟩
  | record cl ms =>
    exact Exec.tick fun t ht => plain (key := fun _ => .inline v ((K.F.occurs[v]!).map fun p => K.args[p]!)) ht.data ht.entries ht.pairs ht.work (Nat.le_of_lt hocc) (by simp [hn]) ⟨rfl, .inl ⟨cl, ms, hn⟩⟩ nofun
      fun _ => ⟨by rw [hs]; exact sec_here hK hvn (by simp [hn]) (by simp [hn]) (by simp [hn]), nofun⟩
  | variant cl ms =>
    exact Exec.tick fun t ht => plain (key := fun _ => .inline v ((K.F.occurs[v]!).map fun p => K.args[p]!)) ht.data ht.entries ht.pairs ht.work (Nat.le_of_lt hocc) (by simp [hn]) ⟨rfl, .inr ⟨cl, ms, hn⟩⟩ nofun
      fun _ => ⟨by rw [hs]; exact sec_here hK hvn (by simp [hn]) (by simp [hn]) (by simp [hn]), nofun⟩

/-! ## An instance -/

theorem Making.nodes_runs (hK : Known2 R S) (hf : Firsts (fun v => R.nodes[v]!.parts) first R.nodes.size) {K : Making} {c : Nat} : ∀ (m v : Nat) (terms refs : Array Nat) (s : LoadSt TSt),
    K.Ok R S first s.data → Bank R c s → Cur R S K.F.inArg K.i v v terms refs s.data → (R.defs[(s.data.insts[K.i]!).d]!).base ≤ v →
    v + m = (R.defs[(s.data.insts[K.i]!).d]!).base + (R.defs[(s.data.insts[K.i]!).d]!).count →
    Exec (K.nodes m v terms refs) s (fun r t => ∃ terms', Cur R S K.F.inArg K.i (v + m) (v + m) terms' r t.data ∧ MadeMore R c (total (fun u => 1 + spanOf first u) m v) s t)
      (Fails R c (total (fun u => 1 + spanOf first u) m v) s)
  | 0, v, terms, refs, s, _, hB, hC, _, _ => Exec.pure ⟨terms, hC, .refl _, hB, Nat.le_refl _⟩
  | m + 1, v, terms, refs, s, hM, hB, hC, h1, h2 => by
    unfold Making.nodes
    refine Exec.tick fun t ht => ?_
    have hB' : Bank R c t := ⟨by rw [ht.data, ht.entries]; exact hB.made, by rw [ht.data, ht.entries]; exact hB.insts, by rw [ht.cost]; exact hB.cost⟩
    refine Exec.bind ((Making.node_runs hK hf (by rw [ht.data]; exact hM) hB' (by rw [ht.data]; exact hC) (by rw [ht.data]; exact ⟨h1, by omega⟩)).mono ?_ ?_)
    · rintro ⟨term, ref⟩ u ⟨h3, h4⟩
      have hg := h4.grows; rw [ht.data] at hg
      have e := hg.inst K.i hC.lt
      dsimp only at h3 ⊢
      refine (Making.nodes_runs hK hf m (v + 1) _ _ u (hM.grows hg) h4.bank h3 (by rw [e]; omega) (by rw [e]; omega)).mono ?_ ?_
      · rintro r w ⟨terms', h5, h6⟩
        refine ⟨terms', by rw [Nat.add_right_comm] at h5; exact h5, hg.trans h6.grows, h6.bank, ?_⟩
        have := h6.work; have := h4.work; have := ht.work; simp only [total]; omega
      · rintro e w ⟨h5, h6, h7⟩
        exact ⟨h5, by have := h4.work; have := ht.work; simp only [total]; omega, h7⟩
    · rintro e u ⟨h3, h4, h5⟩
      exact ⟨h3, by have := ht.work; simp only [total]; omega, h5⟩

/-- The nodes of the first `n` instances. -/
def upto (R : Resolved) (st : TSt) (n : Nat) : Nat := total (fun j => (R.defs[(st.insts[j]!).d]!).count) n 0

theorem made_upto (R : Resolved) (st : TSt) : made R st = upto R st st.insts.size := total_array (Inst.nodes R) st.insts

theorem upto_grows {st st' : TSt} (hg : Grows st st') {n : Nat} (hn : n ≤ st.insts.size) : upto R st' n = upto R st n :=
  Nat.le_antisymm (total_le _ _ fun u _ hu => by rw [hg.inst u (by omega)]; exact Nat.le_refl _) (total_le _ _ fun u _ hu => by rw [hg.inst u (by omega)]; exact Nat.le_refl _)

/-- What holds when the first `n` instances are made and the others are there. -/
structure Upto (R : Resolved) (S : Array Follow) (c : Nat) (closed : Array Nat) (n : Nat) (s : LoadSt TSt) : Prop where
  ok : s.data.Ok R S n
  terms : ∀ t, t < s.data.terms.size → (s.data.terms[t]!).pos.inst < n
  closed : ClosedOk R s.data closed
  bank : Bank R c s

/-! The load cost only grows, also in a part that fails. -/

def Rising {σ α : Type} (x : M σ α) : Prop := ∀ s, Exec x s (fun _ t => s.entries ≤ t.entries) (fun _ t => s.entries ≤ t.entries)

section
variable {σ α β : Type}

theorem Rising.bind {x : M σ α} {f : α → M σ β} (hx : Rising x) (hf : ∀ a, Rising (f a)) : Rising (x >>= f) := fun s =>
  Exec.bind ((hx s).mono (fun a t h => (hf a t).mono (fun _ _ h' => Nat.le_trans h h') (fun _ _ h' => Nat.le_trans h h')) (fun _ _ h => h))
theorem Rising.pure {a : α} : Rising (Pure.pure a : M σ α) := fun _ => Nat.le_refl _
theorem Rising.throw {e : Err} : Rising (throw e : M σ α) := fun _ => Nat.le_refl _
theorem Rising.tick {n : Nat} : Rising (tick n : M σ Unit) := fun _ => Nat.le_refl _
theorem Rising.get {f : LoadSt σ → M σ β} (hf : ∀ s, Rising (f s)) : Rising (MonadState.get >>= f) := fun s => hf s s
theorem Rising.ite {c : Prop} [Decidable c] {x y : M σ α} (hx : Rising x) (hy : Rising y) : Rising (if c then x else y) := by
  split
  · exact hx
  · exact hy
theorem Rising.charge {n u o : Nat} : Rising (charge n u o : M σ Unit) := fun s =>
  Exec.get (Exec.ite (fun _ => Nat.le_refl s.entries) fun _ => Nat.le_add_right s.entries n)
end

theorem Exec.rising {α : Type} {x : TM α} {s : LoadSt TSt} {Q : α → LoadSt TSt → Prop} {E : Err → LoadSt TSt → Prop} (h : Exec x s Q E) (hx : Rising x) :
    Exec x s Q (fun e t => E e t ∧ s.entries ≤ t.entries) := by
  have := hx s
  unfold Exec at *
  cases hr : x s <;> rw [hr] at h this
  · exact h
  · exact ⟨h, this⟩

theorem expand_rising (R : Resolved) (defs : Array TDef) (F : Facts) (closed : Array Nat) (i : Nat) : Rising (expand R defs F closed i) := by
  have term : ∀ key pos n, Rising (termOf key pos n) := fun key pos n => by
    unfold termOf
    refine .get fun s => ?_
    split
    · exact .pure
    · exact fun _ => Nat.le_refl _
  have inst : ∀ d args u o, Rising (instOf defs d args u o) := fun d args u o => by
    unfold instOf
    refine .get fun s => ?_
    split
    · exact .pure
    · exact .bind .charge fun _ => fun _ => Nat.le_refl _
  have kterm : ∀ (K : Making) v n key, Rising (K.term v n key) := fun K v n key => by
    unfold Making.term; exact .ite (term _ _ _) .pure
  have node : ∀ (K : Making), K.defs = defs → ∀ terms v, Rising (K.node terms v) := fun K hK terms v => by
    have sec : Rising (K.secrets v) := by unfold Making.secrets; exact .get fun s => .ite .throw .pure
    unfold Making.node
    refine .bind sec fun n => ?_
    split
    · refine .ite (.bind .pure fun k => .bind (kterm _ _ _ _) fun _ => .pure) (.bind .tick fun _ => .bind (by rw [hK]; exact inst _ _ _ _) fun k => .bind (kterm _ _ _ _) fun _ => .pure)
    · exact .pure
    · exact .bind (kterm _ _ _ _) fun _ => .pure
    · exact .bind (kterm _ _ _ _) fun _ => .pure
    · exact .bind (kterm _ _ _ _) fun _ => .pure
    · exact .bind .tick fun _ => .bind (kterm _ _ _ _) fun _ => .pure
    · exact .bind .tick fun _ => .bind (kterm _ _ _ _) fun _ => .pure
  have nodes : ∀ (K : Making), K.defs = defs → ∀ m v terms refs, Rising (K.nodes m v terms refs) := fun K hK m => by
    induction m with
    | zero => intro v terms refs; exact .pure
    | succ m ih => intro v terms refs; unfold Making.nodes; exact .bind .tick fun _ => .bind (node K hK _ _) fun _ => ih _ _ _
  unfold expand
  exact .get fun s => .bind (nodes _ rfl _ _ _ _) fun _ => fun _ => Nat.le_refl _

theorem Bank.setRefs {c : Nat} {s : LoadSt TSt} (h : Bank R c s) (i : Nat) (refs : Array Nat) : Bank R c { s with data := Compiled.setRefs s.data i refs } := by
  have hsize : (Compiled.setRefs s.data i refs).insts.size = s.data.insts.size := by simp [Compiled.setRefs]
  refine ⟨?_, by show (Compiled.setRefs s.data i refs).insts.size ≤ _; rw [hsize]; exact h.insts, h.cost⟩
  have := h.made
  show Compiled.made R (Compiled.setRefs s.data i refs) ≤ _
  rw [made_upto] at this ⊢
  rw [hsize]
  refine Nat.le_trans (total_le _ _ fun u _ _ => ?_) this
  rw [(setRefs_get s.data i refs u).1]; exact Nat.le_refl _

theorem expand_runs (hK : Known2 R S) (hf : Firsts (fun v => R.nodes[v]!.parts) first R.nodes.size) {defs : Array TDef} (hD : SameDefs R defs) {F : Facts} (hF : Facts.Ok R first S F) {closed : Array Nat} {c i : Nat}
    {s : LoadSt TSt} (hU : Upto R S c closed i s) (hi : i < s.data.insts.size) :
    Exec (expand R defs F closed i) s (fun _ t => Upto R S c closed (i + 1) t ∧ i + 1 ≤ t.data.insts.size ∧ upto R t.data (i + 1) = upto R s.data (i + 1) ∧
        t.work ≤ s.work + (maxDepth + 1) * (R.defs[(s.data.insts[i]!).d]!).count)
      (Fails R c ((maxDepth + 1) * (R.defs[(s.data.insts[i]!).d]!).count) s) := by
  have hio := hU.ok.insts i hi
  obtain ⟨d1, d2, d3, d4⟩ := hD.same _ hio.d
  unfold expand
  refine Exec.get ?_
  dsimp only
  have hcost : total (fun u => 1 + spanOf first u) (R.defs[(s.data.insts[i]!).d]!).count (R.defs[(s.data.insts[i]!).d]!).base ≤ (maxDepth + 1) * (R.defs[(s.data.insts[i]!).d]!).count := by
    rw [total_sum, total_const, Nat.add_mul]
    have := hK.good.spans hf hio.d; omega
  have hM : Making.Ok R S first { R, defs, F, closed, i, d := defs[(s.data.insts[i]!).d]!, args := (s.data.insts[i]!).args } s.data := ⟨rfl, hD, hF, hi, hio.d, d1, rfl, hU.closed⟩
  have hC : Cur R S F.inArg i (R.defs[(s.data.insts[i]!).d]!).base (R.defs[(s.data.insts[i]!).d]!).base #[] #[] s.data :=
    ⟨hi, hU.ok, by simp, by simp, fun u h1 h2 => by have := h1.1; omega, fun u h1 h2 => by have := h1.1; omega, fun u h1 h2 => by have := h1.1; omega,
      fun t ht => ⟨Nat.le_of_lt (hU.terms t ht), fun he => by have := hU.terms t ht; omega⟩⟩
  refine Exec.bind (Exec.mono (Making.nodes_runs hK hf _ _ _ _ s hM hU.bank (by rw [d1]; exact hC) (by rw [d1]; exact Nat.le_refl _) (by rw [d1, d2])) ?_ ?_)
  · rintro refs t ⟨terms, h1, h2⟩
    rw [d1, d2] at h1 h2
    have e := h2.grows.inst i hi
    have hs : (setRefs t.data i refs).insts.size = t.data.insts.size := by simp [setRefs]
    show Upto R S c closed (i + 1) { t with data := setRefs t.data i refs } ∧ i + 1 ≤ (setRefs t.data i refs).insts.size ∧ upto R (setRefs t.data i refs) (i + 1) = _ ∧ t.work ≤ _
    refine ⟨⟨h1.made (by rw [e]), fun u hu => ?_, fun d hd ha => ?_, h2.bank.setRefs i refs⟩, by rw [hs]; exact h1.lt, ?_, by have := h2.work; omega⟩
    · have : (t.data.terms[u]!).pos.inst ≤ i := (h1.here u hu).1
      show (t.data.terms[u]!).pos.inst < i + 1; omega
    · obtain ⟨c', c1, c2, c3, c4⟩ := (hU.closed.grows h2.grows) d hd ha
      exact ⟨c', c1, by rw [hs]; exact c2, by rw [(setRefs_get _ _ _ _).1]; exact c3, by rw [(setRefs_get _ _ _ _).2.1]; exact c4⟩
    · rw [← upto_grows h2.grows (by omega)]
      exact Nat.le_antisymm (total_le _ _ fun u _ _ => by rw [(setRefs_get _ _ _ _).1]; exact Nat.le_refl _) (total_le _ _ fun u _ _ => by rw [(setRefs_get _ _ _ _).1]; exact Nat.le_refl _)
  · rintro e t ⟨h1, h2, h3⟩
    rw [d1, d2] at h2
    exact ⟨h1, by omega, h3⟩

/-! ## All of them -/

theorem expandFrom_runs (hK : Known2 R S) (hf : Firsts (fun v => R.nodes[v]!.parts) first R.nodes.size) {defs : Array TDef} (hD : SameDefs R defs) {F : Facts} (hF : Facts.Ok R first S F) {closed : Array Nat} {c w : Nat} :
    ∀ (m i : Nat) (s : LoadSt TSt), Upto R S c closed i s → i ≤ s.data.insts.size → s.work ≤ w + (maxDepth + 2) * upto R s.data i → R.defs.size + loadBudget + 1 ≤ m + i →
    Exec (expandFrom R defs F closed m i) s (fun _ t => Upto R S c closed t.data.insts.size t ∧ t.work ≤ w + (maxDepth + 2) * (c + t.entries) + 1)
      (fun e t => e.code ≠ .outOfFuel ∧ t.work ≤ w + (maxDepth + 2) * (c + t.entries) + 1 ∧ Bank R c t)
  | 0, i, s, hU, hi, _, hm => by
    have := hU.bank.insts; have := hU.bank.cost
    simp only [LoadSt.cost, entryWeight] at this; omega
  | m + 1, i, s, hU, hi, hw, hm => by
    unfold expandFrom
    refine Exec.tick fun t ht => Exec.get ?_
    have hB : Bank R c t := ⟨by rw [ht.data, ht.entries]; exact hU.bank.made, by rw [ht.data, ht.entries]; exact hU.bank.insts, by rw [ht.cost]; exact hU.bank.cost⟩
    have hU' : Upto R S c closed i t := ⟨by rw [ht.data]; exact hU.ok, by rw [ht.data]; exact hU.terms, by rw [ht.data]; exact hU.closed, hB⟩
    have hbound : ∀ j, j ≤ s.data.insts.size → (maxDepth + 2) * upto R s.data j ≤ (maxDepth + 2) * (c + t.entries) := fun j hj => by
      refine Nat.mul_le_mul_left _ (Nat.le_trans ?_ (by rw [ht.entries]; exact hU.bank.made))
      rw [made_upto]; exact total_part _ (Nat.le_refl _) (by omega)
    have hwt := ht.work
    refine Exec.ite (fun hc => ?_) fun hc => ?_
    · have e : i = t.data.insts.size := by rw [ht.data]; simp only [ge_iff_le] at hc; rw [ht.data] at hc; omega
      refine Exec.pure ⟨e ▸ hU', ?_⟩
      have := hbound i hi; omega
    · have hlt : i < t.data.insts.size := Nat.lt_of_not_le hc
      have hlt' : i < s.data.insts.size := by rw [← ht.data]; exact hlt
      have hpos : 0 < (R.defs[(s.data.insts[i]!).d]!).count := by have h := hK.good.root (hU.ok.insts i hlt').d; have := h.1; have := h.2; omega
      have hstep : upto R s.data (i + 1) = upto R s.data i + (R.defs[(s.data.insts[i]!).d]!).count := by unfold upto; rw [total_add]; simp [total]
      have hmul : (maxDepth + 2) * upto R s.data (i + 1) = (maxDepth + 2) * upto R s.data i + (maxDepth + 1) * (R.defs[(s.data.insts[i]!).d]!).count + (R.defs[(s.data.insts[i]!).d]!).count := by
        rw [hstep, Nat.mul_add, Nat.add_assoc, ← Nat.succ_mul]
      have hb1 := hbound (i + 1) (by omega)
      refine Exec.bind (((expand_runs hK hf hD hF hU' hlt).rising (expand_rising _ _ _ _ _)).mono ?_ ?_)
      · rintro _ u ⟨h1, h2, h3, h4⟩
        rw [ht.data] at h3 h4
        exact expandFrom_runs hK hf hD hF m (i + 1) u h1 h2 (by rw [h3]; omega) (by omega)
      · rintro e u ⟨⟨h1, h2, h3⟩, h4⟩
        rw [ht.data] at h2
        refine ⟨h1, ?_, h3⟩
        have : (maxDepth + 2) * (c + t.entries) ≤ (maxDepth + 2) * (c + u.entries) := Nat.mul_le_mul_left _ (by omega)
        omega

/-! ## The first of them -/

/-- What holds while the definitions without parameters get their instances: there is nothing else. -/
structure Closing (R : Resolved) (k : Nat) (closed : Array Nat) (st : TSt) : Prop where
  size : closed.size = k
  terms : st.terms = #[]
  termMap : st.termMap = {}
  instMap : st.instMap = {}
  insts : ∀ i, i < st.insts.size → (st.insts[i]!).d < R.defs.size ∧ (R.defs[(st.insts[i]!).d]!).arity = 0 ∧ (st.insts[i]!).args = #[]
  there : ∀ e, e < k → (R.defs[e]!).arity = 0 → ∃ c, closed[e]! = c + 1 ∧ c < st.insts.size ∧ (st.insts[c]!).d = e ∧ (st.insts[c]!).args = #[]
  zero : ∀ e, e < k → closed[e]! ≠ 0 → (R.defs[e]!).arity = 0
  made : made R st ≤ total (fun j => (R.defs[j]!).count) k 0
  few : st.insts.size ≤ k

theorem closedInsts_runs {defs : Array TDef} (hD : SameDefs R defs) : ∀ (ds : List TDef) (k : Nat) (closed : Array Nat) (s : LoadSt TSt), k + ds.length = R.defs.size →
    (∀ j d, ds[j]? = some d → d = defs[k + j]!) → Closing R k closed s.data →
    Exec (closedInsts ds k closed) s (fun r t => Closing R R.defs.size r t.data ∧ t.work ≤ s.work + ds.length ∧ t.entries = s.entries ∧ t.pairs = s.pairs) (fun _ _ => False)
  | [], k, closed, s, hk, _, h => Exec.pure ⟨(show k = R.defs.size from hk) ▸ h, Nat.le_refl _, rfl, rfl⟩
  | d :: ds, k, closed, s, hk, hds, h => by
    have hk' : k < R.defs.size := by simp only [List.length_cons] at hk; omega
    have hd : d = defs[k]! := hds 0 d rfl
    have ha : d.arity = (R.defs[k]!).arity := by rw [hd]; exact (hD.same k hk').2.2.2
    have rest : ∀ j d', ds[j]? = some d' → d' = defs[k + 1 + j]! := fun j d' hj => by have := hds (j + 1) d' (by simpa using hj); rw [this]; congr 1; omega
    have hcl : ∀ (x : Nat) (e : Nat), e < k → (closed.push x)[e]! = closed[e]! := fun x e he => push_lt (by rw [h.size]; exact he)
    have hx : ∀ x : Nat, (closed.push x)[k]! = x := fun x => by rw [← h.size]; exact push_size
    unfold closedInsts
    refine Exec.tick fun t ht => Exec.ite (fun h0 => ?_) fun h0 => ?_
    · have h0 : (R.defs[k]!).arity = 0 := by rw [← ha]; simpa using h0
      have old : ∀ i, i < s.data.insts.size → (s.data.insts.push { d := k })[i]! = s.data.insts[i]! := fun i hi => push_lt hi
      have new : (s.data.insts.push { d := k })[s.data.insts.size]! = { d := k } := push_size
      have hc : Closing R (k + 1) (closed.push (s.data.insts.size + 1)) { s.data with insts := s.data.insts.push { d := k } } := by
        refine ⟨by rw [Array.size_push, h.size], h.terms, h.termMap, h.instMap, fun i hi => ?_, fun e he hea => ?_, fun e he hne => ?_, ?_, by have := h.few; simp only [Array.size_push]; omega⟩
        · dsimp only at hi ⊢
          rw [Array.size_push] at hi
          by_cases hi' : i < s.data.insts.size
          · rw [old i hi']; exact h.insts i hi'
          · have : i = s.data.insts.size := by omega
            subst this; rw [new]; exact ⟨hk', h0, rfl⟩
        · dsimp only
          by_cases hek : e < k
          · obtain ⟨c, h1, h2, h3, h4⟩ := h.there e hek hea
            exact ⟨c, by rw [hcl _ e hek]; exact h1, by rw [Array.size_push]; omega, by rw [old c h2]; exact h3, by rw [old c h2]; exact h4⟩
          · have : e = k := by omega
            subst this
            exact ⟨_, hx _, by rw [Array.size_push]; omega, by rw [new], by rw [new]⟩
        · by_cases hek : e < k
          · rw [hcl _ e hek] at hne; exact h.zero e hek hne
          · have : e = k := by omega
            subst this; exact h0
        · have := h.made
          have e : Compiled.made R { s.data with insts := s.data.insts.push { d := k } } = Compiled.made R s.data + (R.defs[k]!).count := by simp [Compiled.made, Inst.nodes]
          rw [e, total_add _ k 1 0]; simp only [total, Nat.zero_add]; omega
      refine Exec.bind (show Exec _ t _ _ from ?_)
      show Exec (closedInsts ds (k + 1) (closed.push (t.data.insts.size + 1))) { t with data := { t.data with insts := t.data.insts.push { d := k } } } _ _
      rw [ht.data]
      refine (closedInsts_runs hD ds (k + 1) _ _ (by simp only [List.length_cons] at hk; omega) rest hc).mono ?_ fun _ _ h => h
      rintro r u ⟨h1, h2, h3, h4⟩
      exact ⟨h1, by have := ht.work; simp only [List.length_cons] at *; omega, h3.trans ht.entries, h4.trans ht.pairs⟩
    · have h0 : (R.defs[k]!).arity ≠ 0 := by rw [← ha]; simpa using h0
      have hc : Closing R (k + 1) (closed.push 0) t.data := by
        rw [ht.data]
        refine ⟨by rw [Array.size_push, h.size], h.terms, h.termMap, h.instMap, h.insts, fun e he hea => ?_, fun e he hne => ?_, by have := h.made; rw [total_add _ k 1 0]; omega, by have := h.few; omega⟩
        · by_cases hek : e < k
          · rw [hcl _ e hek]; exact h.there e hek hea
          · have : e = k := by omega
            subst this; exact absurd hea h0
        · by_cases hek : e < k
          · rw [hcl _ e hek] at hne; exact h.zero e hek hne
          · have : e = k := by omega
            subst this; rw [hx] at hne; exact absurd rfl hne
      refine (closedInsts_runs hD ds (k + 1) _ _ (by simp only [List.length_cons] at hk; omega) rest hc).mono ?_ fun _ _ h => h
      rintro r u ⟨h1, h2, h3, h4⟩
      exact ⟨h1, by have := ht.work; simp only [List.length_cons] at *; omega, h3.trans ht.entries, h4.trans ht.pairs⟩

/--
**Every instance of a schema is made**: each has its names (`TSt.Ok` for all
of them), each definition without parameters has one, the loop doesn't end by
its fuel, and the steps are at most `maxDepth + 2` for each node of the
definitions and each entry that was charged.
-/
theorem instances_runs (hK : Known2 R S) (hf : Firsts (fun v => R.nodes[v]!.parts) first R.nodes.size) {defs : Array TDef} (hs : defs.size = R.defs.size) (hD : SameDefs R defs) {F : Facts} (hF : Facts.Ok R first S F)
    {s : LoadSt TSt} (h0 : s.data = {}) (hB : s.cost ≤ loadBudget) :
    Exec (instances R defs F) s (fun closed t => Upto R S R.nodes.size closed t.data.insts.size t ∧ closed.size = R.defs.size ∧ (∀ e, e < R.defs.size → closed[e]! ≠ 0 → (R.defs[e]!).arity = 0) ∧
        t.work ≤ s.work + R.defs.size + (maxDepth + 2) * (R.nodes.size + t.entries) + 1)
      (fun e t => e.code ≠ .outOfFuel ∧ t.work ≤ s.work + R.defs.size + (maxDepth + 2) * (R.nodes.size + t.entries) + 1 ∧ t.cost ≤ loadBudget) := by
  unfold instances
  have hc0 : Closing R 0 (Array.mkEmpty defs.size) s.data := by
    rw [h0]
    exact ⟨by simp, rfl, rfl, rfl, fun i hi => absurd hi (by simp), fun e he => absurd he (by omega), fun e he => absurd he (by omega), by simp [Compiled.made], by simp⟩
  refine Exec.bind ((closedInsts_runs hD defs.toList 0 _ s (by simp [hs]) (fun j d hj => ?_) hc0).mono ?_ fun _ _ h => h.elim)
  · rw [Nat.zero_add]; exact (getElem!_of (by rw [← Array.getElem?_toList]; exact hj)).symm
  rintro closed t ⟨h, h2, h3, h4⟩
  have hsum : total (fun j => (R.defs[j]!).count) R.defs.size 0 = R.nodes.size := by rw [← hK.good.counts]; exact (total_array TDef.count R.defs).symm
  have hU : Upto R S R.nodes.size closed 0 t := by
    refine ⟨⟨fun i hi => ?_, fun u hu => ?_, fun key u hk => ?_, fun d args i hi => ?_, fun i hi => absurd hi (by omega), fun i hi => absurd hi (by omega), fun k u hk => ?_⟩, fun u hu => ?_, h.there,
      ⟨by have := h.made; rw [hsum] at this; omega, by have := h.few; omega, by simp only [LoadSt.cost, h3, h4]; exact hB⟩⟩
    · obtain ⟨i1, i2, i3⟩ := h.insts i hi
      exact ⟨i1, by rw [i3, i2]; rfl, by rw [i3]; simp, by rw [i3]; simp⟩
    · rw [h.terms] at hu; exact absurd hu (by simp)
    · rw [h.termMap] at hk; simp at hk
    · rw [h.instMap] at hi; simp at hi
    · rw [h.termMap] at hk; simp at hk
    · rw [h.terms] at hu; exact absurd hu (by simp)
  have hl : defs.toList.length = R.defs.size := by simp [hs]
  refine Exec.bind ((expandFrom_runs (w := s.work + R.defs.size) hK hf hD hF (defs.size + loadBudget + 1) 0 t hU (Nat.zero_le _) (by omega) (by omega)).mono ?_ ?_)
  · rintro _ u ⟨h5, h6⟩
    exact Exec.pure ⟨h5, h.size, h.zero, h6⟩
  · rintro e u ⟨h5, h6, h7⟩
    exact ⟨h5, h6, h7.cost⟩

end Haus.Compiled
