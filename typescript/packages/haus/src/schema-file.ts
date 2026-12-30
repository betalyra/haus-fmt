/**
 * Schema files (`.schema.haus`): parse, resolve and check them.
 *
 *   import std/time (Instant)            built in (spec §13.2)
 *   import std/uuid (Uuid)               built in, a schema with its rule (spec §13.2)
 *   import @haus-fmt/money (Money)       a schema package, found by a ModuleResolver
 *   import ./common (Address)            a schema file next to this one
 *   type Comment = < Comment { author: String, at: Instant, replies: Array Comment } >
 *   type Root = Comment
 *
 * The result is a set of resolved types that bindings turn into their own
 * schemas (the Effect adapter builds Effect schemas from it). The checker
 * enforces what keeps checking data linear (spec §9.9, §9.10):
 *
 * - recursion must pass through a record field, array element or variant
 *   payload (`type A = B`, `type B = A` is rejected);
 * - generic types can't grow without bound: no type parameter passes,
 *   inside a bigger type, along a cycle of references back to itself
 *   (`type List a = < Nil | Cons a (List a) >`, not `T (Pair a a)`);
 * - records and variants are open (other fields are ignored, other tags kept
 *   as unknown) unless marked `closed`;
 * - `...Name` copies the cases of a named variant (`< ...UserEvent | Ping >`)
 *   or the fields of a named record (`{ ...Entity, name: String }`). Whether
 *   the result is open or closed is decided by its own `closed` alone.
 *
 * Attributes (`@deprecated("use email")`) before a type, a field or a tag are
 * metadata for tools (spec §14): they are kept on Definition, Field and Case
 * for tools (declarations, `checkData`), and decoding never reads them.
 * Attributes this version doesn't define are accepted, given no meaning, and
 * reported in `SchemaFile.warnings`.
 *
 * A type may end with a rule in the rule language (spec/rules.md), and the
 * file may define character sets, named patterns and functions for its rules:
 *
 *   pattern date = {year: digit*4 in 0..9999} "-" {month: digit*2 in 1..12} …
 *   type Day = closed < Day String > by "RFC 3339" where Day(s): s is date ok Day("2024-02-29") bad Day("2025-02-29")
 *
 * The parser reads them where they stand (rules/syntax.ts); once the files'
 * types are resolved, each file's rules are loaded (rules/compile.ts, the
 * load checks of rules.md §8), and each type with a rule gets its check
 * (`Definition.rule`), which every decoder of the schema runs.
 *
 * Errors are HausSchemaFileError, with the position in the schema file.
 */
import { overBytes, quoteNames, quoteText, SHOWN_PATH, unpairedSurrogate } from "./chars.js"
import { HausSchemaFileError, HausSyntaxError, isValueDecodeError, locate, locator, START, type ErrorCode, type MissingImport, type SchemaErrorDetails } from "./errors.js"
import { LoadCost } from "./load-cost.js"
import { DEFAULT_LIMITS, Parser } from "./parser.js"
import { checkNested, compileRules, PlacedRuleError, stepsOf, textProblem, type Arg, type Item as RuleItem, type RuleCheck, type RuleCost, type Rules, type SingleCase, type TypeItem } from "./rules/compile.js"
import { CLASS_NAMES, DEFINITION_WORDS, definedNames, ruleReader, WORDS, type Definition as RuleDefinition, type Rule } from "./rules/syntax.js"
import * as h from "./schema.js"
import { builder, type Builder } from "./schema-build.js"
import { isBuiltin, MOVED_MODULES, MOVED_PACKAGES, PRELUDE_ARITY, STD_MODULES, STD_SCHEMAS, STD_TYPES, type StdType } from "./schema-names.js"
import { eachNode, resolveTypes, uninhabited, type CaseNode, type Def, type Fail, type FieldNode, type Node, type RecordNode, type Resolved, type Scope, type SpreadNode, type VariantNode } from "./schema-resolve.js"
import { ATTRIBUTES, deprecation, deprecationNote, isDefinedAttribute, type Attribute, type Definition, type Instance, type Payload, type Type } from "./schema-types.js"
import { run, sub, type Task } from "./task.js"
import type { Value } from "./value.js"

export { HausSchemaFileError, quoteText, type MissingImport, type SchemaErrorDetails }
export * from "./schema-names.js"
export * from "./schema-types.js"

/** Words that can't be type parameters: those of the rule language, its built-in character sets (rules.md §3.1), and `open`, kept for later versions (grammar `param`). */
const isReserved = (name: string): boolean => WORDS.has(name) || CLASS_NAMES.has(name) || name === "open"

// ── resolved types ───────────────────────────────────────────

/**
 * Something a tool should point out in a schema file, without failing (spec
 * §14, §16): an attribute this version doesn't define, a use of a deprecated
 * type, or a case that has no schema-based JSON form.
 */
export interface SchemaWarning {
  /**
   * `unknown-attribute`: `@since(…)` and the like; `deprecated`: a reference to a `@deprecated` type;
   * `no-json-form`: a record case with a field named `_tag` or `_args` (spec §16); `spread-drops-rule`: a spread of
   * a type with a rule; `uninhabited-type`: a recursive type that no value ends.
   */
  readonly kind: SchemaWarningKind
  /** Its code (spec §17): the same as `kind`. */
  readonly code: SchemaWarningKind
  readonly message: string
  /** UTF-16 offsets into the schema file, `end` exclusive. */
  readonly offset: number
  readonly end: number
  readonly line: number
  readonly column: number
}

export type SchemaWarningKind = Extract<ErrorCode, "unknown-attribute" | "deprecated" | "no-json-form" | "spread-drops-rule" | "uninhabited-type">

export interface SchemaFile {
  /** The file's own definitions, in source order. */
  readonly definitions: readonly Definition[]
  /** Types imported from std modules. */
  readonly imports: ReadonlyMap<string, StdType>
  /** Types imported from other schema files and packages, by the name they have here. */
  readonly imported: ReadonlyMap<string, Definition>
  /** The file's identity (ParseSchemaOptions.id), if it has one. */
  readonly id: string | undefined
  /** The ids of the types of this file and of every file and package it imports (spec §13.3), for codecs (§13.4). */
  readonly typeIds: ReadonlySet<string>
  /** The definition named `name`, if any. */
  definition(name: string): Definition | undefined
  /** What to point out in this file (not in the files it imports): the first 200, in source order. */
  readonly warnings: readonly SchemaWarning[]
  /** How many there are, those not in `warnings` included. */
  readonly warningCount: number
  /** The warnings of every file of the schema, this one first, then those it imports: at most 200 in all of them together. */
  readonly files: readonly FileWarnings[]
}

/** What to point out in one file of a schema. */
export interface FileWarnings {
  /** The file's identity (spec §13.3): `@haus-fmt/money@1`, `./common`; `./schema` for a schema from text. */
  readonly id: string
  readonly warnings: readonly SchemaWarning[]
  /** How many there are, those not in `warnings` included. */
  readonly warningCount: number
}

// ── lexer ────────────────────────────────────────────────────

type Token =
  | { readonly t: "upper" | "lower" | "attribute"; readonly value: string; readonly pos: number }
  /**
   * A quoted key. One that doesn't read (`"a: Int, b: "" }`, its second '"'
   * running into the line break) carries its error, raised only when the
   * parser takes it: a '"' where a key can't be is a syntax error there, as
   * in Lean, which reads a string only where one may be.
   */
  | { readonly t: "string"; readonly value: string; readonly pos: number; readonly error?: HausSyntaxError }
  | { readonly t: "punct"; readonly value: string; readonly pos: number }
  | { readonly t: "eof"; readonly value: ""; readonly pos: number }

const PUNCT = ["...", "{", "}", "<", ">", "(", ")", "|", ":", "?", ",", "=", "/"]

/** The version an import may name: a major version, without leading zeros (spec §13.3). */
const MAJOR = /^(?:0|[1-9][0-9]*)$/

/** A file path (grammar `path`): `./` or `../`s, then names, `..` only at the start (spec §13.3). */
const PATH = /^(?:\.\/|(?:\.\.\/)+)[A-Za-z0-9_-](?:[A-Za-z0-9_.-]*[A-Za-z0-9_-])?(?:\/[A-Za-z0-9_-](?:[A-Za-z0-9_.-]*[A-Za-z0-9_-])?)*$/

/** `@haus-fmt/money@1.1`, `@01`, `@x`: an import names only a major version (code `import-version`). */
const importVersionError = (fail: Fail, name: string, version: string, pos: number): never => {
  const written = quoteText(`${name}@${version}`)
  const suggested = (major: string | undefined) => quoteText(`${name}@${major}`)
  const digits = /^([0-9]+)(\.|$)/.exec(version)
  const major = digits?.[1]!.replace(/^0+(?=[0-9])/, "")
  if (digits?.[2] === ".") {
    return fail("import-version", `${written}: an import names only the major version (${suggested(major)})`, pos, {
      hint: "An import names only the major version (`@1`); the minimum minor goes in your package manager's dependency range.",
    })
  }
  if (digits) {
    return fail("import-version", `${written}: a major version has no leading zeros (${suggested(major)})`, pos, {
      hint: "Write the major version without leading zeros (`@1`).",
    })
  }
  return fail("import-version", `${written}: expected a major version after '@', like ${suggested("1")}`, pos, {
    hint: "An import names only the major version (`@1`), or none.",
  })
}

class Lexer {
  /** After a byte order mark at the start, as in data files. */
  pos: number
  /** Comments, whitespace and `"…"` strings are those of data files (spec §14), read by the data parser. */
  private readonly data: Parser
  /** Where the third '"' of a `"""` is: a token of its own (next). */
  private quoteAt = -1
  constructor(readonly text: string, readonly fail: Fail) {
    this.pos = text.startsWith("\ufeff") ? 1 : 0
    if (text.startsWith("#haus", this.pos)) {
      fail("version-directive", "this file starts with a #haus version directive: it needs a newer version of haus", this.pos)
    }
    this.data = new Parser(text, START, DEFAULT_LIMITS)
  }

  /** Fails with an error of the data parser (its code), where it is in the schema file. */
  raise(e: HausSyntaxError): never {
    return this.fail(e.code, e.reason, e.offset)
  }

  /** Skip whitespace and comments. */
  skip(): void {
    try {
      this.pos = this.data.triviaEnd(this.pos)
    } catch (e) {
      if (e instanceof HausSyntaxError) this.raise(e)
      throw e
    }
  }

  next(): Token {
    this.skip()
    const s = this.text
    const pos = this.pos
    if (pos >= s.length) return { t: "eof", value: "", pos }
    const ident = /[A-Za-z_][A-Za-z0-9_]*/y
    ident.lastIndex = pos
    const m = ident.exec(s)
    if (m) {
      this.pos += m[0].length
      return { t: /^[A-Z]/.test(m[0]) ? "upper" : "lower", value: m[0], pos }
    }
    // (The module after `import` is read by the parser: SchemaParser.parseModule.)
    // An attribute: @deprecated (its arguments are parsed by the parser).
    if (s[pos] === "@") {
      const attribute = /@([a-z_][A-Za-z0-9_]*)/y
      attribute.lastIndex = pos
      const am = attribute.exec(s)
      if (!am) this.fail("schema-syntax", "expected an attribute name after '@', like @deprecated", pos)
      this.pos += am[0].length
      return { t: "attribute", value: am[1]!, pos }
    }
    if (s[pos] === '"') {
      // `"""` is the string "" and a '"' that no rule takes: the grammar has no block strings.
      if (this.quoteAt === pos) {
        this.pos = pos + 1
        return { t: "punct", value: '"', pos }
      }
      try {
        const { value, end } = this.data.basicStringAt(pos)
        if (end === pos + 2 && s[end] === '"') this.quoteAt = end
        this.pos = end
        return { t: "string", value, pos }
      } catch (e) {
        if (e instanceof HausSyntaxError) return { t: "string", value: "", pos, error: e }
        throw e
      }
    }
    for (const p of PUNCT) {
      if (s.startsWith(p, pos)) {
        this.pos += p.length
        return { t: "punct", value: p, pos }
      }
    }
    return this.fail("schema-syntax", `unexpected character '${quoteText(String.fromCodePoint(s.codePointAt(pos)!))}'`, pos)
  }
}

// ── syntax tree ──────────────────────────────────────────────

/** `@name` or `@name(value, …)`, `end` exclusive. */
interface AttributeNode extends Attribute {
  readonly pos: number
  readonly end: number
}

/** A warning at a span of its file, before it is located (line and column). */
interface RawWarning {
  readonly kind: SchemaWarningKind
  /** Made only for a warning that is kept. */
  readonly message: () => string
  readonly pos: number
  readonly end: number
}

interface TypeDecl {
  readonly name: string
  readonly namePos: number
  readonly params: readonly { readonly name: string; readonly pos: number }[]
  readonly body: Node
  /** The body is a variant written directly, not in parentheses (`type T = closed < … >`): where a rule may stand. */
  readonly direct: boolean
  /** Its rule in the rule language (rules.md §4), if it has one. */
  readonly rule: Rule | undefined
  readonly pos: number
  readonly end: number
  readonly docStart: number
  readonly doc: string
  readonly attributes: readonly Attribute[]
}

/** A schema file as written: its imports, its types, and the definitions of the rule language, each in source order. */
interface ParsedFile {
  readonly imports: ImportDecl[]
  readonly types: TypeDecl[]
  readonly definitions: RuleDefinition[]
}

interface ImportDecl {
  readonly module: string
  readonly names: readonly { readonly name: string; readonly pos: number }[]
  readonly pos: number
  /** Just after the `)`. */
  readonly end: number
}

const MAX_NESTING = 128

class SchemaParser {
  private tok: Token
  private readonly lexer: Lexer
  private depth = 0
  private lastEnd = 0
  /** Every attribute, in source order. */
  readonly attributes: AttributeNode[] = []
  /** Attributes this version doesn't define: a warning each. */
  readonly warnings: RawWarning[] = []
  /** Where the first `closed < >` is written, checked once the whole file is read (spec §14, rules.md §8.1). */
  closedEmpty: number | undefined
  /** The reader of the rule language's parts, made when the file has one. */
  private rules: ReturnType<typeof ruleReader> | undefined

  constructor(readonly text: string, readonly fail: Fail) {
    if (overBytes(text, MAX_SCHEMA_BYTES)) fail("file-too-large", `the schema is larger than ${MAX_SCHEMA_BYTES / 1024 / 1024} MiB`, 0)
    this.lexer = new Lexer(text, fail)
    this.tok = this.lexer.next()
  }

  /** Reads a part of the rule language at the current token with `read`, and goes on after it. */
  private ruleLanguage<T extends { readonly end: number }>(read: (reader: ReturnType<typeof ruleReader>, pos: number) => T): T {
    this.rules ??= ruleReader(this.text, this.fail, definedNames(this.text))
    const r = read(this.rules, this.tok.pos)
    this.lexer.pos = r.end
    this.lastEnd = r.end
    this.tok = this.lexer.next()
    return r
  }

  private advance(): Token {
    const t = this.tok
    if (t.t === "string" && t.error) this.lexer.raise(t.error)
    this.lastEnd = this.lexer.pos
    this.tok = this.lexer.next()
    return t
  }

  /** The current token (a method, so TypeScript doesn't keep narrowing it across advance()). */
  private cur(): Token {
    return this.tok
  }

  private is(value: string): boolean {
    return this.tok.t === "punct" && this.tok.value === value
  }

  private expect(value: string): Token {
    if (!this.is(value)) this.unexpected(`'${value}'`)
    return this.advance()
  }

  private unexpected(what: string, code: ErrorCode = "schema-syntax"): never {
    const t = this.tok
    // A '/' that doesn't start a comment, where whitespace may be: as in data (§14).
    if (t.t === "punct" && t.value === "/") return this.fail("stray-slash", "unexpected '/' (comments are // or /* */)", t.pos)
    // A quoted key that doesn't read is found as its '"'.
    const found = t.t === "eof" ? "end of file" : t.t === "string" && t.error ? `'"'` : `'${quoteText(t.value)}'`
    return this.fail(code, `expected ${what}, found ${found}`, t.pos, { expected: what, found })
  }

  private keyword(): string | undefined {
    const t = this.tok
    return t.t === "lower" && (t.value === "type" || t.value === "import" || t.value === "closed") ? t.value : undefined
  }

  parseFile(): ParsedFile {
    const imports: ImportDecl[] = []
    const types: TypeDecl[] = []
    const definitions: RuleDefinition[] = []
    while (this.tok.t !== "eof") {
      const from = this.lastEnd
      const attributes = this.parseAttributes()
      const kw = this.keyword()
      const t = this.tok
      if (kw === "type") types.push(this.parseType(attributes, from))
      else if (attributes.length > 0) this.unexpected("a type definition after the attribute (attributes go before a type, a field or a tag)")
      else if (kw === "import") {
        if (types.length > 0 || definitions.length > 0) this.fail("schema-syntax", "an import after a definition (the imports come first in a schema file)", t.pos)
        imports.push(this.parseImport())
      }
      else if (t.t === "lower" && DEFINITION_WORDS.has(t.value)) definitions.push(this.ruleLanguage((reader, pos) => reader.definition(pos)).definition)
      else this.unexpected("'type', 'import', 'chars', 'fn' or 'pattern'")
    }
    return { imports, types, definitions }
  }

  /**
   * The attributes before a type, field or tag (spec §14): `@deprecated`,
   * `@deprecated("use email")`, or one this version doesn't define (kept as
   * written, without meaning, with a warning).
   */
  private parseAttributes(): AttributeNode[] {
    const out: AttributeNode[] = []
    while (this.tok.t === "attribute") {
      const attribute = this.parseAttribute()
      this.checkAttribute(attribute, out)
      out.push(attribute)
      this.attributes.push(attribute)
    }
    return out
  }

  /** `@name` or `@name(value, …)`, the current token being the `@name`. */
  private parseAttribute(): AttributeNode {
    const t = this.advance()
    const nameEnd = t.pos + 1 + t.value.length
    let args: readonly Value[] = []
    if (this.is("(")) {
      if (this.tok.pos !== nameEnd) this.fail("attribute-space", `no space is allowed between @${quoteText(t.value)} and '('`, nameEnd)
      args = this.parseAttributeArgs(this.tok.pos)
    }
    return { name: t.value, args, pos: t.pos, end: this.lastEnd }
  }

  /**
   * Spec §14: an attribute this version defines takes the arguments it
   * defines, once per type, field or tag (`before`: the attributes written
   * before it there). Any other attribute is accepted as it is, even twice,
   * with a warning.
   */
  private checkAttribute(a: AttributeNode, before: readonly AttributeNode[]): void {
    if (!isDefinedAttribute(a.name)) {
      const known = ATTRIBUTES.map((name) => `@${name}`).join(", ")
      this.warnings.push({ kind: "unknown-attribute", message: () => `unknown attribute @${quoteText(a.name)}: this version of haus gives it no meaning (it knows ${known})`, pos: a.pos, end: a.end })
      return
    }
    if (before.some((b) => b.name === a.name)) this.fail("attribute-twice", `@${quoteText(a.name)} appears twice here`, a.pos)
    const [first, ...more] = a.args
    if (more.length > 0 || (first !== undefined && first.kind !== "string")) {
      this.fail("attribute-arguments", '@deprecated takes no argument or one string: @deprecated or @deprecated("use email")', a.pos)
    }
    const problem = first?.kind === "string" ? textProblem(first.value) : undefined
    if (problem !== undefined) this.fail("attribute-arguments", `the text of @deprecated ${problem.why}`, a.pos)
  }

  /** `( value, … )` at `open`: haus values, parsed by the data parser (any value, comments between them). */
  private parseAttributeArgs(open: number): Value[] {
    const values: Value[] = []
    const lexer = this.lexer
    const data = new Parser(this.text, START, DEFAULT_LIMITS)
    lexer.pos = open + 1
    for (;;) {
      lexer.skip()
      const c = this.text[lexer.pos]
      if (c === ")") {
        if (values.length === 0) this.fail("attribute-arguments", "an attribute's ( … ) needs at least one value; write the attribute without parentheses", open)
        break
      }
      if (c === undefined) this.fail("unclosed-bracket", "unclosed '(' of an attribute", open)
      try {
        const { value, end } = data.valueAt(lexer.pos)
        values.push(value)
        lexer.pos = end
      } catch (e) {
        if (e instanceof HausSyntaxError) lexer.raise(e)
        throw e
      }
      lexer.skip()
      if (this.text[lexer.pos] === ",") lexer.pos++
      else if (this.text[lexer.pos] !== ")") this.fail("missing-comma", `expected ',' or ')' in the attribute's arguments`, lexer.pos)
    }
    lexer.pos++ // )
    this.lastEnd = lexer.pos
    this.tok = lexer.next()
    return values
  }

  /**
   * The module of an import (grammar `module`), the current token being
   * `import`: `std/` and an identifier, or `@` or `.` and the characters a
   * module may have after it, with no whitespace inside (`std/ time` is not
   * a module). Read from the text, as the lexer doesn't know modules; what
   * it names is checked when the import is loaded. A package module reads
   * `~` too, so that what follows its version's `@` (`@a/b@1~x`) is the
   * version (`import-version`); a file path has none, nor `@` (grammar
   * `path`), so `./a~b` and `./a@1` end before it. A module that starts with
   * `./` or `../` must then be a path: `..` names only at its start, names
   * starting with a letter, digit, `_` or `-`, no empty name, no name with a
   * dot at its end and no `/` at its end (`./a/../b`, `./a/`, `./a//b`, `./.x`, `./` are schema-syntax).
   */
  private parseModule(): string {
    const lexer = this.lexer
    lexer.skip()
    const start = lexer.pos
    const module = /std\/[a-z_][A-Za-z0-9_]*|@[A-Za-z0-9_.\-/@~]+|\.[A-Za-z0-9_.\-/]+/y
    module.lastIndex = start
    const m = module.exec(this.text)
    if (!m) {
      this.tok = lexer.next()
      return this.unexpected("a module like std/time, @org/name or ./file")
    }
    if ((m[0].startsWith("./") || m[0].startsWith("../")) && !PATH.test(m[0])) {
      this.fail(
        "schema-syntax",
        `${quoteText(m[0])} is not a file path: a path is ./ or ../ (only at its start, repeated), then names separated by single slashes, each starting with a letter, digit, _ or - and not ending in a dot`,
        start,
      )
    }
    // `@org/name@V`: an import names only a major version (spec §13.3).
    const at = m[0].startsWith("@") ? m[0].indexOf("@", 1) : -1
    if (at >= 0 && !MAJOR.test(m[0].slice(at + 1))) importVersionError(this.fail, m[0].slice(0, at), m[0].slice(at + 1), start)
    lexer.pos = start + m[0].length
    this.lastEnd = lexer.pos
    this.tok = lexer.next()
    return m[0]
  }

  private parseImport(): ImportDecl {
    // The token after `import` is read by parseModule, not the lexer.
    const pos = this.tok.pos
    const module = this.parseModule()
    this.expect("(")
    const names: { name: string; pos: number }[] = []
    while (!this.is(")")) {
      if (this.cur().t !== "upper") this.unexpected("a type name")
      const t = this.advance()
      names.push({ name: t.value, pos: t.pos })
      if (!this.is(")")) this.expect(",")
    }
    if (names.length === 0) this.unexpected("a type name (an import names at least one type)", "unknown-import")
    this.advance()
    return { module, names, pos, end: this.lastEnd }
  }

  /** A type definition, `from` being where the definition before it ends. */
  private parseType(attributes: readonly AttributeNode[], from: number): TypeDecl {
    const pos = this.advance().pos
    if (this.tok.t !== "upper") this.unexpected("a type name (starting with a capital letter)")
    const { value: name, pos: namePos } = this.advance()
    const params: { name: string; pos: number }[] = []
    // The rule language's words can't be parameters (rules.md §3.1): `type T in = …` stops at `in`.
    while (this.cur().t === "lower" && !this.keyword() && !isReserved(this.cur().value)) {
      if (this.cur().value.startsWith("_")) this.unexpected("a type parameter (starting with a lowercase letter)", "invalid-parameter")
      const t = this.advance()
      params.push({ name: t.value, pos: t.pos })
    }
    this.expect("=")
    const parenthesized = this.is("(")
    const body = this.parseApp()
    const t = this.tok
    const rule = t.t === "lower" && t.value === "by" ? this.ruleLanguage((reader, at) => reader.rule(at)).rule : undefined
    const { start, doc } = docComment(this.text, from, attributes[0]?.pos ?? pos)
    return { name, namePos, params, body, direct: !parenthesized && body.t === "variant", rule, pos, end: this.lastEnd, docStart: start, doc, attributes: attributes.map(attributeOf) }
  }

  private nested<T>(pos: number, f: () => T): T {
    if (++this.depth > MAX_NESTING) this.fail("type-too-deep", `types nested deeper than ${MAX_NESTING} levels`, pos)
    try {
      return f()
    } finally {
      this.depth--
    }
  }

  /** `Name atom*`, or a single atom. */
  private parseApp(): Node {
    if (this.tok.t === "upper") {
      const head = this.advance()
      const args: Node[] = []
      while (this.startsAtom()) args.push(this.parseAtom())
      return args.length === 0 ? { t: "name", name: head.value, pos: head.pos } : { t: "app", head: head.value, args, pos: head.pos }
    }
    return this.parseAtom()
  }

  /** A word of the rule language ends a type: `type T = String by …`, `fn`, `pattern`, `chars` (rules.md §3.1). */
  private startsAtom(): boolean {
    const t = this.tok
    if (t.t === "upper") return true
    if (t.t === "lower") return (this.keyword() === undefined && !isReserved(t.value)) || t.value === "closed"
    return t.t === "punct" && (t.value === "(" || t.value === "{" || t.value === "<")
  }

  private parseAtom(): Node {
    const t = this.tok
    if (t.t === "upper") {
      this.advance()
      return { t: "name", name: t.value, pos: t.pos }
    }
    if (t.t === "lower" && t.value === "closed") {
      this.advance()
      if (this.is("{")) return this.nested(t.pos, () => this.parseRecord(true))
      if (this.is("<")) return this.nested(t.pos, () => this.parseVariant(true))
      return this.unexpected("a record { … } or a variant < … > after 'closed'")
    }
    if (t.t === "lower" && !this.keyword() && !isReserved(t.value)) {
      if (t.value === "_") this.fail("underscore-type", "types are open by default, so there is no _: write < > for any tag, or use a type parameter", t.pos)
      this.advance()
      return { t: "var", name: t.value, pos: t.pos }
    }
    if (this.is("(")) {
      this.advance()
      const inner = this.nested(t.pos, () => this.parseApp())
      this.expect(")")
      return inner
    }
    if (this.is("{")) return this.nested(t.pos, () => this.parseRecord(false))
    if (this.is("<")) return this.nested(t.pos, () => this.parseVariant(false))
    return this.unexpected("a type")
  }

  /** `...Name`, at the `...`: one token, nothing between `...` and the name (spec §14). */
  private parseSpread(at: number): SpreadNode {
    const dots = this.tok.pos
    // Checked before the next token is read, which would skip whitespace and comments.
    if (/[ \t\n\r/]/.test(this.lexer.text[dots + 3] ?? "")) {
      return this.fail("schema-syntax", "expected a type name after '...', with nothing between them: ...Name is one word (...UserEvent)", dots + 3)
    }
    this.advance()
    const t = this.tok
    if (t.t === "lower") {
      return this.fail("row-parameter", `row parameters (...${quoteText(t.value)}) aren't supported; spread a named type instead: ...UserEvent`, t.pos)
    }
    if (t.t !== "upper") this.unexpected("a type name after '...': ...UserEvent")
    this.advance()
    return { name: t.value, at, pos: t.pos }
  }

  private parseRecord(closed: boolean): RecordNode {
    const pos = this.advance().pos
    if (this.is("|")) this.fail("schema-syntax", "{| … |} is gone: write closed { … } for a closed record", this.tok.pos)
    const fields: FieldNode[] = []
    const spreads: SpreadNode[] = []
    while (!this.is("}")) {
      const attributes = this.parseAttributes()
      if (this.is("...")) {
        if (attributes.length > 0) this.fail("attribute-on-spread", "attributes can't be put on a spread: the fields it copies keep their own", attributes[0]!.pos)
        spreads.push(this.parseSpread(fields.length))
      } else {
        const k = this.tok
        if (k.t !== "lower" && k.t !== "string") this.unexpected(attributes.length > 0 ? "a field name after the attribute" : "a field name, ...Name or '}'")
        this.advance()
        const optional = this.is("?")
        if (optional) this.advance()
        this.expect(":")
        const type = this.parseApp()
        fields.push({ key: k.value, optional, type, pos: k.pos, attributes: attributes.map(attributeOf) })
      }
      if (this.is(",")) this.advance()
      else if (!this.is("}")) this.unexpected("',' or '}'")
    }
    this.expect("}")
    return { t: "record", fields, spreads, closed, pos }
  }

  private parseVariant(closed: boolean): VariantNode {
    const pos = this.advance().pos
    const cases: CaseNode[] = []
    const spreads: SpreadNode[] = []
    if (this.is("|")) {
      this.advance()
      if (this.is(">")) this.unexpected("a tag or ...Name after '|'")
    }
    while (!this.is(">")) {
      const attributes = this.parseAttributes()
      if (this.cur().t === "upper") {
        const tag = this.advance()
        const args: Node[] = []
        while (this.startsAtom()) args.push(this.parseAtom())
        cases.push({ tag: tag.value, args, pos: tag.pos, attributes: attributes.map(attributeOf) })
      } else if (this.is("...")) {
        if (attributes.length > 0) this.fail("attribute-on-spread", "attributes can't be put on a spread: the tags it copies keep their own", attributes[0]!.pos)
        spreads.push(this.parseSpread(cases.length))
      } else this.unexpected(attributes.length > 0 ? "a tag after the attribute" : "a tag, ...Name or '>'")
      if (this.is(">")) break
      this.expect("|")
      // The grammar has no '|' after the last alternative: `< Y | >` is an error.
      if (this.is(">")) this.unexpected("a tag or ...Name after '|'")
    }
    this.advance()
    if (closed && cases.length === 0 && spreads.length === 0) this.closedEmpty ??= pos
    return { t: "variant", cases, spreads, closed, pos }
  }
}

/** An attribute without its position. */
const attributeOf = ({ name, args }: AttributeNode): Attribute => ({ name, args })

/** The type names `n` refers to, spreads included, with their positions. */
const namesIn = (n: Node): readonly { readonly name: string; readonly pos: number }[] => {
  const names: { readonly name: string; readonly pos: number }[] = []
  eachNode(n, (x) => {
    if (x.t === "name") names.push({ name: x.name, pos: x.pos })
    else if (x.t === "app") names.push({ name: x.head, pos: x.pos })
    else if (x.t !== "var") for (const sp of x.spreads) names.push(sp)
  })
  return names
}

/**
 * The schema file without its attributes: each one replaced by spaces (line
 * breaks kept), so positions stay the same. Decoding with the result is the
 * same as with the file (spec §15, "Attributes don't matter"). Throws
 * HausSchemaFileError when the file can't be parsed.
 */
export function withoutAttributes(text: string): string {
  const { parser } = parseText(text, failIn(text))
  let out = ""
  let from = 0
  for (const a of parser.attributes) {
    out += text.slice(from, a.pos) + text.slice(a.pos, a.end).replace(/[^\n]/g, " ")
    from = a.end
  }
  return out + text.slice(from)
}

/** A schema file as written, without resolving anything: what an editor needs to fix its imports. */
export interface SchemaOutline {
  readonly imports: readonly {
    readonly module: string
    readonly names: readonly { readonly name: string; readonly pos: number }[]
    readonly pos: number
    readonly end: number
  }[]
  /** Its own types; `start` is where the doc comment or attributes before one start. */
  readonly types: readonly { readonly name: string; readonly start: number }[]
  /** Every type name the definitions use, in order. */
  readonly uses: readonly { readonly name: string; readonly pos: number }[]
}

/** Parse a schema file without resolving it. Throws HausSchemaFileError when the file can't be parsed. */
export function schemaOutline(text: string): SchemaOutline {
  const { imports, types } = parseText(text, failIn(text)).parsed
  return {
    imports,
    types: types.map((t) => ({ name: t.name, start: t.docStart })),
    uses: types.flatMap((t) => namesIn(t.body)),
  }
}

/** The `//` lines directly above `pos` (no blank line in between), after `from`, where the definition before ends. */
function docComment(text: string, from: number, pos: number): { start: number; doc: string } {
  const above = text.slice(from, pos)
  let start = above.lastIndexOf("\n") + 1
  // Something else on the line: the comments above it are not about this definition.
  if (start === 0 && from > 0) return { start: pos, doc: "" }
  const lines: string[] = []
  while (start > 0) {
    const prevStart = above.lastIndexOf("\n", start - 2) + 1
    if (prevStart === 0 && from > 0) break // the end of the line of the definition before
    const line = above.slice(prevStart, start - 1).trim()
    if (!line.startsWith("//")) break
    lines.push(line.replace(/^\/\/ ?/, ""))
    start = prevStart
  }
  return { start: from + start, doc: lines.reverse().join("\n") }
}

// ── imports ──────────────────────────────────────────────────

/** A schema file found for an import. */
export interface ResolvedModule {
  /** Unique for each file (e.g. its absolute path); passed back as `from` for the file's own imports. */
  readonly key: string
  /**
   * The file's identity, the same in every language: `@haus-fmt/money@1` for a
   * package's schema (from its manifest), `<package>/<path>` for other files.
   */
  readonly id: string
  readonly text: string
  /** The package version (semver), checked against an `@major` in the import. */
  readonly version?: string
  /**
   * For a package's schema: the package's name (its manifest's). One schema
   * reaches at most one package per name (spec §13.3); without it, the file
   * is not a package and two files may share nothing but their text.
   */
  readonly package?: string
  /** For a package's schema: its manifest's text. Copies whose manifest and schema are the same, byte for byte, are one package. */
  readonly manifest?: string
  /** Where the file is, for messages (such as its path); default `key`. */
  readonly path?: string
}

/**
 * Finds the schema files that imports name. Resolution happens when the
 * schema is built, never while data is parsed (spec §9.2). Throw an Error
 * with a readable message when a module can't be found (code
 * `import-not-found`), or a ModuleError for another code.
 */
export interface ModuleResolver {
  /** `module` as written (`@haus-fmt/money`, `@haus-fmt/money@1`, `./common`), imported by the file `from` (undefined: the root file without a key). */
  resolve(module: string, from: string | undefined): ResolvedModule
}

/**
 * An error a ModuleResolver throws for a code other than `import-not-found`:
 * `package-path` for a file outside its package (spec §13.3). The message
 * never quotes a file the resolver refused to read.
 */
export class ModuleError extends Error {
  constructor(readonly code: ErrorCode, message: string) {
    super(message)
    this.name = "ModuleError"
  }
}

/** The largest schema, in bytes of UTF-8, a file or a text given in code (spec §13.3). */
export const MAX_SCHEMA_BYTES = 1024 * 1024
/** The most bytes the schema files and manifests of one build have together (spec §13.3). */
export const MAX_BUILD_BYTES = 16 * 1024 * 1024
/** The most entries of the directories one build lists, together, folders of packages left out (spec §13.3). */
export const MAX_BUILD_ENTRIES = 1024 * 1024

/** A build over a limit of all its files together (spec §13.3): it stops, whatever file it was at. */
export class BuildTooLargeError extends ModuleError {
  constructor(over: "bytes" | "entries") {
    super("too-many-files", over === "bytes"
      ? `the files of the build have more than ${MAX_BUILD_BYTES / 1024 / 1024} MiB together`
      : `the directories to look names up in have more than ${MAX_BUILD_ENTRIES} entries together`)
  }
}

export interface ParseSchemaOptions {
  /** Finds imported packages and files. Without one, only std modules can be imported. */
  readonly resolver?: ModuleResolver
  /** The root file's key for the resolver (e.g. its path), so relative imports resolve from it. */
  readonly key?: string
  /**
   * The root file's identity, for the ids of its types (see ResolvedModule.id).
   * Default `./schema`: a schema from text with no file name has the ids
   * `./schema#Root` (spec §13.3, packages.identity.text-schema).
   */
  readonly id?: string
}

// ── loading files ────────────────────────────────────────────

/** Schema files in one schema, the root included (spec §13.3). */
const MAX_FILES = 256

/** Fails with a HausSchemaFileError at an offset of `text`. */
const failIn = (text: string): Fail => (code, reason, pos, details) => {
  const at = locate(text, pos, START)
  throw new HausSchemaFileError(reason, at.offset, at.line, at.column, code, details)
}

/** A definition of a file, with how it is written. */
interface FileDef extends Def {
  readonly decl: TypeDecl
}

/** One schema file: the root, or one it imports (directly or not). */
interface Unit extends Scope {
  /** Its identity (spec §13.3), the first part of its types' ids. */
  readonly id: string
  readonly text: string
  /** Its own definitions, by name: what other files can import. */
  readonly own: Map<string, FileDef>
  readonly scope: Map<string, Def>
  readonly std: Map<string, StdType>
  readonly warnings: readonly RawWarning[]
  /** Its definitions of the rule language (`chars`, `fn`, `pattern`), in source order. */
  readonly definitions: readonly RuleDefinition[]
}

const PACKAGE_NAME = /^@[a-z0-9](?:[a-z0-9._-]*[a-z0-9_-])?\/[a-z0-9](?:[a-z0-9._-]*[a-z0-9_-])?$/

/** A package name (spec §13.3): `@org/name` in lowercase, each part starting with a letter or digit. The length is checked separately. */
export const isPackageName = (name: string): boolean => PACKAGE_NAME.test(name)

const majorOf = (version: string) => /^v?(\d+)/.exec(version)?.[1]

/** The id of a schema from text with no file name, as a file `schema.schema.haus` at the root (spec §13.3, packages.identity.text-schema). */
export const TEXT_SCHEMA_ID = "./schema"

/** A file's text as a string, read to its syntax tree. A string can hold an unpaired surrogate, which has no UTF-8 form (spec §4, §14). */
const parseText = (text: string, fail: Fail): { readonly parser: SchemaParser; readonly parsed: ParsedFile } => {
  const unpaired = unpairedSurrogate(text)
  if (unpaired >= 0) fail("invalid-utf8", "an unpaired surrogate, which has no UTF-8 form", unpaired)
  const parser = new SchemaParser(text, fail)
  return { parser, parsed: parser.parseFile() }
}

/**
 * The files of a schema, each read once, those it imports before it: the root is the last. Imports are followed on
 * an explicit stack (`run`).
 */
function loadFiles(text: string, options: ParseSchemaOptions): readonly Unit[] {
  const units = new Map<string, Unit>()
  const loaded: Unit[] = []
  const loading = new Set<string>()
  const entryId = options.id ?? TEXT_SCHEMA_ID
  /** The file that has each id: two files with one id would give their types the same ids. */
  const ids = new Map<string, string | undefined>()
  /** The package reached for each name: one per name (spec §13.3). */
  const packages = new Map<string, ResolvedModule>()
  /** Identical copies of a loaded package whose imports were resolved too (spec §13.3), by key. */
  const copies = new Set<string>()
  let files = 0

  function* load(text: string, key: string | undefined, id: string, fail: Fail, kind: { readonly root?: true; readonly standard?: true }): Task<Unit> {
    // The standard modules' files are built in, and not among the schema's.
    if (kind.standard === undefined && ++files > MAX_FILES) fail("too-many-files", `more than ${MAX_FILES} schema files are imported`, 0)
    const { parser, parsed } = parseText(text, fail)
    const { imports, types, definitions } = parsed
    // Checked once the whole file is read: its syntax errors come first (rules.md §8.1).
    if (parser.closedEmpty !== undefined) fail("closed-empty-variant", "a closed variant needs at least one tag", parser.closedEmpty)
    const unit: Unit = { root: kind.root === true, standard: kind.standard === true, id, text, fail, own: new Map(), scope: new Map(), std: new Map(), warnings: parser.warnings, definitions }
    if (key !== undefined) units.set(key, unit)
    ids.set(id, key)
    loading.add(key ?? "")
    /** The imported names of `dep`'s own types, into the unit's scope. */
    const importNames = (imp: ImportDecl, dep: Unit): void => {
      for (const n of imp.names) {
        const def = dep.own.get(n.name)
        if (!def) return fail("unknown-import", `${quoteText(imp.module)} has no type ${quoteText(n.name)}${dep.own.size ? ` (it has ${quoteNames([...dep.own.keys()])})` : ""}`, n.pos)
        if (unit.std.has(n.name) || unit.scope.has(n.name)) fail("duplicate-import", `${quoteText(n.name)} is imported twice`, n.pos)
        unit.scope.set(n.name, def)
      }
    }
    for (const imp of imports) {
      if (imp.module in STD_SCHEMAS) {
        importNames(imp, yield* sub(loadStd(imp.module)))
        continue
      }
      if (imp.module.startsWith("std/")) {
        const names = (STD_MODULES as Record<string, readonly StdType[]>)[imp.module]
        if (!names) {
          const moved = MOVED_MODULES[imp.module]
          return fail("unknown-module", moved
            ? `${imp.module} is no longer a standard module; it is the package ${moved}: import ${moved} (${quoteNames(imp.names.map((n) => n.name))})`
            : `unknown standard module ${quoteText(imp.module)} (there are ${Object.keys(STD_TYPES).join(", ")})`, imp.pos)
        }
        for (const n of imp.names) {
          if (!names.includes(n.name as StdType)) fail("unknown-import", `${imp.module} has no type ${quoteText(n.name)} (it has ${names.join(", ")})`, n.pos)
          if (unit.std.has(n.name) || unit.scope.has(n.name)) fail("duplicate-import", `${quoteText(n.name)} is imported twice`, n.pos)
          unit.std.set(n.name, n.name as StdType)
        }
        continue
      }
      if (!/^(@[^/]+\/|\.\.?\/)/.test(imp.module)) fail("unknown-module", `unknown module ${quoteText(imp.module)}: import std/…, a package @org/name or a file ./name`, imp.pos)
      const name = imp.module.replace(/@[0-9]+$/, "")
      if (name.startsWith("@") && !isPackageName(name)) {
        fail("unknown-module", `${quoteText(name)} is not a package name: package names are lowercase, @org/name with a-z, 0-9, - . _, each part starting with a letter or digit`, imp.pos)
      }
      importNames(imp, yield* sub(loadImport(imp, key, fail)))
    }
    for (const decl of types) {
      if (unit.own.has(decl.name)) fail("duplicate-type", `type ${quoteText(decl.name)} is defined twice`, decl.pos)
      if (unit.scope.has(decl.name) || unit.std.has(decl.name)) fail("duplicate-type", `type ${quoteText(decl.name)} is already imported`, decl.pos)
      if (isBuiltin(decl.name) || decl.name in PRELUDE_ARITY) fail("redefine-prelude", `${decl.name} is a prelude type and can't be redefined`, decl.pos)
      const seen = new Set<string>()
      for (const p of decl.params) {
        if (seen.has(p.name)) fail("invalid-parameter", `parameter ${quoteText(p.name)} appears twice`, p.pos)
        seen.add(p.name)
      }
      const params = decl.params.map((p) => p.name)
      const paramAt = new Map(params.map((p, i) => [p, i] as const))
      const definition: Definition = {
        name: decl.name, id: `${id}#${decl.name}`, module: kind.root === true && options.id === undefined ? undefined : id, params,
        doc: decl.doc, source: text.slice(decl.docStart, decl.end).trim(), attributes: decl.attributes, offset: decl.pos,
        ...(decl.rule === undefined ? {} : { examples: decl.rule.examples.filter((x) => x.ok).map((x) => x.text) }),
        template: undefined as unknown as Instance, // set once the types are resolved
      }
      const def: FileDef = { name: decl.name, params, paramAt, body: decl.body, pos: decl.pos, unit, definition, decl }
      unit.own.set(decl.name, def)
      unit.scope.set(decl.name, def)
    }
    loading.delete(key ?? "")
    loaded.push(unit)
    return unit
  }

  /** A standard module that is a schema (`std/uuid`), from its built-in text: loaded once, its id the module's name. */
  const standard = new Map<string, Unit>()
  function* loadStd(module: string): Task<Unit> {
    let unit = standard.get(module)
    if (unit === undefined) standard.set(module, (unit = yield* sub(load(STD_SCHEMAS[module]!, undefined, module, failIn(STD_SCHEMAS[module]!), { standard: true }))))
    return unit
  }

  function* loadImport(imp: ImportDecl, from: string | undefined, fail: Fail): Task<Unit> {
    const resolver = options.resolver
    const name = imp.module.replace(/@[0-9]+$/, "")
    const moved = MOVED_PACKAGES[name]
    // The former package @haus-fmt/uuid is std/uuid now (spec §13.2): an import of it that isn't found says so.
    const notFound = (why: string): never =>
      fail("import-not-found", moved === undefined ? why : `${why}; ${name} is now the standard module ${moved}: import ${moved} (${quoteNames(imp.names.map((n) => n.name))})`, imp.pos,
        moved === undefined ? {} : { hint: `Import ${moved} instead: the former package ${name} is the standard module ${moved} now (§13.2).` })
    if (!resolver) return fail("import-unavailable", `can't import ${quoteText(imp.module)}: no module resolver (only std modules can be imported here)`, imp.pos)
    let r: ResolvedModule
    try {
      r = resolver.resolve(name, from)
    } catch (e) {
      const code = e instanceof ModuleError ? e.code : "import-not-found"
      // The import as written, quoted (cut at 40); a relative import's message then gives its path from the root (spec §13.3).
      const why = `can't import ${quoteText(imp.module)}: ${e instanceof Error ? e.message : String(e)}`
      return code === "import-not-found" ? notFound(why) : fail(code, why, imp.pos)
    }
    const wanted = /^@.+@([0-9]+)$/.exec(imp.module)?.[1]
    if (wanted !== undefined && r.version !== undefined && majorOf(r.version) !== wanted) {
      fail("import-version", `${quoteText(imp.module)} wants major version ${quoteText(wanted)}, but version ${quoteText(r.version)} was found`, imp.pos)
    }
    // Errors inside an imported file are reported at the import, with their place in that file.
    const nested: Fail = (code, reason, pos, details) => {
      const at = locate(r.text, pos, START)
      return fail(code, `${quoteText(imp.module)} (${at.line}:${at.column}): ${reason}`, imp.pos, details?.hint === undefined ? {} : { hint: details.hint })
    }
    // One package per name; byte-identical copies are one package (spec §13.3).
    let key = r.key
    const first = r.package === undefined ? undefined : packages.get(r.package)
    const copy = first !== undefined && first.key !== r.key
    if (copy) {
      if (copies.has(r.key) || (first.manifest === r.manifest && first.text === r.text)) key = first.key
      else {
        const where = (m: ResolvedModule) => `${quoteText(m.version ?? "?")} in ${quoteText(m.path ?? m.key, SHOWN_PATH)}`
        fail("duplicate-package", first.version === r.version
          ? `two copies of ${r.package} ${quoteText(r.version ?? "?")} whose files differ: ${quoteText(first.path ?? first.key, SHOWN_PATH)} and ${quoteText(r.path ?? r.key, SHOWN_PATH)}; one schema reaches one copy of each package`
          : `two versions of ${r.package}: ${where(first)} and ${where(r)}; one schema reaches one version of each package`, imp.pos)
      }
    }
    if (loading.has(key)) fail("import-cycle", `import cycle: ${quoteText(imp.module)} imports this file again`, imp.pos)
    // `order.schema.haus` beside an entry file `order`: one id for two files, so it counts as the entry file (spec §13.3).
    if (r.package === undefined && r.id === entryId) {
      fail("import-cycle", `${quoteText(imp.module)} has the id of the schema's own file, ${quoteText(entryId, SHOWN_PATH)}: give one of the two files another name`, imp.pos)
    }
    if (copy && !copies.has(r.key)) {
      // Copies are one package only if their imports reach the same packages too: resolve this
      // copy's imports from where it is, as if it were loaded (whichever copy came first).
      copies.add(r.key)
      if (++files > MAX_FILES) fail("too-many-files", `more than ${MAX_FILES} schema files are imported`, imp.pos)
      const { imports } = new SchemaParser(r.text, nested).parseFile()
      loading.add(key)
      for (const i of imports) if (!i.module.startsWith("std/")) yield* sub(loadImport(i, r.key, nested))
      loading.delete(key)
    }
    const cached = units.get(key)
    if (cached) return cached
    if (r.package !== undefined) packages.set(r.package, r)
    if (ids.has(r.id) && ids.get(r.id) !== r.key) {
      fail("duplicate-package", r.package === undefined && r.version === undefined
        ? `${quoteText(imp.module)} has the id ${quoteText(r.id, SHOWN_PATH)}, as another file does (${quoteText(r.path ?? r.key, SHOWN_PATH)}): the module resolver must give different files different ids`
        : `${quoteText(imp.module)} is ${quoteText(r.id, SHOWN_PATH)}, but another file already is (${quoteText(r.path ?? r.key, SHOWN_PATH)})`, imp.pos)
    }
    return yield* sub(load(r.text, r.key, r.id, nested, {}))
  }

  run(load(text, options.key, entryId, failIn(text), { root: true }))
  return loaded
}

// ── the whole schema ─────────────────────────────────────────

/**
 * Parse and check a schema file and the files it imports. Throws
 * HausSchemaFileError: a text larger than MAX_SCHEMA_BYTES is
 * `file-too-large`, before anything of it is parsed.
 */
export function parseSchemaFile(text: string, options: ParseSchemaOptions = {}): SchemaFile {
  const units = loadFiles(text, options)
  const root = units[units.length - 1]!
  const defs = units.flatMap((unit) => [...unit.own.values()])
  const cost = new LoadCost(units.reduce((n, unit) => n + unit.text.length, 0))
  const types = resolveTypes(defs, cost)
  for (const def of defs) (def.definition as { template: Instance }).template = types.template(def)

  // The rules of every file, once the types are resolved (rules.md §8), and last what they count together.
  const loaded = units.map((unit) => loadRules(unit, defs, cost, types))
  const costs = new Map(loaded.flatMap(({ rules }) => [...(rules?.costs ?? [])]))
  units.forEach((unit, i) => inRules(unit, () => checkNested(loaded[i]!.items, costs, cost)))

  const definitions = [...root.own.values()].map((d) => d.definition)
  const byName = new Map(definitions.map((d) => [d.name, d]))
  const imported = new Map([...root.scope].filter(([, d]) => d.unit !== root).map(([name, d]) => [name, d.definition]))
  const files = schemaWarnings([root, ...units.filter((unit) => unit !== root && !unit.standard)], types, cost)
  const file: SchemaFile = {
    definitions, imports: root.std, imported, id: options.id, typeIds: new Set(defs.map((d) => d.definition.id)),
    definition: (name) => byName.get(name) ?? imported.get(name), warnings: files[0]!.warnings, warningCount: files[0]!.warningCount, files,
  }
  cost.loaded()
  reports.set(file, {
    cost, costs,
    types: units.filter((unit) => !unit.standard).flatMap((unit) => [...unit.own.values()].map((def) => ({ id: def.definition.id, entries: types.entries(def) }))),
    uses: units.flatMap((unit, i) => (unit.standard ? [] : [{ file: unit.id, uses: loaded[i]!.rules?.uses ?? [] }])),
  })
  return file
}

/** @internal The load cost of a schema file's types alone, its imports not looked at, or the error of one over the budget; undefined when they don't resolve: for the batch format (test-suite/rules/formats.md, Appendix A). */
export function typeCost(text: string): LoadCost | HausSchemaFileError | undefined {
  try {
    const [unit, ...more] = loadFiles(text, {})
    const cost = new LoadCost(text.length)
    if (more.length === 0) resolveTypes([...unit!.own.values()], cost)
    return cost
  } catch (e) {
    if (!(e instanceof HausSchemaFileError)) throw e
    return e.code === "schema-too-large" ? e : undefined
  }
}

// ── warnings (spec §14) ──────────────────────────────────────

/** Warnings kept for a schema, all its files together; more are only counted. */
const MAX_WARNINGS = 200

/** The warnings about each file, in source order; of all of them, the first `MAX_WARNINGS`. */
const schemaWarnings = (units: readonly Unit[], types: Resolved, cost: LoadCost): readonly FileWarnings[] => cost.metered(() => {
  const empty = new Set(uninhabited(types.instances, cost).map((inst) => inst.definition))
  const ruled = types.through((def) => (def as FileDef).decl.rule !== undefined)
  let left = MAX_WARNINGS
  return units.map((unit) => {
    const raw = warningsOf(unit, types, empty, ruled, cost)
    // In source order, so that they are located in one pass over the text.
    const place = locator(unit.text)
    const warnings = raw.sort((a, b) => a.pos - b.pos).slice(0, left).map(({ kind, message, pos, end }) => {
      const at = place(pos)
      return { kind, code: kind, message: message(), offset: at.offset, end, line: at.line, column: at.column }
    })
    left -= warnings.length
    return { id: unit.id, warnings, warningCount: raw.length }
  })
})

/** What to point out in one file: `empty` are the types without a value, `ruled` whether a name leads to a type with a rule. */
function warningsOf(unit: Unit, types: Resolved, empty: ReadonlySet<Definition>, ruled: (def: Def) => boolean, cost: LoadCost): RawWarning[] {
  const raw: RawWarning[] = [...unit.warnings]
  for (const def of unit.own.values()) {
    cost.at = def
    if (empty.has(def.definition)) raw.push({ kind: "uninhabited-type", pos: def.decl.namePos, end: def.decl.namePos + def.name.length, message: () => `${quoteText(def.name)} has no value: each one would hold another without end; make a field optional, or the reference a Maybe or an Array` })
    // Not inside deprecated definitions: they go together.
    const deprecated = deprecation(def.definition.attributes) !== undefined
    const uses = (name: string, pos: number) => {
      const attributes = deprecated ? undefined : unit.scope.get(name)?.definition.attributes
      if (deprecation(attributes) !== undefined) raw.push({ kind: "deprecated", pos, end: pos + name.length, message: () => deprecationNote(quoteText(name), attributes)! })
    }
    eachNode(def.body, (n) => {
      cost.step(1 + (n.t === "record" || n.t === "variant" ? n.spreads.length : 0))
      if (n.t === "name") uses(n.name, n.pos)
      else if (n.t === "app") uses(n.head, n.pos)
      if (n.t !== "record" && n.t !== "variant") return
      for (const sp of n.spreads) {
        uses(sp.name, sp.pos)
        if (ruled(unit.scope.get(sp.name)!)) raw.push({ kind: "spread-drops-rule", pos: sp.pos, end: sp.pos + sp.name.length, message: () => `the spread copies the cases of ${quoteText(sp.name)}, not its rule: ${quoteText(def.name)} accepts values that the rule rejects. Use ${quoteText(sp.name)} in a payload, or write a rule for ${quoteText(def.name)}` })
      }
      if (n.t !== "variant") return
      for (const c of n.cases) {
        const field = types.reservedIn(c, def)
        if (field !== undefined) raw.push({ kind: "no-json-form", pos: c.pos, end: c.pos + c.tag.length, message: () => `${quoteText(c.tag)} has no schema-based JSON form: its record has a field named ${field}, which that form uses itself. Rename the field, or use self-describing JSON` })
      }
    })
  }
  return raw
}

// ── rules ────────────────────────────────────────────────────

/** Runs a load check of a file's rules, its error placed in the file. */
const inRules = <T>(unit: Unit, f: () => T): T => {
  try {
    return f()
  } catch (e) {
    if (e instanceof PlacedRuleError) return unit.fail(e.code, e.message, e.pos)
    throw e
  }
}

interface LoadedRules { readonly items: readonly RuleItem[]; readonly rules: Rules | undefined }

/**
 * The rules of one file (rules.md §8): its types as resolved and its definitions of the rule language, in source
 * order, through the load checks; each type with a rule gets its check (`Definition.rule`). The first error is
 * the file's, at the definition it is about. A file without rules costs nothing.
 */
function loadRules(unit: Unit, all: readonly FileDef[], cost: LoadCost, types: Resolved): LoadedRules {
  const defs = [...unit.own.values()]
  if (unit.definitions.length === 0 && defs.every((d) => d.decl.rule === undefined)) return { items: [], rules: undefined }
  // Examples are decoded by their type's shape, with the schemas without rules or codecs (rules.md §4.4).
  let plain: Builder | undefined
  const shapeOf = (inst: Instance): h.AnySchema => (plain ??= builder(new Map(), () => undefined, undefined, cost)).ref(inst)
  const byDefinition = definitionsOf(all)
  const items: RuleItem[] = [...defs.map((def) => typeItem(def, types.entries(def), byDefinition, shapeOf, cost)), ...unit.definitions].sort((a, b) => a.pos - b.pos)
  // A standard module's rules are built in: they don't count for the schema (spec §14).
  const rules = inRules(unit, () => compileRules(items, { cost: unit.standard ? new LoadCost(unit.text.length) : cost }))
  for (const def of defs) {
    const own = rules.types.get(def.name)?.own
    if (own !== undefined) (def.definition as { rule?: RuleCheck }).rule = own
  }
  return { items, rules }
}

type ByDefinition = ReadonlyMap<Definition, FileDef>
const indexed = new WeakMap<readonly FileDef[], ByDefinition>()
/** How each definition is written, made once for all files. */
const definitionsOf = (all: readonly FileDef[]): ByDefinition => {
  let known = indexed.get(all)
  if (known === undefined) indexed.set(all, (known = new Map(all.map((d) => [d.definition, d]))))
  return known
}

/** A type of a file as the rule language sees it: where a rule may stand, the cases written in its variant, its rule, its examples' shape. */
const typeItem = (def: FileDef, entries: number, all: ByDefinition, shapeOf: (inst: Instance) => h.AnySchema, cost: LoadCost): TypeItem => {
  const { decl, definition } = def
  const { template: inst } = definition
  const misplaced = decl.params.length > 0 ? "has type parameters" : inst.stream ? "is a Stream" : !decl.direct ? "is not a variant written directly" : undefined
  const body = decl.rule === undefined ? undefined : inst.body
  cost.step(1 + (body?.kind === "variant" ? body.cases.length : 0))
  const byTag = new Map(body?.kind === "variant" ? body.cases.map((c) => [c.tag, c] as const) : [])
  const cases = new Map(decl.body.t === "variant" ? decl.body.cases.flatMap((c) => (byTag.has(c.tag) ? [[c.tag, payloadArgs(byTag.get(c.tag)!.payload, all)] as const] : [])) : [])
  return {
    k: "type",
    name: decl.name,
    id: definition.id,
    entries,
    pos: decl.pos,
    misplaced,
    cases,
    copied: new Set([...byTag.values()].filter((c) => c.payload.kind !== "none" && !cases.has(c.tag)).map((c) => c.tag)),
    rule: decl.rule,
    decodeExample: (value) => {
      cost.at = def
      try {
        return { value: h.decode(shapeOf(inst), value) }
      } catch (e) {
        if (isValueDecodeError(e)) return { error: e.message }
        throw e
      }
    },
  }
}

/** A case's arguments as a binder sees them (rules.md §4.2): a record case has one, which only `_` skips. */
const payloadArgs = (p: Payload, all: ByDefinition): readonly Arg[] =>
  p.kind === "none" ? [] : p.kind === "record" ? [{ k: "other" }] : p.items.map((t) => argOf(t, all))

const argOf = (t: Type, all: ByDefinition): Arg =>
  t.kind === "builtin" ? { k: "prelude", name: t.name }
  : t.kind === "array" || t.kind === "map" ? { k: "collection" }
  : t.kind === "ref" && t.instance.args.length === 0 ? { k: "named", name: t.instance.name, single: () => singleCase(t.instance, all) }
  : { k: "other" }

/** The one case of a type defined directly as a closed variant with one case, which a nested binder takes apart. */
const singleCase = (inst: Instance, all: ByDefinition): SingleCase | undefined => {
  const { direct, body: written } = all.get(inst.definition)!.decl
  const { body } = inst
  if (!direct || written.t !== "variant" || body.kind !== "variant" || body.open || body.cases.length !== 1) return undefined
  const [only] = body.cases
  return { id: inst.definition.id, tag: only!.tag, args: payloadArgs(only!.payload, all) }
}

/** @internal A schema file's syntax alone, nothing resolved: for the rule language's batch format (test-suite/rules/formats.md, Appendix A). */
export const parseSchemaSyntax = (text: string): ParsedFile => parseText(text, failIn(text)).parsed

export type { Node as SyntaxNode, ParsedFile, TypeDecl as SyntaxType }

// ── the compile report (test-suite/rules/formats.md, Appendix B) ─────────────────

/** What the report of a schema file is made from. */
interface Counted {
  readonly cost: LoadCost
  readonly types: readonly { readonly id: string; readonly entries: number }[]
  readonly costs: ReadonlyMap<string, RuleCost>
  readonly uses: readonly { readonly file: string; readonly uses: Rules["uses"] }[]
}
const reports = new WeakMap<SchemaFile, Counted>()

/** @internal The meter for building the schemas of a file that is loaded. */
export const buildingCost = (file: SchemaFile): LoadCost => {
  const cost = reports.get(file)?.cost.again() ?? new LoadCost(Infinity)
  cost.at = { pos: 0, unit: { fail: (code, reason) => { throw new HausSchemaFileError(reason, 0, 1, 1, code) } } }
  return cost
}

/**
 * What a schema costs to load and to check (spec §14, "The compile report"), in the format that all implementations
 * share (test-suite/rules/formats.md, Appendix B): lines sorted, without a line break at the end. An interface for tests.
 */
export function compileReport(file: SchemaFile): string {
  const counted = reports.get(file)
  if (counted === undefined) throw new TypeError("compileReport takes a schema file as it was loaded (schema.file)")
  const { cost, costs } = counted
  const lines = [`cost ${cost.total} ${cost.entries} ${cost.pairs}`]
  for (const { id, entries } of counted.types) {
    const rule = costs.get(id)
    lines.push(`type ${id} ${entries} ${rule?.operations ?? 0}`)
    if (rule?.tagSteps !== undefined) lines.push(`argument ${id} - - ${rule.tagSteps}`)
    for (const read of rule?.reads ?? []) lines.push(`argument ${id} ${read.tag} $${read.path.map((k) => `[${k}]`).join("")} ${stepsOf(read, costs)}`)
  }
  for (const { file, uses } of counted.uses) {
    const counts = new Map<string, number>()
    for (const use of uses) {
      const id = "type" in use.of ? use.of.type : `${file}#${use.of.pattern}`
      const k = "type" in use.of ? counts.get(id) ?? 0 : 0
      counts.set(id, k + 1)
      lines.push(`use ${id} ${k} ${use.nodes} ${use.positions} ${use.runs} ${use.width}`)
    }
  }
  return lines.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0)).join("\n")
}

/**
 * The instance of a non-generic definition, or of a generic one applied to
 * concrete types. Use for building schemas.
 */
export function instanceOf(file: SchemaFile, name: string): Instance | undefined {
  const d = file.definition(name)
  return d && d.params.length === 0 ? d.template : undefined
}
