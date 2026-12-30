import { quoteText, unpairedSurrogate } from "./chars.js"
import { checkWellFormed, decodingUtf8, errorCode, HausSyntaxError, locate, START, type Origin } from "./errors.js"
import { Parser, textTooLong, withDefaults, type Limits } from "./parser.js"
import type { Value } from "./value.js"

type Mode = "normal" | "string" | "bytes" | "opening" | "block" | "line" | "comment"

/** The opening bracket of each closing one. */
const OPENING = { "}": "{", "]": "[", ")": "(" } as const

export interface StreamOptions {
  /**
   * Parser limits; unspecified fields use DEFAULT_LIMITS. A `maxDepth` above MAX_SUPPORTED_DEPTH (512) is a RangeError.
   * `maxTextLength` is that of each value, from the comma before it to the next (spec §7.2), and bounds the memory.
   */
  readonly limits?: Partial<Limits>
  /**
   * Require a comma after every value, including the last. A stream that ends
   * without one is reported as truncated instead of yielding a possibly cut-off
   * last value. Recommended for network streams. Default: false.
   */
  readonly requireTerminator?: boolean
}

/**
 * What a stream reader makes of each item (`ItemStreamReader`; its `Value`
 * for `StreamReader`). `text` gets an item's text (with the comma that ends
 * it) and where it starts; `value`, the last item when it has no comma,
 * parsed already, with the same.
 */
export interface ItemReader<T> {
  readonly text: (text: string, origin: Origin, limits: Limits) => T
  readonly value: (value: Value, text: string, origin: Origin) => T
}

const VALUES: ItemReader<Value> = {
  text: (text, origin, limits) => new Parser(text, origin, limits).parseSingle(),
  value: (value) => value,
}

/**
 * `StreamReader`, each item made by `items` (see `ItemReader`).
 */
export class ItemStreamReader<T> {
  /**
   * Text of the current value already scanned, as pieces. Appending to one
   * growing string and indexing into it would flatten V8's rope on every
   * chunk, which is quadratic for a large value arriving in small chunks.
   */
  private done: string[] = []
  /** Characters (code points) in `done`. */
  private doneLength = 0
  /** Characters (code points) in `buf` before `counted`. */
  private bufChars = 0
  private counted = 0
  /** Text not scanned yet (plus at most a few characters of lookahead). */
  private buf = ""
  private i = 0
  private mode: Mode = "normal"
  /** The brackets open in the current value. */
  private brackets: string[] = []
  /** The start of the word just before the place of the scan. */
  private word = ""
  private commentDepth = 0
  private origin: Origin = START
  private started = false
  private ended = false
  /** The error that ended the stream, once there is one: thrown by every call after it. */
  private failure: { readonly error: unknown } | undefined
  private readonly limits: Limits
  private readonly requireTerminator: boolean

  constructor(
    options: StreamOptions,
    /** What each item becomes (see `ItemReader`). */
    private readonly items: ItemReader<T>,
  ) {
    this.limits = withDefaults(options.limits ?? {})
    this.requireTerminator = options.requireTerminator ?? false
  }

  push(chunk: string): T[] {
    if (this.ended) throw new Error("StreamReader: push() after end()")
    this.throwFailure()
    this.buf += chunk
    if (!this.started && this.buf.length > 0) {
      this.started = true
      if (this.buf.charCodeAt(0) === 0xfeff) {
        this.buf = this.buf.slice(1)
        // The byte order mark is column 1, as in the whole-text parser.
        this.origin = { ...this.origin, offset: 1, column: 2 }
      }
    }
    return this.scan(false)
  }

  /**
   * Throws the error found after the values of the last `push`, if there is
   * one (the next `push` or `end` throws it too).
   */
  throwFailure(): void {
    if (this.failure !== undefined) throw this.failure.error
  }

  /** Scans what is left as if no character followed, and throws the error of an item that ends there. */
  scanRest(): void {
    if (this.failure === undefined) this.scan(true)
    this.throwFailure()
  }

  end(): T[] {
    this.ended = true
    this.throwFailure()
    const out = this.scan(true)
    // Whatever is left has no top-level comma: zero or one value.
    const text = this.done.join("") + this.buf
    checkWellFormed(text, this.origin)
    const rest = new Parser(text, this.origin, this.limits).parseSequence()
    if (rest.length > 0 && this.requireTerminator) {
      const p = locate(text, text.length, this.origin)
      throw new HausSyntaxError("stream ended without ',' after the last value (truncated?)", p.offset, p.line, p.column, "stream-truncated", { expected: "','" })
    }
    out.push(...rest.map((v) => this.items.value(v, text, this.origin)))
    this.buf = ""
    this.done = []
    this.doneLength = this.bufChars = this.counted = 0
    return out
  }

  /**
   * Finds top-level commas. Tracks only what is needed for that: bracket
   * depth, strings and comments. Everything else is checked by the Parser
   * when it parses the piece. An error after values completed in the same
   * text is kept for the next call, so that they come before it.
   */
  private scan(final: boolean): T[] {
    const out: T[] = []
    try {
      this.scanBuffer(final, out)
    } catch (error) {
      this.failure = { error }
      if (out.length === 0) throw error
      return out
    }
    // Move the scanned prefix out of `buf`, so the next chunk is appended to a short string.
    if (this.i > 0) {
      this.done.push(this.buf.slice(0, this.i))
      this.doneLength = this.chars(this.i)
      this.bufChars = 0
      this.counted = 0
      this.buf = this.buf.slice(this.i)
      this.i = 0
    }
    return out
  }

  /**
   * Adds the values completed in the buffer to `out`. The scan passes over what may hold a comma or a bracket that
   * means nothing (strings, comments), and stops where it can't go on: a line break in a string, text after an
   * opening `"""`, a bracket that doesn't close the open one, the `#haus` of a later version at the start of the stream
   * (spec §6, "Items"). The item ends there, with an error.
   */
  private scanBuffer(final: boolean, out: T[]): void {
    // Is the character `n` positions ahead available (or will it never come)?
    const has = (n: number) => final || this.i + n < this.buf.length

    while (this.i < this.buf.length) {
      this.checkLength(this.i)
      const c = this.buf[this.i]!
      switch (this.mode) {
        case "normal":
          if (c === "/") {
            if (!has(1)) return
            const d = this.buf[this.i + 1]
            if (d === "/") this.mode = "line"
            else if (d === "*") {
              this.mode = "comment"
              this.commentDepth = 1
            }
            this.i += d === "/" || d === "*" ? 2 : 1
            this.word = ""
            continue
          }
          if (c === '"') {
            // `x"…"`, where the x is a word of its own: no escapes, and never a block string.
            if (this.word === "x") this.mode = "bytes"
            else {
              if (!has(1) || (this.buf[this.i + 1] === '"' && !has(2))) return
              const block = this.buf.startsWith('"""', this.i)
              this.mode = block ? "opening" : "string"
              if (block) this.i += 2
            }
            this.i++
            this.word = ""
            continue
          }
          if (c === "{" || c === "[" || c === "(") this.brackets.push(c)
          else if (c === "}" || c === "]" || c === ")") {
            if (this.brackets.pop() !== OPENING[c]) this.endEarly()
          } else if (c === "," && this.brackets.length === 0) {
            this.word = ""
            out.push(this.cut())
            continue
          }
          // A stream of a later version (spec §10): nothing after its `#haus` is read by this one's rules.
          if (c === "s" && this.origin.line === 1 && this.origin.offset <= 1 && this.doneLength + this.i === 4 && this.scanned(this.i + 1) === "#haus") this.endEarly()
          // Only whether the word before a quote is `x` matters: two characters of it are enough.
          this.word = /[A-Za-z0-9_]/.test(c) ? (this.word + c).slice(0, 2) : ""
          this.i++
          continue

        case "line":
          if (c === "\n") this.mode = "normal"
          this.i++
          continue

        case "comment":
          if (c === "/" || c === "*") {
            if (!has(1)) return
            if (this.buf.startsWith("/*", this.i)) {
              this.commentDepth++
              this.i += 2
              continue
            }
            if (this.buf.startsWith("*/", this.i)) {
              if (--this.commentDepth === 0) this.mode = "normal"
              this.i += 2
              continue
            }
          }
          this.i++
          continue

        case "string":
        case "bytes":
          if (c === "\\" && this.mode === "string") {
            if (!has(1)) return
            // The backslash takes the next character with it, but for a line break.
            this.i += this.buf[this.i + 1] === "\n" ? 1 : 2
            continue
          }
          if (c === "\n") this.endEarly()
          if (c === '"') this.mode = "normal"
          this.i++
          continue

        case "opening":
          // The rest of the line of an opening `"""`: spaces and tabs.
          if (c === "\r") {
            if (!has(1)) return
            if (this.buf[this.i + 1] !== "\n") this.endEarly()
          } else if (c === "\n") this.mode = "block"
          else if (c !== " " && c !== "\t") {
            if (c >= "\ud800" && c <= "\udbff" && !has(1)) return // the other half of the character is to come
            this.endEarly()
          }
          this.i++
          continue

        case "block":
          if (c === "\\") {
            if (!has(1)) return
            this.i += 2
            continue
          }
          if (c === '"') {
            if (!has(1) || (this.buf[this.i + 1] === '"' && !has(2))) return
            if (this.buf.startsWith('"""', this.i)) {
              this.mode = "normal"
              this.i += 3
              continue
            }
          }
          this.i++
          continue
      }
    }
    // What was read belongs to the item, whatever comes: an invalid byte after more than the limit comes too late.
    this.checkLength(this.buf.length)
  }

  /** Fails when the item has more characters before `buf[end]` than the limit. */
  private checkLength(end: number): void {
    if (this.chars(end) > this.limits.maxTextLength) throw textTooLong(this.limits.maxTextLength, this.origin)
  }

  /** Parse the piece before the comma at `i` and drop it from the buffer. */
  private cut(): T {
    const text = this.scanned(this.i + 1) // including the comma
    // With its comma, so an empty item fails as in the whole text: "found ','".
    checkWellFormed(text, this.origin)
    const value = this.items.text(text, this.origin, this.limits)
    this.origin = locate(text, text.length, this.origin)
    this.buf = this.buf.slice(this.i + 1)
    this.i = 0
    this.done = []
    this.doneLength = this.bufChars = this.counted = 0
    return value
  }

  /**
   * Characters (code points, spec §7) of the current value up to `buf[end]`.
   * A low surrogate isn't one: it is the second half of a character. Counted
   * once per position, also when a pair is split between chunks.
   */
  private chars(end: number): number {
    for (; this.counted < end; this.counted++) {
      const u = this.buf.charCodeAt(this.counted)
      if (u < 0xdc00 || u > 0xdfff) this.bufChars++
    }
    return this.doneLength + this.bufChars
  }

  /** The current value's text up to `buf[end]` (exclusive). */
  private scanned(end: number): string {
    return this.done.join("") + this.buf.slice(0, end)
  }

  /** The scan stops at the character at `i`: the item ends there, and has an error, which the parser words. */
  private endEarly(): never {
    const text = this.scanned(this.i + (this.buf.codePointAt(this.i)! > 0xffff ? 2 : 1))
    checkWellFormed(text, this.origin)
    new Parser(text, this.origin, this.limits).parseSingle()
    const p = locate(text, text.length - 1, this.origin)
    throw new HausSyntaxError(`unexpected '${quoteText(this.buf[this.i]!)}'`, p.offset, p.line, p.column, "unexpected-closer", { found: `'${quoteText(this.buf[this.i]!)}'` })
  }
}

/**
 * Incremental reader: feed text chunks with `push`, receive every value that
 * has been completed (terminated by a top-level comma). Call `end` once the
 * input is exhausted to receive the last value if it had no trailing comma.
 *
 * Chunks can be split anywhere: inside strings, escapes, comments or `"""`.
 * Memory use is bounded by the largest single value, not the whole stream.
 *
 * Values come before the error of a later one, however the text is cut: when
 * a chunk completes values and then has an error, `push` returns the values,
 * and the next call throws the error (`throwFailure` throws it at once). After
 * an error the reader only throws it again.
 */
export class StreamReader extends ItemStreamReader<Value> {
  constructor(options: StreamOptions = {}) {
    super(options, VALUES)
  }
}

/**
 * The first item of a whole text that is longer than the text limit, as the
 * error that a stream reader gives for it (spec §7.2, "A text given whole");
 * undefined where the scan finds none before it stops at an error.
 */
export const overlongItem = (text: string, limits: Limits): HausSyntaxError | undefined => {
  if (text.length <= limits.maxTextLength) return undefined
  try {
    const reader = new ItemStreamReader<void>({ limits }, { text: () => undefined, value: () => undefined })
    reader.push(text)
    reader.throwFailure()
    reader.end()
  } catch (e) {
    if (e instanceof HausSyntaxError && e.code === "text-too-long") return e
  }
  return undefined
}

/** The items of a whole text, each made by `read` (item `i`) before the next is parsed: an error of one comes before those of later ones (spec §6). */
export const wholeItems = <T>(text: string, limits: Limits, read: (value: Value, i: number) => T): T[] => {
  let i = 0
  if (text.length <= limits.maxTextLength && unpairedSurrogate(text) < 0) return Array.from(new Parser(text, START, limits).sequence(), (v) => read(v, i++))
  const reader = new ItemStreamReader<T>({ limits }, { text: (item, origin) => read(new Parser(item, origin, limits).parseSingle(), i++), value: (v) => read(v, i++) })
  const out = reader.push(text)
  reader.throwFailure()
  return [...out, ...reader.end()]
}

export type ChunkSource =
  | AsyncIterable<string | Uint8Array>
  | Iterable<string | Uint8Array>
  | ReadableStream<string | Uint8Array>

/**
 * Parse a stream of haus values as they arrive. Accepts a fetch body, a Node
 * stream, or any (async) iterable of string / UTF-8 byte chunks.
 *
 *   for await (const event of parseStream(response.body!)) { ... }
 */
export async function* parseStream(source: ChunkSource, options: StreamOptions = {}): AsyncGenerator<Value, void, undefined> {
  yield* readStream(source, options, VALUES)
}

/** `parseStream`, each item made by `items` (see `ItemReader`). */
export async function* readStream<T>(source: ChunkSource, options: StreamOptions, items: ItemReader<T>): AsyncGenerator<T, void, undefined> {
  const reader = new ItemStreamReader(options, items)
  try {
    for await (const text of texts(source)) {
      yield* reader.push(text)
      // Before waiting for more input, which may never come.
      reader.throwFailure()
    }
  } catch (e) {
    // What waited for the next character sees that an invalid byte is none: an item may end there with an error of its own (spec §6).
    if (errorCode(e) === "invalid-utf8") reader.scanRest()
    throw e
  }
  yield* reader.end()
}

const NO_BYTES = new Uint8Array(0)

/**
 * The chunks of a source as text, UTF-8 decoded as they arrive. For bytes
 * that aren't UTF-8 the text before them is given first, then the decoder's
 * error: what that text completes comes before the error, however the bytes
 * are cut into chunks.
 */
export async function* texts(source: ChunkSource): AsyncGenerator<string, void, undefined> {
  // ignoreBOM: the reader skips a byte order mark at the start; the decoder must not remove one too.
  const decoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true })
  /** The first bytes of a character whose last ones are in the next chunk: the decoder has them. */
  let held: Uint8Array = NO_BYTES
  for await (const chunk of chunks(source)) {
    if (typeof chunk === "string") {
      yield chunk
      continue
    }
    let text: string
    try {
      text = decodingUtf8(() => decoder.decode(chunk, { stream: true }))
    } catch (error) {
      yield textBeforeError(concat(held, chunk))
      throw error
    }
    held = unfinished(concat(held, chunk.subarray(-3)))
    yield text
  }
  yield decodingUtf8(() => decoder.decode())
}

const concat = (a: Uint8Array, b: Uint8Array): Uint8Array => {
  if (a.length === 0) return b
  const out = new Uint8Array(a.length + b.length)
  out.set(a)
  out.set(b, a.length)
  return out
}

/** The start of a character at the end of `bytes`, its last bytes missing: at most three bytes, copied. */
const unfinished = (bytes: Uint8Array): Uint8Array => {
  for (let n = 1; n <= 3 && n <= bytes.length; n++) {
    const b = bytes[bytes.length - n]!
    if (b < 0x80) return NO_BYTES
    if (b >= 0xc0) return (b >= 0xf0 ? 4 : b >= 0xe0 ? 3 : 2) > n ? bytes.slice(-n) : NO_BYTES
  }
  return NO_BYTES
}

/** The text of `bytes`, which aren't UTF-8, before the first ones that aren't: the longest part the decoder takes. */
const textBeforeError = (bytes: Uint8Array): string => {
  const decoded = (length: number): string | undefined => {
    try {
      return new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(bytes.subarray(0, length), { stream: true })
    } catch {
      return undefined
    }
  }
  let [fits, tooLong] = [0, bytes.length]
  while (tooLong - fits > 1) {
    const middle = (fits + tooLong) >> 1
    if (decoded(middle) === undefined) tooLong = middle
    else fits = middle
  }
  return decoded(fits)!
}

/** The chunks of a source, whatever its kind. A web stream that isn't read to its end is cancelled, as `for await` does: it may hold a connection. */
export async function* chunks(source: ChunkSource): AsyncGenerator<string | Uint8Array> {
  if (typeof ReadableStream !== "undefined" && source instanceof ReadableStream) {
    // Not every browser supports async iteration of ReadableStream yet.
    const r = source.getReader()
    let ended = false
    try {
      for (;;) {
        const { done, value } = await r.read()
        ended = done
        if (done) return
        yield value
      }
    } finally {
      // Not waited for: the error or the values read so far are there already.
      if (!ended) r.cancel().catch(() => {})
      r.releaseLock()
    }
  }
  yield* source as AsyncIterable<string | Uint8Array>
}
