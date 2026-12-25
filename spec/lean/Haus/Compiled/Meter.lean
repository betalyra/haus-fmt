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

/--
The strongly connected components of a graph given by its successors:
per vertex the number of its component. A component is numbered when it is
complete, so an edge between two components leads to the smaller number
(Tarjan's algorithm, its call stack an array). Each vertex and each edge is
taken once: `2 (n + e)` rounds.
-/
def scc (adj : Array (Array Nat)) : Array Nat := Id.run do
  let n := adj.size
  let rounds := 2 * (n + adj.foldl (· + ·.size) 0) + 2
  -- 0: not visited yet, else 1 + the order of the visit.
  let mut index : Array Nat := Array.replicate n 0
  let mut low : Array Nat := Array.replicate n 0
  -- 0: not in a complete component yet, else 1 + its number.
  let mut comp : Array Nat := Array.replicate n 0
  let mut stack : Array Nat := #[]
  let mut next := 1
  let mut comps := 1
  for r in [0:n] do
    if index[r]! != 0 then continue
    index := index.set! r next
    low := low.set! r next
    next := next + 1
    stack := stack.push r
    let mut call : Array (Nat × Nat) := #[(r, 0)]
    for _ in [0:rounds] do
      let some (v, i) := call.back? | break
      call := call.pop
      let out := adj[v]!
      if h : i < out.size then
        call := call.push (v, i + 1)
        let w := out[i]
        if w ≥ n then continue
        if index[w]! == 0 then
          index := index.set! w next
          low := low.set! w next
          next := next + 1
          stack := stack.push w
          call := call.push (w, 0)
        else if comp[w]! == 0 then low := low.set! v (min low[v]! index[w]!)
      else
        if low[v]! == index[v]! then
          for _ in [0:stack.size] do
            let w := stack.back!
            stack := stack.pop
            comp := comp.set! w comps
            if w == v then break
          comps := comps + 1
        if let some (u, _) := call.back? then low := low.set! u (min low[u]! low[v]!)
  return comp.map (· - 1)

#guard scc #[#[1], #[2], #[0], #[2, 4], #[]] == #[0, 0, 0, 2, 1]

end Haus.Compiled
