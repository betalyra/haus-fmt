---
"@haus-fmt/haus": minor
"@haus-fmt/effect": minor
---

Reading a schema and compiling it take at most 16 MiB of texts together (schema files, manifests and `package.json` files, read or given as values), and reading lists at most 1,048,576 entries of directories: more is `too-many-files`, and the read stops there. The `list` method of a `Files` gets the most names the read takes, as `read` does for bytes.
