# haus-fmt.org

The website: the landing page, the [docs](https://haus-fmt.org/docs) and the [playground](https://haus-fmt.org/play), built with [Astro](https://astro.build) and Starlight.

```sh
pnpm install
pnpm dev        # the site on localhost:4321
pnpm build      # to dist/
pnpm preview    # the built site
```

- The docs are the files in [`../docs`](../docs), and the specification is read from [`../spec`](../spec) ([`src/content.config.ts`](src/content.config.ts)). Edit them there.
- The sidebar is in [`astro.config.mjs`](astro.config.mjs): a new page needs an entry.
- `docs/errors.md` is generated from `spec/errors.haus` by `spec/scripts/errors.ts`.
