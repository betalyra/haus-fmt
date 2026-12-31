---
title: haus with coding agents
description: Set up Claude Code, Codex, Cursor and other coding agents to write valid haus, check it, and fix their own mistakes.
---

Your agent knows JSON, so it writes haus almost right. Give it three things and it gets haus right on its own: the few rules that differ from JSON, a checker to run, and errors that say what to write instead.

## 1. Install the checker

```sh
brew install betalyra/tap/haus     # or: cargo install haus-fmt-cli
```

Your agent runs `haus check` on every file it writes. Everything stays on your machine.

## 2. Teach your agent

**Claude Code.** Install the plugin:

```text
/plugin marketplace add betalyra/haus-fmt
/plugin install haus@haus-fmt
```

It loads the haus skill when a task needs it. It also checks each `.haus` file right after Claude edits it, and hands any errors back to Claude.

**Codex, Cursor, Copilot, Gemini, Windsurf, Zed and others.** Install the same skill:

```sh
npx skills add betalyra/haus-fmt --skill haus
```

**Any other agent.** Put this into the `AGENTS.md` of your project:

```markdown
## haus files

Data in this repository is written in haus (`*.haus`), with schemas in `*.schema.haus`: https://haus-fmt.org.
haus is not JSON. The traps:

- No `null`: leave the field out, or write `None` where the schema says `Maybe`.
- Booleans are `True` and `False`.
- Bare keys start with a lowercase letter or `_`; quote keys like `"Name"` or `"x-y"`.
- A tag's payload starts on the tag's line: `Shipped { at: … }`.
- A `Maybe` field is always written, `None` or `Some(x)`; an optional field (`x?: T`) is left out instead.
- Integers have no fraction (`1`, not `1.0`); numbers keep their spelling (`19.90`); never quote numbers or dates (`Date("2026-11-08")`).

Cheat sheet: https://haus-fmt.org/docs/cheat-sheet.md
All docs: https://haus-fmt.org/llms.txt

After changing a `.haus` or `.schema.haus` file:

1. Run `haus check <file> --json`. Fix the first error using its `code`, `message` and `hint` (more under its `docs` link), and repeat until `ok` is true.
2. Run `haus fmt <file>`.

`x.haus` is checked against `x.schema.haus` next to it; for another schema, pass `--schema file.schema.haus#Type`. For third-party schema packages, pass `--package <dir>` or `--packages <folder>` (the official `@haus-fmt/*` packages are built in).
Fix the data, not the schema, unless the task is to change the schema.
Install the checker with `brew install betalyra/tap/haus` or `cargo install haus-fmt-cli`.
```

## 3. Try it

Ask your agent, for example:

- "Turn `settings.json` into haus and write a schema for it."
- "Add a `Qty` type with a rule to `orders.schema.haus`: `Qty(1)` to `Qty(99)`."
- "Our API returns this JSON. Write a haus schema for it."

## What happens then

1. The agent writes the file and runs `haus check order.haus --json`.
2. Each error has a `code`, the line and column, and a `hint` that says what to write.
3. It fixes the error and checks again, until `ok` is `true`.
4. It runs `haus fmt order.haus`.

The exit code is 0 for valid, 1 for invalid, and 2 if the check itself couldn't run. Everything in the JSON output: [Command line](/docs/cli#--json).

**Keep a schema next to your data.** It's the best help you can give an agent: with one, it learns about a misspelled field or a wrong type right away.

## Let your agent read the docs

Point it to **[haus-fmt.org/llms.txt](https://haus-fmt.org/llms.txt)**. That is a short index: how to start, and a link to every page.

| | For your agent |
|---|---|
| [llms.txt](https://haus-fmt.org/llms.txt) | the index, to find the right page |
| [cheat-sheet.md](https://haus-fmt.org/docs/cheat-sheet.md) | the best single page, under 3,000 tokens |
| any page with `.md` at the end | that page as plain Markdown, such as [schemas.md](https://haus-fmt.org/docs/schemas.md) |
| [llms-full.txt](https://haus-fmt.org/llms-full.txt) | every page in one file; large, so only for a search |
