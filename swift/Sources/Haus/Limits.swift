/// The resource limits of spec §7, enforced while parsing, by encoders with a
/// schema and when a value is built in code (see ``HausValue``). The defaults
/// are the spec's; with them, every input within them is accepted. The
/// writers of values, the canonical form and hashing apply no limit but the
/// pretty layout's (see ``stringify(_:_:)``): a value that exists is written.
///
/// ```swift
/// let values = try parseAll(text, limits: Limits(maxDepth: 64))
/// ```
public struct Limits: Sendable, Hashable {
    /// The deepest nesting supported: 256, the spec's minimum and the
    /// default. The parser, the JSON reader, the one-line writers and the
    /// canonical form don't recurse, but the pretty writer, releasing a
    /// value, the JSON forms with a schema and decoding with a schema do,
    /// once per level; self-describing JSON takes up to 4·d + 2 JSON levels
    /// for d levels (spec §16). Each of them handles this depth within
    /// 512 KiB of stack, the size of the threads of Swift's concurrency pool,
    /// also in a debug build. A larger ``maxDepth`` is rejected with the code
    /// `unsupported-depth` (spec §7).
    public static let maxSupportedDepth = 256

    /// The deepest nesting of records, arrays and payloads, counted on the
    /// text as written (spec §7). Default 256; at most ``maxSupportedDepth``.
    public var maxDepth: Int
    /// The most characters in one number literal, sign, separators and
    /// exponent included. Default 1000. It also limits hex literals, to
    /// ``maxHexDigits`` digits.
    public var maxNumberLength: Int
    /// The largest absolute exponent of a number. Default 6144.
    public var maxExponent: Int
    /// The text limit (spec §7.2): the most characters (code points) of a
    /// text given whole, of one value of a stream (from the previous top-level
    /// comma up to the next one) and of a line of JSON Lines; and the most a
    /// value built in code has written out: the characters of its canonical
    /// form, and two for the comma and line break after it. Formatted text has
    /// it too (spec §11). Strings, keys, tags and byte strings have no limit
    /// of their own. Default 16 Mi.
    ///
    /// A value built in code has fewer than 4 Gi characters, whatever the limit.
    public var maxTextLength: Int

    public init(
        maxDepth: Int = 256, maxNumberLength: Int = 1000, maxExponent: Int = 6144, maxTextLength: Int = 16 << 20
    ) {
        self.maxDepth = maxDepth
        self.maxNumberLength = maxNumberLength
        self.maxExponent = maxExponent
        self.maxTextLength = maxTextLength
    }

    /// The most hex digits (leading zeros counted, `_` not) in one hex
    /// literal: the largest h with 16^h ≤ 10^(n−1) for the number limit n,
    /// so that every integer's decimal form, sign included, fits in n
    /// characters (spec §7). 829 for the default 1000.
    public var maxHexDigits: Int {
        guard maxNumberLength > 1 else { return 0 }
        // h = floor((n−1) / log10(16)); 16^h is never a power of ten for h > 0.
        let log16 = 1.2041199826559248
        return Int(Double(maxNumberLength - 1) / log16)
    }

    /// The limits, if this binding supports them.
    func checked() throws(HausError) -> Limits {
        guard (0...Self.maxSupportedDepth).contains(maxDepth) else {
            throw HausError(
                .unsupportedDepth,
                "maxDepth \(maxDepth) is outside the supported range, 0 to \(Self.maxSupportedDepth)")
        }
        return self
    }

    /// The error of a text over the text limit, at `position`: its first character counted.
    func textTooLong(_ what: String, at position: SourcePosition) -> HausError {
        HausError(
            .textTooLong, "\(what) of more than \(maxTextLength) characters, the text limit", position: position)
    }
}
