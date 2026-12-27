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
        if a.steps > 0 then out := out.push s!"argument {d.id} {a.tag} {showArgPath a.path} {a.total}"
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


/-! ## What counts (rules.md §7.4, §7.5) -/

/-- The operations of the type `T` that binds `s` of the type `arg` with the condition `cond`, and the steps for each character of it. -/
private def counts (arg cond ok bad : String) (before : String := "") : String :=
  let text := before ++ "type T = closed < T " ++ arg ++ " >\n  by \"x\"\n  where T(s): " ++ cond ++ "\n  ok T(" ++ ok ++ ")\n  bad T(" ++ bad ++ ")\n"
  match loadText text.toList with
  | .error e => e.code.name
  | .ok S => match S.rules.toList with
    | [(_, r)] => s!"{r.ops} {r.args.foldl (fun n a => max n a.total) 0}"
    | _ => "?"

private def oneOf (k : Nat) : String := "s in {" ++ ", ".intercalate ((List.range k).map toString) ++ "}"
private def texts (k : Nat) : String := "s in {" ++ ", ".intercalate ((List.range k).map fun i => s!"\"{i}\"") ++ "}"
/-- `n` comparisons joined by `n - 1` times `and`. -/
private def differs (n : Nat) : String := " and ".intercalate ((List.range n).map fun i => s!"s != \"{i}\"")

-- A set counts as the rounds of its lookup, for each character that is read too.
#guard [1, 4, 180].map (fun k => counts "Int32" (oneOf k) "0" "999") == ["1 0", "3 0", "9 0"]
#guard [1, 4, 180].map (fun k => counts "String" (texts k) "\"0\"" "\"x\"") == ["1 1", "3 3", "9 9"]
#guard ["Int", "UInt64", "Decimal", "Float64"].map (fun t => counts t (oneOf 4) "0" "9") == ["3 3", "3 3", "3 3", "4 0"]
-- A comparison reads the characters of an `Int` or a `Decimal`, not those of a `UInt64`.
#guard ["Int", "UInt64", "Decimal"].map (fun t => counts t "s < 5 and s in 0..9" "0" "9") == ["3 2", "3 0", "3 2"]
-- `len` of a text argument reads it, once for a clause; that of a capture or of bytes doesn't.
#guard counts "String" "len(s) < 5, f(s) > 0" "\"a\"" "\"\"" "fn f(x) = len(x) + len(x)\n" == "4 1"
#guard counts "String" "s is {c: lower}, len(c) == 1" "\"a\"" "\"\"" == "4 2"
#guard counts "Bytes" "len(s) < 5" "x\"00\"" "x\"000000000000\"" == "2 0"
-- At most 96 operations for a case clause.
#guard counts "String" ("not (" ++ differs 48 ++ ")") "\"0\"" "\"x\"" == "96 48"
#guard counts "String" ("not not (" ++ differs 48 ++ ")") "\"x\"" "\"0\"" == "rule-too-large"

/-- A type with a tag clause of `caps` captures, 1 + `caps` operations, and a case clause on the tag with `ops` conditions of one operation. -/
private def both (caps ops : Nat) : String :=
  let tag := "A" ++ "".pushn 'b' (caps - 1)
  let pat := "{c0: upper}" ++ "".intercalate ((List.range (caps - 1)).map fun i => " {c" ++ toString (i + 1) ++ ": lower}")
  let conds := if ops == 0 then "" else "\n  where " ++ tag ++ ": " ++ ", ".intercalate ((List.range ops).map fun i => s!"{i} < {i + 1}")
  let text := s!"type T = closed < {tag} | B >\n  by \"x\"\n  where tag is {pat}{conds}\n  ok {tag}\n  bad B\n"
  match loadText text.toList with
  | .error e => e.code.name
  | .ok S => match S.rules.toList with
    | [(_, r)] => s!"{r.ops} {match r.check tag [] { values := 1, chars := caps } with | .ok none m => toString m.steps | _ => "?"}"
    | _ => "?"

-- At most 32 for a tag clause, on its own: the case clause that also runs on the bare tag takes no step, as it rests on literals.
#guard both 31 0 == "32 94" && both 32 0 == "rule-too-large"
#guard both 31 96 == "96 94" && both 31 97 == "rule-too-large"

/-- The operations of the type `T2`, whose clause binds `n` in `binder`, and the steps that checking `T2(T1(T0(n), 7))` takes. -/
private def nested (binder cond : String) : String :=
  let text := "type T0 = closed < T0 Int32 >\ntype T1 = closed < T1 T0 Int32 >\ntype T2 = closed < T2 T1 >\n  by \"x\"\n  where " ++ binder ++ ": " ++ cond ++
    "\n  ok T2(T1(T0(1), 7))\n  bad T2(T1(T0(0), 7))\n"
  match loadText text.toList with
  | .error e => e.code.name
  | .ok S => match S.rules.toList with
    | [(_, r)] => s!"{r.ops} {match r.check "T2" [.case "T1" [.case "T0" [.int 1], .int 7]] { values := 5, chars := 9 } with | .ok none m => toString m.steps | _ => "?"}"
    | _ => "?"

-- Each nested binder is an operation and a step of checking, once for the clause; a name is none, read or not.
#guard nested "T2(T1(T0(n), _))" "n > 0" == "3 3"
#guard nested "T2(T1(T0(n), m))" "n > 0" == "3 3"
#guard nested "T2(T1(T0(n), m))" "n > 0, m > n" == "4 4"

end Haus.Compiled
