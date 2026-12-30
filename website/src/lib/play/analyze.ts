/**
 * Everything the playground shows, computed from the two texts with the same
 * functions the parsers and the VS Code extension use.
 */
import {
  checkData,
  compileSchemaFile,
  contextOf,
  format,
  HausSyntaxError,
  inferSchema,
  MAX_ERRORS,
  MAX_HINTS,
  parseDocument,
  parseOptionsOf,
  parseSchemaFile,
  schemaDeclarations,
  Sources,
  toPlain,
  type CheckIssue,
  type HoverContext,
  type ParseSchemaOptions,
  type SchemaFile,
  type Value,
} from "../../../../typescript/packages/haus/src/index.ts";
import { plainDeclarations } from "../../../../typescript/packages/haus/src/plain.ts";
import * as h from "../../../../typescript/packages/haus/src/schema.ts";
import { prettyDeclarations } from "./pretty";
import type { CodeInput } from "./in-code";

export interface Problem {
  readonly from: number;
  readonly to: number;
  readonly severity: "error" | "info";
  readonly message: string;
}

export interface Analysis {
  readonly dataProblems: Problem[];
  readonly schemaProblems: Problem[];
  /** For hovers and completion; absent while the data doesn't parse. */
  readonly hover?: HoverContext;
  /** What "In your code" shows, for each target and way of getting the data; absent while the data doesn't parse. */
  readonly code?: CodeInput;
  readonly schema?: { readonly file: SchemaFile; readonly type: string };
  readonly outputs: {
    /** The inferred schema, or, where no schema type fits the data, a comment saying where. */
    readonly inferred: string;
    /** Only where no schema type fits: the schema with `Any` at those positions ("Allow Any"). */
    readonly inferredWithAny?: string;
    readonly typescript: string;
    /** The JSON that haus writes (spec §16.3), and what it follows: the schema, or the one inferred from the data. */
    readonly json: string;
    readonly jsonCaption: string;
    readonly formatted: string;
  };
  /** One line on what happened: `3 values, checked against Root: 1 error`. */
  readonly summary: string;
}

export const syntaxProblem = (e: HausSyntaxError, text: string): Problem => ({
  from: Math.min(e.offset, text.length),
  to: Math.min(e.offset + 1, text.length),
  severity: "error",
  message: e.reason,
});

/** The type that describes the whole data file: Root, else the schema's last type without parameters. */
const rootType = (file: SchemaFile) =>
  file.definition("Root")?.name ?? [...file.definitions].reverse().find((d) => d.params.length === 0)?.name;

const API_JSON = "The JSON for programs without haus. Decimals and big numbers are strings, so nothing gets rounded.";

/**
 * The JSON that haus writes for others (spec §16.3): by the schema; without one (`undefined`), by the schema inferred from
 * the data; for data that doesn't fit its schema (`null`) there is none. A stream is JSON Lines.
 */
const asJson = (values: readonly Value[], schemaText: string | undefined | null): { json: string; jsonCaption: string } => {
  if (schemaText === null) return { json: "// the data doesn't fit the schema: fix the errors to see this", jsonCaption: API_JSON };
  if (values.length === 0) return { json: "", jsonCaption: API_JSON };
  let text = schemaText;
  if (text === undefined) {
    const guess = inferSchema(values);
    if (guess._tag === "Failure") return { json: "// no schema fits this data as it is (Infer a schema says where), so there is no JSON for it", jsonCaption: API_JSON };
    text = guess.success;
  }
  const json = orReason(() => {
    const options = schemaOptions(text);
    const { schemas, streams } = compileSchemaFile(text, options);
    const name = rootType(parseSchemaFile(text, options))!;
    const root = schemas[name]!;
    const written = values.map((v) => h.toJson(root, h.decode(root, v), { revealSecrets: true }));
    // Laid out for reading: numbers that JSON could round are strings already.
    return streams.has(name) ? written.join("\n") : JSON.stringify(JSON.parse(written[0]!), undefined, 2);
  });
  return { json, jsonCaption: schemaText === undefined ? `${API_JSON} It follows the types inferred from your data; your own schema decides.` : API_JSON };
};

/** The inferred schema; where no schema type fits, the places as a comment, and the schema with `Any` there. */
const inferred = (values: Value[]): { inferred: string; inferredWithAny?: string } => {
  const strict = inferSchema(values);
  if (strict._tag === "Success") return { inferred: strict.success };
  const withAny = inferSchema(values, { allowAny: true });
  return {
    inferred: [
      "// No schema fits this data as it is:",
      "//",
      ...strict.failure.problems.map((p) => `//   ${p.path}: ${p.message}`),
      ...(strict.failure.more > 0 ? [`//   …and ${strict.failure.more} more not shown`] : []),
      "//",
      "// Change the data, or turn on Allow Any for a schema with Any at these places.",
      "",
    ].join("\n"),
    ...(withAny._tag === "Success" ? { inferredWithAny: withAny.success } : {}),
  };
};

/** An output, or why there is none: deeply nested data can be longer, indented, than a JavaScript string can be. */
const orReason = (output: () => string): string => {
  try {
    return output();
  } catch (e) {
    return `// ${(e as Error).message}`;
  }
};

const plural = (n: number, word: string) => `${n} ${word}${n === 1 ? "" : "s"}`;

/**
 * How to parse the schema editor's text: as the entry file of a compile, so its imports resolve as in
 * a program, the standard modules (std/time, std/uuid) and the official packages (@haus-fmt/money,
 * @haus-fmt/geo, @haus-fmt/net) built in. The schema still writes its `import`; there is just nothing to set up.
 */
export function schemaOptions(schemaText: string): ParseSchemaOptions {
  const sources = Sources.make("data.schema.haus", { "data.schema.haus": schemaText });
  // A text a compile refuses (over 1 MiB) is parsed alone, and reports its own errors.
  return sources._tag === "Success" ? parseOptionsOf(sources.success).options : {};
}

export function analyze(data: string, schemaText: string): Analysis {
  const schemaProblems: Problem[] = [];
  let schema: Analysis["schema"];
  const options = schemaOptions(schemaText);
  if (schemaText.trim()) {
    try {
      const file = parseSchemaFile(schemaText, options);
      const type = rootType(file);
      if (type) schema = { file, type };
      else schemaProblems.push({ from: 0, to: 0, severity: "error", message: "the schema needs a type without parameters to describe the data (type Root = …)" });
    } catch (e) {
      if (!(e instanceof HausSyntaxError)) throw e;
      schemaProblems.push(syntaxProblem(e, schemaText));
    }
  }

  let values: Value[];
  let comments: [number, number][];
  try {
    ({ values, comments } = parseDocument(data));
  } catch (e) {
    if (!(e instanceof HausSyntaxError)) throw e;
    const empty = "// fix the error to see this";
    return {
      dataProblems: [syntaxProblem(e, data)],
      schemaProblems,
      ...(schema ? { schema } : {}),
      outputs: { inferred: empty, typescript: empty, json: empty, jsonCaption: "", formatted: empty },
      summary: `Syntax error at ${e.line}:${e.column}`,
    };
  }

  const issues: CheckIssue[] = schema ? checkData(schema.file, schema.type, values) : [];
  const dataProblems = issues.map((i): Problem => ({
    from: Math.min(i.start, data.length),
    to: Math.min(i.end, data.length),
    severity: i.severity === "error" ? "error" : "info",
    message: i.message,
  }));
  const errors = issues.filter((i) => i.severity === "error").length;
  // A check reports at most MAX_ERRORS errors and MAX_HINTS hints (spec §14): the summary says when it stopped.
  const hints = issues.length - errors;
  const capped = [errors >= MAX_ERRORS ? `stopped after ${MAX_ERRORS} errors` : "", hints >= MAX_HINTS ? `more than ${MAX_HINTS} hints, the first shown` : ""].filter((s) => s !== "");

  // What a program gets: decoded with the schema when the data fits it, else the plain view.
  let program: unknown;
  try {
    const plain = toPlain(values);
    program = values.length === 1 ? plain[0] : plain;
  } catch (e) {
    program = `${(e as Error).message}`;
  }
  let fits = false;
  if (schema && errors === 0) {
    try {
      const { schemas, streams } = compileSchemaFile(schemaText, options);
      const root = schemas[schema.type]!;
      const decoded = values.map((v) => h.decode(root, v));
      program = streams.has(schema.type) ? decoded : decoded[0];
      fits = true;
    } catch {
      // keep the plain view
    }
  }

  const first = issues.find((i) => i.severity === "error");
  const at = (offset: number) => {
    const lines = data.slice(0, offset).split("\n");
    return `${lines.length}:${lines.at(-1)!.length + 1}`;
  };
  const code: CodeInput = { values, data, program, ...(schema ? { schema } : {}), fits, ...(first ? { error: `${first.message} (at ${at(first.start)})` } : {}) };
  const what = values.length === 1 ? "1 value" : `${values.length} values (a stream)`;
  const checked = schema ? `, checked against ${schema.type}: ${errors === 0 ? "no errors" : plural(errors, "error")}${capped.length > 0 ? ` (${capped.join("; ")})` : ""}` : "";
  return {
    dataProblems,
    schemaProblems,
    hover: contextOf(values, schema),
    code,
    ...(schema ? { schema } : {}),
    outputs: {
      ...inferred(values),
      // With a schema, two modules, as @haus-fmt/import generates them: the data file typed by
      // the schema's root type, and the schema file with its types and schemas.
      typescript: schema
        ? [
            "// data.haus",
            `import type { ${schema.type} } from "./data.schema.haus";`,
            "",
            `declare const data: ${schema.file.definition(schema.type)?.template.stream ? `ReadonlyArray<${schema.type}>` : schema.type};`,
            "",
            "export default data;",
            "",
            "",
            "// data.schema.haus",
            prettyDeclarations(schemaDeclarations(schema.file)),
          ].join("\n")
        : `// data.haus\n${prettyDeclarations(plainDeclarations(data, "data.haus"))}`,
      ...asJson(values, schema === undefined ? undefined : fits ? schemaText : null),
      formatted: orReason(() => format(values, { source: data, comments })),
    },
    summary: `${what}${checked}`,
  };
}
