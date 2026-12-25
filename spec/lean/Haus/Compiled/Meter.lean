import Haus.Compiled.Syntax
import Std.Data.HashMap
import Std.Data.HashSet

/-!
# The load budget (core §14, "The load cost")

Loading runs in one monad, `M`, whose state holds the load cost so far and
what has been built. The cost has two counts: **entries** (type nodes,
members, instances, nodes of conditions and patterns, runs of character
sets), 32 each, and the **pairs** `P · (P + R)` of the uses of patterns
(rules.md §7.3). `charge` and `chargePairs` are the only ways to add to
them; each compares the sum with the budget *before* it is recorded, and
loading calls them before it does the work they stand for: a schema over the
budget is `schema-too-large` without its work being done.

`work` counts the steps loading takes, one for each round of a loop over
something that grows (`tick`). It decides nothing. It is there so that the
function that is counted is the function that runs: the obligation of core
§14, "The work of loading", is a bound on this number by the length of the
text and the cost.
-/

namespace Haus.Compiled
open Haus

/-- The load budget of a schema: 2²⁴, a fixed limit (core §14). -/
def loadBudget : Nat := 2 ^ 24

/-- What an entry weighs in the load cost. -/
def entryWeight : Nat := 32

/-- A warning about a schema (core §14): its code, its place and a message. -/
structure Warning where
  code : Code
  unit : Nat
  off : Nat
  message : String
  deriving Repr, Inhabited

/-- At most this many warnings are reported for one schema, all its files together (core §14). -/
def maxWarnings : Nat := 200

/-- The cost so far, the steps taken and the warnings; `σ` is what a part of loading builds. -/
structure LoadSt (σ : Type) where
  entries : Nat := 0
  pairs : Nat := 0
  work : Nat := 0
  /-- The first `maxWarnings` warnings by file, then source order, and how many there are. -/
  warnings : Array Warning := #[]
  warned : Nat := 0
  /-- An error of core §14 that a runner of rules.md Appendix A only notes: the file still loads. -/
  noted : Option Err := none
  data : σ

abbrev M (σ : Type) := EStateM Err (LoadSt σ)

variable {σ : Type}

def LoadSt.cost (s : LoadSt σ) : Nat := entryWeight * s.entries + s.pairs

/-- A count that can grow far beyond every limit, kept small (rules.md §7.1: saturating arithmetic). -/
def sat (n : Nat) : Nat := min n (2 ^ 26)

def overBudget {α : Type} (unit off : Nat) : M σ α :=
  throw { code := .schemaTooLarge, reason := s!"the schema costs more to load than the budget of {loadBudget} allows", unit, off }

/-- Adds `n` entries to the load cost, if the budget allows it: before the work they stand for. -/
def charge (n unit off : Nat) : M σ Unit := do
  let s ← get
  if entryWeight * (s.entries + n) + s.pairs > loadBudget then overBudget unit off
  else set { s with entries := s.entries + n }

/-- Adds the `P · (P + R)` of a use of a pattern to the load cost, if the budget allows it. -/
def chargePairs (n unit off : Nat) : M σ Unit := do
  let s ← get
  if entryWeight * s.entries + (s.pairs + n) > loadBudget then overBudget unit off
  else set { s with pairs := s.pairs + n }

/-- Counts `n` steps of loading. -/
@[inline] def tick (n : Nat := 1) : M σ Unit := modify fun s => { s with work := s.work + n }

/-- Whether a warning's place is before another's: by file, then source order. -/
def Warning.before (a b : Warning) : Bool := a.unit < b.unit || a.unit == b.unit && a.off < b.off

/--
A warning more, in its place: the first `maxWarnings` by file and then source
order are kept, whatever step of loading finds them, and the rest are only
counted (core §14). It takes at most `maxWarnings` steps.
-/
def warn (w : Warning) : M σ Unit := modify fun s =>
  let ws := s.warnings.toList
  { s with warned := s.warned + 1
           warnings := ((ws.takeWhile (!w.before ·) ++ w :: ws.dropWhile (!w.before ·)).take maxWarnings).toArray }

/--
**No step passes the budget**: whatever `charge` records is within it, so
the cost of a schema that loads is at most `loadBudget`.
-/
theorem charge_within {n u o : Nat} {s s' : LoadSt σ} {a : Unit} (h : charge n u o s = .ok a s') :
    s'.cost ≤ loadBudget := by
  simp only [charge, bind, EStateM.bind, get, getThe, MonadStateOf.get, EStateM.get, overBudget, set,
    throw, throwThe, MonadExceptOf.throw] at h
  split at h
  · cases h
  · next hc =>
    cases h
    simp only [LoadSt.cost]
    omega

theorem chargePairs_within {n u o : Nat} {s s' : LoadSt σ} {a : Unit} (h : chargePairs n u o s = .ok a s') :
    s'.cost ≤ loadBudget := by
  simp only [chargePairs, bind, EStateM.bind, get, getThe, MonadStateOf.get, EStateM.get, overBudget, set,
    throw, throwThe, MonadExceptOf.throw] at h
  split at h
  · cases h
  · next hc =>
    cases h
    simp only [LoadSt.cost]
    omega

/-! ## Strongly connected components -/

/-- What `scc` knows so far. -/
structure SccSt where
  /-- 0: not visited yet, else 1 + the order of the visit. -/
  index : Array Nat
  low : Array Nat
  /-- 0: not in a complete component yet, else 1 + its number. -/
  comp : Array Nat
  stack : List Nat := []
  next : Nat := 1
  comps : Nat := 1
  /-- The vertices being visited, each with the number of its edges taken. -/
  call : List (Nat × Nat) := []

def SccSt.enter (s : SccSt) (v : Nat) : SccSt :=
  let { index, low, comp, stack, next, comps, call } := s
  { index := index.set! v next, low := low.set! v next, comp, stack := v :: stack, next := next + 1, comps, call := (v, 0) :: call }

/-- The vertices on the stack down to `v` are the component `c`. -/
def popTo (v c : Nat) : List Nat → Array Nat → M σ (List Nat × Array Nat)
  | [], comp => return ([], comp)
  | w :: ws, comp => do
    tick
    if w == v then return (ws, comp.set! w c) else popTo v c ws (comp.set! w c)

/-- The rounds of `scc`: each takes an edge of the vertex visited last, or leaves it. -/
def sccLoop (adj : Array (Array Nat)) : Nat → SccSt → M σ SccSt
  | m, { index, low, comp, stack, next, comps, call } => match m, call with
    | _, [] => return { index, low, comp, stack, next, comps, call := [] }
    | 0, _ :: _ => throw { code := .outOfFuel, reason := "components" }
    | m + 1, (v, i) :: call => do
      tick
      if i < adj[v]!.size then
        let w := adj[v]![i]!
        if index[w]! == 0 && w < adj.size then
          sccLoop adj m (SccSt.enter { index, low, comp, stack, next, comps, call := (v, i + 1) :: call } w)
        else
          let low := if comp[w]! == 0 && w < adj.size then low.set! v (min low[v]! index[w]!) else low
          sccLoop adj m { index, low, comp, stack, next, comps, call := (v, i + 1) :: call }
      else
        let lowV := low[v]!
        let low := match call with
          | (u, _) :: _ => low.set! u (min low[u]! lowV)
          | [] => low
        if lowV == index[v]! then
          let (stack, comp) ← popTo v comps stack comp
          sccLoop adj m { index, low, comp, stack, next, comps := comps + 1, call }
        else sccLoop adj m { index, low, comp, stack, next, comps, call }

/-- The components from the vertices `rs` on that aren't visited. -/
def sccFrom (adj : Array (Array Nat)) (rounds : Nat) : List Nat → SccSt → M σ SccSt
  | [], s => return s
  | r :: rs, s => do
    tick
    if s.index[r]! != 0 then sccFrom adj rounds rs s
    else
      let s ← sccLoop adj rounds (s.enter r)
      sccFrom adj rounds rs s

/--
The strongly connected components of a graph given by its successors:
per vertex the number of its component. A component is numbered when it is
complete, so an edge between two components leads to the smaller number
(Tarjan's algorithm, its call stack a list). Each vertex and each edge is
taken once.
-/
def scc (adj : Array (Array Nat)) : M σ (Array Nat) := do
  let n := adj.size
  tick n
  let zero := Array.replicate n 0
  let s ← sccFrom adj (adj.foldl (fun k out => k + out.size + 1) 0) (List.range n) { index := zero, low := zero, comp := zero }
  return s.comp.map (· - 1)

#guard (match (scc #[#[1], #[2], #[0], #[2, 4], #[]] : M Unit (Array Nat)) { data := () } with | .ok c _ => c | .error _ _ => #[]) == #[0, 0, 0, 2, 1]

end Haus.Compiled
