/**
 * The JavaScript side of the experiment: loads one of the WebAssembly
 * modules (dist/*.wasm), passes inputs in and reads results out of its
 * linear memory. No wasm-bindgen: the module's exports take lengths and
 * flags and leave their results in buffers it owns (src/lib.rs).
 *
 * Inputs: a JS string is written with TextEncoder.encodeInto (UTF-8, always
 * well formed once the string is: the TypeScript parser's own check, an
 * unpaired surrogate is `invalid-utf8`, is done first with isWellFormed);
 * bytes are copied as they are and checked to be UTF-8 inside.
 *
 * Results: the tape (Uint32Array over memory, no copy), texts (decoded with
 * TextDecoder), floats (a Float64Array copied out), errors (code, line,
 * column).
 */
import { readFileSync } from "node:fs"
import { uncheckedArr, uncheckedBytes, uncheckedNum, uncheckedRec, uncheckedStr, uncheckedVariant, type Value } from "@haus-fmt/haus/internal"

const VALIDATE_UTF8 = 1
const UTF16 = 2
const ONE_VALUE = 4

const K_NUM_SRC = 0
const K_NUM_ARENA = 1
const K_STR_SRC = 2
const K_STR_ARENA = 3
const K_BYTES = 4
const K_ARR = 5
const K_REC = 6
const K_VAR = 7

interface Exports {
  readonly memory: WebAssembly.Memory
  input_ptr(cap: number): number
  paths_ptr(cap: number): number
  info_ptr(): number
  tape_ptr(): number
  tape_len(): number
  arena_ptr(): number
  out_ptr(): number
  floats_ptr(): number
  found_ptr(): number
  noop(len: number): number
  parse(len: number, flags: number): number
  parse_ref(len: number, flags: number): number
  canonical(len: number, flags: number): number
  hash(len: number, flags: number): number
  to_haus_json(len: number, flags: number): number
  lookup(len: number): number
  geometry_floats(len: number, flags: number): number
  stream_geometry_floats(len: number, flags: number): number
}

export interface WasmError {
  readonly code: string
  readonly line: number
  readonly column: number
}

/** A path into a value: keys (of records, and of the record of `Tag { … }`) and indexes (of arrays and arguments). */
export type Path = readonly (string | number)[]

const encoder = new TextEncoder()
const decoder = new TextDecoder("utf-8", { fatal: false })

/** ASCII bytes as a string (short texts: faster than TextDecoder). */
const ascii = (b: Uint8Array, at: number, len: number): string => {
  let s = ""
  for (let i = at; i < at + len; i++) s += String.fromCharCode(b[i]!)
  return s
}

/** The paths, encoded for `lookup` (see src/lib.rs): segments separated by 0xFF, paths by 0xFD, an index as 0xFE and its digits. */
export const encodePaths = (paths: readonly Path[]): Uint8Array => {
  const parts: number[] = []
  paths.forEach((p, i) => {
    if (i > 0) parts.push(0xfd)
    p.forEach((seg, j) => {
      if (j > 0) parts.push(0xff)
      if (typeof seg === "number") parts.push(0xfe, ...encoder.encode(String(seg)))
      else parts.push(...encoder.encode(seg))
    })
  })
  return Uint8Array.from(parts)
}

export class HausWasm {
  readonly name: string
  readonly #x: Exports
  #buffer: ArrayBuffer | undefined
  #u8 = new Uint8Array(0)
  #u32 = new Uint32Array(0)
  #inPtr = 0
  #inCap = 0
  #pathsPtr = 0
  #pathsCap = 0
  /** The text of the last `write`, and whether it was ASCII (set by `parse`). */
  #text = ""

  private constructor(name: string, x: Exports) {
    this.name = name
    this.#x = x
  }

  static load(name: string, file: string): HausWasm {
    const module = new WebAssembly.Module(readFileSync(file))
    const instance = new WebAssembly.Instance(module, {})
    return new HausWasm(name, instance.exports as unknown as Exports)
  }

  /** Views over memory, again after it grew. */
  #views(): void {
    const b = this.#x.memory.buffer
    if (b !== this.#buffer) {
      this.#buffer = b
      this.#u8 = new Uint8Array(b)
      this.#u32 = new Uint32Array(b)
    }
  }

  #reserve(cap: number): void {
    if (cap > this.#inCap) {
      this.#inPtr = this.#x.input_ptr(cap)
      this.#inCap = cap
    }
    this.#views()
  }

  /** Copy a JS string in (UTF-8): its length in bytes. An unpaired surrogate (no UTF-8 form) throws. */
  write(text: string): number {
    if (!text.isWellFormed()) throw new Error("invalid-utf8: an unpaired surrogate")
    this.#reserve(text.length * 3)
    this.#text = text
    return encoder.encodeInto(text, this.#u8.subarray(this.#inPtr, this.#inPtr + this.#inCap)).written
  }

  /** Copy bytes in, as they are (an export then checks they are UTF-8: pass `bytes: true`). */
  writeBytes(bytes: Uint8Array): number {
    this.#reserve(bytes.length)
    this.#u8.set(bytes, this.#inPtr)
    this.#text = ""
    return bytes.length
  }

  /** The cost of one call into the module. */
  noop(len: number): number {
    return this.#x.noop(len)
  }

  /** The error of the last failed export. */
  error(): WasmError {
    this.#views()
    const info = this.#x.info_ptr() >>> 2
    const u32 = this.#u32
    return { code: ascii(this.#u8, u32[info + 1]!, u32[info + 2]!), line: u32[info + 4]!, column: u32[info + 5]! }
  }

  #flags(bytes: boolean): number {
    return bytes ? VALIDATE_UTF8 : 0
  }

  /** Check the input (written before, `len` bytes) is one valid haus value, with the tape parser: undefined, or the error. */
  check(len: number, bytes = false, one = true): WasmError | undefined {
    return this.#x.parse(len, this.#flags(bytes) | (one ? ONE_VALUE : 0)) < 0 ? this.error() : undefined
  }

  /** The same with rust/haus (`haus::parse_one`, building its Value tree inside). */
  checkRef(len: number, bytes = false): WasmError | undefined {
    return this.#x.parse_ref(len, this.#flags(bytes)) < 0 ? this.error() : undefined
  }

  /** Parse the input into the tape only (nothing crosses back but the count): -1 on an error. */
  parseTape(len: number, bytes = false, utf16 = true): number {
    return this.#x.parse(len, this.#flags(bytes) | ONE_VALUE | (utf16 ? UTF16 : 0))
  }

  /**
   * Parse the input written from `text` (or bytes, whose text is `text`)
   * into a TypeScript `Value`, the same tree `parse` of @haus-fmt/haus
   * gives: the tape is parsed in WebAssembly, the tree built here. Throws
   * the error's code.
   */
  parse(len: number, text: string = this.#text, bytes = false): Value {
    if (this.#x.parse(len, this.#flags(bytes) | ONE_VALUE | UTF16) < 0) throw new Error(this.error().code)
    return this.#build(text, 1)[0]!
  }

  /** Every top-level value (`parseAll`). */
  parseAll(len: number, text: string = this.#text, bytes = false): Value[] {
    const n = this.#x.parse(len, this.#flags(bytes) | UTF16)
    if (n < 0) throw new Error(this.error().code)
    return this.#build(text, n)
  }

  /** The `count` top-level Value trees of the tape of the last `parse` (with UTF16), whose input was `text`. */
  #build(text: string, count: number): Value[] {
    this.#views()
    const x = this.#x
    const words = new Uint32Array(this.#buffer!, x.tape_ptr(), x.tape_len())
    const u8 = this.#u8
    const arena = x.arena_ptr()
    let i = 0
    const textAt = (): string => {
      const w = words[i]! & 15
      const at = words[i + 1]!
      const len = words[i + 2]!
      i += 3
      return w === K_STR_SRC ? text.slice(at, at + len) : decoder.decode(u8.subarray(arena + at, arena + at + len))
    }
    const node = (): Value => {
      const w = words[i]!
      switch (w & 15) {
        case K_NUM_SRC: {
          const at = words[i + 1]!
          const v = uncheckedNum(text.slice(at, at + words[i + 2]!))
          i += 3
          return v
        }
        case K_NUM_ARENA: {
          const v = uncheckedNum(ascii(u8, arena + words[i + 1]!, words[i + 2]!))
          i += 3
          return v
        }
        case K_STR_SRC:
        case K_STR_ARENA:
          return uncheckedStr(textAt())
        case K_BYTES: {
          const at = arena + words[i + 1]!
          const v = uncheckedBytes(u8.slice(at, at + words[i + 2]!))
          i += 3
          return v
        }
        case K_ARR: {
          const n = w >>> 4
          i += 2
          const items: Value[] = new Array(n)
          for (let k = 0; k < n; k++) items[k] = node()
          return uncheckedArr(items)
        }
        case K_REC: {
          const n = w >>> 4
          i += 2
          const fields = new Map<string, Value>()
          for (let k = 0; k < n; k++) {
            const key = textAt()
            fields.set(key, node())
          }
          return uncheckedRec(fields)
        }
        case K_VAR: {
          const n = w >>> 4
          const at = words[i + 2]!
          const tag = text.slice(at, at + words[i + 3]!)
          i += 4
          if (n === 0) return uncheckedVariant(tag)
          const args: Value[] = new Array(n)
          for (let k = 0; k < n; k++) args[k] = node()
          return uncheckedVariant(tag, args)
        }
        default:
          throw new Error(`tape: unknown node ${w}`)
      }
    }
    const out: Value[] = new Array(count)
    for (let k = 0; k < count; k++) out[k] = node()
    return out
  }

  /**
   * A floor, not a haus mapping: the one value as plain JS objects, the
   * cheapest tree JavaScript can hold (a record as an object, an array as
   * an array, a number as a JS number, a string as a string, a bare tag as
   * its name, another variant as `{ _tag, _args }`). What JSON.parse builds,
   * from the tape: how close building JS values from WebAssembly can get to it.
   */
  parseLoose(len: number, text: string = this.#text): unknown {
    if (this.#x.parse(len, ONE_VALUE | UTF16) < 0) throw new Error(this.error().code)
    this.#views()
    const x = this.#x
    const words = new Uint32Array(this.#buffer!, x.tape_ptr(), x.tape_len())
    const u8 = this.#u8
    const arena = x.arena_ptr()
    let i = 0
    const node = (): unknown => {
      const w = words[i]!
      const at = words[i + 1]!
      const len = words[i + 2]!
      switch (w & 15) {
        case K_NUM_SRC: i += 3; return Number(text.slice(at, at + len))
        case K_NUM_ARENA: i += 3; return Number(ascii(u8, arena + at, len))
        case K_STR_SRC: i += 3; return text.slice(at, at + len)
        case K_STR_ARENA: i += 3; return decoder.decode(u8.subarray(arena + at, arena + at + len))
        case K_BYTES: i += 3; return u8.slice(arena + at, arena + at + len)
        case K_ARR: {
          const n = w >>> 4
          i += 2
          const items: unknown[] = new Array(n)
          for (let k = 0; k < n; k++) items[k] = node()
          return items
        }
        case K_REC: {
          const n = w >>> 4
          i += 2
          const o: Record<string, unknown> = {}
          for (let k = 0; k < n; k++) {
            const ka = words[i + 1]!
            const kl = words[i + 2]!
            const key = (words[i]! & 15) === K_STR_SRC ? text.slice(ka, ka + kl) : decoder.decode(u8.subarray(arena + ka, arena + ka + kl))
            i += 3
            o[key] = node()
          }
          return o
        }
        default: {
          const n = w >>> 4
          const t = words[i + 2]!
          const tag = text.slice(t, t + words[i + 3]!)
          i += 4
          if (n === 0) return tag
          const args: unknown[] = new Array(n)
          for (let k = 0; k < n; k++) args[k] = node()
          return { _tag: tag, _args: args }
        }
      }
    }
    return node()
  }

  /** The output text of the last `canonical`, `hash` or `toHausJson`. */
  #out(): string {
    this.#views()
    const info = this.#x.info_ptr() >>> 2
    const at = this.#x.out_ptr()
    return decoder.decode(this.#u8.subarray(at, at + this.#u32[info + 6]!))
  }

  /** The canonical form (rust/haus), as a JS string. Throws the error's code. */
  canonical(len: number, bytes = false): string {
    if (this.#x.canonical(len, this.#flags(bytes)) < 0) throw new Error(this.error().code)
    return this.#out()
  }

  /** The canonical form computed, but left in WebAssembly memory (its length in bytes): no copy out. */
  canonicalInside(len: number, bytes = false): number {
    if (this.#x.canonical(len, this.#flags(bytes)) < 0) throw new Error(this.error().code)
    this.#views()
    return this.#u32[(this.#x.info_ptr() >>> 2) + 6]!
  }

  /** The hash (SHA-256 of the canonical form, rust/haus with sha2), 64 hex digits. */
  hash(len: number, bytes = false): string {
    if (this.#x.hash(len, this.#flags(bytes)) < 0) throw new Error(this.error().code)
    return this.#out()
  }

  /** Self-describing JSON (spec §16.2, rust/haus), as a JS string. */
  toHausJson(len: number, bytes = false): string {
    if (this.#x.to_haus_json(len, this.#flags(bytes)) < 0) throw new Error(this.error().code)
    return this.#out()
  }

  /**
   * After `parseTape(len, bytes, false)` (byte offsets): the values at
   * `paths` (encoded by `encodePaths`, `count` of them), each a scalar
   * Value or undefined (no such place, or a container).
   */
  lookup(encoded: Uint8Array, count: number): (Value | undefined)[] {
    const x = this.#x
    if (encoded.length > this.#pathsCap) {
      this.#pathsPtr = x.paths_ptr(encoded.length)
      this.#pathsCap = encoded.length
    }
    this.#views()
    this.#u8.set(encoded, this.#pathsPtr)
    const n = x.lookup(encoded.length)
    this.#views()
    if (n !== count) throw new Error(`lookup: ${n} paths, expected ${count}`)
    const u32 = this.#u32
    const u8 = this.#u8
    const found = x.found_ptr() >>> 2
    const tape = x.tape_ptr() >>> 2
    const arena = x.arena_ptr()
    const input = this.#inPtr
    const asciiInput = this.#text !== "" && u32[(x.info_ptr() >>> 2)]! === 1
    const out: (Value | undefined)[] = new Array(n)
    for (let k = 0; k < n; k++) {
      const node = u32[found + k]!
      if (node === 0xffffffff) {
        out[k] = undefined
        continue
      }
      const w = u32[tape + node]!
      const kind = w & 15
      const at = u32[tape + node + 1]!
      const len = u32[tape + node + 2]!
      const fromInput = (): string => (asciiInput ? this.#text.slice(at, at + len) : decoder.decode(u8.subarray(input + at, input + at + len)))
      switch (kind) {
        case K_NUM_SRC: out[k] = uncheckedNum(fromInput()); break
        case K_NUM_ARENA: out[k] = uncheckedNum(ascii(u8, arena + at, len)); break
        case K_STR_SRC: out[k] = uncheckedStr(fromInput()); break
        case K_STR_ARENA: out[k] = uncheckedStr(decoder.decode(u8.subarray(arena + at, arena + at + len))); break
        case K_BYTES: out[k] = uncheckedBytes(u8.slice(arena + at, arena + at + len)); break
        case K_VAR: {
          const t = u32[tape + node + 2]!
          const tl = u32[tape + node + 3]!
          out[k] = w >>> 4 === 0 ? uncheckedVariant(asciiInput ? this.#text.slice(t, t + tl) : ascii(u8, input + t, tl)) : undefined
          break
        }
        default: out[k] = undefined
      }
    }
    return out
  }

  /** Parse (one record, or with `stream` a stream of them) and every number in the field `geometry`, in order, as one Float64Array (copied out). Throws the error's code. */
  geometryFloats(len: number, bytes = false, stream = false): Float64Array {
    const n = stream ? this.#x.stream_geometry_floats(len, this.#flags(bytes)) : this.#x.geometry_floats(len, this.#flags(bytes))
    if (n === -1) throw new Error(this.error().code)
    if (n < 0) throw new Error("no field geometry")
    this.#views()
    const at = this.#x.floats_ptr()
    return new Float64Array(this.#buffer!, at, n).slice()
  }
}
