import Haus.Time.Spec

/-!
# std/time: reading the parts of a string

Pieces that read from the front of a string and return what is left: a
fraction of a second and a duration's components.
`Haus.Time.Spelling` reads a valid string's value with them, and
`Haus.Time.PartsCorrect` proves what they read. They don't check a string:
the model checks std/time with the rule engine (`Haus.Time.check`).
-/

namespace Haus.Time
open Haus

/-- An optional fraction: `.` and 1–9 digits. -/
def fraction : Text → Option (Text × Text)
  | '.' :: t =>
    let ds := t.takeWhile isDigit
    if 1 ≤ ds.length && ds.length ≤ 9 then some ('.' :: ds, t.dropWhile isDigit) else none
  | t => some ([], t)

/-! ## Durations -/

/-- No leading zero: `0` itself is fine. -/
def noLeadingZero : Text → Bool
  | '0' :: _ :: _ => false
  | _ => true

/-- An optional component `n U`: its value if it is there, and the rest. -/
def component (u : Char) (t : Text) : Option Nat × Text :=
  let ds := t.takeWhile isDigit
  match t.dropWhile isDigit with
  | c :: r => if ds != [] && noLeadingZero ds && c == u then (some (num ds), r) else (none, t)
  | [] => (none, t)

/-- The seconds `n[.f]S`, if they are there, and the rest. -/
def seconds (t : Text) : Option Nat × Text :=
  let ds := t.takeWhile isDigit
  match fraction (t.dropWhile isDigit) with
  | some (_, 'S' :: r) => if ds != [] && noLeadingZero ds then (some (num ds), r) else (none, t)
  | _ => (none, t)

end Haus.Time
