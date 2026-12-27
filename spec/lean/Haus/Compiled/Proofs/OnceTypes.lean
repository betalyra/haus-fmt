import Haus.Compiled.Proofs.Once

/-!
# Every type written is an entry (core §14, "The load cost")

`compileTypes_once`: when the types of a schema compile, the entries of its
load cost are at least the type nodes, fields and cases written in all its
files (`TypeDef.written`), also in definitions that nothing uses and in
generic ones that are never applied. Parentheses are no nodes; a spread
`...Name` is none itself: the members it copies are entries.

The way there: every definition is declared (`declare_written`), each of its
type expressions is a node with its members (`resolve_written`), the size of a
definition counts them (`sizeDefs_written`), and all sizes are charged.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

/-! ## What is written -/

def Mem.own : Mem → Nat | .field .. => 1 | .spread .. => 0
def Alt.own : Alt → Nat | .case .. => 1 | .spread .. => 0
def Member.own : Member → Nat | .spread .. => 0 | _ => 1

/-- A type expression and its fields or cases. -/
def TNode.written : TNode → Nat
  | .record _ ms => 1 + sumOf Mem.own ms
  | .variant _ as _ => 1 + sumOf Alt.own as
  | .param .. | .app .. => 1

/-- The type nodes, fields and cases written in a definition. -/
def TypeDef.written (td : TypeDef) : Nat := sumOf TNode.written td.body

/-- The type nodes, fields and cases written in the definitions of a file. -/
def File.written (f : File) : Nat := sumOf (fun | .type td => td.written | _ => 0) f.defs

/-- **Every type expression counts**, and so does every field and case. -/
theorem TNode.written_pos (t : TNode) : 1 ≤ t.written := by cases t <;> simp only [TNode.written] <;> omega

/-- Units as a build has them: no definition left out, none taken as `Any`. -/
def SUnit.Whole (u : SUnit) : Prop := (∀ k, u.skip.contains k = false) ∧ ∀ k, u.stub.contains k = false

def TDef.written (units : Array SUnit) (d : TDef) : Nat := match sourceOf units d with
  | some td => td.written
  | none => 0

variable {σ : Type}

/-! ## Every definition is declared -/

theorem declareType_written {units : Array SUnit} {u k : Nat} {id : String} {d : TypeDef} (hs : units[u]!.file.defs[k]! = .type d) (st : DeclSt) :
    Says (declareType u k id d st : M σ _) fun r => sumOf (TDef.written units) r.defs = sumOf (TDef.written units) st.defs + d.written := by
  unfold declareType
  refine .ite (fun _ => .throw) fun _ => .ite (fun _ => .throw) fun _ => .after fun _ => .pure ?_
  dsimp only
  rw [sumOf_push]
  simp only [TDef.written, sourceOf, hs]

theorem declareDefs_written {units : Array SUnit} {u : Nat} {unit : SUnit} (hu : units[u]! = unit) (hw : unit.Whole) : ∀ (ds : List Def) (k : Nat) (st : DeclSt),
    (∀ (i : Nat) d, ds[i]? = some d → unit.file.defs[k + i]! = d) →
    Says (declareDefs u unit ds k st : M σ _) fun r => sumOf (TDef.written units) r.defs = sumOf (TDef.written units) st.defs + (ds.map fun | .type td => td.written | _ => 0).sum
  | [], _, _, _ => .pure rfl
  | d :: ds, k, st, h => by
    have h0 : unit.file.defs[k]! = d := h 0 d rfl
    have rest : ∀ st', Says (declareDefs u unit ds (k + 1) st' : M σ _) _ := fun st' =>
      declareDefs_written hu hw ds (k + 1) st' fun i e he => by rw [show k + 1 + i = k + (i + 1) by omega]; exact h (i + 1) e he
    unfold declareDefs
    refine .after fun _ => ?_
    simp only [hw.1 k, Bool.false_eq_true, ite_false]
    split
    · next td =>
      refine .bind (declareType_written (units := units) (by rw [hu]; exact h0) st) fun st' h1 => (rest st').imp fun r h2 => ?_
      rw [h2, h1]; simp only [List.map_cons, List.sum_cons]; omega
    · next hd =>
      refine (rest st).imp fun r h2 => ?_
      rw [h2]
      cases d with
      | type td => exact absurd rfl (hd td)
      | _ => simp

theorem declareUnits_written {units : Array SUnit} (hw : ∀ u ∈ units, u.Whole) : ∀ (us : List SUnit) (u : Nat) (defs : Array TDef) (pb : Nat) (own : Array (Std.HashMap String Named)),
    (∀ (i : Nat) d, us[i]? = some d → units[u + i]? = some d) →
    Says (declareUnits us u defs pb own : M σ _) fun r => sumOf (TDef.written units) r.1 = sumOf (TDef.written units) defs + (us.map fun u => u.file.written).sum
  | [], _, _, _, _, _ => .pure rfl
  | unit :: us, u, defs, pb, own, h => by
    have h0 : units[u]? = some unit := h 0 unit rfl
    unfold declareUnits
    refine .after fun _ => .bind (declareDefs_written (units := units) (getElem!_of h0) (hw unit (Array.mem_of_getElem? h0)) _ 0 _ fun i d hd => ?_) fun st h1 => ?_
    · rw [Nat.zero_add]; exact getElem!_of (by rw [← Array.getElem?_toList]; exact hd)
    · refine (declareUnits_written hw us (u + 1) _ _ _ fun i d hd => by rw [show u + 1 + i = u + (i + 1) by omega]; exact h (i + 1) d hd).imp fun r h2 => ?_
      rw [h2, h1]; simp only [List.map_cons, List.sum_cons, File.written, sumOf]; omega

theorem declare_written {units : Array SUnit} (hw : ∀ u ∈ units, u.Whole) :
    Says (declare units : M σ _) fun r => sumOf (TDef.written units) r.1 = sumOf (fun u : SUnit => u.file.written) units := by
  unfold declare
  refine .bind (declareUnits_written hw units.toList 0 #[] 0 #[] fun i d hd => by rw [Nat.zero_add, ← Array.getElem?_toList]; exact hd) fun r h => .after fun _ => .pure ?_
  rw [h]; simp [sumOf]

/-! ## Every type expression is a node, with its members -/

/-- A node and its fields or cases, without what its spreads copy. -/
def Node.written (n : Node) : Nat := 1 + (n.members.map Member.own).sum

theorem fields_written (C : Ctx) : ∀ (ms : List Mem) (out : Array Member) (syms : Syms),
    Says (C.fields ms out syms : M σ _) fun r => sumOf Member.own out + (ms.map Mem.own).sum ≤ sumOf Member.own r.1
  | [], _, _ => .pure (Nat.le_refl _)
  | .field key opt ty dep :: ms, out, syms => by
    unfold Ctx.fields
    refine .after fun _ => (fields_written C ms _ _).imp fun r h => ?_
    rw [sumOf_push] at h; simp only [List.map_cons, List.sum_cons, Member.own, Mem.own] at *; omega
  | .spread n off :: ms, out, syms => by
    unfold Ctx.fields
    refine .after fun _ => .after fun m => (fields_written C ms _ _).imp fun r h => ?_
    rw [sumOf_push] at h; simp only [List.map_cons, List.sum_cons, Mem.own] at *; omega

theorem cases_written (C : Ctx) : ∀ (as : List Alt) (out : Array Member) (syms : Syms),
    Says (C.cases as out syms : M σ _) fun r => sumOf Member.own out + (as.map Alt.own).sum ≤ sumOf Member.own r.1
  | [], _, _ => .pure (Nat.le_refl _)
  | .case tag args dep :: as, out, syms => by
    unfold Ctx.cases
    refine .after fun _ => (cases_written C as _ _).imp fun r h => ?_
    rw [sumOf_push] at h; simp only [List.map_cons, List.sum_cons, Member.own, Alt.own] at *; omega
  | .spread n off :: as, out, syms => by
    unfold Ctx.cases
    refine .after fun _ => .after fun m => (cases_written C as _ _).imp fun r h => ?_
    rw [sumOf_push] at h; simp only [List.map_cons, List.sum_cons, Alt.own] at *; omega

theorem node_written (C : Ctx) (last : Bool) (t : TNode) (syms : Syms) : Says (C.node last t syms : M σ _) fun r => t.written ≤ r.1.written := by
  unfold Ctx.node
  cases t with
  | param p off => dsimp only; split <;> first | exact .pure (Nat.le_add_right 1 _) | exact .throw
  | app n off args => exact .after fun _ => .after fun _ => .pure (Nat.le_add_right 1 _)
  | record closed ms =>
    refine .bind (fields_written C ms.toList #[] syms) fun r h => .pure ?_
    simp only [sumOf_empty, Nat.zero_add] at h
    exact Nat.add_le_add_left h 1
  | variant closed as off =>
    refine .ite (fun he => .ite (fun _ => .after fun _ => .pure ?_) fun _ => .throw) fun _ => .bind (cases_written C as.toList #[] syms) fun r h => .pure ?_
    · have : as = #[] := by simp only [Bool.and_eq_true, Array.isEmpty_iff] at he; exact he.2
      subst this; exact Nat.le_refl 1
    · simp only [sumOf_empty, Nat.zero_add] at h
      exact Nat.add_le_add_left h 1

theorem nodes_written (C : Ctx) (k : Nat) : ∀ (ts : List TNode) (j : Nat) (st : NodesSt),
    Says (C.nodes k ts j st : M σ _) fun r => sumOf Node.written st.nodes + (ts.map TNode.written).sum ≤ sumOf Node.written r.nodes
  | [], _, _ => .pure (Nat.le_refl _)
  | t :: ts, j, st => by
    unfold Ctx.nodes
    refine .after fun _ => .bind (node_written C _ t _) fun r h => (nodes_written C k ts _ _).imp fun r' h' => ?_
    dsimp only at h'
    rw [sumOf_push] at h'; simp only [List.map_cons, List.sum_cons]; omega

theorem resolveFrom_written {units : Array SUnit} (hw : ∀ u : Nat, (units[u]!).Whole) (defs : Array TDef) (scopes : Array (Std.HashMap String Named)) (lenient : Bool) :
    ∀ (ds : List TDef) (k : Nat) (R : Resolved),
      Says (resolveFrom units defs scopes lenient ds k R : M σ _) fun r => sumOf Node.written R.nodes + (ds.map (TDef.written units)).sum ≤ sumOf Node.written r.nodes
  | [], _, _ => .pure (Nat.le_refl _)
  | d :: ds, k, R => by
    unfold resolveFrom
    refine .after fun _ => ?_
    split
    · next hs =>
      refine (resolveFrom_written hw defs scopes lenient ds (k + 1) _).imp fun r h => ?_
      simp only [List.map_cons, List.sum_cons, TDef.written, hs] at *; omega
    · next td hs =>
      have hb : bodyOf units d td = td.body := by unfold bodyOf; rw [(hw d.unit).2]; rfl
      dsimp only
      rw [hb]
      refine .after fun _ => .bind (nodes_written _ k td.body.toList 0 _) fun st h => (resolveFrom_written hw defs scopes lenient ds (k + 1) _).imp fun r h' => ?_
      simp only [List.map_cons, List.sum_cons, TDef.written, hs, TypeDef.written, sumOf] at *; omega

/-! ## The size of a definition counts its nodes and their members -/

/-- The fields or cases of a node. -/
def ownAt (R : Resolved) (v : Nat) : Nat := ((R.nodes[v]!).members.map Member.own).sum

theorem membersOf_own (R : Resolved) (heads : Array Follow) (count : Array Nat) (ms : List Member) :
    (ms.map Member.own).sum ≤ membersOf R heads count ms ∨ 2 ^ 26 ≤ membersOf R heads count ms := by
  have go : ∀ (ms : List Member) (n k : Nat), k ≤ n ∨ 2 ^ 26 ≤ n →
      k + (ms.map Member.own).sum ≤ ms.foldl (fun n m => match m with
        | .spread e _ => sat (n + count[heads[R.defs[e]!.root]!.node]!)
        | _ => n + 1) n ∨ 2 ^ 26 ≤ ms.foldl (fun n m => match m with
        | .spread e _ => sat (n + count[heads[R.defs[e]!.root]!.node]!)
        | _ => n + 1) n := by
    intro ms
    induction ms with
    | nil => intro n k h; exact h
    | cons m ms ih =>
      intro n k h
      have e : k + ((m :: ms).map Member.own).sum = (k + m.own) + (ms.map Member.own).sum := by simp only [List.map_cons, List.sum_cons]; omega
      rw [e, List.foldl_cons]
      apply ih
      cases m <;> simp only [Member.own, sat] <;> omega
  have := go ms 0 0 (.inl (Nat.le_refl _))
  rwa [Nat.zero_add] at this

theorem sizeNodes_written (R : Resolved) (F : Array Follow) : ∀ (m v : Nat) (count : Array Nat) (size k : Nat), k ≤ size ∨ 2 ^ 26 ≤ size →
    k + total (ownAt R) m v ≤ (sizeNodes R F m v count size).2 ∨ 2 ^ 26 ≤ (sizeNodes R F m v count size).2
  | 0, _, _, _, _, h => h
  | m + 1, v, count, size, k, h => by
    unfold sizeNodes
    have e : k + total (ownAt R) (m + 1) v = (k + ownAt R v) + total (ownAt R) m (v + 1) := by simp only [total]; omega
    rw [e]
    have step : ∀ ms : Array Member, ownAt R v = (ms.toList.map Member.own).sum → k + ownAt R v ≤ sat (size + membersOf R F count ms.toList) ∨ 2 ^ 26 ≤ sat (size + membersOf R F count ms.toList) := fun ms ho => by
      have := membersOf_own R F count ms.toList
      rw [ho]; simp only [sat]; omega
    split
    · next ms hn => exact sizeNodes_written R F m (v + 1) _ _ _ (step ms (by unfold ownAt; rw [hn]; rfl))
    · next ms hn => exact sizeNodes_written R F m (v + 1) _ _ _ (step ms (by unfold ownAt; rw [hn]; rfl))
    · next h1 h2 =>
      have ho : ownAt R v = 0 := by
        unfold ownAt Node.members
        split
        · next hn => exact absurd hn (h1 _ _)
        · next hn => exact absurd hn (h2 _ _)
        · rfl
      rw [ho]
      exact sizeNodes_written R F m (v + 1) _ _ _ h

theorem sizeDefs_written (R : Resolved) (F : Array Follow) {k : Nat} (hk : k < R.defs.size) : ∀ (ks : List Nat) (count out : Array Nat), out.size = R.defs.size → k ∈ ks →
    (R.defs[k]!).count + total (ownAt R) (R.defs[k]!).count (R.defs[k]!).base ≤ (sizeDefs R F ks count out)[k]! ∨ 2 ^ 26 ≤ (sizeDefs R F ks count out)[k]!
  | [], _, _, _, h => nomatch h
  | j :: ks, count, out, ho, h => by
    unfold sizeDefs
    dsimp only
    by_cases hm : k ∈ ks
    · exact sizeDefs_written R F hk ks _ _ (by simp [ho]) hm
    · have : k = j := (List.mem_cons.mp h).resolve_right hm
      subst this
      rw [sizeDefs_other R F ks _ _ hm, state_set (by rw [ho]; exact hk), ite_eq_left rfl]
      exact sizeNodes_written R F _ _ _ _ _ (.inl (Nat.le_refl _))

/-- All sizes together count every node, field and case. -/
theorem sizes_written {R : Resolved} (hR : R.Good) {F : Array Follow} {order : Array Nat} (ho : Orders R.defs.size order) {defs : Array TDef}
    (hd : WithSizes R (sizeDefs R F order.toList (Array.replicate R.nodes.size 0) (Array.replicate R.defs.size 0)) defs)
    (hsum : entryWeight * (defs.toList.map TDef.size).sum ≤ loadBudget) : sumOf Node.written R.nodes ≤ (defs.toList.map TDef.size).sum := by
  have e1 : sumOf Node.written R.nodes = total (fun v => 1 + ownAt R v) R.nodes.size 0 := total_array Node.written R.nodes
  have e2 := total_array TDef.size defs
  obtain ⟨-, hs, -⟩ := sizes_charged ho rfl hd hsum
  rw [e1, ← hR.upto.cover, e2, hd.size, total_array (fun d : TDef => total (fun v => 1 + ownAt R v) d.count d.base) R.defs]
  refine total_le _ _ fun k _ hk => ?_
  have h3 : k < R.defs.size := by omega
  rw [hd.get k h3]
  have h4 := sizeDefs_written R F h3 order.toList (Array.replicate R.nodes.size 0) (Array.replicate R.defs.size 0) (by simp) (ho.has h3)
  have h5 := hs k h3
  have h6 : ∀ m v, total (fun v => 1 + ownAt R v) m v = m + total (ownAt R) m v := by
    intro m
    induction m with
    | zero => intro v; rfl
    | succ m ih => intro v; simp only [total, ih]; omega
  rw [h6]
  dsimp only
  omega

/-! ## Nothing takes entries back -/

theorem chain_charges (R : Resolved) (defs : Array TDef) (s : TSt) (heads : Array (Option Pos)) : ∀ (m : Nat) (path : Array Nat) (cur : Pos), Charges 0 (chain R defs s heads m path cur : M σ _)
  | 0, _, _ => by unfold chain; exact .throw
  | m + 1, path, cur => by
    unfold chain
    refine Charges.tick.bind0 fun _ => ?_
    split
    · exact .pure
    · exact chain_charges R defs s heads m _ _
    · split
      · exact .pure
      · exact chain_charges R defs s heads m _ _

theorem headsFrom_charges (R : Resolved) (defs : Array TDef) (s : TSt) : ∀ (m i : Nat) (heads : Array (Option Pos)), Charges 0 (headsFrom R defs s m i heads : M σ _)
  | 0, _, _ => .pure
  | m + 1, i, heads => by
    unfold headsFrom
    exact Charges.tick.bind0 fun _ => .ite (headsFrom_charges R defs s m _ _) ((chain_charges R defs s heads _ _ _).bind0 fun _ => Charges.tick.bind0 fun _ => headsFrom_charges R defs s m _ _)

theorem instHeads_charges (R : Resolved) (defs : Array TDef) : Charges 0 (instHeads R defs) := by
  unfold instHeads
  exact .get fun _ => (headsFrom_charges R defs _ _ _ _).bind0 fun _ => Charges.tick.bind0 fun _ => fun _ _ _ h => by cases h; exact Nat.le_refl _

theorem addFields_charges (d : TDef) (off : Nat) : ∀ (fs : List CField) (st : Fields), Charges 0 (addFields d off fs st : M σ _)
  | [], _ => .pure
  | _ :: fs, _ => by unfold addFields; exact Charges.tick.bind0 fun _ => .ite .throw (addFields_charges d off fs _)
theorem addCases_charges (d : TDef) (off : Nat) : ∀ (cs : List CCase) (st : Cases), Charges 0 (addCases d off cs st : M σ _)
  | [], _ => .pure
  | _ :: cs, _ => by unfold addCases; exact Charges.tick.bind0 fun _ => .ite .throw (addCases_charges d off cs _)

theorem dropped_charges (K : Copying) (d : TDef) (m : Member) : Charges 0 (K.dropped d m : M σ _) := by
  unfold Copying.dropped
  split
  · exact .ite (fun _ _ _ h => by cases h; exact Nat.le_refl _) .pure
  · exact .pure

theorem record_charges (K : Copying) (d : TDef) (shapes : Array Shape) : ∀ (ms : List Member) (st : Fields), Charges 0 (K.record d shapes ms st : M σ _)
  | [], _ => .pure
  | m :: ms, _ => by
    unfold Copying.record
    exact Charges.tick.bind0 fun _ => (addFields_charges d _ _ _).bind0 fun _ => (dropped_charges K d m).bind0 fun _ => record_charges K d shapes ms _
theorem variant_charges (K : Copying) (d : TDef) (shapes : Array Shape) : ∀ (ms : List Member) (st : Cases), Charges 0 (K.variant d shapes ms st : M σ _)
  | [], _ => .pure
  | m :: ms, _ => by
    unfold Copying.variant
    exact Charges.tick.bind0 fun _ => (addCases_charges d _ _ _).bind0 fun _ => (dropped_charges K d m).bind0 fun _ => variant_charges K d shapes ms _

theorem copyNodes_charges (K : Copying) (d : TDef) : ∀ (m v : Nat) (shapes : Array Shape), Charges 0 (K.nodes d m v shapes : M σ _)
  | 0, _, _ => .pure
  | m + 1, v, shapes => by
    unfold Copying.nodes
    refine Charges.tick.bind0 fun _ => ?_
    split
    · exact (record_charges K d shapes _ _).bind0 fun _ => copyNodes_charges K d m _ _
    · exact (variant_charges K d shapes _ _).bind0 fun _ => copyNodes_charges K d m _ _
    · exact copyNodes_charges K d m _ _

theorem defsOf_charges (K : Copying) : ∀ (ks : List Nat) (shapes : Array Shape), Charges 0 (K.defsOf ks shapes : M σ _)
  | [], _ => .pure
  | _ :: ks, _ => by unfold Copying.defsOf; exact Charges.tick.bind0 fun _ => (copyNodes_charges K _ _ _ _).bind0 fun _ => defsOf_charges K ks _

theorem StepsLe.charges {α : Type} {x : M σ α} {k : Nat} {P : α → Prop} (h : StepsLe x k P) : Charges 0 x := fun s _ _ hr => Nat.le_of_eq ((h s).ok hr).2.entries.symm
theorem Rising.charges {α : Type} {x : TM α} (h : Rising x) : Charges 0 x := fun s _ _ hr => (h s).ok hr

/-! ## All of it -/

theorem buildTypes_once {units : Array SUnit} (hp : ∀ u ∈ units, u.file.Parsed) (hw : ∀ u ∈ units, u.Whole) (lenient : Bool) {s t : LoadSt TSt} (hc : s.cost ≤ loadBudget)
    {r : Types × Array Follow} (h : buildTypes units lenient s = .ok r t) : s.entries + sumOf (fun u : SUnit => u.file.written) units ≤ t.entries := by
  have hw' : ∀ u : Nat, (units[u]!).Whole := fun u => by
    by_cases hu : u < units.size
    · rw [getElem!_pos units u hu]; exact hw _ (Array.getElem_mem hu)
    · rw [getElem!_neg units u hu]; exact ⟨fun k => by show (({} : Std.HashSet Nat).contains k) = false; simp, fun k => by show (({} : Std.HashSet Nat).contains k) = false; simp⟩
  unfold buildTypes at h
  obtain ⟨⟨defs0, scopes⟩, t1, h1, h⟩ := bind_ok h
  dsimp only at h
  obtain ⟨R, t2, h2, h⟩ := bind_ok h
  obtain ⟨S, t3, h3, h⟩ := bind_ok h
  obtain ⟨F, t4, h4, h⟩ := bind_ok h
  obtain ⟨first, t5, h5, h⟩ := bind_ok h
  obtain ⟨_, t6, h6, h⟩ := bind_ok h
  obtain ⟨order, t7, h7, h⟩ := bind_ok h
  obtain ⟨defs, t8, h8, h⟩ := bind_ok h
  obtain ⟨_, t9, h9, h⟩ := bind_ok h
  obtain ⟨Fa, t10, h10, h⟩ := bind_ok h
  obtain ⟨closed, t11, h11, h⟩ := bind_ok h
  obtain ⟨_, t12, h12, h⟩ := bind_ok h
  obtain ⟨shapes, t13, h13, h⟩ := bind_ok h
  have e13 : t = t13 := by cases h; rfl
  obtain ⟨⟨a1, a2, a3, a4⟩, k1⟩ := ((declare_takes hp) s).ok h1
  obtain ⟨⟨hR, b1, b2, b3⟩, k2⟩ := ((resolve_takes a1 a2 a4) t1).ok h2
  obtain ⟨hS, k3⟩ := ((follow_takes hR true) t2).ok h3
  obtain ⟨hF, k4⟩ := ((follow_takes hR false) t3).ok h4
  obtain ⟨hf, k5⟩ := ((starts_takes R) t4).ok h5
  obtain ⟨_, k6⟩ := ((checkGrowth_takes hR hf.2 b3) t5).ok h6
  obtain ⟨ho, k7⟩ := ((spreadOrder_takes hR F) t6).ok h7
  obtain ⟨hd, k8⟩ := ((sizes_takes hR F ho) t7).ok h8
  have k := ((((((k1.trans k2).trans k3).trans k4).trans k5).trans k6).trans k7).trans k8
  obtain ⟨_, _, _, g4, g5⟩ := ((chargeAll_runs defs.toList t8 (by rw [k.cost]; exact hc))).ok h9
  have c10 := (facts_takes hR hf.2 S).charges _ _ _ h10
  have c11 := (instances_rising _ _ _).charges _ _ _ h11
  have c12 := instHeads_charges _ _ _ _ _ h12
  have c13 : t12.entries + 0 ≤ t13.entries := by
    unfold members at h13
    exact (Charges.get fun _ => defsOf_charges _ _ _) _ _ _ h13
  have w1 := declare_written hw s _ _ h1
  have w2 := resolveFrom_written hw' defs0 scopes lenient defs0.toList 0 _ t1 _ _ h2
  have w3 := sizes_written hR ho hd (by simp only [LoadSt.cost, g4, Nat.mul_add] at g5; omega)
  have ke := k.entries
  dsimp only at w1 w2
  rw [sumOf_empty] at w2
  unfold sumOf at w1 w2 w3 ⊢
  rw [e13]; omega

/--
**Every type written is an entry**: when the types of a schema's files
compile, its load cost has an entry at least for each type expression, field
and case written in any of them, used or not, generic or not.
-/
theorem compileTypes_once {units : Array SUnit} (hp : ∀ u ∈ units, u.file.Parsed) (hw : ∀ u ∈ units, u.Whole) (lenient : Bool) {s t : LoadSt TSt} (h0 : s.data = {}) (hc : s.cost ≤ loadBudget)
    {T : Types} (h : compileTypes units lenient s = .ok T t) : s.entries + sumOf (fun u : SUnit => u.file.written) units ≤ t.entries := by
  unfold compileTypes at h
  obtain ⟨⟨T', S⟩, t1, h1, h⟩ := bind_ok h
  have h2 := buildTypes_once hp hw lenient hc h1
  obtain ⟨⟨⟨R, F, defs, st, st', closed, shapes, he, hl, -, -⟩, -⟩, -⟩ := (buildTypes_runs hp lenient h0 hc).ok h1
  dsimp only at he h
  subst he
  obtain ⟨_, t2, h3, h⟩ := bind_ok h
  obtain ⟨_, t3, h4, h⟩ := bind_ok h
  have c1 := hl.uninhabited_takes.charges _ _ _ h3
  have c2 := (tellUnits_takes units.toList 0).charges _ _ _ h4
  have e : t = t3 := by cases h; rfl
  rw [e]; omega

/--
**The pieces of the compiled types** (core §7.1, §14): at most a constant for
each definition, node, member, argument and name written (`allWeight`) and
for each entry of the load cost.
-/
theorem compileTypes_pieces {units : Array SUnit} (hp : ∀ u ∈ units, u.file.Parsed) {lenient : Bool} {s t : LoadSt TSt} {T : Types} (h0 : s.data = {}) (hc : s.cost ≤ loadBudget) (h : compileTypes units lenient s = .ok T t) :
    T.pieces ≤ 3160 * allWeight units + 1050 * t.entries + 4 := by
  unfold compileTypes at h
  obtain ⟨⟨T', S⟩, t1, h1, h⟩ := bind_ok h
  obtain ⟨⟨⟨R, F, defs, st, st', closed, shapes, he, hl, _, _⟩, _, hq⟩, _⟩ := (buildTypes_runs hp lenient h0 hc).ok h1
  dsimp only at he hq h
  subst he
  obtain ⟨_, t2, h2, h⟩ := bind_ok h
  obtain ⟨_, t3, h3, h⟩ := bind_ok h
  obtain ⟨rfl, rfl⟩ := pure_ok h
  have e2 := ((hl.uninhabited_takes t1).ok h2).2.entries
  have e3 := ((tellUnits_takes units.toList 0 t2).ok h3).2.entries
  rw [e3, e2]; exact hq

end Haus.Compiled
