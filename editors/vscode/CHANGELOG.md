# Changelog

## 0.5.0

- **haus: Search Schemas in Workspace** lists every type in the folder's schemas and in your packages, those that fit the data first, with how many errors the others have. The file is then checked and helped as with a schema next to it. haus looks through the workspace only when you ask it to. A choice is kept until you close or reload the window and is never written anywhere; a schema next to the file (`order.schema.haus` for `order.haus`) is the lasting way, always comes first, and is the one `haus check` knows.
- A click on `No schema` in the status bar opens a small menu: search the workspace for a schema, or draft one from the data. On a chosen type: open its schema, stop using it, or search again.
- **haus: New File from a Schema**: pick a type and get a file with every required field.
- Suggestions from the schema's own examples: where a type has a rule, its `ok` examples are offered as values. Never for a `Secret`.
- **haus: Paste JSON as haus**, also in the menu that VS Code (1.97 or newer) shows after a paste. With a schema, dates, decimals and tags are read as the type of the place says, if the JSON has the form haus gives them; otherwise it is pasted as plain data, and a message says what doesn't fit first and where. Without a schema it is plain data; if you then search for the type, the JSON is read again as that. Fields the type doesn't list are kept.
- In a workspace you haven't trusted, the folder is not searched for schemas.

## 0.4.0

- Suggestions without a schema, learned from the file: the keys of similar records, tags with their payloads, short values already used there, and the next item of a list or stream as a skeleton with the fields all the others have. Where nothing is known, `True`, `False`, `None`, dates and times (today's and now), a duration, money and a text block. Space and `"` open the list too; `{`, `[` and `,` don't any more, so that Enter after them is a new line and not a suggestion.
- Suggestions with a schema: fields in the schema's order, the required ones first and without those after the cursor; dates offer today; the file's own values for a `String`, a number, an `Any` and a `Map`'s keys. A value of a `Secret` is never suggested. VS Code's suggestions of any word in the open files are off for data files.
- `"""` closes itself, with the cursor on an indented line of its own. Enter at the end of an entry adds the comma if it is surely missing, and goes on with ` * ` in a block comment. `<` closes itself in schema files.
- Quick fixes in data files: `true`, `false` and `null` (or leave the field out), `'single quotes'`, a missing comma, `=` for `:`, a payload on the line after its tag, all of them in the file at once; and a misspelled field or tag, when the schema knows the one that was meant. A fix is not offered where the file would have more errors with it.
- The schema in use is in the status bar (`Order · order.schema.haus`, `Stream Event · logs.schema.haus`). A click opens it; at `No schema`, a click drafts one from the data. A schema file made or removed next to an open data file is noticed at once.
- The value of a `Secret` is no longer shown in the outline. While a file's schema can't be used, nothing says which values are secrets, so the hover shows none and the outline only names.
- Unsaved changes of an open schema count too when its path has characters that VS Code writes differently in URIs, such as brackets, and on Windows.
- Folding of brackets, text blocks, comments and a schema's imports.
- A file that takes long to check is checked in a pause of your typing.
- The language server is a package of its own, for other editors to come.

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
