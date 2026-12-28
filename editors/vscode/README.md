# haus for VS Code

> ⚠️ Experimental, like [haus](https://github.com/betalyra/haus-fmt) itself.

Editor support for `.haus` data files and `.schema.haus` schemas. Learn the format at [haus-fmt.org](https://haus-fmt.org).

## Features

- 🎨 **Highlighting** for `.haus` and `.schema.haus`; raw bidi control characters are marked as errors.
- 🚨 **Errors as you type**, e.g. `{ ok: true }` → *booleans are the variants True / False*.
- ✍️ **Suggestions, with or without a schema:** without one, the file is the teacher: keys, tags and short values from similar places, and the next item as a skeleton to fill in with Tab. With one (`order.schema.haus` next to `order.haus`), fields, tags and values come from the schema first. Dates offer today. A value the schema marks `Secret` is never suggested.
- ⌨️ **The punctuation types itself:** `"""` opens a text block with the cursor indented inside, Enter at the end of an entry adds its comma, Enter in a block comment goes on, brackets close.
- 🔧 **Quick fixes** (Cmd+.) for JSON habits (`true`, `null`, `'x'`, `=`, a missing comma), one or all in the file, and for a misspelled field or tag.
- 🏷️ **The schema in use** in the status bar. Click to open it, or to draft one when there is none.
- 💡 **Missing imports in schemas:** use `Date` or `Money` without importing it and the quick fix (Cmd+.) adds `import std/time (Date)` or `import @haus-fmt/money (Money)`, or adds the name to the import you already have.
- 🔍 **Hover with inferred types:** hover any key or value to see the type merged over the whole file. In `Person { type: Engineer }, Person { type: Designer }`, hovering `type` shows `< Engineer | Designer >`. Exact numbers warn when a `Float64` would round them.
- 🧭 **Outline** of fields, items and variants (Cmd+Shift+O), and folding.
- ✨ **Formatting:**
  - **Format Document** (Shift+Alt+F) or **haus: Pretty Print** writes the standard layout (short scalar arrays and positional payloads inline) and keeps comments.
  - **haus: Compact** puts every item on one line and drops comments.
  - A file whose schema next to it has a `Stream` root is formatted as a stream: a comma after a single item too, so that the next can be appended.
- 📝 **haus in Markdown:** ` ```haus ` and ` ```haus-schema ` code blocks are highlighted in the Markdown editor and the Markdown preview.
- 📐 **haus: Infer Schema from This File** opens a `.schema.haus` draft (command palette or the editor title bar). Where no schema type fits the data (`[12, "12n"]`: a schema has no untagged unions; an array never seen with an element), it lists those places and offers a draft with `Any` there instead.

Try it on [`person.haus`](https://github.com/betalyra/haus-fmt/blob/main/examples/person.haus), or on the recursive [`thread.haus`](https://github.com/betalyra/haus-fmt/blob/main/examples/thread.haus), [`filesystem.haus`](https://github.com/betalyra/haus-fmt/blob/main/examples/filesystem.haus) and [`settings-ui.haus`](https://github.com/betalyra/haus-fmt/blob/main/examples/settings-ui.haus).

## Settings

Format on save is not switched on by the extension. If you have it on globally and don't want it for haus:

```jsonc
"[haus]": { "editor.formatOnSave": false }
```

The standard modules (`std/time`, `std/uuid`) and the official packages (`@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/net`) are built in. Every other schema package is given with `haus.packages`, as paths relative to the workspace folder: a package's directory (with `package.haus`), or a folder whose subdirectories are packages. Packages are never looked for, not in `node_modules` either. Every rule is checked, a package's too: its rules are in its schema.

```jsonc
"haus.packages": ["vendor/money", "schemas"]
```

Relative imports in schema files (`import ../shared/money`) stay inside a root: by default the workspace folder that has the schema file (a schema file in no workspace folder: its own directory). `haus.root` gives another one, relative to the workspace folder; it must contain the schema files:

```jsonc
"haus.root": "schemas"
```

Paths in workspace settings (`haus.packages`, `haus.root`) must stay inside the workspace folder (symbolic links resolved); only your user settings may point elsewhere on your computer. Network paths (`\\host\share`) are never used. In a workspace you haven't trusted, its `haus.packages` and `haus.root` are ignored (Workspace Trust).

## Develop

The language server is in [`typescript/packages/language-server`](https://github.com/betalyra/haus-fmt/tree/main/typescript/packages/language-server), with its tests (`pnpm test` in `typescript/`). This folder has what only VS Code can do, and bundles the server from its sources.

Press **F5** in the repo root ("haus extension (dev host)" in `.vscode/launch.json`). A second window opens running the extension from this folder, with `examples/` open. Run `pnpm watch` alongside, and reload that window after changes.

To try a packaged build:

```sh
cd editors/vscode
pnpm install
pnpm run package                              # builds haus.vsix
code --install-extension haus.vsix --force
```

Don't symlink this folder into `~/.vscode/extensions`: VS Code caches the manifest and gets confused when the version changes.
