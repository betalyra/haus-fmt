# TypeScript examples

The same examples as in [Rust](../../rust/examples), on the same files in [`../../examples`](../../examples):

| Example | Shows |
|---|---|
| [`quickstart`](quickstart) | `thread.haus`: data imported as a typed module, decoding and encoding with its schema, errors as Results (`@haus-fmt/haus`) |
| [`order`](order) | `order.haus`: the official packages (`@haus-fmt/money`, `@haus-fmt/geo`, built in) with their rules on, and codecs as typed pairs (`@haus-fmt/haus`) |
| [`logs`](logs) | `logs.haus`: a stream, read and written entry by entry with Effect `Stream` (`@haus-fmt/effect`) |

## Running them

```sh
cd typescript && pnpm install      # once, for the whole workspace
cd examples/logs                   # or quickstart, order
pnpm start                         # builds the haus packages, then runs src/main.ts
pnpm typecheck                     # tsc 7.1 with the haus content mapper
```

`pnpm start` runs `tsx` with `@haus-fmt/import`'s loader hook, which lets Node import
`.haus` files. To run `tsx` yourself, load the hook too. Plain `tsx src/main.ts`
fails with `Unknown file extension ".haus"`:

```sh
pnpm tsx --import @haus-fmt/import/register src/main.ts            # quickstart, order (plain target)
pnpm tsx --import @haus-fmt/import/register/effect src/main.ts     # logs (Effect target)
```

How `.haus` imports work: [`packages/import`](../packages/import).
Presentation material (the live demo, the video script, a tour): [`../demos`](../demos).
