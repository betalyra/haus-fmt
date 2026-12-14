import Haus.RuleLang.Proofs.EmptyReadings
import Std.Data.HashSet

/-!
# The masked pair search (rules.md §9.6, D11)

`Auto.ambiguous` (`Auto.search`) is the specification of the ambiguity
check: a search over pair states `(p, q, d)`, stepping over every pair of
edges out of `p` and `q`. Done that way the check takes `Θ(P⁴)` work on
some unambiguous patterns (the D2 revision proposal's grid and tries
families). The method §9.6 requires instead works on **rows**: per state
`s` the row `T(s)` of the targets of its edges, per position `x` the row
`meets(x)` of the positions whose sets meet `x`'s. It searches unordered
pairs of states, without the flag `d`, and

* for a reached pair `(p, q)`, runs `x` over `T(p) ∧ ¬taken[q]` and takes
  the row `(x, q)`, `T(q) ∧ meets(x) ∧ ¬seen[x]`, whose every bit `y` is a
  new pair `(x, y)`; then marks `taken[q][x]`. The pairs found from `(p, q)`
  through `x` are `{(x, y) : y ∈ T(q), meets(x, y)}`, whatever `p` is, so a
  row taken once is never needed again;
* stops (ambiguous) at a reached pair `(p, q)` when (`stopsAt`)
  - `p ≠ q` and `T(p) ∧ T(q) ≠ 0`: two different paths meet in one step
    (with rows taken once, the pair `(x, x)` this would reach may come from
    a row taken earlier at `(q, q)`, which doesn't say the paths differed);
  - `p ≠ q` and both are final, or `p = q` with two different final tag
    sequences (`endsTwo p q (p ≠ q)`);
  - `p = q` and two edges out of `p` lead to one target with different tag
    sequences (`twoTags`).

`maskedC` is that search, counting **row operations**: per reached pair the
test `T(p) ∧ T(q)` (when `p ≠ q`) and the row `T(p) ∧ ¬taken[q]`, and one
per row `(x, q)` taken.

The theorems:

* `maskedGo_iff`: the search answers whether some pair reachable in the
  graph of rows (`MReach`) stops;
* `mreach_stops_iff`: on an automaton whose edges stay in range, whose
  `pairStep` steps on shared characters, and whose every position has a
  character and a path to the end, that happens exactly when some pair
  state of the plain search can end two ways;
* `masked_eq_ambiguous`: hence **the masked search answers as `ambiguous`**;
  `auto_masked_eq` for the automaton of every pattern loading builds whose
  sets have characters;
* `maskedC_le`: it does at most `2 + 2 · P · (P + 1) ≤ 2 (P + 1)²` row
  operations.
-/

namespace Haus.RuleLang
open Haus

namespace Auto

/-! ## The search -/

/-- The row `T(s)`: the targets of the edges out of `s`. -/
def targets (A : Auto) (s : Option Nat) : List Nat := (A.out s).map (·.1)

/-- The bit `y` of the row `meets(x)`: whether the sets of positions `x` and `y` meet. -/
def meetsAt (A : Auto) (x y : Nat) : Bool := (A.sets.getD x []).meets (A.sets.getD y [])

/-- Two edges out of `s` lead to one target with different tag sequences. -/
def twoTags (A : Auto) (s : Option Nat) : Bool :=
  (A.out s).any fun e => (A.out s).any fun e' => e.1 == e'.1 && e.2 != e'.2

/-- `T(p) ∧ T(q) ≠ 0`. -/
def shareTarget (A : Auto) (p q : Option Nat) : Bool := (A.targets p).any fun x => (A.targets q).contains x

/-- `shareTarget` with `T(q)` in a hash set: linear in the two rows, not their product. -/
def shareTargetFast (A : Auto) (p q : Option Nat) : Bool :=
  let row := Std.HashSet.ofList (A.targets q)
  (A.targets p).any fun x => row.contains x

@[csimp] theorem shareTarget_eq_fast : @shareTarget = @shareTargetFast := by
  funext A p q
  simp only [shareTarget, shareTargetFast, Std.HashSet.contains_ofList]

/-- The stops at a reached pair. -/
def stopsAt (A : Auto) (p q : Option Nat) : Bool :=
  (p != q && A.shareTarget p q) || A.endsTwo p q (p != q) || (p == q && A.twoTags p)

/-- The search's state: the pairs of positions found (both orders), the rows taken, the work list, the row operations so far. -/
structure MState where
  /-- `(x, y)` and `(y, x)`: the pair of positions `x`, `y` is found. -/
  seen : Std.HashSet (Nat × Nat)
  /-- `(stateNum q, x)`: the row `(x, q)` is taken. -/
  taken : Std.HashSet (Nat × Nat)
  work : List (Option Nat × Option Nat)
  rows : Nat

/-- One bit `y` of the row `(x, q)`: a new pair `(x, y)` when the sets meet and the pair isn't found yet. -/
def rowStep (A : Auto) (x : Nat) (st : MState) (y : Nat) : MState :=
  if A.meetsAt x y && !st.seen.contains (x, y) then
    { st with seen := (st.seen.insert (x, y)).insert (y, x), work := (some x, some y) :: st.work }
  else st

/-- One bit `x` of `T(p) ∧ ¬taken[q]`: the row `(x, q)`, taken once. -/
def takeRow (A : Auto) (q : Option Nat) (st : MState) (x : Nat) : MState :=
  if st.taken.contains (stateNum q, x) then st
  else
    let st := (A.targets q).foldl (A.rowStep x) st
    { st with taken := st.taken.insert (stateNum q, x), rows := st.rows + 1 }

/-- The search from a state; the answer and the row operations. -/
def maskedGo (A : Auto) : Nat → MState → Bool × Nat
  | 0, st => (true, st.rows) -- never reached: the fuel is the number of pairs
  | _ + 1, ⟨_, _, [], rows⟩ => (false, rows)
  | fuel + 1, ⟨seen, taken, (p, q) :: work, rows⟩ =>
    let rows := rows + (if p != q then 2 else 1)
    if A.stopsAt p q then (true, rows)
    else A.maskedGo fuel ((A.targets p).foldl (A.takeRow q) ⟨seen, taken, work, rows⟩)

/-- **The masked pair search**, with its row operations. -/
def maskedC (A : Auto) : Bool × Nat :=
  A.maskedGo ((A.size + 1) * (A.size + 1) + 2) ⟨{}, {}, [(none, none)], 0⟩

def masked (A : Auto) : Bool := A.maskedC.1

/-! ## The pairs the rows reach -/

/-- The pairs of states the search over rows reaches: the start, and from `(p, q)` every `(x, y)` with `x ∈ T(p)`, `y ∈ T(q)` whose sets meet. -/
inductive MReach (A : Auto) : Option Nat → Option Nat → Prop
  | init : MReach A none none
  | next {p q : Option Nat} {x y : Nat} : MReach A p q → x ∈ A.targets p → y ∈ A.targets q →
      A.meetsAt x y = true → MReach A (some x) (some y)

theorem mem_targets {A : Auto} {s : Option Nat} {x : Nat} : x ∈ A.targets s ↔ ∃ t, (x, t) ∈ A.out s := by
  simp [targets]

theorem meetsAt_comm (A : Auto) (x y : Nat) : A.meetsAt x y = A.meetsAt y x := by
  apply Bool.eq_iff_iff.mpr
  simp only [meetsAt, meets_iff]
  constructor <;> rintro ⟨r, hr, r', hr', h1, h2⟩ <;> exact ⟨r', hr', r, hr, h2, h1⟩

theorem MReach.symm {A : Auto} {p q : Option Nat} (h : A.MReach p q) : A.MReach q p := by
  induction h with
  | init => exact .init
  | next _ hx hy hm ih => exact .next ih hy hx (by rw [meetsAt_comm]; exact hm)

theorem endsTwo_comm (A : Auto) (p q : Option Nat) (d : Bool) : A.endsTwo p q d = A.endsTwo q p d := by
  apply Bool.eq_iff_iff.mpr
  rw [endsTwo_iff, endsTwo_iff]
  constructor <;> rintro ⟨t, ht, t', ht', h⟩ <;> exact ⟨t', ht', t, ht, by
    cases d <;> simp_all [bne_comm]⟩

theorem endsTwo_mono (A : Auto) (p q : Option Nat) (d : Bool) (h : A.endsTwo p q false = true) :
    A.endsTwo p q d = true := by
  rw [endsTwo_iff] at h ⊢
  obtain ⟨t, ht, t', ht', h⟩ := h
  exact ⟨t, ht, t', ht', by simp_all⟩

theorem shareTarget_iff (A : Auto) (p q : Option Nat) :
    A.shareTarget p q = true ↔ ∃ x, x ∈ A.targets p ∧ x ∈ A.targets q := by
  simp [shareTarget, List.any_eq_true]

theorem twoTags_iff (A : Auto) (s : Option Nat) :
    A.twoTags s = true ↔ ∃ x t t', (x, t) ∈ A.out s ∧ (x, t') ∈ A.out s ∧ t ≠ t' := by
  simp only [twoTags, List.any_eq_true, Bool.and_eq_true, beq_iff_eq, bne_iff_ne, ne_eq, Prod.exists]
  constructor
  · rintro ⟨x, t, h, y, t', h', rfl, hne⟩; exact ⟨x, t, t', h, h', hne⟩
  · rintro ⟨x, t, t', h, h', hne⟩; exact ⟨x, t, h, x, t', h', rfl, hne⟩

theorem stopsAt_comm (A : Auto) (p q : Option Nat) : A.stopsAt p q = A.stopsAt q p := by
  by_cases hpq : p = q
  · subst hpq; rfl
  · have h1 : (p != q) = true := by simpa using hpq
    have h2 : (q != p) = true := by simpa using Ne.symm hpq
    have h3 : (p == q) = false := by simpa using hpq
    have h4 : (q == p) = false := by simpa using Ne.symm hpq
    have hs : A.shareTarget p q = A.shareTarget q p := by
      apply Bool.eq_iff_iff.mpr
      rw [shareTarget_iff, shareTarget_iff]
      constructor <;> rintro ⟨x, h, h'⟩ <;> exact ⟨x, h', h⟩
    simp only [stopsAt, h1, h2, h3, h4, hs, endsTwo_comm A p q, Bool.false_and]

/-! ## Rows against pair states -/

/-- A pair state whose two states differ has the flag up: the two paths differ. -/
theorem reach_flag {A : Auto} {x : PState} (h : A.Reach x) : x.1 ≠ x.2.1 → x.2.2 = true := by
  induction h with
  | init => intro h; exact absurd rfl h
  | @next p q d x hr hx _ =>
    obtain ⟨⟨p', t⟩, _, ⟨q', t'⟩, _, rfl⟩ := mem_pairStep hx
    intro hne
    rcases pairOf_cases d p' q' t t' with h | ⟨hd, h⟩
    · rw [h] at hne ⊢
      have : p' ≠ q' := fun e => hne (by rw [e])
      simp [this]
    · rw [h]

/-- What the hypotheses of the main theorem give: `pairStep` from an edge pair whose targets meet. -/
theorem step_of_meets {A : Auto} (hsteps : A.StepsOnChars)
    (hmeets : ∀ x y, A.meetsAt x y = true ↔ ∃ c, A.edges.ok x c ∧ A.edges.ok y c)
    {p q : Option Nat} (d : Bool) {x y : Nat} {t t' : List Nat} (hx : (x, t) ∈ A.out p) (hy : (y, t') ∈ A.out q)
    (hm : A.meetsAt x y = true) : pairOf d (x, t) (y, t') ∈ A.pairStep p q d :=
  (hsteps p q d _).mpr ⟨(x, t), hx, (y, t'), hy, (hmeets x y).mp hm, rfl⟩

/-- Every pair the rows reach is a pair state of the plain search, in one order or the other. -/
theorem mreach_reach {A : Auto} (hsteps : A.StepsOnChars)
    (hmeets : ∀ x y, A.meetsAt x y = true ↔ ∃ c, A.edges.ok x c ∧ A.edges.ok y c)
    {p q : Option Nat} (h : A.MReach p q) : ∃ d, A.Reach (p, q, d) ∨ A.Reach (q, p, d) := by
  induction h with
  | init => exact ⟨false, .inl .init⟩
  | @next p q x y _ hx hy hm ih =>
    obtain ⟨t, hx⟩ := mem_targets.mp hx
    obtain ⟨t', hy⟩ := mem_targets.mp hy
    obtain ⟨d, hr | hr⟩ := ih
    · have hs := step_of_meets hsteps hmeets d hx hy hm
      rcases pairOf_cases d x y t t' with he | ⟨_, he⟩
      · rw [he] at hs; exact ⟨_, .inl (.next hr hs)⟩
      · rw [he] at hs; exact ⟨_, .inr (.next hr hs)⟩
    · have hs := step_of_meets hsteps hmeets d hy hx (by rw [meetsAt_comm]; exact hm)
      rcases pairOf_cases d y x t' t with he | ⟨_, he⟩
      · rw [he] at hs; exact ⟨_, .inr (.next hr hs)⟩
      · rw [he] at hs; exact ⟨_, .inl (.next hr hs)⟩

/-- Every pair state of the plain search is a pair the rows reach. -/
theorem reach_mreach {A : Auto} (hsteps : A.StepsOnChars)
    (hmeets : ∀ x y, A.meetsAt x y = true ↔ ∃ c, A.edges.ok x c ∧ A.edges.ok y c)
    {z : PState} (h : A.Reach z) : A.MReach z.1 z.2.1 := by
  induction h with
  | init => exact .init
  | @next p q d z _ hz ih =>
    obtain ⟨⟨x, t⟩, hx, ⟨y, t'⟩, hy, hc, rfl⟩ := (hsteps p q d z).mp hz
    have hm := (hmeets x y).mpr hc
    have hn : A.MReach (some x) (some y) :=
      .next ih (mem_targets.mpr ⟨t, hx⟩) (mem_targets.mpr ⟨t', hy⟩) hm
    rcases pairOf_cases d x y t t' with he | ⟨_, he⟩
    · rw [he]; exact hn
    · rw [he]; exact hn.symm

/-- Two paths in one state, having differed, end two ways if the state has a path to the end. -/
theorem reach_diag_live {A : Auto} (hsteps : A.StepsOnChars) :
    ∀ {s : Option Nat} {u : List Ev}, Path A.edges s u → A.Reach (s, s, true) →
      ∃ z, A.Reach z ∧ A.endsTwo z.1 z.2.1 z.2.2 = true := by
  intro s u hp
  induction hp with
  | @fin s t hf => intro hr; exact ⟨_, hr, (endsTwo_iff A s s true).mpr ⟨t, hf, t, hf, rfl⟩⟩
  | @step s q t c u ho hk _ ih =>
    intro hr
    have hs := (hsteps s s true _).mpr ⟨(q, t), ho, (q, t), ho, ⟨c, hk, hk⟩, rfl⟩
    have : pairOf true (q, t) (q, t) = (some q, some q, true) := by simp [pairOf]
    rw [this] at hs
    exact ih (.next hr hs)

/-- Two edges to one target, out of a pair state whose paths then differ, lead to the target twice, flag up. -/
theorem reach_meet {A : Auto} (hsteps : A.StepsOnChars) {p q : Option Nat} {d : Bool} (hr : A.Reach (p, q, d))
    {x : Nat} {t t' : List Nat} (hx : (x, t) ∈ A.out p) (hx' : (x, t') ∈ A.out q) (hd : (d || t != t') = true)
    {c : Char} (hc : A.edges.ok x c) : A.Reach (some x, some x, true) := by
  have hs := (hsteps p q d _).mpr ⟨(x, t), hx, (x, t'), hx', ⟨c, hc, hc⟩, rfl⟩
  have : pairOf d (x, t) (x, t') = (some x, some x, true) := by simp [pairOf, hd]
  rw [this] at hs
  exact .next hr hs

/-- A pair state with its two states equal and the flag up comes from a pair the rows reach that stops. -/
theorem reach_diag_stops {A : Auto} (hsteps : A.StepsOnChars)
    (hmeets : ∀ x y, A.meetsAt x y = true ↔ ∃ c, A.edges.ok x c ∧ A.edges.ok y c)
    {z : PState} (h : A.Reach z) : z.1 = z.2.1 → z.2.2 = true → ∃ p q, A.MReach p q ∧ A.stopsAt p q = true := by
  induction h with
  | init => intro _ h; cases h
  | @next p q d z hr hz ih =>
    intro heq hd
    obtain ⟨⟨x, t⟩, hx, ⟨y, t'⟩, hy, _, rfl⟩ := (hsteps p q d z).mp hz
    have hxy : x = y := by
      rcases pairOf_cases d x y t t' with he | ⟨_, he⟩ <;> rw [he] at heq <;> simp at heq
      · exact heq
      · exact heq.symm
    subst hxy
    have hm := reach_mreach hsteps hmeets hr
    by_cases hpq : p = q
    · subst hpq
      cases d with
      | true => exact ih rfl rfl
      | false =>
        -- The paths were one; they split here: two edges to `x` with different tags.
        have htt : t ≠ t' := by
          intro htt; subst htt
          simp [pairOf] at hd
        refine ⟨p, p, hm, ?_⟩
        simp only [stopsAt, bne_self_eq_false, Bool.false_and, beq_self_eq_true, Bool.true_and, Bool.false_or,
          Bool.or_eq_true]
        exact .inr ((twoTags_iff A p).mpr ⟨x, t, t', hx, hy, htt⟩)
    · refine ⟨p, q, hm, ?_⟩
      have h1 : (p != q) = true := by simpa using hpq
      simp only [stopsAt, h1, Bool.true_and, Bool.or_eq_true]
      exact .inl (.inl ((shareTarget_iff A p q).mpr ⟨x, mem_targets.mpr ⟨t, hx⟩, mem_targets.mpr ⟨t', hy⟩⟩))

/-- A pair state of the plain search that stops, as a pair state found in either order. -/
theorem reach_stops_ends {A : Auto} (hv : A.OutInRange) (hsteps : A.StepsOnChars)
    (hlive : ∀ x, x < A.size → (∃ c, A.edges.ok x c) ∧ ∃ u, Path A.edges (some x) u)
    {p q : Option Nat} {d : Bool} (hr : A.Reach (p, q, d)) (hs : A.stopsAt p q = true) :
    ∃ z, A.Reach z ∧ A.endsTwo z.1 z.2.1 z.2.2 = true := by
  have meet : ∀ {x t t'}, (x, t) ∈ A.out p → (x, t') ∈ A.out q → (d || t != t') = true →
      ∃ z, A.Reach z ∧ A.endsTwo z.1 z.2.1 z.2.2 = true := by
    intro x t t' hx hx' hd
    obtain ⟨⟨c, hc⟩, u, hu⟩ := hlive x (hv _ _ _ hx)
    exact reach_diag_live hsteps hu (reach_meet hsteps hr hx hx' hd hc)
  simp only [stopsAt, Bool.or_eq_true, Bool.and_eq_true] at hs
  rcases hs with (⟨hne, hsh⟩ | he) | ⟨heq, htt⟩
  · have hpq : p ≠ q := by simpa using hne
    have hd := reach_flag hr hpq
    obtain ⟨x, hx, hx'⟩ := (shareTarget_iff A p q).mp hsh
    obtain ⟨t, hx⟩ := mem_targets.mp hx
    obtain ⟨t', hx'⟩ := mem_targets.mp hx'
    exact meet hx hx' (by simp at hd; simp [hd])
  · by_cases hpq : p = q
    · subst hpq
      simp only [bne_self_eq_false] at he
      exact ⟨_, hr, endsTwo_mono A p p d he⟩
    · have hd := reach_flag hr hpq
      have : (p != q) = true := by simpa using hpq
      rw [this] at he
      simp at hd
      exact ⟨_, hr, by simpa [hd] using he⟩
  · have hpq : p = q := by simpa using heq
    subst hpq
    obtain ⟨x, t, t', hx, hx', hne⟩ := (twoTags_iff A p).mp htt
    exact meet hx hx' (by simp [hne])

/--
**The rows stop exactly when the plain search does**: on an automaton whose
edges stay in range, whose `pairStep` steps on shared characters, whose
`meetsAt` is "a character in both", and whose every position has a
character and a path to the end, some pair the rows reach stops exactly when
some pair state of the plain search can end two ways.
-/
theorem mreach_stops_iff (A : Auto) (hv : A.OutInRange) (hsteps : A.StepsOnChars)
    (hmeets : ∀ x y, A.meetsAt x y = true ↔ ∃ c, A.edges.ok x c ∧ A.edges.ok y c)
    (hlive : ∀ x, x < A.size → (∃ c, A.edges.ok x c) ∧ ∃ u, Path A.edges (some x) u) :
    (∃ p q, A.MReach p q ∧ A.stopsAt p q = true) ↔ ∃ z, A.Reach z ∧ A.endsTwo z.1 z.2.1 z.2.2 = true := by
  constructor
  · rintro ⟨p, q, hm, hs⟩
    obtain ⟨d, hr | hr⟩ := mreach_reach hsteps hmeets hm
    · exact reach_stops_ends hv hsteps hlive hr hs
    · exact reach_stops_ends hv hsteps hlive hr (by rw [stopsAt_comm]; exact hs)
  · rintro ⟨⟨p, q, d⟩, hr, he⟩
    have hm := reach_mreach hsteps hmeets hr
    by_cases hpq : p = q
    · subst hpq
      cases d with
      | false =>
        refine ⟨p, p, hm, ?_⟩
        simp only [stopsAt, bne_self_eq_false, Bool.false_and, Bool.false_or, Bool.or_eq_true]
        exact .inl he
      | true => exact reach_diag_stops hsteps hmeets hr rfl rfl
    · have hd := reach_flag hr hpq
      simp at hd
      subst hd
      refine ⟨p, q, hm, ?_⟩
      have : (p != q) = true := by simpa using hpq
      simp only [stopsAt, this, Bool.true_and, Bool.or_eq_true]
      exact .inl (.inr he)

/-! ## Counting what is left: pairs not found, rows not taken -/

/-- The unordered pairs of positions below `n`: `(x, y)` with `x ≤ y < n`. -/
def pairsU : Nat → List (Nat × Nat)
  | 0 => []
  | n + 1 => pairsU n ++ (List.range (n + 1)).map fun x => (x, n)

theorem mem_pairsU : ∀ {n x y : Nat}, (x, y) ∈ pairsU n ↔ x ≤ y ∧ y < n
  | 0, _, _ => by simp [pairsU]
  | n + 1, x, y => by
    simp only [pairsU, List.mem_append, mem_pairsU, List.mem_map, List.mem_range, Prod.mk.injEq]
    constructor
    · rintro (⟨h1, h2⟩ | ⟨a, ha, rfl, rfl⟩) <;> omega
    · intro h
      by_cases hy : y < n
      · exact .inl ⟨h.1, hy⟩
      · exact .inr ⟨x, by omega, rfl, by omega⟩

theorem length_pairsU : ∀ n, 2 * (pairsU n).length = n * (n + 1)
  | 0 => rfl
  | n + 1 => by
    simp only [pairsU, List.length_append, List.length_map, List.length_range]
    have h := length_pairsU n
    have h2 : (n + 1) * (n + 1 + 1) = n * (n + 1) + 2 * (n + 1) := by
      rw [Nat.add_one_mul, Nat.mul_add_one n (n + 1)]; omega
    rw [Nat.mul_add, h, h2]

/-- The rows `(x, q)`, as `(stateNum q, x)`: `s < k` and `x < n`. -/
def pairsT (n : Nat) : Nat → List (Nat × Nat)
  | 0 => []
  | k + 1 => pairsT n k ++ (List.range n).map fun x => (k, x)

theorem mem_pairsT {n : Nat} : ∀ {k s x : Nat}, (s, x) ∈ pairsT n k ↔ s < k ∧ x < n
  | 0, _, _ => by simp [pairsT]
  | k + 1, s, x => by
    simp only [pairsT, List.mem_append, mem_pairsT, List.mem_map, List.mem_range, Prod.mk.injEq]
    constructor
    · rintro (⟨h1, h2⟩ | ⟨a, ha, rfl, rfl⟩) <;> omega
    · intro h
      by_cases hs : s < k
      · exact .inl ⟨hs, h.2⟩
      · exact .inr ⟨x, h.2, by omega, rfl⟩

theorem length_pairsT (n : Nat) : ∀ k, (pairsT n k).length = k * n
  | 0 => by simp [pairsT]
  | k + 1 => by simp only [pairsT, List.length_append, List.length_map, List.length_range, length_pairsT n k,
      Nat.succ_mul]

/-- The pairs of positions not found yet. -/
def unseen (A : Auto) (seen : Std.HashSet (Nat × Nat)) : Nat :=
  (pairsU A.size).countP fun z => !seen.contains z

/-- The rows not taken yet. -/
def untaken (A : Auto) (taken : Std.HashSet (Nat × Nat)) : Nat :=
  (pairsT A.size (A.size + 1)).countP fun z => !taken.contains z

theorem countP_lt {α : Type} {f g : α → Bool} : ∀ {l : List α}, (∀ a ∈ l, g a = true → f a = true) →
    ∀ {a : α}, a ∈ l → f a = true → g a = false → l.countP g < l.countP f
  | [], _, _, ha, _, _ => absurd ha List.not_mem_nil
  | b :: l, hm, a, ha, hf, hg => by
    simp only [List.countP_cons]
    have hm' : ∀ c ∈ l, g c = true → f c = true := fun c hc => hm c (List.mem_cons_of_mem _ hc)
    rcases List.mem_cons.mp ha with rfl | ha
    · have := List.countP_mono_left (p := g) (q := f) hm'
      simp [hf, hg]; omega
    · have := countP_lt hm' ha hf hg
      have hb := hm b List.mem_cons_self
      cases hgb : g b <;> cases hfb : f b <;> simp_all <;> omega

theorem countP_mono {α : Type} {l : List α} {f g : α → Bool} (h : ∀ a ∈ l, g a = true → f a = true) :
    l.countP g ≤ l.countP f := List.countP_mono_left h

/-! ## What the search keeps -/

/-- The table of pairs found has both orders of each pair. -/
def Symm (seen : Std.HashSet (Nat × Nat)) : Prop := ∀ x y, seen.contains (x, y) = seen.contains (y, x)

/-- A pair processed: it doesn't stop, and every row `(x, q)` for `x ∈ T(p)` is taken. -/
def Done (A : Auto) (st : MState) (p q : Option Nat) : Prop :=
  A.stopsAt p q = false ∧ ∀ x ∈ A.targets p, st.taken.contains (stateNum q, x) = true

/-- A pair waiting or processed, in either order. -/
def Covered (A : Auto) (st : MState) (p q : Option Nat) : Prop :=
  (p, q) ∈ st.work ∨ (q, p) ∈ st.work ∨ A.Done st p q ∨ A.Done st q p

/-- Every row taken has found all its pairs. -/
def TakenRows (A : Auto) (st : MState) : Prop :=
  ∀ q x, st.taken.contains (stateNum q, x) = true → ∀ y ∈ A.targets q, A.meetsAt x y = true →
    st.seen.contains (x, y) = true

/-- What holds at each call of `maskedGo`. -/
structure MInv (A : Auto) (fuel : Nat) (st : MState) : Prop where
  reach : ∀ z ∈ st.work, A.MReach z.1 z.2
  valid : ∀ z ∈ st.work, stateNum z.2 ≤ A.size
  symm : Symm st.seen
  cover : ∀ x y, st.seen.contains (x, y) = true → A.Covered st (some x) (some y)
  start : A.Covered st none none
  rows : A.TakenRows st
  fuel_ok : A.unseen st.seen + st.work.length < fuel

/-- How processing the pair `(p, q)` changes the state: it only finds pairs `(x, y)`, `x ∈ T(p)`, `y ∈ T(q)`, and takes rows. -/
structure Ext (A : Auto) (p q : Option Nat) (st0 st : MState) : Prop where
  seen_mono : ∀ z, st0.seen.contains z = true → st.seen.contains z = true
  taken_mono : ∀ z, st0.taken.contains z = true → st.taken.contains z = true
  work : ∃ new, st.work = new ++ st0.work ∧
    ∀ z ∈ new, ∃ x y, z = (some x, some y) ∧ x ∈ A.targets p ∧ y ∈ A.targets q ∧ A.meetsAt x y = true
  seen_new : ∀ x y, st.seen.contains (x, y) = true →
    st0.seen.contains (x, y) = true ∨ (some x, some y) ∈ st.work ∨ (some y, some x) ∈ st.work
  symm : Symm st.seen
  rows : A.TakenRows st
  fuel : A.unseen st.seen + st.work.length ≤ A.unseen st0.seen + st0.work.length
  cost : st.rows + 2 * A.unseen st.seen + 2 * st.work.length + A.untaken st.taken ≤
    st0.rows + 2 * A.unseen st0.seen + 2 * st0.work.length + A.untaken st0.taken

theorem Ext.refl {A : Auto} {p q : Option Nat} {st : MState} (hs : Symm st.seen) (hr : A.TakenRows st) :
    A.Ext p q st st :=
  ⟨fun _ h => h, fun _ h => h, ⟨[], rfl, by simp⟩, fun _ _ h => .inl h, hs, hr, Nat.le_refl _, Nat.le_refl _⟩

theorem Ext.trans {A : Auto} {p q : Option Nat} {st0 st1 st2 : MState} (h1 : A.Ext p q st0 st1)
    (h2 : A.Ext p q st1 st2) : A.Ext p q st0 st2 := by
  obtain ⟨n1, hw1, hn1⟩ := h1.work
  obtain ⟨n2, hw2, hn2⟩ := h2.work
  refine ⟨fun z h => h2.seen_mono z (h1.seen_mono z h), fun z h => h2.taken_mono z (h1.taken_mono z h),
    ⟨n2 ++ n1, by rw [hw2, hw1, List.append_assoc], fun z hz => ?_⟩, fun x y h => ?_, h2.symm, h2.rows,
    Nat.le_trans h2.fuel h1.fuel, Nat.le_trans h2.cost h1.cost⟩
  · rcases List.mem_append.mp hz with hz | hz
    · exact hn2 z hz
    · exact hn1 z hz
  · have sub : ∀ z, z ∈ st1.work → z ∈ st2.work := fun z hz => by rw [hw2]; exact List.mem_append_right _ hz
    rcases h2.seen_new x y h with h | h | h
    · rcases h1.seen_new x y h with h | h | h
      · exact .inl h
      · exact .inr (.inl (sub _ h))
      · exact .inr (.inr (sub _ h))
    · exact .inr (.inl h)
    · exact .inr (.inr h)

theorem contains_insert2 {s : Std.HashSet (Nat × Nat)} {x y : Nat} (z : Nat × Nat) :
    ((s.insert (x, y)).insert (y, x)).contains z = (z == (x, y) || z == (y, x) || s.contains z) := by
  simp only [Std.HashSet.contains_insert]
  apply Bool.eq_iff_iff.mpr
  simp only [Bool.or_eq_true, beq_iff_eq]
  constructor
  · rintro (h | h | h)
    · exact .inl (.inr h.symm)
    · exact .inl (.inl h.symm)
    · exact .inr h
  · rintro ((h | h) | h)
    · exact .inr (.inl h.symm)
    · exact .inl h.symm
    · exact .inr (.inr h)

/-- One bit of a row: a new pair is found, both orders, and waits. -/
theorem rowStep_ext {A : Auto} {p q : Option Nat} {st : MState} {x y : Nat} (hx : x ∈ A.targets p)
    (hy : y ∈ A.targets q) (hxs : x < A.size) (hys : y < A.size) (hs : Symm st.seen) (hr : A.TakenRows st) :
    A.Ext p q st (A.rowStep x st y) := by
  unfold rowStep
  split
  · next hc =>
    simp only [Bool.and_eq_true, Bool.not_eq_eq_eq_not, Bool.not_true] at hc
    obtain ⟨hm, hnew⟩ := hc
    have hmono : ∀ z, st.seen.contains z = true → ((st.seen.insert (x, y)).insert (y, x)).contains z = true := by
      intro z h; rw [contains_insert2]; simp [h]
    -- The pair, in the order `pairsU` lists it.
    have hU : A.unseen ((st.seen.insert (x, y)).insert (y, x)) < A.unseen st.seen := by
      unfold unseen
      refine countP_lt (fun z _ h => ?_) (a := if x ≤ y then (x, y) else (y, x)) ?_ ?_ ?_
      · cases hz : st.seen.contains z
        · rfl
        · simp only [hmono z hz, Bool.not_true] at h; cases h
      · split <;> exact mem_pairsU.mpr ⟨by omega, by omega⟩
      · split
        · simp [hnew]
        · rw [← hs x y]; simp [hnew]
      · split <;> simp
    refine ⟨hmono, fun _ h => h, ⟨[(some x, some y)], rfl, ?_⟩, fun a b h => ?_, fun a b => ?_, ?_, ?_, ?_⟩
    · intro z hz; simp only [List.mem_singleton] at hz; exact ⟨x, y, hz, hx, hy, hm⟩
    · rw [contains_insert2] at h
      simp only [Bool.or_eq_true, beq_iff_eq, Prod.mk.injEq] at h
      rcases h with (⟨rfl, rfl⟩ | ⟨rfl, rfl⟩) | h
      · exact .inr (.inl List.mem_cons_self)
      · exact .inr (.inr List.mem_cons_self)
      · exact .inl h
    · rw [contains_insert2, contains_insert2, hs a b]
      apply Bool.eq_iff_iff.mpr
      simp only [Bool.or_eq_true, beq_iff_eq, Prod.mk.injEq]
      constructor
      · rintro ((⟨rfl, rfl⟩ | ⟨rfl, rfl⟩) | h)
        · exact .inl (.inr ⟨rfl, rfl⟩)
        · exact .inl (.inl ⟨rfl, rfl⟩)
        · exact .inr h
      · rintro ((⟨rfl, rfl⟩ | ⟨rfl, rfl⟩) | h)
        · exact .inl (.inr ⟨rfl, rfl⟩)
        · exact .inl (.inl ⟨rfl, rfl⟩)
        · exact .inr h
    · intro q' x' ht y' hy' hm'
      exact hmono _ (hr q' x' ht y' hy' hm')
    · simp only [List.length_cons]; omega
    · simp only [List.length_cons]; omega
  · exact Ext.refl hs hr

/-- A row, bit by bit. -/
theorem rowFold_ext {A : Auto} {p q : Option Nat} {x : Nat} (hx : x ∈ A.targets p) (hxs : x < A.size)
    (hv : A.OutInRange) : ∀ (ys : List Nat) (st : MState), (∀ y ∈ ys, y ∈ A.targets q) → Symm st.seen →
      A.TakenRows st → A.Ext p q st (ys.foldl (A.rowStep x) st)
  | [], st, _, hs, hr => Ext.refl hs hr
  | y :: ys, st, hys, hs, hr => by
    have hy := hys y List.mem_cons_self
    have hy' : y < A.size := by obtain ⟨t, ht⟩ := mem_targets.mp hy; exact hv _ _ _ ht
    have h1 := rowStep_ext hx hy hxs hy' hs hr
    exact h1.trans (rowFold_ext hx hxs hv ys _ (fun y h => hys y (List.mem_cons_of_mem _ h)) h1.symm h1.rows)

/-- After a row, every pair of it is found. -/
theorem rowFold_found (A : Auto) (x : Nat) : ∀ (ys : List Nat) (st : MState),
    (∀ y ∈ ys, A.meetsAt x y = true → (ys.foldl (A.rowStep x) st).seen.contains (x, y) = true) ∧
    (∀ z, st.seen.contains z = true → (ys.foldl (A.rowStep x) st).seen.contains z = true)
  | [], st => ⟨by simp, fun _ h => h⟩
  | y :: ys, st => by
    obtain ⟨ih1, ih2⟩ := rowFold_found A x ys (A.rowStep x st y)
    have hstep : ∀ z, st.seen.contains z = true → (A.rowStep x st y).seen.contains z = true := by
      intro z h; unfold rowStep; split
      · show ((st.seen.insert (x, y)).insert (y, x)).contains z = true
        rw [contains_insert2]; simp [h]
      · exact h
    refine ⟨fun y' hy' hm => ?_, fun z h => ih2 z (hstep z h)⟩
    rcases List.mem_cons.mp hy' with rfl | hy'
    · apply ih2
      unfold rowStep
      split
      · show ((st.seen.insert (x, y')).insert (y', x)).contains (x, y') = true
        rw [contains_insert2]; simp
      · next hc => simp only [hm, Bool.true_and, Bool.not_eq_eq_eq_not, Bool.not_true] at hc; simpa using hc
    · exact ih1 y' hy' hm

theorem rowFold_rows (A : Auto) (x : Nat) : ∀ (ys : List Nat) (st : MState),
    (ys.foldl (A.rowStep x) st).rows = st.rows ∧ (ys.foldl (A.rowStep x) st).taken = st.taken
  | [], _ => ⟨rfl, rfl⟩
  | y :: ys, st => by
    obtain ⟨h1, h2⟩ := rowFold_rows A x ys (A.rowStep x st y)
    have : (A.rowStep x st y).rows = st.rows ∧ (A.rowStep x st y).taken = st.taken := by
      unfold rowStep; split <;> exact ⟨rfl, rfl⟩
    simp only [List.foldl_cons]
    exact ⟨h1.trans this.1, h2.trans this.2⟩

/-- One bit `x` of `T(p) ∧ ¬taken[q]`: its row taken, once. -/
theorem takeRow_ext {A : Auto} {p q : Option Nat} {st : MState} {x : Nat} (hv : A.OutInRange)
    (hx : x ∈ A.targets p) (hxs : x < A.size) (hq : stateNum q ≤ A.size) (hs : Symm st.seen)
    (hr : A.TakenRows st) :
    A.Ext p q st (A.takeRow q st x) ∧ (A.takeRow q st x).taken.contains (stateNum q, x) = true := by
  unfold takeRow
  split
  · exact ⟨Ext.refl hs hr, by assumption⟩
  · next hnt =>
    simp only [Bool.not_eq_true] at hnt
    have h1 := rowFold_ext (q := q) hx hxs hv (A.targets q) st (fun y h => h) hs hr
    obtain ⟨hfound, -⟩ := rowFold_found A x (A.targets q) st
    obtain ⟨hrows, htaken⟩ := rowFold_rows A x (A.targets q) st
    generalize hst' : (A.targets q).foldl (A.rowStep x) st = st' at h1 hfound hrows htaken
    have hT : A.untaken (st'.taken.insert (stateNum q, x)) < A.untaken st'.taken := by
      unfold untaken
      refine countP_lt (fun z _ h => ?_) (a := (stateNum q, x)) (mem_pairsT.mpr ⟨by omega, hxs⟩) ?_ ?_
      · cases hz : st'.taken.contains z
        · rfl
        · simp [Std.HashSet.contains_insert, hz] at h
      · simp [htaken, hnt]
      · simp
    refine ⟨⟨h1.seen_mono, fun z h => ?_, h1.work, h1.seen_new, h1.symm, ?_, h1.fuel, ?_⟩, by simp⟩
    · show (st'.taken.insert (stateNum q, x)).contains z = true
      rw [Std.HashSet.contains_insert, htaken]; simp [h]
    · intro q' x' ht y hy hm
      show st'.seen.contains (x', y) = true
      change (st'.taken.insert (stateNum q, x)).contains (stateNum q', x') = true at ht
      rw [Std.HashSet.contains_insert] at ht
      simp only [Bool.or_eq_true, beq_iff_eq, Prod.mk.injEq] at ht
      rcases ht with ⟨hqq, rfl⟩ | ht
      · have : q = q' := stateNum_inj hqq
        subst this
        exact hfound y hy hm
      · exact h1.rows q' x' ht y hy hm
    · have hc := h1.cost
      show st'.rows + 1 + 2 * A.unseen st'.seen + 2 * st'.work.length + A.untaken (st'.taken.insert (stateNum q, x)) ≤ _
      rw [hrows] at hc ⊢
      omega

/-- `T(p) ∧ ¬taken[q]`, bit by bit: every row `(x, q)`, `x ∈ T(p)`, ends taken. -/
theorem takeRows_ext {A : Auto} {p q : Option Nat} (hv : A.OutInRange) (hq : stateNum q ≤ A.size) :
    ∀ (xs : List Nat) (st : MState), (∀ x ∈ xs, x ∈ A.targets p) → Symm st.seen → A.TakenRows st →
      A.Ext p q st (xs.foldl (A.takeRow q) st) ∧
      ∀ x ∈ xs, (xs.foldl (A.takeRow q) st).taken.contains (stateNum q, x) = true
  | [], st, _, hs, hr => ⟨Ext.refl hs hr, by simp⟩
  | x :: xs, st, hxs, hs, hr => by
    have hx := hxs x List.mem_cons_self
    have hx' : x < A.size := by obtain ⟨t, ht⟩ := mem_targets.mp hx; exact hv _ _ _ ht
    obtain ⟨h1, ht1⟩ := takeRow_ext hv hx hx' hq hs hr
    obtain ⟨h2, ht2⟩ := takeRows_ext hv hq xs _ (fun y h => hxs y (List.mem_cons_of_mem _ h)) h1.symm h1.rows
    refine ⟨h1.trans h2, fun y hy => ?_⟩
    rcases List.mem_cons.mp hy with rfl | hy
    · exact h2.taken_mono _ ht1
    · exact ht2 y hy

/-! ## The search answers whether a reached pair stops -/

theorem maskedGo_succ (A : Auto) (fuel : Nat) (seen taken : Std.HashSet (Nat × Nat)) (p q : Option Nat)
    (work : List (Option Nat × Option Nat)) (rows : Nat) :
    A.maskedGo (fuel + 1) ⟨seen, taken, (p, q) :: work, rows⟩ =
      if A.stopsAt p q then (true, rows + (if p != q then 2 else 1))
      else A.maskedGo fuel ((A.targets p).foldl (A.takeRow q) ⟨seen, taken, work, rows + (if p != q then 2 else 1)⟩) :=
  rfl

/-- Processing a pair keeps the invariant. -/
theorem minv_pop {A : Auto} (hv : A.OutInRange) {fuel : Nat} {seen taken : Std.HashSet (Nat × Nat)}
    {p q : Option Nat} {work : List (Option Nat × Option Nat)} {rows c : Nat}
    (h : A.MInv (fuel + 1) ⟨seen, taken, (p, q) :: work, rows⟩) (hs : A.stopsAt p q = false) :
    A.MInv fuel ((A.targets p).foldl (A.takeRow q) ⟨seen, taken, work, c⟩) := by
  have hpq := h.reach _ List.mem_cons_self
  have hq := h.valid _ List.mem_cons_self
  obtain ⟨he, htk⟩ := takeRows_ext hv hq (A.targets p) ⟨seen, taken, work, c⟩ (fun x h => h) h.symm h.rows
  generalize hst' : (A.targets p).foldl (A.takeRow q) ⟨seen, taken, work, c⟩ = st' at he htk
  obtain ⟨new, hw, hnew⟩ := he.work
  have hdone : A.Done st' p q := ⟨hs, htk⟩
  have inW : ∀ z, z ∈ work → z ∈ st'.work := fun z hz => by rw [hw]; exact List.mem_append_right _ hz
  -- What was covered stays covered: waiting in `work`, or processed (`(p, q)` is now).
  have keep : ∀ a b, A.Covered ⟨seen, taken, (p, q) :: work, rows⟩ a b → A.Covered st' a b := by
    intro a b hc
    have dmono : ∀ a b, A.Done ⟨seen, taken, (p, q) :: work, rows⟩ a b → A.Done st' a b :=
      fun a b hd => ⟨hd.1, fun x hx => he.taken_mono _ (hd.2 x hx)⟩
    rcases hc with hc | hc | hc | hc
    · rcases List.mem_cons.mp hc with hc | hc
      · simp only [Prod.mk.injEq] at hc; obtain ⟨rfl, rfl⟩ := hc; exact .inr (.inr (.inl hdone))
      · exact .inl (inW _ hc)
    · rcases List.mem_cons.mp hc with hc | hc
      · simp only [Prod.mk.injEq] at hc; obtain ⟨rfl, rfl⟩ := hc; exact .inr (.inr (.inr hdone))
      · exact .inr (.inl (inW _ hc))
    · exact .inr (.inr (.inl (dmono _ _ hc)))
    · exact .inr (.inr (.inr (dmono _ _ hc)))
  refine ⟨fun z hz => ?_, fun z hz => ?_, he.symm, fun x y hxy => ?_, keep _ _ h.start, he.rows, ?_⟩
  · rw [hw] at hz
    rcases List.mem_append.mp hz with hz | hz
    · obtain ⟨x, y, rfl, hx, hy, hm⟩ := hnew z hz
      exact .next hpq hx hy hm
    · exact h.reach z (List.mem_cons_of_mem _ hz)
  · rw [hw] at hz
    rcases List.mem_append.mp hz with hz | hz
    · obtain ⟨x, y, rfl, -, hy, -⟩ := hnew z hz
      obtain ⟨t, ht⟩ := mem_targets.mp hy
      have := hv _ _ _ ht
      simp only [stateNum]; omega
    · exact h.valid z (List.mem_cons_of_mem _ hz)
  · rcases he.seen_new x y hxy with h' | h' | h'
    · exact keep _ _ (h.cover x y h')
    · exact .inl h'
    · exact .inr (.inl h')
  · have hf : A.unseen st'.seen + st'.work.length ≤ A.unseen seen + work.length := he.fuel
    have := h.fuel_ok
    simp only [List.length_cons] at this
    omega

/-- With nothing left to process, no reached pair stops. -/
theorem minv_nil {A : Auto} {fuel : Nat} {seen taken : Std.HashSet (Nat × Nat)} {rows : Nat}
    (h : A.MInv fuel ⟨seen, taken, [], rows⟩) : ∀ p q, A.MReach p q → A.stopsAt p q = false := by
  let st : MState := ⟨seen, taken, [], rows⟩
  have done : ∀ p q, A.Covered st p q → A.Done st p q ∨ A.Done st q p := by
    intro p q hc
    rcases hc with hc | hc | hc | hc
    · exact absurd hc List.not_mem_nil
    · exact absurd hc List.not_mem_nil
    · exact .inl hc
    · exact .inr hc
  have cov : ∀ p q, A.MReach p q → A.Covered st p q := by
    intro p q hm
    induction hm with
    | init => exact h.start
    | @next p q x y _ hx hy hmt ih =>
      apply h.cover
      rcases done p q ih with hd | hd
      · exact h.rows q x (hd.2 x hx) y hy hmt
      · rw [h.symm]
        exact h.rows p y (hd.2 y hy) x hx (by rw [meetsAt_comm]; exact hmt)
  intro p q hm
  rcases done p q (cov p q hm) with hd | hd
  · exact hd.1
  · rw [stopsAt_comm]; exact hd.1

/-- **The search is exact**: it answers whether some pair the rows reach stops; its fuel never runs out. -/
theorem maskedGo_iff (A : Auto) (hv : A.OutInRange) : ∀ (fuel : Nat) (st : MState), A.MInv fuel st →
    ((A.maskedGo fuel st).1 = true ↔ ∃ p q, A.MReach p q ∧ A.stopsAt p q = true)
  | 0, _, h => absurd h.fuel_ok (Nat.not_lt_zero _)
  | fuel + 1, ⟨seen, taken, [], rows⟩, h => by
    simp only [maskedGo, Bool.false_eq_true, false_iff, not_exists, not_and]
    intro p q hm hs
    rw [minv_nil h p q hm] at hs; cases hs
  | fuel + 1, ⟨seen, taken, (p, q) :: work, rows⟩, h => by
    rw [maskedGo_succ]
    cases hs : A.stopsAt p q with
    | true => exact ⟨fun _ => ⟨p, q, h.reach _ List.mem_cons_self, hs⟩, fun _ => rfl⟩
    | false => exact maskedGo_iff A hv fuel _ (minv_pop hv h hs)

/-- **The search's work**: at most the row operations so far plus two per pair waiting, two per pair not found and one per row not taken. -/
theorem maskedGo_cost (A : Auto) (hv : A.OutInRange) : ∀ (fuel : Nat) (st : MState), A.MInv fuel st →
    (A.maskedGo fuel st).2 ≤ st.rows + 2 * A.unseen st.seen + 2 * st.work.length + A.untaken st.taken
  | 0, st, _ => by simp only [maskedGo]; omega
  | fuel + 1, ⟨seen, taken, [], rows⟩, _ => by simp only [maskedGo]; omega
  | fuel + 1, ⟨seen, taken, (p, q) :: work, rows⟩, h => by
    rw [maskedGo_succ]
    have hc : (if p != q then 2 else 1) ≤ 2 := by split <;> omega
    cases hs : A.stopsAt p q with
    | true => simp only [ite_true, List.length_cons]; omega
    | false =>
      simp only [Bool.false_eq_true, ite_false]
      have ih := maskedGo_cost A hv fuel _ (minv_pop (c := rows + (if p != q then 2 else 1)) hv h hs)
      have hq := h.valid _ List.mem_cons_self
      obtain ⟨he, -⟩ := takeRows_ext hv hq (A.targets p)
        ⟨seen, taken, work, rows + (if p != q then 2 else 1)⟩ (fun x h => h) h.symm h.rows
      have := he.cost
      simp only [List.length_cons] at this ⊢
      omega

/-! ## The whole search -/

theorem minv_init (A : Auto) :
    A.MInv ((A.size + 1) * (A.size + 1) + 2) ⟨{}, {}, [(none, none)], 0⟩ := by
  refine ⟨fun z hz => ?_, fun z hz => ?_, fun _ _ => by simp, fun x y h => by simp at h, .inl List.mem_cons_self,
    fun _ _ h => by simp at h, ?_⟩
  · simp only [List.mem_singleton] at hz; subst hz; exact .init
  · simp only [List.mem_singleton] at hz; subst hz; simp [stateNum]
  · have h1 : A.unseen {} ≤ (pairsU A.size).length := List.countP_le_length
    have h2 := length_pairsU A.size
    simp only [List.length_singleton]
    have : A.size * (A.size + 1) ≤ (A.size + 1) * (A.size + 1) := Nat.mul_le_mul_right _ (Nat.le_succ _)
    omega

/-- **The masked search decides whether a reached pair stops.** -/
theorem masked_iff_mreach (A : Auto) (hv : A.OutInRange) :
    A.masked = true ↔ ∃ p q, A.MReach p q ∧ A.stopsAt p q = true :=
  maskedGo_iff A hv _ _ (minv_init A)

/--
**The masked search's work**: at most `2 + 2 · P · (P + 1)` row
operations, `P` the positions: two per pair of positions found plus one for
the start (the test `T(p) ∧ T(q)` and the row `T(p) ∧ ¬taken[q]`), and one
per row `(x, q)`, each taken once.
-/
theorem maskedC_le (A : Auto) (hv : A.OutInRange) : A.maskedC.2 ≤ 2 + 2 * A.size * (A.size + 1) := by
  have h := maskedGo_cost A hv _ _ (minv_init A)
  have h1 : A.unseen {} ≤ (pairsU A.size).length := List.countP_le_length
  have h2 : A.untaken {} ≤ (pairsT A.size (A.size + 1)).length := List.countP_le_length
  have h3 : 2 * (pairsU A.size).length = (A.size + 1) * A.size := by rw [length_pairsU, Nat.mul_comm]
  rw [length_pairsT] at h2
  simp only [List.length_singleton] at h
  show (A.maskedGo _ _).2 ≤ _
  rw [Nat.mul_assoc, Nat.mul_comm A.size]
  omega

theorem maskedC_le_sq (A : Auto) (hv : A.OutInRange) : A.maskedC.2 ≤ 2 * (A.size + 1) * (A.size + 1) := by
  have := maskedC_le A hv
  have h1 : 2 * (A.size + 1) * (A.size + 1) = 2 * (A.size * (A.size + 1)) + 2 * (A.size + 1) := by
    rw [Nat.mul_assoc 2, Nat.add_one_mul A.size (A.size + 1), Nat.mul_add]
  have h2 : 2 * A.size * (A.size + 1) = 2 * (A.size * (A.size + 1)) := Nat.mul_assoc ..
  omega

/--
**The masked search answers as the plain one** (`ambiguous`, the
specification), on an automaton whose edges stay in range, whose `pairStep`
steps on shared characters, whose `meetsAt` is "a character in both", and
whose every position has a character and a path to the end.
-/
theorem masked_eq_ambiguous (A : Auto) (hv : A.OutInRange) (hsteps : A.StepsOnChars)
    (hmeets : ∀ x y, A.meetsAt x y = true ↔ ∃ c, A.edges.ok x c ∧ A.edges.ok y c)
    (hlive : ∀ x, x < A.size → (∃ c, A.edges.ok x c) ∧ ∃ u, Path A.edges (some x) u) :
    A.masked = A.ambiguous := by
  apply Bool.eq_iff_iff.mpr
  rw [masked_iff_mreach A hv, mreach_stops_iff A hv hsteps hmeets hlive, ambiguous_iff_reach A hv]

end Auto

/-! ## For the automaton of a pattern -/

/-- Every position of a pattern whose sets have characters is on some reading. -/
theorem reads_through : ∀ (e : Core), e.SetsNonempty → ∀ i ∈ e.positions, ∃ u c, Reads e u ∧ Ev.chr i c ∈ u
  | .eps, _, i, hi => by simp [Core.positions] at hi
  | .sym j s, h, i, hi => by
    simp only [Core.positions, List.mem_singleton] at hi; subst hi
    obtain ⟨c, hc⟩ := h s (by simp [Core.sets])
    exact ⟨_, c, .sym (i := i) hc, List.mem_singleton_self _⟩
  | .seq a b, h, i, hi => by
    have ha : a.SetsNonempty := fun s h' => h s (by simp [Core.sets, h'])
    have hb : b.SetsNonempty := fun s h' => h s (by simp [Core.sets, h'])
    rcases List.mem_append.mp hi with hi | hi
    · obtain ⟨u, c, hu, hc⟩ := reads_through a ha i hi
      obtain ⟨w, hw⟩ := exists_reads b hb
      exact ⟨_, c, .seq hu hw, List.mem_append_left _ hc⟩
    · obtain ⟨u, c, hu, hc⟩ := reads_through b hb i hi
      obtain ⟨w, hw⟩ := exists_reads a ha
      exact ⟨_, c, .seq hw hu, List.mem_append_right _ hc⟩
  | .alt a b, h, i, hi => by
    rcases List.mem_append.mp hi with hi | hi
    · obtain ⟨u, c, hu, hc⟩ := reads_through a (fun s h' => h s (by simp [Core.sets, h'])) i hi
      exact ⟨_, c, .altL hu, hc⟩
    · obtain ⟨u, c, hu, hc⟩ := reads_through b (fun s h' => h s (by simp [Core.sets, h'])) i hi
      exact ⟨_, c, .altR hu, hc⟩
  | .opt a, h, i, hi => by
    obtain ⟨u, c, hu, hc⟩ := reads_through a h i hi
    exact ⟨_, c, .some hu, hc⟩
  | .star a, h, i, hi => by
    obtain ⟨u, c, hu, hc⟩ := reads_through a h i hi
    exact ⟨_, c, .more hu .stop, List.mem_append_left _ hc⟩
  | .tag k a, h, i, hi => by
    obtain ⟨u, c, hu, hc⟩ := reads_through a h i hi
    exact ⟨_, c, .tag hu, List.mem_cons_of_mem _ (List.mem_append_left _ hc)⟩

/-- A path through a position goes on from it to the end. -/
theorem path_from {E : Edges} {i : Nat} {c : Char} :
    ∀ {s : Option Nat} {u : List Ev}, Path E s u → Ev.chr i c ∈ u → ∃ v, Path E (some i) v := by
  intro s u hp
  induction hp with
  | fin _ => intro h; simp [tagEvs] at h
  | @step s q t c' u ho hk hp ih =>
    intro h
    rcases List.mem_append.mp h with h | h
    · simp [tagEvs] at h
    · rcases List.mem_cons.mp h with h | h
      · simp only [Ev.chr.injEq] at h; obtain ⟨rfl, rfl⟩ := h; exact ⟨_, hp⟩
      · exact ih h

/-- In the automaton of a pattern whose sets have characters, every position has a character and a path to the end. -/
theorem auto_live (e : Core) (hst : e.StarsUntagged) (hne : e.SetsNonempty) :
    ∀ x, x < e.auto.size → (∃ c, e.auto.edges.ok x c) ∧ ∃ u, Path e.auto.edges (some x) u := by
  intro x hx
  rw [auto_size] at hx
  have hmem : e.sets[x] ∈ e.sets := List.getElem_mem hx
  have hget : e.auto.sets.getD x [] = e.sets[x] := by
    rw [auto_sets, Array.getD_eq_getD_getElem?]; simp [hx]
  refine ⟨?_, ?_⟩
  · obtain ⟨c, hc⟩ := hne _ hmem
    exact ⟨c, by show (e.auto.sets.getD x []).mem c = true; rw [hget]; exact hc⟩
  · have hne' : e.numbered.SetsNonempty := by
      intro s hs; rw [Core.numbered, number_sets] at hs; exact hne s hs
    have hpos : x ∈ e.numbered.positions := by
      rw [Core.numbered, number_positions, List.mem_range']; exact ⟨x, hx, by omega⟩
    obtain ⟨u, c, hu, hc⟩ := reads_through e.numbered hne' x hpos
    exact path_from ((reads_iff_auto e hst u).mp hu) hc

theorem auto_meetsAt (e : Core) (hsets : e.SetsOk) (x y : Nat) :
    e.auto.meetsAt x y = true ↔ ∃ c, e.auto.edges.ok x c ∧ e.auto.edges.ok y c := by
  have hget : ∀ q, ∀ r ∈ e.auto.sets.getD q [], r.1 ≤ r.2 ∧ ∃ c : Char, c.toNat = r.1 := by
    intro q r hr
    rw [auto_sets, Array.getD_eq_getD_getElem?] at hr
    cases h : e.sets.toArray[q]? with
    | none => simp [h] at hr
    | some s => simp only [h, Option.getD_some] at hr; exact hsets s (by simpa using Array.mem_of_getElem? h) r hr
  exact meets_iff_char (hget x) (hget y)

/--
**The masked search answers as `ambiguous` on the automaton of every
pattern loading builds** (no tag inside a repetition, every set a list of
ranges from a character, low to high), whose sets have characters.
-/
theorem auto_masked_eq (e : Core) (hst : e.StarsUntagged) (hsets : e.SetsOk) (hne : e.SetsNonempty) :
    e.auto.masked = e.auto.ambiguous :=
  Auto.masked_eq_ambiguous e.auto (auto_outInRange e) (auto_stepsOnChars e hsets) (auto_meetsAt e hsets)
    (auto_live e hst hne)

/-- Hence it is false exactly when no text has two readings. -/
theorem auto_masked_eq_false_iff (e : Core) (hst : e.StarsUntagged) (hsets : e.SetsOk) (hne : e.SetsNonempty) :
    e.auto.masked = false ↔ Unambiguous e.numbered := by
  rw [auto_masked_eq e hst hsets hne]; exact ambiguous_eq_false_iff e hst hsets

/-- **The masked search on a pattern does at most `2 (P + 1)²` row operations**, `P` its positions. -/
theorem auto_maskedC_le (e : Core) : e.auto.maskedC.2 ≤ 2 * (e.sets.length + 1) * (e.sets.length + 1) := by
  have := Auto.maskedC_le_sq e.auto (auto_outInRange e)
  rwa [auto_size] at this

/-! ## The check loading runs

`compilePat` decides ambiguity with `Core.ambiguityCheck`: the masked
search when the hypotheses of `auto_masked_eq` hold, tested on the pattern
(linear: no tag in a repetition, every set a non-empty list of ranges from a
character, low to high), else the plain search. Loading builds only such
patterns, so in practice it is always the masked search; either way it is
`ambiguous` (`ambiguityCheck_eq`), with no hypothesis. -/

def Core.untaggedB : Core → Bool
  | .eps | .sym _ _ => true
  | .seq a b | .alt a b => a.untaggedB && b.untaggedB
  | .opt a | .star a => a.untaggedB
  | .tag _ _ => false

def Core.starsUntaggedB : Core → Bool
  | .eps | .sym _ _ => true
  | .seq a b | .alt a b => a.starsUntaggedB && b.starsUntaggedB
  | .opt a | .tag _ a => a.starsUntaggedB
  | .star a => a.untaggedB

theorem untaggedB_spec : ∀ {e : Core}, e.untaggedB = true → e.Untagged
  | .eps, _ | .sym _ _, _ => trivial
  | .seq _ _, h | .alt _ _, h => by
    simp only [Core.untaggedB, Bool.and_eq_true] at h; exact ⟨untaggedB_spec h.1, untaggedB_spec h.2⟩
  | .opt a, h | .star a, h => untaggedB_spec (e := a) (by simpa [Core.untaggedB] using h)
  | .tag _ _, h => by simp [Core.untaggedB] at h

theorem starsUntaggedB_spec : ∀ {e : Core}, e.starsUntaggedB = true → e.StarsUntagged
  | .eps, _ | .sym _ _, _ => trivial
  | .seq _ _, h | .alt _ _, h => by
    simp only [Core.starsUntaggedB, Bool.and_eq_true] at h
    exact ⟨starsUntaggedB_spec h.1, starsUntaggedB_spec h.2⟩
  | .opt a, h | .tag _ a, h => starsUntaggedB_spec (e := a) (by simpa [Core.starsUntaggedB] using h)
  | .star a, h => untaggedB_spec (e := a) (by simpa [Core.starsUntaggedB] using h)

/-- Every set a non-empty list of ranges, each from a character, low to high. -/
def Core.setsOkB (e : Core) : Bool :=
  e.sets.all fun s => !s.isEmpty && s.all fun r => decide (r.1 ≤ r.2) && decide r.1.isValidChar

theorem setsOkB_spec {e : Core} (h : e.setsOkB = true) : e.SetsOk ∧ ∀ s ∈ e.sets, s ≠ [] := by
  simp only [Core.setsOkB, List.all_eq_true, Bool.and_eq_true, Bool.not_eq_true', List.isEmpty_eq_false_iff,
    decide_eq_true_eq] at h
  refine ⟨fun s hs r hr => ?_, fun s hs => (h s hs).1⟩
  obtain ⟨h1, h2⟩ := (h s hs).2 r hr
  exact ⟨h1, Char.ofNatAux r.1 h2, by simp [Char.ofNatAux, Char.toNat]⟩

/-- The ambiguity check loading runs: the masked search where its theorem applies, else `ambiguous`. -/
def Core.ambiguityCheck (e : Core) : Bool :=
  if e.starsUntaggedB && e.setsOkB then e.auto.masked else e.auto.ambiguous

/-- **The check loading runs is `ambiguous`**, on every core pattern. -/
theorem ambiguityCheck_eq (e : Core) : e.ambiguityCheck = e.auto.ambiguous := by
  unfold Core.ambiguityCheck
  split
  · next h =>
    simp only [Bool.and_eq_true] at h
    obtain ⟨hs, hne⟩ := setsOkB_spec h.2
    exact auto_masked_eq e (starsUntaggedB_spec h.1) hs (setsNonempty_of_ne_nil hs hne)
  · rfl

/-! ## Examples: the masked search agrees with the plain one -/

section Examples
open Auto

private def chr (c : Char) : Core := .sym 0 [(c.toNat, c.toNat)]

-- `"ab"`, `"a" | "a"`, `("a" | "b")*`, `"a"* "a"*`, `("a" | "ab") ("c" | "bc")`.
#guard (Core.lit "ab".toList).auto.masked == false
#guard (Core.alt (chr 'a') (chr 'a')).auto.masked == true
#guard (Core.star (.alt (chr 'a') (chr 'b'))).auto.masked == false
#guard (Core.seq (.star (chr 'a')) (.star (chr 'a'))).auto.masked == true
#guard
  let e := Core.seq (.alt (chr 'a') (Core.lit "ab".toList)) (.alt (chr 'c') (Core.lit "bc".toList))
  e.auto.masked == true && e.auto.ambiguous == true
-- Two paths meeting in one step after differing: `("a" "b" | "a" "c") ...` no; `("ab" | "a" "b")`
#guard
  let e := Core.alt (Core.lit "ab".toList) (.seq (chr 'a') (chr 'b'))
  e.auto.masked == true && e.auto.ambiguous == true
-- Paths that differ and meet again at a shared target: `("a" "x" | "b" "x")` is unambiguous (the sets differ) ...
#guard
  let e := Core.alt (Core.lit "ax".toList) (Core.lit "bx".toList)
  e.auto.masked == false && e.auto.ambiguous == false
-- ... `("a" | "a") "x"` is not.
#guard
  let e := Core.seq (.alt (chr 'a') (chr 'a')) (chr 'x')
  e.auto.masked == true && e.auto.ambiguous == true
-- Tags: `({c: ""} | "") "a"` (two edges to one target), `{c: "a"} | "a"` (two final sequences? no: two positions).
#guard
  let e := Core.seq (.alt (.tag 0 .eps) .eps) (chr 'a')
  e.auto.masked == true && e.auto.ambiguous == true
#guard
  let e := Core.seq (chr 'a') (.alt (.tag 0 .eps) .eps)
  e.auto.masked == true && e.auto.ambiguous == true
#guard
  let e := Core.seq (.tag 0 (chr 'a')) (.star (chr 'b'))
  e.auto.masked == false && e.auto.ambiguous == false
-- A row taken at a diagonal pair, needed again from a crossed one: `("a" ("b" | "c") | "a" "b") "d"`-like shapes.
#guard
  let e := Core.seq (.alt (.seq (chr 'a') (.alt (chr 'b') (chr 'c'))) (.seq (chr 'a') (chr 'b'))) (chr 'd')
  e.auto.masked == e.auto.ambiguous
#guard
  let e := Core.seq (.star (.alt (chr 'a') (chr 'b'))) (.seq (chr 'a') (.star (chr 'b')))
  e.auto.masked == e.auto.ambiguous

end Examples

end Haus.RuleLang
