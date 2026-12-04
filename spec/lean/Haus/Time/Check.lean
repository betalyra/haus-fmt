import Haus.Time.Spec
import Haus.RuleLang.Check

/-!
# std/time: checking a string

std/time's rules are written in the rule language, in the live schema
[`spec/std/time.schema.haus`](../../../std/time.schema.haus) (core §15,
`rules.md`). The model checks a std/time string the way a binding does: the
rule engine (`Haus.RuleLang`) loads that file, and `check ty s` runs the rule
of the type `ty` on `ty(s)`. There is no checker of its own: the file read
here is the one the bindings read, byte for byte.

A string the rule rejects is still `invalid-time` at the string, not
`rule-rejected` (core §15, errors.md): the decoders that call `check` say so.

`Haus.Time.Spec` states the same rules as Lean definitions (`Valid`), for the
properties proven about them (`Calendar`, `Props`, `Spelling`). That the
engine on this file accepts exactly `Valid` is not proven (the hand-written
checker that preceded it was, `check_iff`); the rows below, one per rule of
`spec/std/time.md`, run through the engine.

Lake doesn't see the file `include_str` reads: after changing
`spec/std/time.schema.haus`, rebuild this module (`lake build
Haus.Time.Check` after touching it, or a clean build, as CI makes).
-/

namespace Haus.Time
open Haus

/-- The live schema of std/time, with its rules. -/
def schemaText : String := include_str "../../../std/time.schema.haus"

/-- std/time's rules, as the engine loads them. The file loads (checked below). -/
def rules : RuleLang.Rules := (RuleLang.load schemaText.toList).toOption.getD default

#guard (RuleLang.load schemaText.toList).toOption.isSome
#guard TimeType.all.all fun ty => rules.types.any (·.name == ty.name)

/--
Whether `s` is a valid value of the std/time type `ty`: its rule accepts
`ty(s)`. Irreducible: proofs about the decoders take it as given, and
unfolding it would only unfold the engine on a long file.
-/
@[irreducible] def check (ty : TimeType) (s : Text) : Bool :=
  (RuleLang.checkCase rules ty.name [.text (String.ofList s)]).isNone

/-! ## The rules of spec/std/time.md, row by row -/

private def ok (ty : TimeType) (s : String) : Bool := check ty s.toList
private def no (ty : TimeType) (s : String) : Bool := !check ty s.toList

-- Types
#guard ok .date "2026-11-09"
#guard ok .time "14:30:00.250"
#guard ok .dateTime "2026-11-09T14:30:00"
#guard ok .instant "2026-11-09T14:30:00Z"
#guard ok .zonedDateTime "2027-03-29T10:00:00+01:00[Europe/Lisbon]"
#guard ok .duration "PT1H30M"
#guard ok .yearMonth "2026-11"
#guard ok .timeZone "Europe/Lisbon" && ok .timeZone "+01:00"
-- Year
#guard ok .date "0000-01-01" && ok .date "9999-12-31"
#guard no .date "+12026-11-09" && no .date "-0001-01-01"
-- Day
#guard no .date "2026-02-29" && no .date "1900-02-29" && no .date "2026-04-31"
#guard ok .date "2024-02-29" && ok .date "2000-02-29" && ok .date "0000-02-29"
#guard no .date "2026-01-00"
-- Month
#guard no .date "2026-13-01" && no .date "2026-00-10" && no .yearMonth "2026-13" && no .yearMonth "2026-00"
-- Hour, minute, second
#guard no .time "14:30" && no .time "24:00:00" && no .time "12:60:00" && ok .time "23:59:59"
-- Leap seconds
#guard no .time "23:59:60"
-- Fraction
#guard ok .time "12:00:00.123456789" && no .time "12:00:00.1234567890" && no .time "12:00:00."
#guard no .duration "PT1.5H" && ok .duration "PT1.5S"
-- Separators
#guard no .dateTime "2026-11-09t14:30:00" && no .dateTime "2026-11-09 14:30:00"
#guard no .instant "2026-11-09T14:30:00z"
-- Offset
#guard no .instant "2026-11-09T14:30:00-00:00" && ok .instant "2026-11-09T14:30:00+00:00"
#guard no .instant "2026-11-09T14:30:00+24:00" && no .instant "2026-11-09T14:30:00+0100"
#guard ok .instant "2026-11-09T14:30:00-23:59"
-- Zone
#guard no .zonedDateTime "2026-11-09T14:30:00Z[!Europe/Lisbon]"
#guard no .zonedDateTime "2026-11-09T14:30:00Z[Europe/../etc]"
#guard no .timeZone "Europe/../etc" && no .timeZone "./x" && no .timeZone "Europe//Lisbon"
#guard no .timeZone "Europe/" && no .timeZone "1Europe" && no .timeZone ""
#guard ok .timeZone "America/Argentina/Buenos_Aires" && ok .timeZone "Etc/GMT+5" && ok .timeZone "Zulu"
-- `Z` is the offset letter, not a zone name, and so is `z`
#guard no .timeZone "Z" && no .zonedDateTime "2026-11-09T14:30:00Z[Z]" && no .zonedDateTime "2026-11-09T14:30:00+01:00[Z]"
#guard no .timeZone "z" && no .zonedDateTime "2026-11-09T14:30:00Z[z]" && no .zonedDateTime "2026-11-09T14:30:00+01:00[z]"
#guard ok .timeZone "zulu" && ok .zonedDateTime "2026-11-09T14:30:00Z[zulu]"
#guard no .timeZone "-00:00" && no .timeZone "+24:00"
#guard ok .timeZone (String.ofList (List.replicate 255 'a')) && no .timeZone (String.ofList (List.replicate 256 'a'))
-- A zone name can't leave the tz database (Props, T3)
#guard no .timeZone "Europe/../../../etc/passwd" && no .timeZone "/etc/passwd"
-- RFC 9557 tags
#guard no .zonedDateTime "2026-11-09T14:30:00Z[Europe/Lisbon][u-ca=iso8601]"
#guard no .zonedDateTime "2026-11-09T14:30:00Z" && no .zonedDateTime "2026-11-09T14:30:00[Europe/Lisbon]"
-- Duration
#guard no .duration "P" && no .duration "PT" && no .duration "P1DT" && no .duration "+PT1H" && no .duration "p1d"
#guard ok .duration "-P1Y2M3W4DT5H6M7.5S" && ok .duration "P1M" && ok .duration "PT1M" && ok .duration "PT0S"
#guard no .duration "PT1M1H" && no .duration "P1D1Y" && no .duration "P1.5D"
#guard ok .duration "P4294967295Y" && no .duration "P4294967296Y" && no .duration "P4294967296W"
#guard ok .duration "PT9007199254740991S" && no .duration "PT9007199254740992S"
#guard ok .duration "PT9007199254740991.999999999S"
#guard ok .duration "P104249991374D" && no .duration "P104249991375D"
#guard no .duration "P01D" && no .duration "PT00S" && no .duration "PT01.5S" && ok .duration "PT0.05S"
#guard no .duration "-P0D" && no .duration "-PT0S" && no .duration "-PT0.000S" && no .duration "-P0Y0M"
#guard ok .duration "-PT0.001S" && ok .duration "-P10D"
#guard no .duration "P0D" && no .duration "P1DT0S" && no .duration "P0Y1D" && no .duration "PT1H0M" && no .duration "PT1M0.0S"
#guard ok .duration "PT0S" && ok .duration "PT0.000S" && ok .duration "P1DT0.5S" && ok .duration "PT0.5S" && no .duration "P1DT0.00S"
-- Other ISO 8601 forms
#guard no .date "2026-W45-1" && no .date "2026-313" && no .date "20261109"
#guard no .duration "R5/PT1H" && no .instant "2026-11-09T14:30:00Z/2026-11-10T14:30:00Z"

end Haus.Time
