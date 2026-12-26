import Haus.Compiled.Proofs.Places

/-!
# Every instance is paid for by its size (core §14, "The load cost")

`instances_paid`: when every definition was charged, the sizes of all
instances that are made, the nodes of each and all its members, are together
at most the entries of the load cost.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

variable {defs : Array TDef}

/-- The sizes of all instances. -/
def sizesIn (defs : Array TDef) (st : TSt) : Nat := (st.insts.toList.map fun i => (defs[i.d]!).size).sum

theorem sizesIn_total (defs : Array TDef) (st : TSt) : sizesIn defs st = total (fun k => (defs[(st.insts[k]!).d]!).size) st.insts.size 0 := total_array (fun i : Inst => (defs[i.d]!).size) st.insts

/-- The sizes depend only on what the instances are of. -/
theorem sizesIn_same {st st' : TSt} (hs : st'.insts.size = st.insts.size) (hd : ∀ k : Nat, (st'.insts[k]!).d = (st.insts[k]!).d) : sizesIn defs st' = sizesIn defs st := by
  rw [sizesIn_total, sizesIn_total, hs]
  exact Nat.le_antisymm (total_le _ _ fun u _ _ => by rw [hd]; exact Nat.le_refl _) (total_le _ _ fun u _ _ => by rw [hd]; exact Nat.le_refl _)

/-- What `x` makes, it has charged for. -/
def Paying (defs : Array TDef) {α : Type} (x : TM α) : Prop := ∀ s, sizesIn defs s.data ≤ s.entries → Exec x s (fun _ t => sizesIn defs t.data ≤ t.entries) (fun _ _ => True)

theorem Paying.bind {α β : Type} {x : TM α} {f : α → TM β} (hx : Paying defs x) (hf : ∀ a, Paying defs (f a)) : Paying defs (x >>= f) := fun s hs =>
  Exec.bind ((hx s hs).mono (fun a t h => hf a t h) (fun _ _ _ => trivial))
theorem Paying.pure {α : Type} {a : α} : Paying defs (Pure.pure a : TM α) := fun _ h => h
theorem Paying.throw {α : Type} {e : Err} : Paying defs (throw e : TM α) := fun _ _ => trivial
theorem Paying.tick {n : Nat} : Paying defs (tick n : TM Unit) := fun _ h => h
theorem Paying.get {β : Type} {f : LoadSt TSt → TM β} (hf : ∀ s, Paying defs (f s)) : Paying defs (MonadState.get >>= f) := fun s => hf s s
theorem Paying.ite {α : Type} {c : Prop} [Decidable c] {x y : TM α} (hx : Paying defs x) (hy : Paying defs y) : Paying defs (if c then x else y) := by
  split
  · exact hx
  · exact hy

theorem termOf_paying (key : TermKey) (pos : Pos) (n : Nat) : Paying defs (termOf key pos n) := by
  unfold termOf
  refine .get fun s => ?_
  split
  · exact .pure
  · exact fun _ h => h

theorem instOf_paying (d : Nat) (args : Array Nat) (u o : Nat) : Paying defs (instOf defs d args u o) := by
  unfold instOf
  refine .get fun s => ?_
  split
  · exact .pure
  · refine fun s h => Exec.charge (fun _ _ => trivial) fun _ => ?_
    show sizesIn defs { s.data with insts := s.data.insts.push { d, args }, instMap := _ } ≤ s.entries + (defs[d]!).size
    have : sizesIn defs { s.data with insts := s.data.insts.push { d, args }, instMap := s.data.instMap.insert (d, args) s.data.insts.size } = sizesIn defs s.data + (defs[d]!).size := by simp [sizesIn]
    rw [this]; omega

theorem node_paying {K : Making} (hK : K.defs = defs) (terms : Array Nat) (v : Nat) : Paying defs (K.node terms v) := by
  have term : ∀ v n key, Paying defs (K.term v n key) := fun v n key => by unfold Making.term; exact .ite (termOf_paying _ _ _) .pure
  have sec : Paying defs (K.secrets v) := by unfold Making.secrets; exact .get fun s => .ite .throw .pure
  unfold Making.node
  refine .bind sec fun n => ?_
  split
  · refine .ite (.bind .pure fun k => .bind (term _ _ _) fun _ => .pure) (.bind .tick fun _ => .bind (by rw [hK]; exact instOf_paying _ _ _ _) fun k => .bind (term _ _ _) fun _ => .pure)
  · exact .pure
  · exact .bind (term _ _ _) fun _ => .pure
  · exact .bind (term _ _ _) fun _ => .pure
  · exact .bind (term _ _ _) fun _ => .pure
  · exact .bind .tick fun _ => .bind (term _ _ _) fun _ => .pure
  · exact .bind .tick fun _ => .bind (term _ _ _) fun _ => .pure

theorem nodes_paying {K : Making} (hK : K.defs = defs) : ∀ (m v : Nat) (terms refs : Array Nat), Paying defs (K.nodes m v terms refs)
  | 0, _, _, _ => .pure
  | m + 1, v, terms, refs => by
    unfold Making.nodes
    exact .bind .tick fun _ => .bind (node_paying hK _ _) fun _ => nodes_paying hK m _ _ _

theorem expand_paying (R : Resolved) (F : Facts) (closed : Array Nat) (i : Nat) : Paying defs (expand R defs F closed i) := by
  unfold expand
  refine .get fun s => .bind (nodes_paying (defs := defs) (by rfl) _ _ _ _) fun refs => fun s h => ?_
  show sizesIn defs (setRefs s.data i refs) ≤ s.entries
  rw [sizesIn_same (by simp [setRefs]) fun k => (setRefs_get s.data i refs k).1]; exact h

theorem expandFrom_paying (R : Resolved) (F : Facts) (closed : Array Nat) : ∀ m i : Nat, Paying defs (expandFrom R defs F closed m i)
  | 0, _ => .throw
  | m + 1, i => by
    unfold expandFrom
    exact .bind .tick fun _ => .get fun _ => .ite .pure (.bind (expand_paying R F closed i) fun _ => expandFrom_paying R F closed m _)

theorem closedInsts_sizes : ∀ (ds : List TDef) (k : Nat) (closed : Array Nat) (s : LoadSt TSt), (∀ j d, ds[j]? = some d → d = defs[k + j]!) →
    Exec (closedInsts ds k closed) s (fun _ t => sizesIn defs t.data ≤ sizesIn defs s.data + (ds.map TDef.size).sum ∧ t.entries = s.entries) (fun _ _ => True)
  | [], _, _, _, _ => Exec.pure ⟨Nat.le_refl _, rfl⟩
  | d :: ds, k, closed, s, h => by
    have hd : d = defs[k]! := h 0 d rfl
    have rest : ∀ j d', ds[j]? = some d' → d' = defs[k + 1 + j]! := fun j d' hj => by have := h (j + 1) d' (by simpa using hj); rw [this]; congr 1; omega
    unfold closedInsts
    refine Exec.tick fun t ht => Exec.ite (fun _ => Exec.bind (show Exec _ t _ _ from ?_)) fun _ => ?_
    · show Exec (closedInsts ds (k + 1) (closed.push (t.data.insts.size + 1))) { t with data := { t.data with insts := t.data.insts.push { d := k } } } _ _
      refine (closedInsts_sizes ds (k + 1) _ _ rest).mono (fun _ u hu => ⟨?_, hu.2.trans ht.entries⟩) fun _ _ h => h
      have e : sizesIn defs { t.data with insts := t.data.insts.push { d := k } } = sizesIn defs s.data + d.size := by rw [ht.data, hd]; simp [sizesIn]
      have := hu.1
      rw [e] at this
      simp only [List.map_cons, List.sum_cons]; omega
    · refine (closedInsts_sizes ds (k + 1) _ t rest).mono (fun _ u hu => ⟨?_, hu.2.trans ht.entries⟩) fun _ _ h => h
      have := hu.1
      rw [ht.data] at this
      simp only [List.map_cons, List.sum_cons]; omega

/-- **The sizes of all instances are at most the entries that were charged**, if those of all definitions were. -/
theorem instances_paid (R : Resolved) (F : Facts) {s : LoadSt TSt} (h0 : s.data = {}) (hs : (defs.toList.map TDef.size).sum ≤ s.entries) :
    Exec (instances R defs F) s (fun _ t => sizesIn defs t.data ≤ t.entries) (fun _ _ => True) := by
  unfold instances
  refine Exec.bind ((closedInsts_sizes (defs := defs) defs.toList 0 _ s fun j d hj => ?_).mono (fun closed t ht => ?_) fun _ _ h => h)
  · rw [Nat.zero_add]; exact (getElem!_of (by rw [← Array.getElem?_toList]; exact hj)).symm
  · refine Paying.bind (expandFrom_paying R F closed _ 0) (fun _ => .pure) t ?_
    have h1 := ht.1; have h2 := ht.2
    rw [h0] at h1
    have : sizesIn defs {} = 0 := rfl
    omega

/-- Both of what holds after `x`. -/
theorem Exec.and {σ α : Type} {x : M σ α} {s : LoadSt σ} {Q Q' : α → LoadSt σ → Prop} {E E' : Err → LoadSt σ → Prop} (h : Exec x s Q E) (h' : Exec x s Q' E') :
    Exec x s (fun a t => Q a t ∧ Q' a t) (fun e t => E e t ∧ E' e t) := by
  unfold Exec at *
  cases hr : x s <;> rw [hr] at h h' <;> exact ⟨h, h'⟩

end Haus.Compiled
