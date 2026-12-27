/**
 * The line and column of an error of a value read from text (spec §8): the
 * error has the value's path (`$.items[2].price`), and the text is read once
 * more, down that path only, to where the value stands in it. That happens
 * after a failure, so reading a text without an error costs nothing for it.
 * The place is the one a check reports for the same error (check.ts): a
 * field that a closed record doesn't list at its key, a missing field at the
 * record's `{`, any other error at the first character of the value.
 */
import { locate, START, type ErrorCode, type Origin, type Path, type Position } from "./errors.js"
import { readValue, withDefaults, type Limits } from "./parser.js"
import { ARGS, ARRAY, CLOSE_ARGS, CLOSE_ARRAY, NO_PAYLOAD, PAYLOAD_RECORD, Reader, RECORD, VARIANT } from "./reader.js"

/**
 * The offset of the value at `path`, which `r` is in front of; of the
 * innermost value on the way to it where the path leads on into none. One
 * pass: what is not on the path is read and dropped.
 */
const offsetOf = (r: Reader, path: Path, code: ErrorCode): number => {
  /** Whether item `n` of the open list was found: `r` is then in front of it. */
  const toItem = (n: number, close: number): boolean => {
    for (let i = 0; r.more(close); i++) {
      if (i === n) return true
      readValue(r)
      r.endItem(close)
    }
    return false
  }
  /** Whether the open record has the field `name`: `r` is then in front of its value. */
  const toField = (name: string): boolean => {
    for (let key = r.key(); key !== undefined; key = r.key()) {
      if (key === name) return true
      readValue(r)
      r.endField()
    }
    return false
  }
  for (let i = 0; ;) {
    const at = r.pos
    const kind = r.next()
    const step = path[i]
    if (step === undefined && !(code === "missing-field" && kind === VARIANT)) return at
    if (kind === RECORD && typeof step === "string") {
      r.openRecord()
      if (!toField(step)) return at
      if (++i === path.length && code === "unknown-field") return r.keyStart
    } else if (kind === ARRAY && typeof step === "number") {
      r.openList()
      if (!toItem(step, CLOSE_ARRAY)) return at
      i++
    } else if (kind === VARIANT) {
      const payload = r.payload(r.tag())
      if (payload === NO_PAYLOAD) return at
      if (typeof step === "number") {
        // `Tag { … }` has one argument, the record.
        if (payload === ARGS ? !toItem(step, CLOSE_ARGS) : payload !== PAYLOAD_RECORD || step !== 0) return at
        i++
      }
      // Else a record case, whose fields are the variant's own in a path: on to the record.
    } else return at
  }
}

/**
 * Where the error `code` at `path` is in `text`, which starts at `origin`
 * and was read within `limits`: its one value's, or for the text of a stream
 * (`items`) the value's that the path's first step counts. Undefined when
 * the text doesn't lead there, as one that isn't haus.
 */
export const placeInText = (text: string, path: Path, code: ErrorCode, limits: Partial<Limits> = {}, origin: Origin = START, items = false): Position | undefined => {
  // Not one value: at the end of the input (spec §8).
  if (code === "not-one-value") return locate(text, text.length, origin)
  try {
    const r = new Reader(text, origin, withDefaults(limits))
    r.begin()
    const [index] = items ? path : []
    if (typeof index === "number") {
      for (let i = 0; i < index; i++) {
        readValue(r)
        if (!r.nextTop()) return undefined
      }
    }
    return locate(text, offsetOf(r, items ? path.slice(1) : path, code), origin)
  } catch {
    // The error is reported without a place, never replaced by one of looking for it (a small stack, say).
    return undefined
  }
}
