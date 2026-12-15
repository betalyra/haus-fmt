/**
 * Watercolour for the docs' charts, in plain SVG (no script): a filter that lets a
 * mark's edge wander a little, darkens the edge where pigment collects (the tide
 * line), and granulates the pigment with paper grain, as the washes of the landing
 * page do (paint.ts). The length of a bar stays exact: the edge moves by a pixel or
 * two, and the numbers stay in crisp ink outside the marks.
 */

/** Adds the filter `id` to `svg` and applies it to every rect under `selector`. */
export function wash(document: Document, svg: Element, id: string, selector: string) {
  const ns = "http://www.w3.org/2000/svg";
  const el = (name: string, attrs: Record<string, string | number>, parent: Element) => {
    const e = document.createElementNS(ns, name);
    for (const [k, v] of Object.entries(attrs)) e.setAttribute(k, String(v));
    parent.appendChild(e);
    return e;
  };
  const defs = el("defs", {}, svg);
  svg.insertBefore(defs, svg.firstChild);
  const f = el("filter", { id, x: "-6%", y: "-50%", width: "112%", height: "200%", "color-interpolation-filters": "sRGB" }, defs);
  // The edge wanders: low-frequency noise displaces the shape by up to ~2px.
  el("feTurbulence", { type: "fractalNoise", baseFrequency: "0.045 0.11", numOctaves: 2, seed: 4, result: "warp" }, f);
  el("feDisplacementMap", { in: "SourceGraphic", in2: "warp", scale: 4, xChannelSelector: "R", yChannelSelector: "G", result: "shape" }, f);
  // The tide line: the shape minus itself shrunk, laid over it again.
  el("feMorphology", { in: "shape", operator: "erode", radius: 1.3, result: "inner" }, f);
  el("feComposite", { in: "shape", in2: "inner", operator: "out", result: "edge" }, f);
  // Paper grain: fine noise turned into an alpha between ~0.7 and 1.
  el("feTurbulence", { type: "fractalNoise", baseFrequency: 0.85, numOctaves: 1, seed: 9, result: "noise" }, f);
  el("feColorMatrix", { in: "noise", type: "matrix", values: "0 0 0 0 0  0 0 0 0 0  0 0 0 0 0  0 0 0 -0.75 1.25", result: "grain" }, f);
  el("feComposite", { in: "shape", in2: "grain", operator: "in", result: "granulated" }, f);
  const merge = el("feMerge", {}, f);
  el("feMergeNode", { in: "granulated" }, merge);
  el("feMergeNode", { in: "edge" }, merge);
  for (const r of svg.querySelectorAll(selector)) r.setAttribute("filter", `url(#${id})`);
}

/** The pigments the charts use (pigments.ts), and how much water they get. */
export const chartPigments = {
  haus: "#3a4fb8", // ultramarine
  json: "#4b5566", // Payne's grey
  cerulean: "#1f8fc4",
  violet: "#6b4bb0",
  sienna: "#c0582a",
} as const;
/** A wash is the pigment with water: this much of it reaches the paper. */
export const WASH_OPACITY = 0.62;
export const JSON_OPACITY = 0.32;

/**
 * Moves each mark's SVG <title> (Plot's `title` channel) into a data-tip attribute,
 * for the charts' own tooltip (ChartTips.astro): the browser's title tooltip comes
 * late, looks tiny and never shows on touch screens.
 */
export function tips(svg: Element) {
  for (const t of [...svg.querySelectorAll("title")]) {
    const owner = t.parentElement;
    if (owner === null || owner === svg) continue;
    owner.setAttribute("data-tip", t.textContent ?? "");
    owner.setAttribute("tabindex", "0");
    t.remove();
  }
}
