import Haus.Compiled.Pieces
import Haus.Compiled.Proofs.Loop

/-!
# What a part of loading makes is paid by its steps

`Makes x w z k`: what `x` gives (`w`) and what it adds to the state (`z`) is
at most `k` and 4 for each step it takes. It holds because loading counts a
step wherever it adds something, so the bounds on its steps are bounds on
what it holds, at every moment: nothing is made that no step stands for.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

variable {σ α β : Type}

def Makes (x : M σ α) (w : α → Nat) (z : σ → Nat) (k : Nat) : Prop :=
  ∀ s, Exec x s (fun a t => s.work ≤ t.work ∧ w a + z t.data + 4 * s.work ≤ z s.data + k + 4 * t.work) fun _ _ => True

variable {w : α → Nat} {v : β → Nat} {z : σ → Nat} {k k' m n : Nat}


theorem Makes.pure {a : α} (h : w a ≤ k) : Makes (Pure.pure a : M σ α) w z k := fun _ => Exec.pure ⟨Nat.le_refl _, by omega⟩
theorem Makes.throw {e : Err} : Makes (throw e : M σ α) w z k := fun _ => Exec.throw trivial
theorem Makes.bind {x : M σ α} {f : α → M σ β} (hx : Makes x w z k) (hf : ∀ a, Makes (f a) v z (w a + m)) : Makes (x >>= f) v z (k + m) := fun s =>
  Exec.bind <| (hx s).mono (fun a t h => (hf a t).mono (fun _ _ h' => ⟨Nat.le_trans h.1 h'.1, by have := h.2; have := h'.2; omega⟩) fun _ _ _ => trivial) fun _ _ _ => trivial
theorem Makes.mono {w' : α → Nat} {x : M σ α} (h : Makes x w z k) (hw : ∀ a, w' a + k ≤ w a + k') : Makes x w' z k' := fun s =>
  (h s).mono (fun a t h => ⟨h.1, by have := h.2; have := hw a; omega⟩) fun _ _ h => h
theorem Makes.le {x : M σ α} (h : Makes x w z k) (hk : k ≤ k') : Makes x w z k' := h.mono fun _ => by omega
theorem Makes.tick {f : Unit → M σ β} (h : Makes (f ()) v z (k + 4 * n)) : Makes (Compiled.tick n >>= f) v z k := fun s =>
  (show Exec (f ()) { s with work := s.work + n } _ _ from (h _).mono (fun _ _ g => ⟨by have := g.1; dsimp only at this; omega, by have := g.2; dsimp only at this; omega⟩) fun _ _ h => h)
theorem Makes.get {f : LoadSt σ → M σ β} (h : ∀ s, Exec (f s) s (fun a t => s.work ≤ t.work ∧ v a + z t.data + 4 * s.work ≤ z s.data + k + 4 * t.work) fun _ _ => True) :
    Makes (MonadState.get >>= f) v z k := fun s => Exec.get (h s)
theorem Makes.ite {c : Prop} [Decidable c] {x y : M σ α} (hx : c → Makes x w z k) (hy : ¬c → Makes y w z k) : Makes (if c then x else y) w z k := by
  split
  · exact hx ‹_›
  · exact hy ‹_›
/-- A part that changes neither the steps nor what was built: a warning, a note. -/
theorem Makes.still {u : LoadSt σ → LoadSt σ} (hw : ∀ s, (u s).work = s.work) (hd : ∀ s, (u s).data = s.data) : Makes (modify u : M σ Unit) (fun _ => 0) z 0 := fun s => by
  show s.work ≤ (u s).work ∧ 0 + z (u s).data + 4 * s.work ≤ z s.data + 0 + 4 * (u s).work
  rw [hw, hd]; omega
theorem Makes.warn {x : Warning} : Makes (Compiled.warn x : M σ Unit) (fun _ => 0) z 0 := .still (fun _ => rfl) fun _ => rfl
theorem Makes.charge {n u o : Nat} : Makes (Compiled.charge n u o : M σ Unit) (fun _ => 0) z 0 := fun s => by
  unfold Compiled.charge
  refine Exec.get ?_
  split
  · exact Exec.throw trivial
  · exact ⟨Nat.le_refl s.work, by show 0 + z s.data + 4 * s.work ≤ z s.data + 0 + 4 * s.work; omega⟩
/-- A step whose answer has no pieces of its own comes first. -/
theorem Makes.after {x : M σ α} {f : α → M σ β} (hx : Makes x (fun _ => 0) z 0) (hf : ∀ a, Makes (f a) v z k) : Makes (x >>= f) v z k :=
  (hx.bind (m := k) fun a => (hf a).le (by omega)).le (by omega)

theorem piecesOf_push (f : α → Nat) (xs : Array α) (x : α) : piecesOf f (xs.push x) = piecesOf f xs + f x := by simp [piecesOf]
theorem piecesOf_empty (f : α → Nat) : piecesOf f #[] = 0 := rfl
theorem piecesOf_append (f : α → Nat) (xs ys : Array α) : piecesOf f (xs ++ ys) = piecesOf f xs + piecesOf f ys := by simp [piecesOf]
theorem piecesOf_replicate (f : α → Nat) (n : Nat) (x : α) : piecesOf f (Array.replicate n x) = n * f x := by simp [piecesOf]

theorem piecesOf_set (f : α → Nat) (xs : Array α) (i : Nat) (x : α) : piecesOf f (xs.set! i x) ≤ piecesOf f xs + f x := by
  unfold piecesOf
  rw [Array.set!_eq_setIfInBounds, Array.toList_setIfInBounds]
  generalize xs.toList = l
  induction l generalizing i with
  | nil => simp
  | cons y l ih =>
    cases i with
    | zero => simp; omega
    | succ i => have := ih i; simp only [List.set_cons_succ, List.map_cons, List.sum_cons]; omega

theorem piecesOf_modify (f : α → Nat) (xs : Array α) (i : Nat) (g : α → α) {m : Nat} (h : ∀ x, f (g x) ≤ f x + m) : piecesOf f (xs.modify i g) ≤ piecesOf f xs + m := by
  unfold piecesOf
  rw [Array.toList_modify]
  generalize xs.toList = l
  induction l generalizing i with
  | nil => simp
  | cons y l ih =>
    cases i with
    | zero => have := h y; simp only [List.modify_zero_cons, List.map_cons, List.sum_cons]; omega
    | succ i => have := ih i; simp only [List.modify_succ_cons, List.map_cons, List.sum_cons]; omega

theorem size_insert_le {γ δ : Type} [BEq γ] [Hashable γ] [EquivBEq γ] [LawfulHashable γ] (m : Std.HashMap γ δ) (a : γ) (b : δ) : (m.insert a b).size ≤ m.size + 1 := Std.HashMap.size_insert_le
theorem size_insertIfNew_le {γ δ : Type} [BEq γ] [Hashable γ] [EquivBEq γ] [LawfulHashable γ] (m : Std.HashMap γ δ) (a : γ) (b : δ) : (m.insertIfNew a b).size ≤ m.size + 1 := Std.HashMap.size_insertIfNew_le

end Haus.Compiled
