import Haus.RuleLang.Check

/-!
# std/uuid: checking a UUID string

`std/uuid`'s rule is written in the rule language, in the live schema
[`spec/std/uuid.schema.haus`](../../../std/uuid.schema.haus) (core §13.2, §15,
`rules.md`). The model checks a UUID string the way a binding does: the rule
engine (`Haus.RuleLang`) loads that file, and `check s` runs the rule of `Uuid`
on `Uuid(s)`.

Lake doesn't see the file `include_str` reads: after changing
`spec/std/uuid.schema.haus`, rebuild this module (`lake build
Haus.Uuid.Check` after touching it, or a clean build, as CI makes).
-/

namespace Haus.Uuid
open Haus

/-- The live schema of `std/uuid`, with its RFC 9562 rule. -/
def schemaText : String := include_str "../../../std/uuid.schema.haus"

/-- `std/uuid`'s rules, as the engine loads them. The file loads (checked below). -/
def rules : RuleLang.Rules := (RuleLang.load schemaText.toList).toOption.getD default

#guard (RuleLang.load schemaText.toList).toOption.isSome
#guard rules.types.any (·.name == "Uuid")

/--
Whether `s` is a valid `std/uuid#Uuid` string: `std/uuid`'s rule accepts
`Uuid(s)`. Irreducible: proofs about the decoders take it as given, and
unfolding it would only unfold the engine on the schema file.
-/
@[irreducible] def check (s : String) : Bool :=
  (RuleLang.checkCase rules "Uuid" [.text s]).isNone

#guard check "0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"
#guard check "00000000-0000-0000-0000-000000000000"
#guard check "ffffffff-ffff-ffff-ffff-ffffffffffff"
#guard !check "0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57"
#guard !check "{0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57}"
#guard !check "0190c7a85b6e7d3f9a416c2e8f1b0d57"
#guard !check ""

end Haus.Uuid
