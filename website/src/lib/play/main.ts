/**
 * The playground: a data file and an optional schema, analysed as you type.
 * Everything runs in the browser; a shared link carries both texts in its
 * fragment (after #), which browsers never send to a server.
 */
import type { CompletionContext, CompletionResult } from "@codemirror/autocomplete";
import type { EditorView } from "@codemirror/view";
import { completeAt, hoverAt, hoverText } from "../../../../typescript/packages/haus/src/index.ts";
import { analyze, schemaOptions, type Analysis } from "./analyze";
import { prettyDeclarations } from "./pretty";
import { inYourCode, type How } from "./in-code";
import { createEditor, lintAgain, setLanguage, setText } from "./editor";
import { presetGroups, presets } from "./presets";
import { copyLink, decodeState, encodeState } from "../share";
import { analysisBudget, BUDGET_MS } from "./budget";

/** Nothing to show: no analysis yet, or data whose analysis is too slow for the page. */
const nothing = (output: string, summary: string): Analysis => ({
  dataProblems: [],
  schemaProblems: [],
  outputs: { inferred: output, typescript: output, json: output, jsonCaption: "", formatted: output },
  summary,
});

/** The data alone, analysed in time without the schema, and the schema's problem: with it, the analysis was stopped. */
function schemaTooSlow(data: string): Analysis {
  const a = analyze(data, "");
  const message = `this schema takes too long to load or check (more than ${BUDGET_MS / 1000} s): the data is shown without it`;
  return { ...a, schemaProblems: [{ from: 0, to: 0, severity: "error", message }], summary: `${a.summary}; ${message}` };
}

/** The data alone takes too long: it is shown in its editor only. */
function dataTooSlow(): Analysis {
  const message = `this data takes too long to analyse (more than ${BUDGET_MS / 1000} s)`;
  return { ...nothing(`// ${message}`, message), dataProblems: [{ from: 0, to: 0, severity: "error", message }] };
}

/** The output tabs; "code" shows the outputs of the chosen target. */
type Output = "code" | "json" | "inferred" | "formatted";
type Target = "plain" | "effect";

/** The Effect target's declarations of a schema, loaded with Effect only when asked for. */
async function effectDeclarations(schemaText: string): Promise<string> {
  const [{ parseSchemaFile }, Haus] = await Promise.all([
    import("../../../../typescript/packages/haus/src/index.ts"),
    import("../../../../typescript/packages/effect/src/index.ts"),
  ]);
  return Haus.schemaDeclarations(parseSchemaFile(schemaText, schemaOptions(schemaText)) as never);
}

const $ = <E extends HTMLElement>(sel: string) => document.querySelector<E>(sel)!;

// ── sharing ──────────────────────────────────────────────────

const encode = (data: string, schema: string, off: boolean) => encodeState({ d: data, s: schema, ...(off ? { x: 1 } : {}) });

async function decode(hash: string): Promise<{ data: string; schema: string; off: boolean } | undefined> {
  const state = (await decodeState(hash)) as { d?: unknown; s?: unknown; x?: unknown } | undefined;
  return typeof state?.d === "string" && typeof state.s === "string" ? { data: state.d, schema: state.s, off: state.x === 1 } : undefined;
}

// ── the page ─────────────────────────────────────────────────

async function start() {
  const shared = location.hash.length > 1 ? await decode(location.hash.slice(1)) : undefined;
  const first = shared ?? presets[0]!;

  const use = $<HTMLInputElement>("#play-use");
  use.checked = !shared?.off;
  /** The schema text, if it is switched on. */
  const schemaIn = (text: string) => (use.checked ? text : "");
  // Each pair of texts is analysed in a worker first, within a time budget (budget.ts): a shared link's
  // schema that takes too long to load is stopped there, and the page shows the data without it. Its data
  // too: only a preset's is analysed here before the worker has.
  const budget = analysisBudget();
  let analysis: Analysis = shared ? nothing("", "Analysing…") : analyze(first.data, "");
  let updates = 0;
  /** The analysis of the two texts, in the page once the worker finished it in time; undefined when newer texts came. */
  const analysed = async (dataText: string, schemaText: string): Promise<Analysis | undefined> => {
    const turn = ++updates;
    const verdict = await budget.check(dataText, schemaText);
    if (verdict === "stale" || turn !== updates) return undefined;
    if (verdict === "ok") return analyze(dataText, schemaText);
    if (!schemaText.trim()) return dataTooSlow();
    // The schema or the data: the data alone, within the budget too.
    const alone = await budget.check(dataText, "");
    if (alone === "stale" || turn !== updates) return undefined;
    return alone === "ok" ? schemaTooSlow(dataText) : dataTooSlow();
  };
  let output: Output = "code";
  const allowAny = $<HTMLInputElement>("#play-allow-any");
  /** The inferred schema "Use as schema" copies: none where no schema type fits, unless Any is allowed. */
  const inferredSchema = (): string | undefined =>
    analysis.outputs.inferredWithAny === undefined ? (analysis.code ? analysis.outputs.inferred : undefined)
    : allowAny.checked ? analysis.outputs.inferredWithAny
    : undefined;
  let target: Target = "plain";
  let how: How = "file";
  /** Whether "In your code" shows the generated declarations instead. */
  let declarations = false;

  const out = createEditor({ parent: $("#play-output"), doc: "", readOnly: true });

  const complete = (ctx: CompletionContext): CompletionResult | null => {
    const schema = analysis.schema;
    if (!schema) return null;
    const word = ctx.matchBefore(/[A-Za-z0-9_]*/);
    if (!word || (word.from === word.to && !ctx.explicit)) return null;
    const items = completeAt(schema.file, schema.type, ctx.state.doc.toString(), ctx.pos);
    if (items.length === 0) return null;
    return {
      from: word.from,
      options: items.map((c) => ({
        label: c.label,
        detail: c.detail,
        type: c.kind === "field" ? "property" : "enum",
        // The snippet as plain text: its escapes undone, its placeholders' texts kept, its tab stops left out.
        apply: c.insertText.replace(/\\([\\$}])|\$\{\d+:([^}]*)\}|\$\d+/g, "$1$2"),
        boost: -Number(c.sortText.replace(/\D/g, "") || 0),
      })),
    };
  };

  const data: EditorView = createEditor({
    parent: $("#play-data"),
    doc: first.data,
    placeholder: "Write haus here…",
    onChange: () => void update(),
    diagnostics: () => analysis.dataProblems.map((p) => ({ ...p })),
    hover: (pos) => {
      if (!analysis.hover) return undefined;
      const info = hoverAt(analysis.hover, pos, { width: 60 });
      return info && { from: info.start, to: info.end, text: hoverText(info) };
    },
    complete,
  });
  const schema: EditorView = createEditor({
    parent: $("#play-schema"),
    doc: first.schema,
    placeholder: "Optional: a schema to check the data against, e.g.\n\ntype Root = { name: String }",
    onChange: () => void update(),
    diagnostics: () => analysis.schemaProblems.map((p) => ({ ...p })),
  });

  /** The text of the declarations view; the Effect one arrives later (it loads Effect). */
  let shown = 0;
  const declarationsText = async (): Promise<string> => {
    const schemaText = schemaIn(schema.state.doc.toString());
    if (target === "plain" || !analysis.schema) return analysis.outputs.typescript;
    try {
      return `// data.haus\nimport type { ${analysis.schema.type} } from "./data.schema.haus";\n\ndeclare const data: ${analysis.schema.type};\nexport default data;\n\n\n// data.schema.haus\n${prettyDeclarations(await effectDeclarations(schemaText))}`;
    } catch (e) {
      return `// ${(e as Error).message}`;
    }
  };

  const show = () => {
    const code = output === "code";
    setLanguage(out, code || output === "json" ? (code ? "typescript" : "json") : "haus");
    const turn = ++shown;
    if (code && declarations) {
      if (target === "plain" || !analysis.schema) setText(out, analysis.outputs.typescript);
      else void declarationsText().then((text) => turn === shown && setText(out, text));
    } else if (code) setText(out, analysis.code ? inYourCode(analysis.code, target, how) : analysis.outputs.typescript);
    else setText(out, output === "inferred" ? inferredSchema() ?? analysis.outputs.inferred : analysis.outputs[output]);
    // Where no schema type fits the data, "Use as schema" waits for Allow Any.
    const fits = analysis.outputs.inferredWithAny === undefined;
    $("#play-allow-any-switch").hidden = output !== "inferred" || fits;
    $("#play-use-schema").hidden = output !== "inferred" || inferredSchema() === undefined;
    $("#play-code-options").hidden = !code;
    const toggle = $<HTMLButtonElement>("#play-declarations");
    toggle.hidden = !code;
    toggle.setAttribute("aria-pressed", String(declarations));
    toggle.textContent = declarations ? "Show fields and values" : "Show the generated declarations";
    document.querySelectorAll<HTMLButtonElement>("[data-target]").forEach((b) => b.setAttribute("aria-checked", String(b.dataset.target === target)));
    document.querySelectorAll<HTMLButtonElement>("[data-how]").forEach((b) => b.setAttribute("aria-checked", String(b.dataset.how === how)));
    $("#play-summary").textContent = analysis.summary;
    $("#play-summary").dataset.state = analysis.dataProblems.some((p) => p.severity === "error") || analysis.schemaProblems.length ? "error" : "ok";
    document.querySelectorAll<HTMLButtonElement>("[data-output]").forEach((b) => {
      b.setAttribute("aria-selected", String(b.dataset.output === output));
      if (b.dataset.output === output) $("#play-caption").textContent = output === "json" ? analysis.outputs.jsonCaption : b.dataset.caption ?? "";
    });
    if (code) {
      $("#play-caption").textContent = how === "file"
        ? "A .haus file your code imports: typed, no parsing code to write."
        : "haus your program receives: a schema checks it and gives it a type.";
    }
  };

  let saving = 0;
  /** Analyse the texts again and show it; `save` writes them into the link (not at the start). */
  const update = async (save = true) => {
    $("#play-schema").toggleAttribute("data-off", !use.checked);
    const next = await analysed(data.state.doc.toString(), schemaIn(schema.state.doc.toString()));
    if (next === undefined) return;
    analysis = next;
    show();
    // Both editors' problems depend on both texts: lint again once this update is done.
    requestAnimationFrame(() => {
      lintAgain(data);
      lintAgain(schema);
    });
    if (!save) return;
    clearTimeout(saving);
    saving = window.setTimeout(async () => {
      history.replaceState(null, "", `#${await encode(data.state.doc.toString(), schema.state.doc.toString(), !use.checked)}`);
    }, 400);
  };

  use.addEventListener("change", () => void update());

  const load = (p: { data: string; schema: string }) => {
    use.checked = true;
    data.dispatch({ changes: { from: 0, to: data.state.doc.length, insert: p.data } });
    schema.dispatch({ changes: { from: 0, to: schema.state.doc.length, insert: p.schema } });
  };

  // Presets
  const select = $<HTMLSelectElement>("#play-preset");
  for (const { label, presets: group } of presetGroups) {
    const options = document.createElement("optgroup");
    options.label = label;
    options.append(...group.map((p) => new Option(p.name, String(presets.indexOf(p)))));
    select.add(options);
  }
  select.value = shared ? "" : "0";
  select.addEventListener("change", () => {
    const p = presets[Number(select.value)];
    if (p) load(p);
  });

  // Output tabs
  document.querySelectorAll<HTMLButtonElement>("[data-output]").forEach((b) =>
    b.addEventListener("click", () => {
      output = b.dataset.output as Output;
      show();
    }));

  allowAny.addEventListener("change", () => show());

  $("#play-use-schema").addEventListener("click", () => {
    const inferred = inferredSchema();
    if (inferred === undefined) return;
    schema.dispatch({ changes: { from: 0, to: schema.state.doc.length, insert: inferred } });
    output = "code";
    show();
  });

  // Target of "In your code", and its declarations
  document.querySelectorAll<HTMLButtonElement>("[data-target]").forEach((b) =>
    b.addEventListener("click", () => {
      target = b.dataset.target as Target;
      show();
    }));
  document.querySelectorAll<HTMLButtonElement>("[data-how]").forEach((b) =>
    b.addEventListener("click", () => {
      how = b.dataset.how as How;
      show();
    }));
  $("#play-declarations").addEventListener("click", () => {
    declarations = !declarations;
    show();
  });

  // Share: the URL already holds both texts; copy it.
  const share = $<HTMLButtonElement>("#play-share");
  share.addEventListener("click", async () => {
    history.replaceState(null, "", `#${await encode(data.state.doc.toString(), schema.state.doc.toString(), !use.checked)}`);
    await copyLink(share);
  });

  $("#play-schema").toggleAttribute("data-off", !use.checked);
  // A preset's data at once, without the schema; then both, once the worker found they load in time.
  show();
  void update(false);
}

start();
