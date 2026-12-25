import Std

/-!
# Sets as sorted arrays (rules.md §7.2, §7.4)

The elements of `a in { … }` are sorted when the schema is loaded, and a value
is looked up by halving: `lookupSteps k` rounds for `k` elements, each one
comparison. That is what the operation counts, and for a text or a number
whose characters are read, what each of its characters counts, since each
round may compare all of them. The rounds are the lookup's own bound
(`findIn` takes no more than it is given), and they are enough: `Sorted.has`
finds every element (`Sorted.has_iff`).
-/

namespace Haus.Compiled

/-- `1 + ⌈log₂ k⌉`: what a lookup in a set of `k` elements counts (1 for one, 3 for 4, 9 for 180, 13 for 4000). -/
def lookupSteps (k : Nat) : Nat := if k ≤ 1 then 1 else Nat.log2 (k - 1) + 2

#guard [0, 1, 2, 3, 4, 5, 8, 9, 180, 4000].map lookupSteps == [1, 1, 2, 3, 3, 4, 4, 5, 9, 13]

theorem lt_lookupSteps (k : Nat) : k < 2 ^ lookupSteps k := by
  unfold lookupSteps
  split
  · omega
  · have h := @Nat.lt_log2_self (k - 1)
    rw [Nat.pow_succ]
    omega

variable {α : Type}

/-- Whether `x` is among the elements `lo`, …, `hi - 1` of a sorted array, in at most so many rounds, each one comparison. -/
def findIn [Ord α] (xs : Array α) (x : α) : Nat → Nat → Nat → Bool
  | 0, _, _ => false
  | n + 1, lo, hi =>
    if lo < hi then
      match xs[(lo + hi) / 2]? with
      | none => false
      | some y => match compare x y with
        | .eq => true
        | .lt => findIn xs x n lo ((lo + hi) / 2)
        | .gt => findIn xs x n ((lo + hi) / 2 + 1) hi
    else false

/-- The elements of a set, sorted. -/
structure Sorted (α : Type) where
  elems : Array α := #[]
  deriving Inhabited

def Sorted.of [Ord α] (xs : List α) : Sorted α := ⟨(xs.mergeSort fun a b => (compare a b).isLE).toArray⟩

/-- Whether `x` is one of them, in at most `rounds` comparisons. -/
def Sorted.has [Ord α] (S : Sorted α) (rounds : Nat) (x : α) : Bool := findIn S.elems x rounds 0 S.elems.size

theorem findIn_iff [Ord α] [Std.TransOrd α] [Std.LawfulEqOrd α] {xs : Array α} {x : α}
    (hs : ∀ (i j : Nat) (a b : α), i < j → xs[i]? = some a → xs[j]? = some b → (compare a b).isLE = true) :
    ∀ (n lo hi : Nat), hi ≤ xs.size → hi < lo + 2 ^ n → (findIn xs x n lo hi = true ↔ ∃ i, lo ≤ i ∧ i < hi ∧ xs[i]? = some x) := by
  intro n
  induction n with
  | zero =>
    intro lo hi _ h
    simp only [Nat.pow_zero] at h
    simp only [findIn, Bool.false_eq_true, false_iff]
    rintro ⟨i, h1, h2, _⟩; omega
  | succ n ih =>
    intro lo hi hsz h
    rw [Nat.pow_succ] at h
    unfold findIn
    split
    · next hlt =>
      have hm : (lo + hi) / 2 < xs.size := by omega
      rw [Array.getElem?_eq_getElem hm]
      dsimp only
      have hy : xs[(lo + hi) / 2]? = some xs[(lo + hi) / 2] := Array.getElem?_eq_getElem hm
      generalize xs[(lo + hi) / 2] = y at hy ⊢
      cases hc : compare x y with
      | eq =>
        have := Std.LawfulEqOrd.eq_of_compare hc
        subst this
        simp only [true_iff]
        exact ⟨_, by omega, by omega, hy⟩
      | lt =>
        dsimp only
        rw [ih lo _ (by omega) (by omega)]
        constructor
        · rintro ⟨i, h1, h2, h3⟩; exact ⟨i, h1, by omega, h3⟩
        · rintro ⟨i, h1, h2, h3⟩
          refine ⟨i, h1, ?_, h3⟩
          apply Classical.byContradiction
          intro hn
          rcases Nat.lt_or_ge ((lo + hi) / 2) i with h4 | h4
          · have h5 := hs _ _ _ _ h4 hy h3
            rw [Std.OrientedOrd.eq_swap (a := y), hc] at h5
            cases h5
          · have : i = (lo + hi) / 2 := by omega
            subst this
            rw [hy] at h3; cases h3
            rw [Std.ReflOrd.compare_self] at hc; cases hc
      | gt =>
        dsimp only
        rw [ih _ hi hsz (by omega)]
        constructor
        · rintro ⟨i, h1, h2, h3⟩; exact ⟨i, by omega, h2, h3⟩
        · rintro ⟨i, h1, h2, h3⟩
          refine ⟨i, ?_, h2, h3⟩
          apply Classical.byContradiction
          intro hn
          rcases Nat.lt_or_ge i ((lo + hi) / 2) with h4 | h4
          · have h5 := hs _ _ _ _ h4 h3 hy
            rw [hc] at h5; cases h5
          · have : i = (lo + hi) / 2 := by omega
            subst this
            rw [hy] at h3; cases h3
            rw [Std.ReflOrd.compare_self] at hc; cases hc
    · simp only [Bool.false_eq_true, false_iff]
      rintro ⟨i, h1, h2, _⟩; omega

/-- **The rounds that are counted are enough**: looking `x` up among at most `k` elements finds it exactly when it is one of them. -/
theorem Sorted.has_iff [Ord α] [Std.TransOrd α] [Std.LawfulEqOrd α] {xs : List α} {k : Nat} (hk : xs.length ≤ k) (x : α) :
    (Sorted.of xs).has (lookupSteps k) x = true ↔ x ∈ xs := by
  have hs : (xs.mergeSort fun a b => (compare a b).isLE).Pairwise fun a b => (compare a b).isLE = true := by
    refine List.pairwise_mergeSort (fun a b c h1 h2 => Std.TransOrd.isLE_trans (α := α) (a := a) (b := b) (c := c) h1 h2) (fun a b => ?_) xs
    rw [Std.OrientedOrd.eq_swap (a := b)]
    cases compare a b <;> rfl
  unfold Sorted.has
  rw [findIn_iff]
  · simp only [Sorted.of, List.getElem?_toArray, List.size_toArray, Nat.zero_le, true_and]
    constructor
    · rintro ⟨i, _, h⟩; exact List.mem_mergeSort.mp (List.mem_of_getElem? h)
    · intro h
      obtain ⟨i, hi, h⟩ := List.getElem_of_mem (List.mem_mergeSort.mpr h)
      exact ⟨i, hi, by rw [List.getElem?_eq_getElem hi, h]⟩
  · intro i j a b hij ha hb
    simp only [Sorted.of, List.getElem?_toArray] at ha hb
    obtain ⟨hi, rfl⟩ := List.getElem?_eq_some_iff.mp ha
    obtain ⟨hj, rfl⟩ := List.getElem?_eq_some_iff.mp hb
    exact List.pairwise_iff_getElem.mp hs i j hi hj hij
  · exact Nat.le_refl _
  · simp only [Sorted.of, List.size_toArray, List.length_mergeSort, Nat.zero_add]
    exact Nat.lt_of_le_of_lt hk (lt_lookupSteps k)

end Haus.Compiled
