import Haus.Sound.Monad

/-!
# A text of a later version (spec §10)

A text that starts with `#haus`, after a byte order mark or none, is written
for a later version of haus. The parser rejects it at its start, whatever
follows (`parse_directive`), so a stream reader need not read on
(`Haus.Stream.Bytes.read_directive`, `Haus.Stream.readWith_directive`).
-/

namespace Haus.Parser
open Haus Sound

/-- No file starts with `#`. -/
theorem start_hash (L : Limits) (fuel : Nat) (r : Text) : ∃ e, (do ws; fileLoop L (fuel+1) (fuel+1) []).run' ('#' :: r) = .error e := by
  have h1 : isDigit '#' = false := by decide
  have h2 : isUpper '#' = false := by decide
  have h3 : isLowerStart '#' = false := by decide
  have hv : ∃ e, (value L (fuel+1) L.maxDepth).run ('#' :: r) = .error e := by
    simp [value, h1, h2, h3]
  obtain ⟨e, hv⟩ := hv
  refine ⟨e, ?_⟩
  show Prod.fst <$> StateT.run _ _ = _
  simp [ws, wsLoop, fileLoop, hv]

/-- What the parser says of a text `t` that starts with `#haus`: at its first character, the `#`. -/
def directiveError (t : Text) : Error :=
  .at .versionDirective "this file starts with a #haus version directive: it needs a newer version of haus" t

/-- A text that starts with `#haus` is rejected as one of a later version, also after a byte order mark. -/
theorem parse_directive (L : Limits) (t : Text) (h : "#haus".toList <+: t) :
    parse L t = .error (directiveError t) ∧ parse L ('\uFEFF' :: t) = .error (directiveError t) := by
  obtain ⟨r, rfl⟩ := h
  have e : ("#haus".toList ++ r) = '#' :: 'h' :: 'a' :: 'u' :: 's' :: r := rfl
  rw [e]
  suffices h : parse L ('#' :: 'h' :: 'a' :: 'u' :: 's' :: r) = .error (directiveError ('#' :: 'h' :: 'a' :: 'u' :: 's' :: r)) from ⟨h, h⟩
  obtain ⟨x, hx⟩ := start_hash L (4 * r.length + 23) ('h' :: 'a' :: 'u' :: 's' :: r)
  show ((do ws; fileLoop L (4 * (('#' :: 'h' :: 'a' :: 'u' :: 's' :: r).length + 1)) (4 * (('#' :: 'h' :: 'a' :: 'u' :: 's' :: r).length + 1)) []).run'
    ('#' :: 'h' :: 'a' :: 'u' :: 's' :: r)).mapError (directive _) = _
  rw [show 4 * (('#' :: 'h' :: 'a' :: 'u' :: 's' :: r).length + 1) = 4 * r.length + 23 + 1 by simp; omega, hx]
  simp [Except.mapError, directive, directiveError]

end Haus.Parser
