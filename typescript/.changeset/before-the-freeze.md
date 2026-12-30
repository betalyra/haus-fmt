---
"@haus-fmt/haus": minor
"@haus-fmt/effect": minor
---

Stricter where 1.0 would otherwise fix it for good: a raw U+2028 or U+2029 is `control-character` in haus text and schema files (write `\u{2028}`; JSON may still have them), the imports of a schema file come before its definitions, `< | >` and an empty `by` are errors, and in the rule language a blank stands between the parts of a pattern and after a number that a word follows. A stream that starts with `#haus` is `version-directive` at once, and an import that reaches a file with the entry file's id is `import-cycle`.
