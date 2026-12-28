/** Small texts with a marked cursor. */
import { applyEdits, type Typed } from "../src/index.js"

/** `text` without its `|`, and where it was. */
export const cursor = (marked: string): readonly [text: string, offset: number] => {
  const offset = marked.indexOf("|")
  if (offset < 0 || marked.includes("|", offset + 1)) throw new Error(`one cursor, please: ${marked}`)
  return [marked.replace("|", ""), offset]
}

/** The text after a typing change, its cursor marked. */
export const after = (text: string, offset: number, typed: Typed | undefined): string => {
  const edits = typed?.edits ?? []
  // Without a cursor of its own, a change before the cursor moves it.
  const at = typed?.cursor ?? edits.reduce((o, e) => (e.end <= offset ? o + e.newText.length - (e.end - e.start) : o), offset)
  const changed = applyEdits(text, edits)
  return `${changed.slice(0, at)}|${changed.slice(at)}`
}
