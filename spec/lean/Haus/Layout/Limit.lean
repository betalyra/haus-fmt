import Haus.Correct
import Haus.Stream.Bytes

/-!
# The text limit of formatted output (core §7, §11)

A formatter, and a writer in the pretty layout, whose result would be longer
than the text limit fails with `text-too-long`: no reader with that limit
could read it back. In a stream the limit is each item's, as when reading.
Formatting can make a text longer, so a file within the limit can fail.
-/

namespace Haus.Layout
open Haus

/-- Whether a reader of a stream with the limits `L` finds no item of `out` too long. -/
def itemsFit (L : Limits) (out : Text) : Bool :=
  match (Stream.Bytes.read { limits := L, maxText := L.maxTextLength } [(String.ofList out).toUTF8.toList]).2 with
  | some e => e.code != .textTooLong
  | none => true

/-- A written text, or `text-too-long`. -/
def fitText (L : Limits) (stream : Bool) (out : Text) : Except Parser.Error Text :=
  if Parser.countedLength out ≤ L.maxTextLength then .ok out
  -- As it is told that the file is a stream, each item is counted by itself.
  else if stream && itemsFit L out then .ok out
  else .error ⟨.textTooLong, s!"formatted, it has more than {L.maxTextLength} characters", 0⟩

theorem fitText_ok {L : Limits} {stream : Bool} {out r : Text} (h : fitText L stream out = .ok r) :
    r = out ∧ (stream = false → Parser.countedLength r ≤ L.maxTextLength) := by
  unfold fitText at h
  split at h
  · next hl => cases h; exact ⟨rfl, fun _ => hl⟩
  · split at h
    · next hs =>
      cases h
      refine ⟨rfl, fun hf => ?_⟩
      rw [hf] at hs; cases hs
    · cases h

end Haus.Layout
