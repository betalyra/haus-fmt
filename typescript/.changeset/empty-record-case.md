---
"@haus-fmt/effect": patch
---

Two types of schema files work as in every other language: a case with an empty record (`< A {} >`) takes `A {}` and not `A` alone, and a `Maybe` inside itself (`type T = Maybe T`) is tagged in schema-based JSON under its other names too (`type Used = T`).
