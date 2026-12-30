/** The index for coding agents (https://llmstxt.org): what to read first, then every page as Markdown. */
import type { APIRoute } from "astro";
import { pagesByGroup, plainText, site } from "@/lib/markdown";

const intro = `# haus

> haus is a text data format: JSON's records, arrays, strings and numbers, plus tags such as \`Shipped { at: … }\`, exact numbers, dates, streams, and optional schemas with rules. Data files end in .haus, schemas in .schema.haus.

- To write haus, read the cheat sheet first: ${site}/docs/cheat-sheet.md
- Check every file you write: \`haus check FILE --json\`, then fix the first error by its \`hint\`. Install: \`brew install betalyra/tap/haus\` or \`cargo install haus-fmt-cli\`.
- haus is not JSON: there is no \`null\`, booleans are \`True\` and \`False\`, and a tag's payload starts on the tag's line.
- Each page below is plain Markdown. Everything in one file (large): ${site}/llms-full.txt`;

export const GET: APIRoute = async () => {
  const groups = (await pagesByGroup()).map(({ label, pages }) =>
    [`## ${label}`, "", ...pages.map(({ page }) => `- [${page.data.title}](${site}/${page.id}.md): ${page.data.description}`)].join("\n"));
  return plainText([intro, ...groups].join("\n\n") + "\n");
};
