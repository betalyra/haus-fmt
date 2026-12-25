/// The resource limits of spec §7, enforced while parsing and by the writers
/// of values (spec §11). The defaults are the spec's; with them, every input
/// within them is accepted, and values built in code are within them (see
/// ``HausValue``). The canonical form and hashing apply only ``maxNodes``
/// (spec §12).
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
    /// The most characters (code points) in one string, record key or tag,
    /// or between the quotes of a byte string. Default 16 Mi.
    public var maxStringLength: Int
    /// The most characters in one top-level value of a stream, counted from
    /// the previous top-level comma (or the start, after a byte order mark)
    /// up to the next one. Default 64 Mi. Only a ``StreamReader`` applies it,
    /// as it bounds the reader's memory; ``parseAll(_:limits:)`` and the
    /// others given the whole text don't.
    public var maxValueLength: Int
    /// The most values a writer, the canonical form or a hash writes for one
    /// top-level value (spec §7, "Values written"): the value and every
    /// element, field value and argument in it, each as often as it is
    /// written (`Tag { … }` counts its record too). Default 64 Mi. Swift's
    /// arrays share their storage, so a value small in memory can hold one
    /// array in many places and be very large written out; above the limit
    /// they fail with `too-many-nodes`. A value built in code is within the
    /// default when it is built, whatever is set here.
    public var maxNodes: Int

    public init(
        maxDepth: Int = 256, maxNumberLength: Int = 1000, maxExponent: Int = 6144,
        maxStringLength: Int = 16 << 20, maxValueLength: Int = 64 << 20, maxNodes: Int = 64 << 20
    ) {
        self.maxDepth = maxDepth
        self.maxNumberLength = maxNumberLength
        self.maxExponent = maxExponent
        self.maxStringLength = maxStringLength
        self.maxValueLength = maxValueLength
        self.maxNodes = maxNodes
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

    /// The default limits, which the constructors of values apply.
    static let standard = Limits()

    /// The limits, if this binding supports them.
    func checked() throws(HausError) -> Limits {
        guard maxDepth <= Self.maxSupportedDepth else {
            throw HausError(
                .unsupportedDepth,
                "maxDepth \(maxDepth) is more than the supported maximum, \(Self.maxSupportedDepth)")
        }
        return self
    }
}
