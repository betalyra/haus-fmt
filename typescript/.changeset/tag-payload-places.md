---
"@haus-fmt/effect": patch
---

The place of an error in a payload that lists a field `_tag` is right when the data also has an unlisted field `value`: `$._tag`, not `$.value._tag`.
