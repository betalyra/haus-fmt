---
"@haus-fmt/haus": minor
"@haus-fmt/effect": minor
---

A web `ReadableStream` that isn't read to its end (an error, `break`) is cancelled, and `@haus-fmt/effect` closes every source with the stream, also when a client stalls and the reading is interrupted.

`@haus-fmt/effect`, for data from strangers:

- A recursive union of a record without a tag beside tagged records or an `Option` is refused when the decoder is built: Effect would try each member, in exponential time.
- A union of many literals is looked up, not tried one by one.
- An error never shows a value that `Schema.RedactedFromValue` makes secret, and a message shows keys of the data cut and escaped.
- A record of the data is never taken for one of Effect's own values (`{ "~effect/BigDecimal": 1 }`), and a field named `constructor` or `toString` is there only if the data has it.
- A web stream or async iterable that fails (a client gone) is a typed `HausSourceError` with the source's error as its `cause`, no longer a defect: `Haus.decodeStream` and `Haus.decodeJsonLines` of such a source have it in their error type.
- `Haus.decodeStream` and `Haus.decodeJsonLines` take `requireTerminator`: a stream cut off in its last value fails with `stream-truncated`.
- With a codec, an error of the type's own schema keeps its code (`out-of-range`, `missing-field`) instead of `codec-rejected`.
