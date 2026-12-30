/** Each docs page as Markdown: /docs/quick-start.md. */
import type { APIRoute } from "astro";
import { getCollection } from "astro:content";
import { markdownOf, plainText } from "@/lib/markdown";

export const getStaticPaths = async () => (await getCollection("docs")).map((page) => ({ params: { page: page.id }, props: { page } }));

export const GET: APIRoute = ({ props }) => plainText(markdownOf(props.page), "text/markdown");
