/** Changes to a text, as UTF-16 offsets, all into the text before any of them. */
import type { ImportEdit } from "@haus-fmt/haus/internal"

export type Edit = ImportEdit

export const insert = (at: number, newText: string): Edit => ({ start: at, end: at, newText })

const inOrder = (edits: readonly Edit[]): Edit[] => [...edits].sort((a, b) => a.start - b.start || a.end - b.end)

/** The text after `edits`, which don't overlap. */
export function applyEdits(text: string, edits: readonly Edit[]): string {
  const out: string[] = []
  let at = 0
  for (const e of inOrder(edits)) {
    out.push(text.slice(at, e.start), e.newText)
    at = e.end
  }
  return out.join("") + text.slice(at)
}

/** `edits` without those that overlap one before them. */
export function withoutOverlaps(edits: readonly Edit[]): Edit[] {
  let end = -1
  return inOrder(edits).filter((e) => {
    if (e.start < end) return false
    end = Math.max(e.end, e.start)
    return true
  })
}

/** Where `offset` is after `edits`. */
export const moved = (offset: number, edits: readonly Edit[]): number =>
  edits.reduce((at, e) => (e.end <= offset ? at + e.newText.length - (e.end - e.start) : at), offset)
