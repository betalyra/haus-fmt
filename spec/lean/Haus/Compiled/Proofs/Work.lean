import Haus.Compiled.Meter

/-!
# The work of loading, paid by its cost (core §14, "The work of loading")

`Pays b x a g`: whatever state `x` starts in and whether it ends or fails, the
steps it takes are at most `a` and `b` for each unit of cost that it adds; and
when it ends with `r`, `g r` of these are left, for what comes after. So a part
that charges before its work pays for it, and the bounds of the parts of a
`do` add up (`Pays.bind`).
-/

namespace Haus.Compiled
open Haus

variable {σ α β : Type}

def Pays (b : Nat) (x : M σ α) (a : Nat) (g : α → Nat) : Prop := ∀ s, match x s with
  | .ok r s' => s'.work + g r + b * s.cost ≤ s.work + a + b * s'.cost
  | .error _ s' => s'.work + b * s.cost ≤ s.work + a + b * s'.cost

theorem Pays.pure {b : Nat} (r : α) : Pays b (Pure.pure r : M σ α) 0 (fun _ => 0) := fun s => by
  show s.work + 0 + b * s.cost ≤ s.work + 0 + b * s.cost
  exact Nat.le_refl _

theorem Pays.throw {b : Nat} (e : Err) (g : α → Nat) : Pays b (throw e : M σ α) 0 g := fun s => by
  show s.work + b * s.cost ≤ s.work + 0 + b * s.cost
  exact Nat.le_refl _

theorem Pays.mono {b a a' : Nat} {x : M σ α} {g g' : α → Nat} (h : Pays b x a g) (ha : a ≤ a') (hg : ∀ r, g' r + a ≤ g r + a') : Pays b x a' g' := fun s => by
  have := h s
  cases hx : x s with
  | ok r s' => rw [hx] at this; have := hg r; dsimp only at *; omega
  | error e s' => rw [hx] at this; dsimp only at *; omega

theorem Pays.bind {b a a' : Nat} {x : M σ α} {f : α → M σ β} {g : α → Nat} {h : β → Nat} (hx : Pays b x a g) (hf : ∀ r, Pays b (f r) (g r + a') h) :
    Pays b (x >>= f) (a + a') h := fun s => by
  have h1 := hx s
  simp only [Bind.bind, EStateM.bind]
  cases he : x s with
  | error e s' => rw [he] at h1; dsimp only at *; omega
  | ok r s' =>
    rw [he] at h1
    have h2 := hf r s'
    dsimp only at h1 ⊢
    cases hr : f r s' with
    | ok r2 s2 => rw [hr] at h2; dsimp only at *; omega
    | error e s2 => rw [hr] at h2; dsimp only at *; omega

theorem Pays.tick {b : Nat} (n : Nat) : Pays b (Compiled.tick n : M σ Unit) n (fun _ => 0) := fun s => by
  show s.work + n + 0 + b * s.cost ≤ s.work + n + b * s.cost
  exact Nat.le_refl _

/-- Entries charged pay for work, `b` for each unit of their weight. -/
theorem Pays.charge {b : Nat} (n unit off : Nat) : Pays b (Compiled.charge n unit off : M σ Unit) 0 (fun _ => b * (entryWeight * n)) := fun s => by
  have e : Compiled.charge n unit off s = (if entryWeight * (s.entries + n) + s.pairs > loadBudget then overBudget unit off
      else set { s with entries := s.entries + n } : M σ Unit) s := rfl
  rw [e]
  by_cases hc : entryWeight * (s.entries + n) + s.pairs > loadBudget
  · rw [ite_eq_left hc]; exact Nat.le_refl _
  · rw [ite_eq_right hc]
    show s.work + b * (entryWeight * n) + b * s.cost ≤ s.work + 0 + b * (entryWeight * (s.entries + n) + s.pairs)
    simp only [LoadSt.cost, Nat.mul_add]; omega

end Haus.Compiled
