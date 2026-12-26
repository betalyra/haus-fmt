---
"@haus-fmt/haus": minor
---

Loading a schema and decoding with it take time linear in the schema and in the data, whatever the schema looks like. A schema has one limit, on what it costs to load (`schema-too-large`), the same in every binding; the limits on the number of types, instances and patterns are gone. A hostile schema of 637 KB that took 14 s and 1.8 GB to load is refused in 0.4 s.

One limit for length, `maxTextLength` (16 Mi characters, `text-too-long`), replaces `maxStringLength`, `maxNodes` and `maxSteps`: it counts a whole text, each value of a stream, and a value built in code or encoded, as it is written out. `stringify`, `format` and `formatText` give a `Result`, since a pretty text can be too long.

Errors around a `Secret` show nothing of the value, which may be the secret without its wrapper. `schema.file.files` has the warnings of every file of a schema, and `compileReport(schema.file)` what the schema costs.
