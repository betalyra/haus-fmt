// How the writers spell strings (spec §11, §12): with the fewest escapes,
// and never a control, bidi or line-separator character raw.

/// How a special character in a string is written: `escape(_:_:_:_:)`, or
/// `escapeJSON(_:_:_:_:)`. The character is at `i` of `b`.
typealias Escaping = (Special, _ i: Int, _ b: Bytes, inout [UInt8]) -> Void

/// Appends the UTF-8 of a character.
func appendUTF8(_ c: Unicode.Scalar, to out: inout [UInt8]) {
    if let bytes = UTF8.encode(c) { out += bytes }
}

/// The escape of a special character in haus.
func escape(_ special: Special, at i: Int, in b: Bytes, to out: inout [UInt8]) {
    switch special {
    case .quote: out += #"\""#.utf8
    case .backslash: out += #"\\"#.utf8
    case .control(ASCII.lf): out += #"\n"#.utf8
    case .control(ASCII.cr): out += #"\r"#.utf8
    case .control(ASCII.tab): out += #"\t"#.utf8
    case .control, .c1, .bidi, .lineSeparator: out += unicodeEscape(scalar(at: i, in: b)).utf8
    }
}

/// The characters of the escape of a special character in haus.
private func escapeLength(_ special: Special) -> Int {
    switch special {
    case .quote, .backslash, .control(ASCII.lf), .control(ASCII.cr), .control(ASCII.tab): 2
    case .control(let c): c < 0x10 ? 5 : 6  // \u{1}, \u{1B}
    case .c1: 6  // \u{9B}
    case .bidi, .lineSeparator: 8  // \u{2028}
    }
}

/// Appends the text `b`, each ``Special`` character in it replaced by what
/// `escape` appends for it.
func appendEscaped(_ b: Bytes, to out: inout [UInt8], escaping escape: Escaping) {
    var plain = 0
    while let (at, special) = nextSpecial(b, from: plain, to: b.count) {
        out += b[plain..<at]
        escape(special, at, b, &out)
        plain = at + special.width
    }
    out += b[plain...]
}

/// Appends `s` as a `"…"` string with the fewest escapes: the same in every
/// layout and in the canonical form.
func appendQuoted(_ s: String, to out: inout [UInt8]) {
    out.append(ASCII.quote)
    withUTF8(s) { b in appendEscaped(b, to: &out, escaping: escape) }
    out.append(ASCII.quote)
}

/// The characters of `s` as a `"…"` string with the fewest escapes.
func quotedLength(_ s: String) -> Int { withUTF8(s, quotedLength) }

private func quotedLength(_ b: Bytes) -> Int {
    var n = 2 + codePoints(b, from: 0, to: b.count)
    var i = 0
    while let (at, special) = nextSpecial(b, from: i, to: b.count) {
        n += escapeLength(special) - 1
        i = at + special.width
    }
    return n
}

/// The characters of a key as it is written: bare if it can be.
func keyLength(_ key: String) -> Int {
    withUTF8(key) { b in
        guard let first = b.first, isLower(first) || first == ASCII.underscore, identEnd(b, from: 1) == b.count
        else { return quotedLength(b) }
        return b.count
    }
}

/// Appends a scalar as written in the source, with raw U+2028 and U+2029
/// escaped, which no layout writes raw (spec §11).
func appendSpelling(_ b: Bytes, to out: inout [UInt8]) {
    var plain = 0
    var i = 0
    while let (at, special) = nextSpecial(b, from: i, to: b.count) {
        i = at + special.width
        guard special == .lineSeparator else { continue }
        out += b[plain..<at]
        escape(special, at: at, in: b, to: &out)
        plain = i
    }
    out += b[plain...]
}

/// The characters of what ``appendSpelling(_:to:)`` appends.
func spellingLength(_ text: [UInt8]) -> Int {
    text.withUnsafeBufferPointer { b in
        var n = codePoints(b, from: 0, to: b.count)
        var i = 0
        while let (at, special) = nextSpecial(b, from: i, to: b.count) {
            i = at + special.width
            if special == .lineSeparator { n += escapeLength(special) - 1 }
        }
        return n
    }
}
