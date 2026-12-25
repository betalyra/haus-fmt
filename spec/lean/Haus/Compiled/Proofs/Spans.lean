import Haus.Compiled.Proofs.Resolving

/-!
# How much the expressions of a type hold (core §14)

`starts_takes`: `starts` gives the first node of every expression. The nodes
of all expressions of a definition together, each counted with all that is in
it, are at most `maxDepth` times its nodes (`Good.spans`), as a node is in at
most so many. This bounds the steps that look into every argument.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

variable {σ : Type}

/-! ## Sums over a range -/

theorem total_le {f g : Nat → Nat} : ∀ (m v : Nat), (∀ u, v ≤ u → u < v + m → f u ≤ g u) → total f m v ≤ total g m v
  | 0, _, _ => Nat.le_refl _
  | m + 1, v, h => Nat.add_le_add (h v (Nat.le_refl _) (by omega)) (total_le m (v + 1) fun u h1 h2 => h u (by omega) (by omega))

theorem total_sum (f g : Nat → Nat) : ∀ (m v : Nat), total (fun u => f u + g u) m v = total f m v + total g m v
  | 0, _ => rfl
  | m + 1, v => by simp only [total, total_sum f g m (v + 1)]; omega

theorem total_const (c : Nat) : ∀ (m v : Nat), total (fun _ => c) m v = c * m
  | 0, _ => rfl
  | m + 1, v => by simp only [total, total_const c m (v + 1), Nat.mul_succ]; omega

theorem total_part (f : Nat → Nat) {m v m' v' : Nat} (h1 : v ≤ v') (h2 : v' + m' ≤ v + m) : total f m' v' ≤ total f m v := by
  obtain ⟨a, rfl⟩ : ∃ a, v' = v + a := ⟨v' - v, by omega⟩
  obtain ⟨b, rfl⟩ : ∃ b, m = a + (m' + b) := ⟨m - a - m', by omega⟩
  rw [total_add, total_add]; omega

/-- A sum over the elements of an array, as one over its places. -/
theorem total_list {α : Type} [Inhabited α] (f : α → Nat) : ∀ (as : List α) (g : Nat → α) (v : Nat), (∀ i a, as[i]? = some a → g (v + i) = a) →
    (as.map f).sum = total (fun u => f (g u)) as.length v
  | [], _, _, _ => rfl
  | a :: as, g, v, h => by
    have h0 := h 0 a rfl
    simp only [List.map_cons, List.sum_cons, List.length_cons, total]
    rw [← total_list f as g (v + 1) fun i b hb => by have := h (i + 1) b (by simpa using hb); rw [Nat.add_assoc, Nat.add_comm 1]; exact this]
    simp only [Nat.add_zero] at h0; rw [h0]

theorem total_array {α : Type} [Inhabited α] (f : α → Nat) (xs : Array α) : (xs.toList.map f).sum = total (fun u => f xs[u]!) xs.size 0 :=
  total_list f xs.toList (fun u => xs[u]!) 0 fun i a h => by rw [Nat.zero_add]; exact getElem!_of (by rw [← Array.getElem?_toList]; exact h)

/-! ## The first node of each expression -/

/-- `first` has the first node of each expression that ends before `n`. -/
def Firsts (parts : Nat → List Nat) (first : Array Nat) (n : Nat) : Prop := ∀ h lo v, v < n → Nest parts h lo v → first[v]! = lo

theorem leastOf_tiles {parts : Nat → List Nat} {first : Array Nat} {n : Nat} (hf : Firsts parts first n) {h : Nat} :
    ∀ (as : List Nat) (lo hi s : Nat), hi ≤ n → Tiles (Nest parts h) as lo hi → hi ≤ s → leastOf first as s = if as = [] then s else lo := by
  -- After the first part, the least so far is where it starts.
  have key : ∀ (as : List Nat) (lo hi s : Nat), hi ≤ n → Tiles (Nest parts h) as lo hi → s ≤ lo → leastOf first as s = s := by
    intro as
    induction as with
    | nil => intros; rfl
    | cons a as ih =>
      intro lo hi s hn ⟨h1, h2⟩ hs
      have := h1.le; have := h2.le fun _ _ h => Nest.le h
      have e := hf _ _ _ (by omega) h1
      show leastOf first as (min s first[a]!) = s
      rw [e, Nat.min_eq_left hs]
      exact ih _ _ _ hn h2 (by omega)
  intro as lo hi s hn ht hs
  cases as with
  | nil => rfl
  | cons a as =>
    obtain ⟨h1, h2⟩ := ht
    have := h1.le; have := h2.le fun _ _ h => Nest.le h
    have e := hf _ _ _ (by omega) h1
    show leastOf first as (min s first[a]!) = _
    rw [e, Nat.min_eq_right (by omega), key as _ _ _ hn h2 (by omega)]
    simp

theorem startsFrom_takes {R : Resolved} : ∀ (nodes : List Node) (out : Array Nat), R.nodes.toList.drop out.size = nodes → Firsts (fun v => R.nodes[v]!.parts) out out.size →
    StepsLe (startsFrom nodes out : M σ _) (nodes.map fun n => 1 + n.width).sum fun first => first.size = out.size + nodes.length ∧ Firsts (fun v => R.nodes[v]!.parts) first first.size
  | [], _, _, h => .pure ⟨rfl, h⟩
  | node :: nodes, out, hd, h => by
    have hd' : R.nodes.toList.drop (out.size + 1) = nodes := by rw [← List.drop_drop, hd]; rfl
    have hk : R.nodes[out.size]! = node := by
      have : R.nodes.toList[out.size]? = some node := by rw [← List.head?_drop, hd]; rfl
      exact getElem!_of (by rw [← Array.getElem?_toList]; exact this)
    unfold startsFrom
    refine StepsLe.tick ((startsFrom_takes nodes _ (by rw [Array.size_push]; exact hd') ?_).imp fun first h' => ⟨by rw [h'.1]; simp; omega, h'.2⟩)
    intro g lo v hv hn
    rw [Array.size_push] at hv
    by_cases hv' : v < out.size
    · rw [push_lt hv']; exact h g lo v hv' hn
    · have : v = out.size := by omega
      subst this
      rw [push_size]
      cases g with
      | zero => exact hn.elim
      | succ g =>
        unfold Nest at hn
        rw [hk] at hn
        rw [leastOf_tiles h node.parts lo out.size out.size (Nat.le_refl _) hn (Nat.le_refl _)]
        split
        · next he => rw [he] at hn; exact hn.symm
        · rfl

theorem starts_takes (R : Resolved) : StepsLe (starts R : M σ _) R.weight fun first => first.size = R.nodes.size ∧ Firsts (fun v => R.nodes[v]!.parts) first R.nodes.size := by
  unfold starts
  refine (startsFrom_takes R.nodes.toList (Array.mkEmpty R.nodes.size) rfl (fun _ _ v hv _ => absurd hv (by simp))).imp fun first h => ?_
  have e : first.size = R.nodes.size := by rw [h.1]; simp
  exact ⟨e, e ▸ h.2⟩

/-! ## The nodes of all expressions together -/

/-- How many nodes the expression that ends at `v` has. -/
def spanOf (first : Array Nat) (v : Nat) : Nat := v + 1 - first[v]!

theorem Tiles.spans {parts : Nat → List Nat} {first : Array Nat} {n h : Nat} (hf : Firsts parts first n)
    (ih : ∀ lo v, v < n → Nest parts h lo v → total (spanOf first) (v + 1 - lo) lo ≤ h * (v + 1 - lo)) :
    ∀ (as : List Nat) (lo hi : Nat), hi ≤ n → Tiles (Nest parts h) as lo hi →
      total (spanOf first) (hi - lo) lo ≤ h * (hi - lo) ∧ (as.map (spanOf first)).sum = hi - lo ∧ as.length ≤ hi - lo
  | [], lo, hi, _, ht => by cases ht; simp [total]
  | a :: as, lo, hi, hn, ⟨h1, h2⟩ => by
    have l1 := h1.le; have l2 := h2.le fun _ _ h => Nest.le h
    obtain ⟨i1, i2, i3⟩ := Tiles.spans hf ih as _ _ hn h2
    have j1 := ih lo a (by omega) h1
    have e := hf _ _ _ (by omega) h1
    refine ⟨?_, ?_, by simp; omega⟩
    · have : hi - lo = (a + 1 - lo) + (hi - (a + 1)) := by omega
      rw [this, total_add, Nat.mul_add]
      have : lo + (a + 1 - lo) = a + 1 := by omega
      rw [this]; omega
    · simp only [List.map_cons, List.sum_cons, i2, spanOf, e]; omega

theorem Nest.spans {parts : Nat → List Nat} {first : Array Nat} {n : Nat} (hf : Firsts parts first n) : ∀ {h lo v : Nat}, v < n → Nest parts h lo v →
    total (spanOf first) (v + 1 - lo) lo ≤ h * (v + 1 - lo)
  | h + 1, lo, v, hv, ht => by
    have l := ht.le
    have e := hf _ _ _ hv ht
    unfold Nest at ht
    have := (Tiles.spans hf (fun lo v hv ht => Nest.spans hf hv ht) _ _ _ (Nat.le_of_lt hv) ht).1
    have h1 : v + 1 - lo = (v - lo) + 1 := by omega
    have h2 : lo + (v - lo) = v := by omega
    rw [h1, total_add, h2]
    simp only [total, spanOf, e, Nat.mul_add, Nat.add_mul, Nat.mul_one, Nat.one_mul] at *
    omega

/-- Of the node `v`: the expressions of its parts have fewer nodes than its own together. -/
theorem Nest.partSpans {parts : Nat → List Nat} {first : Array Nat} {n : Nat} (hf : Firsts parts first n) {h lo v : Nat} (hv : v < n) (ht : Nest parts h lo v) :
    ∀ u, lo ≤ u → u ≤ v → ((parts u).map (spanOf first)).sum < spanOf first u ∧ (parts u).length < spanOf first u := by
  induction h generalizing lo v with
  | zero => exact ht.elim
  | succ h ih =>
    intro u h1 h2
    have hl := ht.le
    have e := hf _ _ _ hv ht
    unfold Nest at ht
    by_cases huv : u = v
    · subst huv
      have := Tiles.spans hf (fun lo v hv ht => Nest.spans hf hv ht) _ _ _ (Nat.le_of_lt hv) ht
      simp only [spanOf, e] at *; omega
    · have key : ∀ (as : List Nat) (lo hi : Nat), hi ≤ n → Tiles (Nest parts h) as lo hi → ∀ u, lo ≤ u → u < hi →
          ((parts u).map (spanOf first)).sum < spanOf first u ∧ (parts u).length < spanOf first u := by
        intro as
        induction as with
        | nil => intro lo hi _ ht u h1 h2; cases ht; omega
        | cons a as ih' =>
          intro lo hi hn ⟨t1, t2⟩ u h1 h2
          have := t1.le; have := t2.le fun _ _ h => Nest.le h
          by_cases hua : u ≤ a
          · exact ih (by omega) t1 u h1 hua
          · exact ih' _ _ hn t2 u (by omega) h2
      exact key _ _ _ (Nat.le_of_lt hv) ht u h1 (by omega)

namespace Resolved.Good
variable {R : Resolved}

/-- The nodes of all expressions of a definition, each counted with all that is in it. -/
theorem spans (h : R.Good) {first : Array Nat} (hf : Firsts (fun v => R.nodes[v]!.parts) first R.nodes.size) {k : Nat} (hk : k < R.defs.size) :
    total (spanOf first) R.defs[k]!.count R.defs[k]!.base ≤ maxDepth * R.defs[k]!.count := by
  have hd := h.upto.defs k hk
  have hr := hd.range
  have hc : 0 < R.defs[k]!.count := by have := hd.root.1; have := hd.root.2; omega
  have := hd.nest.spans hf (by omega)
  have e : R.defs[k]!.base + R.defs[k]!.count - 1 + 1 - R.defs[k]!.base = R.defs[k]!.count := by omega
  rw [e] at this; exact this

/-- The parts of a node, and what is in them, are fewer nodes than its expression has. -/
theorem partSpans (h : R.Good) {first : Array Nat} (hf : Firsts (fun v => R.nodes[v]!.parts) first R.nodes.size) {k v : Nat} (hk : k < R.defs.size) (hv : R.defs[k]!.Has v) :
    (R.nodes[v]!.parts.map (spanOf first)).sum < spanOf first v ∧ R.nodes[v]!.parts.length < spanOf first v := by
  have hd := h.upto.defs k hk
  have hr := hd.range
  exact hd.nest.partSpans hf (by have := hv.1; have := hv.2; omega) v hv.1 (by have := hv.2; omega)

end Resolved.Good

end Haus.Compiled
