import Haus.Compiled.Meter

/-!
# Loading, run step by step

`Exec x s Q E`: from the state `s`, `x` ends with an answer and a state that
`Q` holds for, or with an error and a state that `E` holds for. There is one
rule for each step that loading is written with. `StepsLe x k P` is the common
case of a part that builds nothing: it takes at most `k` steps, whether it
ends or fails, adds nothing to the load cost, never ends by its fuel, and `P`
holds for its answer.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

variable {σ α β : Type}

def Exec (x : M σ α) (s : LoadSt σ) (Q : α → LoadSt σ → Prop) (E : Err → LoadSt σ → Prop) : Prop :=
  match x s with
  | .ok a t => Q a t
  | .error e t => E e t

variable {s : LoadSt σ} {Q : α → LoadSt σ → Prop} {R : β → LoadSt σ → Prop} {E : Err → LoadSt σ → Prop}

theorem Exec.pure {a : α} (h : Q a s) : Exec (Pure.pure a) s Q E := h

theorem Exec.bind {x : M σ α} {f : α → M σ β} (h : Exec x s (fun a t => Exec (f a) t R E) E) : Exec (x >>= f) s R E := by
  unfold Exec at *
  simp only [Bind.bind, EStateM.bind]
  cases hx : x s <;> rw [hx] at h <;> exact h

theorem Exec.mono {x : M σ α} {Q' : α → LoadSt σ → Prop} {E' : Err → LoadSt σ → Prop} (h : Exec x s Q E) (hQ : ∀ a t, Q a t → Q' a t)
    (hE : ∀ e t, E e t → E' e t) : Exec x s Q' E' := by
  unfold Exec at *
  cases hx : x s <;> rw [hx] at h
  · exact hQ _ _ h
  · exact hE _ _ h

/-- Both of what holds after `x`. -/
theorem Exec.and {x : M σ α} {Q' : α → LoadSt σ → Prop} {E' : Err → LoadSt σ → Prop} (h : Exec x s Q E) (h' : Exec x s Q' E') : Exec x s (fun a t => Q a t ∧ Q' a t) fun e t => E e t ∧ E' e t := by
  unfold Exec at *
  cases hx : x s <;> rw [hx] at h h' <;> exact ⟨h, h'⟩

theorem Exec.throw {e : Err} (h : E e s) : Exec (throw e : M σ α) s Q E := h

theorem Exec.ok {x : M σ α} {a : α} {t : LoadSt σ} (h : Exec x s Q E) (hx : x s = .ok a t) : Q a t := by
  unfold Exec at h; rw [hx] at h; exact h

theorem Exec.error {x : M σ α} {e : Err} {t : LoadSt σ} (h : Exec x s Q E) (hx : x s = .error e t) : E e t := by
  unfold Exec at h; rw [hx] at h; exact h

/-- `t` is `s` after `k` steps at most, with nothing built and nothing charged. -/
structure Took (k : Nat) (s t : LoadSt σ) : Prop where
  work : t.work ≤ s.work + k
  entries : t.entries = s.entries
  pairs : t.pairs = s.pairs
  data : t.data = s.data

theorem Took.refl (k : Nat) (s : LoadSt σ) : Took k s s := ⟨Nat.le_add_right _ _, rfl, rfl, rfl⟩

theorem Took.trans {k m : Nat} {s t u : LoadSt σ} (h : Took k s t) (h' : Took m t u) : Took (k + m) s u :=
  ⟨by have := h.work; have := h'.work; omega, h'.entries.trans h.entries, h'.pairs.trans h.pairs, h'.data.trans h.data⟩

theorem Took.mono {k m : Nat} {s t : LoadSt σ} (h : Took k s t) (hk : k ≤ m) : Took m s t :=
  ⟨by have := h.work; omega, h.entries, h.pairs, h.data⟩

theorem Took.cost {k : Nat} {s t : LoadSt σ} (h : Took k s t) : t.cost = s.cost := by simp only [LoadSt.cost, h.entries, h.pairs]

theorem Exec.tick {n : Nat} {f : Unit → M σ β} (h : ∀ t, Took n s t → Exec (f ()) t R E) : Exec (tick n >>= f) s R E :=
  h { s with work := s.work + n } ⟨Nat.le_refl _, rfl, rfl, rfl⟩

theorem Exec.warn {w : Warning} {f : Unit → M σ β} (h : ∀ t, Took 0 s t → Exec (f ()) t R E) : Exec (warn w >>= f) s R E :=
  h _ ⟨Nat.le_refl _, rfl, rfl, rfl⟩

theorem Exec.get {f : LoadSt σ → M σ β} (h : Exec (f s) s R E) : Exec (get >>= f) s R E := h

theorem Exec.charge {n u o : Nat} {f : Unit → M σ β} (he : ∀ e, e.code = .schemaTooLarge → E e s)
    (h : entryWeight * (s.entries + n) + s.pairs ≤ loadBudget → Exec (f ()) { s with entries := s.entries + n } R E) : Exec (charge n u o >>= f) s R E := by
  apply Exec.bind
  show Exec (Bind.bind MonadState.get fun s => _) s _ _
  refine Exec.get ?_
  split
  · exact Exec.throw (he _ rfl)
  · next hc => exact h (Nat.le_of_not_lt hc)

/-! ## A part that builds nothing -/

def StepsLe (x : M σ α) (k : Nat) (P : α → Prop) : Prop :=
  ∀ s, Exec x s (fun a t => P a ∧ Took k s t) (fun e t => e.code ≠ .outOfFuel ∧ Took k s t)

variable {P P' : α → Prop} {O : β → Prop} {k k' m : Nat}

theorem StepsLe.mono {x : M σ α} (h : StepsLe x k P) (hk : k ≤ k') (hP : ∀ a, P a → P' a) : StepsLe x k' P' := fun s =>
  (h s).mono (fun _ _ h => ⟨hP _ h.1, h.2.mono hk⟩) (fun _ _ h => ⟨h.1, h.2.mono hk⟩)

theorem StepsLe.le {x : M σ α} (h : StepsLe x k P) (hk : k ≤ k') : StepsLe x k' P := h.mono hk fun _ h => h

theorem StepsLe.imp {x : M σ α} (h : StepsLe x k P) (hP : ∀ a, P a → P' a) : StepsLe x k P' := h.mono (Nat.le_refl _) hP

theorem StepsLe.pure {a : α} (h : P a) : StepsLe (Pure.pure a : M σ α) k P := fun _ => Exec.pure ⟨h, .refl _ _⟩

theorem StepsLe.throw {e : Err} (h : e.code ≠ .outOfFuel) : StepsLe (throw e : M σ α) k P := fun _ => Exec.throw ⟨h, .refl _ _⟩

theorem StepsLe.bind {x : M σ α} {f : α → M σ β} (hx : StepsLe x k P) (hf : ∀ a, P a → StepsLe (f a) m O) : StepsLe (x >>= f) (k + m) O := fun s =>
  Exec.bind <| (hx s).mono (fun a t h => (hf a h.1 t).mono (fun _ _ h' => ⟨h'.1, h.2.trans h'.2⟩) (fun _ _ h' => ⟨h'.1, h.2.trans h'.2⟩))
    (fun _ _ h => ⟨h.1, h.2.mono (Nat.le_add_right _ _)⟩)

theorem StepsLe.tick {n : Nat} {f : Unit → M σ β} (h : StepsLe (f ()) m O) : StepsLe (tick n >>= f) (n + m) O := fun _ =>
  Exec.tick fun t ht => (h t).mono (fun _ _ h' => ⟨h'.1, ht.trans h'.2⟩) (fun _ _ h' => ⟨h'.1, ht.trans h'.2⟩)

theorem StepsLe.warn {w : Warning} {f : Unit → M σ β} (h : StepsLe (f ()) m O) : StepsLe (Compiled.warn w >>= f) m O := fun s =>
  Exec.warn fun t ht => (h t).mono (fun _ _ h' => ⟨h'.1, (ht.trans h'.2).mono (by omega)⟩) (fun _ _ h' => ⟨h'.1, (ht.trans h'.2).mono (by omega)⟩)

/-- After a part that builds nothing, the state is as before but for the steps. -/
theorem Exec.takes {x : M σ α} {f : α → M σ β} (hx : StepsLe x k P) (he : ∀ e t, e.code ≠ .outOfFuel → Took k s t → E e t)
    (hf : ∀ a t, P a → Took k s t → Exec (f a) t R E) : Exec (x >>= f) s R E :=
  Exec.bind <| (hx s).mono (fun a t h => hf a t h.1 h.2) (fun e t h => he e t h.1 h.2)

/-! ## A part whose answer pays for work to come -/

/-- `x` takes at most `k` steps, and `g a` fewer when it answers `a`. -/
def Spends (x : M σ α) (k : Nat) (g : α → Nat) (P : α → Prop) : Prop :=
  ∀ s, Exec x s (fun a t => P a ∧ g a ≤ k ∧ Took (k - g a) s t) (fun e t => e.code ≠ .outOfFuel ∧ Took k s t)

variable {g : α → Nat} {h : β → Nat}

theorem Spends.takes {x : M σ α} (hx : Spends x k g P) : StepsLe x k P := fun s =>
  (hx s).mono (fun _ _ h => ⟨h.1, h.2.2.mono (Nat.sub_le _ _)⟩) (fun _ _ h => h)

theorem StepsLe.spends {x : M σ α} (hx : StepsLe x k P) (c : Nat) : Spends x (k + c) (fun _ => c) P := fun s =>
  (hx s).mono (fun _ _ h => ⟨h.1, Nat.le_add_left _ _, h.2.mono (by simp)⟩) (fun _ _ h => ⟨h.1, h.2.mono (by omega)⟩)

theorem Spends.pure {a : α} (h : P a) (hg : g a ≤ k) : Spends (Pure.pure a : M σ α) k g P := fun _ => Exec.pure ⟨h, hg, .refl _ _⟩

theorem Spends.throw {e : Err} (h : e.code ≠ .outOfFuel) : Spends (throw e : M σ α) k g P := fun _ => Exec.throw ⟨h, .refl _ _⟩

theorem Spends.bind {x : M σ α} {f : α → M σ β} (hx : Spends x k g P) (hf : ∀ a, P a → Spends (f a) (g a + m) h O) : Spends (x >>= f) (k + m) h O := fun s =>
  Exec.bind <| (hx s).mono (fun a t ha => (hf a ha.1 t).mono
      (fun b _ hb => ⟨hb.1, by have := hb.2.1; have := ha.2.1; omega, (ha.2.2.trans hb.2.2).mono (by have := hb.2.1; have := ha.2.1; omega)⟩)
      (fun _ _ hb => ⟨hb.1, (ha.2.2.trans hb.2).mono (by have := ha.2.1; omega)⟩))
    (fun _ _ ha => ⟨ha.1, ha.2.mono (Nat.le_add_right _ _)⟩)

theorem Spends.tick {n : Nat} {f : Unit → M σ β} (hf : Spends (f ()) m h O) : Spends (tick n >>= f) (n + m) h O := fun s =>
  Exec.tick fun t ht => (hf t).mono (fun _ _ h' => ⟨h'.1, by have := h'.2.1; omega, (ht.trans h'.2.2).mono (by have := h'.2.1; omega)⟩) (fun _ _ h' => ⟨h'.1, ht.trans h'.2⟩)

theorem Spends.mono {x : M σ α} {g' : α → Nat} (hx : Spends x k g P) (hk : k ≤ k') (hP : ∀ a, P a → P' a ∧ g' a + k ≤ g a + k') : Spends x k' g' P' := fun s =>
  (hx s).mono (fun a _ h => ⟨(hP a h.1).1, by have := (hP a h.1).2; have := h.2.1; omega, h.2.2.mono (by have := (hP a h.1).2; have := h.2.1; omega)⟩)
    (fun _ _ h => ⟨h.1, h.2.mono hk⟩)

end Haus.Compiled
