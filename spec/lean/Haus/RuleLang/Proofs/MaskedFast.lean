import Haus.RuleLang.Proofs.MaskedSearch
import Haus.RuleLang.Proofs.AmbiguityFast

/-!
# The masked pair search on bit rows (compiled code only)

`Auto.maskedC` keeps the pairs found and the rows taken in hash sets and
recomputes a state's targets for every row it takes: a pattern of 256
positions in nested stars takes 66,000 rows of 256 targets each, 17 million
hash-set lookups per pattern. The compiled code runs `Auto.maskedCF`
instead (`maskedC_eq_fast`, `masked_eq_fast`, `@[csimp]`): the same search,
step for step and in the same order, with

* the pairs found twice over: as one bit row per position (`seenN[x]`,
  bit `y`, a natural number) for the test below, and as a flat table of
  booleans for the bit-by-bit tests; the rows taken as a flat table;
* each state's targets as a list and (when first needed) as a bit row
  (`bitsN`, built 32 bits at a time), each position's `meets` row as
  booleans and as bits (when first needed; two sorted sets meet in one pass,
  `meetsSorted_iff`), computed once per automaton (`mctx`);
* a row `(x, q)` whose `T(q) ∧ meets(x) ∧ ¬seen[x]` is zero (one test on
  bit rows) taken without looking at its bits, and none at all looked at
  once `meets(x) ⊆ seen[x]` (`full[x]`, set after a row of `x` that found
  pairs): the plain search finds nothing there either (`rowFold_id`);
* `twoTags` skipped for a state whose edges cross no tag.

The proof is a simulation (`MRel`): the fast state holds the same work
list and row count, and its bits and tables are the hash sets' entries.
The theorems keep reading `Auto.maskedC`.
-/

namespace Haus.RuleLang
open Haus

namespace Auto

/-! ## Bit rows and flat tables -/

/-- The bit row of a list: bit `x` set for each entry `x`. -/
def bits (l : List Nat) : Nat := l.foldl (fun m x => m ||| 2 ^ x) 0

theorem testBit_foldl_bits : ∀ (l : List Nat) (m y : Nat),
    (l.foldl (fun m x => m ||| 2 ^ x) m).testBit y = (m.testBit y || l.contains y)
  | [], m, y => by simp
  | x :: l, m, y => by
    rw [List.foldl_cons, testBit_foldl_bits l, Nat.testBit_or, Nat.testBit_two_pow, List.contains_cons]
    by_cases h : x = y
    · subst h; simp
    · have : (y == x) = false := by simp [Ne.symm h]
      simp [h, this]

theorem testBit_bits (l : List Nat) (y : Nat) : (bits l).testBit y = l.contains y := by
  simp [bits, testBit_foldl_bits]

theorem getD_modify (a : Array Nat) (i j : Nat) (f : Nat → Nat) (h : j < a.size) :
    (a.modify i f).getD j 0 = if i = j then f (a.getD j 0) else a.getD j 0 := by
  simp only [Array.getD_eq_getD_getElem?, Array.getElem?_modify, Array.getElem?_eq_getElem h, Option.map_some,
    Option.getD_some]
  split <;> simp_all

/-- 32-bit words, low first, as one number. -/
def asm : List Nat → Nat
  | [] => 0
  | w :: ws => 2 ^ 32 * asm ws + w

/-- The 32-bit words of the bit row of `l` (`W` words). -/
def wordsOf (W : Nat) (l : List Nat) : Array Nat :=
  l.foldl (fun a y => a.modify (y / 32) (· ||| 2 ^ (y % 32))) (Array.replicate W 0)

/-- `bits l` for entries below `n`, built a word at a time: no number as long as the row per entry. -/
def bitsN (n : Nat) (l : List Nat) : Nat := asm (wordsOf (n / 32 + 1) l).toList

theorem testBit_asm : ∀ (ws : List Nat), (∀ w ∈ ws, w < 2 ^ 32) →
    ∀ j, (asm ws).testBit j = (ws.getD (j / 32) 0).testBit (j % 32)
  | [], _, j => by simp [asm]
  | w :: ws, hw, j => by
    rw [asm, Nat.testBit_two_pow_mul_add _ (hw w List.mem_cons_self)]
    split
    · next hj =>
      have h1 : j / 32 = 0 := by omega
      have h2 : j % 32 = j := by omega
      simp [h1, h2]
    · next hj =>
      rw [testBit_asm ws (fun w' h => hw w' (List.mem_cons_of_mem _ h))]
      have h1 : j / 32 = (j - 32) / 32 + 1 := by omega
      have h2 : j % 32 = (j - 32) % 32 := by omega
      simp [h1, h2]

theorem foldl_words : ∀ (l : List Nat) (acc : Array Nat),
    (l.foldl (fun a y => a.modify (y / 32) (· ||| 2 ^ (y % 32))) acc).size = acc.size ∧
    ∀ k, k < acc.size → ∀ b,
      ((l.foldl (fun a y => a.modify (y / 32) (· ||| 2 ^ (y % 32))) acc).getD k 0).testBit b =
        ((acc.getD k 0).testBit b || l.any fun y => y / 32 == k && y % 32 == b)
  | [], acc => ⟨rfl, fun _ _ _ => by simp⟩
  | y :: l, acc => by
    obtain ⟨ih1, ih2⟩ := foldl_words l (acc.modify (y / 32) (· ||| 2 ^ (y % 32)))
    simp only [Array.size_modify] at ih1 ih2
    refine ⟨ih1, fun k hk b => ?_⟩
    simp only [List.foldl_cons]
    rw [ih2 k hk b, getD_modify _ _ _ _ hk, List.any_cons]
    apply Bool.eq_iff_iff.mpr
    by_cases h1 : y / 32 = k <;> by_cases h2 : y % 32 = b <;>
      simp [h1, h2, Nat.testBit_or]

theorem foldl_words_lt : ∀ (l : List Nat) (acc : Array Nat), (∀ k, acc.getD k 0 < 2 ^ 32) →
    ∀ k, (l.foldl (fun a y => a.modify (y / 32) (· ||| 2 ^ (y % 32))) acc).getD k 0 < 2 ^ 32
  | [], _, h => h
  | y :: l, acc, h => by
    refine foldl_words_lt l _ fun k => ?_
    by_cases hk : k < acc.size
    · rw [getD_modify _ _ _ _ hk]
      have hk' := h k
      by_cases hik : y / 32 = k
      · simp only [hik, ↓reduceIte]
        exact Nat.or_lt_two_pow hk' (Nat.pow_lt_pow_right (by decide) (Nat.mod_lt _ (by decide)))
      · simp only [hik, ↓reduceIte]; exact hk'
    · have : (acc.modify (y / 32) (· ||| 2 ^ (y % 32))).size ≤ k := by simp; omega
      simp [Array.getD_eq_getD_getElem?, Array.getElem?_eq_none this]

theorem toList_getD (a : Array Nat) (i : Nat) : a.toList.getD i 0 = a.getD i 0 := by
  simp [List.getD_eq_getElem?_getD, Array.getD_eq_getD_getElem?]

theorem testBit_bitsN {n : Nat} {l : List Nat} (hl : ∀ y ∈ l, y < n) (y : Nat) :
    (bitsN n l).testBit y = l.contains y := by
  obtain ⟨hsz, hw⟩ := foldl_words l (Array.replicate (n / 32 + 1) 0)
  have hlt := foldl_words_lt l (Array.replicate (n / 32 + 1) 0) (fun k => by
    simp only [Array.getD_eq_getD_getElem?, Array.getElem?_replicate]; split <;> decide)
  unfold bitsN wordsOf
  rw [testBit_asm]
  · rw [toList_getD]
    simp only [Array.size_replicate] at hw
    by_cases hk : y / 32 < n / 32 + 1
    · rw [hw _ hk]
      apply Bool.eq_iff_iff.mpr
      simp only [Array.getD_eq_getD_getElem?, Array.getElem?_replicate, hk, ↓reduceIte, Option.getD_some,
        Nat.zero_testBit, Bool.false_or, List.any_eq_true, Bool.and_eq_true, beq_iff_eq, List.contains_iff_mem]
      constructor
      · rintro ⟨x, hx, h1, h2⟩
        have : x = y := by omega
        exact this ▸ hx
      · intro h; exact ⟨y, h, rfl, rfl⟩
    · have hsz' : (List.foldl (fun a y => a.modify (y / 32) (· ||| 2 ^ (y % 32))) (Array.replicate (n / 32 + 1) 0)
          l).size ≤ y / 32 := by rw [hsz]; simp; omega
      simp only [Array.getD_eq_getD_getElem?, Array.getElem?_eq_none hsz', Option.getD_none, Nat.zero_testBit]
      symm
      apply Bool.eq_false_iff.mpr
      intro h
      have := hl y (List.contains_iff_mem.mp h)
      omega
  · intro w hw
    obtain ⟨k, hk, rfl⟩ := Array.mem_iff_getElem.mp (Array.mem_toList_iff.mp hw)
    have := hlt k
    simpa [Array.getD_eq_getD_getElem?, Array.getElem?_eq_getElem hk] using this

theorem bitsN_eq {n : Nat} {l : List Nat} (hl : ∀ y ∈ l, y < n) : bitsN n l = bits l :=
  Nat.eq_of_testBit_eq fun y => by rw [testBit_bitsN hl, testBit_bits]

theorem and_ne_zero_iff (a b : Nat) : (a &&& b != 0) = true ↔ ∃ i, a.testBit i = true ∧ b.testBit i = true := by
  constructor
  · intro h
    apply Classical.byContradiction
    intro hn
    have : a &&& b = 0 := Nat.eq_of_testBit_eq fun i => by
      simp only [Nat.testBit_and, Nat.zero_testBit]
      cases ha : a.testBit i <;> cases hb : b.testBit i <;> simp_all
    simp [this] at h
  · rintro ⟨i, ha, hb⟩
    have : (a &&& b).testBit i = true := by simp [ha, hb]
    have hne : a &&& b ≠ 0 := fun h0 => by rw [h0, Nat.zero_testBit] at this; cases this
    simpa using hne

/-- `a &&& s == a`: every bit of `a` is in `s`. -/
theorem and_eq_self {a s : Nat} (h : (a &&& s == a) = true) (i : Nat) (ha : a.testBit i = true) :
    s.testBit i = true := by
  have h' : a &&& s = a := by simpa using h
  have := congrArg (·.testBit i) h'
  simp only [Nat.testBit_and, ha, Bool.true_and] at this
  exact this

theorem getD_setB (a : Array Bool) (i j : Nat) (v : Bool) (h : j < a.size) :
    (a.set! i v).getD j false = if i = j then v else a.getD j false := by
  simp only [Array.set!_eq_setIfInBounds, Array.getD_eq_getD_getElem?, Array.getElem?_setIfInBounds,
    Array.getElem?_eq_getElem h, Option.getD_some]
  split
  · next he => subst he; simp [h]
  · rfl

/-- A flat index `x * n + y`, for `x < m` and `y < n`, is below `m * n`. -/
theorem idx_lt {x y m n : Nat} (hx : x < m) (hy : y < n) : x * n + y < m * n := by
  have := Nat.mul_le_mul_right n (show x + 1 ≤ m by omega)
  rw [Nat.add_mul, Nat.one_mul] at this
  omega

theorem idx_eq_iff {x y x' y' n : Nat} (hy : y < n) (hy' : y' < n) : x * n + y = x' * n + y' ↔ x = x' ∧ y = y' :=
  ⟨index_inj hy hy', fun ⟨h1, h2⟩ => by rw [h1, h2]⟩

/-! ## What is computed once per automaton -/

/-- The inverse of `stateNum`. -/
def unNum : Nat → Option Nat
  | 0 => none
  | i + 1 => some i

theorem unNum_stateNum (s : Option Nat) : unNum (stateNum s) = s := by cases s <;> rfl

/-- One more than the largest target of an edge. -/
def targetBound (A : Auto) : Nat :=
  ((A.first.map (·.1)) ++ (A.follow.toList.flatten.map (·.1))).foldl (fun m x => max m (x + 1)) 0

theorem le_foldl_max : ∀ (l : List Nat) (m : Nat), m ≤ l.foldl (fun m x => max m (x + 1)) m
  | [], _ => Nat.le_refl _
  | x :: l, m => Nat.le_trans (Nat.le_max_left m (x + 1)) (le_foldl_max l _)

theorem lt_foldl_max : ∀ (l : List Nat) (m x : Nat), x ∈ l → x < l.foldl (fun m x => max m (x + 1)) m
  | [], _, _, h => absurd h List.not_mem_nil
  | y :: l, m, x, h => by
    rcases List.mem_cons.mp h with rfl | h
    · exact Nat.lt_of_lt_of_le (Nat.lt_of_lt_of_le (Nat.lt_succ_self x) (Nat.le_max_right m (x + 1)))
        (le_foldl_max l _)
    · exact lt_foldl_max l _ x h

theorem targets_lt (A : Auto) (s : Option Nat) (x : Nat) (h : x ∈ A.targets s) : x < A.targetBound := by
  apply lt_foldl_max
  obtain ⟨t, ht⟩ := mem_targets.mp h
  cases s with
  | none => exact List.mem_append_left _ (List.mem_map.mpr ⟨(x, t), ht, rfl⟩)
  | some p =>
    refine List.mem_append_right _ (List.mem_map.mpr ⟨(x, t), ?_, rfl⟩)
    simp only [out, Array.getD_eq_getD_getElem?] at ht
    by_cases hp : p < A.follow.size
    · rw [Array.getElem?_eq_getElem hp, Option.getD_some] at ht
      exact List.mem_flatten.mpr ⟨_, Array.getElem_mem_toList hp, ht⟩
    · rw [Array.getElem?_eq_none (by omega), Option.getD_none] at ht
      exact absurd ht List.not_mem_nil

/-- The bit row `meets(x)`, over the positions below `n`. -/
def meetRow (A : Auto) (n x : Nat) : Nat := bits ((List.range n).filter (A.meetsAt x))

/-! ### `meets` on sorted sets -/

/-- Every range written low to high, each ending before the next starts. -/
def sortedB : CharSet → Bool
  | [] => true
  | [r] => decide (r.1 ≤ r.2)
  | r :: r' :: s => decide (r.1 ≤ r.2) && decide (r.2 < r'.1) && sortedB (r' :: s)

theorem sortedB_spec : ∀ (s : CharSet), sortedB s = true →
    (∀ r ∈ s, r.1 ≤ r.2) ∧ s.Pairwise (fun r r' => r.2 < r'.1)
  | [], _ => ⟨by simp, .nil⟩
  | [r], h => by
    simp only [sortedB, decide_eq_true_eq] at h
    exact ⟨by simpa using h, .cons (by simp) .nil⟩
  | r :: r' :: s, h => by
    simp only [sortedB, Bool.and_eq_true, decide_eq_true_eq] at h
    obtain ⟨⟨h1, h2⟩, h3⟩ := h
    obtain ⟨ho, hp⟩ := sortedB_spec (r' :: s) h3
    refine ⟨fun x hx => ?_, .cons (fun x hx => ?_) hp⟩
    · rcases List.mem_cons.mp hx with rfl | hx
      · exact h1
      · exact ho x hx
    · rcases List.mem_cons.mp hx with rfl | hx
      · exact h2
      · have := List.rel_of_pairwise_cons hp hx
        have := ho r' List.mem_cons_self
        omega

/-- `CharSet.meets` on sorted sets: one pass over both, dropping the range that ends first. -/
def meetsSorted : CharSet → CharSet → Bool
  | [], _ => false
  | _ :: _, [] => false
  | (a, b) :: s, (c, d) :: t =>
    if b < c then meetsSorted s ((c, d) :: t) else if d < a then meetsSorted ((a, b) :: s) t else true
termination_by s t => s.length + t.length

/-- In a sorted set, every range starts at or after the first. -/
theorem start_le {c d : Nat} {t : CharSet} (ho : ∀ r ∈ (c, d) :: t, r.1 ≤ r.2)
    (hp : ((c, d) :: t).Pairwise (fun r r' => r.2 < r'.1)) : ∀ r ∈ (c, d) :: t, c ≤ r.1 := by
  intro r hr
  rcases List.mem_cons.mp hr with rfl | hr
  · exact Nat.le_refl _
  · have := List.rel_of_pairwise_cons hp hr
    have := ho (c, d) List.mem_cons_self
    simp only at this ⊢
    omega

theorem meetsSorted_iff : ∀ (s t : CharSet), (∀ r ∈ s, r.1 ≤ r.2) → s.Pairwise (fun r r' => r.2 < r'.1) →
    (∀ r ∈ t, r.1 ≤ r.2) → t.Pairwise (fun r r' => r.2 < r'.1) →
    (meetsSorted s t = true ↔ ∃ r ∈ s, ∃ r' ∈ t, r.1 ≤ r'.2 ∧ r'.1 ≤ r.2)
  | [], t, _, _, _, _ => by simp [meetsSorted]
  | _ :: _, [], _, _, _, _ => by simp [meetsSorted]
  | (a, b) :: s, (c, d) :: t, hs1, hs2, ht1, ht2 => by
    rw [meetsSorted]
    split
    · next hbc =>
      rw [meetsSorted_iff s ((c, d) :: t) (fun r h => hs1 r (List.mem_cons_of_mem _ h)) hs2.of_cons ht1 ht2]
      constructor
      · rintro ⟨r, hr, r', hr', h⟩; exact ⟨r, List.mem_cons_of_mem _ hr, r', hr', h⟩
      · rintro ⟨r, hr, r', hr', h1, h2⟩
        rcases List.mem_cons.mp hr with rfl | hr
        · have := start_le ht1 ht2 r' hr'
          simp only at h2; omega
        · exact ⟨r, hr, r', hr', h1, h2⟩
    · next hbc =>
      split
      · next hda =>
        rw [meetsSorted_iff ((a, b) :: s) t hs1 hs2 (fun r h => ht1 r (List.mem_cons_of_mem _ h)) ht2.of_cons]
        constructor
        · rintro ⟨r, hr, r', hr', h⟩; exact ⟨r, hr, r', List.mem_cons_of_mem _ hr', h⟩
        · rintro ⟨r, hr, r', hr', h1, h2⟩
          rcases List.mem_cons.mp hr' with rfl | hr'
          · have := start_le hs1 hs2 r hr
            simp only at h1; omega
          · exact ⟨r, hr, r', hr', h1, h2⟩
      · next hda =>
        exact ⟨fun _ => ⟨(a, b), List.mem_cons_self, (c, d), List.mem_cons_self, by simp only; omega,
          by simp only; omega⟩, fun _ => rfl⟩
termination_by s t => s.length + t.length

/-- `meetsAt`, by `meetsSorted` where both sets are sorted (`srt`, per position). -/
def meetsAtF (A : Auto) (srt : Array Bool) (x y : Nat) : Bool :=
  if srt.getD x false && srt.getD y false then meetsSorted (A.sets.getD x []) (A.sets.getD y [])
  else A.meetsAt x y

theorem meetsAtF_eq (A : Auto) (n x y : Nat) :
    A.meetsAtF (Array.ofFn (n := n) fun i => sortedB (A.sets.getD i [])) x y = A.meetsAt x y := by
  unfold meetsAtF
  split
  · next h =>
    simp only [Bool.and_eq_true, Array.getD_eq_getD_getElem?, Array.getElem?_ofFn] at h
    obtain ⟨h1, h2⟩ := h
    have s1 : sortedB (A.sets.getD x []) = true := by
      by_cases hx : x < n <;> simp_all
    have s2 : sortedB (A.sets.getD y []) = true := by
      by_cases hy : y < n <;> simp_all
    obtain ⟨o1, p1⟩ := sortedB_spec _ s1
    obtain ⟨o2, p2⟩ := sortedB_spec _ s2
    apply Bool.eq_iff_iff.mpr
    rw [meetsSorted_iff _ _ o1 p1 o2 p2, meetsAt, meets_iff]
  · rfl

/-- The rows computed once: targets per state (list, and bits when first needed), and per position
`meets` as booleans and as bits (when first needed). -/
structure MCtx where
  n : Nat
  tl : Array (List Nat)
  tb : Array (Thunk Nat)
  mtr : Array (Thunk (Array Bool))
  mr : Array (Thunk Nat)

def MCtx.tgt (A : Auto) (C : MCtx) (s : Option Nat) : List Nat :=
  if h : stateNum s < C.tl.size then C.tl[stateNum s] else A.targets s

def MCtx.tbits (A : Auto) (C : MCtx) (s : Option Nat) : Nat :=
  (C.tb.getD (stateNum s) (Thunk.mk fun _ => bits (A.targets s))).get

def MCtx.mtrow (A : Auto) (C : MCtx) (x : Nat) : Array Bool :=
  (C.mtr.getD x (Thunk.mk fun _ => Array.ofFn (n := C.n) fun y => A.meetsAt x y)).get

def MCtx.mrow (A : Auto) (C : MCtx) (x : Nat) : Nat :=
  (C.mr.getD x (Thunk.mk fun _ => meetRow A C.n x)).get

/-- Per position, a position with the same set (the first one), found with a hash map. -/
def repOf (A : Auto) (n : Nat) : Array Nat :=
  let m := (List.range n).foldl (fun (m : Std.HashMap CharSet Nat) x => m.insertIfNew (A.sets.getD x []) x) {}
  Array.ofFn (n := n) fun x => m.getD (A.sets.getD x []) x

/-- Rows per position, positions with the same set sharing one (checked, so `repOf` needs no proof). -/
def shareRows {α : Type} (A : Auto) (n : Nat) (rep : Array Nat) (base : Array (Thunk α)) (d : Thunk α) :
    Array (Thunk α) :=
  Array.ofFn (n := n) fun x =>
    let r := rep.getD x x
    if r < n && A.sets.getD r [] == A.sets.getD x [] then base.getD r d else base.getD x d

/-- The `meets` rows as booleans. -/
def mtrOf (A : Auto) (n : Nat) (rep : Array Nat) : Array (Thunk (Array Bool)) :=
  let srt := Array.ofFn (n := n) fun i => sortedB (A.sets.getD i [])
  shareRows A n rep (Array.ofFn (n := n) fun x => Thunk.mk fun _ => Array.ofFn (n := n) fun y => A.meetsAtF srt x y)
    (Thunk.pure #[])

/-- The `meets` rows as bits, from the boolean rows. -/
def mrOf (A : Auto) (n : Nat) (rep : Array Nat) (mtr : Array (Thunk (Array Bool))) : Array (Thunk Nat) :=
  shareRows A n rep (Array.ofFn (n := n) fun x => Thunk.mk fun _ =>
    bitsN n ((List.range n).filter fun y => ((mtr.getD x (Thunk.pure #[])).get).getD y false)) (Thunk.pure 0)

def mctx (A : Auto) : MCtx :=
  let n := A.targetBound
  let tl := Array.ofFn (n := n + 1) fun i => A.targets (unNum i)
  let rep := repOf A n
  let mtr := mtrOf A n rep
  { n, tl, mtr
    tb := tl.map fun l => Thunk.mk fun _ => bitsN n l
    mr := mrOf A n rep mtr }

/-- What the search needs of the rows computed once. -/
structure CtxOk (A : Auto) (C : MCtx) : Prop where
  tgt : ∀ s, C.tgt A s = A.targets s
  tbits : ∀ s y, (C.tbits A s).testBit y = (A.targets s).contains y
  mrow : ∀ x y, y < C.n → (C.mrow A x).testBit y = A.meetsAt x y
  mt : ∀ x y, y < C.n → (C.mtrow A x).getD y false = A.meetsAt x y
  lt : ∀ s x, x ∈ A.targets s → x < C.n

theorem getD_ofFn {α : Type} {n : Nat} (f : Fin n → α) (i : Nat) (h : i < n) (d : α) :
    (Array.ofFn f).getD i d = f ⟨i, h⟩ := by
  simp [Array.getD_eq_getD_getElem?, h]

theorem getD_ge {α : Type} (a : Array α) (i : Nat) (d : α) (h : a.size ≤ i) : a.getD i d = d := by
  simp [Array.getD_eq_getD_getElem?, Array.getElem?_eq_none h]

/-- A shared row is the row of a position with the same set. -/
theorem shareRows_getD {α : Type} (A : Auto) (n : Nat) (rep : Array Nat) (base : Array (Thunk α)) (d a : Thunk α)
    (x : Nat) (hx : x < n) :
    ∃ r, r < n ∧ A.sets.getD r [] = A.sets.getD x [] ∧ (shareRows A n rep base d).getD x a = base.getD r d := by
  unfold shareRows
  rw [getD_ofFn _ _ hx]
  simp only
  split
  · next h =>
    simp only [Bool.and_eq_true, decide_eq_true_eq, beq_iff_eq] at h
    exact ⟨_, h.1, h.2, rfl⟩
  · exact ⟨x, hx, rfl, rfl⟩

theorem meetsAt_congr (A : Auto) {r x : Nat} (y : Nat) (h : A.sets.getD r [] = A.sets.getD x []) :
    A.meetsAt r y = A.meetsAt x y := by
  simp only [meetsAt, h]

theorem mtr_row (A : Auto) (n : Nat) (rep : Array Nat) (x : Nat) (hx : x < n) (a : Thunk (Array Bool))
    (y : Nat) (hy : y < n) : (((mtrOf A n rep).getD x a).get).getD y false = A.meetsAt x y := by
  obtain ⟨r, hr, he, hg⟩ := shareRows_getD A n rep _ _ a x hx
  unfold mtrOf
  simp only at hg ⊢
  rw [hg, getD_ofFn _ _ hr]
  simp only [Thunk.get]
  rw [getD_ofFn _ _ hy, meetsAtF_eq, meetsAt_congr A y he]

theorem mtrow_mctx (A : Auto) (x y : Nat) (hy : y < A.targetBound) :
    ((mctx A).mtrow A x).getD y false = A.meetsAt x y := by
  unfold MCtx.mtrow
  by_cases hx : x < A.targetBound
  · exact mtr_row A _ _ x hx _ y hy
  · have : (mctx A).mtr.size ≤ x := by simp [mctx, mtrOf, shareRows]; omega
    rw [getD_ge _ _ _ this]
    simp only [Thunk.get]
    exact getD_ofFn _ _ hy _

theorem mctx_ok (A : Auto) : CtxOk A (mctx A) := by
  refine ⟨fun s => ?_, fun s y => ?_, fun x y hy => ?_, fun x y hy => mtrow_mctx A x y hy,
    fun s x h => targets_lt A s x h⟩
  · simp [MCtx.tgt, mctx, Array.getElem_ofFn, unNum_stateNum]
  · have : (mctx A).tbits A s = bits (A.targets s) := by
      simp only [MCtx.tbits, mctx, Array.getD_eq_getD_getElem?, Array.getElem?_map, Array.getElem?_ofFn]
      split <;> simp [Thunk.get, unNum_stateNum, bitsN_eq (fun y h => targets_lt A s y h)]
    rw [this, testBit_bits]
  · have hn : (mctx A).n = A.targetBound := rfl
    rw [hn] at hy
    unfold MCtx.mrow
    rw [hn]
    by_cases hx : x < A.targetBound
    · obtain ⟨r, hr, he, hg⟩ := shareRows_getD A A.targetBound (repOf A A.targetBound) _ _
        (Thunk.mk fun _ => meetRow A A.targetBound x) x hx
      show ((mrOf A A.targetBound (repOf A A.targetBound) (mtrOf A A.targetBound (repOf A A.targetBound))).getD x
        _).get.testBit y = _
      unfold mrOf
      rw [hg, getD_ofFn _ _ hr]
      simp only [Thunk.get]
      rw [bitsN_eq (fun y h => List.mem_range.mp (List.mem_filter.mp h).1), testBit_bits]
      apply Bool.eq_iff_iff.mpr
      have := mtr_row A A.targetBound (repOf A A.targetBound) r hr (Thunk.pure #[]) y hy
      simp only [Thunk.get] at this
      simp only [List.contains_iff_mem, List.mem_filter, List.mem_range, this, meetsAt_congr A y he]
      exact ⟨fun h => h.2, fun h => ⟨hy, h⟩⟩
    · have : (mctx A).mr.size ≤ x := by simp [mctx, mrOf, shareRows]; omega
      rw [getD_ge _ _ _ this]
      simp only [Thunk.get, meetRow, testBit_bits]
      apply Bool.eq_iff_iff.mpr
      simp only [List.contains_iff_mem, List.mem_filter, List.mem_range]
      exact ⟨fun h => h.2, fun h => ⟨hy, h⟩⟩

/-! ## The search on bit rows -/

/-- The search's state: the pairs found (bit rows and a flat table), the rows taken (a flat table), the
positions all of whose pairs are found, the work list, the row operations so far. -/
structure MStateF where
  seenN : Array Nat
  seenF : Array Bool
  taken : Array Bool
  full : Array Bool
  work : List (Option Nat × Option Nat)
  rows : Nat

def rowStepF (A : Auto) (C : MCtx) (x : Nat) (st : MStateF) (y : Nat) : MStateF :=
  if (C.mtrow A x).getD y false && !st.seenF.getD (x * C.n + y) false then
    { st with seenN := (st.seenN.modify x (· ||| 2 ^ y)).modify y (· ||| 2 ^ x)
              seenF := (st.seenF.set! (x * C.n + y) true).set! (y * C.n + x) true
              work := (some x, some y) :: st.work }
  else st

/-- The bits of the row `(x, q)`: none looked at when `meets(x) ⊆ seen[x]` or `T(q) ∧ meets(x) ∧ ¬seen[x] = 0`. -/
def rowF (A : Auto) (C : MCtx) (q : Option Nat) (st : MStateF) (x : Nat) : MStateF :=
  if st.full.getD x false then st
  else if (C.tbits A q &&& C.mrow A x &&& st.seenN.getD x 0 == C.tbits A q &&& C.mrow A x) then st
  else
    let st := (C.tgt A q).foldl (A.rowStepF C x) st
    { st with full := st.full.set! x (C.mrow A x &&& st.seenN.getD x 0 == C.mrow A x) }

def takeRowF (A : Auto) (C : MCtx) (q : Option Nat) (st : MStateF) (x : Nat) : MStateF :=
  if st.taken.getD (stateNum q * C.n + x) false then st
  else
    let st := A.rowF C q st x
    { st with taken := st.taken.set! (stateNum q * C.n + x) true, rows := st.rows + 1 }

/-- `twoTags`, skipped when no edge out of `s` crosses a tag. -/
def twoTagsQ (A : Auto) (s : Option Nat) : Bool :=
  if (A.out s).all (·.2.isEmpty) then false else A.twoTags s

def stopsAtF (A : Auto) (C : MCtx) (p q : Option Nat) : Bool :=
  (p != q && (C.tbits A p &&& C.tbits A q != 0)) || A.endsTwo p q (p != q) || (p == q && A.twoTagsQ p)

def maskedGoF (A : Auto) (C : MCtx) : Nat → MStateF → Bool × Nat
  | 0, st => (true, st.rows)
  | _ + 1, ⟨_, _, _, _, [], rows⟩ => (false, rows)
  | fuel + 1, ⟨seenN, seenF, taken, full, (p, q) :: work, rows⟩ =>
    let rows := rows + (if p != q then 2 else 1)
    if A.stopsAtF C p q then (true, rows)
    else A.maskedGoF C fuel ((C.tgt A p).foldl (A.takeRowF C q) ⟨seenN, seenF, taken, full, work, rows⟩)

/-- `maskedC` on bit rows. -/
def maskedCF (A : Auto) : Bool × Nat :=
  let C := mctx A
  A.maskedGoF C ((A.size + 1) * (A.size + 1) + 2)
    ⟨Array.replicate C.n 0, Array.replicate (C.n * C.n) false, Array.replicate ((C.n + 1) * C.n) false,
     Array.replicate C.n false, [(none, none)], 0⟩

def maskedF (A : Auto) : Bool := A.maskedCF.1

/-! ## The simulation -/

theorem twoTagsQ_eq (A : Auto) (s : Option Nat) : A.twoTagsQ s = A.twoTags s := by
  unfold twoTagsQ
  split
  · next h =>
    symm
    apply Bool.eq_false_iff.mpr
    intro ht
    obtain ⟨x, t, t', h1, h2, hne⟩ := (twoTags_iff A s).mp ht
    simp only [List.all_eq_true] at h
    have e1 := List.isEmpty_iff.mp (h _ h1)
    have e2 := List.isEmpty_iff.mp (h _ h2)
    exact hne (by simp_all)
  · rfl

theorem stopsAtF_eq {A : Auto} {C : MCtx} (hC : CtxOk A C) (p q : Option Nat) :
    A.stopsAtF C p q = A.stopsAt p q := by
  have hs : (C.tbits A p &&& C.tbits A q != 0) = A.shareTarget p q := by
    apply Bool.eq_iff_iff.mpr
    rw [and_ne_zero_iff, shareTarget_iff]
    simp only [hC.tbits, List.contains_iff_mem]
  simp only [stopsAtF, stopsAt, hs, twoTagsQ_eq]

/-- The fast state holds the plain state's work list and rows, and its bits and tables are the plain state's entries. -/
structure MRel (A : Auto) (C : MCtx) (st : MState) (fs : MStateF) : Prop where
  work : fs.work = st.work
  rows : fs.rows = st.rows
  seenNSize : fs.seenN.size = C.n
  seenFSize : fs.seenF.size = C.n * C.n
  takenSize : fs.taken.size = (C.n + 1) * C.n
  fullSize : fs.full.size = C.n
  seenN : ∀ x, x < C.n → ∀ y, (fs.seenN.getD x 0).testBit y = st.seen.contains (x, y)
  seenF : ∀ x y, x < C.n → y < C.n → fs.seenF.getD (x * C.n + y) false = st.seen.contains (x, y)
  taken : ∀ s x, s < C.n + 1 → x < C.n → fs.taken.getD (s * C.n + x) false = st.taken.contains (s, x)
  full : ∀ x, x < C.n → fs.full.getD x false = true →
    ∀ y, y < C.n → A.meetsAt x y = true → st.seen.contains (x, y) = true
  valid : ∀ z ∈ st.work, stateNum z.1 < C.n + 1 ∧ stateNum z.2 < C.n + 1

theorem rowStep_sim {A : Auto} {C : MCtx} (hC : CtxOk A C) {x y : Nat} (hx : x < C.n) (hy : y < C.n)
    {st : MState} {fs : MStateF} (h : MRel A C st fs) : MRel A C (A.rowStep x st y) (A.rowStepF C x fs y) := by
  unfold rowStep rowStepF
  rw [hC.mt x y hy, h.seenF x y hx hy]
  by_cases hc : (A.meetsAt x y && !st.seen.contains (x, y)) = true
  · simp only [hc, ↓reduceIte]
    have hs1 : (fs.seenN.modify x (· ||| 2 ^ y)).size = C.n := by simp [h.seenNSize]
    have hf1 : (fs.seenF.set! (x * C.n + y) true).size = C.n * C.n := by simp [h.seenFSize]
    have mono : ∀ a b, st.seen.contains (a, b) = true →
        ((st.seen.insert (x, y)).insert (y, x)).contains (a, b) = true := by
      intro a b hab; rw [contains_insert2]; simp [hab]
    refine ⟨by simp [h.work], h.rows, by simp [h.seenNSize], by simp [h.seenFSize], h.takenSize, h.fullSize,
      fun x' hx' y' => ?_, fun x' y' hx' hy' => ?_, h.taken,
      fun x' hx' hfull y' hy' hm => mono _ _ (h.full x' hx' hfull y' hy' hm), fun z hz => ?_⟩
    · show (((fs.seenN.modify x (· ||| 2 ^ y)).modify y (· ||| 2 ^ x)).getD x' 0).testBit y' =
        ((st.seen.insert (x, y)).insert (y, x)).contains (x', y')
      rw [getD_modify _ _ _ _ (by rw [hs1]; exact hx'), getD_modify _ _ _ _ (by rw [h.seenNSize]; exact hx'),
        contains_insert2, ← h.seenN x' hx' y']
      by_cases h1 : y = x' <;> by_cases h2 : x = x' <;>
        simp [h1, h2, Nat.testBit_or, Nat.testBit_two_pow, Prod.mk.injEq] <;> grind
    · show ((fs.seenF.set! (x * C.n + y) true).set! (y * C.n + x) true).getD (x' * C.n + y') false =
        ((st.seen.insert (x, y)).insert (y, x)).contains (x', y')
      have hi : x' * C.n + y' < C.n * C.n := idx_lt hx' hy'
      rw [getD_setB _ _ _ _ (by rw [hf1]; exact hi), getD_setB _ _ _ _ (by rw [h.seenFSize]; exact hi),
        contains_insert2, ← h.seenF x' y' hx' hy']
      simp only [idx_eq_iff hx hy', idx_eq_iff hy hy']
      by_cases h1 : y = x' <;> by_cases h2 : x = y' <;> by_cases h3 : x = x' <;> by_cases h4 : y = y' <;>
        simp [h1, h2, h3, h4, Prod.mk.injEq] <;> grind
    · rcases List.mem_cons.mp hz with rfl | hz
      · simp [stateNum]; omega
      · exact h.valid z hz
  · have hc' : (A.meetsAt x y && !st.seen.contains (x, y)) = false := by simpa using hc
    simp only [hc', Bool.false_eq_true, ↓reduceIte]; exact h

theorem rowFold_sim {A : Auto} {C : MCtx} (hC : CtxOk A C) {x : Nat} (hx : x < C.n) :
    ∀ (ys : List Nat) (st : MState) (fs : MStateF), (∀ y ∈ ys, y < C.n) → MRel A C st fs →
      MRel A C (ys.foldl (A.rowStep x) st) (ys.foldl (A.rowStepF C x) fs)
  | [], _, _, _, h => h
  | y :: ys, _, _, hys, h =>
    rowFold_sim hC hx ys _ _ (fun y' h' => hys y' (List.mem_cons_of_mem _ h'))
      (rowStep_sim hC hx (hys y List.mem_cons_self) h)

theorem rowFold_id (A : Auto) (x : Nat) (st : MState) : ∀ (ys : List Nat),
    (∀ y ∈ ys, (A.meetsAt x y && !st.seen.contains (x, y)) = false) → ys.foldl (A.rowStep x) st = st
  | [], _ => rfl
  | y :: ys, h => by
    have : A.rowStep x st y = st := by
      unfold rowStep; simp [h y List.mem_cons_self]
    simp only [List.foldl_cons, this]
    exact rowFold_id A x st ys (fun y' h' => h y' (List.mem_cons_of_mem _ h'))

/-- The row `(x, q)`'s pairs, in both states. -/
theorem rowF_sim {A : Auto} {C : MCtx} (hC : CtxOk A C) {q : Option Nat} {x : Nat} (hx : x < C.n)
    {st : MState} {fs : MStateF} (h : MRel A C st fs) :
    MRel A C ((A.targets q).foldl (A.rowStep x) st) (A.rowF C q fs x) := by
  unfold rowF
  by_cases hfull : fs.full.getD x false = true
  · simp only [hfull, ↓reduceIte]
    rw [rowFold_id A x st (A.targets q) ?_]
    · exact h
    · intro y hy
      apply Bool.eq_false_iff.mpr
      intro hc
      simp only [Bool.and_eq_true, Bool.not_eq_eq_eq_not, Bool.not_true] at hc
      rw [h.full x hx hfull y (hC.lt q y hy) hc.1] at hc
      cases hc.2
  · have hfull' : fs.full.getD x false = false := by simpa using hfull
    simp only [hfull', Bool.false_eq_true, ↓reduceIte]
    split
    · next hz =>
      rw [rowFold_id A x st (A.targets q) ?_]
      · exact h
      · intro y hy
        apply Bool.eq_false_iff.mpr
        intro hc
        simp only [Bool.and_eq_true, Bool.not_eq_eq_eq_not, Bool.not_true] at hc
        have hyn : y < C.n := hC.lt q y hy
        have hb : (C.tbits A q &&& C.mrow A x).testBit y = true := by
          simp only [Nat.testBit_and, hC.tbits, hC.mrow x y hyn, List.contains_iff_mem.mpr hy, hc.1,
            Bool.and_self]
        have := and_eq_self hz y hb
        rw [h.seenN x hx y, hc.2] at this
        cases this
    · rw [hC.tgt]
      have hf := rowFold_sim hC hx _ _ _ (fun y hy => hC.lt q y hy) h
      generalize (A.targets q).foldl (A.rowStep x) st = st' at hf
      generalize (A.targets q).foldl (A.rowStepF C x) fs = fs' at hf
      refine ⟨hf.work, hf.rows, hf.seenNSize, hf.seenFSize, hf.takenSize, by simp [hf.fullSize], hf.seenN,
        hf.seenF, hf.taken, fun x' hx' hfx y hy hm => ?_, hf.valid⟩
      change (fs'.full.set! x _).getD x' false = true at hfx
      rw [getD_setB _ _ _ _ (by rw [hf.fullSize]; exact hx')] at hfx
      split at hfx
      · next he =>
        subst he
        have hb : (C.mrow A x).testBit y = true := by rw [hC.mrow x y hy, hm]
        have := and_eq_self hfx y hb
        rwa [hf.seenN x hx y] at this
      · exact hf.full x' hx' hfx y hy hm

/-- Marking the row `(x, q)` taken and counting it, in both states. -/
theorem takeRow_finish {A : Auto} {C : MCtx} {q : Option Nat} {x : Nat} (hx : x < C.n) {st : MState} {fs : MStateF} (h : MRel A C st fs) :
    MRel A C { st with taken := st.taken.insert (stateNum q, x), rows := st.rows + 1 }
      { fs with taken := fs.taken.set! (stateNum q * C.n + x) true, rows := fs.rows + 1 } := by
  refine ⟨h.work, by simp [h.rows], h.seenNSize, h.seenFSize, by simp [h.takenSize], h.fullSize, h.seenN,
    h.seenF, fun s x' hs hx' => ?_, h.full, h.valid⟩
  show (fs.taken.set! (stateNum q * C.n + x) true).getD (s * C.n + x') false =
    (st.taken.insert (stateNum q, x)).contains (s, x')
  have hi : s * C.n + x' < (C.n + 1) * C.n := idx_lt hs hx'
  rw [getD_setB _ _ _ _ (by rw [h.takenSize]; exact hi), Std.HashSet.contains_insert, ← h.taken s x' hs hx']
  simp only [idx_eq_iff hx hx']
  by_cases h1 : stateNum q = s <;> by_cases h2 : x = x' <;> simp [h1, h2, Prod.mk.injEq]

theorem takeRow_sim {A : Auto} {C : MCtx} (hC : CtxOk A C) {q : Option Nat} {x : Nat} (hx : x < C.n)
    (hq : stateNum q < C.n + 1) {st : MState} {fs : MStateF} (h : MRel A C st fs) :
    MRel A C (A.takeRow q st x) (A.takeRowF C q fs x) := by
  unfold takeRow takeRowF
  rw [h.taken _ _ hq hx]
  by_cases ht : st.taken.contains (stateNum q, x) = true
  · simp only [ht, ↓reduceIte]; exact h
  · have ht' : st.taken.contains (stateNum q, x) = false := by simpa using ht
    simp only [ht', Bool.false_eq_true, ↓reduceIte]
    exact takeRow_finish hx (rowF_sim hC hx h)

theorem takeRows_sim {A : Auto} {C : MCtx} (hC : CtxOk A C) {q : Option Nat} (hq : stateNum q < C.n + 1) :
    ∀ (xs : List Nat) (st : MState) (fs : MStateF), (∀ x ∈ xs, x < C.n) → MRel A C st fs →
      MRel A C (xs.foldl (A.takeRow q) st) (xs.foldl (A.takeRowF C q) fs)
  | [], _, _, _, h => h
  | x :: xs, _, _, hxs, h =>
    takeRows_sim hC hq xs _ _ (fun y h' => hxs y (List.mem_cons_of_mem _ h'))
      (takeRow_sim hC (hxs x List.mem_cons_self) hq h)

theorem maskedGo_sim {A : Auto} {C : MCtx} (hC : CtxOk A C) :
    ∀ (fuel : Nat) (st : MState) (fs : MStateF), MRel A C st fs → A.maskedGo fuel st = A.maskedGoF C fuel fs
  | 0, st, fs, h => by simp only [maskedGo, maskedGoF, h.rows]
  | fuel + 1, ⟨seen, taken, [], rows⟩, ⟨seenN, seenF, taken', full, work', rows'⟩, h => by
    have hw : work' = [] := h.work
    have hr : rows' = rows := h.rows
    subst hw hr
    rfl
  | fuel + 1, ⟨seen, taken, (p, q) :: work, rows⟩, ⟨seenN, seenF, taken', full, work', rows'⟩, h => by
    have hw : work' = (p, q) :: work := h.work
    have hr : rows' = rows := h.rows
    subst hw hr
    simp only [maskedGo, maskedGoF, stopsAtF_eq hC]
    split
    · rfl
    · apply maskedGo_sim hC fuel
      have hv := h.valid _ List.mem_cons_self
      rw [hC.tgt]
      exact takeRows_sim hC hv.2 _ _ _ (fun x hx => hC.lt p x hx) ⟨rfl, rfl, h.seenNSize, h.seenFSize,
        h.takenSize, h.fullSize, h.seenN, h.seenF, h.taken, h.full,
        fun z hz => h.valid z (List.mem_cons_of_mem _ hz)⟩

@[csimp] theorem maskedC_eq_fast : @maskedC = @maskedCF := by
  funext A
  unfold maskedC maskedCF
  apply maskedGo_sim (mctx_ok A)
  refine ⟨rfl, rfl, by simp, by simp, by simp, by simp, fun x hx y => ?_, fun x y hx hy => ?_,
    fun s x hs hx => ?_, fun x hx hf => ?_, fun z hz => ?_⟩
  · simp [Array.getD_eq_getD_getElem?, hx]
  · simp [Array.getD_eq_getD_getElem?, idx_lt hx hy]
  · simp [Array.getD_eq_getD_getElem?, idx_lt hs hx]
  · simp [Array.getD_eq_getD_getElem?, hx] at hf
  · simp only [List.mem_singleton] at hz; subst hz; simp [stateNum]

@[csimp] theorem masked_eq_fast : @masked = @maskedF := by
  funext A
  simp only [masked, maskedF, maskedC_eq_fast]

end Auto

/-! ## The check loading runs, on a given automaton -/

/-- `Core.ambiguityCheck` with the pattern's automaton given (built once, for the check and the match). -/
def Core.ambiguityCheckOn (e : Core) (A : Auto) : Bool :=
  if e.starsUntaggedB && e.setsOkB then A.masked else A.ambiguous

theorem ambiguityCheckOn_auto (e : Core) : e.ambiguityCheckOn e.auto = e.ambiguityCheck := rfl

end Haus.RuleLang
