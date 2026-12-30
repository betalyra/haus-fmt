import Haus.RuleLang.Proofs.EndToEnd

/-!
# The work of loading a use, against its cost (rules.md §7.8, §9.6; D11)

The work of loading one pattern use, in **row operations** (an and, or,
and-not, copy or emptiness test of rows of `P + 1` bits, or one bit):

* **the edges**: `2 N` — `Core.fl` bottom up, one row (first and last) per
  node, and `Core.followTD` top down, one row (`after(n)`) per node
  (`followTDRows`, one per node visited: `followTDRows_eq`). That these rows
  give Glushkov's automaton is `Proofs.FollowTD`;
* **the meets rows**: `P · (2 R + 1)`, the note's method by atoms (cut the
  alphabet at the at most `2 R` ends of the runs, one row per class, `P`
  ors). This part is the note's count, not a model: the model's plain search
  steps with `MeetTable`/`pairStep`, and its masked search reads `meetsAt`
  bit by bit;
* **the pair search**: `maskedC`, at most `2 + 2 P (P + 1)` (`maskedC_le`).

`useWork_le`: the sum is at most `2 · (N + P · (P + R)) + 3 P + 2`, with
`N`, `P` and `R` the expanded core's nodes, positions and runs (`Core.nodes`,
`Core.sets.length`, `Core.ranges`): **k = 2** on the core's cost.
`schemaWork_le`: for the uses of a schema whose costs sum to at most the
budget `B`, the work is at most `2 B` plus `3 P + 2` per use.

## Bridge from static counts (`patFacts`, `patRanges`, `useCost`) to expanded `Core`

Step 4 computes `patFacts`, `patRanges` and `useCost` without expanding
named patterns or counts; step 6 expands them into a `Core` (`expand`).
This file bridges the two:

* **Positions and ranges match exactly**: `expand_positions` proves
  `(expand env fuel k p).core.sets.length = (patFacts env p).positions`, and
  `expand_ranges_eq` proves `(expand env fuel k p).core.ranges = patRanges env p`.
* **Tag depth**: `expand_tagDepth_le` proves
  `(expand env fuel k p).core.tagDepth ≤ (patFacts env p).depth`.
* **Nodes**: for every pattern without an empty alternation `.alt []`
  (`Pat.NoEmptyAlt`, guaranteed of every parsed file by `parseFile_noEmptyAlt`),
  `expand_nodes_le` proves
  `(expand env fuel k p).core.nodes + 1 ≤ 2 · (patFacts env p).nodes + (patFacts env p).caps`.
  (The factor of 2 comes from binary sequences/alternations and literals, e.g.
  `"abc"` is 4 nodes as written and 5 as a core; the `+ caps` accounts for
  the `.tag 0` marker `loadPat` wraps around a named pattern with conditions.)
* **Per-use cost and work**: `expand_cost_le` and `expand_useWork_le` give
  `e.cost ≤ 2 · useCost env p + f.caps` and
  `e.useWork ≤ 4 · useCost env p + 3 · e.sets.length + 2 · f.caps` — the
  constant **4** on `useCost` (2 on `P · (P + R)` and 4 on `N`).
* **End to end from `load`**: `load_work` and `load_pat_withinLimits`
  discharge all hypotheses from `load input = .ok R`, proving every compiled
  `Core` (both all named pattern definitions and every rule pattern of
  `R.allPats`) satisfies `Core.WithinLimits` (`sets.length ≤ maxPositions`,
  `tagList ≠ [] → sets.length ≤ maxTaggedPositions`,
  `nodes + 1 ≤ 2 · maxNodes + maxCaptures`, `tagDepth ≤ maxNesting`), total
  `Core.cost ≤ 2 · loadBudget + uses · maxCaptures`, and total
  `Core.useWork ≤ 4 · loadBudget + ∑ (3 · P + 2 · maxCaptures)`.

(For expression sizes and nesting, `sizeForm` and `depthForm` are bridged to
evaluation and interval work in `Proofs.EvalCost` and `Proofs.LoadSized`.)
-/

namespace Haus.RuleLang
open Haus

/-! ## Core metrics and per-use work -/

/-- The nodes of a core pattern. -/
def Core.nodes : Core → Nat
  | .eps | .sym _ _ => 1
  | .seq a b | .alt a b => a.nodes + b.nodes + 1
  | .opt a | .star a | .tag _ a => a.nodes + 1

/-- The tag nesting depth of a core pattern. -/
def Core.tagDepth : Core → Nat
  | .eps | .sym _ _ => 0
  | .seq a b | .alt a b => max a.tagDepth b.tagDepth
  | .opt a | .star a => a.tagDepth
  | .tag _ a => a.tagDepth + 1

/-- The rows the top-down pass makes: one `after` row per node it visits. -/
def Core.followTDRows : Core → Nat
  | .eps | .sym _ _ => 1
  | .seq a b | .alt a b => a.followTDRows + b.followTDRows + 1
  | .opt a | .star a | .tag _ a => a.followTDRows + 1

theorem followTDRows_eq : ∀ e : Core, e.followTDRows = e.nodes
  | .eps | .sym _ _ => rfl
  | .seq a b | .alt a b => by simp [Core.followTDRows, Core.nodes, followTDRows_eq a, followTDRows_eq b]
  | .opt a | .star a | .tag _ a => by simp [Core.followTDRows, Core.nodes, followTDRows_eq a]

/-- The cost of a core as §7.8 counts a use: `N + P · (P + R)`. -/
def Core.cost (e : Core) : Nat := e.nodes + e.sets.length * (e.sets.length + e.ranges)

/-- The work of loading a use, in row operations: edges, meets rows, the masked pair search. -/
def Core.useWork (e : Core) : Nat :=
  (e.nodes + e.followTDRows) + e.sets.length * (2 * e.ranges + 1) + e.auto.maskedC.2

/-- **A use's work is at most twice its cost, plus `3 P + 2`.** -/
theorem useWork_le (e : Core) : e.useWork ≤ 2 * e.cost + 3 * e.sets.length + 2 := by
  have h := auto_maskedC_le e
  have h' := Auto.maskedC_le e.auto (auto_outInRange e)
  rw [auto_size] at h'
  unfold Core.useWork Core.cost
  rw [followTDRows_eq]
  generalize e.sets.length = P at h' ⊢
  generalize e.ranges = R
  generalize e.nodes = N
  have h1 : P * (2 * R + 1) = 2 * (P * R) + P := by rw [Nat.mul_add, Nat.mul_one, Nat.mul_left_comm]
  have h2 : 2 * P * (P + 1) = 2 * (P * P) + 2 * P := by rw [Nat.mul_assoc, Nat.mul_add P P 1, Nat.mul_one, Nat.mul_add]
  have h3 : 2 * (N + P * (P + R)) = 2 * N + 2 * (P * P) + 2 * (P * R) := by
    rw [Nat.mul_add P P R]; omega
  omega

/-- **A schema's load work**: uses whose costs sum to at most `B` take at most `2 B` row operations, plus `3 P + 2` per use. -/
theorem schemaWork_le (B : Nat) : ∀ (es : List Core), (es.map Core.cost).sum ≤ B →
    (es.map Core.useWork).sum ≤ 2 * B + (es.map fun e => 3 * e.sets.length + 2).sum
  | [], _ => by simp
  | e :: es, h => by
    simp only [List.map_cons, List.sum_cons] at h ⊢
    have he := useWork_le e
    have ih := schemaWork_le (B - e.cost) es (by omega)
    omega

/-- With the load budget: a schema that passes it does at most `2 · 2²⁴` row operations, plus `3 P + 2` per use. -/
theorem schemaWork_le_budget (es : List Core) (h : (es.map Core.cost).sum ≤ loadBudget) :
    (es.map Core.useWork).sum ≤ 2 * loadBudget + (es.map fun e => 3 * e.sets.length + 2).sum :=
  schemaWork_le loadBudget es h

/-! ## Core building-block metrics -/

theorem shift_nodes (n : Nat) : ∀ (e : Core), (e.shift n).nodes = e.nodes
  | .eps | .sym _ _ => rfl
  | .seq a b | .alt a b => by simp [Core.shift, Core.nodes, shift_nodes n a, shift_nodes n b]
  | .opt a | .star a | .tag _ a => by simp [Core.shift, Core.nodes, shift_nodes n a]

theorem shift_ranges (n : Nat) (e : Core) : (e.shift n).ranges = e.ranges := by
  simp only [Core.ranges, shift_sets]

theorem shift_tagDepth (n : Nat) : ∀ (e : Core), (e.shift n).tagDepth = e.tagDepth
  | .eps | .sym _ _ => rfl
  | .seq a b | .alt a b => by simp [Core.shift, Core.tagDepth, shift_tagDepth n a, shift_tagDepth n b]
  | .opt a | .star a | .tag _ a => by simp [Core.shift, Core.tagDepth, shift_tagDepth n a]

theorem ranges_eps : Core.eps.ranges = 0 := rfl
theorem ranges_sym (i : Nat) (s : CharSet) : (Core.sym i s).ranges = s.merged.length := by
  simp [Core.ranges, Core.sets]
theorem ranges_seq (a b : Core) : (Core.seq a b).ranges = a.ranges + b.ranges := by
  simp [Core.ranges, Core.sets]
theorem ranges_alt (a b : Core) : (Core.alt a b).ranges = a.ranges + b.ranges := by
  simp [Core.ranges, Core.sets]
theorem ranges_opt (a : Core) : (Core.opt a).ranges = a.ranges := rfl
theorem ranges_star (a : Core) : (Core.star a).ranges = a.ranges := rfl
theorem ranges_tag (k : Nat) (a : Core) : (Core.tag k a).ranges = a.ranges := rfl

theorem charSet_merged_singleton (r : Nat × Nat) : (CharSet.merged [r]).length = 1 := by
  simp [CharSet.merged]

theorem lit_sets_length : ∀ (cs : List Char), (Core.lit cs).sets.length = cs.length
  | [] => rfl
  | [_] => rfl
  | _ :: d :: r => by
    simp only [Core.lit, Core.sets, List.length_append, List.length_cons, List.length_nil,
      lit_sets_length (d :: r)]
    omega

theorem lit_ranges : ∀ (cs : List Char), (Core.lit cs).ranges = cs.length
  | [] => rfl
  | [_] => by simp only [Core.lit, ranges_sym, charSet_merged_singleton, List.length_singleton]
  | _ :: d :: r => by
    simp only [Core.lit, ranges_seq, ranges_sym, charSet_merged_singleton, lit_ranges (d :: r), List.length_cons]
    omega

theorem lit_nodes_le : ∀ (cs : List Char), (Core.lit cs).nodes + 1 ≤ 2 * (1 + cs.length)
  | [] => by simp [Core.lit, Core.nodes]
  | [_] => by simp [Core.lit, Core.nodes]
  | _ :: d :: r => by
    have ih := lit_nodes_le (d :: r)
    simp only [Core.lit, Core.nodes, List.length_cons] at ih ⊢
    omega

theorem lit_tagDepth : ∀ (cs : List Char), (Core.lit cs).tagDepth = 0
  | [] | [_] => rfl
  | _ :: d :: r => by simp [Core.lit, Core.tagDepth, lit_tagDepth (d :: r)]

theorem copies_sets_length (p : Core) : ∀ (n : Nat), (p.copies n).sets.length = n * p.sets.length
  | 0 => by simp [Core.copies, Core.sets]
  | 1 => by simp [Core.copies]
  | n + 2 => by
    simp only [Core.copies, Core.sets, List.length_append, copies_sets_length p (n + 1), Nat.succ_mul]
    omega

theorem copies_ranges (p : Core) : ∀ (n : Nat), (p.copies n).ranges = n * p.ranges
  | 0 => by simp [Core.copies, ranges_eps]
  | 1 => by simp [Core.copies]
  | n + 2 => by
    simp only [Core.copies, ranges_seq, copies_ranges p (n + 1), Nat.succ_mul]
    omega

theorem copies_nodes (p : Core) : ∀ (n : Nat), 1 ≤ n → (p.copies n).nodes + 1 = n * (p.nodes + 1)
  | 0, h => by omega
  | 1, _ => by simp [Core.copies]
  | n + 2, _ => by
    have ih := copies_nodes p (n + 1) (by omega)
    simp only [Core.copies, Core.nodes, Nat.succ_mul] at ih ⊢
    omega

theorem copies_tagDepth_le (p : Core) : ∀ (n : Nat), (p.copies n).tagDepth ≤ p.tagDepth
  | 0 => by simp [Core.copies, Core.tagDepth]
  | 1 => Nat.le_refl _
  | n + 2 => by
    have ih := copies_tagDepth_le p (n + 1)
    simp only [Core.copies, Core.tagDepth]
    omega

theorem upTo_sets_length (p : Core) : ∀ (n : Nat), (p.upTo n).sets.length = n * p.sets.length
  | 0 => by simp [Core.upTo, Core.sets]
  | 1 => by simp [Core.upTo, Core.sets]
  | n + 2 => by
    simp only [Core.upTo, Core.sets, List.length_append, upTo_sets_length p (n + 1), Nat.succ_mul]
    omega

theorem upTo_ranges (p : Core) : ∀ (n : Nat), (p.upTo n).ranges = n * p.ranges
  | 0 => by simp [Core.upTo, ranges_eps]
  | 1 => by simp [Core.upTo, ranges_opt]
  | n + 2 => by
    simp only [Core.upTo, ranges_opt, ranges_seq, upTo_ranges p (n + 1), Nat.succ_mul]
    omega

theorem upTo_nodes (p : Core) : ∀ (n : Nat), 1 ≤ n → (p.upTo n).nodes + 1 = n * (p.nodes + 2)
  | 0, h => by omega
  | 1, _ => by simp [Core.upTo, Core.nodes]
  | n + 2, _ => by
    have ih := upTo_nodes p (n + 1) (by omega)
    simp only [Core.upTo, Core.nodes, Nat.succ_mul] at ih ⊢
    omega

theorem upTo_tagDepth_le (p : Core) : ∀ (n : Nat), (p.upTo n).tagDepth ≤ p.tagDepth
  | 0 => by simp [Core.upTo, Core.tagDepth]
  | 1 => Nat.le_refl _
  | n + 2 => by
    have ih := upTo_tagDepth_le p (n + 1)
    simp only [Core.upTo, Core.tagDepth]
    omega

theorem count_sets_length_some (p : Core) {lo hi : Nat} (h : lo ≤ hi) :
    (Core.count p lo (some hi)).sets.length = hi * p.sets.length := by
  simp only [Core.count]
  split
  · next hle =>
    have heq : hi = lo := by omega
    subst heq; exact copies_sets_length p hi
  · split
    · next h0 =>
      have : lo = 0 := by simpa using h0
      subst this; simpa using upTo_sets_length p hi
    · simp only [Core.sets, List.length_append, copies_sets_length, upTo_sets_length, ← Nat.add_mul]
      rw [Nat.add_sub_cancel' h]

theorem count_ranges_some (p : Core) {lo hi : Nat} (h : lo ≤ hi) :
    (Core.count p lo (some hi)).ranges = hi * p.ranges := by
  simp only [Core.count]
  split
  · next hle =>
    have heq : hi = lo := by omega
    subst heq; exact copies_ranges p hi
  · split
    · next h0 =>
      have : lo = 0 := by simpa using h0
      subst this; simpa using upTo_ranges p hi
    · simp only [ranges_seq, copies_ranges, upTo_ranges, ← Nat.add_mul]
      rw [Nat.add_sub_cancel' h]

theorem count_nodes_some_le (p : Core) {lo hi fn : Nat} (h : lo ≤ hi) (hp : p.nodes + 1 ≤ 2 * fn) :
    (Core.count p lo (some hi)).nodes + 1 ≤ 2 * (1 + hi * fn + (hi - lo)) := by
  simp only [Core.count]
  split
  · next hle =>
    have heq : hi = lo := by omega
    subst heq
    cases hi with
    | zero => simp [Core.copies, Core.nodes]
    | succ k =>
      rw [copies_nodes p (k + 1) (by omega)]
      have h1 : (k + 1) * (p.nodes + 1) ≤ (k + 1) * (2 * fn) := Nat.mul_le_mul_left _ hp
      have h2 : (k + 1) * (2 * fn) = 2 * ((k + 1) * fn) := by rw [Nat.mul_left_comm]
      omega
  · next hlt =>
    split
    · next h0 =>
      have : lo = 0 := by simpa using h0
      subst this
      simp only [Nat.sub_zero]
      rw [upTo_nodes p hi (by omega)]
      have h1 : hi * (p.nodes + 2) = hi * (p.nodes + 1) + hi := by
        rw [show p.nodes + 2 = (p.nodes + 1) + 1 by omega, Nat.mul_add, Nat.mul_one]
      have h2 : hi * (p.nodes + 1) ≤ hi * (2 * fn) := Nat.mul_le_mul_left _ hp
      have h3 : hi * (2 * fn) = 2 * (hi * fn) := by rw [Nat.mul_left_comm]
      omega
    · next hne =>
      have hlo : 1 ≤ lo := by
        cases lo with
        | zero => simp at hne
        | succ _ => omega
      have hdiff : 1 ≤ hi - lo := by omega
      simp only [Core.nodes]
      have hc := copies_nodes p lo hlo
      have hu := upTo_nodes p (hi - lo) hdiff
      have h1 : (hi - lo) * (p.nodes + 2) = (hi - lo) * (p.nodes + 1) + (hi - lo) := by
        rw [show p.nodes + 2 = (p.nodes + 1) + 1 by omega, Nat.mul_add, Nat.mul_one]
      have h2 : lo * (p.nodes + 1) + (hi - lo) * (p.nodes + 1) = hi * (p.nodes + 1) := by
        rw [← Nat.add_mul, Nat.add_sub_cancel' h]
      have h3 : hi * (p.nodes + 1) ≤ hi * (2 * fn) := Nat.mul_le_mul_left _ hp
      have h4 : hi * (2 * fn) = 2 * (hi * fn) := by rw [Nat.mul_left_comm]
      omega

theorem count_sets_length_none (p : Core) (lo : Nat) :
    (Core.count p lo none).sets.length = (lo + 1) * p.sets.length := by
  simp only [Core.count]
  split
  · next h0 =>
    have : lo = 0 := by simpa using h0
    subst this; simp [Core.sets]
  · simp only [Core.sets, List.length_append, copies_sets_length, Nat.add_mul, Nat.one_mul]

theorem count_ranges_none (p : Core) (lo : Nat) :
    (Core.count p lo none).ranges = (lo + 1) * p.ranges := by
  simp only [Core.count]
  split
  · next h0 =>
    have : lo = 0 := by simpa using h0
    subst this; simp [ranges_star]
  · simp only [ranges_seq, ranges_star, copies_ranges, Nat.add_mul, Nat.one_mul]

theorem count_nodes_none_le (p : Core) {lo fn : Nat} (hp : p.nodes + 1 ≤ 2 * fn) :
    (Core.count p lo none).nodes + 1 ≤ 2 * (1 + lo * fn + 1 + fn) := by
  simp only [Core.count]
  split
  · next h0 =>
    have : lo = 0 := by simpa using h0
    subst this; simp only [Core.nodes, Nat.zero_mul]; omega
  · next hne =>
    have hlo : 1 ≤ lo := by
      cases lo with
      | zero => simp at hne
      | succ _ => omega
    simp only [Core.nodes]
    have hc := copies_nodes p lo hlo
    have h1 : lo * (p.nodes + 1) ≤ lo * (2 * fn) := Nat.mul_le_mul_left _ hp
    have h2 : lo * (2 * fn) = 2 * (lo * fn) := by rw [Nat.mul_left_comm]
    omega

theorem count_tagDepth_le (p : Core) (lo : Nat) (hi : Option Nat) :
    (Core.count p lo hi).tagDepth ≤ p.tagDepth := by
  cases hi with
  | some hi =>
    simp only [Core.count]
    split
    · exact copies_tagDepth_le p lo
    · split
      · exact upTo_tagDepth_le p _
      · simp only [Core.tagDepth]
        have := copies_tagDepth_le p lo
        have := upTo_tagDepth_le p (hi - lo)
        omega
  | none =>
    simp only [Core.count]
    split
    · exact Nat.le_refl _
    · simp only [Core.tagDepth]
      have := copies_tagDepth_le p lo
      omega

theorem seqs_sets_length : ∀ (cs : List Core), (Core.seqs cs).sets.length = (cs.map fun c => c.sets.length).sum
  | [] => rfl
  | [c] => by simp [Core.seqs]
  | c :: d :: r => by
    simp only [Core.seqs, Core.sets, List.length_append, List.map_cons, List.sum_cons, seqs_sets_length (d :: r)]

theorem seqs_ranges : ∀ (cs : List Core), (Core.seqs cs).ranges = (cs.map Core.ranges).sum
  | [] => rfl
  | [c] => by simp [Core.seqs]
  | c :: d :: r => by
    simp only [Core.seqs, ranges_seq, List.map_cons, List.sum_cons, seqs_ranges (d :: r)]

theorem seqs_nodes : ∀ (cs : List Core), cs ≠ [] → (Core.seqs cs).nodes + 1 = (cs.map fun c => c.nodes + 1).sum
  | [], h => absurd rfl h
  | [c], _ => by simp [Core.seqs]
  | c :: d :: r, _ => by
    have ih := seqs_nodes (d :: r) (by simp)
    simp only [Core.seqs, Core.nodes, List.map_cons, List.sum_cons] at ih ⊢
    omega

theorem seqs_tagDepth_le : ∀ (cs : List Core) (d : Nat), (∀ c ∈ cs, c.tagDepth ≤ d) → (Core.seqs cs).tagDepth ≤ d
  | [], _, _ => Nat.zero_le _
  | [c], _, h => h c List.mem_cons_self
  | c :: c' :: r, d, h => by
    have h1 := h c List.mem_cons_self
    have h2 := seqs_tagDepth_le (c' :: r) d fun x hx => h x (List.mem_cons_of_mem _ hx)
    change max c.tagDepth (Core.seqs (c' :: r)).tagDepth ≤ d
    omega

theorem alts_sets_length : ∀ (cs : List Core), (Core.alts cs).sets.length = (cs.map fun c => c.sets.length).sum
  | [] => rfl
  | [c] => by simp [Core.alts]
  | c :: d :: r => by
    simp only [Core.alts, Core.sets, List.length_append, List.map_cons, List.sum_cons, alts_sets_length (d :: r)]

theorem alts_ranges : ∀ (cs : List Core), (Core.alts cs).ranges = (cs.map Core.ranges).sum
  | [] => rfl
  | [c] => by simp [Core.alts]
  | c :: d :: r => by
    simp only [Core.alts, ranges_alt, List.map_cons, List.sum_cons, alts_ranges (d :: r)]

theorem alts_nodes : ∀ (cs : List Core), cs ≠ [] → (Core.alts cs).nodes + 1 = (cs.map fun c => c.nodes + 1).sum
  | [], h => absurd rfl h
  | [c], _ => by simp [Core.alts]
  | c :: d :: r, _ => by
    have ih := alts_nodes (d :: r) (by simp)
    simp only [Core.alts, Core.nodes, List.map_cons, List.sum_cons] at ih ⊢
    omega

theorem alts_tagDepth_le : ∀ (cs : List Core) (d : Nat), (∀ c ∈ cs, c.tagDepth ≤ d) → (Core.alts cs).tagDepth ≤ d
  | [], _, _ => Nat.zero_le _
  | [c], _, h => h c List.mem_cons_self
  | c :: c' :: r, d, h => by
    have h1 := h c List.mem_cons_self
    have h2 := alts_tagDepth_le (c' :: r) d fun x hx => h x (List.mem_cons_of_mem _ hx)
    change max c.tagDepth (Core.alts (c' :: r)).tagDepth ≤ d
    omega

/-! ## `PatFacts` and `patRanges` fold equations -/

theorem foldl_sum_proj (g : PatFacts → PatFacts → PatFacts) (π : PatFacts → Nat)
    (hg : ∀ a f, π (g a f) = π a + π f) :
    ∀ (fs : List PatFacts) (a : PatFacts), π (fs.foldl g a) = π a + (fs.map π).sum
  | [], a => by simp
  | f :: fs, a => by
    simp only [List.foldl_cons, List.map_cons, List.sum_cons]
    rw [foldl_sum_proj g π hg fs (g a f), hg a f]
    omega

theorem seqFacts_nodes (fs : List PatFacts) : (seqFacts fs).nodes = 1 + (fs.map (·.nodes)).sum := by
  unfold seqFacts; exact foldl_sum_proj _ (·.nodes) (fun _ _ => rfl) fs _

theorem seqFacts_positions (fs : List PatFacts) : (seqFacts fs).positions = (fs.map (·.positions)).sum := by
  unfold seqFacts
  have h := foldl_sum_proj (fun a f => ⟨a.nodes + f.nodes, a.positions + f.positions, a.caps + f.caps,
    max a.depth f.depth, addO a.longest f.longest, addO a.bound f.bound, a.nullable && f.nullable,
    a.digits && f.digits, a.condNodes + f.condNodes, a.tagged || f.tagged⟩) (·.positions) (fun _ _ => rfl) fs
    { zeroFacts with nodes := 1 }
  simpa [zeroFacts] using h

theorem foldl_max_depth (g : PatFacts → PatFacts → PatFacts)
    (hg : ∀ a f, (g a f).depth = max a.depth f.depth) :
    ∀ (fs : List PatFacts) (a : PatFacts), a.depth ≤ (fs.foldl g a).depth ∧ ∀ f ∈ fs, f.depth ≤ (fs.foldl g a).depth
  | [], a => ⟨Nat.le_refl _, fun _ h => by cases h⟩
  | f :: fs, a => by
    obtain ⟨h1, h2⟩ := foldl_max_depth g hg fs (g a f)
    have hgf := hg a f
    simp only [List.foldl_cons]
    refine ⟨by omega, fun f' hf' => ?_⟩
    rcases List.mem_cons.mp hf' with rfl | hf'
    · omega
    · exact h2 f' hf'

theorem seqFacts_depth_le (fs : List PatFacts) : ∀ f ∈ fs, f.depth ≤ (seqFacts fs).depth := by
  unfold seqFacts; exact (foldl_max_depth _ (fun _ _ => rfl) fs _).2

theorem altFacts_nodes_cons (f : PatFacts) (fs : List PatFacts) :
    (altFacts (f :: fs)).nodes = 1 + f.nodes + (fs.map (·.nodes)).sum := by
  simp only [altFacts]
  have h := foldl_sum_proj (fun a f => ⟨a.nodes + f.nodes, a.positions + f.positions, a.caps + f.caps,
    max a.depth f.depth, maxO a.longest f.longest, maxO a.bound f.bound, a.nullable || f.nullable,
    a.digits && f.digits, a.condNodes + f.condNodes, a.tagged || f.tagged⟩) (·.nodes) (fun _ _ => rfl) fs
    { f with nodes := f.nodes + 1 }
  simp only at h
  omega

theorem altFacts_positions : ∀ (fs : List PatFacts), (altFacts fs).positions = (fs.map (·.positions)).sum
  | [] => rfl
  | f :: fs => by
    unfold altFacts
    have h := foldl_sum_proj (fun a f => ⟨a.nodes + f.nodes, a.positions + f.positions, a.caps + f.caps,
      max a.depth f.depth, maxO a.longest f.longest, maxO a.bound f.bound, a.nullable || f.nullable,
      a.digits && f.digits, a.condNodes + f.condNodes, a.tagged || f.tagged⟩) (·.positions) (fun _ _ => rfl) fs
      { f with nodes := f.nodes + 1 }
    simpa only [List.map_cons, List.sum_cons] using h

theorem altFacts_depth_le : ∀ (fs : List PatFacts), ∀ f ∈ fs, f.depth ≤ (altFacts fs).depth
  | [], _, h => by cases h
  | f0 :: fs, f, hf => by
    unfold altFacts
    have h := foldl_max_depth (fun a f => ⟨a.nodes + f.nodes, a.positions + f.positions, a.caps + f.caps,
      max a.depth f.depth, maxO a.longest f.longest, maxO a.bound f.bound, a.nullable || f.nullable,
      a.digits && f.digits, a.condNodes + f.condNodes, a.tagged || f.tagged⟩) (fun _ _ => rfl) fs
      { f0 with nodes := f0.nodes + 1 }
    rcases List.mem_cons.mp hf with rfl | hf
    · exact h.1
    · exact h.2 f hf

theorem patRanges_seq (env : Env) (ps : List Pat) :
    patRanges env (.seq ps) = (ps.map (patRanges env)).sum := by
  rw [patRanges]; simp

theorem patRanges_alt (env : Env) (ps : List Pat) :
    patRanges env (.alt ps) = (ps.map (patRanges env)).sum := by
  rw [patRanges]; simp

/-! ## Non-empty alternations (guaranteed by the parser) -/

/-- A pattern has no empty alternation `.alt []` (true of every pattern `parseFile` builds). -/
def Pat.NoEmptyAlt : Pat → Prop
  | .lit _ | .range _ _ | .name _ => True
  | .group p | .opt p | .star p | .count p _ _ | .cap _ p _ => p.NoEmptyAlt
  | .seq ps => ∀ p ∈ ps, p.NoEmptyAlt
  | .alt ps => ps ≠ [] ∧ ∀ p ∈ ps, p.NoEmptyAlt
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

def Cond.NoEmptyAlt (cd : Cond) : Prop :=
  match cd.body with
  | .is _ p => p.NoEmptyAlt
  | .expr _ => True

def Clause.NoEmptyAlt : Clause → Prop
  | .tag p _ => p.NoEmptyAlt
  | .case _ conds => ∀ cd ∈ conds, cd.NoEmptyAlt

def Def.NoEmptyAlt : Def → Prop
  | .pat _ body conds => body.NoEmptyAlt ∧ ∀ cd ∈ conds, cd.NoEmptyAlt
  | .type _ _ _ (some r) => ∀ c ∈ r.clauses, c.NoEmptyAlt
  | _ => True

private theorem pbind_ok {α β : Type} {x : Parser.P α} {f : α → Parser.P β} {t t' : Text} {r : β}
    (h : (x >>= f).run t = .ok (r, t')) :
    ∃ a t1, x.run t = .ok (a, t1) ∧ (f a).run t1 = .ok (r, t') := by
  simp only [StateT.run_bind] at h
  cases hx : x.run t with
  | error e => rw [hx] at h; cases h
  | ok p => rw [hx] at h; exact ⟨p.1, p.2, rfl, h⟩

private theorem pfail_ok {α : Type} {c : Code} {s : String} {t t' : Text} {r : α}
    (h : (Parser.fail c s : Parser.P α).run t = .ok (r, t')) : False := by
  cases h

private theorem pexpected_ok {α : Type} {what : String} {t t' : Text} {r : α}
    (h : (Parse.expected what : Parser.P α).run t = .ok (r, t')) : False := by
  unfold Parse.expected at h
  obtain ⟨_, _, _, h⟩ := pbind_ok h
  exact pfail_ok h

private theorem parse_pat_noEmptyAlt : ∀ n : Nat,
    (∀ t p t', (Parse.pattern n).run t = .ok (p, t') → p.NoEmptyAlt) ∧
    (∀ acc t ps t', acc ≠ [] → (∀ p ∈ acc, p.NoEmptyAlt) → (Parse.alts n acc).run t = .ok (ps, t') →
      ps ≠ [] ∧ ∀ p ∈ ps, p.NoEmptyAlt) ∧
    (∀ t p t', (Parse.pseq n).run t = .ok (p, t') → p.NoEmptyAlt) ∧
    (∀ acc t ps t', (∀ p ∈ acc, p.NoEmptyAlt) → (Parse.parts n acc).run t = .ok (ps, t') →
      ∀ p ∈ ps, p.NoEmptyAlt) ∧
    (∀ t p t', (Parse.prep n).run t = .ok (p, t') → p.NoEmptyAlt) ∧
    (∀ t p t', (Parse.prim n).run t = .ok (p, t') → p.NoEmptyAlt)
  | 0 => ⟨fun _ _ _ h => (pfail_ok h).elim, fun _ _ _ _ _ _ h => (pfail_ok h).elim,
      fun _ _ _ h => (pfail_ok h).elim, fun _ _ _ _ _ h => (pfail_ok h).elim,
      fun _ _ _ h => (pfail_ok h).elim, fun _ _ _ h => (pfail_ok h).elim⟩
  | n + 1 => by
    obtain ⟨ihPat, ihAlts, ihSeq, ihParts, ihPrep, ihPrim⟩ := parse_pat_noEmptyAlt n
    refine ⟨?_, ?_, ?_, ?_, ?_, ?_⟩
    · intro t p t' h
      rw [Parse.pattern] at h
      obtain ⟨p1, t1, h1, h⟩ := pbind_ok h
      obtain ⟨ps, t2, h2, h⟩ := pbind_ok h
      have hp1 := ihSeq t p1 t1 h1
      have hps := ihAlts [p1] t1 ps t2 (by simp) (by simpa using hp1) h2
      cases ps with
      | nil => exact absurd rfl hps.1
      | cons q rest =>
        cases rest with
        | nil => cases h; exact hps.2 p List.mem_cons_self
        | cons b rest' => cases h; rw [Pat.NoEmptyAlt]; exact hps
    · intro acc t ps t' hne hacc h
      rw [Parse.alts] at h
      obtain ⟨b, t1, _, h⟩ := pbind_ok h
      cases b with
      | true =>
        simp only [ite_true] at h
        obtain ⟨_, t2, _, h⟩ := pbind_ok h
        obtain ⟨p1, t3, h1, h⟩ := pbind_ok h
        have hp1 := ihSeq t2 p1 t3 h1
        exact ihAlts (p1 :: acc) t3 ps t' (by simp) (fun p hp => by
          rcases List.mem_cons.mp hp with rfl | hp; exact hp1; exact hacc p hp) h
      | false =>
        simp only [Bool.false_eq_true, ite_false] at h
        cases h
        exact ⟨by simpa using hne, fun p hp => hacc p (List.mem_reverse.mp hp)⟩
    · intro t p t' h
      rw [Parse.pseq] at h
      obtain ⟨p1, t1, h1, h⟩ := pbind_ok h
      obtain ⟨ps, t2, h2, h⟩ := pbind_ok h
      have hp1 := ihPrep t p1 t1 h1
      have hps := ihParts [p1] t1 ps t2 (by simpa using hp1) h2
      cases ps with
      | nil => cases h; rw [Pat.NoEmptyAlt]; intro _ hm; cases hm
      | cons q rest =>
        cases rest with
        | nil => cases h; exact hps p List.mem_cons_self
        | cons b rest' => cases h; rw [Pat.NoEmptyAlt]; exact hps
    · intro acc t ps t' hacc h
      rw [Parse.parts] at h
      obtain ⟨_, t0, _, h⟩ := pbind_ok h
      dsimp only at h
      split at h -- a blank stands before the next part
      · obtain ⟨_, _, h1, _⟩ := pbind_ok h; exact (pexpected_ok h1).elim
      obtain ⟨_, t1, _, h⟩ := pbind_ok h
      obtain ⟨t2, t3, _, h⟩ := pbind_ok h
      split at h
      · obtain ⟨p1, t4, h1, h⟩ := pbind_ok h
        have hp1 := ihPrep t3 p1 t4 h1
        exact ihParts (p1 :: acc) t4 ps t' (fun p hp => by
          rcases List.mem_cons.mp hp with rfl | hp; exact hp1; exact hacc p hp) h
      · cases h; exact fun p hp => hacc p (List.mem_reverse.mp hp)
    · intro t p t' h
      rw [Parse.prep] at h
      obtain ⟨p1, t1, h1, h⟩ := pbind_ok h
      have hp1 := ihPrim t p1 t1 h1
      obtain ⟨t2, t3, _, h⟩ := pbind_ok h
      split at h
      · obtain ⟨_, _, _, h⟩ := pbind_ok h; cases h; rw [Pat.NoEmptyAlt]; exact hp1
      · obtain ⟨_, t4, _, h⟩ := pbind_ok h
        split at h
        · split at h
          · obtain ⟨lo, t5, _, h⟩ := pbind_ok h
            obtain ⟨t6, t7, _, h⟩ := pbind_ok h
            split at h
            · obtain ⟨_, t8, _, h⟩ := pbind_ok h
              split at h
              · split at h
                · obtain ⟨_, _, _, h⟩ := pbind_ok h; cases h; rw [Pat.NoEmptyAlt]; exact hp1
                · cases h; rw [Pat.NoEmptyAlt]; exact hp1
              · cases h; rw [Pat.NoEmptyAlt]; exact hp1
            · cases h; rw [Pat.NoEmptyAlt]; exact hp1
          · cases h; rw [Pat.NoEmptyAlt]; exact hp1
        · cases h; rw [Pat.NoEmptyAlt]; exact hp1
      · cases h; exact hp1
    · intro t p t' h
      rw [Parse.prim] at h
      obtain ⟨_, t1, _, h⟩ := pbind_ok h
      obtain ⟨t2, t3, _, h⟩ := pbind_ok h
      split at h
      · obtain ⟨s, t4, _, h⟩ := pbind_ok h
        obtain ⟨t5, t6, _, h⟩ := pbind_ok h
        split at h
        · obtain ⟨_, t7, _, h⟩ := pbind_ok h
          split at h
          · obtain ⟨_, _, _, h⟩ := pbind_ok h
            cases h; rw [Pat.NoEmptyAlt]; trivial
          · exact (pexpected_ok h).elim
        · cases h; rw [Pat.NoEmptyAlt]; trivial
      · obtain ⟨_, t4, _, h⟩ := pbind_ok h
        obtain ⟨p1, t5, h1, h⟩ := pbind_ok h
        obtain ⟨_, _, _, h⟩ := pbind_ok h
        cases h; rw [Pat.NoEmptyAlt]; exact ihPat t4 p1 t5 h1
      · obtain ⟨_, t4, _, h⟩ := pbind_ok h
        obtain ⟨x, t5, _, h⟩ := pbind_ok h
        obtain ⟨_, t6, _, h⟩ := pbind_ok h
        obtain ⟨p1, t7, h1, h⟩ := pbind_ok h
        have hp1 := ihPat t6 p1 t7 h1
        obtain ⟨b, t8, _, h⟩ := pbind_ok h
        cases b with
        | true =>
          simp only [ite_true] at h
          obtain ⟨_, _, _, h⟩ := pbind_ok h
          obtain ⟨_, _, _, h⟩ := pbind_ok h
          obtain ⟨b2, _, _, h⟩ := pbind_ok h
          cases b2 with
          | true =>
            simp only [ite_true] at h
            obtain ⟨_, _, _, h⟩ := pbind_ok h
            obtain ⟨_, _, _, h⟩ := pbind_ok h
            obtain ⟨_, _, _, h⟩ := pbind_ok h
            cases h; rw [Pat.NoEmptyAlt]; exact hp1
          | false =>
            simp only [Bool.false_eq_true, ite_false] at h
            obtain ⟨_, _, hfail, _⟩ := pbind_ok h
            exact (pexpected_ok hfail).elim
        | false =>
          simp only [Bool.false_eq_true, ite_false] at h
          obtain ⟨_, _, _, h⟩ := pbind_ok h
          cases h; rw [Pat.NoEmptyAlt]; exact hp1
      · split at h
        · obtain ⟨_, _, _, h⟩ := pbind_ok h; cases h; rw [Pat.NoEmptyAlt]; trivial
        · exact (pexpected_ok h).elim

private theorem parse_cond_noEmptyAlt (n : Nat) (t : Text) (cd : Cond) (t' : Text)
    (h : (Parse.cond n).run t = .ok (cd, t')) : cd.NoEmptyAlt := by
  unfold Parse.cond at h
  obtain ⟨_, t1, _, h⟩ := pbind_ok h
  obtain ⟨t2, t3, _, h⟩ := pbind_ok h
  dsimp only at h
  have hjp : ∀ body u, (do
      if ← Parse.isWord "otherwise" then
        Parser.skip 9
        pure { body := body, msg := some (← Parse.str) }
      else pure { body := body, msg := none } : Parser.P Cond).run u = .ok (cd, t') →
      cd.body = body := by
    intro body u hu
    obtain ⟨b, _, _, hu⟩ := pbind_ok hu
    cases b with
    | true =>
      simp only [ite_true] at hu
      obtain ⟨_, _, _, hu⟩ := pbind_ok hu
      obtain ⟨_, _, _, hu⟩ := pbind_ok hu
      cases hu; rfl
    | false =>
      simp only [Bool.false_eq_true, ite_false] at hu
      cases hu; rfl
  split at h
  · obtain ⟨x, t4, _, h⟩ := pbind_ok h
    obtain ⟨_, t5, _, h⟩ := pbind_ok h
    obtain ⟨p, t6, hp, h⟩ := pbind_ok h
    obtain ⟨body, t7, hb, h⟩ := pbind_ok h
    cases hb
    have hEq := hjp (.is x p) t6 h
    unfold Cond.NoEmptyAlt; rw [hEq]
    exact (parse_pat_noEmptyAlt n).1 t5 p t6 hp
  · obtain ⟨e, t4, _, h⟩ := pbind_ok h
    obtain ⟨body, t5, hb, h⟩ := pbind_ok h
    cases hb
    have hEq := hjp (.expr e) t4 h
    unfold Cond.NoEmptyAlt; rw [hEq]; trivial

private theorem parse_conds_noEmptyAlt (n : Nat) (stop : String → Bool) :
    ∀ k acc t cs t', (∀ cd ∈ acc, cd.NoEmptyAlt) → (Parse.conds n stop k acc).run t = .ok (cs, t') →
      ∀ cd ∈ cs, cd.NoEmptyAlt
  | 0, _, _, _, _, _, h => (pfail_ok h).elim
  | k + 1, acc, t, cs, t', hacc, h => by
    rw [Parse.conds] at h
    obtain ⟨c, t1, hc, h⟩ := pbind_ok h
    have hc' := parse_cond_noEmptyAlt n t c t1 hc
    have hacc' : ∀ cd ∈ c :: acc, cd.NoEmptyAlt := fun cd hcd => by
      rcases List.mem_cons.mp hcd with rfl | hcd; exact hc'; exact hacc cd hcd
    obtain ⟨b, t2, _, h⟩ := pbind_ok h
    cases b with
    | true =>
      simp only [ite_true] at h
      obtain ⟨_, t3, _, h⟩ := pbind_ok h
      obtain ⟨_, t4, _, h⟩ := pbind_ok h
      obtain ⟨_, t5, _, h⟩ := pbind_ok h
      split at h
      · cases h; exact fun cd hcd => hacc' cd (List.mem_reverse.mp hcd)
      · exact parse_conds_noEmptyAlt n stop k (c :: acc) t5 cs t' hacc' h
    | false =>
      simp only [Bool.false_eq_true, ite_false] at h
      cases h; exact fun cd hcd => hacc' cd (List.mem_reverse.mp hcd)

private theorem parse_clause_noEmptyAlt (n : Nat) (t : Text) (c : Clause) (t' : Text)
    (h : (Parse.clause n).run t = .ok (c, t')) : c.NoEmptyAlt := by
  unfold Parse.clause at h
  obtain ⟨b, t1, _, h⟩ := pbind_ok h
  cases b with
  | true =>
    simp only [ite_true] at h
    obtain ⟨_, t2, _, h⟩ := pbind_ok h
    obtain ⟨_, t3, _, h⟩ := pbind_ok h
    obtain ⟨p, t4, hp, h⟩ := pbind_ok h
    have hp' := (parse_pat_noEmptyAlt n).1 t3 p t4 hp
    obtain ⟨b2, _, _, h⟩ := pbind_ok h
    cases b2 with
    | true =>
      simp only [ite_true] at h
      obtain ⟨_, _, _, h⟩ := pbind_ok h
      obtain ⟨_, _, _, h⟩ := pbind_ok h
      cases h; exact hp'
    | false =>
      simp only [Bool.false_eq_true, ite_false] at h
      cases h; exact hp'
  | false =>
    simp only [Bool.false_eq_true, ite_false] at h
    obtain ⟨_, t2, _, h⟩ := pbind_ok h
    obtain ⟨_, t3, _, h⟩ := pbind_ok h
    obtain ⟨cs, t4, hcs, h⟩ := pbind_ok h
    have hcs' := parse_conds_noEmptyAlt n Parse.clauseEnd n [] t3 cs t4 (fun _ hm => by cases hm) hcs
    cases h
    exact hcs'

private theorem parse_rule_noEmptyAlt (n : Nat) (t : Text) (r : Rule) (t' : Text)
    (h : (Parse.rule n).run t = .ok (r, t')) : ∀ c ∈ r.clauses, c.NoEmptyAlt := by
  have hclauses : ∀ k acc t cs t', (∀ c ∈ acc, c.NoEmptyAlt) →
      (Parse.rule.clauses n k acc).run t = .ok (cs, t') → ∀ c ∈ cs, c.NoEmptyAlt := by
    intro k
    induction k with
    | zero => intro _ _ _ _ _ h; exact (pfail_ok h).elim
    | succ k ih =>
      intro acc t cs t' hacc h
      rw [Parse.rule.clauses] at h
      obtain ⟨b, t1, _, h⟩ := pbind_ok h
      cases b with
      | true =>
        simp only [ite_true] at h
        obtain ⟨_, t2, _, h⟩ := pbind_ok h
        obtain ⟨c, t3, hc, h⟩ := pbind_ok h
        have hc' := parse_clause_noEmptyAlt n t2 c t3 hc
        exact ih (c :: acc) t3 cs t' (fun x hx => by
          rcases List.mem_cons.mp hx with rfl | hx; exact hc'; exact hacc x hx) h
      | false =>
        simp only [Bool.false_eq_true, ite_false] at h
        cases h; exact fun x hx => hacc x (List.mem_reverse.mp hx)
  unfold Parse.rule at h
  obtain ⟨_, t1, _, h⟩ := pbind_ok h
  obtain ⟨cs, t2, hcs, h⟩ := pbind_ok h
  obtain ⟨_, t3, _, h⟩ := pbind_ok h
  split at h
  · exact (pexpected_ok h).elim
  · cases h; exact hclauses n [] t1 cs t2 (fun _ hm => by cases hm) hcs

private theorem parse_defs_noEmptyAlt (n : Nat) :
    ∀ k acc t ds t', (∀ d ∈ acc, d.NoEmptyAlt) → (Parse.defs n k acc).run t = .ok (ds, t') →
      ∀ d ∈ ds, d.NoEmptyAlt
  | 0, _, _, _, _, _, h => (pfail_ok h).elim
  | k + 1, acc, t, ds, t', hacc, h => by
    rw [Parse.defs] at h
    obtain ⟨_, t1, _, h⟩ := pbind_ok h
    obtain ⟨t2, t3, _, h⟩ := pbind_ok h
    split at h
    · cases h; exact fun d hd => hacc d (List.mem_reverse.mp hd)
    · split at h
      · obtain ⟨_, t4, _, h⟩ := pbind_ok h
        obtain ⟨_, t5, _, h⟩ := pbind_ok h
        obtain ⟨_, t6, _, h⟩ := pbind_ok h
        split at h
        · exact (pexpected_ok h).elim
        · exact parse_defs_noEmptyAlt n k acc t6 ds t' hacc h
      · dsimp only at h
        split at h
        · obtain ⟨_, t4, _, h⟩ := pbind_ok h
          obtain ⟨d, t5, hd, h⟩ := pbind_ok h
          have hd' : d.NoEmptyAlt := by
            unfold Parse.typeDef at hd
            obtain ⟨_, _, _, hd⟩ := pbind_ok hd
            obtain ⟨_, _, _, hd⟩ := pbind_ok hd
            obtain ⟨_, _, _, hd⟩ := pbind_ok hd
            obtain ⟨_, _, _, hd⟩ := pbind_ok hd
            obtain ⟨b, _, _, hd⟩ := pbind_ok hd
            cases b with
            | true =>
              simp only [ite_true] at hd
              obtain ⟨_, t6, _, hd⟩ := pbind_ok hd
              obtain ⟨r, t7, hr, hd⟩ := pbind_ok hd
              have hr' := parse_rule_noEmptyAlt n t6 r t7 hr
              cases hd; exact hr'
            | false =>
              simp only [Bool.false_eq_true, ite_false] at hd
              cases hd; trivial
          exact parse_defs_noEmptyAlt n k (d :: acc) t5 ds t' (fun x hx => by
            rcases List.mem_cons.mp hx with rfl | hx; exact hd'; exact hacc x hx) h
        · split at h
          · obtain ⟨_, t4, _, h⟩ := pbind_ok h
            obtain ⟨d, t5, hd, h⟩ := pbind_ok h
            have hd' : d.NoEmptyAlt := by
              unfold Parse.fnDef at hd
              obtain ⟨f, _, _, hd⟩ := pbind_ok hd
              obtain ⟨_, _, _, hd⟩ := pbind_ok hd
              obtain ⟨b, _, _, hd⟩ := pbind_ok hd
              dsimp only at hd
              have hjp : ∀ xs u, (do Parse.punct '='; pure (Def.fn f xs (← Parse.expr n)) : Parser.P Def).run u =
                  .ok (d, t5) → d.NoEmptyAlt := by
                intro xs u hu
                obtain ⟨_, _, _, hu⟩ := pbind_ok hu
                obtain ⟨_, _, _, hu⟩ := pbind_ok hu
                cases hu; trivial
              cases b with
              | true =>
                simp only [ite_true] at hd
                obtain ⟨_, _, _, hd⟩ := pbind_ok hd
                obtain ⟨_, _, _, hd⟩ := pbind_ok hd
                exact hjp _ _ hd
              | false =>
                simp only [Bool.false_eq_true, ite_false] at hd
                obtain ⟨_, _, _, hd⟩ := pbind_ok hd
                exact hjp _ _ hd
            exact parse_defs_noEmptyAlt n k (d :: acc) t5 ds t' (fun x hx => by
              rcases List.mem_cons.mp hx with rfl | hx; exact hd'; exact hacc x hx) h
          · split at h
            · obtain ⟨_, t4, _, h⟩ := pbind_ok h
              obtain ⟨d, t5, hd, h⟩ := pbind_ok h
              have hd' : d.NoEmptyAlt := by
                unfold Parse.patDef at hd
                obtain ⟨_, _, _, hd⟩ := pbind_ok hd
                obtain ⟨_, t6, _, hd⟩ := pbind_ok hd
                obtain ⟨body, t7, hbody, hd⟩ := pbind_ok hd
                have hb' := (parse_pat_noEmptyAlt n).1 t6 body t7 hbody
                obtain ⟨b, t8, _, hd⟩ := pbind_ok hd
                cases b with
                | true =>
                  simp only [ite_true] at hd
                  obtain ⟨_, t9, _, hd⟩ := pbind_ok hd
                  obtain ⟨cs, t10, hcs, hd⟩ := pbind_ok hd
                  have hcs' := parse_conds_noEmptyAlt n Parse.defStart n [] t9 cs t10 (fun _ hm => by cases hm) hcs
                  cases hd
                  exact ⟨hb', hcs'⟩
                | false =>
                  simp only [Bool.false_eq_true, ite_false] at hd
                  cases hd; exact ⟨hb', fun _ hm => by cases hm⟩
              exact parse_defs_noEmptyAlt n k (d :: acc) t5 ds t' (fun x hx => by
                rcases List.mem_cons.mp hx with rfl | hx; exact hd'; exact hacc x hx) h
            · split at h
              · obtain ⟨_, t4, _, h⟩ := pbind_ok h
                obtain ⟨d, t5, hd, h⟩ := pbind_ok h
                have hd' : d.NoEmptyAlt := by
                  unfold Parse.classDef at hd
                  obtain ⟨_, _, _, hd⟩ := pbind_ok hd
                  obtain ⟨_, _, _, hd⟩ := pbind_ok hd
                  obtain ⟨_, _, _, hd⟩ := pbind_ok hd
                  obtain ⟨_, _, _, hd⟩ := pbind_ok hd
                  cases hd; trivial
                exact parse_defs_noEmptyAlt n k (d :: acc) t5 ds t' (fun x hx => by
                  rcases List.mem_cons.mp hx with rfl | hx; exact hd'; exact hacc x hx) h
              · split at h
                · split at h -- no definition before it
                  · obtain ⟨_, _, h1, _⟩ := pbind_ok h; exact (pfail_ok h1).elim
                  obtain ⟨_, t4, _, h⟩ := pbind_ok h
                  obtain ⟨d, t5, hd, h⟩ := pbind_ok h
                  have hd' : d.NoEmptyAlt := by
                    unfold Parse.importDef at hd
                    obtain ⟨_, _, _, hd⟩ := pbind_ok hd
                    obtain ⟨_, _, _, hd⟩ := pbind_ok hd
                    split at hd
                    · exact (pexpected_ok hd).elim
                    · obtain ⟨_, _, _, hd⟩ := pbind_ok hd
                      obtain ⟨_, _, _, hd⟩ := pbind_ok hd
                      cases hd; trivial
                  exact parse_defs_noEmptyAlt n k (d :: acc) t5 ds t' (fun x hx => by
                    rcases List.mem_cons.mp hx with rfl | hx; exact hd'; exact hacc x hx) h
                · exact (pexpected_ok h).elim

private theorem run'_ok {α : Type} {x : Parser.P α} {t : Text} {a : α} (h : x.run' t = .ok a) :
    ∃ t', x.run t = .ok (a, t') := by
  unfold StateT.run' at h
  cases hx : x t with
  | error e => rw [hx] at h; cases h
  | ok p => rw [hx] at h; cases h; exact ⟨p.2, hx⟩

/-- **Every pattern `parseFile` builds has no empty alternation `.alt []`.** -/
theorem parseFile_noEmptyAlt {input : Text} {ds : List Def} (h : parseFile input = .ok ds) :
    ∀ d ∈ ds, d.NoEmptyAlt := by
  unfold parseFile at h
  dsimp only at h
  split at h
  · next ds' hrun =>
    split at h
    · cases h
    · cases h
      obtain ⟨t', hrun'⟩ := run'_ok hrun
      exact parse_defs_noEmptyAlt _ _ [] _ _ t' (fun _ hm => by cases hm) hrun'
  · cases h

/-! ## Bridging `patFacts`, `patRanges` and `useCost` to `expand` -/

/-- What `loadPat` establishes about a named pattern's expanded core against its static `PatFacts`. -/
structure PatEntry.SizeOk (P : PatEntry) : Prop where
  positions : P.core.sets.length = P.facts.positions
  nodes : P.core.nodes + 1 ≤ 2 * P.facts.nodes + P.facts.caps
  tagDepth : P.core.tagDepth ≤ P.facts.depth + 1

/-- Every named pattern in `env` has its core's size matched by its stored `PatFacts`. -/
def EnvSizeOk (env : Env) : Prop :=
  ∀ n P, env.lookup n = some (.pat P) → P.SizeOk

theorem EnvSizeOk.nil : EnvSizeOk [] := fun _ _ h => by cases h

theorem EnvSizeOk.cons_cls {env : Env} (h : EnvSizeOk env) (n : String) (s : CharSet) :
    EnvSizeOk ((n, .cls s) :: env) := by
  intro m P hl
  simp only [List.lookup_cons] at hl
  split at hl
  · cases hl
  · exact h m P hl

theorem EnvSizeOk.cons_fn {env : Env} (h : EnvSizeOk env) (n : String) (F : FnEntry) :
    EnvSizeOk ((n, .fn F) :: env) := by
  intro m P hl
  simp only [List.lookup_cons] at hl
  split at hl
  · cases hl
  · exact h m P hl

theorem EnvSizeOk.cons_pat {env : Env} (h : EnvSizeOk env) (n : String) (P : PatEntry) (hP : P.SizeOk) :
    EnvSizeOk ((n, .pat P) :: env) := by
  intro m Q hl
  simp only [List.lookup_cons] at hl
  split at hl
  · cases hl; exact hP
  · exact h m Q hl

private theorem pairs_sum_eq {α β : Type} {R : α → β → Prop} {f : α → Nat} {g : β → Nat}
    {as : List α} {bs : List β} (hp : Pairs R as bs) (h : ∀ a b, b ∈ bs → R a b → f a = g b) :
    (as.map f).sum = (bs.map g).sum := by
  induction hp with
  | nil => rfl
  | cons hab _ ih =>
    simp only [List.map_cons, List.sum_cons, h _ _ List.mem_cons_self hab,
      ih fun a b hb => h a b (List.mem_cons_of_mem _ hb)]

private theorem pairs_sum_le {α β : Type} {R : α → β → Prop} {f : α → Nat} {g : β → Nat}
    {as : List α} {bs : List β} (hp : Pairs R as bs) (h : ∀ a b, b ∈ bs → R a b → f a ≤ g b) :
    (as.map f).sum ≤ (bs.map g).sum := by
  induction hp with
  | nil => exact Nat.le_refl _
  | cons hab _ ih =>
    simp only [List.map_cons, List.sum_cons]
    have h1 := h _ _ List.mem_cons_self hab
    have h2 := ih fun a b hb => h a b (List.mem_cons_of_mem _ hb)
    omega

private theorem pairs_ne_nil {α β : Type} {R : α → β → Prop} {as : List α} {bs : List β}
    (hp : Pairs R as bs) (hb : bs ≠ []) : as ≠ [] := by
  cases hp with
  | nil => exact absurd rfl hb
  | cons => simp

private theorem pairs_append {α β : Type} {R : α → β → Prop} {as1 as2 : List α} {bs1 bs2 : List β}
    (h1 : Pairs R as1 bs1) (h2 : Pairs R as2 bs2) : Pairs R (as1 ++ as2) (bs1 ++ bs2) := by
  induction h1 with
  | nil => exact h2
  | cons hab _ ih => exact .cons hab ih

private theorem sum_map_add_mul {α : Type} (l : List α) (f g : α → Nat) :
    (l.map fun x => 2 * f x + g x).sum = 2 * (l.map f).sum + (l.map g).sum := by
  induction l with
  | nil => simp
  | cons x l ih => simp only [List.map_cons, List.sum_cons, ih]; omega

/-- **Exact positions bridge**: an expanded pattern has exactly `(patFacts env p).positions` positions. -/
theorem expand_positions (env : Env) (fuel : Nat) (hsz : EnvSizeOk env) {rep : Bool} {p : Pat}
    (hwf : PatWF env rep p) : ∀ k, (expand env fuel k p).core.sets.length = (patFacts env p).positions := by
  induction hwf with
  | @lit _ s =>
    intro k; rw [expand, patFacts]; simp only [lit_sets_length, String.length_toList]
  | range => intro k; rw [expand, patFacts]; rfl
  | cls h => intro k; rw [expand, patFacts, h]; rfl
  | @pat _ n P hc hl _ =>
    intro k; rw [expand, patFacts, hc]; simp only [hl, shift_sets]; exact (hsz n P hl).positions
  | group _ ih => intro k; rw [expand, patFacts]; exact ih k
  | opt _ ih => intro k; rw [expand, patFacts]; exact ih k
  | star _ ih => intro k; rw [expand, patFacts]; exact ih k
  | @count _ p lo hi _ hord ih =>
    intro k
    cases hi with
    | some hi =>
      rw [expand, patFacts]; simp only
      rw [count_sets_length_some _ (by simpa using hord), ih k]
    | none =>
      rw [expand, patFacts]; simp only
      rw [count_sets_length_none, ih k]
  | @cap x p r _ ih =>
    intro k
    rcases r with _ | ⟨lo, hi⟩ <;> rw [expand, patFacts] <;> exact ih (k + 1)
  | @seq _ ps _ ih =>
    intro k
    obtain ⟨xs, hp, h1, -⟩ := expand_parts env fuel k ps
    rw [expand_seq, patFacts_seq, seqFacts_positions]; dsimp only
    rw [h1, seqs_sets_length, List.map_map, List.map_map]
    exact pairs_sum_eq hp fun x q hq ⟨k', hk'⟩ => by subst hk'; exact ih q hq k'
  | @alt _ ps _ ih =>
    intro k
    obtain ⟨xs, hp, h1, -⟩ := expand_parts env fuel k ps
    rw [expand_alt, patFacts_alt, altFacts_positions]; dsimp only
    rw [h1, alts_sets_length, List.map_map, List.map_map]
    exact pairs_sum_eq hp fun x q hq ⟨k', hk'⟩ => by subst hk'; exact ih q hq k'

/-- **Exact ranges bridge**: an expanded pattern has exactly `patRanges env p` merged character-set ranges. -/
theorem expand_ranges_eq (env : Env) (fuel : Nat) {rep : Bool} {p : Pat}
    (hwf : PatWF env rep p) : ∀ k, (expand env fuel k p).core.ranges = patRanges env p := by
  induction hwf with
  | @lit _ s =>
    intro k; rw [expand, patRanges]; simp only [lit_ranges, String.length_toList]
  | range => intro k; rw [expand, patRanges]; exact charSet_merged_singleton _
  | cls h => intro k; rw [expand, patRanges, h]; exact ranges_sym 0 _
  | @pat _ n P hc hl _ =>
    intro k; rw [expand, patRanges, hc]; simp only [hl, shift_ranges]
  | group _ ih => intro k; rw [expand, patRanges]; exact ih k
  | opt _ ih => intro k; rw [expand, patRanges]; exact ih k
  | star _ ih => intro k; rw [expand, patRanges]; exact ih k
  | @count _ p lo hi _ hord ih =>
    intro k
    cases hi with
    | some hi =>
      rw [expand, patRanges]; simp only
      rw [count_ranges_some _ (by simpa using hord), ih k]
    | none =>
      rw [expand, patRanges]; simp only
      rw [count_ranges_none, ih k]
  | @cap x p r _ ih =>
    intro k
    rcases r with _ | ⟨lo, hi⟩ <;> rw [expand, patRanges] <;> exact ih (k + 1)
  | @seq _ ps _ ih =>
    intro k
    obtain ⟨xs, hp, h1, -⟩ := expand_parts env fuel k ps
    rw [expand_seq, patRanges_seq]; dsimp only
    rw [h1, seqs_ranges, List.map_map]
    exact pairs_sum_eq hp fun x q hq ⟨k', hk'⟩ => by subst hk'; exact ih q hq k'
  | @alt _ ps _ ih =>
    intro k
    obtain ⟨xs, hp, h1, -⟩ := expand_parts env fuel k ps
    rw [expand_alt, patRanges_alt]; dsimp only
    rw [h1, alts_ranges, List.map_map]
    exact pairs_sum_eq hp fun x q hq ⟨k', hk'⟩ => by subst hk'; exact ih q hq k'

/-- **Tag depth bridge**: an expanded pattern's tag nesting depth is at most `(patFacts env p).depth`. -/
theorem expand_tagDepth_le (env : Env) (fuel : Nat) (hsz : EnvSizeOk env) {rep : Bool} {p : Pat}
    (hwf : PatWF env rep p) : ∀ k, (expand env fuel k p).core.tagDepth ≤ (patFacts env p).depth := by
  induction hwf with
  | lit => intro k; rw [expand, patFacts]; simp [lit_tagDepth]
  | range => intro k; rw [expand, patFacts]; exact Nat.zero_le _
  | cls h => intro k; rw [expand, patFacts, h]; exact Nat.zero_le _
  | @pat _ n P hc hl _ =>
    intro k; rw [expand, patFacts, hc]; simp only [hl, shift_tagDepth]; exact (hsz n P hl).tagDepth
  | group _ ih => intro k; rw [expand, patFacts]; have := ih k; simp only; omega
  | opt _ ih => intro k; rw [expand, patFacts]; exact ih k
  | star _ ih => intro k; rw [expand, patFacts]; exact ih k
  | @count _ p lo hi _ _ ih =>
    intro k
    cases hi with
    | some hi =>
      rw [expand, patFacts]; simp only
      exact Nat.le_trans (count_tagDepth_le _ lo (some hi)) (ih k)
    | none =>
      rw [expand, patFacts]; simp only
      exact Nat.le_trans (count_tagDepth_le _ lo none) (ih k)
  | @cap x p r _ ih =>
    intro k
    rcases r with _ | ⟨lo, hi⟩ <;> rw [expand, patFacts] <;>
      · simp only [Core.tagDepth]; have := ih (k + 1); omega
  | @seq _ ps _ ih =>
    intro k
    obtain ⟨xs, hp, h1, -⟩ := expand_parts env fuel k ps
    rw [expand_seq, patFacts_seq]; dsimp only; rw [h1]
    refine seqs_tagDepth_le _ _ fun c hc => ?_
    obtain ⟨x, hx, rfl⟩ := List.mem_map.mp hc
    obtain ⟨q, hq, k', rfl⟩ := hp.mem x hx
    exact Nat.le_trans (ih q hq k') (seqFacts_depth_le _ _ (List.mem_map.mpr ⟨q, hq, rfl⟩))
  | @alt _ ps _ ih =>
    intro k
    obtain ⟨xs, hp, h1, -⟩ := expand_parts env fuel k ps
    rw [expand_alt, patFacts_alt]; dsimp only; rw [h1]
    refine alts_tagDepth_le _ _ fun c hc => ?_
    obtain ⟨x, hx, rfl⟩ := List.mem_map.mp hc
    obtain ⟨q, hq, k', rfl⟩ := hp.mem x hx
    exact Nat.le_trans (ih q hq k') (altFacts_depth_le _ _ (List.mem_map.mpr ⟨q, hq, rfl⟩))

/--
**Node count bridge**: for every well-scoped pattern without an empty alternation,
the expanded core's nodes satisfy `e.nodes + 1 ≤ 2 · f.nodes + f.caps`.
-/
theorem expand_nodes_le (env : Env) (fuel : Nat) (henv : EnvOk env) (hsz : EnvSizeOk env)
    {rep : Bool} {p : Pat} (hwf : PatWF env rep p) :
    p.NoEmptyAlt → ∀ k, (expand env fuel k p).core.nodes + 1 ≤ 2 * (patFacts env p).nodes + (patFacts env p).caps := by
  induction hwf with
  | @lit _ s =>
    intro _ k; rw [expand, patFacts]; simp only [Nat.add_zero]
    have := lit_nodes_le s.toList; rwa [String.length_toList] at this
  | range => intro _ k; rw [expand, patFacts]; simp [Core.nodes, oneFacts]
  | cls h => intro _ k; rw [expand, patFacts, h]; simp [Core.nodes, oneFacts]
  | @pat _ n P hc hl _ =>
    intro _ k; rw [expand, patFacts, hc]; simp only [hl, shift_nodes]; exact (hsz n P hl).nodes
  | group _ ih =>
    intro hne k; rw [Pat.NoEmptyAlt] at hne; rw [expand, patFacts]; exact ih hne k
  | opt _ ih =>
    intro hne k; rw [Pat.NoEmptyAlt] at hne; rw [expand, patFacts]
    have := ih hne k; simp only [Core.nodes]; omega
  | star _ ih =>
    intro hne k; rw [Pat.NoEmptyAlt] at hne; rw [expand, patFacts]
    have := ih hne k; simp only [Core.nodes]; omega
  | @count _ p lo hi hwf' hord ih =>
    intro hne k; rw [Pat.NoEmptyAlt] at hne
    have ht := (expand_ok env fuel henv hwf').1 rfl
    have hc0 := ((expand_ok env fuel henv hwf').2 k).caps0 ht
    have hih := ih hne k
    rw [hc0, Nat.add_zero] at hih
    cases hi with
    | some hi =>
      rw [expand, patFacts]; simp only [hc0, Nat.mul_zero, Nat.add_zero]
      exact count_nodes_some_le _ (by simpa using hord) hih
    | none =>
      rw [expand, patFacts]; simp only [hc0, Nat.mul_zero, Nat.add_zero]
      exact count_nodes_none_le _ hih
  | @cap x p r _ ih =>
    intro hne k; rw [Pat.NoEmptyAlt] at hne
    have := ih hne (k + 1)
    rcases r with _ | ⟨lo, hi⟩ <;> rw [expand, patFacts] <;> (simp only [Core.nodes]; omega)
  | @seq _ ps _ ih =>
    intro hne k; rw [Pat.NoEmptyAlt] at hne
    cases ps with
    | nil =>
      rw [expand_seq, patFacts_seq]; simp [Core.seqs, Core.nodes, seqFacts, zeroFacts]
    | cons q qs =>
      obtain ⟨xs, hp, h1, -⟩ := expand_parts env fuel k (q :: qs)
      have hxs : xs ≠ [] := pairs_ne_nil hp (by simp)
      rw [expand_seq, patFacts_seq]; dsimp only; rw [h1]
      rw [seqs_nodes _ (by simp [hxs]), List.map_map]
      have hsum := pairs_sum_le hp (f := fun x => x.core.nodes + 1)
        (g := fun r => 2 * (patFacts env r).nodes + (patFacts env r).caps) fun x r hr ⟨k', hk'⟩ => by
          subst hk'; exact ih r hr (hne r hr) k'
      rw [sum_map_add_mul] at hsum
      have hn := seqFacts_nodes ((q :: qs).map (patFacts env))
      have hc := (seqFacts_caps ((q :: qs).map (patFacts env))).1
      simp only [List.map_map, Function.comp_def] at hn hc ⊢
      omega
  | @alt _ ps _ ih =>
    intro hne k; rw [Pat.NoEmptyAlt] at hne
    cases ps with
    | nil => exact absurd rfl hne.1
    | cons q qs =>
      obtain ⟨xs, hp, h1, -⟩ := expand_parts env fuel k (q :: qs)
      have hxs : xs ≠ [] := pairs_ne_nil hp (by simp)
      rw [expand_alt, patFacts_alt]; dsimp only; rw [h1]
      rw [alts_nodes _ (by simp [hxs]), List.map_map]
      have hsum := pairs_sum_le hp (f := fun x => x.core.nodes + 1)
        (g := fun r => 2 * (patFacts env r).nodes + (patFacts env r).caps) fun x r hr ⟨k', hk'⟩ => by
          subst hk'; exact ih r hr (hne.2 r hr) k'
      rw [sum_map_add_mul] at hsum
      have hn := altFacts_nodes_cons (patFacts env q) (qs.map (patFacts env))
      have hc := (altFacts_caps ((q :: qs).map (patFacts env))).1
      simp only [List.map_cons, List.sum_cons, List.map_map, Function.comp_def] at hn hc hsum ⊢
      omega

/-- **Cost bridge**: an expanded pattern's `Core.cost` is at most `2 · useCost env p + caps`. -/
theorem expand_cost_le (env : Env) (fuel : Nat) (henv : EnvOk env) (hsz : EnvSizeOk env)
    {rep : Bool} {p : Pat} (hwf : PatWF env rep p) (hne : p.NoEmptyAlt) (k : Nat) :
    (expand env fuel k p).core.cost + 1 ≤
      2 * (patFacts env p).nodes + (patFacts env p).caps +
      (patFacts env p).positions * ((patFacts env p).positions + patRanges env p) ∧
    (expand env fuel k p).core.cost ≤ 2 * useCost env p + (patFacts env p).caps := by
  have hp := expand_positions env fuel hsz hwf k
  have hr := expand_ranges_eq env fuel hwf k
  have hn := expand_nodes_le env fuel henv hsz hwf hne k
  unfold Core.cost useCost
  dsimp only
  rw [hp, hr]
  omega

/--
**Work bridge**: an expanded pattern's `Core.useWork` is at most
`4 · useCost env p + 3 · P + 2 · caps` (constant **4** on `N`, **2** on `P · (P + R)`).
-/
theorem expand_useWork_le (env : Env) (fuel : Nat) (henv : EnvOk env) (hsz : EnvSizeOk env)
    {rep : Bool} {p : Pat} (hwf : PatWF env rep p) (hne : p.NoEmptyAlt) (k : Nat) :
    (expand env fuel k p).core.useWork ≤
      4 * (patFacts env p).nodes + 2 * ((patFacts env p).positions * ((patFacts env p).positions + patRanges env p)) +
      3 * (patFacts env p).positions + 2 * (patFacts env p).caps ∧
    (expand env fuel k p).core.useWork ≤
      4 * useCost env p + 3 * (expand env fuel k p).core.sets.length + 2 * (patFacts env p).caps := by
  have hw := useWork_le (expand env fuel k p).core
  have hc := (expand_cost_le env fuel henv hsz hwf hne k).1
  have hp := expand_positions env fuel hsz hwf k
  unfold useCost
  dsimp only
  rw [hp] at hw ⊢
  omega

/-! ## Limits and end-to-end bounds from `load` -/

/-- A compiled pattern `e : Core` satisfies the per-use size, position, and tag-depth limits. -/
structure Core.WithinLimits (e : Core) : Prop where
  positions : e.sets.length ≤ maxPositions
  taggedPositions : e.tagList ≠ [] → e.sets.length ≤ maxTaggedPositions
  nodes : e.nodes + 1 ≤ 2 * maxNodes + maxCaptures
  tagDepth : e.tagDepth ≤ maxNesting

theorem check_ok {b : Bool} {code : ErrCode} {reason : String} {u : Unit}
    (h : check b code reason = .ok u) : b = true := by
  unfold check at h
  split at h
  · assumption
  · cases h

theorem patLimits_ok {env : Env} {f : PatFacts} {p : Pat} {u : Unit}
    (h : patLimits env f p = .ok u) :
    f.nodes ≤ maxNodes ∧ f.positions ≤ maxPositions ∧ (!f.tagged || f.positions ≤ maxTaggedPositions) = true ∧
    f.caps ≤ maxCaptures ∧ f.depth ≤ maxNesting := by
  unfold patLimits at h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨_, h1, h⟩ := bind_ok h
  obtain ⟨_, h2, h⟩ := bind_ok h
  obtain ⟨_, h3, h⟩ := bind_ok h
  obtain ⟨_, h4, h⟩ := bind_ok h
  exact ⟨by simpa using check_ok h1, by simpa using check_ok h2, check_ok h3,
    by simpa using check_ok h4, by simpa using check_ok h⟩

theorem expand_withinLimits (env : Env) (fuel : Nat) (henv : EnvOk env) (hsz : EnvSizeOk env)
    {p : Pat} (hwf : PatWF env false p) (hne : p.NoEmptyAlt)
    (hlim : (patFacts env p).nodes ≤ maxNodes ∧ (patFacts env p).positions ≤ maxPositions ∧
      (!(patFacts env p).tagged || (patFacts env p).positions ≤ maxTaggedPositions) = true ∧
      (patFacts env p).caps ≤ maxCaptures ∧ (patFacts env p).depth ≤ maxNesting) (k : Nat) :
    (expand env fuel k p).core.WithinLimits ∧
    (expand env fuel k p).core.cost ≤ 2 * useCost env p + maxCaptures ∧
    (expand env fuel k p).core.useWork ≤
      4 * useCost env p + 3 * (expand env fuel k p).core.sets.length + 2 * maxCaptures := by
  obtain ⟨hn, hp, htp, hc, hd⟩ := hlim
  have hpos := expand_positions env fuel hsz hwf k
  have hnod := expand_nodes_le env fuel henv hsz hwf hne k
  have hdep := expand_tagDepth_le env fuel hsz hwf k
  have hcost := (expand_cost_le env fuel henv hsz hwf hne k).2
  have hwork := (expand_useWork_le env fuel henv hsz hwf hne k).2
  refine ⟨⟨by omega, fun hne_tags => ?_, by omega, by omega⟩, by omega, by omega⟩
  have htag : (patFacts env p).tagged = true := by
    cases ht : (patFacts env p).tagged with
    | true => rfl
    | false =>
      have hu := ((expand_ok env fuel henv hwf).2 k).untagged ht
      exact absurd ((untagged_iff _).mp hu) hne_tags
  simp only [htag, Bool.not_true, Bool.false_or, decide_eq_true_eq] at htp
  omega

/-- **A named pattern that loads** stores a size-accurate core (`P.SizeOk`), stays within the load budget,
and its compiled core satisfies `Core.WithinLimits` and the per-use cost and work bounds. -/
theorem loadPat_work {env : Env} {fuel : Nat} {tbl tbl' : KState} {spent : Nat} {body : Pat} {conds : List Cond}
    {P : PatEntry} (henv : EnvOk env) (hsz : EnvSizeOk env) (hne : body.NoEmptyAlt)
    (h : loadPat env fuel tbl spent body conds = .ok (P, tbl')) :
    P.SizeOk ∧ spent + useCost env body ≤ loadBudget ∧
    ∃ e : Core, e.WithinLimits ∧
      e.cost ≤ 2 * useCost env body + maxCaptures ∧
      e.useWork ≤ 4 * useCost env body + 3 * e.sets.length + 2 * maxCaptures := by
  unfold loadPat at h
  obtain ⟨⟨ctx, s⟩, h1, h⟩ := bind_ok h
  obtain ⟨a, t, h1, -⟩ := kbind_ok h1
  have hwf := scopePat_wf env fuel body false [] tbl a t h1
  dsimp only at h
  obtain ⟨_, _, h⟩ := bind_ok h -- textsChars
  obtain ⟨_, h4, h⟩ := bind_ok h -- patLimits
  obtain ⟨hn, hp, htp, hc, hd⟩ := patLimits_ok h4
  dsimp only at hn hp htp hc hd
  obtain ⟨_, _, h⟩ := bind_ok h -- condNodes
  obtain ⟨_, _, h⟩ := bind_ok h -- exprDepth
  obtain ⟨_, _, h⟩ := bind_ok h -- textsLength
  obtain ⟨_, hbud, h⟩ := bind_ok h -- loadBudget
  have hbud' : spent + useCost env body ≤ loadBudget := by simpa [LoadEval.budget] using check_ok hbud
  obtain ⟨_, _, h⟩ := bind_ok h -- capRanges
  obtain ⟨_, _, h⟩ := bind_ok h -- iv
  obtain ⟨x, hx, h⟩ := bind_ok h -- compilePat
  obtain ⟨rfl, -⟩ := compilePat_ok hx
  have hbf_lim : (patFacts env body).nodes ≤ maxNodes ∧ (patFacts env body).positions ≤ maxPositions ∧
      (!(patFacts env body).tagged || (patFacts env body).positions ≤ maxTaggedPositions) = true ∧
      (patFacts env body).caps ≤ maxCaptures ∧ (patFacts env body).depth ≤ maxNesting := by
    refine ⟨hn, hp, ?_, by split at hc <;> omega, hd⟩
    cases ht : (patFacts env body).tagged with
    | false => simp
    | true =>
      simp only [ht, Bool.true_or, Bool.not_true, Bool.false_or] at htp
      simpa using htp
  have hcore := expand_withinLimits env fuel henv hsz hwf hne hbf_lim (if !conds.isEmpty then 1 else 0)
  have hpos := expand_positions env fuel hsz hwf (if !conds.isEmpty then 1 else 0)
  have hnod := expand_nodes_le env fuel henv hsz hwf hne (if !conds.isEmpty then 1 else 0)
  have hdep := expand_tagDepth_le env fuel hsz hwf (if !conds.isEmpty then 1 else 0)
  refine ⟨?_, hbud', _, hcore⟩
  split at h
  · next hc' =>
    cases h
    simp only [hc', ite_true] at hpos hnod hdep ⊢
    exact ⟨hpos, by simp only [Core.nodes]; omega, by simp only [Core.tagDepth]; omega⟩
  · next hc' =>
    cases h
    simp only [hc', ite_false, Bool.false_eq_true] at hpos hnod hdep ⊢
    exact ⟨hpos, by dsimp only; omega, by dsimp only; omega⟩

/-- All compiled pattern uses (`IsC`) of a type's rule: its tag pattern (if any) and every `is` condition. -/
def CType.allPats (T : CType) : List IsC :=
  T.tagRule.toList ++ T.cases.flatMap fun bc => bc.2.filterMap fun
    | .is c => some c
    | .expr _ _ => none

/-- All compiled pattern uses (`IsC`) across every type of loaded rules. -/
def Rules.allPats (R : Rules) : List IsC :=
  R.types.flatMap CType.allPats

theorem mem_allPats_iff {T : CType} {c : IsC} : c ∈ T.allPats ↔ T.HasPat c := by
  unfold CType.allPats CType.HasPat
  simp only [List.mem_append, Option.mem_toList, List.mem_flatMap, List.mem_filterMap]
  constructor
  · rintro (h | ⟨bc, hbc, cc, hcc, h⟩)
    · exact .inl h
    · cases cc with
      | is c' => simp only [Option.some.injEq] at h; subst h; exact .inr ⟨bc, hbc, hcc⟩
      | expr _ _ => cases h
  · rintro (h | ⟨bc, hbc, hcc⟩)
    · exact .inl h
    · exact .inr ⟨bc, hbc, .is c, hcc, rfl⟩

/-- A compiled pattern `c` paired with an expanded core `e` within all per-use and budget bounds. -/
def PatOkBound (c : IsC) (e : Core) : Prop :=
  c.auto = e.auto ∧ e.WithinLimits ∧
  e.cost ≤ 2 * loadBudget + maxCaptures ∧
  e.useWork ≤ 4 * loadBudget + 3 * e.sets.length + 2 * maxCaptures

private def isTagClause : Clause → Bool
  | .tag _ _ => true
  | .case _ _ => false

private def condsCost (env : Env) (conds : List Cond) : Nat :=
  (conds.map fun cd => match cd.body with | .is _ p => useCost env p | .expr _ => 0).sum

private def casesPats (cs : List (Binder × List CCond)) : List IsC :=
  cs.flatMap fun bc => bc.2.filterMap fun | .is c => some c | .expr _ _ => none

private theorem ruleCost_append (env : Env) (a b : List Clause) :
    ruleCost env (a ++ b) = ruleCost env a + ruleCost env b := by
  simp [ruleCost, List.map_append, List.sum_append]

private theorem condsCost_append (env : Env) (a b : List Cond) :
    condsCost env (a ++ b) = condsCost env a + condsCost env b := by
  simp [condsCost, List.map_append, List.sum_append]

private theorem ruleCost_singleton_tag (env : Env) (p : Pat) (msg : Option String) :
    ruleCost env [Clause.tag p msg] = useCost env p := by
  simp [ruleCost]

private theorem condsCost_singleton_is (env : Env) (x : String) (p : Pat) (msg : Option String) :
    condsCost env [⟨.is x p, msg⟩] = useCost env p := by
  simp [condsCost]

private theorem condsCost_singleton_expr (env : Env) (e : Expr) (msg : Option String) :
    condsCost env [⟨.expr e, msg⟩] = 0 := by
  simp [condsCost]

private theorem le_ruleCost_of_mem_tag {env : Env} {p : Pat} {msg : Option String} {cs : List Clause}
    (h : Clause.tag p msg ∈ cs) : useCost env p ≤ ruleCost env cs := by
  induction cs with
  | nil => cases h
  | cons c cs ih =>
    simp only [ruleCost, List.map_cons, List.sum_cons]
    rcases List.mem_cons.mp h with rfl | h
    · exact Nat.le_add_right _ _
    · have := ih h; unfold ruleCost at this; omega

private theorem le_condsCost_of_mem_is {env : Env} {x : String} {p : Pat} {msg : Option String} {conds : List Cond}
    (h : (⟨.is x p, msg⟩ : Cond) ∈ conds) : useCost env p ≤ condsCost env conds := by
  induction conds with
  | nil => cases h
  | cons cd conds ih =>
    simp only [condsCost, List.map_cons, List.sum_cons]
    rcases List.mem_cons.mp h with rfl | h
    · exact Nat.le_add_right _ _
    · have := ih h; unfold condsCost at this; omega

private theorem condsCost_le_ruleCost {env : Env} {b : Binder} {conds : List Cond} {cs : List Clause}
    (h : Clause.case b conds ∈ cs) : condsCost env conds ≤ ruleCost env cs := by
  induction cs with
  | nil => cases h
  | cons c cs ih =>
    simp only [ruleCost, List.map_cons, List.sum_cons]
    rcases List.mem_cons.mp h with rfl | h
    · exact Nat.le_add_right _ _
    · have := ih h; unfold ruleCost at this; omega

/--
**A type's rule that loads** stays within the load budget, and every compiled pattern
in `T.allPats` comes from an expanded `Core` within limits whose `Core.cost` and `Core.useWork`
sums are bounded by `2 · ruleCost` and `4 · ruleCost` (plus the per-use linear terms).
-/
theorem loadType_work {env : Env} {types : Types} {fuel : Nat} {tbl tbl' : KState} {spent : Nat}
    {name : String} {ps : List String} {body : Ty} {r : Rule} {T : CType}
    (henv : EnvOk env) (hsz : EnvSizeOk env) (hne : ∀ c ∈ r.clauses, c.NoEmptyAlt)
    (h : loadType env types fuel tbl spent name ps body r = .ok (T, tbl')) :
    spent + ruleCost env r.clauses ≤ loadBudget ∧
    ∃ es : List Core,
      Pairs PatOkBound T.allPats es ∧
      (es.map Core.cost).sum ≤ 2 * ruleCost env r.clauses + es.length * maxCaptures ∧
      (es.map Core.useWork).sum ≤ 4 * ruleCost env r.clauses + (es.map fun e => 3 * e.sets.length + 2 * maxCaptures).sum := by
  unfold loadType at h
  split at h
  · obtain ⟨cases, hc, h⟩ := bind_ok h
    cases hc
    dsimp only at h
    obtain ⟨_, _, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h
    obtain ⟨st2, h2, h⟩ := bind_ok h
    obtain ⟨⟨_, kt⟩, h3, h⟩ := bind_ok h
    obtain ⟨_, _, h⟩ := bind_ok h -- textsChars
    obtain ⟨_, h4, h⟩ := bind_ok h -- step 4 size
    obtain ⟨_, _, h⟩ := bind_ok h -- examples count
    obtain ⟨_, _, h⟩ := bind_ok h -- textsLength
    obtain ⟨_, hbud, h⟩ := bind_ok h -- loadBudget
    have hbud' : spent + ruleCost env r.clauses ≤ loadBudget := by
      simpa [LoadEval.budget] using check_ok hbud
    obtain ⟨_, _, h⟩ := bind_ok h -- step 5
    obtain ⟨st6, h6, h⟩ := bind_ok h -- step 6
    obtain ⟨_, _, h⟩ := bind_ok h -- step 7
    cases h
    -- Step 2: bindings length and at most one tag clause
    have H2 := forIn_inv _ _ (fun pre (st : List String × List (List (String × String))) =>
      st.2.length = pre.length ∧
      ((∃ p m, Clause.tag p m ∈ pre) → "" ∈ st.1) ∧
      (pre.filter isTagClause).length ≤ 1) ?s2 _
      ⟨rfl, ⟨(fun ⟨_, _, hm⟩ => by cases hm), by simp⟩⟩ _ h2
    case s2 =>
      intro pre a rest s rr hcl hI hf
      cases a with
      | case b conds =>
        obtain ⟨_, _, hf⟩ := bind_ok hf
        split at hf
        · obtain ⟨_, _, hf⟩ := bind_ok hf -- no payload beside a tag clause
          obtain ⟨bs, _, hf⟩ := bind_ok hf
          cases hf
          refine ⟨_, rfl, by simp [hI.1], ⟨fun ⟨p, m, hm⟩ => ?_, by simpa [isTagClause] using hI.2.2⟩⟩
          rcases List.mem_append.mp hm with hm | hm
          · exact List.mem_cons_of_mem _ (hI.2.1 ⟨p, m, hm⟩)
          · simp at hm
        · obtain ⟨_, h', _⟩ := bind_ok hf; cases h'
      | tag p msg =>
        obtain ⟨_, hnot, hf⟩ := bind_ok hf
        cases hf
        have hnot' : "" ∉ s.1 := by simpa using check_ok hnot
        have hnoTag : ∀ p' m', Clause.tag p' m' ∉ pre := fun p' m' hm => hnot' (hI.2.1 ⟨p', m', hm⟩)
        have hfilt : pre.filter isTagClause = [] := by
          apply List.eq_nil_iff_forall_not_mem.mpr
          intro c hc
          obtain ⟨hc1, hc2⟩ := List.mem_filter.mp hc
          cases c with
          | tag p' m' => exact hnoTag p' m' hc1
          | case _ _ => simp [isTagClause] at hc2
        refine ⟨_, rfl, by simp [hI.1], ⟨fun _ => List.mem_cons_self, ?_⟩⟩
        rw [List.filter_append, hfilt, List.nil_append]
        exact List.length_filter_le _ _
    -- Step 3: PatWF for every pattern in every clause
    obtain ⟨_, kt', h3, hkt⟩ := kbind_ok h3
    cases hkt
    have H3 := forIn_inv_k _ _ (fun pre _ _ => ∀ cb ∈ pre, match cb.1 with
      | .tag p _ => PatWF env false p
      | .case _ conds => ∀ cd ∈ conds, match cd.body with | .is _ p => PatWF env false p | .expr _ => True)
      ?s3 _ _ (fun _ hm => by cases hm) _ _ h3
    case s3 =>
      intro pre a rest s t rr t' _ hI hf
      obtain ⟨c, bs⟩ := a
      cases c with
      | tag p msg =>
        obtain ⟨caps, t1, h1, hf⟩ := kbind_ok hf
        cases hf
        refine ⟨_, rfl, fun cb hcb => ?_⟩
        rcases List.mem_append.mp hcb with hcb | hcb
        · exact hI cb hcb
        · simp only [List.mem_singleton] at hcb; subst hcb
          exact scopePat_wf env fuel p false [] t caps _ h1
      | case b conds =>
        obtain ⟨_, t1, _, hf⟩ := kbind_ok hf
        obtain ⟨ctx', t2, h2, hf⟩ := kbind_ok hf
        cases hf
        have H := forIn_inv_k _ _ (fun pre' _ _ => ∀ cd ∈ pre', match cd.body with
            | .is _ p => PatWF env false p | .expr _ => True) ?s3' _ _ (fun _ hm => by cases hm) _ _ h2
        case s3' =>
          intro pre' cd rest' ctx u r' u' _ hJ hg
          obtain ⟨body', msg'⟩ := cd
          cases body' with
          | expr e =>
            obtain ⟨_, _, _, hg⟩ := kbind_ok hg
            cases hg
            refine ⟨_, rfl, fun cd' hcd => ?_⟩
            rcases List.mem_append.mp hcd with hcd | hcd
            · exact hJ cd' hcd
            · simp only [List.mem_singleton] at hcd; subst hcd; trivial
          | is x p =>
            dsimp only at hg
            split at hg
            · obtain ⟨_, u1, _, hg⟩ := kbind_ok hg
              obtain ⟨caps, u2, g2, hg⟩ := kbind_ok hg
              have hwf_p := scopePat_wf env fuel p false _ u1 caps u2 g2
              cases hg
              refine ⟨_, rfl, fun cd' hcd => ?_⟩
              rcases List.mem_append.mp hcd with hcd | hcd
              · exact hJ cd' hcd
              · simp only [List.mem_singleton] at hcd; subst hcd
                exact hwf_p
            · obtain ⟨_, _, g1, _⟩ := kbind_ok hg; exact (bad_ok g1).elim
        refine ⟨_, rfl, fun cb hcb => ?_⟩
        rcases List.mem_append.mp hcb with hcb | hcb
        · exact hI cb hcb
        · simp only [List.mem_singleton] at hcb; subst hcb; exact H
    have hWF : ∀ c ∈ r.clauses, match c with
        | .tag p _ => PatWF env false p
        | .case _ conds => ∀ cd ∈ conds, match cd.body with | .is _ p => PatWF env false p | .expr _ => True := by
      intro c hc
      obtain ⟨bs, hbs⟩ := mem_zip_of_length (Nat.le_of_eq H2.1.symm) hc
      exact H3 _ hbs
    -- Step 4: patLimits for every pattern in every clause
    have H4 := forIn_inv _ _ (fun pre _ => ∀ c ∈ pre, match c with
      | .tag p _ => patLimits env (patFacts env p) p = .ok ()
      | .case _ conds => ∀ cd ∈ conds, match cd.body with
          | .is _ p => patLimits env (patFacts env p) p = .ok () | .expr _ => True)
      ?s4 _ (fun _ hm => by cases hm) _ h4
    case s4 =>
      intro pre a rest _ rr _ hI hf
      cases a with
      | tag p msg =>
        obtain ⟨u, h1, hf⟩ := bind_ok hf
        obtain ⟨_, _, hf⟩ := bind_ok hf
        cases hf; cases u
        refine ⟨_, rfl, fun c hc => ?_⟩
        rcases List.mem_append.mp hc with hc | hc
        · exact hI c hc
        · simp only [List.mem_singleton] at hc; subst hc; exact h1
      | case b conds =>
        obtain ⟨_, _, hf⟩ := bind_ok hf
        obtain ⟨_, hn, hf⟩ := bind_ok hf
        obtain ⟨_, _, hf⟩ := bind_ok hf
        cases hf
        have H := forIn_inv _ _ (fun pre' _ => ∀ cd ∈ pre', match cd.body with
            | .is _ p => patLimits env (patFacts env p) p = .ok () | .expr _ => True)
          ?s4' _ (fun _ hm => by cases hm) _ hn
        case s4' =>
          intro pre' cd rest' _ r'' _ hJ hg
          obtain ⟨body', msg'⟩ := cd
          cases body' with
          | is x p =>
            obtain ⟨_, _, hg⟩ := bind_ok hg
            obtain ⟨u, g1, hg⟩ := bind_ok hg
            cases hg; cases u
            refine ⟨_, rfl, fun cd' hcd => ?_⟩
            rcases List.mem_append.mp hcd with hcd | hcd
            · exact hJ cd' hcd
            · simp only [List.mem_singleton] at hcd; subst hcd; exact g1
          | expr e =>
            obtain ⟨_, _, hg⟩ := bind_ok hg
            cases hg
            refine ⟨_, rfl, fun cd' hcd => ?_⟩
            rcases List.mem_append.mp hcd with hcd | hcd
            · exact hJ cd' hcd
            · simp only [List.mem_singleton] at hcd; subst hcd; trivial
        refine ⟨_, rfl, fun c hc => ?_⟩
        rcases List.mem_append.mp hc with hc | hc
        · exact hI c hc
        · simp only [List.mem_singleton] at hc; subst hc; exact H
    -- Step 6: build paired Cores with bounded cost and useWork
    have H6 := forIn_inv _ _ (fun pre (st : Option IsC × List (Binder × List CCond)) =>
      (st.1.isSome → ∃ p m, Clause.tag p m ∈ pre) ∧
      ∃ es : List Core,
        Pairs PatOkBound (st.1.toList ++ casesPats st.2) es ∧
        (es.map Core.cost).sum ≤ 2 * ruleCost env pre + es.length * maxCaptures ∧
        (es.map Core.useWork).sum ≤ 4 * ruleCost env pre + (es.map fun e => 3 * e.sets.length + 2 * maxCaptures).sum)
      ?s6 _ ⟨(fun h => by cases h), ⟨[], .nil, by simp [ruleCost], by simp [ruleCost]⟩⟩ _ h6
    case s6 =>
      intro pre a rest s r' hcl hI hf
      have ha_mem : a ∈ r.clauses := by rw [hcl]; simp
      have ha_wf := hWF a ha_mem
      have ha_lim := H4 a ha_mem
      have ha_ne := hne a ha_mem
      obtain ⟨hTagSome, es, hP, hCost, hWork⟩ := hI
      cases a with
      | tag p msg =>
        obtain ⟨x, hx, hf⟩ := bind_ok hf
        obtain ⟨_, _, hf⟩ := bind_ok hf
        cases hf
        have hA := compilePat_auto hx
        obtain ⟨rfl, -⟩ := compilePat_ok hx
        have hPrevNone : s.1 = none := by
          cases hs1 : s.1 with
          | none => rfl
          | some _ =>
            obtain ⟨p', m', hpm⟩ := hTagSome (by simp [hs1])
            have hcnt := H2.2.2
            rw [hcl, List.filter_append, List.filter_cons] at hcnt
            simp only [isTagClause, ite_true, List.length_append, List.length_cons] at hcnt
            have hpos_pre : 1 ≤ (pre.filter isTagClause).length :=
              List.length_pos_of_mem (List.mem_filter.mpr ⟨hpm, rfl⟩)
            omega
        have hlim := expand_withinLimits env fuel henv hsz ha_wf ha_ne (patLimits_ok ha_lim) 0
        have huse_le : useCost env p ≤ loadBudget := Nat.le_trans (le_ruleCost_of_mem_tag ha_mem) (by omega)
        have hpok : PatOkBound ⟨"", (compilePat env fuel p).2, (expand env fuel 0 p).next, none,
            (expand env fuel 0 p).checks, [], msg⟩ (expand env fuel 0 p).core :=
          ⟨hA, hlim.1, by have := hlim.2.1; omega, by have := hlim.2.2; omega⟩
        refine ⟨_, rfl, ⟨fun _ => ⟨p, msg, by simp⟩, (expand env fuel 0 p).core :: es, ?_, ?_, ?_⟩⟩
        · rw [hPrevNone] at hP
          simpa only [Option.toList_some, Option.toList_none, List.nil_append, List.cons_append] using
            Pairs.cons hpok hP
        · rw [ruleCost_append, ruleCost_singleton_tag]
          simp only [List.map_cons, List.sum_cons, List.length_cons, Nat.succ_mul]
          have := hlim.2.1
          omega
        · rw [ruleCost_append, ruleCost_singleton_tag]
          simp only [List.map_cons, List.sum_cons]
          have := hlim.2.2
          omega
      | case b conds =>
        obtain ⟨out, hout, hf⟩ := bind_ok hf
        cases hf
        have hcase_le : condsCost env conds ≤ loadBudget :=
          Nat.le_trans (condsCost_le_ruleCost ha_mem) (by omega)
        have H := forIn_inv _ _ (fun pre' (out : List CCond) =>
          ∃ es' : List Core,
            Pairs PatOkBound
              (out.filterMap fun | .is c => some c | .expr _ _ => none) es' ∧
            (es'.map Core.cost).sum ≤ 2 * condsCost env pre' + es'.length * maxCaptures ∧
            (es'.map Core.useWork).sum ≤
              4 * condsCost env pre' + (es'.map fun e => 3 * e.sets.length + 2 * maxCaptures).sum)
          ?s6' _ ⟨[], .nil, by simp [condsCost], by simp [condsCost]⟩ _ hout
        case s6' =>
          intro pre' cd rest' out' r'' hconds hJ hg
          have hcd_mem : cd ∈ conds := by rw [hconds]; simp
          obtain ⟨es', hP', hCost', hWork'⟩ := hJ
          obtain ⟨body', msg'⟩ := cd
          cases body' with
          | expr e =>
            cases hg
            refine ⟨_, rfl, es', ?_, ?_, ?_⟩
            · simpa [List.filterMap_append] using hP'
            · rw [condsCost_append, condsCost_singleton_expr]; omega
            · rw [condsCost_append, condsCost_singleton_expr]; omega
          | is x p =>
            obtain ⟨ex, hex, hg⟩ := bind_ok hg
            cases hg
            have hA := compilePat_auto hex
            obtain ⟨rfl, -⟩ := compilePat_ok hex
            have hcd_wf : PatWF env false p := ha_wf _ hcd_mem
            have hcd_lim : patLimits env (patFacts env p) p = .ok () := ha_lim _ hcd_mem
            have hcd_ne : p.NoEmptyAlt := ha_ne _ hcd_mem
            have hlim := expand_withinLimits env fuel henv hsz hcd_wf hcd_ne (patLimits_ok hcd_lim) 0
            have huse_le : useCost env p ≤ loadBudget :=
              Nat.le_trans (le_condsCost_of_mem_is hcd_mem) hcase_le
            have hpok : PatOkBound ⟨x, (compilePat env fuel p).2, (expand env fuel 0 p).next,
                minO (patFacts env p).bound (wholeBound p (condExprs conds)),
                (expand env fuel 0 p).checks, (expand env fuel 0 p).caps, msg'⟩ (expand env fuel 0 p).core :=
              ⟨hA, hlim.1, by have := hlim.2.1; omega, by have := hlim.2.2; omega⟩
            refine ⟨_, rfl, es' ++ [(expand env fuel 0 p).core], ?_, ?_, ?_⟩
            · rw [List.filterMap_append]
              exact pairs_append hP' (Pairs.cons hpok .nil)
            · rw [condsCost_append, condsCost_singleton_is, List.map_append, List.sum_append, List.length_append]
              simp only [List.map_cons, List.map_nil, List.sum_cons, List.sum_nil, List.length_singleton,
                Nat.add_zero, Nat.add_mul, Nat.one_mul]
              have := hlim.2.1
              omega
            · rw [condsCost_append, condsCost_singleton_is, List.map_append, List.sum_append, List.map_append, List.sum_append]
              simp only [List.map_cons, List.map_nil, List.sum_cons, List.sum_nil, Nat.add_zero]
              have := hlim.2.2
              omega
        obtain ⟨es', hP', hCost', hWork'⟩ := H
        refine ⟨_, rfl, ⟨fun hs => let ⟨p, m, hm⟩ := hTagSome hs; ⟨p, m, by simp [hm]⟩, es ++ es', ?_, ?_, ?_⟩⟩
        · have hcp : casesPats (s.2 ++ [(b, out)]) =
              casesPats s.2 ++ (out.filterMap fun | .is c => some c | .expr _ _ => none) := by
            simp [casesPats, List.flatMap_append]
          rw [hcp, ← List.append_assoc]
          exact pairs_append hP hP'
        · rw [ruleCost_append, List.map_append, List.sum_append, List.length_append, Nat.add_mul]
          have hrc : ruleCost env [Clause.case b conds] = condsCost env conds := by
            simp only [ruleCost, condsCost, List.map_cons, List.map_nil, List.sum_cons, List.sum_nil, Nat.add_zero]; rfl
          rw [hrc]
          omega
        · rw [ruleCost_append, List.map_append, List.sum_append, List.map_append, List.sum_append]
          have hrc : ruleCost env [Clause.case b conds] = condsCost env conds := by
            simp only [ruleCost, condsCost, List.map_cons, List.map_nil, List.sum_cons, List.sum_nil, Nat.add_zero]; rfl
          rw [hrc]
          omega
    exact ⟨hbud', H6.2⟩
  · obtain ⟨_, h1, _⟩ := bind_ok h; cases h1

/--
**The definitions of a file that load** preserve `EnvSizeOk`, stay within `loadBudget`, and
produce expanded cores for every compiled rule pattern (`esRules`) and every compiled pattern
overall including named pattern definitions (`esAll`), all within limits and bounded in cost
and work by `2 · loadBudget` and `4 · loadBudget` (plus per-use linear terms).
-/
theorem loadDefs_work (types : Types) (fuel : Nat) :
    ∀ (ds : List Def) (env : Env) (acc : List CType) (seen : List String) (tbl : KState) (spent : Nat)
      (env' : Env) (ts : List CType),
      EnvOk env → EnvSizeOk env → (∀ d ∈ ds, d.NoEmptyAlt) → spent ≤ loadBudget →
      loadDefs types fuel env acc seen tbl spent ds = .ok (env', ts) →
      EnvSizeOk env' ∧
      ∃ (more : List CType) (spent' : Nat) (esRules esAll : List Core),
        ts = acc ++ more ∧ spent ≤ spent' ∧ spent' ≤ loadBudget ∧
        (∀ e ∈ esAll, e.WithinLimits) ∧
        Pairs PatOkBound (more.flatMap CType.allPats) esRules ∧
        (esRules.map Core.cost).sum ≤ 2 * (spent' - spent) + esRules.length * maxCaptures ∧
        (esRules.map Core.useWork).sum ≤
          4 * (spent' - spent) + (esRules.map fun e => 3 * e.sets.length + 2 * maxCaptures).sum ∧
        (esAll.map Core.cost).sum ≤ 2 * (spent' - spent) + esAll.length * maxCaptures ∧
        (esAll.map Core.useWork).sum ≤
          4 * (spent' - spent) + (esAll.map fun e => 3 * e.sets.length + 2 * maxCaptures).sum
  | [], env, acc, _, _, spent, env', ts, _, hsz, _, hsp, h => by
    simp only [loadDefs] at h; cases h
    refine ⟨hsz, [], spent, [], [], by simp, Nat.le_refl _, hsp, (fun _ hm => by cases hm), .nil,
      by simp, by simp, by simp, by simp⟩
  | d :: ds, env, acc, seen, tbl, spent, env', ts, henv, hsz, hne, hsp, h => by
    have ih := loadDefs_work types fuel ds
    have hne_d : d.NoEmptyAlt := hne d List.mem_cons_self
    have hne_ds : ∀ d' ∈ ds, d'.NoEmptyAlt := fun d' hd' => hne d' (List.mem_cons_of_mem _ hd')
    cases d with
    | cls n items =>
      simp only [loadDefs] at h
      obtain ⟨_, hfr, h⟩ := bind_ok h
      obtain ⟨cs, hcs, h⟩ := bind_ok h
      exact ih _ acc seen tbl spent env' ts
        (henv.cons (fresh_ok hfr) (show Entry.Ok (.cls cs) from loadClass_ok henv hcs))
        (hsz.cons_cls n cs) hne_ds hsp h
    | fn n ps body =>
      simp only [loadDefs] at h
      obtain ⟨_, hfr, h⟩ := bind_ok h
      obtain ⟨F, hF, h⟩ := bind_ok h
      exact ih _ acc seen tbl spent env' ts
        (henv.cons (fresh_ok hfr) (show Entry.Ok (.fn F) from loadFn_inlinable hF))
        (hsz.cons_fn n F) hne_ds hsp h
    | pat n body conds =>
      simp only [loadDefs] at h
      obtain ⟨_, hfr, h⟩ := bind_ok h
      obtain ⟨⟨P, t⟩, hP, h⟩ := bind_ok h
      dsimp only at h
      obtain ⟨hPsz, hbud, e, heLim, heCost, heWork⟩ := loadPat_work henv hsz hne_d.1 hP
      obtain ⟨hsz', more, spent', esRules, esAll, hts, hle, hsp', hall, hP', hRC, hRW, hAC, hAW⟩ :=
        ih _ acc seen t (spent + useCost env body) env' ts
          (henv.cons (fresh_ok hfr) (show Entry.Ok (.pat P) from loadPat_ok henv hP))
          (hsz.cons_pat n P hPsz) hne_ds hbud h
      refine ⟨hsz', more, spent', esRules, e :: esAll, hts, by omega, hsp', ?_, hP', ?_, ?_, ?_, ?_⟩
      · intro x hx
        rcases List.mem_cons.mp hx with rfl | hx
        · exact heLim
        · exact hall x hx
      · omega
      · omega
      · simp only [List.map_cons, List.sum_cons, List.length_cons, Nat.succ_mul]
        omega
      · simp only [List.map_cons, List.sum_cons]
        omega
    | type n ps body r =>
      simp only [loadDefs] at h
      obtain ⟨_, _, h⟩ := bind_ok h
      cases r with
      | some r =>
        simp only at h
        obtain ⟨⟨T, t⟩, hT, h⟩ := bind_ok h
        dsimp only at h
        obtain ⟨hbud, esT, hPT, hTC, hTW⟩ := loadType_work henv hsz hne_d hT
        obtain ⟨hsz', more, spent', esRules, esAll, hts, hle, hsp', hall, hP', hRC, hRW, hAC, hAW⟩ :=
          ih env (acc ++ [T]) (n :: seen) t (spent + ruleCost env r.clauses) env' ts
            henv hsz hne_ds hbud h
        refine ⟨hsz', T :: more, spent', esT ++ esRules, esT ++ esAll, by simpa using hts, by omega, hsp', ?_, ?_, ?_, ?_, ?_, ?_⟩
        · intro x hx
          rcases List.mem_append.mp hx with hx | hx
          · have hmem : ∀ {as : List IsC} {bs : List Core},
                Pairs PatOkBound as bs → ∀ e ∈ bs, e.WithinLimits := by
              intro as bs hp
              induction hp with
              | nil => intro _ hm; cases hm
              | cons hab _ ihp =>
                intro e he
                rcases List.mem_cons.mp he with rfl | he
                · exact hab.2.1
                · exact ihp e he
            exact hmem hPT x hx
          · exact hall x hx
        · rw [List.flatMap_cons]
          exact pairs_append hPT hP'
        · rw [List.map_append, List.sum_append, List.length_append, Nat.add_mul]
          omega
        · rw [List.map_append, List.sum_append, List.map_append, List.sum_append]
          omega
        · rw [List.map_append, List.sum_append, List.length_append, Nat.add_mul]
          omega
        · rw [List.map_append, List.sum_append, List.map_append, List.sum_append]
          omega
      | none =>
        simp only at h
        obtain ⟨hsz', more, spent', esRules, esAll, hts, hle, hsp', hall, hP', hRC, hRW, hAC, hAW⟩ :=
          ih env (acc ++ [⟨n, none, []⟩]) (n :: seen) tbl spent env' ts henv hsz hne_ds hsp h
        refine ⟨hsz', ⟨n, none, []⟩ :: more, spent', esRules, esAll, by simpa using hts, hle, hsp', hall, ?_,
          hRC, hRW, hAC, hAW⟩
        simpa [CType.allPats] using hP'
    | imp =>
      simp only [loadDefs] at h
      exact ih env acc seen tbl spent env' ts henv hsz hne_ds hsp h

/--
**End-to-end work, cost, and limit bounds from `load`**:
every rules file that `load` accepts compiles to expanded `Core` patterns (both `es` paired
1-to-1 with `R.allPats`, and `esAll` also including all named pattern definitions compiled
during loading) that all satisfy `Core.WithinLimits` (`sets.length ≤ maxPositions`,
`tagList ≠ [] → sets.length ≤ maxTaggedPositions`, `nodes + 1 ≤ 2 · maxNodes + maxCaptures`,
`tagDepth ≤ maxNesting`), with total `Core.cost ≤ 2 · loadBudget + uses · maxCaptures` and
total `Core.useWork ≤ 4 · loadBudget + ∑ (3 · P + 2 · maxCaptures)`.
-/
theorem load_work {input : Text} {R : Rules} (h : load input = .ok R) :
    ∃ es esAll : List Core,
      Pairs PatOkBound R.allPats es ∧
      (∀ e ∈ esAll, e.WithinLimits) ∧
      (es.map Core.cost).sum ≤ 2 * loadBudget + es.length * maxCaptures ∧
      (es.map Core.useWork).sum ≤ 4 * loadBudget + (es.map fun e => 3 * e.sets.length + 2 * maxCaptures).sum ∧
      (esAll.map Core.cost).sum ≤ 2 * loadBudget + esAll.length * maxCaptures ∧
      (esAll.map Core.useWork).sum ≤ 4 * loadBudget + (esAll.map fun e => 3 * e.sets.length + 2 * maxCaptures).sum := by
  unfold load at h
  obtain ⟨ds, hds, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  obtain ⟨⟨env, ts⟩, hdefs, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  cases h
  obtain ⟨_, more, spent', esRules, esAll, hts, _, hsp', hall, hP, hRC, hRW, hAC, hAW⟩ :=
    loadDefs_work _ _ ds [] [] [] [] 0 env ts
      ⟨List.nodup_nil, fun _ hm => by cases hm⟩ EnvSizeOk.nil (parseFile_noEmptyAlt hds) (Nat.zero_le _) hdefs
  simp only [List.nil_append, Nat.sub_zero] at hts hRC hRW hAC hAW
  subst hts
  refine ⟨esRules, esAll, hP, hall, by omega, by omega, by omega, by omega⟩

/--
**Per-pattern end-to-end bounds from `load`**: every compiled pattern of every loaded type's rule
is the automaton of an expanded `Core` within all size/position/depth limits, with its cost and
load work within the schema budget.
-/
theorem load_pat_withinLimits {input : Text} {R : Rules} (h : load input = .ok R) :
    ∀ T ∈ R.types, ∀ c, T.HasPat c →
      ∃ e : Core, c.auto = e.auto ∧ e.WithinLimits ∧
        e.cost ≤ 2 * loadBudget + maxCaptures ∧
        e.useWork ≤ 4 * loadBudget + 3 * e.sets.length + 2 * maxCaptures := by
  obtain ⟨es, _, hP, -⟩ := load_work h
  intro T hT c hc
  obtain ⟨e, _, hok⟩ := hP.mem c (List.mem_flatMap.mpr ⟨T, hT, mem_allPats_iff.mpr hc⟩)
  exact ⟨e, hok⟩

-- `"ab"`: 3 nodes, 2 positions of one run each: cost 3 + 2 · 4 = 11; its work stays within 2 · 11 + 8.
#guard
  let e := Core.lit "ab".toList
  e.cost == 11 && e.useWork ≤ 2 * e.cost + 3 * 2 + 2

end Haus.RuleLang
