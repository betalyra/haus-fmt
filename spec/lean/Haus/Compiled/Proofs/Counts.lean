import Haus.Compiled.Proofs.CoLive
import Haus.Compiled.Proofs.Runs

/-!
# `N`, `P` and `R` are counted on the expansion (rules.md §7.3)

rules.md §7.3 counts the nodes `N`, the positions `P` and the runs `R` "on
the pattern's expansion, with named patterns inlined, but computed without
expanding anything". `PTree` is a pattern as written with its named patterns
inlined, `PTree.nodes`, `PTree.positions` and `PTree.runs` are the rows of
the tables of §7.3, and `PTree.expand` writes every count as copies.
`PTree.counted` is the expansion that is counted: `p*0` has no copy, and
counts one.

* `nodes_counted`, `positions_counted`, `runs_counted`: the rows for `p*n`,
  `p*n..m` and `p*n..` count what the copies would;
* `scopePat_counts`: what `scopePat` computes for a pattern are the counts of
  its tree, cut off at 2²⁶ (`sat`);
* `buildPat_sets`: the core that `buildPat` builds has the positions of the
  expansion, each with its set, in order;
* `use_counts`: for a use whose cost the budget allowed (`sizePat`), nothing
  is cut off: the three numbers are `N`, `P` and `R`, and the automaton has
  at most `P` positions.
-/

namespace Haus.Compiled
open Haus Haus.RuleLang

/-! ## Patterns as written, and the tables of rules.md §7.3 -/

/--
A pattern as it is written, each named pattern replaced by its body, each
range and character set by its runs. `nothing` stands for a part that isn't
there, which no pattern that is read has; it counts as a node all the same.
-/
inductive PTree where
  | nothing
  | lit (cs : List Char)
  | set (s : CharSet)
  | group (p : PTree)
  | seq (ps : List PTree)
  | alt (ps : List PTree)
  | opt (p : PTree)
  | star (p : PTree)
  | cap (p : PTree)
  /-- `p*lo..hi`, `p*lo` (`hi = some lo`) and `p*lo..` (`hi = none`). -/
  | count (p : PTree) (lo : Nat) (hi : Option Nat)
  deriving Inhabited

mutual
/-- `N`: the table of nodes in rules.md §7.3, row by row. -/
def PTree.nodes : PTree → Nat
  | .nothing => 1
  | .lit cs => 1 + cs.length
  | .set _ => 1
  | .group p => p.nodes
  | .seq ps | .alt ps => 1 + PTree.nodesL ps
  | .opt p | .star p | .cap p => 1 + p.nodes
  | .count p lo (some hi) => 1 + max 1 hi * p.nodes + (hi - lo)
  | .count p lo none => 1 + lo * p.nodes + 1 + p.nodes
def PTree.nodesL : List PTree → Nat
  | [] => 0
  | p :: ps => p.nodes + PTree.nodesL ps
end

mutual
/-- `P`: the positions, as rules.md §7.3 counts them. -/
def PTree.positions : PTree → Nat
  | .nothing => 0
  | .lit cs => cs.length
  | .set _ => 1
  | .group p | .opt p | .star p | .cap p => p.positions
  | .seq ps | .alt ps => PTree.positionsL ps
  | .count p _ (some hi) => max 1 hi * p.positions
  | .count p lo none => (lo + 1) * p.positions
def PTree.positionsL : List PTree → Nat
  | [] => 0
  | p :: ps => p.positions + PTree.positionsL ps
end

mutual
/-- `R`: the runs of the positions' sets, as rules.md §7.3 counts them. -/
def PTree.runs : PTree → Nat
  | .nothing => 0
  | .lit cs => cs.length
  | .set s => s.length
  | .group p | .opt p | .star p | .cap p => p.runs
  | .seq ps | .alt ps => PTree.runsL ps
  | .count p _ (some hi) => max 1 hi * p.runs
  | .count p lo none => (lo + 1) * p.runs
def PTree.runsL : List PTree → Nat
  | [] => 0
  | p :: ps => p.runs + PTree.runsL ps
end

mutual
/--
The expansion, as the row of `p*n..m` in rules.md §7.3 writes it: one
sequence of `m` copies, the last `m − n` in options; `p*n..` a sequence of
`n` copies and a star of one more. (§5.5 nests the options; that changes
neither the positions nor their order.)
-/
def PTree.expand : PTree → PTree
  | .nothing => .nothing
  | .lit cs => .lit cs
  | .set s => .set s
  | .group p => .group p.expand
  | .seq ps => .seq (PTree.expandL ps)
  | .alt ps => .alt (PTree.expandL ps)
  | .opt p => .opt p.expand
  | .star p => .star p.expand
  | .cap p => .cap p.expand
  | .count p lo (some hi) => .seq (List.replicate (min lo hi) p.expand ++ List.replicate (hi - lo) (.opt p.expand))
  | .count p lo none => .seq (List.replicate lo p.expand ++ [.star p.expand])
def PTree.expandL : List PTree → List PTree
  | [] => []
  | p :: ps => p.expand :: PTree.expandL ps
end

mutual
/--
The expansion that is counted: `expand`, but with one copy of `p` for `p*0`,
which has none (rules.md §7.3, "`p*0` counts like `p*1`").
-/
def PTree.counted : PTree → PTree
  | .nothing => .nothing
  | .lit cs => .lit cs
  | .set s => .set s
  | .group p => .group p.counted
  | .seq ps => .seq (PTree.countedL ps)
  | .alt ps => .alt (PTree.countedL ps)
  | .opt p => .opt p.counted
  | .star p => .star p.counted
  | .cap p => .cap p.counted
  | .count p lo (some hi) => .seq (List.replicate (if hi = 0 then 1 else min lo hi) p.counted ++ List.replicate (hi - lo) (.opt p.counted))
  | .count p lo none => .seq (List.replicate lo p.counted ++ [.star p.counted])
def PTree.countedL : List PTree → List PTree
  | [] => []
  | p :: ps => p.counted :: PTree.countedL ps
end

mutual
/-- The sets of the positions, from left to right. -/
def PTree.sets : PTree → List CharSet
  | .nothing => []
  | .lit cs => cs.map fun c => [(c.toNat, c.toNat)]
  | .set s => [s]
  | .group p | .opt p | .star p | .cap p => p.sets
  | .seq ps | .alt ps => PTree.setsL ps
  | .count p _ (some hi) => (List.replicate hi p.sets).flatten
  | .count p lo none => (List.replicate (lo + 1) p.sets).flatten
def PTree.setsL : List PTree → List CharSet
  | [] => []
  | p :: ps => p.sets ++ PTree.setsL ps
end

namespace PTree

theorem nodesL_append : ∀ (ps qs : List PTree), nodesL (ps ++ qs) = nodesL ps + nodesL qs
  | [], _ => by simp [nodesL]
  | p :: ps, qs => by simp [nodesL, nodesL_append ps qs, Nat.add_assoc]
theorem positionsL_append : ∀ (ps qs : List PTree), positionsL (ps ++ qs) = positionsL ps + positionsL qs
  | [], _ => by simp [positionsL]
  | p :: ps, qs => by simp [positionsL, positionsL_append ps qs, Nat.add_assoc]
theorem runsL_append : ∀ (ps qs : List PTree), runsL (ps ++ qs) = runsL ps + runsL qs
  | [], _ => by simp [runsL]
  | p :: ps, qs => by simp [runsL, runsL_append ps qs, Nat.add_assoc]
theorem setsL_append : ∀ (ps qs : List PTree), setsL (ps ++ qs) = setsL ps ++ setsL qs
  | [], _ => by simp [setsL]
  | p :: ps, qs => by simp [setsL, setsL_append ps qs, List.append_assoc]

theorem nodesL_replicate (p : PTree) : ∀ n, nodesL (List.replicate n p) = n * p.nodes
  | 0 => by simp [nodesL]
  | n + 1 => by simp only [List.replicate_succ, nodesL, nodesL_replicate p n, Nat.succ_mul]; omega
theorem positionsL_replicate (p : PTree) : ∀ n, positionsL (List.replicate n p) = n * p.positions
  | 0 => by simp [positionsL]
  | n + 1 => by simp only [List.replicate_succ, positionsL, positionsL_replicate p n, Nat.succ_mul]; omega
theorem runsL_replicate (p : PTree) : ∀ n, runsL (List.replicate n p) = n * p.runs
  | 0 => by simp [runsL]
  | n + 1 => by simp only [List.replicate_succ, runsL, runsL_replicate p n, Nat.succ_mul]; omega
theorem setsL_replicate (p : PTree) : ∀ n, setsL (List.replicate n p) = (List.replicate n p.sets).flatten
  | 0 => by simp [setsL]
  | n + 1 => by simp only [List.replicate_succ, setsL, setsL_replicate p n, List.flatten_cons]

theorem copies_eq (lo hi k : Nat) : (if hi = 0 then 1 else min lo hi) * k + (hi - lo) * k = max 1 hi * k := by
  rw [← Nat.add_mul]; congr 1; split <;> omega

mutual
/-- **The rows for counts count the copies** (rules.md §7.3), for `N`. -/
theorem nodes_counted : ∀ t : PTree, t.counted.nodes = t.nodes
  | .nothing | .lit _ | .set _ => rfl
  | .group p | .opt p | .star p | .cap p => by simp only [counted, nodes, nodes_counted p]
  | .seq ps | .alt ps => by simp only [counted, nodes, nodesL_counted ps]
  | .count p lo (some hi) => by
    simp only [counted, nodes, nodesL_append, nodesL_replicate, nodes_counted p, Nat.mul_add, Nat.mul_one]
    have := copies_eq lo hi p.nodes
    omega
  | .count p lo none => by
    simp only [counted, nodes, nodesL_append, nodesL_replicate, nodesL, nodes_counted p]; omega
theorem nodesL_counted : ∀ ps : List PTree, nodesL (countedL ps) = nodesL ps
  | [] => rfl
  | p :: ps => by simp only [countedL, nodesL, nodes_counted p, nodesL_counted ps]
end

mutual
/-- **The rows for counts count the copies** (rules.md §7.3), for `P`. -/
theorem positions_counted : ∀ t : PTree, t.counted.positions = t.positions
  | .nothing | .lit _ | .set _ => rfl
  | .group p | .opt p | .star p | .cap p => by simp only [counted, positions, positions_counted p]
  | .seq ps | .alt ps => by simp only [counted, positions, positionsL_counted ps]
  | .count p lo (some hi) => by
    simp only [counted, positions, positionsL_append, positionsL_replicate, positions_counted p]
    exact copies_eq lo hi p.positions
  | .count p lo none => by
    simp only [counted, positions, positionsL_append, positionsL_replicate, positionsL, positions_counted p, Nat.succ_mul]
    omega
theorem positionsL_counted : ∀ ps : List PTree, positionsL (countedL ps) = positionsL ps
  | [] => rfl
  | p :: ps => by simp only [countedL, positionsL, positions_counted p, positionsL_counted ps]
end

mutual
/-- **The rows for counts count the copies** (rules.md §7.3), for `R`. -/
theorem runs_counted : ∀ t : PTree, t.counted.runs = t.runs
  | .nothing | .lit _ | .set _ => rfl
  | .group p | .opt p | .star p | .cap p => by simp only [counted, runs, runs_counted p]
  | .seq ps | .alt ps => by simp only [counted, runs, runsL_counted ps]
  | .count p lo (some hi) => by
    simp only [counted, runs, runsL_append, runsL_replicate, runs_counted p]
    exact copies_eq lo hi p.runs
  | .count p lo none => by
    simp only [counted, runs, runsL_append, runsL_replicate, runsL, runs_counted p, Nat.succ_mul]
    omega
theorem runsL_counted : ∀ ps : List PTree, runsL (countedL ps) = runsL ps
  | [] => rfl
  | p :: ps => by simp only [countedL, runsL, runs_counted p, runsL_counted ps]
end

mutual
/-- `sets` is the sets of the copies' positions. -/
theorem sets_expand : ∀ t : PTree, t.expand.sets = t.sets
  | .nothing | .lit _ | .set _ => rfl
  | .group p | .opt p | .star p | .cap p => by simp only [expand, sets, sets_expand p]
  | .seq ps | .alt ps => by simp only [expand, sets, setsL_expand ps]
  | .count p lo (some hi) => by
    simp only [expand, sets, setsL_append, setsL_replicate, sets_expand p]
    rw [← List.flatten_append, List.replicate_append_replicate]
    congr 2; omega
  | .count p lo none => by
    simp only [expand, sets, setsL_append, setsL_replicate, setsL, sets_expand p, List.append_nil]
    rw [List.replicate_succ', List.flatten_append]; simp
theorem setsL_expand : ∀ ps : List PTree, setsL (expandL ps) = setsL ps
  | [] => rfl
  | p :: ps => by simp only [expandL, setsL, sets_expand p, setsL_expand ps]
end

mutual
/-- The positions there are, at most those that are counted: `p*0` has none. -/
theorem length_sets : ∀ t : PTree, t.sets.length ≤ t.positions
  | .nothing | .set _ => Nat.le_refl _
  | .lit cs => by simp [sets, positions]
  | .group p | .opt p | .star p | .cap p => by simpa only [sets, positions] using length_sets p
  | .seq ps | .alt ps => by simpa only [sets, positions] using length_setsL ps
  | .count p _ (some hi) => by
    simp only [sets, positions, List.length_flatten, List.map_replicate, List.sum_replicate_nat]
    exact Nat.mul_le_mul (by omega) (length_sets p)
  | .count p _ none => by
    simp only [sets, positions, List.length_flatten, List.map_replicate, List.sum_replicate_nat]
    exact Nat.mul_le_mul_left _ (length_sets p)
theorem length_setsL : ∀ ps : List PTree, (setsL ps).length ≤ positionsL ps
  | [] => Nat.le_refl _
  | p :: ps => by simp only [setsL, positionsL, List.length_append]; exact Nat.add_le_add (length_sets p) (length_setsL ps)
end

mutual
/-- Without a position there is no run. -/
theorem runs_none : ∀ t : PTree, t.positions = 0 → t.runs = 0
  | .nothing, _ => rfl
  | .set _, h => by simp [positions] at h
  | .lit cs, h => h
  | .group p, h | .opt p, h | .star p, h | .cap p, h => runs_none p h
  | .seq ps, h | .alt ps, h => runsL_none ps h
  | .count p _ (some hi), h => by
    simp only [positions, Nat.mul_eq_zero] at h
    simp only [runs, runs_none p (h.resolve_left (by omega)), Nat.mul_zero]
  | .count p _ none, h => by
    simp only [positions, Nat.mul_eq_zero] at h
    simp only [runs, runs_none p (h.resolve_left (by omega)), Nat.mul_zero]
theorem runsL_none : ∀ ps : List PTree, positionsL ps = 0 → runsL ps = 0
  | [], _ => rfl
  | p :: ps, h => by simp only [positionsL] at h; simp only [runsL, runs_none p (by omega), runsL_none ps (by omega)]
end

theorem sum_replicate_flatten (l : List CharSet) : ∀ n, (((List.replicate n l).flatten).map List.length).sum = n * (l.map List.length).sum
  | 0 => by simp
  | n + 1 => by
    simp only [List.replicate_succ, List.flatten_cons, List.map_append, List.sum_append, sum_replicate_flatten l n, Nat.succ_mul]
    omega

theorem sum_ones : ∀ (cs : List Char), ((cs.map fun c => ([(c.toNat, c.toNat)] : CharSet)).map List.length).sum = cs.length
  | [] => rfl
  | c :: cs => by simp only [List.map_cons, List.sum_cons, sum_ones cs, List.length_cons, List.length_nil]; omega

mutual
/-- The runs of the sets of the positions there are, at most those that are counted. -/
theorem sum_sets : ∀ t : PTree, (t.sets.map List.length).sum ≤ t.runs
  | .nothing => Nat.le_refl _
  | .set _ => by simp [sets, runs]
  | .lit cs => Nat.le_of_eq (sum_ones cs)
  | .group p | .opt p | .star p | .cap p => by simpa only [sets, runs] using sum_sets p
  | .seq ps | .alt ps => by simpa only [sets, runs] using sum_setsL ps
  | .count p _ (some hi) => by
    simp only [sets, runs, sum_replicate_flatten]; exact Nat.mul_le_mul (by omega) (sum_sets p)
  | .count p _ none => by
    simp only [sets, runs, sum_replicate_flatten]; exact Nat.mul_le_mul_left _ (sum_sets p)
theorem sum_setsL : ∀ ps : List PTree, ((setsL ps).map List.length).sum ≤ runsL ps
  | [] => Nat.le_refl _
  | p :: ps => by simp only [setsL, runsL, List.map_append, List.sum_append]; exact Nat.add_le_add (sum_sets p) (sum_setsL ps)
end

end PTree

/-! ## The tree of a pattern -/

/-- The tree of a node, from those of the nodes before it; `named` are the trees of the file's named patterns. -/
def nodeTree (env : Env) (named : Array PTree) (trees : Array PTree) : PNode → PTree
  | .lit s => .lit s.toList
  | .range a b => .set [(runOf a b).getD (0, 0)]
  | .name n => match env.find? n with
    | some (.chars s _ _) => .set s
    | some (.pat q) => named[q]!
    | none => .nothing
  | .group a => .group trees[a]!
  | .opt a => .opt trees[a]!
  | .star a => .star trees[a]!
  | .count a lo hi => .count trees[a]! lo hi
  | .seq as => .seq (as.toList.map fun a => trees[a]!)
  | .alt as => .alt (as.toList.map fun a => trees[a]!)
  | .cap _ a _ => .cap trees[a]!

/-- The tree of a pattern: that of its last node, the whole. -/
def treeOf (env : Env) (named : Array PTree) (p : Pat) : PTree :=
  (p.toList.foldl (fun ts n => ts.push (nodeTree env named ts n)) #[]).back!

/-! ## Counting without expanding -/

theorem sat_add (a b : Nat) : sat (sat a + sat b) = sat (a + b) := by simp only [sat]; omega
theorem sat_add_right (a b : Nat) : sat (sat a + b) = sat (a + b) := by simp only [sat]; omega
theorem sat_sat (a : Nat) : sat (sat a) = sat a := by simp only [sat]; omega
theorem sat_mul_add (m a k : Nat) : sat (m * sat a + k) = sat (m * a + k) := by
  by_cases ha : a ≤ 2 ^ 26
  · simp only [sat, Nat.min_eq_left ha]
  · have hs : sat a = 2 ^ 26 := by simp only [sat]; omega
    rw [hs]
    cases m with
    | zero => simp
    | succ m =>
      have h1 : 2 ^ 26 ≤ (m + 1) * 2 ^ 26 := Nat.le_mul_of_pos_left _ (Nat.succ_pos m)
      have h2 : 2 ^ 26 ≤ (m + 1) * a := Nat.le_trans h1 (Nat.mul_le_mul_left _ (by omega))
      simp only [sat]
      omega
theorem sat_mul (m a : Nat) : sat (m * sat a) = sat (m * a) := sat_mul_add m a 0

/-- `f` has the counts of `t`, cut off at 2²⁶. -/
structure Counted (f : PFacts) (t : PTree) : Prop where
  nodes : f.nodes = sat t.nodes
  positions : f.positions = sat t.positions
  runs : f.runs = sat t.runs

theorem Counted.default : Counted default .nothing := ⟨rfl, rfl, rfl⟩

/-- The nodes so far, each with the counts of its tree. -/
def CountedAll (facts : Array PFacts) (trees : Array PTree) : Prop :=
  facts.size = trees.size ∧ ∀ j : Nat, Counted facts[j]! trees[j]!

theorem get!_push {α : Type} [Inhabited α] (a : Array α) (x : α) (j : Nat) :
    (a.push x)[j]! = if j = a.size then x else a[j]! := by
  simp only [getElem!_def, Array.getElem?_push]
  by_cases h : j = a.size <;> simp [h]

theorem get!_empty {α : Type} [Inhabited α] (j : Nat) : (#[] : Array α)[j]! = default := by simp

theorem CountedAll.empty (n : Nat) : CountedAll (Array.mkEmpty n) #[] := by
  refine ⟨rfl, fun j => ?_⟩
  have : (Array.mkEmpty n : Array PFacts)[j]! = default := get!_empty j
  rw [this, get!_empty]; exact .default

theorem CountedAll.push {facts : Array PFacts} {trees : Array PTree} (h : CountedAll facts trees) {f : PFacts}
    {t : PTree} (hf : Counted f t) : CountedAll (facts.push f) (trees.push t) := by
  refine ⟨by simp [h.1], fun j => ?_⟩
  rw [get!_push, get!_push, h.1]
  split
  · exact hf
  · exact h.2 j

/--
What a file's names stand for: a character set with its maximal runs, a named
pattern with the counts and the positions of its tree. `loadRules` starts
with no names (`EnvOk.empty`) and adds a definition at a time, which keeps
it: `EnvOk.addChars`, `EnvOk.addFn`, and `EnvOk.addPat` with `loadPat_ok`
(`FileEnv.ok`, in `Haus.Compiled.Proofs.FileCounts`).
-/
structure EnvOk (env : Env) (named : Array PTree) : Prop where
  size : env.pats.size = named.size
  counted : ∀ q : Nat, Counted env.pats[q]!.facts named[q]!
  sets : ∀ q : Nat, env.pats[q]!.core.sets = named[q]!.sets
  chars : ∀ (n : String) s k d, env.find? n = some (.chars s k d) → k = s.length ∧ Maximal s

theorem foldl_seq {facts : Array PFacts} {trees : Array PTree} (h : CountedAll facts trees) :
    ∀ (as : List Nat) (f : PFacts) (n p r : Nat), f.nodes = sat n → f.positions = sat p → f.runs = sat r →
      let g := as.foldl (fun (f : PFacts) a => f.seq facts[a]!) f
      let ts := as.map fun a => trees[a]!
      g.nodes = sat (n + PTree.nodesL ts) ∧ g.positions = sat (p + PTree.positionsL ts) ∧ g.runs = sat (r + PTree.runsL ts)
  | [], f, n, p, r, h1, h2, h3 => ⟨h1, h2, h3⟩
  | a :: as, f, n, p, r, h1, h2, h3 => by
    have ha := h.2 a
    have := foldl_seq h as (f.seq facts[a]!) (n + trees[a]!.nodes) (p + trees[a]!.positions) (r + trees[a]!.runs)
      (by simp only [PFacts.seq, h1, ha.nodes, sat_add]) (by simp only [PFacts.seq, h2, ha.positions, sat_add])
      (by simp only [PFacts.seq, h3, ha.runs, sat_add])
    simpa only [List.foldl_cons, List.map_cons, PTree.nodesL, PTree.positionsL, PTree.runsL, Nat.add_assoc] using this

theorem foldl_alt {facts : Array PFacts} {trees : Array PTree} (h : CountedAll facts trees) :
    ∀ (as : List Nat) (f : PFacts) (n p r : Nat), f.nodes = sat n → f.positions = sat p → f.runs = sat r →
      let g := as.foldl (fun (f : PFacts) a => f.alt facts[a]!) f
      let ts := as.map fun a => trees[a]!
      g.nodes = sat (n + PTree.nodesL ts) ∧ g.positions = sat (p + PTree.positionsL ts) ∧ g.runs = sat (r + PTree.runsL ts)
  | [], f, n, p, r, h1, h2, h3 => ⟨h1, h2, h3⟩
  | a :: as, f, n, p, r, h1, h2, h3 => by
    have ha := h.2 a
    have := foldl_alt h as (f.alt facts[a]!) (n + trees[a]!.nodes) (p + trees[a]!.positions) (r + trees[a]!.runs)
      (by simp only [PFacts.alt, PFacts.seq, h1, ha.nodes, sat_add]) (by simp only [PFacts.alt, PFacts.seq, h2, ha.positions, sat_add])
      (by simp only [PFacts.alt, PFacts.seq, h3, ha.runs, sat_add])
    simpa only [List.foldl_cons, List.map_cons, PTree.nodesL, PTree.positionsL, PTree.runsL, Nat.add_assoc] using this

/-- **The facts of a node have the counts of its tree.** -/
theorem nodeFacts_counted {env : Env} {named : Array PTree} (he : EnvOk env named) {facts : Array PFacts}
    {trees : Array PTree} (h : CountedAll facts trees) (n : PNode) :
    Counted (nodeFacts env facts n) (nodeTree env named trees n) := by
  cases n with
  | lit s => exact ⟨rfl, rfl, rfl⟩
  | range a b => exact ⟨rfl, rfl, rfl⟩
  | name n =>
    simp only [nodeFacts, nodeTree]
    cases hf : env.find? n with
    | none => exact .default
    | some e => cases e with
      | chars s k d => exact ⟨rfl, rfl, by simp only [PFacts.one, PTree.runs, (he.chars n s k d hf).1]⟩
      | pat q => exact he.counted q
  | group a => exact ⟨(h.2 a).nodes, (h.2 a).positions, (h.2 a).runs⟩
  | opt a | star a =>
    have ha := h.2 a
    refine ⟨?_, ha.positions, ha.runs⟩
    simp only [nodeFacts, nodeTree, PFacts.opt, PFacts.star, PTree.nodes, ha.nodes, sat_add_right]
    rw [Nat.add_comm]
  | cap x a r =>
    have ha := h.2 a
    refine ⟨?_, ha.positions, ha.runs⟩
    simp only [nodeFacts, nodeTree, PTree.nodes, ha.nodes, sat_add_right]
    rw [Nat.add_comm]
  | count a lo hi =>
    have ha := h.2 a
    cases hi with
    | some hi =>
      refine ⟨?_, ?_, ?_⟩ <;> simp only [nodeFacts, nodeTree, PFacts.count, PTree.nodes, PTree.positions, PTree.runs,
        ha.nodes, ha.positions, ha.runs, sat_mul]
      have := sat_mul_add (max 1 hi) trees[a]!.nodes (1 + (hi - lo))
      rw [show 1 + max 1 hi * sat trees[a]!.nodes + (hi - lo) = max 1 hi * sat trees[a]!.nodes + (1 + (hi - lo)) by omega, this]
      congr 1; omega
    | none =>
      refine ⟨?_, ?_, ?_⟩ <;> simp only [nodeFacts, nodeTree, PFacts.count, PTree.nodes, PTree.positions, PTree.runs,
        ha.nodes, ha.positions, ha.runs, sat_mul]
      have := sat_mul_add (lo + 1) trees[a]!.nodes 2
      rw [show 1 + lo * sat trees[a]!.nodes + 1 + sat trees[a]!.nodes = (lo + 1) * sat trees[a]!.nodes + 2 by
        rw [Nat.succ_mul]; omega, this]
      congr 1; rw [Nat.succ_mul]; omega
  | seq as =>
    obtain ⟨h1, h2, h3⟩ := foldl_seq h as.toList PFacts.unit 0 0 0 rfl rfl rfl
    simp only [Nat.zero_add] at h1 h2 h3
    refine ⟨?_, ?_, ?_⟩ <;> simp only [nodeFacts, nodeTree, PTree.nodes, PTree.positions, PTree.runs, ← Array.foldl_toList]
    · rw [h1, sat_add_right, Nat.add_comm]
    · exact h2
    · exact h3
  | alt as =>
    simp only [nodeFacts, nodeTree]
    cases as.toList with
    | nil => exact ⟨rfl, rfl, rfl⟩
    | cons a as =>
      have ha := h.2 a
      obtain ⟨h1, h2, h3⟩ := foldl_alt h as facts[a]! _ _ _ ha.nodes ha.positions ha.runs
      refine ⟨?_, ?_, ?_⟩ <;> simp only [PTree.nodes, PTree.positions, PTree.runs, List.map_cons, PTree.nodesL,
        PTree.positionsL, PTree.runsL]
      · rw [h1, sat_add_right, Nat.add_comm]
      · exact h2
      · exact h3

/-! ## Running the loader's monad -/

theorem bind_ok {σ α β : Type} {x : M σ α} {f : α → M σ β} {s s' : LoadSt σ} {b : β} (h : (x >>= f) s = .ok b s') :
    ∃ a t, x s = .ok a t ∧ f a t = .ok b s' := by
  simp only [bind, EStateM.bind] at h
  cases hx : x s with
  | ok a t => rw [hx] at h; exact ⟨a, t, rfl, h⟩
  | error e t => rw [hx] at h; cases h

theorem pure_ok {σ α : Type} {a b : α} {s s' : LoadSt σ} (h : (pure a : M σ α) s = .ok b s') : a = b ∧ s = s' := by
  cases h; exact ⟨rfl, rfl⟩

theorem back!_eq {α : Type} [Inhabited α] (a : Array α) : a.back! = a[a.size - 1]! := rfl

theorem scopeGo_counts {env : Env} {named : Array PTree} (he : EnvOk env named) (off : Nat) (rep opt : Array Bool) :
    ∀ (ns : List PNode) (i : Nat) (facts : Array PFacts) (trees : Array PTree) (caps : Array Cap)
      (bound : Std.HashSet String) (s s' : LoadSt FileSt) (r : Array PFacts × Array Cap × Std.HashSet String),
      CountedAll facts trees → scopePat.go env off rep opt ns i facts caps bound s = .ok r s' →
      CountedAll r.1 (ns.foldl (fun ts n => ts.push (nodeTree env named ts n)) trees)
  | [], _, _, _, _, _, _, _, _, h, hr => by
    obtain ⟨rfl, -⟩ := pure_ok hr
    exact h
  | n :: ns, i, facts, trees, caps, bound, s, s', r, h, hr => by
    unfold scopePat.go at hr
    obtain ⟨_, t, _, hr⟩ := bind_ok hr
    obtain ⟨⟨caps', bound'⟩, t', _, hr⟩ := bind_ok hr
    exact scopeGo_counts he off rep opt ns (i + 1) _ _ caps' bound' _ _ r (h.push (nodeFacts_counted he h n)) hr

/--
**`N`, `P` and `R` as `scopePat` computes them** are the numbers of the
tables of rules.md §7.3, for the pattern with its named patterns inlined,
cut off at 2²⁶, which is over every budget (`use_counts` removes the cut).
`EnvOk` is kept by every definition of a file: see there.
-/
theorem scopePat_counts {env : Env} {named : Array PTree} (he : EnvOk env named) {p : Pat} {bound bound' : Std.HashSet String}
    {off : Nat} {s s' : LoadSt FileSt} {facts : Array PFacts} {caps : Array Cap}
    (h : scopePat env p bound off s = .ok (facts, caps, bound') s') : Counted facts.back! (treeOf env named p) := by
  unfold scopePat at h
  obtain ⟨⟨rep, opt⟩, t, _, h⟩ := bind_ok h
  have := scopeGo_counts he off rep opt p.toList 0 _ #[] #[] bound _ _ _ (.empty p.size) h
  simp only [treeOf, back!_eq, ← this.1]
  exact this.2 _

/-! ## The core that is built -/

theorem seqC_sets (a b : Core) : (seqC a b).sets = a.sets ++ b.sets := by
  unfold seqC
  split <;> simp [Core.sets]

theorem optC_sets (a : Core) : (optC a).sets = a.sets := by cases a <;> rfl
theorem starC_sets (a : Core) : (starC a).sets = a.sets := by cases a <;> rfl

theorem seqTree_sets (cs : Array Core) : ∀ (f lo hi : Nat), hi ≤ cs.size → hi - lo ≤ f →
    (seqTree cs f lo hi).sets = ((List.range' lo (hi - lo)).map fun i => cs[i]!.sets).flatten
  | 0, lo, hi, _, hf => by
    have : hi - lo = 0 := by omega
    simp [seqTree, Core.sets, this]
  | f + 1, lo, hi, hhi, hf => by
    unfold seqTree
    by_cases h1 : hi ≤ lo
    · have : hi - lo = 0 := by omega
      simp [h1, Core.sets, this]
    · simp only [h1, ite_false, beq_iff_eq]
      by_cases h2 : hi = lo + 1
      · subst h2; simp
      · simp only [h2, ite_false]
        have hm1 : lo < (lo + hi) / 2 := by omega
        have hm2 : (lo + hi) / 2 < hi := by omega
        generalize (lo + hi) / 2 = mid at hm1 hm2
        rw [seqC_sets, seqTree_sets cs f lo mid (by omega) (by omega), seqTree_sets cs f mid hi hhi (by omega),
          ← List.flatten_append, ← List.map_append]
        congr 2
        have := List.range'_append_1 (s := lo) (m := mid - lo) (n := hi - mid)
        rw [show lo + (mid - lo) = mid by omega] at this
        rw [this]; congr 1; omega

theorem altTree_sets (cs : Array Core) : ∀ (f lo hi : Nat), lo < hi → hi ≤ cs.size → hi - lo ≤ f →
    (altTree cs f lo hi).sets = ((List.range' lo (hi - lo)).map fun i => cs[i]!.sets).flatten
  | 0, lo, hi, hlo, _, hf => by omega
  | f + 1, lo, hi, hlo, hhi, hf => by
    unfold altTree
    by_cases h1 : hi ≤ lo + 1
    · obtain rfl : hi = lo + 1 := by omega
      simp
    · simp only [h1, ite_false]
      have hm1 : lo < (lo + hi) / 2 := by omega
      have hm2 : (lo + hi) / 2 < hi := by omega
      generalize (lo + hi) / 2 = mid at hm1 hm2
      have e1 := altTree_sets cs f lo mid hm1 (by omega) (by omega)
      have e2 := altTree_sets cs f mid hi hm2 hhi (by omega)
      have hsplit : List.range' lo (hi - lo) = List.range' lo (mid - lo) ++ List.range' mid (hi - mid) := by
        have := List.range'_append_1 (s := lo) (m := mid - lo) (n := hi - mid)
        rw [show lo + (mid - lo) = mid by omega] at this
        rw [this]; congr 1; omega
      rw [hsplit, List.map_append, List.flatten_append, ← e1, ← e2]
      split
      · next h h' => rw [h, h']; rfl
      · rfl

theorem range'_get! (cs : Array Core) : ((List.range' 0 (cs.size - 0)).map fun i => cs[i]!.sets) = cs.toList.map Core.sets := by
  apply List.ext_getElem (by simp)
  intro i h1 h2
  simp only [List.length_map, List.length_range'] at h1
  simp only [List.getElem_map, List.getElem_range', Array.getElem_toList]
  rw [getElem!_pos cs _ (by omega)]
  congr 2; omega

theorem seqsC_sets (cs : Array Core) : (seqsC cs).sets = (cs.toList.map Core.sets).flatten := by
  unfold seqsC
  rw [seqTree_sets cs _ 0 cs.size (Nat.le_refl _) (by omega), range'_get!]

theorem altsC_sets (cs : Array Core) : (altsC cs).sets = (cs.toList.map Core.sets).flatten := by
  unfold altsC
  by_cases h : cs.size = 0
  · have : cs = #[] := Array.eq_empty_of_size_eq_zero h
    subst this; rfl
  · rw [altTree_sets cs _ 0 cs.size (by omega) (Nat.le_refl _) (by omega), range'_get!]

theorem copiesC_sets (p : Core) : ∀ (f n : Nat), n ≤ f → (copiesC p f n).sets = (List.replicate n p.sets).flatten
  | 0, n, h => by obtain rfl : n = 0 := by omega
                  rfl
  | f + 1, n, h => by
    unfold copiesC
    simp only [beq_iff_eq]
    by_cases h0 : n = 0
    · subst h0; rfl
    · by_cases h1 : n = 1
      · subst h1; simp
      · simp only [h0, h1, ite_false]
        have ih := copiesC_sets p f (n / 2) (by omega)
        have h2 : (List.replicate (n / 2) p.sets).flatten ++ (List.replicate (n / 2) p.sets).flatten =
            (List.replicate (n / 2 + n / 2) p.sets).flatten := by
          rw [← List.flatten_append, List.replicate_append_replicate]
        split
        · next hodd =>
          have : n = n / 2 + n / 2 + 1 := by omega
          rw [seqC_sets, seqC_sets, ih, h2]
          conv => rhs; rw [this, List.replicate_succ', List.flatten_append]
          simp
        · have : n = n / 2 + n / 2 := by omega
          rw [seqC_sets, ih, h2]
          conv => rhs; rw [this]

theorem upToC_sets (p : Core) : ∀ n, (upToC p n).sets = (List.replicate n p.sets).flatten
  | 0 => rfl
  | 1 => by simp [upToC, optC_sets]
  | n + 2 => by
    show (optC (seqC p (upToC p (n + 1)))).sets = _
    rw [optC_sets, seqC_sets, upToC_sets p (n + 1), List.replicate_succ (n := n + 1), List.flatten_cons]

theorem countC_eq (p : Core) (lo : Nat) (hi : Option Nat) (hp : p ≠ .eps) : countC p lo hi = match hi with
    | some hi => seqC (copiesC p lo lo) (upToC p (hi - lo))
    | none => seqC (copiesC p lo lo) (starC p) := by
  unfold countC
  split
  · exact absurd rfl hp
  · rfl

theorem countC_sets (p : Core) (lo : Nat) : ∀ (hi : Option Nat), hi.all (lo ≤ ·) = true →
    (countC p lo hi).sets = (List.replicate (hi.getD (lo + 1)) p.sets).flatten := by
  intro hi hle
  by_cases hp : p = .eps
  · subst hp; simp [countC, Core.sets]
  · rw [countC_eq p lo hi hp]
    cases hi with
    | some hi =>
      simp only [Option.all_some, decide_eq_true_eq] at hle
      simp only [seqC_sets, copiesC_sets p lo lo (Nat.le_refl _), upToC_sets, Option.getD_some]
      rw [← List.flatten_append, List.replicate_append_replicate]
      congr 2; omega
    | none =>
      simp only [seqC_sets, copiesC_sets p lo lo (Nat.le_refl _), starC_sets, Option.getD_none]
      rw [List.replicate_succ', List.flatten_append]; simp

theorem litC_sets (s : String) : (litC s).sets = s.toList.map fun c => [(c.toNat, c.toNat)] := by
  unfold litC
  rw [seqsC_sets]
  simp only [Array.toList_map, List.map_map]
  induction s.toList with
  | nil => rfl
  | cons c cs ih => simp only [List.map_cons, List.flatten_cons, ih]; rfl

theorem shiftTags_sets (n : Nat) : ∀ e : Core, (shiftTags n e).sets = e.sets
  | .eps | .sym _ _ => rfl
  | .seq a b | .alt a b => by simp only [shiftTags, Core.sets, shiftTags_sets n a, shiftTags_sets n b]
  | .opt a | .star a | .tag _ a => by simp only [shiftTags, Core.sets, shiftTags_sets n a]

/-- The nodes so far, each with the positions of its tree. -/
def BuiltAll (cores : Array Core) (trees : Array PTree) : Prop :=
  cores.size = trees.size ∧ ∀ j : Nat, cores[j]!.sets = trees[j]!.sets

theorem BuiltAll.empty (n : Nat) : BuiltAll (Array.mkEmpty n) #[] := by
  refine ⟨rfl, fun j => ?_⟩
  have : (Array.mkEmpty n : Array Core)[j]! = default := get!_empty j
  rw [this, get!_empty]; rfl

theorem BuiltAll.push {cores : Array Core} {trees : Array PTree} (h : BuiltAll cores trees) {c : Core} {t : PTree}
    (hc : c.sets = t.sets) : BuiltAll (cores.push c) (trees.push t) := by
  refine ⟨by simp [h.1], fun j => ?_⟩
  rw [get!_push, get!_push, h.1]
  split
  · exact hc
  · exact h.2 j

theorem setsL_eq {cores : Array Core} {trees : Array PTree} (h : BuiltAll cores trees) : ∀ (as : List Nat),
    (as.map fun a => cores[a]!.sets).flatten = PTree.setsL (as.map fun a => trees[a]!)
  | [] => rfl
  | a :: as => by simp only [List.map_cons, List.flatten_cons, PTree.setsL, h.2 a, setsL_eq h as]

/-- A count that ends below its start, which `scopeNode` rejects. -/
def PNode.countsOk : PNode → Bool
  | .count _ lo hi => hi.all (lo ≤ ·)
  | _ => true

/-- **The core of a node has the positions of its tree.** -/
theorem nodeCore_sets {env : Env} {named : Array PTree} (he : EnvOk env named) {cores : Array Core} {trees : Array PTree}
    (h : BuiltAll cores trees) (t : Nat) (n : PNode) (hn : n.countsOk = true) :
    (nodeCore env cores t n).sets = (nodeTree env named trees n).sets := by
  cases n with
  | lit s => simp only [nodeCore, nodeTree, PTree.sets, litC_sets]
  | range a b => rfl
  | name n =>
    simp only [nodeCore, nodeTree]
    cases env.find? n with
    | none => rfl
    | some e => cases e with
      | chars s k d => rfl
      | pat q =>
        simp only
        split
        · exact he.sets q
        · rw [shiftTags_sets]; exact he.sets q
  | group a => exact h.2 a
  | opt a => simp only [nodeCore, nodeTree, PTree.sets, optC_sets]; exact h.2 a
  | star a => simp only [nodeCore, nodeTree, PTree.sets, starC_sets]; exact h.2 a
  | cap x a r => simp only [nodeCore, nodeTree, PTree.sets, Core.sets]; exact h.2 a
  | count a lo hi =>
    simp only [PNode.countsOk] at hn
    simp only [nodeCore, nodeTree, countC_sets _ lo hi hn, h.2 a]
    cases hi <;> rfl
  | seq as =>
    simp only [nodeCore, nodeTree, PTree.sets, seqsC_sets, Array.toList_map, List.map_map]
    exact setsL_eq h as.toList
  | alt as =>
    simp only [nodeCore, nodeTree, PTree.sets, altsC_sets, Array.toList_map, List.map_map]
    exact setsL_eq h as.toList

theorem buildGo_sets {env : Env} {named : Array PTree} (he : EnvOk env named) (ranges : Array (Option (Int × Int))) :
    ∀ (ns : List PNode) (cores : Array Core) (trees : Array PTree) (next : Nat) (checks : Array PCheck) (caps : Array Nat)
      (s s' : LoadSt FileSt) (B : Built), BuiltAll cores trees → (∀ n ∈ ns, n.countsOk = true) →
      buildPat.go env ranges ns cores next checks caps s = .ok B s' →
      B.core.sets = (ns.foldl (fun ts n => ts.push (nodeTree env named ts n)) trees).back!.sets
  | [], cores, trees, _, _, _, _, _, _, h, _, hr => by
    obtain ⟨rfl, -⟩ := pure_ok hr
    simp only [List.foldl_nil, back!_eq, ← h.1]
    exact h.2 _
  | n :: ns, cores, trees, next, checks, caps, s, s', B, h, hc, hr => by
    unfold buildPat.go at hr
    obtain ⟨_, t, _, hr⟩ := bind_ok hr
    obtain ⟨⟨next', checks', caps'⟩, t', _, hr⟩ := bind_ok hr
    exact buildGo_sets he ranges ns _ _ next' checks' caps' _ _ B
      (h.push (nodeCore_sets he h next n (hc n List.mem_cons_self))) (fun m hm => hc m (List.mem_cons_of_mem _ hm)) hr

theorem need_ok {σ : Type} {b : Bool} {u : Unit} {unit off : Nat} {reason : String} {s s' : LoadSt σ}
    (h : (if b then pure () else badRule unit off reason : M σ Unit) s = .ok u s') : b = true := by
  cases b with
  | true => rfl
  | false => cases h

theorem scopeGo_countsOk {env : Env} (off : Nat) (rep opt : Array Bool) :
    ∀ (ns : List PNode) (i : Nat) (facts : Array PFacts) (caps : Array Cap)
      (bound : Std.HashSet String) (s s' : LoadSt FileSt) (r : Array PFacts × Array Cap × Std.HashSet String),
      scopePat.go env off rep opt ns i facts caps bound s = .ok r s' → ∀ n ∈ ns, n.countsOk = true
  | [], _, _, _, _, _, _, _, _ => by simp
  | n :: ns, i, facts, caps, bound, s, s', r, hr => by
    unfold scopePat.go at hr
    obtain ⟨_, t, _, hr⟩ := bind_ok hr
    obtain ⟨⟨caps', bound'⟩, t', h1, hr⟩ := bind_ok hr
    intro m hm
    rcases List.mem_cons.mp hm with rfl | hm
    · cases m with
      | count a lo hi =>
        simp only [scopeNode] at h1
        obtain ⟨_, _, h2, _⟩ := bind_ok h1
        exact need_ok h2
      | _ => rfl
    · exact scopeGo_countsOk off rep opt ns (i + 1) _ caps' bound' _ _ r hr m hm

/--
**The core `buildPat` builds has the positions of the expansion**, each with
its set, from left to right, for a pattern that `scopePat` accepted.
-/
theorem buildPat_sets {env : Env} {named : Array PTree} (he : EnvOk env named) {p : Pat} {bound : Std.HashSet String}
    {off : Nat} {s s' t t' : LoadSt FileSt} {r : Array PFacts × Array Cap × Std.HashSet String}
    (hs : scopePat env p bound off s = .ok r s') {ranges : Array (Option (Int × Int))} {first : Nat} {B : Built}
    (h : buildPat env p ranges first t = .ok B t') : B.core.sets = (treeOf env named p).expand.sets := by
  rw [PTree.sets_expand]
  unfold scopePat at hs
  obtain ⟨⟨rep, opt⟩, _, _, hs⟩ := bind_ok hs
  exact buildGo_sets he ranges p.toList _ #[] first #[] #[] _ _ B (.empty p.size)
    (scopeGo_countsOk off rep opt p.toList 0 _ #[] bound _ _ _ hs) h

/-! ## What the budget allows is exact -/

theorem charge_le {σ : Type} {n u o : Nat} {s s' : LoadSt σ} {a : Unit} (h : charge n u o s = .ok a s') :
    entryWeight * n ≤ loadBudget := by
  have h1 := charge_within h
  simp only [charge, bind, EStateM.bind, get, getThe, MonadStateOf.get, EStateM.get, overBudget, set,
    throw, throwThe, MonadExceptOf.throw] at h
  split at h
  · cases h
  · cases h
    simp only [LoadSt.cost, entryWeight] at h1 ⊢
    omega

theorem chargePairs_le {σ : Type} {n u o : Nat} {s s' : LoadSt σ} {a : Unit} (h : chargePairs n u o s = .ok a s') :
    n ≤ loadBudget := by
  have h1 := chargePairs_within h
  simp only [chargePairs, bind, EStateM.bind, get, getThe, MonadStateOf.get, EStateM.get, overBudget, set,
    throw, throwThe, MonadExceptOf.throw] at h
  split at h
  · cases h
  · cases h
    simp only [LoadSt.cost] at h1
    omega

/-- What `sizePat` lets through is within the budget. -/
theorem sizePat_within {env : Env} {f : PFacts} {caps : Array Cap} {off : Nat} {s s' : LoadSt FileSt}
    {r : Array (Option (Int × Int)) × Option String × Nat} (h : sizePat env f caps off s = .ok r s') :
    entryWeight * f.nodes ≤ loadBudget ∧ f.pairs ≤ loadBudget := by
  unfold sizePat at h
  dsimp only at h
  split at h
  · obtain ⟨_, _, h1, _⟩ := bind_ok h; cases h1
  · obtain ⟨_, _, h1, h⟩ := bind_ok h
    obtain ⟨_, _, h2, _⟩ := bind_ok h
    have := charge_le h1
    have := chargePairs_le h2
    simp only [entryWeight] at *
    omega

/-- Counts within the budget were not cut off. -/
theorem Counted.exact {f : PFacts} {t : PTree} (h : Counted f t) (h1 : entryWeight * f.nodes ≤ loadBudget)
    (h2 : f.pairs ≤ loadBudget) : f.nodes = t.nodes ∧ f.positions = t.positions ∧ f.runs = t.runs := by
  have hn := h.nodes
  have hp := h.positions
  have hr := h.runs
  simp only [entryWeight, loadBudget, PFacts.pairs] at h1 h2
  by_cases h0 : f.positions = 0
  · have hp0 : t.positions = 0 := by simp only [sat] at hp; omega
    have hr0 : t.runs = 0 := PTree.runs_none t hp0
    simp only [sat] at hn hp hr
    omega
  · have h3 : f.positions + f.runs ≤ f.positions * (f.positions + f.runs) := Nat.le_mul_of_pos_left _ (Nat.pos_of_ne_zero h0)
    simp only [sat] at hn hp hr
    omega

/--
**The counts of a use are `N`, `P` and `R` of rules.md §7.3.** For every use
of a pattern whose scope and size loading accepted (`scopePat`, `sizePat`)
and whose core it built (`buildPat`): the three numbers `scopePat` computed,
which the load cost and the compile report take, are the nodes, the
positions and the runs of the pattern's expansion with every `p*0` as `p*1`,
exactly; and the core has at most that many positions, with at most that many
runs in their sets.
-/
theorem use_counts {env : Env} {named : Array PTree} (he : EnvOk env named) {p : Pat} {bound bound' : Std.HashSet String}
    {off off' : Nat} {s s' t t' u u' : LoadSt FileSt} {facts : Array PFacts} {caps caps' : Array Cap}
    (h1 : scopePat env p bound off s = .ok (facts, caps, bound') s')
    {r : Array (Option (Int × Int)) × Option String × Nat} (h2 : sizePat env facts.back! caps' off' t = .ok r t')
    {ranges : Array (Option (Int × Int))} {first : Nat} {B : Built} (h3 : buildPat env p ranges first u = .ok B u') :
    let e := (treeOf env named p).counted
    facts.back!.nodes = e.nodes ∧ facts.back!.positions = e.positions ∧ facts.back!.runs = e.runs ∧
      B.core.sets.length ≤ e.positions ∧ (B.core.sets.map List.length).sum ≤ e.runs := by
  obtain ⟨h4, h5⟩ := sizePat_within h2
  obtain ⟨h6, h7, h8⟩ := (scopePat_counts he h1).exact h4 h5
  refine ⟨?_, ?_, ?_, ?_, ?_⟩
  · rw [h6, PTree.nodes_counted]
  · rw [h7, PTree.positions_counted]
  · rw [h8, PTree.runs_counted]
  · rw [buildPat_sets he h1 h3, PTree.sets_expand, PTree.positions_counted]; exact PTree.length_sets _
  · rw [buildPat_sets he h1 h3, PTree.sets_expand, PTree.runs_counted]; exact PTree.sum_sets _

/-! ## The names of a file -/

theorem EnvOk.empty (unit : Nat) (fns : Std.HashMap String Nat) : EnvOk { unit, fns } #[] := by
  refine ⟨rfl, fun q => ?_, fun q => ?_, fun n s k d h => ?_⟩
  · simp only [get!_empty]; exact .default
  · simp only [get!_empty]; rfl
  · simp only [Env.find?] at h
    split at h
    · next hb => cases h; exact ⟨rfl, builtin_maximal hb⟩
    · simp at h

/-- What a name stands for after a definition: the entry defined, a built-in set, or what it stood for. -/
theorem find?_insert {unit : Nat} {names : Std.HashMap String Entry} {fns : Std.HashMap String Nat} {pats : Array PDef}
    {n : String} {e : Entry} {m : String} {x : Entry}
    (h : Env.find? { unit, names := names.insert n e, fns, pats } m = some x) :
    x = e ∨ Env.find? { unit, names, fns, pats } m = some x := by
  simp only [Env.find?] at h ⊢
  split at h
  · next hb => exact .inr h
  · next hb =>
    rw [Std.HashMap.get?_eq_getElem?, Std.HashMap.getElem?_insert] at h
    split at h
    · exact .inl (Option.some.inj h).symm
    · exact .inr (by rw [Std.HashMap.get?_eq_getElem?]; exact h)

/-- A character set defined. -/
theorem EnvOk.addChars {unit : Nat} {names : Std.HashMap String Entry} {fns : Std.HashMap String Nat} {pats : Array PDef}
    {named : Array PTree} (h : EnvOk { unit, names, fns, pats } named) (n : String) {s : CharSet} (hs : Maximal s) :
    EnvOk { unit, names := names.insert n (charsEntry s), fns, pats } named := by
  refine ⟨h.size, h.counted, h.sets, fun m s' k d hm => ?_⟩
  rcases find?_insert hm with he | he
  · simp only [charsEntry, Entry.chars.injEq] at he
    rw [he.2.1, he.1]; exact ⟨rfl, hs⟩
  · exact h.chars m s' k d he

/-- A function defined: patterns don't see it. -/
theorem EnvOk.addFn {unit : Nat} {names : Std.HashMap String Entry} {fns : Std.HashMap String Nat} {pats : Array PDef}
    {named : Array PTree} (h : EnvOk { unit, names, fns, pats } named) (fns' : Std.HashMap String Nat) :
    EnvOk { unit, names, fns := fns', pats } named := ⟨h.size, h.counted, h.sets, h.chars⟩

/-- A named pattern defined, with the counts and the positions of its tree. -/
theorem EnvOk.addPat {unit : Nat} {names : Std.HashMap String Entry} {fns : Std.HashMap String Nat} {pats : Array PDef}
    {named : Array PTree} (h : EnvOk { unit, names, fns, pats } named) (n : String) (q : Nat) {P : PDef} {t : PTree}
    (h1 : Counted P.facts t) (h2 : P.core.sets = t.sets) :
    EnvOk { unit, names := names.insert n (.pat q), fns, pats := pats.push P } (named.push t) := by
  have hs : pats.size = named.size := h.size
  refine ⟨by simp [hs], fun j => ?_, fun j => ?_, fun m s' k d hm => ?_⟩
  · simp only [get!_push, hs]
    split
    · exact h1
    · exact h.counted j
  · simp only [get!_push, hs]
    split
    · exact h2
    · exact h.sets j
  · rcases find?_insert hm with he | he
    · cases he
    · exact h.chars m s' k d he

/--
**A named pattern that loads has the counts of its body** (rules.md §7.3: "a
reference to a named pattern: its body"), and its own use, "as if it were
used alone", has them too.
-/
theorem loadPat_ok {env : Env} {named : Array PTree} (he : EnvOk env named) {off : Nat} {body : Pat} {conds : Array Cond}
    {s s' : LoadSt FileSt} {P : PDef} {use : Use} (h : loadPat env off body conds s = .ok (P, use) s') :
    let t := treeOf env named body
    Counted P.facts t ∧ P.core.sets = t.sets ∧
      use.nodes = t.counted.nodes ∧ use.positions = t.counted.positions ∧ use.runs = t.counted.runs := by
  unfold loadPat at h
  obtain ⟨⟨facts, caps, bound⟩, _, h1, h⟩ := bind_ok h
  dsimp only at h
  obtain ⟨_, _, _, h⟩ := bind_ok h
  obtain ⟨_, _, _, h⟩ := bind_ok h
  obtain ⟨_, _, _, h⟩ := bind_ok h
  obtain ⟨⟨ranges, unfit, own⟩, _, h2, h⟩ := bind_ok h
  dsimp only at h
  obtain ⟨_, _, _, h⟩ := bind_ok h
  obtain ⟨_, _, _, h⟩ := bind_ok h
  obtain ⟨_, _, _, h⟩ := bind_ok h
  obtain ⟨_, _, _, h⟩ := bind_ok h
  generalize (unfit <|> _ : Option String) = u at h
  cases u with
  | some e =>
    obtain ⟨_, _, h3, _⟩ := bind_ok h
    cases h3
  | none =>
    obtain ⟨B, _, h3, h⟩ := bind_ok h
    obtain ⟨⟨A, width⟩, _, _, h⟩ := bind_ok h
    obtain ⟨h4, -⟩ := pure_ok h
    simp only [Prod.mk.injEq] at h4
    obtain ⟨rfl, rfl⟩ := h4
    have hc := scopePat_counts he h1
    obtain ⟨u1, u2, u3, -, -⟩ := use_counts he h1 h2 h3
    refine ⟨⟨hc.nodes, hc.positions, hc.runs⟩, ?_, u1, u2, u3⟩
    have hb := buildPat_sets he h1 h3
    rw [PTree.sets_expand] at hb
    rw [← hb]
    dsimp only
    split <;> rfl

end Haus.Compiled
