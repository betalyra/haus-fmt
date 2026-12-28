---
"@haus-fmt/haus": patch
---

Errors in JSON text are at the same line and column as in every other language: a bad `\u` escape at its backslash, a number that breaks off (`1.`, `1e`) at its first character, a second byte order mark in JSON Lines after the first.
