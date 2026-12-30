/** Host strings in the lines of the runners: hex of a form that can hold an unpaired surrogate. */

/** Text as hex of its generalized UTF-8 (WTF-8): a lone surrogate is the three bytes UTF-8 would give it. */
export function wtf8Hex(s: string): string {
  const out: number[] = []
  for (const ch of s) {
    const c = ch.codePointAt(0)!
    if (c < 0x80) out.push(c)
    else if (c < 0x800) out.push(0xc0 | (c >> 6), 0x80 | (c & 63))
    else if (c < 0x10000) out.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63))
    else out.push(0xf0 | (c >> 18), 0x80 | ((c >> 12) & 63), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63))
  }
  return Buffer.from(out).toString("hex")
}

/** The text of generalized UTF-8 in hex (wtf8Hex's inverse; well-formed input assumed). */
export function fromWtf8Hex(hex: string): string {
  const b = Buffer.from(hex, "hex")
  let s = ""
  for (let i = 0; i < b.length; ) {
    const x = b[i]!
    let c: number
    if (x < 0x80) (c = x), (i += 1)
    else if (x < 0xe0) (c = ((x & 31) << 6) | (b[i + 1]! & 63)), (i += 2)
    else if (x < 0xf0) (c = ((x & 15) << 12) | ((b[i + 1]! & 63) << 6) | (b[i + 2]! & 63)), (i += 3)
    else (c = ((x & 7) << 18) | ((b[i + 1]! & 63) << 12) | ((b[i + 2]! & 63) << 6) | (b[i + 3]! & 63)), (i += 4)
    s += String.fromCodePoint(c)
  }
  return s
}

/** Text as hex of its UTF-16 code units, big-endian: what a host string holds, lone surrogates included. */
export function utf16Hex(s: string): string {
  let out = ""
  for (let i = 0; i < s.length; i++) out += s.charCodeAt(i).toString(16).padStart(4, "0")
  return out
}

export function fromUtf16Hex(hex: string): string {
  let s = ""
  for (let i = 0; i < hex.length; i += 4) s += String.fromCharCode(parseInt(hex.slice(i, i + 4), 16))
  return s
}
