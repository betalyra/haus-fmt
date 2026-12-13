/**
 * haus for CodeMirror: a small tokenizer (the same scopes as the TextMate
 * grammar of the VS Code extension, editors/vscode/syntaxes) and the page's
 * code colours (code.ts). One tokenizer for data and schemas: the schema
 * words only change the mode, and data never contains them as bare words.
 *
 * The rule language (spec/rules.md §3) as the TextMate grammar has it:
 * patterns like regular expressions (literals as regexp, `|`, `?` and `*4`
 * as operators), pattern and character set names as constants, tags as
 * types, examples (`ok Date("2024-02-29")`) as haus data.
 */
import { HighlightStyle, StreamLanguage, syntaxHighlighting, type StringStream, type StreamParser } from "@codemirror/language";
import { tags as t } from "@lezer/highlight";

/**
 * Where the tokenizer is: the schema itself; a type's rule after `by`; a
 * `where` clause; a named pattern's conditions; an example's values; a
 * function; a pattern or character set definition.
 */
type Mode = "schema" | "rule" | "where" | "cond" | "example" | "fn" | "def";

interface State {
  /** Inside a block comment, at this depth. */
  comment: number;
  /** Inside a """ block string. */
  block: boolean;
  mode: Mode;
  /** Before a clause's `:` (its binder), a function's or definition's `=`. */
  head: boolean;
  /** A function or definition whose name has been read. */
  named: boolean;
  /** Inside a pattern: after `is`, or a pattern or chars definition's body. */
  pattern: boolean;
  /** Open captures `{name: …` and groups `(…` of the pattern. */
  caps: number;
  groups: number;
  /** In a capture's range `in a..b`, an expression up to the capture's `}`. */
  range: boolean;
}

const start = (comment = 0): State => ({ comment, block: false, mode: "schema", head: false, named: false, pattern: false, caps: 0, groups: 0, range: false });

// The words of the rule language (spec/rules.md §3.1) and `import`: none of them is a pattern's name.
const WORDS = new Set(["type", "fn", "pattern", "chars", "where", "is", "otherwise", "in", "by", "ok", "bad", "tag", "if", "then", "else", "and", "or", "not", "div", "mod", "has", "len", "import"]);
const CHARSET = /^(?:digit|upper|lower|alpha|alnum)$/;
/** Not a field: `type: String` and `pattern?: String` are fields. */
const NOT_FIELD = String.raw`\b(?!\s*\??\s*:)`;
/** A top-level definition, which ends whatever came before. */
const TOP = new RegExp(String.raw`^(?:type|fn|pattern|chars|import)${NOT_FIELD}`);
/** `@deprecated(…)`, not a module `@org/name`. */
const ATTRIBUTE = /^@[a-z_][A-Za-z0-9_]*(?![\w.-]*\/)/;
const CLAUSE = new RegExp(String.raw`^(?:where|ok|bad)${NOT_FIELD}`);
const WORD = /^[A-Za-z_][A-Za-z0-9_]*/;
const NAME = /^[a-z_][A-Za-z0-9_]*/;
const STRING = /^"(?:[^"\\]|\\.)*"?/;

/** A condition (spec/rules.md §6). */
function expression(stream: StringStream): string {
  if (stream.match(STRING)) return "string";
  if (stream.match(/^\d[\d_]*/)) return "number";
  if (stream.match(/^(?:if|then|else|otherwise)\b/)) return "controlKeyword";
  if (stream.match(/^(?:and|or|not|div|mod|in|is)\b/)) return "operator";
  if (stream.match(/^(?:len|has)\b/)) return "variableName.function.standard";
  if (stream.match(/^tag\b/)) return "variableName.special";
  if (stream.match(/^[a-z_][A-Za-z0-9_]*(?=\s*\()/)) return "variableName.function";
  if (stream.match(/^[A-Z][A-Za-z0-9_]*/)) return "typeName";
  if (stream.match(NAME)) return "variableName";
  if (stream.match(/^(?:\?\?|==|!=|<=|>=|\.\.|[<>+\-*])/)) return "operator";
  if (stream.match(/^[{}]/)) return "brace";
  if (stream.match(/^[()]/)) return "paren";
  stream.next();
  return "punctuation";
}

/** A pattern (spec/rules.md §5.1); undefined where it ends (a comma, a word, a bracket it didn't open). */
function pattern(stream: StringStream, state: State): string | undefined {
  if (state.range) {
    if (stream.eat("}")) {
      state.range = false;
      state.caps--;
      return "brace";
    }
    return expression(stream);
  }
  if (stream.match(STRING)) return "regexp";
  // A count belongs to its `*`: `*4` is four times, `*2..3`, `*1..`.
  if (stream.match(/^(?:\?|\*(?:\d[\d_]*(?:\.\.(?:\d[\d_]*)?)?)?)/)) return "operator";
  if (stream.match("..") || stream.eat("|")) return "operator";
  if (stream.eat("(")) {
    state.groups++;
    return "paren";
  }
  if (state.groups > 0 && stream.eat(")")) {
    state.groups--;
    return "paren";
  }
  if (stream.match(/^\{(?=\s*[a-z_][A-Za-z0-9_]*\s*:)/)) {
    state.caps++;
    return "brace";
  }
  if (state.caps > 0) {
    if (stream.eat("}")) {
      state.caps--;
      return "brace";
    }
    if (stream.match(/^in\b/)) {
      state.range = true;
      return "operator";
    }
    if (stream.match(/^[a-z_][A-Za-z0-9_]*(?=\s*:)/)) return "variableName.definition";
    if (stream.eat(":")) return "punctuation";
  }
  const word = stream.match(NAME, false) as RegExpMatchArray | null;
  if (word && !WORDS.has(word[0]) && stream.match(WORD)) return CHARSET.test(word[0]) ? "variableName.constant.standard" : "variableName.constant";
  state.pattern = false;
  state.caps = 0;
  state.groups = 0;
  return undefined;
}

/** A haus value: data files, and the examples of a rule. */
function data(stream: StringStream): string {
  if (stream.match(/^x"[0-9a-fA-F\s]*"/)) return "string";
  if (stream.match(STRING)) return "string";
  if (stream.match(/^-?(?:0x[0-9a-fA-F_]+|0b[01_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?)/)) return "number";
  if (stream.match(/^[A-Z][A-Za-z0-9_]*/)) return "typeName";
  if (stream.match(/^[a-z_][A-Za-z0-9_]*(?=\s*\??\s*:)/)) return "propertyName";
  if (stream.match(NAME)) return "variableName";
  stream.next();
  return "punctuation";
}

/** Types, imports and the words that start the other modes. */
function schema(stream: StringStream, state: State): string {
  if (stream.match(ATTRIBUTE)) return "attributeName";
  if (stream.match(new RegExp(String.raw`^by${NOT_FIELD}`))) {
    state.mode = "rule";
    return "keyword";
  }
  const def = stream.match(new RegExp(String.raw`^(?:fn|pattern|chars)${NOT_FIELD}`)) as RegExpMatchArray | null;
  if (def) {
    Object.assign(state, { mode: def[0] === "fn" ? "fn" : "def", head: true, named: false });
    return "keyword";
  }
  if (stream.match(new RegExp(String.raw`^(?:type|import|closed)${NOT_FIELD}`))) return "keyword";
  if (stream.match(/^std\/[a-z]+|^@[\w.-]+\/[\w.-]+|^\.\.?\/[\w./-]+/)) return "namespace";
  return data(stream);
}

/** A `where` clause (`head` before its binder's `:`) or a named pattern's conditions. */
function condition(stream: StringStream, state: State): string {
  if (state.head) {
    if (stream.match(/^tag\b/)) return "variableName.special";
    if (stream.match(/^_(?![A-Za-z0-9_])/)) return "variableName.special";
    if (stream.match(/^is\b/)) {
      Object.assign(state, { head: false, pattern: true });
      return "operator";
    }
    if (stream.match(/^[A-Z][A-Za-z0-9_]*/)) return "typeName";
    if (stream.match(NAME)) return "variableName.definition";
    if (stream.eat(":")) {
      state.head = false;
      return "punctuation";
    }
  }
  if (stream.match(/^is\b/)) {
    state.pattern = true;
    return "operator";
  }
  return expression(stream);
}

const parser: StreamParser<State> = {
  name: "haus",
  startState: () => start(),
  token(stream, state) {
    if (state.comment > 0) {
      while (!stream.eol()) {
        if (stream.match("/*")) state.comment++;
        else if (stream.match("*/")) {
          if (--state.comment === 0) break;
        } else stream.next();
      }
      return "comment";
    }
    if (state.block) {
      if (stream.skipTo('"""')) {
        stream.match('"""');
        state.block = false;
      } else stream.skipToEnd();
      return "string";
    }
    if (stream.eatSpace()) return null;
    if (stream.match("//")) {
      stream.skipToEnd();
      return "comment";
    }
    if (stream.match("/*")) {
      state.comment = 1;
      return "comment";
    }
    // Block strings are data's; in the rule language `"""a"` is `""` and `"a"`.
    if ((state.mode === "schema" || state.mode === "example") && stream.match('"""')) {
      state.block = true;
      return "string";
    }
    if (state.mode !== "schema" && (stream.match(TOP, false) || stream.match(ATTRIBUTE, false))) Object.assign(state, start());
    if (state.mode === "rule" || state.mode === "where" || state.mode === "example") {
      const clause = stream.match(CLAUSE) as RegExpMatchArray | null;
      if (clause) {
        Object.assign(state, start(), clause[0] === "where" ? { mode: "where", head: true } : { mode: "example" });
        return clause[0] === "where" ? "controlKeyword" : "keyword";
      }
    }
    if (state.pattern) {
      const style = pattern(stream, state);
      if (style !== undefined) return style;
    }
    switch (state.mode) {
      case "schema":
        return schema(stream, state);
      case "rule":
        return stream.match(STRING) ? "string" : expression(stream);
      case "example":
        return data(stream);
      case "where":
      case "cond":
        return condition(stream, state);
      case "fn":
        if (state.head) {
          if (!state.named && stream.match(NAME)) {
            state.named = true;
            return "variableName.function.definition";
          }
          if (stream.match(NAME)) return "variableName.definition";
          if (stream.eat("=")) {
            state.head = false;
            return "punctuation";
          }
        }
        return expression(stream);
      case "def":
        if (state.head) {
          if (!state.named && stream.match(NAME)) {
            state.named = true;
            return "variableName.constant.definition";
          }
          if (stream.eat("=")) {
            Object.assign(state, { head: false, pattern: true });
            return "punctuation";
          }
        }
        if (stream.match(/^where\b/)) {
          state.mode = "cond";
          return "controlKeyword";
        }
        return expression(stream);
    }
  },
  blankLine() {},
  languageData: { commentTokens: { line: "//", block: { open: "/*", close: "*/" } } },
};

export const haus = StreamLanguage.define(parser);

// The colours of the page's code cards (src/lib/code.ts).
const style = HighlightStyle.define([
  { tag: t.comment, color: "#7a726a", fontStyle: "italic" },
  { tag: [t.string, t.regexp], color: "#3c6a1e" },
  { tag: t.number, color: "#9a4019" },
  { tag: t.keyword, color: "#2d3f9c" },
  { tag: t.typeName, color: "#ab2a5d" },
  { tag: t.propertyName, color: "#26231f" },
  { tag: [t.variableName, t.namespace, t.attributeName], color: "#26231f" },
  { tag: [t.punctuation, t.operator], color: "#57514a" },
  // TypeScript and JSON in the output panel
  { tag: [t.definitionKeyword, t.modifier, t.controlKeyword, t.moduleKeyword, t.operatorKeyword], color: "#2d3f9c" },
  { tag: [t.bool, t.null], color: "#9a4019" },
  { tag: [t.definition(t.typeName), t.className], color: "#ab2a5d" },
]);

export const highlighting = syntaxHighlighting(style);
