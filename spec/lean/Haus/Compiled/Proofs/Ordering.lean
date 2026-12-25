import Haus.Compiled.Proofs.Components

/-!
# The work of checking growth and of ordering the definitions (core §9.10, §14)

`checkGrowth_takes`: a parameter is looked at once for each argument that it
stands in, so the edges are at most `2 · maxDepth` for each node.
`spreadOrder_takes`: the order takes a constant number of steps for each
node, member and argument, and has each definition once (`Orders`).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

variable {σ : Type}

/-! ## Sums over the definitions -/

theorem sum_map_le {α : Type} {f g : α → Nat} : ∀ (l : List α), (∀ a ∈ l, f a ≤ g a) → (l.map f).sum ≤ (l.map g).sum
  | [], _ => Nat.le_refl _
  | a :: l, h => by
    have := h a List.mem_cons_self
    have := sum_map_le l fun b hb => h b (List.mem_cons_of_mem _ hb)
    simp only [List.map_cons, List.sum_cons]; omega

theorem sum_map_add {α : Type} (f g : α → Nat) : ∀ (l : List α), (l.map fun a => f a + g a).sum = (l.map f).sum + (l.map g).sum
  | [] => rfl
  | a :: l => by simp only [List.map_cons, List.sum_cons, sum_map_add f g l]; omega

theorem sum_map_mul {α : Type} (c : Nat) (f : α → Nat) : ∀ (l : List α), (l.map fun a => c * f a).sum = c * (l.map f).sum
  | [] => rfl
  | a :: l => by simp only [List.map_cons, List.sum_cons, sum_map_mul c f l, Nat.mul_add]

theorem sum_map_one {α : Type} : ∀ (l : List α), (l.map fun _ => 1).sum = l.length
  | [] => rfl
  | a :: l => by simp only [List.map_cons, List.sum_cons, List.length_cons, sum_map_one l]; omega

namespace Resolved.Good
variable {R : Resolved}

theorem of_mem {d : TDef} (h : d ∈ R.defs.toList) : ∃ k, k < R.defs.size ∧ R.defs[k]! = d := by
  obtain ⟨k, hk, e⟩ := List.getElem_of_mem h
  have hk' : k < R.defs.size := by simpa using hk
  exact ⟨k, hk', by rw [getElem!_pos R.defs k hk']; simpa using e⟩

theorem counts (h : R.Good) : (R.defs.toList.map TDef.count).sum = R.nodes.size := by
  have := h.upto.cover fun _ => 1
  simpa only [total_const, Nat.one_mul] using this

theorem allSpans (h : R.Good) {first : Array Nat} (hf : Firsts (fun v => R.nodes[v]!.parts) first R.nodes.size) :
    (R.defs.toList.map fun d => total (spanOf first) d.count d.base).sum ≤ maxDepth * R.nodes.size := by
  rw [← h.counts, ← sum_map_mul]
  refine sum_map_le _ fun d hd => ?_
  obtain ⟨k, hk, rfl⟩ := of_mem hd
  exact h.spans hf hk

/-- What the first node of an expression is: one of its definition, not after it. -/
theorem first_has (h : R.Good) {first : Array Nat} (hf : Firsts (fun v => R.nodes[v]!.parts) first R.nodes.size) {k v : Nat} (hk : k < R.defs.size) (hv : R.defs[k]!.Has v) :
    R.defs[k]!.base ≤ first[v]! ∧ first[v]! ≤ v := by
  have hd := h.upto.defs k hk
  have key : ∀ (g lo v : Nat), v < R.nodes.size → Nest (fun v => R.nodes[v]!.parts) g lo v → ∀ u, lo ≤ u → u ≤ v → lo ≤ first[u]! ∧ first[u]! ≤ u := by
    intro g
    induction g with
    | zero => intro _ _ _ h; exact h.elim
    | succ g ih =>
      intro lo v hv hn u h1 h2
      by_cases huv : u = v
      · subst huv; rw [hf _ _ _ hv hn]; exact ⟨Nat.le_refl _, h1⟩
      · unfold Nest at hn
        have key : ∀ (as : List Nat) (lo hi : Nat), hi ≤ v → Tiles (Nest (fun v => R.nodes[v]!.parts) g) as lo hi → ∀ u, lo ≤ u → u < hi → lo ≤ first[u]! ∧ first[u]! ≤ u := by
          intro as
          induction as with
          | nil => intro lo hi _ ht u h1 h2; cases ht; omega
          | cons a as ih' =>
            intro lo hi hh ⟨t1, t2⟩ u h1 h2
            have := t1.le; have := t2.le fun _ _ h => Nest.le h
            by_cases hua : u ≤ a
            · exact ih _ _ (by omega) t1 u h1 hua
            · have := ih' _ _ hh t2 u (by omega) h2; omega
        exact key _ _ _ (Nat.le_refl _) hn u h1 (by omega)
  have hr := hd.range
  exact key _ _ _ (by have := hv.1; have := hv.2; omega) hd.nest v hv.1 (by have := hv.2; omega)

end Resolved.Good

/-! ## Parameters that grow -/

theorem edgesOf_total (adj : Array (Array Nat)) : edgesOf adj = total (fun u => adj[u]!.size) adj.size 0 := total_array Array.size adj

theorem edgesOf_modify (adj : Array (Array Nat)) (i x : Nat) : edgesOf (adj.modify i (·.push x)) ≤ edgesOf adj + 1 := by
  rw [edgesOf_total, edgesOf_total, Array.size_modify]
  by_cases hi : i < adj.size
  · let f : Nat → Nat := fun u => (adj[u]! : Array Nat).size
    let f' : Nat → Nat := fun u => ((adj.modify i (·.push x))[u]! : Array Nat).size
    have hf : ∀ v, v ≠ i → f' v = f v := fun v hv => by
      show ((adj.modify i (·.push x))[v]! : Array Nat).size = (adj[v]! : Array Nat).size
      by_cases h : v < adj.size
      · simp only [getElem!_pos adj v h, getElem!_pos (adj.modify i (·.push x)) v (by simpa using h), Array.getElem_modify]
        rw [ite_eq_right (by omega)]
      · rw [getElem!_neg adj v h, getElem!_neg (adj.modify i (·.push x)) v (by simpa using h)]
    have : total f' adj.size 0 + f i = total f adj.size 0 + f' i := total_set hf adj.size 0 (Nat.zero_le _) (by omega)
    show total f' adj.size 0 ≤ total f adj.size 0 + 1
    have e : f' i = f i + 1 := by
      show ((adj.modify i (·.push x))[i]! : Array Nat).size = (adj[i]! : Array Nat).size + 1
      simp [getElem!_pos adj i hi, getElem!_pos (adj.modify i (·.push x)) i (by simpa using hi), Array.getElem_modify]
    omega
  · refine Nat.le_trans (total_le _ _ fun u _ hu => ?_) (Nat.le_succ _)
    simp only [getElem!_pos adj u (by omega), getElem!_pos (adj.modify i (·.push x)) u (by simp; omega), Array.getElem_modify]
    rw [ite_eq_right (by omega)]; exact Nat.le_refl _

/-- The edges found, and those of them that expand. -/
def Growth.edges (G : Growth) : Nat := edgesOf G.adj + G.growing.size

/-- `G'` is `G` with at most `2 k` edges more. -/
def Growth.More (k : Nat) (G G' : Growth) : Prop := G'.adj.size = G.adj.size ∧ G'.edges ≤ G.edges + 2 * k

theorem Growth.More.trans {k m : Nat} {G G' G'' : Growth} (h : More k G G') (h' : More m G' G'') : More (k + m) G G'' :=
  ⟨h'.1.trans h.1, by have := h.2; have := h'.2; omega⟩
theorem Growth.More.refl (G : Growth) : More 0 G G := ⟨rfl, Nat.le_refl _⟩
theorem Growth.More.mono {k m : Nat} {G G' : Growth} (h : More k G G') (hk : k ≤ m) : More m G G' := ⟨h.1, by have := h.2; omega⟩

theorem argEdges_takes (R : Resolved) (at_ : Array Nat) (pb to a v : Nat) : ∀ (m p : Nat) (G : Growth), StepsLe (argEdges R at_ pb to a v m p G : M σ _) m (G.More m)
  | 0, _, G => .pure (.refl G)
  | m + 1, p, G => by
    unfold argEdges
    refine (StepsLe.tick ((argEdges_takes R at_ pb to a v m (p + 1) _).imp fun G' h => ?_)).le (by omega)
    refine (Growth.More.trans (k := 1) ?_ h).mono (by omega)
    split
    · refine ⟨by simp, ?_⟩
      have := edgesOf_modify G.adj (pb + ‹Nat›) to
      simp only [Growth.edges]
      split
      · omega
      · rw [Array.size_push]; omega
    · exact (Growth.More.refl G).mono (by omega)

/-- `before[j]` is `before[i]` and at most one more for each node between. -/
def Slow (before : Array Nat) : Prop := ∀ i j : Nat, i ≤ j → j < before.size → before[j]! ≤ before[i]! + (j - i)

theorem paramsAt_takes (R : Resolved) : ∀ (m v : Nat) (at_ before : Array Nat), Slow before → (∀ i, i < before.size → at_.size ≤ before[i]! + (before.size - i)) →
    StepsLe (paramsAt R m v at_ before : M σ _) m fun r => Slow r.2 ∧ r.2.size = before.size + m + 1 := by
  have push : ∀ {at_ before : Array Nat}, Slow before → (∀ i, i < before.size → at_.size ≤ before[i]! + (before.size - i)) → Slow (before.push at_.size) := by
    intro at_ before h h' i j hij hj
    rw [Array.size_push] at hj
    by_cases hj' : j < before.size
    · rw [push_lt hj', push_lt (by omega)]; exact h i j hij hj'
    · have : j = before.size := by omega
      subst this
      rw [push_size]
      by_cases hi : i < before.size
      · rw [push_lt hi]; exact h' i hi
      · have : i = before.size := by omega
        subst this; rw [push_size]; omega
  intro m
  induction m with
  | zero => intro v at_ before h h'; exact .pure ⟨push h h', by simp⟩
  | succ m ih =>
    intro v at_ before h h'
    unfold paramsAt
    refine (StepsLe.tick ((ih _ _ _ (push h h') fun i hi => ?_).imp fun r h => ⟨h.1, by rw [h.2]; simp; omega⟩)).le (by omega)
    rw [Array.size_push] at hi ⊢
    have hs : ∀ b : Bool, (if b = true then at_.push v else at_).size ≤ at_.size + 1 := fun b => by cases b <;> simp
    refine Nat.le_trans (hs _) ?_
    by_cases hi' : i < before.size
    · rw [push_lt hi']; have := h' i hi'; omega
    · have : i = before.size := by omega
      subst this; rw [push_size]; omega

theorem nodeEdges_takes {R : Resolved} {first : Array Nat} {d : TDef} {at_ before : Array Nat} {v : Nat} (hs : Slow before) (hb : before.size = d.count + 1) : ∀ (as : List Nat) (to : Nat) (G : Growth),
    (∀ a ∈ as, d.Has a ∧ d.base ≤ first[a]! ∧ first[a]! ≤ a) →
    StepsLe (nodeEdges R first d at_ before v as to G : M σ _) (as.length + (as.map (spanOf first)).sum) (G.More (as.length + (as.map (spanOf first)).sum))
  | [], _, G, _ => .pure (.refl G)
  | a :: as, to, G, h => by
    obtain ⟨h1, h2, h3⟩ := h a List.mem_cons_self
    have hle : before[a - d.base + 1]! - before[first[a]! - d.base]! ≤ spanOf first a := by
      have := hs (first[a]! - d.base) (a - d.base + 1) (by omega) (by have := h1.2; omega)
      unfold spanOf; omega
    unfold nodeEdges
    refine (StepsLe.tick (((argEdges_takes R at_ d.paramBase to a v _ _ G).bind (m := as.length + (as.map (spanOf first)).sum) fun G1 h1 =>
      (nodeEdges_takes hs hb as (to + 1) G1 fun a ha => h a (List.mem_cons_of_mem _ ha)).imp fun G2 h2 => (h1.trans h2).mono ?_))).le ?_
    · simp only [List.length_cons, List.map_cons, List.sum_cons]; omega
    · simp only [List.length_cons, List.map_cons, List.sum_cons]; omega

theorem defEdges_takes {R : Resolved} (hR : R.Good) {first : Array Nat} (hf : Firsts (fun v => R.nodes[v]!.parts) first R.nodes.size) {k : Nat} (hk : k < R.defs.size)
    {at_ before : Array Nat} (hs : Slow before) (hb : before.size = R.defs[k]!.count + 1) : ∀ (m v : Nat) (G : Growth), R.defs[k]!.base ≤ v → v + m ≤ R.defs[k]!.base + R.defs[k]!.count →
    StepsLe (defEdges R first R.defs[k]! at_ before m v G : M σ _) (total (fun u => 2 * spanOf first u) m v) (G.More (total (fun u => 2 * spanOf first u) m v))
  | 0, _, G, _, _ => .pure (.refl G)
  | m + 1, v, G, h1, h2 => by
    have hv : R.defs[k]!.Has v := ⟨h1, by omega⟩
    have hp := hR.partSpans hf hk hv
    have ih := fun G => defEdges_takes (at_ := at_) hR hf hk hs hb m (v + 1) G (by omega) (by omega)
    unfold defEdges
    split
    · next e args hn =>
      rw [hn] at hp
      simp only [Node.parts] at hp
      refine (StepsLe.tick (((nodeEdges_takes hs hb args.toList _ G fun a ha => ?_).bind (m := total (fun u => 2 * spanOf first u) m (v + 1)) fun G1 h1 =>
        (ih G1).imp fun G2 h2 => (h1.trans h2).mono ?_))).le ?_
      · have := hR.part hk hv (a := a) (by rw [hn]; exact ha)
        exact ⟨this.1, hR.first_has hf hk this.1⟩
      · simp only [total]; omega
      · simp only [total]; omega
    · exact (StepsLe.tick (ih G)).mono (by simp only [total]; omega) fun _ h => h.mono (by simp only [total]; omega)

/-- What the edges of a definition take. -/
def growthCost (first : Array Nat) (d : TDef) : Nat := 1 + d.count + total (fun u => 2 * spanOf first u) d.count d.base

theorem growthEdges_takes {R : Resolved} (hR : R.Good) {first : Array Nat} (hf : Firsts (fun v => R.nodes[v]!.parts) first R.nodes.size) : ∀ (ds : List TDef) (G : Growth),
    (∀ d ∈ ds, d ∈ R.defs.toList) → StepsLe (growthEdges R first ds G : M σ _) (ds.map (growthCost first)).sum (G.More (ds.map (growthCost first)).sum)
  | [], G, _ => .pure (.refl G)
  | d :: ds, G, h => by
    have ih := fun G => growthEdges_takes hR hf ds G fun d hd => h d (List.mem_cons_of_mem _ hd)
    obtain ⟨k, hk, rfl⟩ := Resolved.Good.of_mem (h d List.mem_cons_self)
    unfold growthEdges
    simp only [List.map_cons, List.sum_cons]
    split
    · exact (StepsLe.tick (ih G)).mono (by simp only [growthCost]; omega) fun _ h => h.mono (Nat.le_add_left _ _)
    · refine (StepsLe.tick ((paramsAt_takes R R.defs[k]!.count R.defs[k]!.base #[] (Array.mkEmpty _) (fun i j _ h => absurd h (by simp)) (fun i h => absurd h (by simp))).bind
        (m := total (fun u => 2 * spanOf first u) R.defs[k]!.count R.defs[k]!.base + (ds.map (growthCost first)).sum) fun r hr => ?_)).le (by simp only [growthCost]; omega)
      refine (defEdges_takes hR hf hk hr.1 (by rw [hr.2]; simp) _ _ G (Nat.le_refl _) (Nat.le_refl _)).bind fun G1 h1 => (ih G1).imp fun G2 h2 => (h1.trans h2).mono ?_
      simp only [growthCost]; omega

theorem noGrowth_takes (R : Resolved) (comp : Array Nat) : ∀ es, StepsLe (noGrowth R comp es : M σ Unit) es.length fun _ => True
  | [] => .pure trivial
  | (a, b, v) :: es => by
    unfold noGrowth
    refine (StepsLe.tick (m := es.length) ?_).le (by simp; omega)
    split
    · exact .throw nofun
    · exact noGrowth_takes R comp es

theorem checkGrowth_takes {R : Resolved} (hR : R.Good) {first : Array Nat} (hf : Firsts (fun v => R.nodes[v]!.parts) first R.nodes.size) {W : Nat} (hW : ∀ d ∈ R.defs, d.paramBase + d.arity ≤ W) :
    StepsLe (checkGrowth R first : M σ Unit) (5 * W + 3 * R.defs.size + (6 * maxDepth + 3) * R.nodes.size) fun _ => True := by
  have hT : R.params ≤ W := by
    unfold Resolved.params
    split
    · next d hd => exact hW d (Array.mem_of_back? hd)
    · omega
  have hc : (R.defs.toList.map (growthCost first)).sum ≤ R.defs.size + R.nodes.size + 2 * (maxDepth * R.nodes.size) := by
    have e : (R.defs.toList.map (growthCost first)).sum = R.defs.toList.length + (R.defs.toList.map TDef.count).sum + 2 * (R.defs.toList.map fun d => total (spanOf first) d.count d.base).sum := by
      have t2 : ∀ m v, total (fun u => 2 * spanOf first u) m v = 2 * total (spanOf first) m v := fun m v => by
        have := total_sum (spanOf first) (spanOf first) m v
        have e : (fun u => 2 * spanOf first u) = fun u => spanOf first u + spanOf first u := funext fun u => by omega
        rw [e, this]; omega
      rw [← sum_map_one, ← sum_map_mul, ← sum_map_add, ← sum_map_add]
      exact congrArg List.sum (List.map_congr_left fun d _ => by simp only [growthCost, t2])
    rw [e, hR.counts]
    have := hR.allSpans hf
    simp only [Array.length_toList]; omega
  unfold checkGrowth
  dsimp only
  generalize R.params = T at hT ⊢
  split
  · exact .pure trivial
  · have h0 : edgesOf (Array.replicate T (#[] : Array Nat)) = 0 := by
      simp [edgesOf]
    refine (StepsLe.tick ((growthEdges_takes hR hf R.defs.toList { adj := Array.replicate T #[] } fun d hd => hd).bind
      (m := 4 * T + 2 * (R.defs.toList.map (growthCost first)).sum) fun G h => ?_)).le ?_
    · obtain ⟨h1, h2⟩ := h
      simp only [Growth.edges, h0, Array.size_replicate, Array.size_empty] at h1 h2
      refine (((scc_takes G.adj).bind (m := G.growing.size) fun comp _ => (noGrowth_takes R comp G.growing.toList).le (by simp))).le ?_
      rw [h1]; omega
    · have : (6 * maxDepth + 3) * R.nodes.size = 6 * (maxDepth * R.nodes.size) + 3 * R.nodes.size := by rw [Nat.add_mul, Nat.mul_assoc]
      omega

end Haus.Compiled
