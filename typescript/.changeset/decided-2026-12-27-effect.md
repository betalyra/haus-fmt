---
"@haus-fmt/effect": minor
---

`Haus.decode` and `Haus.fromJson` give the errors of a value (`HausSchemaError`, `HausRuleRejected`, `HausCodecRejected`) the `line` and `column` where it stands in the text, also in the JSON form. The elements of a stream have none.

Encoding a `closed` record of a schema file with a field its type doesn't list is an error, `unknown-field` at the field, also for what a codec's `encode` gives; it was dropped silently. A property that is `undefined` counts as missing, and open records still leave such fields out.
