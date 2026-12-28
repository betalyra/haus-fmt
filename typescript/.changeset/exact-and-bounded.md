---
"@haus-fmt/haus": minor
"@haus-fmt/effect": minor
---

`Value.withLimits(limits)` gives the constructors of values with other limits than the default ones (spec §7.2).

Integers in rules are exact in three places where they were rounded: a default beyond 2^53 (`x ?? 9007199254740993`), a sum that leaves ±2^53 and comes back, and arithmetic on the length of a text longer than 16 Mi characters, read with a raised `maxTextLength`.

`@haus-fmt/effect` does work for the fields a record has, not for each field of its schema, in its own steps of decoding and encoding.

Invalid UTF-8 in a stream is `invalid-utf8` in browsers and Deno too, a `package.json` that isn't UTF-8 is ignored like one that isn't JSON, and a message shows at most 256 characters of a path.

`x mod m` is exact for every modulus up to 2^53, and so are integers just below it. A hex number is read with any `maxNumberLength`: a very large one threw a RangeError.
