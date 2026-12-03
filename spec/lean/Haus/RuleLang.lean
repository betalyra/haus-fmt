import Haus.RuleLang.Syntax
import Haus.RuleLang.Parse
import Haus.RuleLang.Pattern
import Haus.RuleLang.Interval
import Haus.RuleLang.Eval
import Haus.RuleLang.Load
import Haus.RuleLang.Check
import Haus.RuleLang.Whole
import Haus.RuleLang.Enum
import Haus.RuleLang.Tests

/-!
# The rule language (design draft 3): a reference model

A model of the proposed rule language for haus packages, written from the
design draft and the haus spec alone (a clean room: not from the
TypeScript prototype or the Rust build). It is the third implementation for
the differential rule fuzz (`haus-rulelang DIR N`, the batch format) and the
start of the proofs.

| Part | Module |
|---|---|
| Syntax of a rules file | `Haus.RuleLang.Syntax` |
| Parser (any syntax error first) | `Haus.RuleLang.Parse` |
| Patterns: meaning (`Reads`), position automaton, matcher, ambiguity | `Haus.RuleLang.Pattern` |
| Intervals for the 64-bit check | `Haus.RuleLang.Interval` |
| Expressions | `Haus.RuleLang.Eval` |
| Loading: place, scope and kinds, sizes, intervals, patterns, examples | `Haus.RuleLang.Load` |
| Checking a value: length first, matching, conditions, messages | `Haus.RuleLang.Check` |
| Whole values: decoding with every rule, inside out (`=TYPE` lines) | `Haus.RuleLang.Whole` |
| Hand-written cases, the draft's decided corners | `Haus.RuleLang.Tests` |

It depends on the data parser (`Haus.Parser`) and, for whole values, on the
schema-file reader and the reference decoder (`Haus.SchemaFile.Instances`,
`Haus.Schema.Decode`); it builds without the proof modules.
-/
