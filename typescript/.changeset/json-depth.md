---
"@haus-fmt/haus": minor
---

The depth limit counts `Some { … }`, a tag with one record, as one level in `h.decode`, `h.encode` and `h.fromJson` too, and a `Date("…")` as a level when it is encoded. An error writing schema-based JSON is at its place in the haus value (`$[0]`), not in the JSON (`$.value`).
