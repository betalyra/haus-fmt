/**
 * Serializer and standard formatter (spec §11, "Standard format").
 *
 * Three official layouts, like gofmt there are no other style options:
 * - pretty (default): one entry per line in every non-empty record and every
 *   array that doesn't stay inline, each with a trailing comma; short scalar
 *   arrays and positional payloads stay inline.
 * - compact: every top-level item on a single line, `{ a: 1, b: [1, 2] }`.
 * - minimised: compact without the whitespace between tokens, `{a:1,b:[1,2]}`.
 *
 * Given the source text and comment positions (`parseDocument`), comments
 * and blank lines between entries are kept: a comment on its own line stays
 * above the entry that follows it, a comment after an entry on the same line
 * stays after that entry's comma. The output has LF line endings only, in
 * comments too.
 *
 * Every `Value` is a haus value within the limits it was built with
 * (value.ts, spec §7, §11), so writing one can't fail and applies no limit
 * (spec §11, "Writers apply no limits"). The one check is the safety net of
 * written.ts: a value changed after it was built throws `value-changed`.
 * Options are checked when they are made (`WriteOptions.make`); an option
 * forged past that is a RangeError.
 */
import { BACKSLASH, BARE_KEY, codePoints, CR, highSurrogates, isBidiControl, isControl, isLineSeparator, LF, NEEDS_ESCAPE, QUOTE, TAB, unpairedSurrogate } from "./chars.js"
import { encodeTooDeep, guardStack, HausEncodeError, type Path } from "./errors.js"
import { DEFAULT_LIMITS } from "./reader.js"
import { isContainer, type HRecord, type HVariant, type Value } from "./value.js"
import { changed, checkUnchanged } from "./written.js"

/**
 * The layouts of spec §11:
 * - `"pretty"`: indented; short scalar arrays and positional payloads stay inline, comments kept. For people who edit.
 * - `"compact"`: every top-level item on one line, `{ a: 1, b: [1, 2] }`. Comments are dropped. For logs.
 * - `"minimised"`: compact without the whitespace between tokens, `{a:1,b:[1,2]}`. Comments are dropped. For the wire and storage.
 */
export type FormatStyle = "pretty" | "compact" | "minimised"

export interface FormatOptions {
  /** The layout (spec §11): `"pretty"` (default), `"compact"` or `"minimised"`. */
  readonly style?: FormatStyle
  /** Spaces per indentation level (default 2, at most 16). */
  readonly indent?: number
  /**
   * Line width for scalar arrays like `["a", "b"]` and positional payloads like
   * `Money(7.90, EUR)` to stay inline (default 80), in code points, counting
   * the comma after the entry.
   */
  readonly width?: number
  /**
   * The file is a stream (spec §11), in every layout: `format` writes a comma
   * after every top-level value, a single one too, so that the next can be
   * appended. Without it (the default) a single value has no comma; more
   * than one, or none, are written the same either way. `stringify` writes
   * one value and ignores it.
   */
  readonly stream?: boolean
  /**
   * The text the values were parsed from (with `parseWithLocations` or
   * `parseDocument`). Numbers and single-line strings then keep their
   * original spelling (`0xFF`, `1_000`, escapes), and blank lines between
   * entries are kept.
   */
  readonly source?: string
  /** Comment spans from `parseDocument`; they are kept in the output. Needs `source`. */
  readonly comments?: readonly (readonly [number, number])[]
  /**
   * The most characters written (default 16 Mi, the text limit of readers), in the pretty layout, and in every layout
   * with a `source`: more is `text-too-long`, as no reader with that limit could read them back (spec §11, "Sizes").
   * With `stream`, those of each value, from the comma before it to the next. The other layouts write any value whole.
   */
  readonly maxTextLength?: number
}

/**
 * Format a whole file: one value, or a stream with a comma after each value
 * (with `stream`, a single value too).
 */
export function format(values: readonly Value[], options: FormatOptions = {}): string {
  // A value's errors are at `$[i]`, value i of the stream (of one value too).
  if (oneLine(options)) {
    const f = lineFormatter(options, values, (i) => [i])
    const lines = values.map((v, i) => f.line(v, [i]))
    if (options.source !== undefined) checkLines(lines, options)
    if (lines.length === 1 && options.stream !== true) return `${lines[0]}\n`
    return lines.map((l) => `${l},\n`).join("")
  }
  const text = formatter(options, values, (i) => [i]).file(values, options.stream === true)
  return text === "" ? "" : text + "\n"
}

/** Text formatted in a one-line layout has the limit too (`maxTextLength`): of the whole result, or of each item of a stream with the line's end before it. */
const checkLines = (lines: readonly string[], options: FormatOptions): void => {
  const max = options.maxTextLength ?? DEFAULT_LIMITS.maxTextLength
  const commas = lines.length > 1 ? 1 : 0
  let whole = 0
  lines.forEach((line, i) => {
    const length = codePoints(line)
    if (options.stream === true && length + (i > 0 ? 1 : 0) > max) throw outputTooLong(max, [i])
    whole += length + commas + 1
  })
  if (options.stream !== true && whole > max) throw outputTooLong(max, [])
}
const outputTooLong = (max: number, at: Path): HausEncodeError => new HausEncodeError(`the text written is longer than ${max} characters`, at, "text-too-long")

/** Serialize one value (no trailing newline). */
export function stringify(value: Value, options: FormatOptions = {}): string {
  return stringifyAt(value, options, [])
}

/** `stringify`, with the value's errors under `at` (`$[i]` for value i of a stream written a value at a time). */
export const stringifyAt = (value: Value, options: FormatOptions, at: Path): string =>
  oneLine(options) ? lineFormatter(options, [value], () => at).line(value, at) : formatter(options, [value], () => at).value(value, at)

/**
 * The formatter for `options`, once the values are known to be unchanged
 * since they were built (the safety net, written.ts). An option that is a
 * misuse of the API (a `RangeError`) is reported after that.
 */
const formatter = (options: FormatOptions, values: readonly Value[], at: (i: number) => Path): Formatter => {
  values.forEach((v, i) => checkUnchanged(v, at(i)))
  return new Formatter(options)
}

/** The shared formatters of the one-line layouts, without a source (they keep no state between lines). */
let compactFormatter: Formatter | undefined
let minimisedFormatter: Formatter | undefined

/**
 * The formatter of a one-line layout for `options`. It makes the safety
 * net's check (written.ts) on each value as it writes it (`line`), in the
 * same walk; with an option that is a misuse of the API, the values are
 * checked first, as `formatter` does, so a changed value is reported before
 * the `RangeError`. Without a source, one formatter per layout is shared.
 */
const lineFormatter = (options: FormatOptions, values: readonly Value[], at: (i: number) => Path): Formatter => {
  if (wholeOptionIssue("indent", options.indent ?? 2) !== undefined || wholeOptionIssue("width", options.width ?? 80) !== undefined) return formatter(options, values, at)
  if (options.source !== undefined) return new Formatter(options)
  return options.style === "minimised" ? (minimisedFormatter ??= new Formatter({ style: "minimised" })) : (compactFormatter ??= new Formatter({ style: "compact" }))
}

/** The largest indent (spec §11). */
const MAX_INDENT = 16

/** Why an indent or width is not one (spec §11): a whole number of at least 0, taken literally (0 means 0), and an indent at most 16. */
export const wholeOptionIssue = (name: "indent" | "width", n: unknown): string | undefined =>
  !(typeof n === "number" && Number.isSafeInteger(n) && n >= 0) ? `${name} must be a whole number of at least 0, not ${String(n)}`
  : name === "indent" && n > MAX_INDENT ? `indent must be at most ${MAX_INDENT}, not ${n}`
  : undefined

/** An indent or width as given; anything else is a misuse of the API (options are checked when made): a `RangeError`. */
const wholeOption = (name: "indent" | "width", n: number): number => {
  const issue = wholeOptionIssue(name, n)
  if (issue !== undefined) throw new RangeError(issue)
  return n
}

/** Compact and minimised write every top-level item on one line. */
const oneLine = (options: FormatOptions) => options.style === "compact" || options.style === "minimised"

/** The whitespace between the tokens of a line: compact and pretty have it, minimised has none. */
interface Spacing {
  /** Between items: `, `. */
  readonly comma: string
  /** After a key: `: `. */
  readonly colon: string
  /** Inside the braces of a non-empty record: `{ `, ` }`. */
  readonly open: string
  readonly close: string
  /** Between a tag and its record payload: `Tag { … }`. */
  readonly tag: string
}

const SPACED: Spacing = { comma: ", ", colon: ": ", open: "{ ", close: " }", tag: " " }
const TIGHT: Spacing = { comma: ",", colon: ":", open: "{", close: "}", tag: "" }

/** One entry of a container: a record field, an array item, a payload argument, a top-level value. */
interface Entry {
  /** Source span of the whole entry (key included); undefined without locations. */
  readonly start: number | undefined
  readonly end: number | undefined
  /** Where the value starts (after `key:`); comments before it move above the entry. */
  readonly valueStart: number | undefined
  /** Written before the value: `key: ` for a record field. */
  readonly prefix: string
  /** The width of `prefix`, in code points. */
  readonly prefixWidth: number
  readonly value: Value
}

type Span = readonly [number, number]
const NO_SPANS: readonly Span[] = []

/** The entries of one container (or of the file), being written one after the other. */
interface EntryList {
  readonly entries: readonly Entry[]
  readonly ind: string
  readonly sep: string
  readonly blankAfterMultiline: boolean
  /** Comments placed before and after (on the same line) each entry, if there are any, and after the last one. */
  readonly leading: readonly (readonly Span[])[] | undefined
  readonly trailing: readonly (readonly Span[])[] | undefined
  readonly dangling: readonly Span[]
  /** The depth of the entries (spec §7, as written.ts counts it). */
  readonly depth: number
  /** The items of a stream (`stream`), each with a length of its own (`maxTextLength`). */
  readonly items: boolean
  /** The next entry to write. */
  next: number
  /** Source offset after what was written last, to keep a blank line before the next entry. */
  cursor: number | undefined
  first: boolean
  prevMultiline: boolean
}

/**
 * What is left to write, on a stack: text, a value over several lines, the
 * rest of a list of entries, or the end of an entry (its separator and
 * trailing comments). The formatter loops over it instead of recursing, so
 * any depth works.
 */
type Task =
  | { readonly kind: "text"; readonly text: string }
  | { readonly kind: "broken"; readonly value: Value; readonly ind: string; readonly depth: number }
  | { readonly kind: "entries"; readonly list: EntryList }
  | { readonly kind: "entryEnd"; readonly list: EntryList; readonly index: number; readonly mark: number }

/** The text written so far, in pieces, and the length of what counts for the text limit. */
class Pieces {
  readonly all: string[] = []
  /** The first piece that counts: after the last comma of a stream, whose items have a length each. */
  start = 0
  /** The UTF-16 units from `start` on. */
  units = 0

  add(piece: string): void {
    this.all.push(piece)
    this.units += piece.length
  }

  /** The next item of a stream starts here. */
  startItem(): void {
    this.start = this.all.length
    this.units = 0
  }
}

class Formatter {
  private readonly step: string
  private readonly width: number
  private readonly source: string | undefined
  private readonly comments: readonly Span[]
  /** The spacing of a top-level item on one line: compact's, or none (minimised). */
  private readonly spacing: Spacing
  /** The most characters written, of the whole text or of each item of a stream; Infinity where any value is written whole. */
  private readonly maxText: number

  // Where the top-level value being written is (`$`, or `$[i]`).
  private at: Path = []

  constructor(options: FormatOptions) {
    this.spacing = options.style === "minimised" ? TIGHT : SPACED
    this.step = " ".repeat(wholeOption("indent", options.indent ?? 2))
    this.width = wholeOption("width", options.width ?? 80)
    this.source = options.source
    this.comments = options.source === undefined ? [] : [...(options.comments ?? [])].sort((a, b) => a[0] - b[0])
    this.maxText = oneLine(options) && options.source === undefined ? Infinity : options.maxTextLength ?? DEFAULT_LIMITS.maxTextLength
  }

  // ── entry points ───────────────────────────────────────────

  /** Pretty: the values of a file, value i's errors at `$[i]`; a comma after each if there is more than one, or `asStream`. */
  file(values: readonly Value[], asStream: boolean): string {
    const stream = asStream || values.length > 1
    const entries = values.map(entryOf)
    const end = this.source?.length ?? 0
    const list = this.entryList(0, end, entries, "", stream ? "," : "", stream, 0, asStream)
    return guardStack(() => this.run({ kind: "entries", list }), encodeTooDeep(), () => values.some(isContainer)).replace(/\n$/, "")
  }

  /** Pretty: `v` at indentation 0, its errors under `at`. */
  value(v: Value, at: Path): string {
    this.at = at
    return guardStack(() => {
      const flat = this.flat(v, "", 0, 0)
      return this.run(flat === undefined ? { kind: "broken", value: v, ind: "", depth: 0 } : { kind: "text", text: flat })
    }, encodeTooDeep(at), () => isContainer(v))
  }

  /**
   * Compact and minimised: the value on one line, with spaces between tokens
   * (compact) or without (minimised), its errors under `at`. Multi-line
   * strings use `\n` escapes, so a stream has exactly one item per line
   * (like NDJSON). The value is checked as it is written: it must still be
   * the value that was built (`checkUnchanged`, written.ts, in the same walk),
   * else HausEncodeError `value-changed` at `at`.
   */
  line(v: Value, at: Path): string {
    // The engine's stack overflow is `nesting-too-deep` at the value (spec §7).
    return guardStack(() => this.inline(v, false, Infinity, 0, this.spacing, at)!, encodeTooDeep(at), () => isContainer(v))
  }

  // ── checks ─────────────────────────────────────────────────

  // ── single line ────────────────────────────────────────────

  /**
   * `v` (at `depth`) on one line, or undefined if it is longer than
   * `budget`. Pretty: also undefined if it can't be written on one line
   * there (a block string, a non-empty record or array). Iterative, like
   * `run`.
   *
   * `unchanged`: `v` is a value to check as it is written, its errors at this
   * path. A container must still be the value that was built: the walk stops
   * as soon as it counts more values than `v`'s recorded size, or meets a
   * container as deep as its recorded depth, and in the end must have
   * counted exactly its size, as `checkUnchanged` (written.ts) counts them;
   * else HausEncodeError `value-changed`. So it ends whatever was done to `v`.
   */
  private inline(v: Value, pretty: boolean, budget: number, depth: number, spacing: Spacing = SPACED, unchanged?: Path): string | undefined {
    // Pretty: a non-empty record is always broken over lines.
    if (pretty && v.kind === "record" && v.fields.size > 0) return undefined
    const { comma, colon } = spacing
    // Checked as written (a scalar is always the value that was built): bounded by its size and depth.
    const changedAt = unchanged !== undefined && isContainer(v) ? unchanged : undefined
    const maxDepth = changedAt !== undefined ? v.depth : Infinity
    let out = ""
    // The width is in code points: `out.length` less the high surrogates in
    // `out`. Those are counted only once the length is over the budget, each
    // part of `out` once (up to `counted`).
    let highs = 0
    let counted = 0
    // Pretty: inside an inline array, only scalars (no records or arrays) may appear.
    let inArray = 0
    // Values written on this line; checked: at most `v`'s size.
    let nodes = 0
    const room = changedAt !== undefined ? v.size : Infinity
    // The open containers around the value being written, the innermost last.
    const open: Open[] = []
    let x: Value | undefined = v
    while (x !== undefined) {
      if (++nodes > room) changed(changedAt!)
      switch (x.kind) {
        case "string":
          if (pretty && x.value.includes("\n")) return undefined
          out += this.basicString(x)
          break
        case "number":
          out += this.number(x)
          break
        case "bytes":
          out += this.bytes(x)
          break
        case "array":
          if (depth >= maxDepth) changed(changedAt!)
          if (pretty && inArray > 0) return undefined // pretty: nested arrays (even empty) are not scalars
          if (x.items.length === 0) out += "[]"
          else {
            out += "["
            depth++
            inArray++
            open.push(new OpenList(x.items, "]", true))
          }
          break
        case "record":
          if (depth >= maxDepth) changed(changedAt!)
          if (pretty && (inArray > 0 || x.fields.size > 0)) return undefined // pretty: no records inside arrays; non-empty records break
          if (x.fields.size === 0) out += "{}"
          else {
            out += spacing.open
            depth++
            open.push(new OpenRecord(x.fields.entries()))
          }
          break
        case "variant": {
          const args: readonly Value[] = x.args
          out += x.tag
          if (args.length === 0) break
          if (depth >= maxDepth) changed(changedAt!)
          // `Tag { … }` is one level, the record's (spec §7): the record is next, at this depth.
          if (args.length === 1 && args[0]!.kind === "record") {
            out += spacing.tag
            x = args[0]
            continue
          }
          out += "("
          depth++
          open.push(new OpenList(args, ")", false))
        }
      }
      // The next value: of the innermost container that has one left; those that have none are closed.
      x = undefined
      while (x === undefined && open.length > 0) {
        const last = open[open.length - 1]!
        if (last.kind === "list") {
          if (last.next < last.items.length) {
            if (last.next > 0) out += comma
            x = last.items[last.next++]
            continue
          }
          out += last.close
          if (last.array) inArray--
        } else {
          const field = last.fields.next()
          if (!field.done) {
            const [k, value] = field.value
            out += last.first ? writtenKey(k) + colon : comma + writtenKey(k) + colon
            last.first = false
            x = value
            continue
          }
          out += spacing.close
        }
        depth--
        open.pop()
      }
      // Too wide to stay inline anyway: stop early, so nested payloads aren't
      // rendered in full at every level (that would be quadratic in the depth).
      if (out.length > budget) {
        highs += highSurrogates(out, counted)
        counted = out.length
        if (out.length - highs > budget) return undefined
      }
    }
    // Fewer values than it was built with: a part was removed.
    if (changedAt !== undefined && nodes !== v.size) changed(changedAt)
    return out
  }

  // ── multi-line ─────────────────────────────────────────────

  /** Write the tasks, starting with `task`. */
  private run(task: Task): string {
    const out = new Pieces()
    const tasks: Task[] = [task]
    while (tasks.length > 0) {
      const t = tasks.pop()!
      switch (t.kind) {
        case "text":
          out.add(t.text)
          break
        case "broken":
          this.broken(t.value, t.ind, t.depth, out, tasks)
          break
        case "entries":
          this.nextEntries(t.list, out, tasks)
          break
        case "entryEnd":
          this.endEntry(t.list, t.index, t.list.blankAfterMultiline && out.all.slice(t.mark).some((s) => s.includes("\n")), out)
      }
      this.checkLength(out)
    }
    return out.all.join("")
  }

  /** Fails when what counts of `out` is longer than the text limit: the characters are counted only once there are as many UTF-16 units. */
  private checkLength(out: Pieces): void {
    if (out.units <= this.maxText) return
    let length = 0
    for (let i = out.start; i < out.all.length; i++) length += codePoints(out.all[i]!)
    if (length > this.maxText) throw outputTooLong(this.maxText, this.at)
  }

  /**
   * `v` (at `depth`) as it is written when it needs no lines for its parts:
   * a scalar, whether it fits or not (a block string at indentation `ind`), or
   * a container that fits on the current line, of which `used` columns are
   * taken. Undefined for any other: it is `broken`.
   */
  private flat(v: Value, ind: string, used: number, depth: number): string | undefined {
    switch (v.kind) {
      case "number":
        return this.number(v)
      case "string":
        return v.value.includes("\n") ? blockString(v.value, ind + this.step) : this.basicString(v)
      case "bytes":
        return this.bytes(v)
      default:
        return this.hasComments(v.start, v.end) ? undefined : this.inline(v, true, this.width - used, depth)
    }
  }

  /** A container (at `depth`) at indentation `ind` over several lines, its entries written as tasks, at `depth + 1`. */
  private broken(v: Value, ind: string, depth: number, out: Pieces, tasks: Task[]): void {
    switch (v.kind) {
      case "array":
        return this.container("[", "]", inside(v), v.items.map(entryOf), ind, depth + 1, out, tasks)
      case "record":
        return this.record(v, ind, depth + 1, out, tasks)
      case "variant": {
        const [first] = v.args
        out.add(v.tag)
        if (v.args.length === 0) return
        if (v.args.length === 1 && first?.kind === "record") {
          // `Tag { … }` is one level, the record's (spec §7).
          out.add(" ")
          // In `Tag({ … })`, comments between the parentheses and the braces move inside the braces.
          return this.record(first, ind, depth + 1, out, tasks, this.argsSpan(v) ?? inside(first))
        }
        return this.container("(", ")", this.argsSpan(v), v.args.map(entryOf), ind, depth + 1, out, tasks)
      }
    }
  }

  /** `r` broken over lines, its entries at `depth`; `span` is where its comments are (default: between its braces). */
  private record(r: HRecord, ind: string, depth: number, out: Pieces, tasks: Task[], span: Span | undefined = inside(r)): void {
    const entries: Entry[] = []
    for (const [k, v] of r.fields) {
      // A bare key is ASCII: its width is its length.
      const bare = BARE_KEY.test(k)
      const prefix = `${bare ? k : escaped(k)}: `
      const prefixWidth = bare ? k.length + 2 : codePoints(prefix)
      entries.push({ start: r.keySpans?.get(k)?.[0] ?? v.start, end: v.end, valueStart: v.start, prefix, prefixWidth, value: v })
    }
    this.container("{", "}", span, entries, ind, depth, out, tasks)
  }

  /** `open` + one entry per line (comments and blank lines kept) + `close`; the entries at `depth`. */
  private container(open: string, close: string, span: Span | undefined, entries: Entry[], ind: string, depth: number, out: Pieces, tasks: Task[]): void {
    const [from, to] = span ?? [undefined, undefined]
    if (entries.length === 0 && !this.hasComments(from, to)) return out.add(open + close)
    out.add(`${open}\n`)
    tasks.push({ kind: "text", text: ind + close }, { kind: "entries", list: this.entryList(from, to, entries, ind + this.step, ",", false, depth, false) })
  }

  /**
   * Entries at indentation `ind` (and `depth`), each to be written on its
   * own line(s) ending in "\n", with the comments in [from, to) placed next
   * to them. `items`: the items of a stream.
   */
  private entryList(
    from: number | undefined,
    to: number | undefined,
    entries: readonly Entry[],
    ind: string,
    sep: string,
    blankAfterMultiline: boolean,
    depth: number,
    items: boolean,
  ): EntryList {
    const src = this.source
    if (src === undefined || from === undefined || to === undefined || this.comments.length === 0) {
      return { entries, ind, sep, blankAfterMultiline, depth, items, leading: undefined, trailing: undefined, dangling: NO_SPANS, next: 0, cursor: from, first: true, prevMultiline: false }
    }
    const leading: Span[][] = entries.map(() => [])
    const trailing: Span[][] = entries.map(() => [])
    const dangling: Span[] = []
    // Comments and entries are sorted by position, so binary search keeps
    // this linear in the comments of this container (not all comments).
    const starts = entries.map((e) => e.start ?? -1)
    const ends = entries.map((e) => e.end ?? -1)
    for (let k = firstAtOrAfter(this.comments, from); k < this.comments.length; k++) {
      const c = this.comments[k]!
      const [cs, ce] = c
      if (cs >= to) break
      if (ce > to) continue
      const last = countBelow(starts, cs + 1) - 1 // last entry starting at or before cs
      const owner = last >= 0 && cs < ends[last]! ? last : -1
      if (owner >= 0) {
        // Inside an entry: between key and value it moves above the entry;
        // deeper inside, the nested container places it.
        const e = entries[owner]!
        if (e.valueStart !== undefined && cs < e.valueStart) leading[owner]!.push(c)
        continue
      }
      const prev = countBelow(ends, cs + 1) - 1 // last entry ending at or before cs
      const n = countBelow(starts, ce) // first entry starting at or after ce
      const next = n < entries.length ? n : -1
      if (prev >= 0 && !src.slice(entries[prev]!.end, cs).includes("\n")) trailing[prev]!.push(c)
      else if (next >= 0) leading[next]!.push(c)
      else dangling.push(c)
    }
    return { entries, ind, sep, blankAfterMultiline, depth, items, leading, trailing, dangling, next: 0, cursor: from, first: true, prevMultiline: false }
  }

  /**
   * Write the next entries of `list` (each with its leading comments), up to
   * one that is broken over lines, which is left as tasks; or, after the last
   * one, the comments there.
   */
  private nextEntries(list: EntryList, out: Pieces, tasks: Task[]): void {
    const { entries, ind } = list
    while (list.next < entries.length) {
      const i = list.next++
      for (const c of list.leading?.[i] ?? NO_SPANS) this.commentLine(list, c, out)
      const e = entries[i]!
      if (list.items) this.at = [i]
      this.startLine(list, e.start, out)
      // The comma after the entry counts towards the width.
      const flat = this.flat(e.value, ind, ind.length + e.prefixWidth + list.sep.length, list.depth)
      if (flat === undefined) {
        out.add(ind + e.prefix)
        tasks.push({ kind: "entries", list }, { kind: "entryEnd", list, index: i, mark: out.all.length }, { kind: "broken", value: e.value, ind, depth: list.depth })
        return
      }
      out.add(ind + e.prefix + flat)
      this.checkLength(out)
      this.endEntry(list, i, list.blankAfterMultiline && flat.includes("\n"), out)
    }
    list.prevMultiline = false
    for (const c of list.dangling) this.commentLine(list, c, out)
  }

  /** After entry `index` of `list` (written over several lines: `multiline`): its separator and trailing comments. */
  private endEntry(list: EntryList, index: number, multiline: boolean, out: Pieces): void {
    const trailing = list.trailing?.[index] ?? NO_SPANS
    const after = trailing.length === 0 ? "\n" : ` ${trailing.map((c) => this.text(c)).join(" ")}\n`
    if (list.items) {
      out.add(list.sep)
      out.startItem()
      out.add(after)
    } else out.add(list.sep + after)
    list.cursor = trailing.at(-1)?.[1] ?? list.entries[index]!.end
    list.prevMultiline = multiline
  }

  /** A comment on a line of its own. */
  private commentLine(list: EntryList, c: Span, out: Pieces): void {
    this.startLine(list, c[0], out)
    out.add(`${list.ind}${this.text(c)}\n`)
    list.cursor = c[1]
  }

  /** Before a line starting at source offset `start`: a blank line if the source had one there (at most one), or after a multi-line entry. */
  private startLine(list: EntryList, start: number | undefined, out: Pieces): void {
    const src = this.source
    const cursor = list.cursor
    const blank = src !== undefined && cursor !== undefined && start !== undefined && start > cursor && /\n[ \t]*\r?\n/.test(src.slice(cursor, start))
    if (!list.first && (blank || list.prevMultiline)) out.add("\n")
    list.first = false
    list.prevMultiline = false
  }

  /** A comment's text, with LF line endings (a carriage return in a comment is always part of a CR LF). */
  private text(c: Span): string {
    return this.source!.slice(c[0], c[1]).replaceAll("\r", "")
  }

  /** Is there a comment inside [start, end)? */
  private hasComments(start: number | undefined, end: number | undefined): boolean {
    if (start === undefined || end === undefined || this.comments.length === 0) return false
    const k = firstAtOrAfter(this.comments, start)
    return k < this.comments.length && this.comments[k]![0] < end
  }

  /** The source span between `(` and `)` of a payload, or undefined for `Tag { … }`. */
  private argsSpan(v: HVariant): [number, number] | undefined {
    const src = this.source
    if (src === undefined || v.start === undefined || v.end === undefined) return undefined
    let i = v.start + v.tag.length
    while (src[i] === " " || src[i] === "\t") i++
    return src[i] === "(" ? [i + 1, v.end - 1] : undefined
  }

  // ── leaves ─────────────────────────────────────────────────

  /** The source spelling when reformatting (`0xFF` stays `0xFF`), else the normalized literal, always decimal (spec §11; its limits are checked before, written.ts). */
  private number(v: Extract<Value, { kind: "number" }>): string {
    return this.original(v) ?? v.text
  }

  /** `x"…"`: the source spelling when reformatting (spaces kept), else lowercase hex. */
  private bytes(v: Extract<Value, { kind: "bytes" }>): string {
    return this.original(v) ?? `x"${toHex(v.bytes)}"`
  }

  private basicString(v: Extract<Value, { kind: "string" }>): string {
    // The original spelling, unless it was a block string (those span lines),
    // with raw line and paragraph separators escaped (spec §11).
    const original = this.original(v)
    return original !== undefined && original.startsWith('"') && !original.startsWith('"""')
      ? original.replace(SEPARATORS, (ch) => hexEscape(ch.charCodeAt(0)))
      : escaped(v.value)
  }

  /** The value's source text, when formatting a parsed document. */
  private original(v: Value): string | undefined {
    return this.source !== undefined && v.start !== undefined && v.end !== undefined ? this.source.slice(v.start, v.end) : undefined
  }
}

/** An array or the arguments of a payload being written on one line: its values from `next` on are left, then `close`. */
class OpenList {
  readonly kind = "list"
  next = 0
  constructor(readonly items: readonly Value[], readonly close: string, readonly array: boolean) {}
}

/** A record being written on one line: the fields left. */
class OpenRecord {
  readonly kind = "record"
  first = true
  constructor(readonly fields: Iterator<[string, Value]>) {}
}

type Open = OpenList | OpenRecord

/** An array item, a payload argument or a top-level value as an entry. */
const entryOf = (v: Value): Entry => ({ start: v.start, end: v.end, valueStart: v.start, prefix: "", prefixWidth: 0, value: v })

/** The source span between a container's brackets. */
const inside = (v: Value): [number, number] | undefined =>
  v.start !== undefined && v.end !== undefined ? [v.start + 1, v.end - 1] : undefined

/** How many of the ascending numbers `xs` are below `x`. */
const countBelow = (xs: readonly number[], x: number): number => {
  let lo = 0
  let hi = xs.length
  while (lo < hi) {
    const mid = (lo + hi) >>> 1
    if (xs[mid]! < x) lo = mid + 1
    else hi = mid
  }
  return lo
}

/** Index of the first comment starting at or after `offset`. */
const firstAtOrAfter = (comments: readonly (readonly [number, number])[], offset: number): number => {
  let lo = 0
  let hi = comments.length
  while (lo < hi) {
    const mid = (lo + hi) >>> 1
    if (comments[mid]![0] < offset) lo = mid + 1
    else hi = mid
  }
  return lo
}

// ── keys and strings ─────────────────────────────────────────

/** A record key of a value as every writer writes it: bare if it can be, else quoted. */
export const writtenKey = (k: string): string => (BARE_KEY.test(k) ? k : escaped(k))

/**
 * Any string as a record key, as `writtenKey` writes it (for the compiled
 * codecs, which write the application's strings, not values): one with an
 * unpaired surrogate is HausEncodeError `cannot-encode`.
 */
export const keyText = (k: string): string => (BARE_KEY.test(k) ? k : quote(k))

/** The line and paragraph separators (`isLineSeparator`), to escape in a string's original spelling. */
const SEPARATORS = /[\u2028\u2029]/g
const hexEscape = (c: number) => `\\u{${c.toString(16).toUpperCase()}}`

const HEX = Array.from({ length: 256 }, (_, i) => i.toString(16).padStart(2, "0"))

/** Lowercase hex, two digits per byte. */
export function toHex(data: Uint8Array): string {
  let out = ""
  for (const b of data) out += HEX[b]
  return out
}

/**
 * Any string as a `"…"` string with the minimal escapes. A string with an
 * unpaired surrogate has no UTF-8 form (spec §4), so it can't be written:
 * HausEncodeError `cannot-encode`.
 */
export function quote(s: string): string {
  if (unpairedSurrogate(s) >= 0) throw new HausEncodeError("a string or key with an unpaired surrogate, which has no UTF-8 form", [], "cannot-encode")
  return escaped(s)
}

/**
 * `quote` without the check: for the strings of values (which have a UTF-8
 * form), and for messages (a key in an error's path).
 */
export function escaped(s: string): string {
  // Hot: most strings need no escape at all (the regex scan is native, much faster than a loop here).
  if (!NEEDS_ESCAPE.test(s)) return `"${s}"`
  // Scan UTF-16 units (no character that needs an escape is a surrogate) and
  // copy the runs between escapes whole.
  let out = '"'
  let chunk = 0
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i)
    // Printable ASCII is raw but for `"` and `\`; above it, all but the classes that are escaped.
    if (c >= 0x20 && c < 0x7f ? c !== QUOTE && c !== BACKSLASH : !(isControl(c) || isBidiControl(c) || isLineSeparator(c))) continue
    out += s.slice(chunk, i) + escapeOf(c)
    chunk = i + 1
  }
  return chunk === 0 ? `"${s}"` : `${out}${s.slice(chunk)}"`
}

/** The escape of a character that `quote` doesn't write raw. */
const escapeOf = (c: number): string =>
  c === QUOTE ? '\\"' : c === BACKSLASH ? "\\\\" : c === LF ? "\\n" : c === CR ? "\\r" : c === TAB ? "\\t" : hexEscape(c)

/**
 * A `"""` block string whose content and closing quotes sit at `ind`. No line
 * ends in a space or tab (spec §11): the last one of a content line that ends
 * in one is written as an escape, so trimming trailing whitespace can't
 * change the value.
 */
function blockString(s: string, ind: string): string {
  const lines = s.split("\n").map((line) => {
    let out = ""
    for (const ch of line) {
      const c = ch.codePointAt(0)!
      if (ch === "\\") out += "\\\\"
      else if (ch === "\r") out += "\\r"
      else if ((isControl(c) && ch !== "\t") || isBidiControl(c) || isLineSeparator(c)) out += hexEscape(c)
      else out += ch
    }
    // A run of three quotes would close the string early: escape every quote
    // that has two more after it, so at most two raw quotes remain in a row.
    out = out.replace(/"(?="")/g, '\\"')
    return out.endsWith(" ") ? out.slice(0, -1) + "\\u{20}" : out.endsWith("\t") ? out.slice(0, -1) + "\\t" : out
  })
  return `"""\n${lines.map((l) => (l === "" ? "" : ind + l)).join("\n")}\n${ind}"""`
}
