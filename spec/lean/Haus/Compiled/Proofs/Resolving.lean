import Haus.Compiled.Proofs.Naming
import Haus.Compiled.Proofs.Follow

/-!
# What `resolve` gives (core §14)

`resolve_takes`: the nodes of the definitions are contiguous ranges, each one
expression with its parts before each node; every node names definitions and
parameters that are there, with as many arguments as they take
(`Resolved.Good`). So `follow` never leaves the nodes (`Good.bounded`).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

variable {σ : Type}

/-! ## Sums over a range -/

/-- `f v + … + f (v + m - 1)`. -/
def total (f : Nat → Nat) : Nat → Nat → Nat
  | 0, _ => 0
  | m + 1, v => f v + total f m (v + 1)

theorem total_add (f : Nat → Nat) : ∀ (m m' v : Nat), total f (m + m') v = total f m v + total f m' (v + m)
  | 0, m', v => by simp [total]
  | m + 1, m', v => by
    have : v + 1 + m = v + (m + 1) := by omega
    have e : m + 1 + m' = m + m' + 1 := by omega
    rw [e, total, total, total_add f m m' (v + 1), this]; omega

theorem Tiles.congr {P P' : Nat → Nat → Prop} (hle : ∀ lo a, P lo a → lo ≤ a) : ∀ {as : List Nat} {lo hi l h : Nat}, l ≤ lo → hi ≤ h →
    (∀ lo a, l ≤ lo → a < h → P lo a → P' lo a) → Tiles P as lo hi → Tiles P' as lo hi
  | [], _, _, _, _, _, _, _, h => h
  | _ :: _, _, _, _, _, h1, h2, h, ⟨ha, hs⟩ => by
    have := hle _ _ ha
    have := hs.le hle
    exact ⟨h _ _ h1 (by omega) ha, hs.congr hle (by omega) h2 h⟩

theorem Nest.congr {parts parts' : Nat → List Nat} : ∀ {h lo v : Nat}, (∀ u, lo ≤ u → u ≤ v → parts' u = parts u) → Nest parts h lo v → Nest parts' h lo v
  | h + 1, lo, v, hp, ht => by
    have hv := Nest.le ht
    unfold Nest at *
    rw [hp v hv (Nat.le_refl _)]
    exact ht.congr (fun _ _ h => h.le) (Nat.le_refl _) (Nat.le_refl _) fun lo' a h1 h2 h => h.congr fun u hu hu' => hp u (by omega) (by omega)

/-- The node `v` is one of the definition `d`. -/
def TDef.Has (d : TDef) (v : Nat) : Prop := d.base ≤ v ∧ v < d.base + d.count

/-- A definition's nodes, among `nodes`: its range, the node of its type in it, one expression, each with what it names there (`defs` has all definitions). -/
structure DefOk (defs : Array TDef) (nodes : Array Node) (owner : Array Nat) (k : Nat) (d : TDef) : Prop where
  arity : d.arity = defs[k]!.arity
  params : d.paramBase = defs[k]!.paramBase
  range : d.base + d.count ≤ nodes.size
  root : d.Has d.root
  owner : ∀ v, d.Has v → owner[v]! = k
  nest : Nest (fun v => nodes[v]!.parts) maxDepth d.base (d.base + d.count - 1)
  nodes : ∀ v, d.Has v → NamesThere defs d.arity nodes[v]!

/-- What `resolve` has made so far, of the first definitions. -/
structure Resolved.Upto (defs : Array TDef) (R : Resolved) : Prop where
  size : R.owner.size = R.nodes.size
  owner : ∀ v : Nat, v < R.nodes.size → R.owner[v]! < R.defs.size ∧ R.defs[R.owner[v]!]!.Has v
  defs : ∀ k : Nat, k < R.defs.size → DefOk defs R.nodes R.owner k R.defs[k]!
  /-- The ranges are all the nodes, each once. -/
  cover : ∀ f : Nat → Nat, (R.defs.toList.map fun d => total f d.count d.base).sum = total f R.nodes.size 0

/-- What going through all nodes takes. -/
def Resolved.weight (R : Resolved) : Nat := (R.nodes.toList.map fun n => 1 + n.width).sum

theorem get_append {α : Type} [Inhabited α] {xs ys : Array α} {new : List α} (h : ys.toList = xs.toList ++ new) {v : Nat} (hv : v < xs.size) : ys[v]! = xs[v]! := by
  simp only [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, ← Array.getElem?_toList, h]
  rw [List.getElem?_append_left (by simpa using hv)]

theorem get_new {α : Type} {xs ys : Array α} {new : List α} (h : ys.toList = xs.toList ++ new) (i : Nat) : ys[xs.size + i]? = new[i]? := by
  rw [← Array.getElem?_toList, h, List.getElem?_append_right (by simp)]
  simp

theorem getElem!_of {α : Type} [Inhabited α] {xs : Array α} {v : Nat} {a : α} (h : xs[v]? = some a) : xs[v]! = a := by
  simp [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, h]

theorem push_lt {α : Type} [Inhabited α] {xs : Array α} {a : α} {i : Nat} (h : i < xs.size) : (xs.push a)[i]! = xs[i]! := get_append (new := [a]) (by simp) h

theorem push_size {α : Type} [Inhabited α] {xs : Array α} {a : α} : (xs.push a)[xs.size]! = a := by simp

theorem DefOk.mono {defs : Array TDef} {nodes nodes' : Array Node} {owner owner' : Array Nat} {k : Nat} {d : TDef} (h : DefOk defs nodes owner k d) {new : List Node} {new' : List Nat}
    (hn : nodes'.toList = nodes.toList ++ new) (ho : owner'.toList = owner.toList ++ new') (hs : owner.size = nodes.size) : DefOk defs nodes' owner' k d := by
  have hsz : nodes.size ≤ nodes'.size := by have := congrArg List.length hn; simp at this; omega
  have hr := h.range
  exact ⟨h.arity, h.params, by omega, h.root, fun v hv => (get_append ho (by have := hv.2; omega)).trans (h.owner v hv),
    h.nest.congr fun u h1 h2 => by
      have := h.root.1; have := h.root.2
      rw [get_append hn (by omega)],
    fun v hv => by rw [get_append hn (by have := hv.2; omega)]; exact h.nodes v hv⟩

theorem bodyOf_ok {units : Array SUnit} {d : TDef} {td : TypeDef} (h : IsBody td.body) : IsBody (bodyOf units d td) ∧ weightOf (bodyOf units d td) ≤ weightOf td.body := by
  unfold bodyOf
  split
  · refine ⟨⟨by simp, ?_⟩, ?_⟩
    · exact ⟨_, rfl, rfl⟩
    · have := weightOf_pos (ts := td.body); have := h.pos
      simp [weightOf, TNode.weight] at *; omega
  · exact ⟨h, Nat.le_refl _⟩

theorem Each.weight {C : Ctx} : ∀ {ts : List TNode} {new : List Node}, Each (FromT C) ts new → (new.map fun n => 1 + n.width).sum ≤ 3 * (ts.map TNode.weight).sum
  | [], [], _ => by simp
  | _ :: _, _ :: _, h => by have := h.1.width; have := h.2.weight; simp; omega
  | [], _ :: _, h => h.elim
  | _ :: _, [], h => h.elim

/-- One definition more. -/
theorem Resolved.Upto.next{defs : Array TDef} {R : Resolved} (hR : R.Upto defs) {C : Ctx} {st : NodesSt} {new : List Node} {body : Array TNode} {syms0 syms : Syms} {d : TDef}
    (hd : defs[R.defs.size]! = d) (hC : C.base = R.nodes.size ∧ C.defs = defs ∧ C.d = d) (hb : IsBody body)
    (h : NewNodes C R.defs.size body.toList { nodes := R.nodes, owner := R.owner, syms := syms0, item := none } st new) :
    Resolved.Upto defs { defs := R.defs.push { d with base := R.nodes.size, count := body.size, root := st.item.getD (R.nodes.size + body.size - 1), stream := st.item.isSome },
                         nodes := st.nodes, owner := st.owner, syms } := by
  obtain ⟨hC1, hC2, hC3⟩ := hC
  have hlen : new.length = body.size := by have := h.each.length; simpa using this
  have hsz : st.nodes.size = R.nodes.size + body.size := by have := congrArg List.length h.nodes; simp at this; omega
  have hso : st.owner.size = R.owner.size + body.size := by have := congrArg List.length h.owner; simp at this; omega
  have hpos := hb.pos
  generalize hd' : ({ d with base := R.nodes.size, count := body.size, root := st.item.getD (R.nodes.size + body.size - 1), stream := st.item.isSome } : TDef) = d'
  have hbase : d'.base = R.nodes.size := by rw [← hd']
  have hcount : d'.count = body.size := by rw [← hd']
  -- The new nodes, and the types they are made of.
  have node : ∀ i, i < body.size → ∃ t, body[i]? = some t ∧ FromT C t st.nodes[R.nodes.size + i]! := fun i hi => by
    have h1 : new[i]? = some new[i] := List.getElem?_eq_getElem (by omega)
    obtain ⟨t, ht, hf⟩ := h.each.get i _ h1
    refine ⟨t, by rw [← Array.getElem?_toList]; exact ht, ?_⟩
    rw [getElem!_of ((get_new h.nodes i).trans h1)]; exact hf
  have hnest : Nest (fun v => st.nodes[v]!.parts) maxDepth (R.nodes.size + 0) (R.nodes.size + (body.size - 1)) := by
    refine hb.tree.nest fun i n hn => ?_
    obtain ⟨t, ht, hf⟩ := node i (Array.getElem?_eq_some_iff.mp hn).1
    rw [hn] at ht; cases ht
    have := hf.parts; rw [hC1] at this; exact this
  have hroot : d'.Has d'.root := by
    unfold TDef.Has
    rw [hbase, hcount]
    have : d'.root = st.item.getD (R.nodes.size + body.size - 1) := by rw [← hd']
    rw [this]
    cases hi : st.item with
    | none => simp only [Option.getD_none]; omega
    | some x =>
      rcases h.item x hi with hx | ⟨t, ht, hx⟩
      · cases hx
      · obtain ⟨i, hi, ht⟩ := List.getElem_of_mem ht
        have hi' : i < body.size := by simpa using hi
        have := hnest.part (R.nodes.size + i) (by omega) (by omega) x (by
          obtain ⟨t', ht', hf⟩ := node i hi'
          have : t' = t := by rw [← Array.getElem?_toList, List.getElem?_eq_getElem hi, ht] at ht'; exact (Option.some.inj ht').symm
          subst this
          show x ∈ (st.nodes[R.nodes.size + i]! : Node).parts
          rw [hf.parts]; exact hx)
        simp only [Option.getD_some]; omega
  have hnew : DefOk defs st.nodes st.owner R.defs.size d' := by
    refine ⟨by rw [hd, ← hd'], by rw [hd, ← hd'], by omega, hroot, fun v hv => ?_, by rw [hbase, hcount, Nat.add_sub_assoc hpos]; exact hnest, fun v hv => ?_⟩
    · obtain ⟨h1, h2⟩ := hv
      have := hR.size
      obtain ⟨i, rfl⟩ : ∃ i, v = R.owner.size + i := ⟨v - R.owner.size, by omega⟩
      refine getElem!_of ((get_new h.owner i).trans ?_)
      rw [List.getElem?_map, List.getElem?_eq_getElem (by omega)]; rfl
    · obtain ⟨h1, h2⟩ := hv
      obtain ⟨i, rfl⟩ : ∃ i, v = R.nodes.size + i := ⟨v - R.nodes.size, by omega⟩
      obtain ⟨t, ht, hf⟩ := node i (by omega)
      have := hf.ok; rw [hC2, hC3] at this; rw [← hd']; exact this
  refine ⟨by have := hR.size; simp only; omega, fun v hv => ?_, fun k hk => ?_, fun f => ?_⟩
  · dsimp only at hv ⊢
    rw [Array.size_push]
    by_cases hv' : v < R.nodes.size
    · have := hR.owner v hv'
      rw [get_append h.owner (by have := hR.size; dsimp only; omega), push_lt this.1]
      exact ⟨Nat.lt_succ_of_lt this.1, this.2⟩
    · have hh : d'.Has v := ⟨by omega, by omega⟩
      rw [hnew.owner v hh, push_size]
      exact ⟨by omega, hh⟩
  · dsimp only at hk ⊢
    rw [Array.size_push] at hk
    by_cases hk' : k < R.defs.size
    · rw [push_lt hk']; exact (hR.defs k hk').mono h.nodes h.owner hR.size
    · have : k = R.defs.size := by omega
      subst this; rw [push_size]; exact hnew
  · simp only [Array.toList_push, List.map_append, List.sum_append, List.map_cons, List.sum_cons, List.map_nil, List.sum_nil, hR.cover, hbase, hcount, hsz, total_add, Nat.zero_add, Nat.add_zero]

theorem resolveFrom_takes {units : Array SUnit} {defs : Array TDef} {scopes : Array (Std.HashMap String Named)} {lenient : Bool}
    (hd : ∀ d ∈ defs, Sourced units d) (hs : ∀ u : Nat, InScope defs.size scopes[u]!) : ∀ (ds : List TDef) (R : Resolved), defs.toList.drop R.defs.size = ds → R.Upto defs →
    StepsLe (resolveFrom units defs scopes lenient ds R.defs.size R : M σ _) (2 * (ds.map (TDef.weight units)).sum) fun R' =>
      R'.Upto defs ∧ R'.defs.size = R.defs.size + ds.length ∧ R'.weight ≤ R.weight + 3 * (ds.map (TDef.weight units)).sum
  | [], R, _, h => .pure ⟨h, rfl, by simp⟩
  | d :: ds, R, he, h => by
    have he' : defs.toList.drop (R.defs.size + 1) = ds := by rw [← List.drop_drop, he]; rfl
    have hk : defs[R.defs.size]! = d := by
      have : defs.toList[R.defs.size]? = some d := by rw [← List.head?_drop, he]; rfl
      exact getElem!_of (by rw [← Array.getElem?_toList]; exact this)
    obtain ⟨td, h1, h2, h3⟩ := hd d (by rw [← Array.mem_toList_iff]; exact List.mem_of_mem_drop (he ▸ List.mem_cons_self))
    unfold resolveFrom
    simp only [h1]
    obtain ⟨hb, hw⟩ := bodyOf_ok (units := units) (d := d) h3
    have hW : d.weight units = 1 + (td.params.size + weightOf td.body) := by simp only [TDef.weight, h1, TypeDef.weight]
    refine (StepsLe.tick ((numbered_takes td.params.toList 0 {} (fun p j hj => by simp at hj)).bind
      (m := 2 * weightOf td.body + 2 * (ds.map (TDef.weight units)).sum) fun params hp => ?_)).le (by simp [hW]; omega)
    refine ((nodes_takes (C := { units, defs, scope := scopes[d.unit]!, params, d, base := R.nodes.size, count := (bodyOf units d td).size, lenient }) ?_ R.defs.size (bodyOf units d td).toList 0 _).bind
      (m := 2 * (ds.map (TDef.weight units)).sum) fun st hst => ?_).le (by have : ((bodyOf units d td).toList.map TNode.weight).sum = weightOf (bodyOf units d td) := rfl; omega)
    · refine ⟨fun n e hn => ?_, fun p i hi => ?_⟩
      · simp only [Ctx.named] at hn
        cases hg : (scopes[d.unit]!).get? n with
        | some x => rw [hg] at hn; cases hn; exact hs d.unit n e (by simpa using hg)
        | none => rw [hg] at hn; exact absurd (preludeScope_known n e (by simpa using hn)) (by omega)
      · have := hp p i hi
        rw [← h2]; simpa using this
    · obtain ⟨new, hst⟩ := hst
      have hn := h.next hk ⟨rfl, rfl, rfl⟩ hb (syms := st.syms) hst
      have hsz : R.defs.size + 1 = (R.defs.push { d with base := R.nodes.size, count := (bodyOf units d td).size, root := st.item.getD (R.nodes.size + (bodyOf units d td).size - 1), stream := st.item.isSome }).size := by simp
      have ih := resolveFrom_takes (lenient := lenient) hd hs ds _ (by rw [← hsz]; exact he') hn
      dsimp only at ih
      rw [← hsz] at ih
      refine ih.imp fun R' h' => ⟨h'.1, by rw [h'.2.1]; simp; omega, ?_⟩
      have h4 := h'.2.2
      have h5 := hst.each.weight
      have h6 : ((bodyOf units d td).toList.map TNode.weight).sum = weightOf (bodyOf units d td) := rfl
      rw [h6] at h5
      simp only [Resolved.weight, hst.nodes, List.map_append, List.sum_append, List.map_cons, List.sum_cons] at h4 ⊢
      omega

/-- The nodes of a schema as every later step relies on. -/
structure Resolved.Good (R : Resolved) : Prop where
  upto : R.Upto R.defs

theorem NamesThere.defs {defs defs' : Array TDef} {arity : Nat} {node : Node} (h : NamesThere defs arity node) (hs : defs'.size = defs.size) (ha : ∀ k, k < defs.size → defs'[k]!.arity = defs[k]!.arity) :
    NamesThere defs' arity node :=
  ⟨h.param, fun e args he => by have := h.named e args he; rw [hs, ha e this.1]; exact this, fun e off he => by have := h.spread e off he; rw [hs, ha e this.1]; exact this⟩

theorem Resolved.Upto.good{defs : Array TDef} {R : Resolved} (h : R.Upto defs) (hs : R.defs.size = defs.size) : R.Good :=
  ⟨h.size, h.owner, fun k hk => by
    have := h.defs k hk
    exact ⟨rfl, rfl, this.range, this.root, this.owner, this.nest, fun v hv => (this.nodes v hv).defs hs fun j hj => (h.defs j (by omega)).arity⟩, h.cover⟩

theorem resolve_takes {units : Array SUnit} {defs : Array TDef} {scopes : Array (Std.HashMap String Named)} {lenient : Bool}
    (hd : ∀ d ∈ defs, Sourced units d) (hs : ∀ u : Nat, InScope defs.size scopes[u]!) {W : Nat} (hW : ∀ d ∈ defs, d.paramBase + d.arity ≤ W) :
    StepsLe (resolve units defs scopes lenient : M σ _) (2 * weightIn units defs) fun R => R.Good ∧ R.weight ≤ 3 * weightIn units defs ∧
      R.defs.size ≤ weightIn units defs ∧ ∀ d ∈ R.defs, d.paramBase + d.arity ≤ W := by
  unfold resolve
  have h0 : Resolved.Upto defs { defs := #[] } := ⟨rfl, fun v hv => absurd hv (by simp), fun k hk => absurd hk (by simp), fun _ => rfl⟩
  refine (resolveFrom_takes hd hs defs.toList { defs := #[] } rfl h0).imp fun R h => ?_
  have hsz : R.defs.size = defs.size := by rw [h.2.1]; simp
  refine ⟨h.1.good hsz, by have := h.2.2; simpa [Resolved.weight, weightIn] using this, ?_, fun d hd => ?_⟩
  · have : ∀ l : List TDef, l.length ≤ (l.map (TDef.weight units)).sum := by
      intro l
      induction l with
      | nil => simp
      | cons d l ih => have : 1 ≤ d.weight units := by unfold TDef.weight; split <;> omega
                       simp; omega
    have := this defs.toList
    rw [hsz]; exact this
  · obtain ⟨k, hk, rfl⟩ := Array.getElem_of_mem hd
    have hd := h.1.defs k hk
    have e : R.defs[k]! = R.defs[k] := getElem!_pos R.defs k hk
    rw [← e, hd.arity, hd.params, getElem!_pos defs k (by omega)]
    exact hW _ (Array.getElem_mem _)

/-! ## What the nodes name -/

namespace Resolved.Good
variable {R : Resolved}

theorem owned (h : R.Good) {v : Nat} (hv : v < R.nodes.size) : R.owner[v]! < R.defs.size ∧ R.defs[R.owner[v]!]!.Has v := h.upto.owner v hv
theorem inside (h : R.Good) {k v : Nat} (hk : k < R.defs.size) (hv : R.defs[k]!.Has v) : v < R.nodes.size := by have := (h.upto.defs k hk).range; have := hv.2; omega
theorem root (h : R.Good) {k : Nat} (hk : k < R.defs.size) : R.defs[k]!.Has R.defs[k]!.root := (h.upto.defs k hk).root
theorem owner (h : R.Good) {k v : Nat} (hk : k < R.defs.size) (hv : R.defs[k]!.Has v) : R.owner[v]! = k := (h.upto.defs k hk).owner v hv
theorem node (h : R.Good) {k v : Nat} (hk : k < R.defs.size) (hv : R.defs[k]!.Has v) : NamesThere R.defs R.defs[k]!.arity R.nodes[v]! := (h.upto.defs k hk).nodes v hv

/-- The parts of a node are nodes of its definition, before it. -/
theorem part (h : R.Good) {k v a : Nat} (hk : k < R.defs.size) (hv : R.defs[k]!.Has v) (ha : a ∈ R.nodes[v]!.parts) : R.defs[k]!.Has a ∧ a < v := by
  have := (h.upto.defs k hk).nest.part v hv.1 (by have := hv.2; omega) a ha
  exact ⟨⟨this.1, by have := hv.2; omega⟩, this.2⟩

theorem bounded (h : R.Good) : R.Bounded := by
  refine ⟨fun v d args hv hn => ?_, fun v w a hv hn => ?_⟩
  · obtain ⟨h1, h2⟩ := h.owned hv
    have := (h.node h1 h2).named d args hn
    exact ⟨h.inside this.1 (h.root this.1), fun a ha => h.inside h1 (h.part h1 h2 (a := a) (by rw [hn]; simpa [Node.parts] using ha)).1⟩
  · obtain ⟨h1, h2⟩ := h.owned hv
    exact h.inside h1 (h.part h1 h2 (a := a) (by rw [hn]; simp [Node.parts])).1

end Resolved.Good

end Haus.Compiled
