import Haus.Compiled.Proofs.Spans

/-!
# The work of finding components (core §14)

`scc_takes`: `scc` takes at most five steps for each vertex and one for each
edge, doesn't end by its fuel, and gives each vertex a number below that of
the vertices.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

variable {σ : Type}

/-- `f` changed at one place of the range. -/
theorem total_set {f f' : Nat → Nat} {u : Nat} (h : ∀ v, v ≠ u → f' v = f v) : ∀ (m v : Nat), v ≤ u → u < v + m → total f' m v + f u = total f m v + f' u
  | 0, v, h1, h2 => by omega
  | m + 1, v, h1, h2 => by
    simp only [total]
    by_cases hv : v = u
    · subst hv
      have : total f' m (v + 1) = total f m (v + 1) :=
        Nat.le_antisymm (total_le _ _ fun w h1 _ => Nat.le_of_eq (h w (by omega))) (total_le _ _ fun w h1 _ => Nat.le_of_eq (h w (by omega)).symm)
      omega
    · have := total_set h m (v + 1) (by omega) (by omega)
      rw [h v hv]; omega

/-- The sum of `g` over the vertices that aren't visited. -/
def unseen (index : Array Nat) (g : Nat → Nat) : Nat := total (fun v => if index[v]! = 0 then g v else 0) index.size 0

theorem unseen_enter {index : Array Nat} {v x : Nat} (hv : v < index.size) (h0 : index[v]! = 0) (hx : x ≠ 0) (g : Nat → Nat) : unseen (index.set! v x) g + g v = unseen index g := by
  unfold unseen
  have := total_set (f := fun v => if index[v]! = 0 then g v else 0) (f' := fun u => if (index.set! v x)[u]! = 0 then g u else 0) (u := v)
    (fun w hw => by simp only [state_set hv, ite_eq_right hw]) index.size 0 (Nat.zero_le _) (by omega)
  have a1 : (if (index.set! v x)[v]! = 0 then g v else 0) = 0 := by rw [state_set hv, ite_eq_left rfl, ite_eq_right hx]
  have a2 : (if index[v]! = 0 then g v else 0) = g v := ite_eq_left h0
  have a3 : (index.set! v x).size = index.size := by simp
  rw [a1, a2] at this
  rw [a3]; omega

/-- What the vertices being visited still take: a round for each edge left and one to leave. -/
def callCost (adj : Array (Array Nat)) (call : List (Nat × Nat)) : Nat := (call.map fun p => adj[p.1]!.size - p.2 + 1).sum

/-- The rounds and the steps that are left. -/
def SccSt.rounds (adj : Array (Array Nat)) (s : SccSt) : Nat := unseen s.index (fun v => adj[v]!.size + 1) + callCost adj s.call
def SccSt.steps (adj : Array (Array Nat)) (s : SccSt) : Nat := unseen s.index (fun v => adj[v]!.size + 2) + callCost adj s.call + s.stack.length

structure SccSt.Ok (adj : Array (Array Nat)) (s : SccSt) : Prop where
  index : s.index.size = adj.size
  comp : s.comp.size = adj.size
  next : 0 < s.next
  call : ∀ p ∈ s.call, p.1 < adj.size ∧ p.2 ≤ adj[p.1]!.size
  comps : s.comps + s.call.length + unseen s.index (fun _ => 1) ≤ adj.size + 1
  numbers : ∀ v : Nat, s.comp[v]! < s.comps

theorem get_set {xs : Array Nat} {v x : Nat} (u : Nat) : (xs.set! v x)[u]! = xs[u]! ∨ (xs.set! v x)[u]! = x := by
  by_cases hv : v < xs.size
  · rw [state_set hv]; split
    · exact .inr rfl
    · exact .inl rfl
  · left; rw [Array.set!_eq_setIfInBounds, Array.setIfInBounds_eq_of_size_le (by omega)]

theorem popTo_spends (v c : Nat) : ∀ (stack : List Nat) (comp : Array Nat), (∀ u : Nat, comp[u]! < c + 1) →
    Spends (popTo v c stack comp : M σ _) stack.length (fun r => r.1.length) fun r => r.2.size = comp.size ∧ ∀ u : Nat, r.2[u]! < c + 1
  | [], comp, h => .pure ⟨rfl, h⟩ (Nat.le_refl _)
  | w :: ws, comp, h => by
    have h' : ∀ u : Nat, (comp.set! w c)[u]! < c + 1 := fun u => by
      rcases get_set (xs := comp) (v := w) (x := c) u with h1 | h1 <;> rw [h1]
      · exact h u
      · omega
    unfold popTo
    refine Spends.mono (g := fun r => r.1.length) (Spends.tick (m := ws.length) ?_) (by simp; omega) fun _ h => ⟨h, by simp; omega⟩
    split
    · exact .pure ⟨by simp, h'⟩ (Nat.le_refl _)
    · exact (popTo_spends v c ws _ h').mono (Nat.le_refl _) fun _ h => ⟨by simpa using h, Nat.le_refl _⟩

theorem SccSt.Ok.enter {adj : Array (Array Nat)} {s : SccSt} (h : s.Ok adj) {v : Nat} (hv : v < adj.size) (h0 : s.index[v]! = 0) :
    (s.enter v).Ok adj ∧ (s.enter v).rounds adj = s.rounds adj ∧ (s.enter v).steps adj = s.steps adj := by
  have hv' : v < s.index.size := by rw [h.index]; exact hv
  have hn : s.next ≠ 0 := by have := h.next; omega
  have e := fun g => unseen_enter hv' h0 hn g
  refine ⟨⟨by simp [SccSt.enter, h.index], h.comp, by simp [SccSt.enter], ?_, ?_, h.numbers⟩, ?_, ?_⟩
  · intro p hp
    rcases List.mem_cons.mp hp with rfl | hp
    · exact ⟨hv, Nat.zero_le _⟩
    · exact h.call p hp
  · have := h.comps; have := e fun _ => 1
    simp only [SccSt.enter, List.length_cons] at *; omega
  · have := e fun v => adj[v]!.size + 1
    simp only [SccSt.enter, SccSt.rounds, callCost, List.map_cons, List.sum_cons] at *; omega
  · have := e fun v => adj[v]!.size + 2
    simp only [SccSt.enter, SccSt.steps, callCost, List.map_cons, List.sum_cons, List.length_cons] at *; omega

theorem sccLoop_spends (adj : Array (Array Nat)) : ∀ (m : Nat) (s : SccSt), s.Ok adj → s.rounds adj ≤ m →
    Spends (sccLoop adj m s : M σ _) (s.steps adj) (fun s' => s'.steps adj) fun s' => s'.Ok adj ∧ s'.call = [] ∧ ∀ v : Nat, s.index[v]! ≠ 0 → s'.index[v]! ≠ 0 := by
  intro m
  induction m with
  | zero =>
    rintro ⟨index, low, comp, stack, next, comps, call⟩ h hm
    cases call with
    | nil => unfold sccLoop; exact .pure ⟨h, rfl, fun _ h => h⟩ (Nat.le_refl _)
    | cons p call => simp [SccSt.rounds, callCost] at hm
  | succ m ih =>
    rintro ⟨index, low, comp, stack, next, comps, call⟩ h hm
    cases call with
    | nil => unfold sccLoop; exact .pure ⟨h, rfl, fun _ h => h⟩ (Nat.le_refl _)
    | cons p call =>
      obtain ⟨v, i⟩ := p
      obtain ⟨hv, hi⟩ := h.call _ List.mem_cons_self
      have hc : ∀ p ∈ call, p.1 < adj.size ∧ p.2 ≤ adj[p.1]!.size := fun p hp => h.call p (List.mem_cons_of_mem _ hp)
      unfold sccLoop
      dsimp only at hv hi ⊢
      -- Each round takes one step, and there are that many fewer left.
      have go : ∀ s' : SccSt, s'.Ok adj → s'.rounds adj + 1 ≤ m + 1 → (∀ v : Nat, index[v]! ≠ 0 → s'.index[v]! ≠ 0) →
          Spends (sccLoop adj m s' : M σ _) (s'.steps adj) (fun s' => s'.steps adj) fun s' => s'.Ok adj ∧ s'.call = [] ∧ ∀ v : Nat, index[v]! ≠ 0 → s'.index[v]! ≠ 0 :=
        fun s' h' hr hx => (ih s' h' (by omega)).mono (Nat.le_refl _) fun _ h => ⟨⟨h.1, h.2.1, fun v hv => h.2.2 v (hx v hv)⟩, Nat.le_refl _⟩
      split
      · next hlt =>
        -- An edge.
        have edge : ∀ low', SccSt.Ok adj { index, low := low', comp, stack, next, comps, call := (v, i + 1) :: call } ∧
            SccSt.rounds adj { index, low := low', comp, stack, next, comps, call := (v, i + 1) :: call } + 1 = SccSt.rounds adj { index, low, comp, stack, next, comps, call := (v, i) :: call } ∧
            SccSt.steps adj { index, low := low', comp, stack, next, comps, call := (v, i + 1) :: call } + 1 = SccSt.steps adj { index, low, comp, stack, next, comps, call := (v, i) :: call } := fun low' => by
          refine ⟨⟨h.index, h.comp, h.next, ?_, by have := h.comps; simpa using this, h.numbers⟩, ?_, ?_⟩
          · intro p hp
            rcases List.mem_cons.mp hp with rfl | hp
            · exact ⟨hv, hlt⟩
            · exact hc p hp
          · simp only [SccSt.rounds, callCost, List.map_cons, List.sum_cons]; omega
          · simp only [SccSt.steps, callCost, List.map_cons, List.sum_cons]; omega
        split
        · next hw =>
          simp only [Bool.and_eq_true, beq_iff_eq, decide_eq_true_eq] at hw
          obtain ⟨e1, e2, e3⟩ := edge low
          obtain ⟨f1, f2, f3⟩ := e1.enter hw.2 hw.1
          refine (Spends.tick (go _ f1 (by omega) fun u hu => ?_)).mono (by omega) fun _ h => ⟨h, by omega⟩
          simp only [SccSt.enter]
          rcases get_set (xs := index) (v := adj[v]![i]!) (x := next) u with h1 | h1 <;> rw [h1]
          · exact hu
          · have := h.next; simp only at this; omega
        · obtain ⟨e1, e2, e3⟩ := edge (if (comp[adj[v]![i]!]! == 0 && decide (adj[v]![i]! < adj.size)) = true then low.set! v (min low[v]! index[adj[v]![i]!]!) else low)
          exact (Spends.tick (go _ e1 (by omega) fun u hu => hu)).mono (by omega) fun _ h => ⟨h, by omega⟩
      · -- The vertex is left.
        have hr : unseen index (fun v => adj[v]!.size + 1) + callCost adj call + 1 ≤ SccSt.rounds adj { index, low, comp, stack, next, comps, call := (v, i) :: call } := by
          simp only [SccSt.rounds, callCost, List.map_cons, List.sum_cons]; omega
        have hst : unseen index (fun v => adj[v]!.size + 2) + callCost adj call + stack.length + 1 ≤ SccSt.steps adj { index, low, comp, stack, next, comps, call := (v, i) :: call } := by
          simp only [SccSt.steps, callCost, List.map_cons, List.sum_cons]; omega
        have hcomps := h.comps
        have hnum := h.numbers
        simp only [List.length_cons] at hcomps hnum
        split
        · refine (Spends.tick ((popTo_spends v comps stack comp fun u => by have := hnum u; omega).bind (m := unseen index (fun v => adj[v]!.size + 2) + callCost adj call)
            (h := fun s' => s'.steps adj) fun r h' => Spends.mono (go _ ?_ ?_ fun u hu => hu) ?_ fun _ h => ⟨h, ?_⟩)).mono (by omega) fun _ h => ⟨h, by omega⟩
          · exact ⟨h.index, h'.1.trans h.comp, h.next, hc, by simp only; omega, h'.2⟩
          · simp only [SccSt.rounds]; omega
          · simp only [SccSt.steps]; omega
          · simp only [SccSt.steps]; omega
        · refine Spends.mono (Spends.tick (go _ ?_ ?_ fun u hu => hu)) ?_ fun _ h => ⟨h, ?_⟩
          · exact ⟨h.index, h.comp, h.next, hc, by simp only; omega, hnum⟩
          · simp only [SccSt.rounds]; omega
          · simp only [SccSt.steps] at *; omega
          · simp only [SccSt.steps] at *; omega

theorem sccFrom_spends (adj : Array (Array Nat)) {rounds : Nat} (hr : total (fun v => adj[v]!.size + 1) adj.size 0 ≤ rounds) : ∀ (rs : List Nat) (s : SccSt),
    s.Ok adj → s.call = [] → (∀ r ∈ rs, r < adj.size) →
    Spends (sccFrom adj rounds rs s : M σ _) (rs.length + s.steps adj) (fun _ => 0) fun s' => s'.Ok adj ∧ (∀ r ∈ rs, s'.index[r]! ≠ 0) ∧ ∀ v : Nat, s.index[v]! ≠ 0 → s'.index[v]! ≠ 0
  | [], s, h, _, _ => .pure ⟨h, by simp, fun _ h => h⟩ (Nat.zero_le _)
  | r :: rs, s, h, hc, hrs => by
    have hrs' : ∀ r ∈ rs, r < adj.size := fun x hx => hrs x (List.mem_cons_of_mem _ hx)
    unfold sccFrom
    split
    · next h0 =>
      refine (Spends.tick (sccFrom_spends adj hr rs s h hc hrs')).mono (by simp; omega) fun s' h' => ⟨⟨h'.1, fun x hx => ?_, h'.2.2⟩, by simp; omega⟩
      rcases List.mem_cons.mp hx with rfl | hx
      · exact h'.2.2 _ (by simpa using h0)
      · exact h'.2.1 x hx
    · next h0 =>
      have h0 : s.index[r]! = 0 := by simpa using h0
      obtain ⟨e1, e2, e3⟩ := h.enter (hrs r List.mem_cons_self) h0
      have hle : s.rounds adj ≤ rounds := by
        refine Nat.le_trans ?_ hr
        simp only [SccSt.rounds, hc, callCost, List.map_nil, List.sum_nil, unseen, h.index, Nat.add_zero]
        exact total_le _ _ fun u _ _ => by split <;> omega
      refine (Spends.tick ((sccLoop_spends adj rounds _ e1 (by omega)).bind (m := rs.length) (h := fun _ => 0) fun s1 h1 => ?_)).mono (by simp; omega) fun _ h => ⟨h, by simp; omega⟩
      refine (sccFrom_spends adj hr rs s1 h1.1 h1.2.1 hrs').mono (by omega) fun s' h' => ⟨⟨h'.1, fun x hx => ?_, fun v hv => ?_⟩, by omega⟩
      · rcases List.mem_cons.mp hx with rfl | hx
        · refine h'.2.2 _ (h1.2.2 _ ?_)
          have := e1.next
          simp only [SccSt.enter]
          rw [state_set (by rw [h.index]; exact hrs _ List.mem_cons_self), ite_eq_left rfl]
          have := h.next; omega
        · exact h'.2.1 x hx
      · refine h'.2.2 _ (h1.2.2 _ ?_)
        simp only [SccSt.enter]
        rcases get_set (xs := s.index) (v := r) (x := s.next) v with h2 | h2 <;> rw [h2]
        · exact hv
        · have := h.next; omega

/-- The edges of a graph. -/
def edgesOf (adj : Array (Array Nat)) : Nat := (adj.toList.map Array.size).sum

/-- **`scc` takes at most five steps for each vertex and one for each edge**, and numbers the components from 0, below the number of vertices. -/
theorem scc_takes (adj : Array (Array Nat)) : StepsLe (scc adj : M σ _) (4 * adj.size + edgesOf adj) fun comp => comp.size = adj.size ∧ ∀ v, v < adj.size → comp[v]! < adj.size := by
  have get0 : ∀ v : Nat, (Array.replicate adj.size 0)[v]! = 0 := by
    intro v
    simp only [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, Array.getElem?_replicate]
    split <;> rfl
  have hedges : ∀ c, total (fun v => adj[v]!.size + c) adj.size 0 = edgesOf adj + c * adj.size := fun c => by
    rw [total_sum, total_const, edgesOf, total_array]
  have hun : ∀ g : Nat → Nat, unseen (Array.replicate adj.size 0) g = total g adj.size 0 := fun g => by
    unfold unseen
    rw [Array.size_replicate]
    exact Nat.le_antisymm (total_le _ _ fun u _ _ => by simp [get0]) (total_le _ _ fun u _ _ => by simp [get0])
  have hok : SccSt.Ok adj { index := Array.replicate adj.size 0, low := Array.replicate adj.size 0, comp := Array.replicate adj.size 0 } := by
    refine ⟨by simp, by simp, Nat.one_pos, by simp, ?_, fun v => by rw [get0]; exact Nat.one_pos⟩
    rw [hun, total_const]; simp; omega
  have hrounds : total (fun v => adj[v]!.size + 1) adj.size 0 ≤ adj.foldl (fun k out => k + out.size + 1) 0 := by
    have : ∀ (l : List (Array Nat)) (k : Nat), l.foldl (fun k out => k + out.size + 1) k = k + (l.map fun out => out.size + 1).sum := by
      intro l
      induction l with
      | nil => simp
      | cons a l ih => intro k; rw [List.foldl_cons, ih]; simp; omega
    rw [← Array.foldl_toList, this, total_array (fun out : Array Nat => out.size + 1)]; omega
  unfold scc
  refine (StepsLe.tick (((sccFrom_spends adj hrounds (List.range adj.size) _ hok rfl fun r hr => List.mem_range.mp hr).takes).bind (m := 0) fun s h => .pure ?_)).le ?_
  · refine ⟨by simp [h.1.comp], fun v hv => ?_⟩
    have h1 := h.1.numbers v
    have h2 := h.1.comps
    have hv' : v < s.comp.size := by rw [h.1.comp]; exact hv
    have : (s.comp.map (· - 1))[v]! = s.comp[v]! - 1 := by simp [hv']
    rw [this]; omega
  · simp only [SccSt.steps, hun, hedges, callCost, List.map_nil, List.sum_nil, List.length_nil, List.length_range]; omega

end Haus.Compiled
