import Haus.Compiled.Proofs.Makes
import Haus.Compiled.Proofs.Paying

/-!
# The pieces of the compiled types

`resolve_makes`, `instances_makes`, `heads_make`, `members_makes`: the nodes
and names, the instances with their terms, and the members of the types of a
schema are paid by the steps that make them.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

variable {σ : Type}

/-- Nothing that a part builds in the state counts here. -/
def none' : σ → Nat := fun _ => 0

/-! ## Nodes and names -/

theorem spread_makes (C : Ctx) (n : String) (off : Nat) : Makes (C.spread n off : M σ Member) (fun m => m.pieces) none' 1 := by
  unfold Ctx.spread
  split
  · exact .throw
  · refine .ite (fun _ => .throw) fun _ => .ite (fun _ => .throw) fun _ => ?_
    split
    · exact .after .warn fun _ => .pure (Nat.le_refl _)
    · exact .pure (Nat.le_refl _)
  · exact .throw

theorem fields_make (C : Ctx) : ∀ (ms : List Mem) (out : Array Member) (syms : Syms), Makes (C.fields ms out syms : M σ _) (fun r => piecesOf Member.pieces r.1 + r.2.size) none' (piecesOf Member.pieces out + syms.size)
  | [], _, _ => .pure (Nat.le_refl _)
  | .field key optional ty dep :: ms, out, syms => by
    unfold Ctx.fields
    refine .tick ((fields_make C ms _ _).le ?_)
    rw [piecesOf_push]
    have := size_insertIfNew_le syms key (syms.getD key syms.size)
    simp only [Member.pieces]; omega
  | .spread n off :: ms, out, syms => by
    unfold Ctx.fields
    refine .tick (((spread_makes C n off).bind (m := piecesOf Member.pieces out + syms.size) fun m => (fields_make C ms _ _).le ?_).le (by omega))
    rw [piecesOf_push]; omega

theorem cases_make (C : Ctx) : ∀ (as : List Alt) (out : Array Member) (syms : Syms), Makes (C.cases as out syms : M σ _) (fun r => piecesOf Member.pieces r.1 + r.2.size) none' (piecesOf Member.pieces out + syms.size)
  | [], _, _ => .pure (Nat.le_refl _)
  | .case tag args dep :: as, out, syms => by
    unfold Ctx.cases
    refine .tick ((cases_make C as _ _).le ?_)
    rw [piecesOf_push]
    have := size_insertIfNew_le syms tag (syms.getD tag syms.size)
    simp only [Member.pieces, Array.size_map]; omega
  | .spread n off :: as, out, syms => by
    unfold Ctx.cases
    refine .tick (((spread_makes C n off).bind (m := piecesOf Member.pieces out + syms.size) fun m => (cases_make C as _ _).le ?_).le (by omega))
    rw [piecesOf_push]; omega

theorem arity_makes (C : Ctx) (n : String) (off : Nat) (args : Array Nat) (k : Nat) : Makes (C.arity n off args k : M σ Unit) (fun _ => 0) none' 0 := by
  unfold Ctx.arity
  exact .ite (fun _ => .throw) fun _ => .pure (Nat.le_refl _)

theorem app_makes (C : Ctx) (last : Bool) (n : String) (off : Nat) (args : Array Nat) : Makes (C.app last n off args : M σ _) (fun r => r.1.pieces) none' (1 + args.size) := by
  have h : ∀ {r : Node × Option Nat}, r.1.pieces ≤ 1 → Makes (Pure.pure r : M σ _) (fun r => r.1.pieces) none' (1 + args.size) := fun h => .pure (by omega)
  unfold Ctx.app
  split
  · exact .throw
  · exact .after (arity_makes _ _ _ _ _) fun _ => h (Nat.le_refl _)
  · exact .after (arity_makes _ _ _ _ _) fun _ => h (Nat.le_refl _)
  · exact .after (arity_makes _ _ _ _ _) fun _ => h (Nat.le_refl _)
  · exact .after (arity_makes _ _ _ _ _) fun _ => .ite (fun _ => .throw) fun _ => h (Nat.le_refl _)
  · refine .after (arity_makes _ _ _ _ _) fun _ => .ite (fun _ => .throw) fun _ => ?_
    split
    · exact .after .warn fun _ => .pure (Nat.le_refl _)
    · exact .pure (Nat.le_refl _)

theorem node_makes (C : Ctx) (last : Bool) (t : TNode) (syms : Syms) : Makes (C.node last t syms : M σ _) (fun r => r.1.pieces + r.2.2.size) none' (1 + syms.size) := by
  unfold Ctx.node
  split
  · split
    · exact .pure (Nat.le_refl _)
    · exact .throw
  · next args =>
    refine .tick (((app_makes C last _ _ _).bind (m := syms.size) fun r => .pure (by dsimp only; omega)).le ?_)
    rw [Array.size_map]; omega
  · refine ((fields_make C _ #[] syms).bind (m := 1) fun r => .pure ?_).le (by rw [piecesOf_empty]; omega)
    simp only [Node.pieces]; omega
  · have ok := fun (cl : Bool) as => (cases_make (σ := σ) C as #[] syms).bind (m := 1) (v := fun r : Node × Option Nat × Syms => r.1.pieces + r.2.2.size) (f := fun r => Pure.pure (.variant cl r.1, none, r.2)) fun r =>
      .pure (by simp only [Node.pieces]; omega)
    refine .ite (fun _ => .ite (fun _ => .after (.still (fun _ => rfl) fun _ => rfl) fun _ => .pure (by simp [Node.pieces, piecesOf_empty])) fun _ => .throw) fun _ => (ok _ _).le (by rw [piecesOf_empty]; omega)

/-- What the nodes so far hold. -/
def NodesSt.pieces (st : NodesSt) : Nat := piecesOf Node.pieces st.nodes + st.owner.size + st.syms.size

theorem nodes_make (C : Ctx) (k : Nat) : ∀ (ts : List TNode) (j : Nat) (st : NodesSt), Makes (C.nodes k ts j st : M σ _) NodesSt.pieces none' st.pieces
  | [], _, _ => .pure (Nat.le_refl _)
  | t :: ts, j, st => by
    unfold Ctx.nodes
    refine .tick (((node_makes C _ t st.syms).bind (m := piecesOf Node.pieces st.nodes + st.owner.size + 1) fun r => (nodes_make C k ts _ _).le ?_).le ?_)
    · obtain ⟨a, b, c⟩ := r
      simp only [NodesSt.pieces, piecesOf_push, Array.size_push]; omega
    · unfold NodesSt.pieces; omega

/-- What `resolve` gives, but its definitions. -/
def Resolved.pieces (R : Resolved) : Nat := piecesOf Node.pieces R.nodes + R.owner.size + R.syms.size

theorem numbered_makes : ∀ (ps : List String) (i : Nat) (out : Std.HashMap String Nat), Makes (numbered ps i out : M σ _) (fun _ => 0) none' 0
  | [], _, _ => .pure (Nat.le_refl _)
  | p :: ps, i, out => by unfold numbered; exact .tick ((numbered_makes ps _ _).le (Nat.zero_le _))

theorem resolveFrom_makes (units : Array SUnit) (defs : Array TDef) (scopes : Array (Std.HashMap String Named)) (lenient : Bool) :
    ∀ (ds : List TDef) (k : Nat) (R : Resolved), Makes (resolveFrom units defs scopes lenient ds k R : M σ _) Resolved.pieces none' R.pieces
  | [], _, _ => .pure (Nat.le_refl _)
  | d :: ds, k, R => by
    unfold resolveFrom
    refine .tick ?_
    split
    · exact (resolveFrom_makes units defs scopes lenient ds _ _).le (by simp only [Resolved.pieces]; omega)
    · refine .after (numbered_makes _ _ _) fun params => ?_
      refine ((nodes_make _ k _ 0 _).bind (m := 0) fun st => (resolveFrom_makes units defs scopes lenient ds _ _).le ?_).le ?_
      · simp only [Resolved.pieces, NodesSt.pieces]; omega
      · simp only [Resolved.pieces, NodesSt.pieces]; omega

theorem resolve_makes (units : Array SUnit) (defs : Array TDef) (scopes : Array (Std.HashMap String Named)) (lenient : Bool) : Makes (resolve units defs scopes lenient : M σ _) Resolved.pieces none' 0 :=
  (resolveFrom_makes units defs scopes lenient _ _ _).le (by simp [Resolved.pieces, piecesOf_empty])

/-! ## Instances and terms -/

/-- The instances so far, with their arguments and names, and the terms. -/
def TSt.pieces (st : TSt) : Nat := piecesOf Inst.pieces st.insts + st.terms.size

theorem termOf_makes (key : TermKey) (pos : Pos) (secrets : Nat) : Makes (termOf key pos secrets) (fun _ => 0) TSt.pieces 1 := by
  unfold termOf
  refine .get fun s => ?_
  split
  · exact Exec.pure ⟨Nat.le_refl _, by omega⟩
  · refine ⟨Nat.le_refl s.work, ?_⟩
    show 0 + (piecesOf Inst.pieces s.data.insts + (s.data.terms.push _).size) + 4 * s.work ≤ piecesOf Inst.pieces s.data.insts + s.data.terms.size + 1 + 4 * s.work
    rw [Array.size_push]; omega

theorem instOf_makes (defs : Array TDef) (d : Nat) (args : Array Nat) (unit off : Nat) : Makes (instOf defs d args unit off) (fun _ => 0) TSt.pieces (1 + args.size) := by
  unfold instOf
  refine .get fun s => ?_
  split
  · exact Exec.pure ⟨Nat.le_refl _, by omega⟩
  · refine (Makes.after .charge fun _ => ?_) s
    intro s
    refine ⟨Nat.le_refl s.work, ?_⟩
    show 0 + (piecesOf Inst.pieces (s.data.insts.push _) + s.data.terms.size) + 4 * s.work ≤ piecesOf Inst.pieces s.data.insts + s.data.terms.size + (1 + args.size) + 4 * s.work
    rw [piecesOf_push]
    show 0 + (piecesOf Inst.pieces s.data.insts + (1 + args.size + 0) + s.data.terms.size) + 4 * s.work ≤ _
    omega

theorem secrets_makes (K : Making) (v : Nat) : Makes (K.secrets v) (fun _ => 0) TSt.pieces 0 := by
  unfold Making.secrets
  refine .get fun s => ?_
  exact (Makes.ite (fun _ => .throw) fun _ => .pure (Nat.le_refl _) : Makes _ _ _ _) s

theorem term_makes (K : Making) (v secrets : Nat) (key : Unit → TermKey) : Makes (K.term v secrets key) (fun _ => 0) TSt.pieces 1 := by
  unfold Making.term
  exact .ite (fun _ => termOf_makes _ _ _) fun _ => .pure (Nat.zero_le _)

theorem making_node (K : Making) (terms : Array Nat) (v : Nat) : Makes (K.node terms v) (fun _ => 0) TSt.pieces 2 := by
  have one : ∀ {key : Unit → TermKey} {s r : Nat}, Makes (K.term v s key >>= fun t => Pure.pure (t, r)) (fun _ => 0) TSt.pieces 2 := fun {key s r} =>
    ((term_makes K v s key).bind (m := 0) (v := fun _ => 0) fun _ => .pure (Nat.zero_le _)).le (by omega)
  unfold Making.node
  refine .after (secrets_makes K v) fun secrets => ?_
  split
  · next e args =>
    have tail : ∀ k : Nat, Makes (K.term v secrets (fun _ => .inst k) >>= fun t => Pure.pure (t, k + 1)) (fun _ => 0) TSt.pieces 1 := fun k =>
      ((term_makes K v secrets _).bind (m := 0) (v := fun _ => 0) fun _ => .pure (Nat.zero_le _)).le (by omega)
    dsimp only
    refine .ite (fun _ => ?_) fun _ => .tick ?_
    · exact (Makes.bind (w := fun _ => 0) (k := 0) (m := 1) (.pure (Nat.zero_le _)) fun k => (tail k).le (by omega)).le (by omega)
    · refine (Makes.bind (w := fun _ => 0) (m := 1) (instOf_makes _ _ _ _ _) fun k => (tail k).le (by omega)).le ?_
      rw [Array.size_map]; omega
  · exact .pure (Nat.zero_le _)
  · exact one
  · exact one
  · exact one
  · exact .tick (one.le (by omega))
  · exact .tick (one.le (by omega))

theorem making_nodes (K : Making) : ∀ (m v : Nat) (terms refs : Array Nat), Makes (K.nodes m v terms refs) (fun r => r.size) TSt.pieces refs.size
  | 0, _, _, _ => .pure (Nat.le_refl _)
  | m + 1, v, terms, refs => by
    unfold Making.nodes
    refine .tick (((making_node K terms v).bind (m := refs.size + 1) fun r => (making_nodes K m (v + 1) _ _).le ?_).le (by omega))
    rw [Array.size_push]; omega

theorem expand_makes (R : Resolved) (defs : Array TDef) (F : Facts) (closed : Array Nat) (i : Nat) : Makes (expand R defs F closed i) (fun _ => 0) TSt.pieces 0 := by
  unfold expand
  refine .get fun s => ?_
  refine ((making_nodes _ _ _ _ _).bind (m := 0) fun refs => ?_ : Makes _ _ _ _) s
  intro s
  refine ⟨Nat.le_refl s.work, ?_⟩
  show 0 + (piecesOf Inst.pieces (s.data.insts.modify i fun x => { x with refs }) + s.data.terms.size) + 4 * s.work ≤ piecesOf Inst.pieces s.data.insts + s.data.terms.size + (refs.size + 0) + 4 * s.work
  have := piecesOf_modify Inst.pieces s.data.insts i (fun x => { x with refs }) (m := refs.size) fun x => by simp only [Inst.pieces]; omega
  omega

theorem closedInsts_make : ∀ (ds : List TDef) (k : Nat) (closed : Array Nat), Makes (closedInsts ds k closed) (fun r => r.size) TSt.pieces closed.size
  | [], _, _ => .pure (Nat.le_refl _)
  | d :: ds, k, closed => by
    unfold closedInsts
    refine .tick (.ite (fun _ => ?_) fun _ => (closedInsts_make ds _ _).le (by rw [Array.size_push]; omega))
    refine .le (.bind (k := 1) (m := closed.size + 1) (w := fun _ => 0) ?_ fun i => (closedInsts_make ds _ _).le (by rw [Array.size_push]; omega)) (by omega)
    intro s
    refine ⟨Nat.le_refl s.work, ?_⟩
    show 0 + (piecesOf Inst.pieces (s.data.insts.push _) + s.data.terms.size) + 4 * s.work ≤ piecesOf Inst.pieces s.data.insts + s.data.terms.size + 1 + 4 * s.work
    rw [piecesOf_push]
    show 0 + (piecesOf Inst.pieces s.data.insts + (1 + 0 + 0) + s.data.terms.size) + 4 * s.work ≤ _
    omega

theorem expandFrom_makes (R : Resolved) (defs : Array TDef) (F : Facts) (closed : Array Nat) : ∀ (m i : Nat), Makes (expandFrom R defs F closed m i) (fun _ => 0) TSt.pieces 0
  | 0, _ => .throw
  | m + 1, i => by
    unfold expandFrom
    refine .tick (.get fun s => ?_)
    exact (Makes.ite (fun _ => .pure (Nat.zero_le _)) fun _ => .after (expand_makes R defs F closed i) fun _ => (expandFrom_makes R defs F closed m (i + 1)).le (Nat.zero_le _) : Makes _ (fun _ => 0) TSt.pieces (0 + 4 * 1)) s

theorem instances_makes (R : Resolved) (defs : Array TDef) (F : Facts) : Makes (instances R defs F) (fun r => r.size) TSt.pieces 0 := by
  unfold instances
  refine ((closedInsts_make _ _ _).bind (m := 0) fun closed => ?_).le (by simp)
  exact ((expandFrom_makes R defs F closed _ _).bind (m := closed.size) fun _ => .pure (by omega)).le (by omega)

/-! ## Members -/

def Fields.pieces (f : Fields) : Nat := f.fields.size + f.index.size
def Cases.pieces (c : Cases) : Nat := c.cases.size + c.index.size

variable {z : σ → Nat}

theorem addFields_makes (d : TDef) (off : Nat) : ∀ (fs : List CField) (st : Fields), Makes (addFields d off fs st : M σ _) Fields.pieces z st.pieces
  | [], _ => .pure (Nat.le_refl _)
  | f :: fs, { fields, index, required } => by
    unfold addFields
    refine .tick (.ite (fun _ => .throw) fun _ => (addFields_makes d off fs _).le ?_)
    have := size_insert_le index f.sym fields.size
    simp only [Fields.pieces, Array.size_push]; omega

theorem addCases_makes (d : TDef) (off : Nat) : ∀ (cs : List CCase) (st : Cases), Makes (addCases d off cs st : M σ _) Cases.pieces z st.pieces
  | [], _ => .pure (Nat.le_refl _)
  | c :: cs, { cases, index } => by
    unfold addCases
    refine .tick (.ite (fun _ => .throw) fun _ => (addCases_makes d off cs _).le ?_)
    have := size_insert_le index c.sym cases.size
    simp only [Cases.pieces, Array.size_push]; omega

theorem dropped_makes (K : Copying) (d : TDef) (m : Member) : Makes (K.dropped d m : M σ Unit) (fun _ => 0) z 0 := by
  unfold Copying.dropped
  split
  · dsimp only
    exact .ite (fun _ => .warn) fun _ => .pure (Nat.le_refl _)
  · exact .pure (Nat.le_refl _)

theorem record_makes (K : Copying) (d : TDef) (shapes : Array Shape) : ∀ (ms : List Member) (st : Fields), Makes (K.record d shapes ms st : M σ _) Fields.pieces z st.pieces
  | [], _ => .pure (Nat.le_refl _)
  | m :: ms, st => by
    unfold Copying.record
    exact .tick (((addFields_makes d _ _ st).bind (m := 0) fun st => .after (dropped_makes K d m) fun _ => record_makes K d shapes ms st).le (by omega))

theorem variant_makes (K : Copying) (d : TDef) (shapes : Array Shape) : ∀ (ms : List Member) (st : Cases), Makes (K.variant d shapes ms st : M σ _) Cases.pieces z st.pieces
  | [], _ => .pure (Nat.le_refl _)
  | m :: ms, st => by
    unfold Copying.variant
    exact .tick (((addCases_makes d _ _ st).bind (m := 0) fun st => .after (dropped_makes K d m) fun _ => variant_makes K d shapes ms st).le (by omega))

theorem copyNodes_make (K : Copying) (d : TDef) : ∀ (m v : Nat) (shapes : Array Shape), Makes (K.nodes d m v shapes : M σ _) (piecesOf Shape.pieces) z (piecesOf Shape.pieces shapes)
  | 0, _, _ => .pure (Nat.le_refl _)
  | m + 1, v, shapes => by
    unfold Copying.nodes
    refine .tick ?_
    split
    · refine ((record_makes K d shapes _ {}).bind (m := piecesOf Shape.pieces shapes + 1) fun st => (copyNodes_make K d m (v + 1) _).le ?_).le (by simp [Fields.pieces]; try omega)
      refine Nat.le_trans (piecesOf_set _ _ _ _) ?_
      simp only [Shape.pieces, Fields.pieces]; omega
    · refine ((variant_makes K d shapes _ {}).bind (m := piecesOf Shape.pieces shapes + 1) fun st => (copyNodes_make K d m (v + 1) _).le ?_).le (by simp [Cases.pieces]; try omega)
      refine Nat.le_trans (piecesOf_set _ _ _ _) ?_
      simp only [Shape.pieces, Cases.pieces]; omega
    · exact (copyNodes_make K d m (v + 1) shapes).le (by omega)

theorem defsOf_makes (K : Copying) : ∀ (ks : List Nat) (shapes : Array Shape), Makes (K.defsOf ks shapes : M σ _) (piecesOf Shape.pieces) z (piecesOf Shape.pieces shapes)
  | [], _ => .pure (Nat.le_refl _)
  | k :: ks, shapes => by
    unfold Copying.defsOf
    exact .tick (((copyNodes_make K _ _ _ shapes).bind (m := 0) fun shapes => defsOf_makes K ks shapes).le (by omega))

theorem members_makes (R : Resolved) (defs : Array TDef) (heads : Array Follow) (closed order : Array Nat) : Makes (members R defs heads closed order) (piecesOf Shape.pieces) TSt.pieces R.nodes.size := by
  unfold members
  refine .get fun s => ?_
  exact ((defsOf_makes _ _ _).le (by rw [piecesOf_replicate]; simp [Shape.pieces]) : Makes _ _ _ _) s

/-! ## With the bounds on the steps -/

/-- What a part gives that builds nothing: at most 4 for each step it may take. -/
theorem StepsLe.makes {α : Type} {x : M σ α} {P : α → Prop} {k : Nat} {w : α → Nat} (h : StepsLe x k P) (hm : Makes x w none' 0) : StepsLe x k fun a => P a ∧ w a ≤ 4 * k := fun s =>
  ((h s).and (hm s)).mono (fun a t ⟨h1, h2⟩ => ⟨⟨h1.1, by have := h1.2.work; have := h2.2; simp only [none'] at this; omega⟩, h1.2⟩) fun _ _ h => h.1

/-- Following the names of the instances changes no size. -/
theorem Headed.pieces {R : Resolved} {defs : Array TDef} {st st' : TSt} (h : Headed R defs st st') : st'.pieces = st.pieces := by
  unfold TSt.pieces piecesOf
  rw [h.terms, total_array, total_array, h.insts]
  have e : ∀ k : Nat, Inst.pieces st'.insts[k]! = Inst.pieces st.insts[k]! := fun k => by unfold Inst.pieces; rw [(h.same k).2.1, (h.same k).2.2]
  rw [Nat.le_antisymm (total_le _ _ fun k _ _ => Nat.le_of_eq (e k)) (total_le _ _ fun k _ _ => Nat.le_of_eq (e k).symm)]

end Haus.Compiled
