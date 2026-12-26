import Haus.Compiled.Proofs.Heads

/-!
# Copying the members (core §14, "Members")

`members_takes`: every member stands at a place that is there, in its own
definition or in the instance it was copied from (`ShapeOk`); and the steps
are at most those for the members as written and the sizes that were charged,
as a spread copies as many as `sizes` counted (`Fewer`).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

variable {σ : Type} {R : Resolved} {S : Array Follow} {defs : Array TDef} {st : TSt}

/-- Where a member of a node of the definition `k` stands: there, or in the instance `env`. -/
def Home (R : Resolved) (insts : Array Inst) (k : Nat) (env : Option Nat) (ty : Nat) : Prop := match env with
  | none => (R.defs[k]!).Has ty
  | some i => i < insts.size ∧ (R.defs[(insts[i]!).d]!).Has ty

/-- What holds of the members of a node of the definition `k`. -/
def ShapeOk (R : Resolved) (insts : Array Inst) (k : Nat) : Shape → Prop
  | .none => True
  | .record _ fs index _ => (∀ f ∈ fs, Home R insts k f.env f.ty) ∧ ∀ (key v : Nat), index[key]? = some v → v < fs.size
  | .variant _ cs _ => ∀ c ∈ cs, (c.recordCase = true → c.args.size = 1) ∧ ∀ a ∈ c.args, Home R insts k c.env a

/-- How many members a node holds. -/
def Shape.len : Shape → Nat
  | .none => 0
  | .record _ fs _ _ => fs.size
  | .variant _ cs _ => cs.size

/-- The arguments of a case that is written where it stands; a copied one shares those of the case it was copied from. -/
def CCase.own (c : CCase) : Nat := if c.env.isSome then 0 else c.args.size

/-- The arguments of the cases that are written in a node. -/
def Shape.own : Shape → Nat
  | .variant _ cs _ => (cs.toList.map CCase.own).sum
  | _ => 0

/-- What the copying is done with. -/
structure Copying.Ok (R : Resolved) (F : Array Follow) (K : Copying) : Prop where
  nodes : K.R = R
  good : R.Good
  defs : SameDefs R K.defs
  heads : K.heads = F
  /-- A definition that can be spread leads to a place that is there, the one that `sizes` counted the members of. -/
  head : ∀ e, e < R.defs.size → (R.defs[e]!).arity = 0 → (K.head e).inst < K.insts.size ∧ (R.defs[(K.insts[(K.head e).inst]!).d]!).Has (K.head e).node ∧
    SameHeld R (F[(R.defs[e]!).root]!).node (K.head e).node

/-- What holds of the members of the nodes that are done: `count` has the numbers that `sizes` had then. -/
structure Fewer (R : Resolved) (insts : Array Inst) (shapes : Array Shape) (count : Array Nat) : Prop where
  size : shapes.size = R.nodes.size
  counts : count.size = R.nodes.size
  ok : ∀ k, k < R.defs.size → ∀ v, (R.defs[k]!).Has v → ShapeOk R insts k shapes[v]!
  few : ∀ v : Nat, (shapes[v]!).len ≤ count[v]!
  none : ∀ v : Nat, (R.nodes[v]!).members = [] → (shapes[v]!).len = 0
  own : ∀ v : Nat, (shapes[v]!).own ≤ (R.nodes[v]!).parts.length

/-- The members of a definition's node, as written: their types are its nodes, and what they spread is there. -/
def Written (R : Resolved) (k : Nat) (ms : List Member) : Prop := ∀ m ∈ ms, (∀ a ∈ m.parts, (R.defs[k]!).Has a) ∧ ∀ e off, m = .spread e off → e < R.defs.size ∧ (R.defs[e]!).arity = 0

/-- Only a definition that is there has nodes. -/
theorem has_lt {d v : Nat} (h : (R.defs[d]!).Has v) : d < R.defs.size := by
  refine Decidable.byContradiction fun hc => ?_
  have e : R.defs[d]! = default := getElem!_neg R.defs d hc
  rw [e] at h
  have h1 : 0 ≤ v := h.1
  have h2 : v < 0 + 0 := h.2
  omega

theorem StepsLe.warned {w : Warning} {k : Nat} : StepsLe (Compiled.warn w : M σ Unit) k fun _ => True := fun _ => ⟨trivial, ⟨Nat.le_add_right _ _, rfl, rfl, rfl⟩⟩

theorem dropped_takes (K : Copying) (d : TDef) (m : Member) : StepsLe (K.dropped d m : M σ Unit) 0 fun _ => True := by
  unfold Copying.dropped
  split
  · exact .ite .warned (.pure trivial)
  · exact .pure trivial

/-! ## A record -/

structure Fields.Ok (R : Resolved) (insts : Array Inst) (k : Nat) (st : Fields) : Prop where
  home : ∀ f ∈ st.fields, Home R insts k f.env f.ty
  index : ∀ (key v : Nat), st.index[key]? = some v → v < st.fields.size

theorem addFields_takes {insts : Array Inst} {k : Nat} (d : TDef) (off : Nat) : ∀ (fs : List CField) (st : Fields), st.Ok R insts k → (∀ f ∈ fs, Home R insts k f.env f.ty) →
    StepsLe (addFields d off fs st : M σ Fields) fs.length fun st' => st'.Ok R insts k ∧ st'.fields.size = st.fields.size + fs.length
  | [], st, h, _ => .pure ⟨h, rfl⟩
  | f :: fs, st, h, hf => by
    unfold addFields
    refine (StepsLe.tick (m := fs.length) (StepsLe.ite (StepsLe.throw (by simp)) ?_)).le (by simp; omega)
    refine (addFields_takes d off fs _ ⟨fun g hg => ?_, fun key v hv => ?_⟩ fun g hg => hf g (List.mem_cons_of_mem _ hg)).imp fun st' h' => ⟨h'.1, by rw [h'.2]; simp; omega⟩
    · rcases Array.mem_push.mp hg with hg | rfl
      · exact h.home g hg
      · exact hf g List.mem_cons_self
    · dsimp only at hv ⊢
      rw [Array.size_push]
      rw [Std.HashMap.getElem?_insert] at hv
      split at hv
      · cases hv; omega
      · have := h.index key v hv; omega

/-- How many members `m` stands for. -/
def lenOf (K : Copying) (shapes : Array Shape) : Member → Nat
  | .spread e _ => (shapes[(K.head e).node]!).len
  | _ => 1

theorem fields_ok {F : Array Follow} {K : Copying} (hK : K.Ok R F) {shapes : Array Shape} {count : Array Nat} (hF : Fewer R K.insts shapes count) {k : Nat} (d : TDef) {m : Member}
    (h1 : ∀ a ∈ m.parts, (R.defs[k]!).Has a) (h2 : ∀ e off, m = .spread e off → e < R.defs.size ∧ (R.defs[e]!).arity = 0) :
    (∀ f ∈ (K.fields d shapes m).1, Home R K.insts k f.env f.ty) ∧ (K.fields d shapes m).1.size ≤ lenOf K shapes m := by
  cases m with
  | field sym key opt ty dep => exact ⟨fun f hf => by simp only [Copying.fields, List.mem_toArray, List.mem_singleton] at hf; subst hf; exact h1 ty (by simp [Member.parts]), Nat.le_refl _⟩
  | case => exact ⟨fun f hf => by simp [Copying.fields] at hf, Nat.zero_le _⟩
  | spread e off =>
    obtain ⟨e1, e2⟩ := h2 e off rfl
    obtain ⟨g1, g2, _⟩ := hK.head e e1 e2
    have hs := hF.ok _ (has_lt g2) _ g2
    simp only [Copying.fields, lenOf]
    split
    · next cl fs ix rq hsh =>
      rw [hsh] at hs ⊢
      refine ⟨fun f hf => ?_, by simp [Shape.len]⟩
      obtain ⟨g, hg, rfl⟩ := Array.mem_map.mp hf
      have := hs.1 g hg
      cases he : g.env with
      | none => rw [he] at this; exact ⟨g1, this⟩
      | some i => rw [he] at this; exact this
    · exact ⟨fun f hf => by simp at hf, Nat.zero_le _⟩

theorem record_takes {F : Array Follow} {K : Copying} (hK : K.Ok R F) {shapes : Array Shape} {count : Array Nat} (hF : Fewer R K.insts shapes count) {k : Nat} (d : TDef) : ∀ (ms : List Member) (st : Fields),
    st.Ok R K.insts k → Written R k ms → StepsLe (K.record d shapes ms st : M σ Fields) (ms.length + (ms.map (lenOf K shapes)).sum) fun st' =>
      st'.Ok R K.insts k ∧ st'.fields.size ≤ st.fields.size + (ms.map (lenOf K shapes)).sum
  | [], st, h, _ => .pure ⟨h, by simp⟩
  | m :: ms, st, h, hw => by
    obtain ⟨w1, w2⟩ := hw m List.mem_cons_self
    obtain ⟨f1, f2⟩ := fields_ok hK hF d w1 w2
    unfold Copying.record
    refine (StepsLe.tick (((addFields_takes d (K.fields d shapes m).2 (K.fields d shapes m).1.toList st h fun f hf => f1 f (by simpa using hf)).le (k' := lenOf K shapes m) (by simpa using f2)).bind
      (m := ms.length + (ms.map (lenOf K shapes)).sum) fun st1 h1 => (((dropped_takes K d m).bind (m := ms.length + (ms.map (lenOf K shapes)).sum) fun _ _ =>
        (record_takes hK hF d ms st1 h1.1 fun x hx => hw x (List.mem_cons_of_mem _ hx)).imp fun st2 h2 => ⟨h2.1, by
          have h3 := h2.2; have h4 := h1.2; simp only [Array.length_toList] at h4; simp only [List.map_cons, List.sum_cons]; omega⟩)).le (by omega))).le
      (by simp only [List.length_cons, List.map_cons, List.sum_cons]; omega)

/-! ## A variant -/

def CaseOk (R : Resolved) (insts : Array Inst) (k : Nat) (c : CCase) : Prop := (c.recordCase = true → c.args.size = 1) ∧ ∀ a ∈ c.args, Home R insts k c.env a

theorem addCases_takes {insts : Array Inst} {k : Nat} (d : TDef) (off : Nat) : ∀ (cs : List CCase) (st : Cases), (∀ c ∈ st.cases, CaseOk R insts k c) → (∀ c ∈ cs, CaseOk R insts k c) →
    StepsLe (addCases d off cs st : M σ Cases) cs.length fun st' => (∀ c ∈ st'.cases, CaseOk R insts k c) ∧ st'.cases.size = st.cases.size + cs.length ∧
      (st'.cases.toList.map CCase.own).sum = (st.cases.toList.map CCase.own).sum + (cs.map CCase.own).sum
  | [], st, h, _ => .pure ⟨h, rfl, rfl⟩
  | c :: cs, st, h, hc => by
    unfold addCases
    refine (StepsLe.tick (m := cs.length) (StepsLe.ite (StepsLe.throw (by simp)) ?_)).le (by simp; omega)
    refine (addCases_takes d off cs _ (fun g hg => ?_) fun g hg => hc g (List.mem_cons_of_mem _ hg)).imp fun st' h' => ⟨h'.1, by rw [h'.2.1]; simp; omega, by rw [h'.2.2]; simp; omega⟩
    rcases Array.mem_push.mp hg with hg | rfl
    · exact h g hg
    · exact hc g List.mem_cons_self

theorem cases_ok {F : Array Follow} {K : Copying} (hK : K.Ok R F) {shapes : Array Shape} {count : Array Nat} (hF : Fewer R K.insts shapes count) {k : Nat} (d : TDef) {m : Member}
    (h1 : ∀ a ∈ m.parts, (R.defs[k]!).Has a) (h2 : ∀ e off, m = .spread e off → e < R.defs.size ∧ (R.defs[e]!).arity = 0) :
    (∀ c ∈ (K.cases d shapes m).1, CaseOk R K.insts k c) ∧ (K.cases d shapes m).1.size ≤ lenOf K shapes m := by
  cases m with
  | field => exact ⟨fun f hf => by simp [Copying.cases] at hf, Nat.zero_le _⟩
  | case sym tag args dep =>
    refine ⟨fun c hc => ?_, Nat.le_refl _⟩
    simp only [Copying.cases, List.mem_toArray, List.mem_singleton] at hc
    subst hc
    refine ⟨fun h => ?_, fun a ha => h1 a (by simpa [Member.parts] using ha)⟩
    simp only [Bool.and_eq_true, beq_iff_eq] at h; exact h.1
  | spread e off =>
    obtain ⟨e1, e2⟩ := h2 e off rfl
    obtain ⟨g1, g2, _⟩ := hK.head e e1 e2
    have hs := hF.ok _ (has_lt g2) _ g2
    simp only [Copying.cases, lenOf]
    split
    · next cl cs ix hsh =>
      rw [hsh] at hs ⊢
      refine ⟨fun c hc => ?_, by simp [Shape.len]⟩
      obtain ⟨g, hg, rfl⟩ := Array.mem_map.mp hc
      have := hs g hg
      refine ⟨this.1, fun a ha => ?_⟩
      have := this.2 a ha
      cases he : g.env with
      | none => rw [he] at this; exact ⟨g1, this⟩
      | some i => rw [he] at this; exact this
    · exact ⟨fun f hf => by simp at hf, Nat.zero_le _⟩

/-- Only a case written there has arguments of its own: a spread copies the others. -/
theorem cases_own (K : Copying) (d : TDef) (shapes : Array Shape) (m : Member) : ((K.cases d shapes m).1.toList.map CCase.own).sum ≤ m.parts.length := by
  cases m with
  | field => exact Nat.zero_le _
  | case sym tag args dep => simp [Copying.cases, CCase.own, Member.parts]
  | spread e off =>
    simp only [Copying.cases]
    split
    · next cl cs ix hsh =>
      have : ∀ l : List CCase, ((l.map fun c => { c with env := some (c.env.getD (K.head e).inst) }).map CCase.own).sum = 0 := by
        intro l
        induction l with
        | nil => rfl
        | cons c l ih => simp only [List.map_cons, List.sum_cons, ih, CCase.own]; rfl
      rw [Array.toList_map, this]; exact Nat.zero_le _
    · exact Nat.zero_le _

theorem variant_takes {F : Array Follow} {K : Copying} (hK : K.Ok R F) {shapes : Array Shape} {count : Array Nat} (hF : Fewer R K.insts shapes count) {k : Nat} (d : TDef) : ∀ (ms : List Member) (st : Cases),
    (∀ c ∈ st.cases, CaseOk R K.insts k c) → Written R k ms → StepsLe (K.variant d shapes ms st : M σ Cases) (ms.length + (ms.map (lenOf K shapes)).sum) fun st' =>
      (∀ c ∈ st'.cases, CaseOk R K.insts k c) ∧ st'.cases.size ≤ st.cases.size + (ms.map (lenOf K shapes)).sum ∧
      (st'.cases.toList.map CCase.own).sum ≤ (st.cases.toList.map CCase.own).sum + (ms.flatMap Member.parts).length
  | [], st, h, _ => .pure ⟨h, by simp, by simp⟩
  | m :: ms, st, h, hw => by
    obtain ⟨w1, w2⟩ := hw m List.mem_cons_self
    obtain ⟨f1, f2⟩ := cases_ok hK hF d w1 w2
    unfold Copying.variant
    refine (StepsLe.tick (((addCases_takes d (K.cases d shapes m).2 (K.cases d shapes m).1.toList st h fun f hf => f1 f (by simpa using hf)).le (k' := lenOf K shapes m) (by simpa using f2)).bind
      (m := ms.length + (ms.map (lenOf K shapes)).sum) fun st1 h1 => (((dropped_takes K d m).bind (m := ms.length + (ms.map (lenOf K shapes)).sum) fun _ _ =>
        (variant_takes hK hF d ms st1 h1.1 fun x hx => hw x (List.mem_cons_of_mem _ hx)).imp fun st2 h2 => ⟨h2.1, by
          have h3 := h2.2.1; have h4 := h1.2.1; simp only [Array.length_toList] at h4; simp only [List.map_cons, List.sum_cons]; omega, by
          have h3 := h2.2.2; have h4 := h1.2.2; have h5 := cases_own K d shapes m; simp only [List.flatMap_cons, List.length_append]; omega⟩)).le (by omega))).le
      (by simp only [List.length_cons, List.map_cons, List.sum_cons]; omega)

/-! ## As many as were counted -/

/-- Below the saturation, `membersOf` is the sum. -/
theorem membersOf_ge {F : Array Follow} {K : Copying} (hK : K.Ok R F) {shapes : Array Shape} {count : Array Nat} (hF : Fewer R K.insts shapes count) {k : Nat} {ms : List Member} (hw : Written R k ms)
    (hs : membersOf R F count ms < 2 ^ 26) : (ms.map (lenOf K shapes)).sum ≤ membersOf R F count ms := by
  let step : Nat → Member → Nat := fun n m => match m with
    | .spread e _ => sat (n + count[(F[(R.defs[e]!).root]!).node]!)
    | _ => n + 1
  have big : ∀ (ms : List Member) (n : Nat), 2 ^ 26 ≤ n → 2 ^ 26 ≤ ms.foldl step n := by
    intro ms
    induction ms with
    | nil => intro n h; exact h
    | cons m ms ih =>
      intro n h
      refine ih _ ?_
      cases m <;> simp only [step, sat] <;> omega
  have key : ∀ (ms : List Member) (n : Nat), Written R k ms → ms.foldl step n < 2 ^ 26 → n + (ms.map (lenOf K shapes)).sum ≤ ms.foldl step n := by
    intro ms
    induction ms with
    | nil => intro n _ _; simp
    | cons m ms ih =>
      intro n hw h
      rw [List.foldl_cons] at h ⊢
      have h1 := ih _ (fun x hx => hw x (List.mem_cons_of_mem _ hx)) h
      have h2 : step n m < 2 ^ 26 := Nat.lt_of_not_le fun hc => by have := big ms _ hc; omega
      have h3 : n + lenOf K shapes m ≤ step n m := by
        cases m with
        | field => exact Nat.le_refl _
        | case => exact Nat.le_refl _
        | spread e off =>
          obtain ⟨e1, e2⟩ := (hw _ List.mem_cons_self).2 e off rfl
          have hl : (shapes[(K.head e).node]!).len ≤ count[(F[(R.defs[e]!).root]!).node]! := by
            rcases (hK.head e e1 e2).2.2 with h4 | h4
            · rw [h4]; exact hF.few _
            · rw [hF.none _ h4.2]; exact Nat.zero_le _
          simp only [step, sat, lenOf] at h2 ⊢; omega
      simp only [List.map_cons, List.sum_cons]; omega
  have := key ms 0 hw hs
  rw [Nat.zero_add] at this; exact this

/-- A node more is done. -/
theorem Fewer.set {insts : Array Inst} {shapes : Array Shape} {count : Array Nat} (h : Fewer R insts shapes count) (hR : R.Good) {k v n : Nat} {sh : Shape} (hk : k < R.defs.size) (hv : (R.defs[k]!).Has v)
    (ho : ShapeOk R insts k sh) (hl : sh.len ≤ n) (h0 : (R.nodes[v]!).members = [] → sh.len = 0) (hown : sh.own ≤ (R.nodes[v]!).parts.length) : Fewer R insts (shapes.set! v sh) (count.set! v n) := by
  have hvn := hR.inside hk hv
  have g1 : ∀ u : Nat, (shapes.set! v sh)[u]! = if u = v then sh else shapes[u]! := fun u => by
    by_cases hu : u = v
    · subst hu; simp [h.size, hvn]
    · rw [ite_eq_right hu]
      simp only [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, Array.set!_eq_setIfInBounds]
      rw [Array.getElem?_setIfInBounds_ne (Ne.symm hu)]
  have g2 := fun u => state_set (xs := count) (v := v) (x := n) (by rw [h.counts]; exact hvn) u
  refine ⟨by simp [h.size], by simp [h.counts], fun j hj u hu => ?_, fun u => ?_, fun u hu => ?_, fun u => ?_⟩
  · rw [g1]
    split
    · next he =>
      subst he
      have : j = k := by rw [← hR.owner hj hu, hR.owner hk hv]
      subst this; exact ho
    · exact h.ok j hj u hu
  · rw [g1, g2]
    split
    · exact hl
    · exact h.few u
  · rw [g1]
    split
    · next he => subst he; exact h0 hu
    · exact h.none u hu
  · rw [g1]
    split
    · next he => subst he; exact hown
    · exact h.own u

theorem sizeNodes_ge (R : Resolved) (F : Array Follow) : ∀ (m v : Nat) (count : Array Nat) (size : Nat), size ≤ (sizeNodes R F m v count size).2 ∨ 2 ^ 26 ≤ (sizeNodes R F m v count size).2
  | 0, _, _, _ => .inl (Nat.le_refl _)
  | m + 1, v, count, size => by
    unfold sizeNodes
    split
    · next ms _ => have := sizeNodes_ge R F m (v + 1) (count.set! v (membersOf R F count ms.toList)) (sat (size + membersOf R F count ms.toList)); simp only [sat] at *; omega
    · next ms _ => have := sizeNodes_ge R F m (v + 1) (count.set! v (membersOf R F count ms.toList)) (sat (size + membersOf R F count ms.toList)); simp only [sat] at *; omega
    · exact sizeNodes_ge R F m (v + 1) count size

theorem members_written {k v : Nat} (hR : R.Good) (hk : k < R.defs.size) (hv : (R.defs[k]!).Has v) {ms : Array Member} (hn : ∃ c, R.nodes[v]! = .record c ms ∨ R.nodes[v]! = .variant c ms) : Written R k ms.toList := by
  intro m hm
  have hno := hR.node hk hv
  refine ⟨fun a ha => (hR.part hk hv (a := a) ?_).1, fun e off he => hno.spread e off ?_⟩
  · obtain ⟨c, hn | hn⟩ := hn <;> (rw [hn]; simp only [Node.parts]; exact List.mem_flatMap.mpr ⟨m, hm, ha⟩)
  · obtain ⟨c, hn | hn⟩ := hn <;> (rw [hn]; simp only [Node.members]; exact he ▸ hm)

/-- The nodes of a definition: their members are at most what `sizes` counted, which pays for them. -/
theorem nodes_copied {F : Array Follow} {K : Copying} (hK : K.Ok R F) {k : Nat} (d : TDef) (hk : k < R.defs.size) : ∀ (m v : Nat) (shapes : Array Shape) (count : Array Nat) (size : Nat),
    Fewer R K.insts shapes count → (R.defs[k]!).base ≤ v → v + m ≤ (R.defs[k]!).base + (R.defs[k]!).count → (sizeNodes R F m v count size).2 < 2 ^ 26 →
    StepsLe (K.nodes d m v shapes : M σ _) (total (nodeCost R) m v + ((sizeNodes R F m v count size).2 - size)) fun shapes' => Fewer R K.insts shapes' (sizeNodes R F m v count size).1
  | 0, _, _, _, _, h, _, _, _ => .pure h
  | m + 1, v, shapes, count, size, h, h1, h2, hs => by
    have hv : (R.defs[k]!).Has v := ⟨h1, by omega⟩
    have hw := members_width R.nodes[v]!
    -- A node whose members are `ms`: what `sizes` counted is there, and pays.
    have pays : ∀ ms : Array Member, (∃ c, R.nodes[v]! = .record c ms ∨ R.nodes[v]! = .variant c ms) →
        (sizeNodes R F m (v + 1) (count.set! v (membersOf R F count ms.toList)) (sat (size + membersOf R F count ms.toList))).2 < 2 ^ 26 →
        (ms.toList.map (lenOf K shapes)).sum ≤ membersOf R F count ms.toList ∧ sat (size + membersOf R F count ms.toList) = size + membersOf R F count ms.toList ∧
          sat (size + membersOf R F count ms.toList) ≤ (sizeNodes R F m (v + 1) (count.set! v (membersOf R F count ms.toList)) (sat (size + membersOf R F count ms.toList))).2 := fun ms hn hs => by
      have hge := sizeNodes_ge R F m (v + 1) (count.set! v (membersOf R F count ms.toList)) (sat (size + membersOf R F count ms.toList))
      have : membersOf R F count ms.toList < 2 ^ 26 ∧ sat (size + membersOf R F count ms.toList) = size + membersOf R F count ms.toList := by simp only [sat] at *; omega
      exact ⟨membersOf_ge hK h (members_written hK.good hk hv hn) this.1, this.2, by omega⟩
    unfold Copying.nodes
    rw [hK.nodes]
    unfold sizeNodes at hs ⊢
    simp only [total, nodeCost]
    cases hn : R.nodes[v]! with
    | record c ms =>
      rw [hn] at hw
      simp only [hn, Node.members] at hs hw ⊢
      obtain ⟨p1, p2, p3⟩ := pays ms ⟨c, .inl hn⟩ hs
      refine (StepsLe.tick (((record_takes hK h d ms.toList {} ⟨by simp, by simp⟩ (members_written hK.good hk hv ⟨c, .inl hn⟩))).bind
        (m := total (nodeCost R) m (v + 1) + ((sizeNodes R F m (v + 1) (count.set! v (membersOf R F count ms.toList)) (sat (size + membersOf R F count ms.toList))).2 - sat (size + membersOf R F count ms.toList)))
        fun st hst => nodes_copied hK d hk m (v + 1) _ _ _ (h.set (sh := .record c st.fields st.index st.required) hK.good hk hv ⟨hst.1.home, hst.1.index⟩ ?_ ?_ (Nat.zero_le _)) (by omega) (by omega) hs)).le (by omega)
      · have := hst.2; simp only [Shape.len]; simp at this; omega
      · intro h0
        rw [hn] at h0; simp only [Node.members] at h0
        have := hst.2; rw [h0] at this; simpa [Shape.len] using this
    | variant c ms =>
      rw [hn] at hw
      simp only [hn, Node.members] at hs hw ⊢
      obtain ⟨p1, p2, p3⟩ := pays ms ⟨c, .inr hn⟩ hs
      refine (StepsLe.tick (((variant_takes hK h d ms.toList {} (by simp) (members_written hK.good hk hv ⟨c, .inr hn⟩))).bind
        (m := total (nodeCost R) m (v + 1) + ((sizeNodes R F m (v + 1) (count.set! v (membersOf R F count ms.toList)) (sat (size + membersOf R F count ms.toList))).2 - sat (size + membersOf R F count ms.toList)))
        fun st hst => nodes_copied hK d hk m (v + 1) _ _ _ (h.set (sh := .variant c st.cases st.index) hK.good hk hv hst.1 ?_ ?_ (by rw [hn]; have := hst.2.2; simpa [Shape.own, Node.parts] using this)) (by omega) (by omega) hs)).le (by omega)
      · have := hst.2.1; simp only [Shape.len]; simp at this; omega
      · intro h0
        rw [hn] at h0; simp only [Node.members] at h0
        have := hst.2.1; rw [h0] at this; simpa [Shape.len] using this
    | _ =>
      simp only [hn] at hs ⊢
      exact (StepsLe.tick (nodes_copied hK d hk m (v + 1) shapes count size h (by omega) (by omega) hs)).le (by omega)

end Haus.Compiled
