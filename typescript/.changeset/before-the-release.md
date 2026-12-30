---
"@haus-fmt/haus": minor
"@haus-fmt/effect": minor
---

`parsePlain`, `parseWith`, `parseWithAsync` and `formatText` take the limits of spec §7 as their last argument.

The steps before decoding (`Schema.compile`, `Schema.withCodec`, reading files) fail with `HausError<never>`, so a chain of steps keeps the type of a codec's own error.

A rule on something other than a variant says what to write instead: a type of its own for the value.

`@haus-fmt/effect`: `Haus.Positional` refuses more arguments than the struct has fields, and fewer than it needs (`wrong-payload`); an extra one was dropped. A codec for a schema of `Haus.compile` type-checks without a cast. Mistakes with codecs throw a `HausConfigError` instead of an `Error`.
