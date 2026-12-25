import Haus.Compiled.Program
import Haus.RoundTrip.Digits
import Haus.Schema.FloatLaw

/-!
# The number a literal is (rules.md §7.2, §6.6)

`Dec.dnum` takes a literal's digits apart. `Dec.int?_iff`: the integer that
the program has for it is the one it is equal to, however it is written:
`digits / 10^scale` when that is whole, and none otherwise. As a program
knows a literal by `Dec.dnum` alone, `1.0` and `1` are one value to it.
-/

namespace Haus.Compiled
open Haus

/-- The digits of a literal with its sign. -/
def Dec.signed (d : Dec) : Int := if d.neg then -(d.digits : Int) else d.digits

theorem dropWhile_zeros : ∀ l : List Char, ∃ k, l = List.replicate k '0' ++ l.dropWhile (· == '0')
  | [] => ⟨0, rfl⟩
  | c :: l => by
    obtain ⟨k, hk⟩ := dropWhile_zeros l
    by_cases hc : c = '0'
    · subst hc; exact ⟨k + 1, by simpa [List.replicate_succ] using hk⟩
    · exact ⟨0, by simp [hc]⟩

theorem dropWhile_head {l : List Char} {c : Char} {t : List Char} (h : l.dropWhile (· == '0') = c :: t) : c ≠ '0' := by
  have := List.head_dropWhile_not (· == '0') (l := l) (by simp [h])
  simpa [h] using this

theorem hexValue_digit {c : Char} (h : isDigit c = true) : hexValue c < 10 ∧ (hexValue c = 0 → c = '0') := by
  have h' := h
  simp only [isDigit, Bool.and_eq_true, decide_eq_true_eq, Char.le_def, UInt32.le_iff_toNat_le] at h'
  have h1 : c.val.toNat = c.toNat := rfl
  have h2 : ('0' : Char).val.toNat = 48 := rfl
  have h3 : ('9' : Char).val.toNat = 57 := rfl
  have h4 : ('0' : Char).toNat = 48 := rfl
  simp only [hexValue, h, ↓reduceIte, h4]
  refine ⟨by omega, fun h5 => ?_⟩
  apply Char.ext; apply UInt32.toNat_inj.mp; omega

/-- A literal's digits: some that don't end in a zero, and the zeros after them. -/
theorem strip_zeros (l : List Char) (hl : ∀ c ∈ l, isDigit c = true) :
    ∃ k, l = (l.reverse.dropWhile (· == '0')).reverse ++ List.replicate k '0' ∧
      ((l.reverse.dropWhile (· == '0')).reverse = [] ∨ digitsValue 10 (l.reverse.dropWhile (· == '0')).reverse % 10 ≠ 0) := by
  obtain ⟨k, hk⟩ := dropWhile_zeros l.reverse
  have h1 : l = (l.reverse.dropWhile (· == '0')).reverse ++ List.replicate k '0' := by
    have := congrArg List.reverse hk
    simpa using this
  refine ⟨k, h1, ?_⟩
  cases hd : l.reverse.dropWhile (· == '0') with
  | nil => left; rfl
  | cons c t =>
    right
    have hc := dropWhile_head hd
    have hm : isDigit c = true := hl c (by rw [h1, hd]; simp)
    rw [List.reverse_cons, RoundTrip.digitsValue_append]
    obtain ⟨h2, h3⟩ := hexValue_digit hm
    have : hexValue c ≠ 0 := fun h => hc (h3 h)
    omega

theorem digitsValue_strip (l : List Char) : digitsValue 10 (l.dropWhile (· == '0')) = digitsValue 10 l :=
  RoundTrip.digitsValue_dropZeros 10 l

/-- **The integer of a literal** is the one its value is equal to, whatever its spelling. -/
theorem Dec.int?_iff (d : Dec) (n : Int) : d.dnum.int? = some n ↔ d.signed = n * 10 ^ d.scale := by
  have hv : digitsValue 10 (Nat.toDigits 10 d.digits) = d.digits := RoundTrip.digitsValue_toDigits (by decide) (by decide) _
  have hdg := @RoundTrip.toDigits_decimal d.digits
  rw [← digitsValue_strip] at hv
  have hdg' : ∀ c ∈ (Nat.toDigits 10 d.digits).dropWhile (· == '0'), isDigit c = true :=
    fun c hc => hdg c ((List.dropWhile_sublist _).subset hc)
  obtain ⟨k, h1, h2⟩ := strip_zeros _ hdg'
  simp only [Dec.dnum, DNum.make]
  generalize (Nat.toDigits 10 d.digits).dropWhile (· == '0') = l at *
  generalize (l.reverse.dropWhile (· == '0')).reverse = r at *
  have hlen : l.length = r.length + k := by rw [h1]; simp
  have hval : d.digits = digitsValue 10 r * 10 ^ k := by rw [← hv, h1, Schema.digitsValue_zeros]
  have hpos : (0 : Int) < 10 ^ d.scale := Int.pow_pos (by decide)
  by_cases hr : r = []
  · subst hr
    have h0 : d.digits = 0 := by rw [hval]; simp [digitsValue]
    have hs : d.signed = 0 := by simp [Dec.signed, h0]
    simp only [List.isEmpty_nil, ↓reduceIte, hs]
    constructor
    · intro h
      have : n = 0 := by simpa [DNum.int?, DNum.zero, digitsValue] using h.symm
      simp [this]
    · intro h
      have : n = 0 := by
        rcases Int.mul_eq_zero.mp h.symm with h | h
        · exact h
        · omega
      subst this
      simp [DNum.int?, DNum.zero, digitsValue]
  · have hm : digitsValue 10 r % 10 ≠ 0 := by rcases h2 with h2 | h2; exact absurd h2 hr; exact h2
    have he : r.isEmpty = false := by cases r <;> simp_all
    simp only [he, Bool.false_eq_true, ↓reduceIte, DNum.int?, String.length_ofList, String.toList_ofList]
    generalize digitsValue 10 r = v at *
    by_cases hk : d.scale ≤ k
    · rw [ite_eq_left (by omega)]
      have ht : ((l.length : Int) + -(d.scale : Int) - r.length).toNat = k - d.scale := by omega
      rw [ht]
      have hv2 : (d.digits : Int) = ((v * 10 ^ (k - d.scale) : Nat) : Int) * 10 ^ d.scale := by
        rw [hval]; norm_cast
        rw [Nat.mul_assoc, ← Nat.pow_add, Nat.sub_add_cancel hk]
      simp only [Option.some.injEq, Dec.signed]
      generalize ((v * 10 ^ (k - d.scale) : Nat) : Int) = m at *
      cases d.neg
      · simp only [Bool.false_eq_true, ↓reduceIte, hv2]
        exact ⟨fun h => by rw [h], fun h => Int.eq_of_mul_eq_mul_right (by omega) h⟩
      · simp only [↓reduceIte, hv2, ← Int.neg_mul]
        exact ⟨fun h => by rw [h], fun h => Int.eq_of_mul_eq_mul_right (by omega) h⟩
    · rw [ite_eq_right (by omega)]
      simp only [reduceCtorEq, false_iff]
      intro h
      apply hm
      have h3 : d.digits = n.natAbs * 10 ^ d.scale := by
        have := congrArg Int.natAbs h
        have e1 : d.signed.natAbs = d.digits := by simp only [Dec.signed]; split <;> simp
        rw [e1, Int.natAbs_mul, Int.natAbs_pow] at this
        exact this
      obtain ⟨j, hj⟩ : ∃ j, d.scale = k + (j + 1) := ⟨d.scale - k - 1, by omega⟩
      rw [hval, hj, Nat.pow_add, Nat.pow_succ] at h3
      have h4 : v = n.natAbs * (10 ^ j * 10) := by
        apply Nat.eq_of_mul_eq_mul_right (Nat.pow_pos (n := k) (show 0 < 10 by decide))
        rw [h3]; simp only [Nat.mul_comm, Nat.mul_left_comm]
      rw [h4, ← Nat.mul_assoc]; exact Nat.mul_mod_left _ _

/-- A literal without a fraction is the integer written. -/
theorem Dec.int?_int {d : Dec} (h : d.frac = false) : d.dnum.int? = some d.int := by
  have h0 : d.scale = 0 := by simpa [Dec.frac] using h
  rw [Dec.int?_iff, h0]; simp [Dec.signed, Dec.int]

end Haus.Compiled
