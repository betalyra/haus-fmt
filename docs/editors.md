---
title: Editors
description: haus in VS Code, with errors as you type, suggestions, quick fixes, formatting and schemas from your data.
---

## VS Code

```sh
code --install-extension betalyra.haus
```

Or install **haus** from the [Visual Studio Marketplace](https://marketplace.visualstudio.com/items?itemName=betalyra.haus). It works on `.haus` and `.schema.haus` files, with nothing to set up.

### While you write

- **Errors** appear as you type, and say what to write instead.
- **Suggestions** come from your schema: fields, tags and values. Without one, they come from the rest of your file.
- **Quick fixes** (Cmd+. or Ctrl+.) turn JSON habits into haus: `true`, `null`, `'single quotes'`, a missing comma. They also correct a misspelled field, and add a missing import to a schema.
- **Hover** any value to see its type.
- **Format Document** writes the standard layout and keeps your comments.

### Work with schemas

If `order.schema.haus` is next to `order.haus`, your file is checked against it. The status bar shows which schema is in use.

| To | Run |
|---|---|
| find a schema for this file | **haus: Search Schemas in Workspace** |
| start a file from a schema | **haus: New File from a Schema** |
| get a first schema from your data | **haus: Infer Schema from This File** |
| turn JSON into haus | **haus: Paste JSON as haus** |

With a schema, pasted JSON gets the right types: `"19.90"` becomes a decimal, `"2026-11-08"` a date.

### Settings

- `haus.packages`: folders of schema packages your schemas import, such as `["vendor/money", "schemas"]`. The official ones are built in.
- `haus.root`: the folder your schemas may import from. Set it if a schema imports `../shared/money`.

To turn off formatting on save for haus only:

```json
"[haus]": { "editor.formatOnSave": false }
```

All the details: [the extension's README](https://github.com/betalyra/haus-fmt/blob/main/editors/vscode/README.md).

## Other editors

Cursor, VSCodium and Windsurf install extensions from Open VSX. haus isn't there yet.

The extension's language server is a normal LSP server, and there is a [tree-sitter grammar](https://github.com/betalyra/haus-fmt/tree/main/editors/tree-sitter-haus). If you want to connect them to your editor, [tell us on GitHub](https://github.com/betalyra/haus-fmt/issues).
