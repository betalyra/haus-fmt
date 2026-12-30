/** Words that reach every way through the lexical part of the grammar, which a list of tokens can't look into. */
export const RIGHT_WORDS: ReadonlyArray<string> = [
  ...["0", "-0", "7", "10", "1_0", "0.0", "1.2_3", "1e5", "1E+05", "1e-1_0", "-9.75e2", "0x0", "0xFF_ff", "-0x1", "0b0", "0b1_01"],
  ...['""', '"a b"', '"é😀"', '"\\"\\\\\\n\\r\\t"', '"\\u{0}\\u{41}\\u{e9}\\u{20AC}\\u{1F600}\\u{10FFFF}"', '"/* no comment */ // none"'],
  ...['"""\n"""', '"""\n\n"""', '""" \t\n  a\tb\n \n  \\u{41}""\\"\n  """', '"""\r\na\r\n"""'],
  ...['x""', 'x" \t"', 'x"0a"', 'x"0A fF\t00 "'],
  ...["A", "Ab_9", "A(1)", "A \t(1, 2,)", "A{}", "A { a: 1 }", "A(B(C))"],
]

export const KEYS: ReadonlyArray<string> = ["a", "_", "_A9z", "null", "true", "x", '""', '"a"', '"\\u{61}b"', '"é"']

export const GAPS: ReadonlyArray<string> = [
  "", " ", "\t", "\n", "\r\n", " \n\t ", "//\n", "// é /* \" [\r\n", "/**/", "/* */", "/*\n\r\n*/", "/* a /* b */ /**/ c */", "/***/", "/* // */", "/* \" */",
]
