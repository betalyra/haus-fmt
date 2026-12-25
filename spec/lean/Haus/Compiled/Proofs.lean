import Haus.Compiled.Runner
import Haus.RuleLang.Proofs.Match
import Haus.RuleLang.Proofs.Intervals

/-!
# What holds of the compiled schema

The theorems about patterns, matching and intervals of `Haus.RuleLang.Proofs`,
stated for the functions that `Haus.Compiled.load` runs:

* `patAuto_ok`, `patAuto_accepts`: a pattern that loads is a well-formed,
  unambiguous core, its automaton is that core's, and it accepts exactly the
  core's texts. `load` gets every automaton from `patAuto`.
* `Op.interval_sound`: `+`, `-` and a unary minus on integers in their
  intervals give an integer in the interval that loading computes
  (`Prog.op` records it when that doesn't fit 64 bits).
* `charge_within`, `chargePairs_within` (`Meter`): the cost of a schema
  never passes the budget.
* `pairSearch_fst`, `Runs.find_eq` (`Pattern`): the search that gives the
  width is the one proven to decide ambiguity; the lookup of a character is
  the same as trying every run.
-/

namespace Haus.Compiled
open Haus Haus.RuleLang

/-- **What a pattern that loads is** (rules.md §5.5, §9.6): `load` gets every automaton from `patAuto`. -/
theorem patAuto_ok {B : Built} {A : Auto} {w : Nat} (h : patAuto B = .ok (A, w)) :
    A = B.core.auto ∧ B.core.StarsUntagged ∧ B.core.SetsOk ∧ B.core.SetsNonempty ∧ Unambiguous B.core.numbered := by
  unfold patAuto at h
  split at h
  · cases h
  · dsimp only at h
    split at h
    · cases h
    · next hw =>
      split at h
      · cases h
      · next hm =>
        simp only [Except.ok.injEq, Prod.mk.injEq] at h
        simp only [Bool.not_eq_true', Bool.not_eq_false, Bool.and_eq_true] at hw
        rw [pairSearch_fst] at hm
        have h1 := starsUntaggedB_spec hw.1.1
        obtain ⟨h2, h3⟩ := setsOkB_spec hw.1.2.1
        have h4 := setsNonempty_of_ne_nil h2 h3
        exact ⟨h.1.symm, h1, h2, h4, (auto_masked_eq_false_iff B.core h1 h2 h4).mp (by simpa using hm)⟩

/-- **A loaded pattern's automaton accepts exactly the texts the pattern accepts**, whatever it captures. -/
theorem patAuto_accepts {B : Built} {A : Auto} {w : Nat} (h : patAuto B = .ok (A, w)) (tags : Nat) (t : List Char) :
    A.run tags t ≠ none ↔ Accepts B.core t := by
  obtain ⟨rfl, h1, _⟩ := patAuto_ok h
  exact run_ne_none_iff B.core h1 tags t

/-! ## The 64-bit check (rules.md §6.5) -/

/-- An operand of an operation, as loading knows it: an integer value lies in its interval, a literal's is known. -/
structure Known (iv : Nat → Option Iv) (lit : Nat → Option Int) (get : Nat → V) : Prop where
  mem : ∀ a x, iv a = some x → ∃ n, (get a).int? = some n ∧ x.mem n
  lit : ∀ a k, lit a = some k → (get a).int? = some k

/-- `+`, `-` and a unary minus compute exactly, within the interval loading gives them. -/
theorem Op.interval_sound {iv : Nat → Option Iv} {lit : Nat → Option Int} {get : Nat → V} (K : Known iv lit get)
    (sets : Array PSet) {o : Op} (ho : (∃ a b, o = .bin .add a b ∨ o = .bin .sub a b) ∨ ∃ a, o = .neg a)
    {x : Iv} (h : o.interval iv lit = some x) : ∃ n, (o.run sets get).int? = some n ∧ x.mem n := by
  rcases ho with ⟨a, b, rfl | rfl⟩ | ⟨a, rfl⟩ <;> simp only [Op.interval] at h
  · cases ha : iv a <;> cases hb : iv b <;> simp only [ha, hb] at h <;> try cases h
    obtain ⟨n, hn, hn'⟩ := K.mem a _ ha
    obtain ⟨m, hm, hm'⟩ := K.mem b _ hb
    exact ⟨n + m, by simp only [Op.run, hn, hm]; rfl, Iv.add_mem hn' hm'⟩
  · cases ha : iv a <;> cases hb : iv b <;> simp only [ha, hb] at h <;> try cases h
    obtain ⟨n, hn, hn'⟩ := K.mem a _ ha
    obtain ⟨m, hm, hm'⟩ := K.mem b _ hb
    exact ⟨n - m, by simp only [Op.run, hn, hm]; rfl, Iv.sub_mem hn' hm'⟩
  · cases ha : iv a <;> simp only [ha, Option.map] at h <;> try cases h
    obtain ⟨n, hn, hn'⟩ := K.mem a _ ha
    exact ⟨-n, by simp only [Op.run, hn]; rfl, Iv.neg_mem hn'⟩

end Haus.Compiled
