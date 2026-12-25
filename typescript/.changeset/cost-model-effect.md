---
"@haus-fmt/effect": minor
---

`maxTextLength` (16 Mi characters, `text-too-long`) replaces the limits `maxStringLength`, `maxNodes` and `maxSteps`, for encoded values too: an object shared so often that its value would be longer fails with it, at the value given, before Effect's encoder starts.

Schemas with chains of tens of thousands of types compile, and a type that spreads bring to many places is built once. Errors around a `Secret` show nothing of the value.
