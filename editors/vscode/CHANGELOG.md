# Changelog

## 0.3.0

- **haus: Infer Schema from This File** says where no schema type fits the data (an array with numbers and strings, one never seen with an element, a `Maybe` only seen as `None`), instead of writing a schema that doesn't load. "Infer with Any" writes `Any` at these positions, with a comment.
- Formatting keeps a short array of numbers, strings or tags on one line when it fits the line width (`["a", "b"]`); before, every element had a line of its own.
- One limit for the length of a file, 16 Mi characters (`text-too-long`), replaces those for strings, keys and the number of values. A schema has one limit too, on what it costs to load (`schema-too-large`), and `Secret`s are at most 4 deep directly around each other. An expensive schema is refused at once and no longer blocks the editor.
- The official package `@haus-fmt/net` (`Url`, `Email`, `Ipv4`, `Ipv6`, `Ip`) is built in, its rules checked as the other official packages' are; a type of it used without its import gets the quick fix that adds the import.
- Highlighting scopes that themes colour as meant: tags (`EUR`, `Uuid(…)`, in data and schema files) are enum members (`variable.other.enummember`), no longer a constant that many themes colour like a keyword; a pattern's literals, `|`, groups and repetitions (`*4` as one token) use the regular-expression scopes, so patterns stand apart from messages and from arithmetic `*`; named patterns and character sets are constants (`variable.other.constant`), the same where defined and where used, no longer types; an import's module (`std/time`, `@haus-fmt/money`) is a namespace, an attribute (`@deprecated`) an attribute name.
- Highlighting for the rule language in schema files (and in ` ```haus-schema ` blocks of Markdown files): `chars`, `pattern` and `fn` definitions, a type's rule (`by`, `where` clauses with their binders, `where tag is …`, `ok`/`bad` examples highlighted as haus values), patterns (strings and ranges, the character sets `digit` `upper` `lower` `alpha` `alnum`, captures `{name: … in a..b}`, groups, `|`, `?`, `*`, `*n`, `*n..m`, `*n..`) and conditions (`is`, `otherwise`, `in`, `if`/`then`/`else`, `and`/`or`/`not`, `div`/`mod`, `len`, `has`, `??`, comparisons, arithmetic, negative numbers, sets, calls). The Markdown preview shows the rule words as keywords.
- Packages are never looked for in `node_modules` any more (packages 0.3): the official packages (`@haus-fmt/money`, `@haus-fmt/geo`) and the standard modules (`std/time`, `std/uuid`, new) are built in, and every other package comes from `haus.packages`. Every rule is checked, in the rule language, a package's too (it is in the package's schema): `Money(1, Eur)` is an error, `rule-rejected`. A data file checked with a schema has its rules checked, as when decoding: a value a rule rejects is an error (`rule-rejected`), at its place. A manifest with the field `rules` is an error at the import that reaches the package (`package-manifest`). An import of the former package `@haus-fmt/uuid` says to import `std/uuid`.
- Formatting a data file whose schema next to it (`x.schema.haus` for `x.haus`) has a `Stream` root writes it as a stream: a comma after a single item too, so that the next can be appended (spec §11). Other files format as before.
- Comments are read left to right: a control or bidi character or a lone carriage return in a block comment that is never closed is the error shown, at its place, instead of the missing `*/`.
- Data files checked with a schema: a `Stream` file is checked item by item, so a syntax error shows together with the errors of the items before it. Each missing field is an error of its own. The check stops after 200 errors (hints don't count) and says so with a note at the start of the file.

## 0.2.0

- Schema files: an import of an official package with profiles (`@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/uuid`) gets a note (`missing-codec`, information) that the editor doesn't check the profiles' rules: your application checks them by adding a codec.
- Schema files: relative imports stay inside the workspace folder that has the schema file (before: the schema file's own directory), and the new setting `haus.root` gives another root, relative to the workspace folder. A relative import follows no symbolic link.
- Highlighting for ` ```haus ` and ` ```haus-schema ` code blocks in Markdown files, in the editor and the preview.
- Schema files: a type from a standard module or an official extension used without its import (`Date`, `Money`, `LatLng`, `Uuid`) gets a quick fix that adds the import, to the module's existing import if there is one. When more types of that module are missing, a second fix adds them all. For a package such as `@haus-fmt/money`, the error and the hover also say to install it with your package manager.

## 0.1.0

First Marketplace release.

- Highlighting for `.haus` and `.schema.haus`
- Errors as you type
- Inferred types on hover
- Outline
- Formatting: Format Document / Pretty Print, and Compact
- Infer Schema from This File
