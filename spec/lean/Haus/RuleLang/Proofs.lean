import Haus.RuleLang.Proofs.Glushkov
import Haus.RuleLang.Proofs.Auto
import Haus.RuleLang.Proofs.Match
import Haus.RuleLang.Proofs.Captures
import Haus.RuleLang.Proofs.Search
import Haus.RuleLang.Proofs.MeetingPairs
import Haus.RuleLang.Proofs.Ambiguity
import Haus.RuleLang.Proofs.Intervals
import Haus.RuleLang.Proofs.Cost
import Haus.RuleLang.Proofs.Fuel

/-!
# The rule language: proofs about the model (phase 2)

Machine-checked claims about the reference model of `Haus.RuleLang`, each
with the hypotheses it needs stated in its theorem (see `spec/lean/README.md`).

| Claim | Module |
|---|---|
| Glushkov's sets read what the pattern reads | `Haus.RuleLang.Proofs.Glushkov` |
| The stored automaton is Glushkov's; numbering changes no text | `Haus.RuleLang.Proofs.Auto` |
| Matching is sound and complete for acceptance | `Haus.RuleLang.Proofs.Match` |
| Captures are well-defined | `Haus.RuleLang.Proofs.Captures` |
| The pair-state search, against two paths over one text | `Haus.RuleLang.Proofs.Search` |
| `pairStep` computes `pairStepSpec` (the interval join) | `Haus.RuleLang.Proofs.MeetingPairs` |
| The ambiguity check is sound and complete | `Haus.RuleLang.Proofs.Ambiguity` |
| Intervals are sound; every intermediate integer fits 64 bits | `Haus.RuleLang.Proofs.Intervals` |
| Matching costs at most one live entry per position per character | `Haus.RuleLang.Proofs.Cost` |
| Fuel: once enough, more changes nothing | `Haus.RuleLang.Proofs.Fuel` |
-/
