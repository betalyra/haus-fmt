/** Every page of the docs in one file, in the order of the outline. */
import type { APIRoute } from "astro";
import { markdownOf, pagesByGroup, plainText } from "@/lib/markdown";

export const GET: APIRoute = async () =>
  plainText((await pagesByGroup()).flatMap(({ pages }) => pages.map(({ page }) => markdownOf(page))).join("\n---\n\n"));
