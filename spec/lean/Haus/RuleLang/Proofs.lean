import Haus.RuleLang.Proofs.Glushkov
import Haus.RuleLang.Proofs.Auto
import Haus.RuleLang.Proofs.Match
import Haus.RuleLang.Proofs.Captures
import Haus.RuleLang.Proofs.Search
import Haus.RuleLang.Proofs.MeetingPairs
import Haus.RuleLang.Proofs.Ambiguity
import Haus.RuleLang.Proofs.AmbiguityFast
import Haus.RuleLang.Proofs.Intervals
import Haus.RuleLang.Proofs.Cost
import Haus.RuleLang.Proofs.Fuel
import Haus.RuleLang.Proofs.LoadPatterns
import Haus.RuleLang.Proofs.LoadKinds
import Haus.RuleLang.Proofs.LoadLoops
import Haus.RuleLang.Proofs.Loaded
import Haus.RuleLang.Proofs.EndToEnd
import Haus.RuleLang.Proofs.Checking
import Haus.RuleLang.Proofs.LoadCaptures
import Haus.RuleLang.Proofs.LoadFuel
import Haus.RuleLang.Proofs.IntsFit
import Haus.RuleLang.Proofs.Longest
import Haus.RuleLang.Proofs.Bound
import Haus.RuleLang.Proofs.LengthFirst
import Haus.RuleLang.Proofs.Inlinable
import Haus.RuleLang.Proofs.Inline
import Haus.RuleLang.Proofs.EvalCost
import Haus.RuleLang.Proofs.LoadSized
import Haus.RuleLang.Proofs.KindsOnce

/-!
# The rule language: proofs about the model (phases 2 to 5)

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
| The faster ambiguity search (`ambiguousFast`, run by the compiled code) is the search | `Haus.RuleLang.Proofs.AmbiguityFast` |
| Intervals are sound; every intermediate integer fits 64 bits | `Haus.RuleLang.Proofs.Intervals` |
| Matching costs at most one live entry per position per character | `Haus.RuleLang.Proofs.Cost` |
| Fuel: once enough, more changes nothing | `Haus.RuleLang.Proofs.Fuel` |
| Loading builds well-formed patterns | `Haus.RuleLang.Proofs.LoadPatterns` |
| Step 3 gives `HasKind`; the functions agree | `Haus.RuleLang.Proofs.LoadKinds` |
| The loops of `loadType` | `Haus.RuleLang.Proofs.LoadLoops` |
| What `load` returns | `Haus.RuleLang.Proofs.Loaded` |
| End to end: matching and captures for every loaded rule | `Haus.RuleLang.Proofs.EndToEnd` |
| Checking a value: the checks after a match, names and values | `Haus.RuleLang.Proofs.Checking` |
| Captures: step 3, step 5 and expanding agree | `Haus.RuleLang.Proofs.LoadCaptures` |
| The fuel `load` gives is enough (step 5 visits every path) | `Haus.RuleLang.Proofs.LoadFuel` |
| End to end: every integer checking computes fits 64 bits; the fuel is enough | `Haus.RuleLang.Proofs.IntsFit` |
| The longest text bounds what a core accepts; a tag's span in a reading | `Haus.RuleLang.Proofs.Longest` |
| The length-first bound bounds every reading whose named patterns' `len` conditions hold | `Haus.RuleLang.Proofs.Bound` |
| Length first changes no verdict | `Haus.RuleLang.Proofs.LengthFirst` |
| Function bodies name only their parameters (step 3) | `Haus.RuleLang.Proofs.Inlinable` |
| A call means its body with the arguments substituted ("as if inlined") | `Haus.RuleLang.Proofs.Inline` |
| Evaluating and computing intervals cost at most `nodes · (2 · depth + 2)` (step 4's counts) | `Haus.RuleLang.Proofs.EvalCost` |
| Nothing is evaluated before step 4 has checked its size; load-time evaluation is cheap | `Haus.RuleLang.Proofs.LoadSized` |
| The kind step checks each function's body once: its table only grows, one entry per function | `Haus.RuleLang.Proofs.KindsOnce` |
-/
