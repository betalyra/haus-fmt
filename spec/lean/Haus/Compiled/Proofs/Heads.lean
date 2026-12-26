import Haus.Compiled.Proofs.Instances

/-!
# Every chain of names ends (core §9.9, §14)

`chain_ends`: from every place, the names lead to one that is no name: by the
number of the instance, as an instance's arguments are terms made before it,
and in one instance by `follow`, whose answer for the node is where it ends.
`headsFrom_takes`: `instHeads` takes each hop once, so at most four steps for
each instance, and doesn't end by its fuel.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

variable {R : Resolved} {S : Array Follow} {defs : Array TDef} {st : TSt}

/-- From `p`, `l` steps lead to `e`, which is no name and no parameter. -/
inductive Chain (R : Resolved) (defs : Array TDef) (st : TSt) : Nat → Pos → Pos → Prop
  | stop {p : Pos} : nextPos R defs st p = none → Chain R defs st 0 p p
  | step {l : Nat} {p q e : Pos} {k : Option Nat} : nextPos R defs st p = some (q, k) → Chain R defs st l q e → Chain R defs st (l + 1) p e

theorem Chain.unique {l : Nat} {p e : Pos} (h : Chain R defs st l p e) : ∀ {l' : Nat} {e' : Pos}, Chain R defs st l' p e' → l = l' ∧ e = e' := by
  induction h with
  | stop h => intro l' e' h'; cases h' with
    | stop _ => exact ⟨rfl, rfl⟩
    | step h1 _ => rw [h] at h1; cases h1
  | step h _ ih => intro l' e' h'; cases h' with
    | stop h1 => rw [h] at h1; cases h1
    | step h1 h2 => rw [h] at h1; cases h1; have := ih h2; exact ⟨by omega, this.2⟩

/-! ## One step -/

/-- What holds of the instances, all of them made. -/
structure AllMade (R : Resolved) (S : Array Follow) (defs : Array TDef) (st : TSt) : Prop where
  known : Known2 R S
  defs : SameDefs R defs
  ok : st.Ok R S st.insts.size

theorem AllMade.root (h : AllMade R S defs st) {k : Nat} (hk : k < st.insts.size) : (defs[(st.insts[k]!).d]!).root = (R.defs[(st.insts[k]!).d]!).root := (h.defs.same _ (h.ok.insts k hk).d).2.2.1

theorem AllMade.valid_root (h : AllMade R S defs st) {k : Nat} (hk : k < st.insts.size) : Valid R st ⟨(defs[(st.insts[k]!).d]!).root, k⟩ := by
  rw [h.root hk]; exact ⟨hk, h.known.good.root (h.ok.insts k hk).d⟩

theorem AllMade.next_param (_ : AllMade R S defs st) {p : Pos} {q : Nat} (hn : R.nodes[p.node]! = .param q) :
    nextPos R defs st p = some ((st.terms[(st.insts[p.inst]!).args[q]!]!).pos, none) := by unfold nextPos; rw [hn]

/-- A name leads to the type of an instance of its definition, with the terms of its arguments. -/
theorem AllMade.next_named (h : AllMade R S defs st) {p : Pos} (hp : Valid R st p) {e : Nat} {args : Array Nat} (hn : R.nodes[p.node]! = .named e args) :
    ∃ k, nextPos R defs st p = some (⟨(defs[(st.insts[k]!).d]!).root, k⟩, some k) ∧ (st.insts[p.inst]!).refs[p.node - (R.defs[(st.insts[p.inst]!).d]!).base]! = k + 1 ∧ k < st.insts.size ∧ (st.insts[k]!).d = e ∧
      (st.insts[k]!).args.size = args.size ∧ ∀ j, j < args.size → TermAt R S st p.inst (st.insts[p.inst]!).refs args[j]! (st.insts[k]!).args[j]! := by
  obtain ⟨k, h1, h2⟩ := h.ok.done p.inst hp.1 (p.node + 1) p.node hp.2 (Nat.lt_succ_self _) e args hn
  refine ⟨k, ?_, h1, h2⟩
  unfold nextPos
  rw [hn]
  simp only [(h.defs.same _ (h.ok.insts _ hp.1).d).1, h1, Nat.add_sub_cancel]

theorem AllMade.next_none (_ : AllMade R S defs st) {p : Pos} (h1 : ∀ q, R.nodes[p.node]! ≠ .param q) (h2 : ∀ e args, R.nodes[p.node]! ≠ .named e args) : nextPos R defs st p = none := by
  unfold nextPos
  split
  · next hn => exact absurd hn (h1 _)
  · next hn => exact absurd hn (h2 _ _)
  · rfl

/-- One step goes from a place to a place, with as many `Secret`s around it. -/
theorem AllMade.next_ok (h : AllMade R S defs st) {p q : Pos} {k : Option Nat} (hp : Valid R st p) (hn : nextPos R defs st p = some (q, k)) :
    Valid R st q ∧ secOf S st q = secOf S st p ∧ (k = none → ∀ i, R.nodes[q.node]! ≠ .param i) ∧ ∀ j, k = some j → j < st.insts.size ∧ q = ⟨(defs[(st.insts[j]!).d]!).root, j⟩ := by
  have hi := h.ok.insts _ hp.1
  have hvn := h.known.good.inside hi.d hp.2
  cases hnode : R.nodes[p.node]! with
  | param i =>
    rw [h.next_param hnode] at hn; cases hn
    have hlt := hi.args _ (mem_args (by rw [hi.arity]; exact (h.known.good.node hi.d hp.2).param i hnode))
    have ht := h.ok.terms _ hlt
    refine ⟨ht.valid, ?_, fun _ j => ?_, nofun⟩
    · rw [← ht.secrets]; exact (sec_param h.known hvn hnode).symm
    · obtain ⟨key, _, hf⟩ := ht.key; exact hf.no_param
  | named e args =>
    obtain ⟨j, h1, _, h3, h4, h5, h6⟩ := h.next_named hp hnode
    rw [h1] at hn; cases hn
    refine ⟨h.valid_root h3, ?_, nofun, fun j' hj => by cases hj; exact ⟨h3, rfl⟩⟩
    rw [h.root h3]
    exact sec_named h.known hi hp hnode (h.ok.secrets _ hp.1 _ hp.2) h4 fun j hj => (h6 j hj).secrets
  | _ => rw [h.next_none (by simp [hnode]) (by simp [hnode])] at hn; cases hn

theorem AllMade.chain_ok (h : AllMade R S defs st) {l : Nat} {p e : Pos} (hc : Chain R defs st l p e) : Valid R st p → Valid R st e ∧ secOf S st e = secOf S st p := by
  induction hc with
  | stop _ => exact fun hp => ⟨hp, rfl⟩
  | step hn _ ih => intro hp; have := h.next_ok hp hn; have h2 := ih this.1; exact ⟨h2.1, h2.2.trans this.2.1⟩

/-! ## Every chain ends -/

/-- The same node, or two that hold no members. -/
def SameHeld (R : Resolved) (a b : Nat) : Prop := a = b ∨ ((R.nodes[a]!).members = [] ∧ (R.nodes[b]!).members = [])

theorem SameHeld.trans {a b c : Nat} (h : SameHeld R a b) (h' : SameHeld R b c) : SameHeld R a c := by
  rcases h with rfl | h
  · exact h'
  · rcases h' with rfl | h'
    · exact .inr h
    · exact .inr ⟨h.1, h'.2⟩

/-- A node's term leads where the node leads. -/
theorem AllMade.term_chain (h : AllMade R S defs st) {i a t l : Nat} {e : Pos} (hv : Valid R st ⟨a, i⟩) (ht : TermAt R S st i (st.insts[i]!).refs a t) (hc : Chain R defs st l ⟨a, i⟩ e) :
    ∃ l' e', Chain R defs st l' (st.terms[t]!).pos e' ∧ SameHeld R e.node e'.node := by
  rcases ht.same with ⟨q, hn, rfl⟩ | ⟨key, hk, hf, href⟩
  · -- A parameter leads to the term.
    cases hc with
    | stop h1 => rw [h.next_param (p := ⟨a, i⟩) hn] at h1; cases h1
    | step h1 h2 => rw [h.next_param (p := ⟨a, i⟩) hn] at h1; cases h1; exact ⟨_, _, h2, .inl rfl⟩
  · have hto := h.ok.terms t ht.lt
    have hf' := (h.ok.map key t hk).fits
    -- A node that is no name ends its chain, as its term does.
    have plain : (∀ d args, R.nodes[a]! ≠ .named d args) → (∀ d args, R.nodes[(st.terms[t]!).pos.node]! ≠ .named d args) → SameHeld R a (st.terms[t]!).pos.node →
        ∃ l' e', Chain R defs st l' (st.terms[t]!).pos e' ∧ SameHeld R e.node e'.node := fun h1 h2 h3 => by
      have n1 := h.next_none (p := ⟨a, i⟩) (fun _ => hf.no_param) h1
      cases hc with
      | stop _ => exact ⟨0, _, .stop (h.next_none (fun _ => hf'.no_param) h2), h3⟩
      | step h4 _ => rw [n1] at h4; cases h4
    cases key with
    | inst k =>
      obtain ⟨d, args, hn⟩ := hf
      obtain ⟨j, j1, j2, j3⟩ := h.next_named hv hn
      have : j = k := by have := href k rfl; simp only at j2; omega
      subst this
      -- The term is a name of the same instance.
      have hr := h.ok.names j t hk hto.valid.1
      obtain ⟨d', args', hnt⟩ := hf'
      obtain ⟨j', k1, k2, k3⟩ := h.next_named hto.valid hnt
      have : j' = j := by omega
      subst this
      cases hc with
      | stop h1 => rw [j1] at h1; cases h1
      | step h1 h2 => rw [j1] at h1; cases h1; exact ⟨_, _, .step k1 h2, .inl rfl⟩
    | prim p =>
      simp only [Fits] at hf hf'
      exact plain (by simp [hf]) (by simp [hf']) (.inr (by simp [hf, hf', Node.members]))
    | wrap w b =>
      obtain ⟨x, hf⟩ := hf; obtain ⟨y, hf'⟩ := hf'
      exact plain (by simp [hf]) (by simp [hf']) (.inr (by simp [hf, hf', Node.members]))
    | result b c =>
      obtain ⟨x, x', hf⟩ := hf; obtain ⟨y, y', hf'⟩ := hf'
      exact plain (by simp [hf]) (by simp [hf']) (.inr (by simp [hf, hf', Node.members]))
    | inline u args =>
      refine plain ?_ ?_ (.inl (hf.1.trans hf'.1.symm))
      · rcases hf.2 with ⟨c, ms, h⟩ | ⟨c, ms, h⟩ <;> simp [h]
      · rcases hf'.2 with ⟨c, ms, h⟩ | ⟨c, ms, h⟩ <;> simp [h]

/-- Where the names of a node lead, by what `follow` says of it: to its answer, or to where the argument leads. -/
theorem AllMade.follow_chain (h : AllMade R S defs st) {v : Nat} {f : Follow} (hf : Followed R false v f) : ∀ {i : Nat}, Valid R st ⟨v, i⟩ →
    (f.param = none → ∃ l e, Chain R defs st l ⟨v, i⟩ e ∧ SameHeld R f.node e.node) ∧
    (∀ q, f.param = some q → ∀ l e, Chain R defs st l (st.terms[(st.insts[i]!).args[q]!]!).pos e → ∃ l' e', Chain R defs st l' ⟨v, i⟩ e' ∧ SameHeld R e.node e'.node) := by
  induction hf with
  | @param v q hn =>
    intro i hv
    refine ⟨nofun, fun q' hq l e hc => ?_⟩
    cases hq
    exact ⟨_, _, .step (h.next_param (p := ⟨v, i⟩) hn) hc, .inl rfl⟩
  | @ends v d args f hn _ hp ih =>
    intro i hv
    obtain ⟨k, k1, _, k3, k4, _⟩ := h.next_named hv hn
    have hr := h.valid_root k3
    have e : (defs[(st.insts[k]!).d]!).root = (R.defs[d]!).root := by rw [h.root k3, k4]
    rw [e] at hr k1
    obtain ⟨l, e, hc, ha⟩ := (ih hr).1 hp
    exact ⟨fun _ => ⟨_, e, .step k1 hc, ha⟩, fun q hq => by rw [hp] at hq; cases hq⟩
  | @arg v d q args f g hn hroot hp _ ih1 ih2 =>
    intro i hv
    have hi := h.ok.insts i hv.1
    have hne := (h.known.good.node hi.d hv.2).named d args hn
    obtain ⟨k, k1, _, k3, k4, k5, k6⟩ := h.next_named hv hn
    have hr := h.valid_root k3
    have e : (defs[(st.insts[k]!).d]!).root = (R.defs[d]!).root := by rw [h.root k3, k4]
    rw [e] at hr k1
    have hq : q < args.size := by rw [hne.2]; exact followed_param h.known.good hroot hne.1 (h.known.good.root hne.1) hp
    have hva : Valid R st ⟨args[q]!, i⟩ := ⟨hv.1, (h.known.good.part hi.d hv.2 (by rw [hn]; simpa [Node.parts] using mem_args hq)).1⟩
    -- From where the argument ends to where the name does.
    have go : ∀ l e, Chain R defs st l ⟨args[q]!, i⟩ e → ∃ l' e', Chain R defs st l' ⟨v, i⟩ e' ∧ SameHeld R e.node e'.node := fun l e hc => by
      obtain ⟨l1, e1, c1, a1⟩ := h.term_chain hva (k6 q hq) hc
      obtain ⟨l2, e2, c2, a2⟩ := (ih1 hr).2 q hp l1 e1 c1
      exact ⟨_, e2, .step k1 c2, a1.trans a2⟩
    refine ⟨fun hg => ?_, fun j hg l e hc => ?_⟩
    · obtain ⟨l, e, c, a⟩ := (ih2 hva).1 hg
      obtain ⟨l', e', c', a'⟩ := go l e c
      exact ⟨l', e', c', a.trans a'⟩
    · obtain ⟨l1, e1, c1, a1⟩ := (ih2 hva).2 j hg l e hc
      obtain ⟨l', e', c', a'⟩ := go l1 e1 c1
      exact ⟨l', e', c', a1.trans a'⟩
  | secret ht => cases ht
  | here h1 h2 _ => intro i hv; exact ⟨fun _ => ⟨0, _, .stop (h.next_none h1 h2), .inl rfl⟩, nofun⟩

/-- **Every chain of names ends.** -/
theorem AllMade.chain_ends (h : AllMade R S defs st) {heads : Array Follow} (hh : ∀ v, v < R.nodes.size → Followed R false v heads[v]!) : ∀ (i v : Nat), Valid R st ⟨v, i⟩ →
    ∃ l e, Chain R defs st l ⟨v, i⟩ e := by
  intro i
  induction i using Nat.strongRecOn with
  | ind i ih =>
    intro v hv
    have hi := h.ok.insts i hv.1
    obtain ⟨h1, h2⟩ := h.follow_chain (hh v (h.known.good.inside hi.d hv.2)) hv
    cases hp : (heads[v]!).param with
    | none => obtain ⟨l, e, c, _⟩ := h1 hp; exact ⟨l, e, c⟩
    | some q =>
      have hq := followed_param h.known.good (hh v (h.known.good.inside hi.d hv.2)) hi.d hv.2 hp
      have hmem := mem_args (args := (st.insts[i]!).args) (by rw [hi.arity]; exact hq)
      have hlt := hi.args _ hmem
      have hto := h.ok.terms _ hlt
      obtain ⟨key, hk, hf⟩ := hto.key
      -- The argument is a term: a name of an instance before this one, or no name.
      have : ∃ l e, Chain R defs st l (st.terms[(st.insts[i]!).args[q]!]!).pos e := by
        by_cases hx : ∃ k, key = .inst k
        · obtain ⟨k, rfl⟩ := hx
          obtain ⟨d, args, hn⟩ := hf
          obtain ⟨j, j1, j2, j3, _⟩ := h.next_named hto.valid hn
          have hr := h.ok.names k _ hk hto.valid.1
          have : j = k := by omega
          subst this
          obtain ⟨l, e, c⟩ := ih j (hi.old _ hmem j hk) _ (h.valid_root j3)
          exact ⟨_, e, .step j1 c⟩
        · refine ⟨0, _, .stop (h.next_none (fun _ => hf.no_param) fun d args hn => ?_)⟩
          cases key with
          | inst k => exact hx ⟨k, rfl⟩
          | prim => simp only [Fits] at hf; rw [hn] at hf; cases hf
          | wrap => obtain ⟨_, hf⟩ := hf; rw [hn] at hf; cases hf
          | result => obtain ⟨_, _, hf⟩ := hf; rw [hn] at hf; cases hf
          | inline => rcases hf.2 with ⟨_, _, hf⟩ | ⟨_, _, hf⟩ <;> (rw [hn] at hf; cases hf)
      obtain ⟨l, e, c⟩ := this
      obtain ⟨l', e', c', _⟩ := h2 q hp l e c
      exact ⟨l', e', c'⟩

/-! ## The ends are worked out once -/

/-- The place of the type of an instance. -/
def rootOf (defs : Array TDef) (st : TSt) (k : Nat) : Pos := ⟨(defs[(st.insts[k]!).d]!).root, k⟩

/-- What is known of the ends so far. -/
def HeadsOk (R : Resolved) (defs : Array TDef) (st : TSt) (heads : Array (Option Pos)) : Prop :=
  heads.size = st.insts.size ∧ ∀ k p, k < st.insts.size → heads[k]! = some p → ∃ l, Chain R defs st l (rootOf defs st k) p

/-- How many instances are neither done nor on the path. -/
def free (heads : Array (Option Pos)) (path : List Nat) (n : Nat) : Nat := total (fun j => if heads[j]! = none ∧ j ∉ path then 1 else 0) n 0

theorem free_push {heads : Array (Option Pos)} {path : List Nat} {n k : Nat} (hk : k < n) (h : heads[k]! = none) (hp : k ∉ path) : free heads (path ++ [k]) n + 1 = free heads path n := by
  unfold free
  have := total_set (f := fun j => if heads[j]! = none ∧ j ∉ path then 1 else 0) (f' := fun j => if heads[j]! = none ∧ j ∉ path ++ [k] then 1 else 0) (u := k)
    (fun j hj => by simp [hj]) n 0 (Nat.zero_le _) (by omega)
  simp only [h, hp, not_false_eq_true, and_self, ite_true, List.mem_append, List.mem_singleton, or_true, not_true_eq_false, and_false, ite_false] at this
  simp only [List.mem_append, List.mem_singleton]
  omega

/-- The rounds that a place takes until the next instance: a parameter leads to a term first. -/
def slow (R : Resolved) (p : Pos) : Nat := match R.nodes[p.node]! with
  | .param _ => 2
  | _ => 1

theorem slow_bounds (R : Resolved) (p : Pos) : 1 ≤ slow R p ∧ slow R p ≤ 2 := by unfold slow; split <;> omega

theorem chain_spends {σ : Type} (h : AllMade R S defs st) {heads : Array (Option Pos)} (hh : HeadsOk R defs st heads) : ∀ (m : Nat) (path : Array Nat) (cur : Pos) (l : Nat) (e : Pos),
    Valid R st cur → Chain R defs st l cur e → (∀ k ∈ path.toList, k < st.insts.size ∧ heads[k]! = none ∧ ∃ l', l ≤ l' ∧ Chain R defs st l' (rootOf defs st k) e) →
    2 * free heads path.toList st.insts.size + slow R cur ≤ m →
    Spends (chain R defs st heads m path cur : M σ _) (2 * free heads path.toList st.insts.size + slow R cur) (fun r => 2 * free heads r.1.toList st.insts.size) fun r =>
      r.2 = e ∧ (∀ k ∈ path.toList, k ∈ r.1.toList) ∧ (∀ k ∈ r.1.toList, k < st.insts.size ∧ heads[k]! = none ∧ ∃ l', Chain R defs st l' (rootOf defs st k) e) ∧
      free heads r.1.toList st.insts.size + r.1.size = free heads path.toList st.insts.size + path.size
  | 0, _, cur, _, _, _, _, _, hm => by have := (slow_bounds R cur).1; omega
  | m + 1, path, cur, l, e, hv, hc, hp, hm => by
    have hsl := slow_bounds R cur
    have here : ∀ k ∈ path.toList, k < st.insts.size ∧ heads[k]! = none ∧ ∃ l', Chain R defs st l' (rootOf defs st k) e := fun k hk => by
      obtain ⟨h1, h2, l', _, h3⟩ := hp k hk; exact ⟨h1, h2, l', h3⟩
    unfold Compiled.chain
    cases hc with
    | stop hn =>
      rw [hn]
      exact Spends.mono (g := fun r : Array Nat × Pos => 2 * free heads r.1.toList st.insts.size) (Spends.tick (m := 2 * free heads path.toList st.insts.size) (.pure ⟨rfl, fun _ h => h, here, rfl⟩ (Nat.le_refl _))) (by omega) fun _ h => ⟨h, by omega⟩
    | @step l0 _ q _ k hn hc' =>
      rw [hn]
      obtain ⟨n1, _, n3, n4⟩ := h.next_ok hv hn
      cases k with
      | none =>
        -- A parameter: its term is none.
        have s1 : slow R cur = 2 := by
          cases hnode : R.nodes[cur.node]! with
          | param q => unfold slow; rw [hnode]
          | named d args => obtain ⟨j, hj, _⟩ := h.next_named hv hnode; rw [hj] at hn; cases hn
          | _ => rw [h.next_none (by simp [hnode]) (by simp [hnode])] at hn; cases hn
        have s2 : slow R q = 1 := by
          have := n3 rfl
          unfold slow; split
          · next hq => exact absurd hq (this _)
          · rfl
        exact (Spends.tick (chain_spends h hh m path q l0 e n1 hc' (fun k hk => by obtain ⟨h1, h2, l', h3, h4⟩ := hp k hk; exact ⟨h1, h2, l', by omega, h4⟩) (by omega))).mono (by omega)
          fun _ h => ⟨h, by omega⟩
      | some j =>
        obtain ⟨j1, j2⟩ := n4 j rfl
        have j2 : q = rootOf defs st j := j2
        dsimp only
        cases hj : heads[j]! with
        | some p =>
          obtain ⟨l1, c1⟩ := hh.2 j p j1 hj
          have : e = p := (hc'.unique (j2 ▸ c1)).2
          exact Spends.mono (g := fun r : Array Nat × Pos => 2 * free heads r.1.toList st.insts.size) (Spends.tick (m := 2 * free heads path.toList st.insts.size) (.pure ⟨this.symm, fun _ h => h, here, rfl⟩ (Nat.le_refl _))) (by omega) fun _ h => ⟨h, by omega⟩
        | none =>
          have hnew : j ∉ path.toList := fun hmem => by
            obtain ⟨_, _, l', h3, h4⟩ := hp j hmem
            have := (hc'.unique (j2 ▸ h4)).1; omega
          have hf := free_push j1 hj hnew
          have hl : (path.push j).toList = path.toList ++ [j] := by simp
          have sq := slow_bounds R q
          refine (Spends.tick (chain_spends h hh m (path.push j) q l0 e n1 hc' (fun k hk => ?_) (by rw [hl]; omega))).mono (by rw [hl]; omega) fun r hr => ⟨⟨hr.1, fun k hk => hr.2.1 k (by rw [hl]; simp [hk]), hr.2.2.1, ?_⟩, by rw [hl]; omega⟩
          · rw [hl] at hk
            rcases List.mem_append.mp hk with hk | hk
            · obtain ⟨h1, h2, l', h3, h4⟩ := hp k hk; exact ⟨h1, h2, l', by omega, h4⟩
            · cases List.mem_singleton.mp hk; exact ⟨j1, hj, l0, Nat.le_refl _, j2 ▸ hc'⟩
          · have := hr.2.2.2; rw [hl] at this; rw [Array.size_push] at this; omega

theorem setHeads_get (p : Pos) (path : List Nat) : ∀ (heads : Array (Option Pos)) (j : Nat), j < heads.size →
    (path.foldl (fun heads k => heads.set! k (some p)) heads)[j]! = if j ∈ path then some p else heads[j]! := by
  induction path with
  | nil => intro heads j _; simp
  | cons k path ih =>
    intro heads j hj
    rw [List.foldl_cons, ih _ _ (by simpa using hj)]
    by_cases hjk : j = k
    · subst hjk; simp [hj]
    · have : (heads.set! k (some p))[j]! = heads[j]! := by
        simp only [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, Array.set!_eq_setIfInBounds]
        rw [Array.getElem?_setIfInBounds_ne (Ne.symm hjk)]
      rw [this]; simp [hjk]

theorem setHeads_size (p : Pos) (path : List Nat) : ∀ (heads : Array (Option Pos)), (path.foldl (fun heads k => heads.set! k (some p)) heads).size = heads.size := by
  induction path with
  | nil => intro _; rfl
  | cons k path ih => intro heads; rw [List.foldl_cons, ih]; simp

theorem free_le (heads : Array (Option Pos)) (path : List Nat) (n : Nat) : free heads path n ≤ n := by
  refine Nat.le_trans (total_le (g := fun _ => 1) _ _ fun u _ _ => ?_) (by rw [total_const]; omega)
  split <;> omega

theorem headsFrom_takes {σ : Type} (h : AllMade R S defs st) {F : Array Follow} (hF : ∀ v, v < R.nodes.size → Followed R false v F[v]!) : ∀ (m i : Nat) (heads : Array (Option Pos)),
    i + m = st.insts.size → HeadsOk R defs st heads → (∀ k, k < i → heads[k]! ≠ none) →
    StepsLe (headsFrom R defs st m i heads : M σ _) (m + 3 * free heads [] st.insts.size) fun r => HeadsOk R defs st r ∧ ∀ k, k < st.insts.size → r[k]! ≠ none
  | 0, i, heads, hi, hh, hd => .pure ⟨hh, fun k hk => hd k (by omega)⟩
  | m + 1, i, heads, hi, hh, hd => by
    have hlt : i < st.insts.size := by omega
    unfold headsFrom
    refine StepsLe.le (StepsLe.tick (m := m + 3 * free heads [] st.insts.size) ?_) (by omega)
    split
    · next hs =>
      refine headsFrom_takes h hF m (i + 1) heads (by omega) hh fun k hk => ?_
      by_cases hki : k = i
      · subst hki; intro h0; rw [h0] at hs; cases hs
      · exact hd k (by omega)
    · next hs =>
      have h0 : heads[i]! = none := by simpa using hs
      obtain ⟨l, e, hc⟩ := h.chain_ends hF i _ (h.valid_root hlt)
      have f0 := free_push (path := []) hlt h0 (by simp)
      have hle := free_le heads [] st.insts.size
      have sl := slow_bounds R (rootOf defs st i)
      have e1 : (#[i] : Array Nat).toList = [] ++ [i] := rfl
      refine Spends.takes (g := fun _ => 0) (Spends.mono (g := fun _ => 0) ((chain_spends h hh (2 * st.insts.size + 2) #[i] (rootOf defs st i) l e (h.valid_root hlt) hc
        (fun k hk => by rw [e1] at hk; have : k = i := by simpa using hk
                        subst this; exact ⟨hlt, h0, l, Nat.le_refl _, hc⟩) (by rw [e1]; omega)).bind (m := m + free heads [] st.insts.size) (h := fun _ => 0) fun r hr => ?_)
        (by rw [e1]; omega) fun _ h => ⟨h, by rw [e1]; omega⟩)
      obtain ⟨r1, r2, r3, r4⟩ := hr
      rw [e1] at r4
      have r4 : free heads r.1.toList st.insts.size + r.1.size = free heads [] st.insts.size := by simp only [List.size_toArray, List.length_singleton] at r4; omega
      have get := fun j (hj : j < st.insts.size) => setHeads_get r.2 r.1.toList heads j (by rw [hh.1]; exact hj)
      have hfold : r.1.foldl (fun heads k => heads.set! k (some r.2)) heads = r.1.toList.foldl (fun heads k => heads.set! k (some r.2)) heads := by rw [Array.foldl_toList]
      have ih := headsFrom_takes (σ := σ) h hF m (i + 1) (r.1.toList.foldl (fun heads k => heads.set! k (some r.2)) heads) (by omega) ⟨by rw [setHeads_size]; exact hh.1, fun k p hk hp => ?_⟩ fun k hk => ?_
      · have hfree : free (r.1.toList.foldl (fun heads k => heads.set! k (some r.2)) heads) [] st.insts.size = free heads r.1.toList st.insts.size := by
          unfold free
          have : ∀ u, u < st.insts.size → (if (r.1.toList.foldl (fun heads k => heads.set! k (some r.2)) heads)[u]! = none ∧ u ∉ ([] : List Nat) then 1 else 0) = if heads[u]! = none ∧ u ∉ r.1.toList then 1 else 0 := fun u hu => by
            rw [get u hu]; by_cases hm : u ∈ r.1.toList <;> simp [hm]
          exact Nat.le_antisymm (total_le _ _ fun u _ hu => Nat.le_of_eq (this u (by omega))) (total_le _ _ fun u _ hu => Nat.le_of_eq (this u (by omega)).symm)
        dsimp only
        rw [hfold]
        rw [hfree] at ih
        exact ((StepsLe.tick ih).spends 0).mono (by omega) fun _ h => ⟨h, by omega⟩
      · rw [get k hk] at hp
        split at hp
        · next hm => cases hp; obtain ⟨_, _, l', h3⟩ := r3 k hm; exact ⟨l', r1 ▸ h3⟩
        · exact hh.2 k p hk hp
      · rw [get k (by omega)]
        split
        · simp
        · next hm =>
          by_cases hki : k = i
          · subst hki; exact absurd (r2 k (by rw [e1]; simp)) hm
          · exact hd k (by omega)

/-- What `instHeads` leaves: every instance has the end of its chain. -/
structure Headed (R : Resolved) (defs : Array TDef) (st st' : TSt) : Prop where
  terms : st'.terms = st.terms
  insts : st'.insts.size = st.insts.size
  same : ∀ k : Nat, (st'.insts[k]!).d = (st.insts[k]!).d ∧ (st'.insts[k]!).args = (st.insts[k]!).args ∧ (st'.insts[k]!).refs = (st.insts[k]!).refs
  heads : ∀ k : Nat, k < st.insts.size → ∃ l, Chain R defs st l (rootOf defs st k) (st'.insts[k]!).head

theorem instHeads_runs {s : LoadSt TSt} (h : AllMade R S defs s.data) {F : Array Follow} (hF : ∀ v, v < R.nodes.size → Followed R false v F[v]!) :
    Exec (instHeads R defs) s (fun _ t => Headed R defs s.data t.data ∧ t.work ≤ s.work + 5 * s.data.insts.size ∧ t.entries = s.entries ∧ t.pairs = s.pairs)
      (fun e t => e.code ≠ .outOfFuel ∧ t.work ≤ s.work + 5 * s.data.insts.size ∧ t.entries = s.entries ∧ t.pairs = s.pairs) := by
  unfold instHeads
  refine Exec.get ?_
  dsimp only
  have h0 : ∀ k : Nat, (Array.replicate s.data.insts.size (none : Option Pos))[k]! = none := fun k => by
    simp only [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, Array.getElem?_replicate]
    split <;> rfl
  have hle := free_le (Array.replicate s.data.insts.size none) [] s.data.insts.size
  refine Exec.takes (headsFrom_takes h hF _ 0 _ (Nat.zero_add _) ⟨by simp, fun k p _ hk => by rw [h0] at hk; cases hk⟩ fun k hk => absurd hk (by omega))
    (fun e t h1 h2 => ⟨h1, by have := h2.work; omega, h2.entries, h2.pairs⟩) fun heads t ⟨⟨h1, h2⟩, h3⟩ ht => ?_
  refine Exec.tick fun u hu => ?_
  show Headed R defs s.data { u.data with insts := u.data.insts.mapIdx fun i x => { x with head := (heads[i]!).getD default } } ∧ u.work ≤ _ ∧ u.entries = _ ∧ u.pairs = _
  rw [hu.data, ht.data]
  have get : ∀ k, k < s.data.insts.size → (s.data.insts.mapIdx fun i x => { x with head := (heads[i]!).getD default })[k]! = { s.data.insts[k]! with head := (heads[k]!).getD default } := fun k hk => by
    rw [getElem!_pos _ k (by simpa using hk), getElem!_pos s.data.insts k hk]; simp
  refine ⟨⟨rfl, by simp, fun k => ?_, fun k hk => ?_⟩, by have := hu.work; have := ht.work; omega, hu.entries.trans ht.entries, hu.pairs.trans ht.pairs⟩
  · by_cases hk : k < s.data.insts.size
    · dsimp only; rw [get k hk]; exact ⟨rfl, rfl, rfl⟩
    · dsimp only; rw [getElem!_neg _ k (by simpa using hk), getElem!_neg s.data.insts k hk]; exact ⟨rfl, rfl, rfl⟩
  · dsimp only; rw [get k hk]
    cases hp : heads[k]! with
    | none => exact absurd hp (h3 k hk)
    | some p => exact h2 k p hk hp

end Haus.Compiled
