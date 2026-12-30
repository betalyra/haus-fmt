/** Words that are wrong by themselves, with the code that spec/errors.haus gives each (spec/README.md §3, §4, §7). */
import { Array, String } from "effect"

export interface WrongWord {
  readonly text: string
  readonly code: string
  /** It takes in all that follows, so the text ends with it. */
  readonly toTheEnd?: true
}

const of = (code: string, texts: ReadonlyArray<string>): ReadonlyArray<WrongWord> => Array.map(texts, (text) => ({ code, text }))
const open = (code: string, texts: ReadonlyArray<string>): ReadonlyArray<WrongWord> => Array.map(texts, (text) => ({ code, text, toTheEnd: true }))

const digits = (n: number): string => String.repeat(n)("9")
const [NUL, ESCAPE, DELETE, C1, BIDI, ISOLATE] = ["\u0000", "\u001B", "\u007F", "\u0085", "\u202E", "\u2066"]

export const WRONG_WORDS: ReadonlyArray<WrongWord> = [
  ...of("invalid-number", ["007", "-01", "1.", ".5", "1_", "1__0", "0x", "0xg", "0b2", "1e", "1e+", "1.5.2", "1a", "+1", "-", "--1", "0X1"]),
  ...of("number-too-long", [digits(1001), `-${digits(1000)}`, `0x${String.repeat(830)("f")}`]),
  ...of("exponent-too-large", ["1e6145", "1e-6145", `1e${digits(30)}`]),
  ...of("null-literal", ["null"]),
  ...of("boolean-literal", ["true", "false"]),
  ...of("bare-identifier", ["foo", "_", "nulls", "xa"]),
  ...of("invalid-escape", ['"\\q"', '"\\/"', '"\\\n"']),
  ...of("invalid-unicode-escape", ['"\\u0041"', '"\\u{}"', '"\\u{D800}"', '"\\u{DFFF}"', '"\\u{110000}"', '"\\u{0000041}"', '"\\u{4g}"']),
  ...of("control-character", [`"${NUL}"`, `"${ESCAPE}"`, `"${DELETE}"`, `"${C1}"`, '"\t"', '"\r\n"', `"""\n${ESCAPE}\n"""`, `/* ${ESCAPE} */ 1`]),
  ...of("bidi-control", [`"${BIDI}"`, `"${ISOLATE}"`, `"""\n${BIDI}\n"""`, `/* ${BIDI} */ 1`, `// ${ISOLATE}\n1`]),
  ...of("string-line-break", ['"\n"', '"a\nb"']),
  ...of("bytes-odd-digits", ['x"0"', 'x"0 0"', 'x"abc"']),
  ...of("bytes-not-hex", ['x"zz"', 'x"00\n"', 'x"00,"']),
  ...of("block-string-opening", ['"""a\n"""', '""" """']),
  ...of("block-string-closing", ['"""\na"""', '"""\n\\n """']),
  ...of("block-string-indent", ['"""\na\n  """', '"""\n \ta\n\t"""']),
  ...of("lone-carriage-return", ["\r1", "/* \r */ 1", "// a\r1\n1"]),
  ...of("stray-slash", ["/", "/ / 1"]),
  ...open("unterminated-string", ['"', '"a', '"\\"']),
  ...open("unterminated-block-string", ['"""\n', '"""\n\\"""']),
  ...open("unterminated-bytes", ['x"', 'x"0', 'x"00 ']),
  ...open("unterminated-comment", ["/*", "/* /* */", "/* a /*/"]),
  ...open("invalid-escape", ['"\\']),
  ...open("block-string-opening", ['"""']),
]
