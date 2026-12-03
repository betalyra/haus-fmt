import Haus.RuleLang

/-!
# `haus-rulelang`: the rule language's batch runner (draft 3, "Differential rule fuzz: batch format")

    haus-rulelang DIR N

For each `k` in `0 … N−1` (five digits): `DIR/k.rules`, a rules file, and
`DIR/k.cases`, one line `TYPE HEX` per test (`HEX`: the string argument as
lowercase hex of its UTF-8), or `@TYPE HEX` (the value without payload whose
tag is that text, through the type's tag clause only), or `=TYPE HEX` (`HEX`:
haus text, one value, decoded with `TYPE` as a schema binding does, every
rule included: `Haus.RuleLang.Whole`). On standard output,
in order: `k load ok` or `k load err CODE`, and after `load ok` one line per
case: `k i ok`, or
`k i no HEX` with the message as hex of its UTF-8; for an `=` line also
`k i at PATH HEX` (a part's rule rejects the value) and `k i err CODE` (any
other error of decoding); `k i err bad-hex` or
`k i err invalid-utf8` for a case that can't be read. Blank lines of
`k.cases` are skipped and not counted. Exit status 0, or 1 when an input
file can't be read (after printing what was read so far).

Reading the files is this executable's only I/O: the model
(`Haus.RuleLang.load`, `checkCase`, `checkWhole`) takes text and returns data.
-/

open Haus Haus.RuleLang

def hexOfBytes (bs : ByteArray) : String :=
  String.join (bs.toList.map fun b =>
    let d := fun (n : Nat) => if n < 10 then Char.ofNat (48 + n) else Char.ofNat (87 + n)
    String.ofList [d (b.toNat / 16), d (b.toNat % 16)])

def hexOf (s : String) : String := hexOfBytes s.toUTF8

/-- Lowercase hex pairs: their bytes, or none. -/
def unhex (h : String) : Option ByteArray :=
  let digit (c : Char) : Option Nat :=
    if '0' ≤ c && c ≤ '9' then some (c.toNat - 48) else if 'a' ≤ c && c ≤ 'f' then some (c.toNat - 87) else none
  let rec go : List Char → ByteArray → Option ByteArray
    | [], acc => some acc
    | a :: b :: r, acc => do go r (acc.push (UInt8.ofNat ((← digit a) * 16 + (← digit b))))
    | [_], _ => none
  go h.toList ByteArray.empty

/--
The verdict of one line, `TYPE HEX` or `@TYPE HEX`: `TYPE(s)`, or, after `@`,
the value without payload whose tag is `s` through `TYPE`'s tag clause only.
-/
def caseVerdict (R : Rules) (first s : String) : Option String :=
  match first.toList with
  | '@' :: type => checkTag R (String.ofList type) s
  | _ => checkCase R first [.text s]

/-- The verdict of an `=TYPE HEX` line: the haus text `s` decoded with `TYPE`, every rule included. -/
def wholeVerdict (R : Rules) (ds : List Def) (type s : String) : String :=
  if !R.types.any (·.name == type) then s!"no {hexOf "not a type of these rules"}"
  else match checkWhole R ds type s with
    | .ok => "ok"
    | .no m => s!"no {hexOf m}"
    | .at p m => s!"at {p} {hexOf m}"
    | .err c => s!"err {c}"

/-- The output line for one case; `ds` are the file's definitions, for `=TYPE` lines. -/
def caseLine (R : Rules) (k : String) (i : Nat) (line : String) (ds : List Def := []) : String :=
  let parts := line.splitOn " "
  let first := parts.headD ""
  let h := (parts.drop 1).headD ""
  match unhex h with
  | none => s!"{k} {i} err bad-hex"
  | some bytes => match String.fromUTF8? bytes with
    | none => s!"{k} {i} err invalid-utf8"
    | some s => match first.toList with
      | '=' :: type => s!"{k} {i} {wholeVerdict R ds (String.ofList type) s}"
      | _ => match caseVerdict R first s with
        | none => s!"{k} {i} ok"
        | some m => s!"{k} {i} no {hexOf m}"

-- `@TYPE` lines (rules.md Appendix A): any tag, through the tag clause only.
section
private def tagRules : Rules :=
  match load "type EUR = < >\n  by \"test\"\n  where tag is upper*3 otherwise \"no code\"\n  ok EUR\n  bad Eur\n".toList with
  | .ok R => R
  | .error _ => default
#guard caseLine tagRules "00000" 0 "@EUR 434846" == "00000 0 ok"
#guard caseLine tagRules "00000" 1 "@EUR 436866" == s!"00000 1 no {hexOf "no code"}"
#guard caseLine tagRules "00000" 2 "@EUR " == s!"00000 2 no {hexOf "no code"}"
#guard caseLine tagRules "00000" 3 "EUR 434846" == s!"00000 3 no {hexOf "no code"}"
#guard caseLine tagRules "00000" 4 "@USD 434846" == s!"00000 4 no {hexOf "not a type of these rules"}"
#guard caseLine tagRules "00000" 5 "@EUR 4" == "00000 5 err bad-hex"
end

-- `=TYPE` lines (rules.md Appendix A, "Whole values"): decoded with every rule, inside out.
section
private def geoText : String :=
  "type LatLng = closed < LatLng Float64 Float64 >\n  by \"t\"\n  where LatLng(lat, lng): lat in -90..90 otherwise \"lat\", lng in -180..180 otherwise \"lng\"\n  ok LatLng(0, 0)\n  bad LatLng(91, 0)\n" ++
  "type BBox = closed < BBox LatLng LatLng >\n  by \"t\"\n  where BBox(LatLng(s, _), LatLng(n, _)): s <= n otherwise \"order\"\n  ok BBox(LatLng(0, 0), LatLng(1, 0))\n  bad BBox(LatLng(1, 0), LatLng(0, 0))\n"
private def geoRules : Rules := (load geoText.toList).toOption.getD default
private def geoDefs : List Def := (parseFile geoText.toList).toOption.getD []
private def whole (type text : String) : String := caseLine geoRules "00000" 0 s!"={type} {hexOf text}" geoDefs
#guard whole "LatLng" "LatLng(90, -180)" == "00000 0 ok"
#guard whole "LatLng" "LatLng(91, 0)" == s!"00000 0 no {hexOf "lat"}"
#guard whole "LatLng" "LatLng(NaN, 0)" == s!"00000 0 no {hexOf "lat"}"
#guard whole "LatLng" "LatLng(0, NegInfinity)" == s!"00000 0 no {hexOf "lng"}"
#guard whole "BBox" "BBox(LatLng(0, 0), LatLng(91, 1))" == s!"00000 0 at $[1] {hexOf "lat"}"
#guard whole "BBox" "BBox(LatLng(1, 0), LatLng(-0, 0))" == s!"00000 0 no {hexOf "order"}"
#guard whole "LatLng" "LatLng(\"a\", 0)" == "00000 0 err type-mismatch"
#guard whole "LatLng" "LatLng(1, 2), LatLng(1, 2)" == "00000 0 err not-one-value"
#guard whole "Point" "Point(1, 2)" == s!"00000 0 no {hexOf "not a type of these rules"}"
end

/-- The output lines for one rules file and its cases. -/
def fileLines (k : String) (rules : ByteArray) (cases : String) : List String :=
  match String.fromUTF8? rules with
  | none => [s!"{k} load err invalid-utf8"]
  | some text => match load text.toList with
    | .error e => [s!"{k} load err {e.code.name}"]
    | .ok R =>
      let ds := (parseFile text.toList).toOption.getD []
      let lines := (cases.splitOn "\n").filter fun l => !l.toList.all Char.isWhitespace
      s!"{k} load ok" :: (lines.zipIdx.map fun (l, i) => caseLine R k i l ds)

def key (n : Nat) : String := let d := toString n; String.ofList (List.replicate (5 - d.length) '0') ++ d

def runBatch (dir : System.FilePath) (count : Nat) : IO UInt32 := do
  let out ← IO.getStdout
  for n in [0:count] do
    let k := key n
    let read : IO (ByteArray × String) := do
      return (← IO.FS.readBinFile (dir / s!"{k}.rules"), ← IO.FS.readFile (dir / s!"{k}.cases"))
    match ← read.toBaseIO with
    | .error e =>
      out.flush
      IO.eprintln s!"{k}: {e}"
      return 1
    | .ok (rules, cases) =>
      for l in fileLines k rules cases do out.putStrLn l
  out.flush
  return 0

/-- `--engine SEED COUNT`: random patterns, the engine against the enumerated meaning (`Haus.RuleLang.Enum`). -/
def runEngine (seed count : Nat) : IO UInt32 := do
  let mut s := seed
  let mut (agree, unconfirmed, fails) := (0, 0, 0)
  for _ in [0:count] do
    let (e, s', _) := genCore 5 s 0 true
    s := s'
    match engineCase ['a', 'b'] 6 e with
    | .agree => agree := agree + 1
    | .unconfirmed => unconfirmed := unconfirmed + 1
    | .fail why =>
      fails := fails + 1
      if fails ≤ 20 then IO.println s!"FAIL {why}\n  {repr e}"
  IO.println s!"{count} patterns: {agree} agree, {unconfirmed} ambiguous without a witness up to 6 characters, {fails} failures"
  return if fails == 0 then 0 else 1

def usage : IO UInt32 := do
  IO.eprintln "usage: haus-rulelang DIR N | haus-rulelang --engine SEED COUNT"
  return 2

def main (args : List String) : IO UInt32 := do
  match args with
  | ["--engine", seed, n] => match seed.toNat?, n.toNat? with
    | some s, some count => runEngine s count
    | _, _ => usage
  | [dir, n] => match n.toNat? with
    | some count => runBatch dir count
    | none => usage
  | _ => usage
