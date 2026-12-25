import Haus.Compiled.Load

/-!
# The compile report (rules.md Appendix B)

`report` gives the lines of Appendix B for a schema that loads, sorted by
their bytes, and `error CODE` for one that doesn't. It reads the numbers off
the compiled schema: nothing is counted again for it.
-/

namespace Haus.Compiled
open Haus

/-- `$[1][0]`. -/
def showArgPath (p : List Nat) : String := p.foldl (fun s i => s ++ s!"[{i}]") "$"

def reportLines (S : Schema) : Array String := Id.run do
  let mut out : Array String := #[s!"cost {S.cost} {S.entries} {S.pairs}"]
  for h : i in [0:S.types.defs.size] do
    let d := S.types.defs[i]
    let r := S.rules.get? i
    out := out.push s!"type {d.id} {d.size} {(r.map (·.ops)).getD 0}"
    if let some r := r then
      if r.tag.isSome then out := out.push s!"argument {d.id} - - {r.tagSteps}"
      for a in r.args do
        if a.steps > 0 then out := out.push s!"argument {d.id} {a.tag} {showArgPath a.path} {a.steps}"
      for h : k in [0:r.uses.size] do
        let u := r.uses[k]
        out := out.push s!"use {d.id} {k} {u.nodes} {u.positions} {u.runs} {u.width}"
  for h : u in [0:S.pats.size] do
    for (n, x) in S.pats[u] do
      out := out.push s!"use {S.units[u]!}#{n} 0 {x.nodes} {x.positions} {x.runs} {x.width}"
  return (out.toList.mergeSort (· ≤ ·)).toArray

def report (r : Except Err Schema) : Array String :=
  match r with
  | .ok S => reportLines S
  | .error e => #[s!"error {e.code.name}"]

/-- The report of `std/uuid`'s text given as a schema without a file name, as rules.md Appendix B gives it. -/
def uuidReport : List String := (report (loadText (include_str "../../../std/uuid.schema.haus" : String).toList)).toList

#guard uuidReport == ["argument ./schema#Uuid Uuid $[0] 2", "cost 5408 52 3744", "type ./schema#Uuid 3 1", "use ./schema#Uuid 0 46 36 68 1"]

end Haus.Compiled
