/** The suites' texts that aren't UTF-8 (test-suite/README.md), for a reader of JavaScript strings. */

/** The length of the UTF-8 sequence a lead byte starts; 0 if it starts none. */
const width = (b: number): number => (b < 0x80 ? 1 : b >= 0xc2 && b <= 0xdf ? 2 : b >= 0xe0 && b <= 0xef ? 3 : b >= 0xf0 && b <= 0xf4 ? 4 : 0)
const strict = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true })
const decoded = (bytes: Uint8Array): string | undefined => {
  try {
    return strict.decode(bytes)
  } catch {
    return undefined
  }
}
/**
 * A `data` byte string as a JavaScript string (test-suite/README.md): each
 * byte that isn't part of a well-formed UTF-8 sequence as an unpaired
 * surrogate, U+DC00 plus the byte, which the checker rejects as `invalid-utf8`.
 */
export const hostText = (bytes: Uint8Array): string => {
  let out = ""
  for (let i = 0; i < bytes.length; ) {
    const n = width(bytes[i]!)
    const char = n > 0 && i + n <= bytes.length ? decoded(bytes.subarray(i, i + n)) : undefined
    out += char ?? String.fromCharCode(0xdc00 + bytes[i]!)
    i += char === undefined ? 1 : n
  }
  return out
}
