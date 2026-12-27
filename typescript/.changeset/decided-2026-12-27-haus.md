---
"@haus-fmt/haus": minor
---

An error of a value read from text with a schema has the `line` and `column` where the value stands (`Schema.decode`, `Schema.decodeStream`, `Schema.fromJson`), also in its JSON form. They are looked for only after a failure, and the message stays without them.

`Schema.declarations(schema)` gives a TypeScript module with the types of a schema and their typed handles, for a script that writes `order.types.ts`.

Writing a `closed` record with a field its type doesn't list is an error, `unknown-field` at the field, as decoding one is; it was dropped silently. A property that is `undefined` counts as missing, and open records still leave such fields out.

A schema given as text has the limit of a schema file: more than 1 MiB is `file-too-large`.
