/**
 * The docs as plain Markdown, for coding agents: /docs/PAGE.md, /llms.txt and /llms-full.txt. The Markdown pages are
 * as written; from the MDX ones the components are taken out: a story's steps get their code, tabs their names.
 */
import { getCollection, type CollectionEntry } from "astro:content";
import { outline } from "@/lib/outline";

export const site = "https://haus-fmt.org";

type Page = CollectionEntry<"docs">;

const fence = (lang: string, title: string | undefined, code: string) =>
  "```" + lang + (title ? ` title="${title}"` : "") + "\n" + code.trim() + "\n```";

/** The texts of `export const steps = [`…`, …]`, their escapes undone. */
function storySteps(source: string): string[] {
  const list = /^export const steps = \[\n([\s\S]*?)^\];$/m.exec(source)?.[1] ?? "";
  return [...list.matchAll(/`((?:\\[\s\S]|[^\\`])*)`/g)].map((m) => m[1]!.replace(/\\([\\`$])/g, "$1"));
}

const attribute = (tag: string, name: string) => new RegExp(`\\b${name}="([^"]*)"`).exec(tag)?.[1];

/** `text` with `change` applied outside its fenced code. */
const outsideFences = (text: string, change: (prose: string) => string) =>
  text.split(/(^```[^\n]*\n[\s\S]*?^```$)/m).map((part, i) => (i % 2 === 0 ? change(part) : part)).join("");

function withoutComponents(source: string): string {
  const steps = storySteps(source);
  const prose = source.replace(/^export const steps = \[\n[\s\S]*?^\];$/m, "");
  return outsideFences(prose, (text) =>
    text
      .replace(/^(?:import|export) .*$/gm, "")
      .replace(/<Step\b([^>]*)>([\s\S]*?)<\/Step>/g, (_, tag: string, body: string) => {
        const code = steps[Number(/steps\[(\d+)\]/.exec(tag)?.[1])] ?? "";
        return `${body.trim()}\n\n${fence(attribute(tag, "lang") ?? "haus", attribute(tag, "label"), code)}\n`;
      })
      .replace(/<LinkCard\b([^>]*)\/>/g, (_, tag: string) => `- [${attribute(tag, "title")}](${attribute(tag, "href")}): ${attribute(tag, "description")}`)
      .replace(/<TabItem\b([^>]*)>/g, (_, tag: string) => `**${attribute(tag, "label")}**`)
      // Charts and tables made from the benchmark's data: the page has them.
      .replace(/^\{\w+ && (?:.*\}$|\([\s\S]*?^\)\}$)/gm, "")
      .replace(/\{\w+ && <>[\s\S]*?<\/>\}/g, "")
      .replace(/^ *<\/?[A-Z]\w*[^>]*>$/gm, ""));
}

/** One page: its title, its description, its text with links that lead to Markdown too. */
export function markdownOf(page: Page): string {
  const body = page.body ?? "";
  const text = page.filePath?.endsWith(".mdx") ? withoutComponents(body) : body.replace(/^<!-- (?!rule:)[\s\S]*?-->$/gm, "");
  const linked = outsideFences(text, (prose) => prose.replace(/\]\((\/docs[^)#\s]*)(#[^)\s]*)?\)/g, (_, path: string, hash = "") => `](${site}${path.replace(/\/$/, "")}.md${hash})`));
  return `# ${page.data.title}\n\n${page.data.description ? `> ${page.data.description}\n\n` : ""}${linked.replace(/\n{3,}/g, "\n\n").trim()}\n`;
}

/** The pages of the outline, by group. */
export async function pagesByGroup() {
  const pages = new Map((await getCollection("docs")).map((p) => [p.id, p]));
  return outline.map(({ label, items }) => ({
    label,
    pages: items.flatMap(({ label, slug }) => {
      if (slug === undefined) return [];
      const page = pages.get(slug);
      if (page === undefined) throw new Error(`src/lib/outline.ts: no page ${slug}`);
      return [{ label, page }];
    }),
  }));
}

export const plainText = (text: string, type = "text/plain") => new Response(text, { headers: { "Content-Type": `${type}; charset=utf-8` } });
