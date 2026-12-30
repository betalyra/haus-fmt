# Rules on records (draft)

A proposal for a version after 1.0, no part of the specification. `§` refers
to [`rules.md`](../rules.md), "core §" to [`README.md`](../README.md).

*Not yet part of the language.* Until then its syntax is `schema-syntax`, and a record
can only be skipped with `_`. The cost model of §7 already covers it, so
adding it changes no limit.

**Where.** A rule may also stand on a record written directly as the type's
definition (`type Range = { start: Int32, end: Int32 }`), and a clause may
look into the payload of a record case:

```haus-schema
type Booking = { from: Date, seats: Int32, note?: String, tags: Array String }
  by "the booking form, version 3"
  where { seats, note, tags: labels }:
    seats in 1..9                 otherwise "between 1 and 9 seats",
    len(note ?? "") <= 500        otherwise "the note is too long",
    len(labels) <= 10             otherwise "at most 10 tags"
  ok  { from: Date("2026-05-01"), seats: 2, tags: [] }
  bad { from: Date("2026-05-01"), seats: 0, tags: [] }

type Shape = < Rect { left: Float64, right: Float64 } | Dot >
  by "the drawing model"
  where Rect { left, right }: left <= right
  ok  Rect { left: 0, right: 1 }
  bad Rect { left: 1, right: 0 }
```

**Syntax.**

```
clause   ::= "where" ws rbinder ws ":" ws cond ( ws "," ws cond )* [ ws "," ]
binder   ::= … | tag ws rbinder
sub      ::= … | rbinder
rbinder  ::= "{" ws rfield ( ws "," ws rfield )* ws [ "," ws ] "}"
rfield   ::= name | key ws ":" ws sub
```

**Meaning.**

- `{ start, end }` binds each field to its own name; `{ start: a }` binds it
  to `a`, which is how a field is named whose key is no name (`"x-y": xy`,
  `in: i`). A field may hold a nested binder. The binder names the fields the
  rule uses, not all of them.
- A field is one the type has, after its spreads, with a type a name can be
  bound to (§4.2). A field that isn't there, or is named twice, is
  `rule-invalid`. A rule never sees a field that an open record ignores.
- An optional field (`note?`) may be absent, and is used like a capture that
  may be (§6.3): only in `has(note)` and `note ?? default`, with a default of
  the field's kind. There is no default for a `Bytes` or a collection.
- A type has one clause for its record. The rule is checked after the
  record's shape and its parts, and rejects it at the record (§9.5).
- A spread of the record drops its rule, as elsewhere (core §14).

**Cost.** A field that a condition reads is one operation (its place is known
when the decoder has read the record), one that nothing reads none, and a
nested binder is one. The characters of a
field's string count like those of an argument, summed through nested
binders, and a default such as `note ?? "…"` is a literal of the schema
(§7.2). `PATH` in the compile report has the field's key: `$.note`,
`$[0].left`.
