import Haus.Compiled.Proofs.Ordering

/-!
# The order of the definitions, their sizes, and what instances need (core §14)

`spreadOrder_takes`: a constant number of steps for each node, member and
argument, and an order that has each definition once (`Orders`).
`sizes_takes`: the same for the sizes, which are at least the nodes of a
definition. `facts_takes`: whether each node stands in an argument
(`ArgsClosed`), and the parameters of the records and variants that do.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

variable {σ : Type}

theorem StepsLe.ite {α : Type} {c : Prop} [Decidable c] {x y : M σ α} {k : Nat} {P : α → Prop} (hx : StepsLe x k P) (hy : StepsLe y k P) : StepsLe (if c then x else y) k P := by
  split
  · exact hx
  · exact hy

/-- What a node takes to go through. -/
def nodeCost (R : Resolved) (v : Nat) : Nat := 1 + (R.nodes[v]!).width

theorem weight_total (R : Resolved) : R.weight = total (nodeCost R) R.nodes.size 0 := total_array (fun n : Node => 1 + n.width) R.nodes

theorem width_pos : ∀ m : Member, 1 ≤ m.width
  | .field .. => Nat.le_refl _
  | .case .. => Nat.le_add_right _ _
  | .spread .. => Nat.le_refl _

theorem members_width (n : Node) : n.members.length ≤ n.width := by
  have : ∀ l : List Member, l.length ≤ (l.map Member.width).sum := by
    intro l
    induction l with
    | nil => simp
    | cons m l ih => have := width_pos m; simp only [List.length_cons, List.map_cons, List.sum_cons]; omega
  cases n <;> first | exact this _ | exact Nat.zero_le _

/-! ## What each definition needs first -/

theorem spreadsOf_length : ∀ ms : List Member, (spreadsOf ms).length ≤ ms.length
  | [] => Nat.le_refl _
  | .spread e _ :: ms => by have := spreadsOf_length ms; simp only [spreadsOf, List.length_cons]; omega
  | .field .. :: ms => by have := spreadsOf_length ms; simp only [spreadsOf, List.length_cons]; omega
  | .case .. :: ms => by have := spreadsOf_length ms; simp only [spreadsOf, List.length_cons]; omega

theorem spreadEdges_takes (R : Resolved) : ∀ (m v : Nat) (out : Array Nat), StepsLe (spreadEdges R m v out : M σ _) (total (nodeCost R) m v) fun r => r.size ≤ out.size + total (nodeCost R) m v
  | 0, _, _ => .pure (Nat.le_refl _)
  | m + 1, v, out => by
    unfold spreadEdges
    refine StepsLe.tick ((spreadEdges_takes R m (v + 1) _).imp fun r h => ?_)
    have := spreadsOf_length R.nodes[v]!.members
    have := members_width R.nodes[v]!
    have e : (out ++ spreadsOf R.nodes[v]!.members).size = out.size + (spreadsOf R.nodes[v]!.members).length := by rw [← Array.length_toList]; simp
    rw [e] at h
    simp only [total, nodeCost] at h ⊢; omega

theorem nameEdges_takes (R : Resolved) (heads : Array Follow) : ∀ (m v : Nat) (out : Array Nat), StepsLe (nameEdges R heads m v out : M σ _) m fun r => r.size ≤ out.size + m
  | 0, _, _ => .pure (Nat.le_refl _)
  | m + 1, v, out => by
    unfold nameEdges
    refine (StepsLe.tick (m := m) ?_).le (by omega)
    split
    · split
      · exact (nameEdges_takes R heads m _ _).imp fun r h => by rw [Array.size_push] at h; omega
      · exact .pure (by rw [Array.size_push]; omega)
    · exact .pure (by omega)

/-- What finding the needs of a definition takes. -/
def needCost (R : Resolved) (d : TDef) : Nat := 1 + total (nodeCost R) d.count d.base + d.count

theorem edgesOf_push (adj : Array (Array Nat)) (out : Array Nat) : edgesOf (adj.push out) = edgesOf adj + out.size := by simp [edgesOf]

theorem needsOf_takes (R : Resolved) (heads : Array Follow) : ∀ (ds : List TDef) (adj : Array (Array Nat)), StepsLe (needsOf R heads ds adj : M σ _) (ds.map (needCost R)).sum fun r =>
    r.size = adj.size + ds.length ∧ edgesOf r ≤ edgesOf adj + (ds.map (needCost R)).sum
  | [], adj => .pure ⟨rfl, Nat.le_refl _⟩
  | d :: ds, adj => by
    unfold needsOf
    refine (StepsLe.tick ((spreadEdges_takes R d.count d.base #[]).bind (m := d.count + (ds.map (needCost R)).sum) fun a ha =>
      (nameEdges_takes R heads d.count d.root a).bind (m := (ds.map (needCost R)).sum) fun b hb =>
      (needsOf_takes R heads ds (adj.push b)).imp fun r h => ?_)).le (by simp only [List.map_cons, List.sum_cons, needCost]; omega)
    refine ⟨by rw [h.1]; simp; omega, ?_⟩
    have := h.2
    rw [edgesOf_push] at this
    have e : (#[] : Array Nat).size = 0 := rfl
    rw [e] at ha
    simp only [List.map_cons, List.sum_cons, needCost]; omega

theorem needs_sum {R : Resolved} (hR : R.Good) : (R.defs.toList.map (needCost R)).sum = R.defs.size + R.weight + R.nodes.size := by
  have e : (R.defs.toList.map (needCost R)).sum = R.defs.toList.length + (R.defs.toList.map fun d => total (nodeCost R) d.count d.base).sum + (R.defs.toList.map TDef.count).sum := by
    rw [← sum_map_one, ← sum_map_add, ← sum_map_add]
    exact congrArg List.sum (List.map_congr_left fun d _ => by simp only [needCost])
  rw [e, hR.counts, hR.upto.cover, ← weight_total, Array.length_toList]

/-! ## The order -/

/-- `order` has each of the definitions once: a sum over it is one over them. -/
structure Orders (n : Nat) (order : Array Nat) : Prop where
  size : order.size = n
  once : ∀ f : Nat → Nat, f n = 0 → total (fun i => f order[i]!) n 0 = total f n 0

theorem sizesOf_takes (n : Nat) (comp : Array Nat) : StepsLe (sizesOf n comp : M σ _) comp.size fun r => ∀ c, c < n → r[c]! = comp.toList.count c := by
  unfold sizesOf
  refine (StepsLe.tick (m := 0) ?_).le (Nat.le_refl _)
  refine .pure fun c hc => ?_
  have : ∀ (l : List Nat) (out : Array Nat), out.size = n → (l.foldl (fun out c => out.modify c (· + 1)) out)[c]! = out[c]! + l.count c := by
    intro l
    induction l with
    | nil => intro out _; simp
    | cons x l ih =>
      intro out ho
      rw [List.foldl_cons, ih _ (by simpa using ho), List.count_cons]
      have : (out.modify x (· + 1))[c]! = out[c]! + if x = c then 1 else 0 := by
        rw [getElem!_pos _ c (by simp; omega), getElem!_pos out c (by omega), Array.getElem_modify]
        split <;> rfl
      rw [this]; simp only [beq_iff_eq]; omega
  rw [← Array.foldl_toList, this _ _ (by simp)]
  simp [hc]

theorem count_two {l : List Nat} {i j c : Nat} (hij : i < j) (hi : l[i]? = some c) (hj : l[j]? = some c) : 2 ≤ l.count c := by
  have e := List.take_append_drop j l
  rw [← e, List.count_append]
  have h1 : c ∈ l.take j := List.mem_of_getElem? (i := i) (by rw [List.getElem?_take_of_lt hij]; exact hi)
  have h2 : c ∈ l.drop j := List.mem_of_getElem? (i := 0) (by rw [List.getElem?_drop]; exact hj)
  have := List.count_pos_iff.mpr h1
  have := List.count_pos_iff.mpr h2
  omega

theorem placed_takes {R : Resolved} {adj : Array (Array Nat)} {comp members : Array Nat} {n : Nat} (hc : comp.size = n) (hn : ∀ v, v < n → comp[v]! < n)
    (hm : ∀ c, c < n → members[c]! = comp.toList.count c) : ∀ (ds : List TDef) (k : Nat) (order : Array Nat), k + ds.length = n → order.size = n →
    (∀ i, i < n → order[i]! = n ∨ order[i]! < k ∧ comp[order[i]!]! = i) → (∀ f : Nat → Nat, f n = 0 → total (fun i => f order[i]!) n 0 = total f k 0) →
    StepsLe (placed R adj comp members ds k order : M σ _) (total (fun k => 1 + adj[k]!.size) ds.length k) (Orders n)
  | [], k, order, hk, hs, _, h => .pure ⟨hs, (show k = n from hk) ▸ h⟩
  | d :: ds, k, order, hk, hs, hi, h => by
    have hk' : k < n := by simp only [List.length_cons] at hk; omega
    have hck := hn k hk'
    unfold placed
    refine StepsLe.tick ?_
    split
    · exact .throw nofun
    · next hx =>
      simp only [Bool.or_eq_true, decide_eq_true_eq, not_or] at hx
      have h1 := hx.1
      rw [hm _ hck] at h1
      -- The place is free: no other definition has the same component.
      have free : order[comp[k]!]! = n := by
        refine (hi _ hck).resolve_right fun ⟨h2, h3⟩ => ?_
        have get : ∀ v, v < n → comp.toList[v]? = some comp[v]! := fun v hv => by
          rw [Array.getElem?_toList, getElem!_pos comp v (by omega)]; exact Array.getElem?_eq_getElem _
        exact h1 (count_two h2 (by rw [get _ (by omega), h3]) (get k hk'))
      have hset := fun i => state_set (xs := order) (v := comp[k]!) (x := k) (by omega) i
      refine placed_takes hc hn hm ds (k + 1) _ (by simp only [List.length_cons] at hk; omega) (by simpa using hs) (fun i hi' => ?_) fun f hf => ?_
      · rw [hset]
        split
        · next he => right; exact ⟨by omega, he.symm⟩
        · exact (hi i hi').imp id fun h => ⟨by omega, h.2⟩
      · have := total_set (f := fun i => f order[i]!) (f' := fun i => f (order.set! comp[k]! k)[i]!) (u := comp[k]!) (fun i hi => by simp only [hset, ite_eq_right hi]) n 0 (Nat.zero_le _) (by omega)
        have e : f (order.set! comp[k]! k)[comp[k]!]! = f k := by rw [hset, ite_eq_left rfl]
        rw [h f hf, free, hf, e] at this
        rw [total_add f k 1 0]
        simp only [total, Nat.zero_add] at this ⊢; omega

theorem spreadOrder_takes {R : Resolved} (hR : R.Good) (heads : Array Follow) :
    StepsLe (spreadOrder R heads : M σ _) (9 * R.defs.size + 3 * R.weight + 3 * R.nodes.size) (Orders R.defs.size) := by
  have hs := needs_sum hR
  unfold spreadOrder
  dsimp only
  refine ((needsOf_takes R heads R.defs.toList (Array.mkEmpty R.defs.size)).bind (m := 8 * R.defs.size + 2 * R.weight + 2 * R.nodes.size) fun adj ha => ?_).le (by omega)
  have h1 : adj.size = R.defs.size := by rw [ha.1]; simp
  have h2 : edgesOf adj ≤ R.defs.size + R.weight + R.nodes.size := by
    have := ha.2
    have e : edgesOf (Array.mkEmpty R.defs.size) = 0 := by simp [edgesOf]
    rw [e] at this; omega
  refine ((scc_takes adj).bind (m := 3 * R.defs.size + R.weight + R.nodes.size) fun comp hc => ?_).le (by rw [h1]; omega)
  rw [h1] at hc
  refine ((sizesOf_takes R.defs.size comp).bind (m := 2 * R.defs.size + R.weight + R.nodes.size) fun members hm => ?_).le (by rw [hc.1]; omega)
  have get : ∀ i, i < R.defs.size → (Array.replicate R.defs.size R.defs.size)[i]! = R.defs.size := fun i hi => by simp [hi]
  refine (placed_takes hc.1 hc.2 hm R.defs.toList 0 _ (by simp) (by simp) (fun i hi => .inl (get i hi)) fun f hf => ?_).le ?_
  · have := total_le (f := fun i => f (Array.replicate R.defs.size R.defs.size)[i]!) (g := fun _ => 0) R.defs.size 0 fun i _ hi => by simp only [get i (by omega), hf]; exact Nat.le_refl _
    rw [total_const] at this
    simp only [total]; omega
  · rw [Array.length_toList, total_sum, total_const, ← h1, ← edgesOf_total]; omega

/-- A sum over the definitions in their order. -/
theorem Orders.sum {R : Resolved} (hR : R.Good) {order : Array Nat} (h : Orders R.defs.size order) (f : Nat → Nat) :
    (order.toList.map fun k => total f R.defs[k]!.count R.defs[k]!.base).sum = total f R.nodes.size 0 := by
  have h0 : total f (R.defs[R.defs.size]! : TDef).count (R.defs[R.defs.size]! : TDef).base = 0 := by
    rw [getElem!_neg _ _ (by omega)]; rfl
  rw [total_array (fun k => total f R.defs[k]!.count R.defs[k]!.base) order, h.size, h.once (fun k => total f R.defs[k]!.count R.defs[k]!.base) h0,
    ← total_array (fun d : TDef => total f d.count d.base) R.defs, hR.upto.cover]

/-! ## The sizes -/

/-- The sizes of `nodeSizes`, without its checks. -/
def sizeNodes (R : Resolved) (heads : Array Follow) : Nat → Nat → Array Nat → Nat → Array Nat × Nat
  | 0, _, count, size => (count, size)
  | m + 1, v, count, size => match R.nodes[v]! with
    | .record _ ms | .variant _ ms =>
      sizeNodes R heads m (v + 1) (count.set! v (membersOf R heads count ms.toList)) (sat (size + membersOf R heads count ms.toList))
    | _ => sizeNodes R heads m (v + 1) count size

/-- The members of all nodes after the definitions `ks`, and the sizes of these. -/
def sizeDefs (R : Resolved) (heads : Array Follow) : List Nat → Array Nat → Array Nat → Array Nat
  | [], _, out => out
  | k :: ks, count, out =>
    let r := sizeNodes R heads R.defs[k]!.count R.defs[k]!.base count R.defs[k]!.count
    sizeDefs R heads ks r.1 (out.set! k r.2)

theorem spreadKinds_takes (R : Resolved) (heads : Array Follow) (d : TDef) (record : Bool) : ∀ ms : List Member, StepsLe (spreadKinds R heads d record ms : M σ Unit) ms.length fun _ => True
  | [] => .pure trivial
  | .spread e off :: ms => by
    unfold spreadKinds
    refine (StepsLe.tick (m := ms.length) ?_).le (by simp; omega)
    dsimp only
    exact .ite (.throw nofun) (spreadKinds_takes R heads d record ms)
  | .field .. :: ms => by unfold spreadKinds; exact (StepsLe.tick (spreadKinds_takes R heads d record ms)).le (by simp; omega)
  | .case .. :: ms => by unfold spreadKinds; exact (StepsLe.tick (spreadKinds_takes R heads d record ms)).le (by simp; omega)

theorem nodeSizes_takes (R : Resolved) (heads : Array Follow) (d : TDef) : ∀ (m v : Nat) (count : Array Nat) (size : Nat),
    StepsLe (nodeSizes R heads d m v count size : M σ _) (total (nodeCost R) m v) fun r => r = sizeNodes R heads m v count size
  | 0, _, _, _ => .pure rfl
  | m + 1, v, count, size => by
    have hw := members_width R.nodes[v]!
    unfold nodeSizes sizeNodes
    simp only [total, nodeCost, Nat.add_assoc]
    refine StepsLe.tick ?_
    split
    · next c ms hn =>
      simp only [hn] at hw ⊢
      exact (((spreadKinds_takes R heads d true ms.toList).le hw).bind fun _ _ => nodeSizes_takes R heads d m (v + 1) _ _)
    · next c ms hn =>
      simp only [hn] at hw ⊢
      exact (((spreadKinds_takes R heads d false ms.toList).le hw).bind fun _ _ => nodeSizes_takes R heads d m (v + 1) _ _)
    · next h1 h2 =>
      split
      · next hn => exact absurd hn (h1 _ _)
      · next hn => exact absurd hn (h2 _ _)
      · exact (nodeSizes_takes R heads d m (v + 1) _ _).le (Nat.le_add_left _ _)

theorem sizesFrom_takes (R : Resolved) (heads : Array Follow) : ∀ (ks : List Nat) (count out : Array Nat),
    StepsLe (sizesFrom R heads ks count out : M σ _) (ks.length + (ks.map fun k => total (nodeCost R) R.defs[k]!.count R.defs[k]!.base).sum) fun r => r = sizeDefs R heads ks count out
  | [], _, _ => .pure rfl
  | k :: ks, count, out => by
    unfold sizesFrom sizeDefs
    dsimp only
    refine (StepsLe.tick ((nodeSizes_takes R heads R.defs[k]! _ _ count _).bind (m := ks.length + (ks.map fun k => total (nodeCost R) R.defs[k]!.count R.defs[k]!.base).sum)
      fun r hr => ?_)).le (by simp only [List.length_cons, List.map_cons, List.sum_cons]; omega)
    subst hr
    exact sizesFrom_takes R heads ks _ _

/-- The definitions with their sizes: nothing else is changed. -/
structure WithSizes (R : Resolved) (sizes : Array Nat) (defs : Array TDef) : Prop where
  size : defs.size = R.defs.size
  get : ∀ k, k < R.defs.size → defs[k]! = { R.defs[k]! with size := sizes[k]! }

theorem sized_takes (sizes : Array Nat) : ∀ (ds : List TDef) (out : Array TDef), StepsLe (sized sizes ds out : M σ _) ds.length fun r =>
    r.toList = out.toList ++ (ds.zipIdx out.size).map fun p => { p.1 with size := sizes[p.2]! }
  | [], out => .pure (by simp)
  | d :: ds, out => by
    unfold sized
    refine (StepsLe.tick ((sized_takes sizes ds _).imp fun r h => ?_)).le (by simp; omega)
    rw [h]; simp

theorem sizes_takes {R : Resolved} (hR : R.Good) (heads : Array Follow) {order : Array Nat} (ho : Orders R.defs.size order) :
    StepsLe (sizes R heads order : M σ _) (2 * R.defs.size + R.weight)
      (WithSizes R (sizeDefs R heads order.toList (Array.replicate R.nodes.size 0) (Array.replicate R.defs.size 0))) := by
  unfold sizes
  refine ((sizesFrom_takes R heads order.toList _ _).bind (m := R.defs.size) fun r hr => ?_).le (by
    rw [ho.sum hR, ← weight_total, Array.length_toList, ho.size]; omega)
  subst hr
  refine ((sized_takes _ R.defs.toList (Array.mkEmpty R.defs.size)).imp fun defs h => ⟨?_, fun k hk => ?_⟩).le (by simp)
  · have := congrArg List.length h; simpa using this
  · refine getElem!_of ?_
    rw [← Array.getElem?_toList, h]
    simp [hk]

/-! ## What the instances need of the nodes -/

/-- `inArg` says of every node of an argument that it stands in one: its parts do if they are arguments too. -/
structure ArgsClosed (R : Resolved) (inArg : Array Bool) : Prop where
  size : inArg.size = R.nodes.size
  parts : ∀ v, v < R.nodes.size → ∀ a ∈ (R.nodes[v]!).argParts inArg[v]!, inArg[a]! = true

theorem argParts_sub {n : Node} {b : Bool} {a : Nat} (h : a ∈ n.argParts b) : a ∈ n.parts := by
  cases n <;> simp only [Node.argParts, Node.parts] at * <;> first | exact h | (cases b <;> simp_all) | cases h

theorem argParts_length (n : Node) (b : Bool) : (n.argParts b).length ≤ n.width := by
  cases n <;> simp only [Node.argParts, Node.width, Array.length_toList] <;> first | exact Nat.le_refl _ | (cases b <;> simp) | simp

theorem setAll_get (as : List Nat) : ∀ (out : Array Bool) (u : Nat), u < out.size → (as.foldl (fun out a => out.set! a true) out)[u]! = (decide (u ∈ as) || out[u]!) := by
  induction as with
  | nil => intro out u _; simp
  | cons a as ih =>
    intro out u hu
    rw [List.foldl_cons, ih _ _ (by simpa using hu)]
    by_cases ha : u = a
    · subst ha; simp [hu]
    · have : (out.set! a true)[u]! = out[u]! := by
        simp only [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, Array.set!_eq_setIfInBounds]
        rw [Array.getElem?_setIfInBounds_ne (Ne.symm ha)]
      rw [this]; simp [ha]

theorem setAll_size (as : List Nat) : ∀ (out : Array Bool), (as.foldl (fun out a => out.set! a true) out).size = out.size := by
  induction as with
  | nil => intro out; rfl
  | cons a as ih => intro out; rw [List.foldl_cons, ih]; simp

theorem inArgs_takes {R : Resolved} (hR : R.Good) : ∀ (v : Nat) (out : Array Bool), v ≤ R.nodes.size → out.size = R.nodes.size →
    (∀ u, v ≤ u → u < R.nodes.size → ∀ a ∈ (R.nodes[u]!).argParts out[u]!, out[a]! = true) → StepsLe (inArgs R v out : M σ _) (total (nodeCost R) v 0) (ArgsClosed R)
  | 0, out, _, hs, h => .pure ⟨hs, fun v hv => h v (Nat.zero_le _) hv⟩
  | v + 1, out, hv, hs, h => by
    have hl := argParts_length R.nodes[v]! out[v]!
    unfold inArgs
    dsimp only
    refine (StepsLe.tick (inArgs_takes hR v _ (by omega) (by rw [setAll_size]; exact hs) fun u h1 h2 a ha => ?_)).le ?_
    · obtain ⟨k1, k2⟩ := hR.owned (v := v) (by omega)
      have before : ∀ w, v ≤ w → w < R.nodes.size → (((R.nodes[v]!).argParts out[v]!).foldl (fun out a => out.set! a true) out)[w]! = out[w]! := fun w hw hw' => by
        rw [setAll_get _ _ _ (by omega)]
        have : ¬ w ∈ (R.nodes[v]!).argParts out[v]! := fun hc => by have := (hR.part k1 k2 (argParts_sub hc)).2; omega
        simp [this]
      rw [before u h1 h2] at ha
      obtain ⟨j1, j2⟩ := hR.owned h2
      have hau := hR.part j1 j2 (argParts_sub ha)
      rw [setAll_get _ _ _ (by have := hR.inside j1 hau.1; omega)]
      by_cases huv : u = v
      · subst huv; simp [ha]
      · simp [h u (by omega) h2 a ha]
    · rw [total_add _ v 1 0]; simp only [total, nodeCost, Nat.zero_add]; omega

theorem paramsIn_takes (R : Resolved) : ∀ (m v : Nat) (seen : Std.HashSet Nat) (out : Array Nat), StepsLe (paramsIn R m v seen out : M σ _) m fun r => r.size ≤ out.size + m
  | 0, _, _, _ => .pure (Nat.le_refl _)
  | m + 1, v, seen, out => by
    unfold paramsIn
    refine (StepsLe.tick (m := m) ?_).le (by omega)
    split
    · split
      · exact (paramsIn_takes R m _ _ _).imp fun _ h => by omega
      · exact (paramsIn_takes R m _ _ _).imp fun _ h => by rw [Array.size_push] at h; omega
    · exact (paramsIn_takes R m _ _ _).imp fun _ h => by omega

theorem occursFrom_takes (R : Resolved) (first : Array Nat) (inArg : Array Bool) : ∀ (m v : Nat) (out : Array (Array Nat)), v = out.size → (∀ u, u < v → out[u]!.size ≤ u - first[u]!) →
    StepsLe (occursFrom R first inArg m v out : M σ _) (total (fun u => 1 + (u - first[u]!)) m v) fun r => ∀ u, u < v + m → r[u]!.size ≤ u - first[u]!
  | 0, _, _, _, h => .pure h
  | m + 1, v, out, hv, h => by
    have next : ∀ ps : Array Nat, ps.size ≤ v - first[v]! → StepsLe (occursFrom R first inArg m (v + 1) (out.push ps) : M σ _) (total (fun u => 1 + (u - first[u]!)) m (v + 1)) fun r => ∀ u, u < v + (m + 1) → r[u]!.size ≤ u - first[u]! := fun ps hps =>
      (occursFrom_takes R first inArg m (v + 1) _ (by rw [Array.size_push, hv]) fun u hu => by
        by_cases hu' : u < v
        · rw [push_lt (by omega)]; exact h u hu'
        · have : u = out.size := by omega
          subst this; rw [push_size, ← hv]; exact hps).imp fun r h u hu => h u (by omega)
    unfold occursFrom
    simp only [total, Nat.add_assoc]
    exact StepsLe.tick (.ite ((paramsIn_takes R _ _ {} #[]).bind fun ps hps => next ps (by simpa using hps)) ((next #[] (by simp)).le (Nat.le_add_left _ _)))

/-- What `facts` gives, for the answers `secrets` of `follow`. -/
structure Facts.Ok (R : Resolved) (first : Array Nat) (secrets : Array Follow) (F : Facts) : Prop where
  args : ArgsClosed R F.inArg
  occurs : ∀ v, v < R.nodes.size → F.occurs[v]!.size < spanOf first v
  secrets : F.secrets = secrets

theorem facts_takes {R : Resolved} (hR : R.Good) {first : Array Nat} (hf : Firsts (fun v => R.nodes[v]!.parts) first R.nodes.size) (secrets : Array Follow) :
    StepsLe (facts R first secrets : M σ _) (R.weight + maxDepth * R.nodes.size) (Facts.Ok R first secrets) := by
  have hfirst : ∀ v, v < R.nodes.size → first[v]! ≤ v := fun v hv => by
    obtain ⟨k1, k2⟩ := hR.owned hv
    exact (hR.first_has hf k1 k2).2
  unfold facts
  dsimp only
  refine ((inArgs_takes hR R.nodes.size (Array.replicate R.nodes.size false) (Nat.le_refl _) (by simp) fun u h1 h2 => by omega).bind
    (m := maxDepth * R.nodes.size) fun inArg ha => ?_).le (by rw [weight_total]; exact Nat.le_refl _)
  refine ((occursFrom_takes R first inArg R.nodes.size 0 (Array.mkEmpty R.nodes.size) rfl (fun u hu => by omega)).bind (m := 0) fun occurs ho => .pure ⟨ha, fun v hv => by
    have := ho v (by omega); have := hfirst v hv
    simp only [spanOf]; omega, rfl⟩).le ?_
  · refine Nat.le_trans ?_ (hR.allSpans hf)
    rw [hR.upto.cover]
    exact total_le _ _ fun u _ hu => by have := hfirst u (by omega); simp only [spanOf]; omega

end Haus.Compiled
