---
title: std/uuid
description: UUIDs of any version, in their lowercase form. A standard module.
---

```haus-schema
import std/uuid (Uuid)

type Root = { id: Uuid }
```

```haus
{ id: Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57") }
```

A `Uuid` is 32 hex digits in groups of 8, 4, 4, 4 and 12, **in lowercase**. Every version works, and so do the all-zero and all-`f` UUIDs.

## Common mistakes

| Rejected | Why |
|---|---|
| `Uuid("0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57")` | uppercase: write it in lowercase |
| `Uuid("0190c7a85b6e7d3f9a416c2e8f1b0d57")` | the dashes are missing |
| `Uuid("{0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57}")` | no braces |

There is only one way to write a UUID, so two equal UUIDs are always equal text and have the same hash. The error is [`rule-rejected`](/docs/errors#rule-rejected).

## What isn't checked

The version. If you only want version 7, check that in your code.

The rule: [`uuid.schema.haus`](https://github.com/betalyra/haus-fmt/blob/main/spec/std/uuid.schema.haus).
