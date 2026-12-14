import Haus.RuleLang.Proofs.MaskedSearch
import Haus.RuleLang.Load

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

Not proven here: that the core's `N`, `P` and `R` are those `useCost`
computes on the pattern without expanding it (`patFacts`' `nodes` and
`positions`, `patRanges`). `P` and `R` are meant to be equal; the core's
nodes can be up to about twice the pattern's (`"abc"` is 4 nodes as written,
5 as a core of binary sequences), which would make the constant on
`useCost` about 4 (the analysis' estimate).
-/

namespace Haus.RuleLang
open Haus

/-- The nodes of a core pattern. -/
def Core.nodes : Core → Nat
  | .eps | .sym _ _ => 1
  | .seq a b | .alt a b => a.nodes + b.nodes + 1
  | .opt a | .star a | .tag _ a => a.nodes + 1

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

-- `"ab"`: 3 nodes, 2 positions of one run each: cost 3 + 2 · 4 = 11; its work stays within 2 · 11 + 8.
#guard
  let e := Core.lit "ab".toList
  e.cost == 11 && e.useWork ≤ 2 * e.cost + 3 * 2 + 2

end Haus.RuleLang
