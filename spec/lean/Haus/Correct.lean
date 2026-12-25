import Haus.Sound.Values
import Haus.Complete.Values

/-!
# The reference parser computes the grammar

Soundness and completeness together: the parser accepts exactly the files
the grammar describes, with the same values.
-/

namespace Haus

theorem parse_correct (L : Limits) (input : Text) (vs : List Value) :
    Parser.parse L input = .ok vs ↔ Grammar.File L input vs :=
  ⟨Sound.parse_sound L input vs, Complete.parse_complete L input vs⟩

/--
**Unambiguity.** A text has at most one meaning: if the grammar derives two
lists of values from it, they are the same. (Whitespace may be split between
rules in more than one way; the values can't differ.)
-/
theorem File.unique {L : Limits} {input : Text} {vs vs' : List Value}
    (h : Grammar.File L input vs) (h' : Grammar.File L input vs') : vs = vs' := by
  have := (parse_correct L input vs).mpr h
  rw [(parse_correct L input vs').mpr h'] at this
  exact (Except.ok.inj this).symm

/-! ## A text given whole (spec §7.2) -/

namespace Parser

/-- The characters of a text that the text limit counts: all but a byte order mark at the start. -/
def countedLength (input : Text) : Nat :=
  match input with
  | '\uFEFF' :: r => r.length
  | r => r.length

/--
**A text given whole**: its characters are counted before it is parsed, so
one over the text limit is `text-too-long`, at its first character, whatever
else is wrong with it (spec §7.2).
-/
def parseText (L : Limits) (input : Text) : Except Error (List Value) :=
  if countedLength input > L.maxTextLength then
    .error ⟨.textTooLong, s!"a text of more than {L.maxTextLength} characters", countedLength input⟩
  else parse L input

/-- `parseText` for a single document (spec §6). -/
def parseTextDocument (L : Limits) (input : Text) : Except Error Value :=
  if countedLength input > L.maxTextLength then
    .error ⟨.textTooLong, s!"a text of more than {L.maxTextLength} characters", countedLength input⟩
  else parseDocument L input

private def L5 : Limits := { maxTextLength := 5 }
#guard parseText L5 "[1,,2,3,4]".toList matches .error ⟨.textTooLong, _, 10⟩
#guard (parseText L5 "\uFEFF[1,2]".toList).toOption.isSome && (parseText L5 "[1,2]".toList).toOption.isSome

end Parser

/--
**A text given whole is read exactly when it is within the text limit and
the grammar describes it**, and then its values are the grammar's.
-/
theorem parseText_correct (L : Limits) (input : Text) (vs : List Value) :
    Parser.parseText L input = .ok vs ↔ Parser.countedLength input ≤ L.maxTextLength ∧ Grammar.File L input vs := by
  unfold Parser.parseText
  split
  · next h => simp; omega
  · next h => rw [parse_correct]; exact ⟨fun hf => ⟨by omega, hf⟩, fun hf => hf.2⟩

end Haus
