/// An exact decimal number (spec §3), kept as its normalized literal
/// (spec §2): digit separators removed, the exponent written `e` and its
/// value, and hex and binary literals converted to decimal. Scale and
/// notation are part of the value: `1.0` and `1` are different numbers, and
/// so are `1e2` and `100`. Converting to a binary float is up to the
/// application (or a schema), never the parser.
///
/// `HausNumber` is the default host type for `prelude#Decimal`. Its
/// `RawRepresentable` initializer ``init(rawValue:)`` and ``make(_:)``
/// accept only exact normalized haus spellings (no normalizing), while
/// ``init(_:)-1`` accepts and normalizes any haus number literal (spec §3).
public struct HausNumber: RawRepresentable, Sendable, Hashable, CustomStringConvertible {
    /// The normalized literal: `255`, `19.90`, `-0`, `1e5`. It is ASCII, so
    /// Swift's `==` compares it exactly.
    public let literal: String

    /// The exact normalized literal (`RawRepresentable`).
    public var rawValue: String { literal }

    init(normalized literal: String) { self.literal = literal }

    /// The integer `value`.
    public init(_ value: some FixedWidthInteger) { self.literal = String(value) }

    /// The integer `value`, of a type of any size. It fails with
    /// `number-too-long` over the number limit.
    public init(_ value: some BinaryInteger, limits: Limits = Limits()) throws(HausError) {
        self.literal = String(value)
        try check(limits)
    }

    /// Strict validating constructor (`RawRepresentable`): accepts only an
    /// already-normalized haus number spelling (`19.90`, `-0`, `1e5`, `255`),
    /// never normalizing (`1E+05`, `1_000`, `0xFF`, `1e+5`, `1e-0` return
    /// `nil`).
    public init?(rawValue: String) {
        guard let n = try? Self.make(rawValue) else { return nil }
        self = n
    }

    /// Strict validating constructor: accepts only an exact normalized haus
    /// number spelling (no normalizing). Rejects non-normalized literals such
    /// as `1E+05`, `1_000`, `0xFF`, `1e+5` or `1e-0` with `invalid-number`.
    public static func make(_ literal: String) throws(HausError) -> HausNumber {
        let parsed = try HausNumber(literal)
        guard parsed.literal == literal else {
            throw HausError(
                .invalidNumber,
                "not a normalized haus number spelling: \(quoteForMessage(literal)) (normalized form is \(quoteForMessage(parsed.literal)))"
            )
        }
        return parsed
    }

    /// Reads a number literal (spec §3), such as `19.90`, `-1e10`, `0xFF` or
    /// `1_000`, normalized as the parser does: `1E+05` is `1e5`, `0xFF` is
    /// `255`. It fails with `invalid-number` if `literal` is not one, and over
    /// the limits with `number-too-long`, `exponent-too-large` or
    /// `text-too-long`. They are measured on the normalized literal (spec
    /// §11): digit separators and leading zeros of a hex literal don't count.
    public init(_ literal: String, limits: Limits = Limits()) throws(HausError) {
        self = try withUTF8(literal) { (b) throws(HausError) -> HausNumber in
            let notANumber = HausError(.invalidNumber, "not a number literal: \(quoteForMessage(literal))")
            guard let first = b.first, isDigit(first) || [ASCII.minus, ASCII.plus, ASCII.dot].contains(first) else {
                throw notANumber
            }
            let scanned: (end: Int, normalized: String)
            do throws(NumberError) {
                scanned = try scanNumber(b, at: 0, constructing: limits)
            } catch {
                throw HausError(error.code, error.message)
            }
            guard scanned.end == b.count else { throw notANumber }
            let number = HausNumber(normalized: scanned.normalized)
            try number.check(limits)
            return number
        }
    }

    /// Fails if the literal is over the limits.
    private func check(_ limits: Limits) throws(HausError) {
        if let (code, message) = numberLimitError(literal, limits) { throw HausError(code, message) }
        try HausValue.number(self).extent.check(limits)
    }

    public var description: String { literal }

    /// Whether the literal has neither a fraction nor an exponent. `1e2` and
    /// `1.0` are not integers in this sense: notation is part of a haus
    /// number (spec §2), and whether `1.0` is an integer is up to a schema.
    public var isInteger: Bool { !literal.utf8.contains { $0 == ASCII.dot || $0 == ASCII.e } }

    /// The number as an integer of type `T`, if it is an integer
    /// (``isInteger``) that `T` can hold.
    public func integer<T: FixedWidthInteger>(as type: T.Type = Int.self) -> T? {
        isInteger ? T(literal) : nil
    }
}

/// Alias for ``HausNumber``, the default lossless host type for `prelude#Decimal`.
public typealias HausDecimal = HausNumber

/// A mistake in a number literal, at a byte offset: the literal's first
/// character, a sign or a leading `.` included (spec §8).
struct NumberError: Error {
    let code: HausError.Code
    let message: String
    let at: Int
}

/// Reads the number literal that starts at `b[pos]` (a `-` or a digit, or a
/// `+` or `.` to report). Returns the end of the literal and its normalized
/// text (spec §2). With `limits` it fails for a literal over the number
/// limits (spec §7). A constructor, whose limits are on the normalized text
/// (spec §11), gives `constructing` instead: with it, only a hex or binary
/// literal certain to be over the limit is refused, before it is converted.
/// Every error is at the literal's first character (spec §8).
func scanNumber(_ b: Bytes, at pos: Int, limits: Limits) throws(NumberError) -> (end: Int, normalized: String) {
    try scanNumber(b, at: pos, limits: limits, built: limits)
}

/// See ``scanNumber(_:at:limits:)``.
func scanNumber(_ b: Bytes, at pos: Int, constructing limits: Limits) throws(NumberError) -> (
    end: Int, normalized: String
) {
    try scanNumber(b, at: pos, limits: nil, built: limits)
}

private func scanNumber(_ b: Bytes, at pos: Int, limits: Limits?, built: Limits) throws(NumberError) -> (
    end: Int, normalized: String
) {
    let start = pos
    func invalid(_ message: String) -> NumberError {
        NumberError(code: .invalidNumber, message: message, at: start)
    }
    func byte(_ i: Int) -> UInt8? { i < b.count ? b[i] : nil }
    func describe(_ i: Int) -> String { describeCharacter(at: i, in: b) }
    /// The end of `digit ("_"? digit)*` from the digit at `i`, or the place of a misplaced `_`.
    func digits(from i: Int, _ isDigit: (UInt8) -> Bool) throws(NumberError) -> Int {
        var i = i + 1
        while true {
            if byte(i) == ASCII.underscore {
                guard let next = byte(i + 1), isDigit(next) else {
                    throw invalid("'_' must stand between two digits")
                }
                i += 2
            } else if let c = byte(i), isDigit(c) {
                i += 1
            } else {
                return i
            }
        }
    }
    /// The number must not be followed directly by `[A-Za-z0-9_.]`.
    func checkEnd(_ i: Int) throws(NumberError) {
        if let c = byte(i), c == ASCII.dot || classOf(c).contains(.ident) {
            throw invalid("a number can't be followed directly by \(describe(i))")
        }
        if let limits, i - start > limits.maxNumberLength {
            throw NumberError(
                code: .numberTooLong,
                message:
                    "a number literal of \(i - start) characters, more than the limit of \(limits.maxNumberLength)",
                at: start)
        }
    }
    func text(_ from: Int, _ to: Int) -> String { String(decoding: Bytes(rebasing: b[from..<to]), as: UTF8.self) }
    /// The bytes from `from` to `to` without digit separators.
    func withoutSeparators(_ from: Int, _ to: Int) -> [UInt8] { b[from..<to].filter { $0 != ASCII.underscore } }

    var i = pos
    if let c = byte(i), c == ASCII.plus || c == ASCII.dot {
        throw invalid("a number can't start with '\(Character(Unicode.Scalar(c)))'")
    }
    let negative = byte(i) == ASCII.minus
    if negative { i += 1 }
    guard let first = byte(i), isDigit(first) else {
        throw invalid("expected a digit after '-', found \(describe(i))")
    }

    // 0x… and 0b…: integers, written in decimal.
    if first == ASCII.zero, let prefix = byte(i + 1) {
        switch prefix {
        case ASCII.x, ASCII.b:
            let base = prefix == ASCII.x ? 16 : 2
            let isDigitOfBase: (UInt8) -> Bool =
                base == 16 ? { classOf($0).contains(.hexDigit) } : { $0 == ASCII.zero || $0 == ASCII.one }
            let from = i + 2
            guard let d = byte(from), isDigitOfBase(d) else {
                throw invalid("expected a digit after '0\(Character(Unicode.Scalar(prefix)))', found \(describe(from))")
            }
            let end = try digits(from: from, isDigitOfBase)
            try checkEnd(end)
            let values = withoutSeparators(from, end).compactMap(hexValue)
            if let limits {
                if base == 16 && values.count > limits.maxHexDigits {
                    throw NumberError(
                        code: .numberTooLong,
                        message:
                            "a hex literal with \(values.count) hex digits, more than the limit of \(limits.maxHexDigits)",
                        at: start)
                }
                return (end, (negative ? "-" : "") + decimal(digits: values, base: base))
            }
            let significant = Array(values.drop { $0 == 0 })
            // The number is at least base^(digits − 1), and one of 10^limit has a digit too many.
            let limit = max(built.maxNumberLength, 0)
            if Double((significant.count - 1) * base.trailingZeroBitCount) >= Double(limit) * log2Of10 {
                throw NumberError(
                    code: .numberTooLong, message: "a number of more characters than the limit of \(limit)", at: start)
            }
            return (end, (negative ? "-" : "") + decimal(digits: significant, base: base))
        case ASCII.X, ASCII.B:
            throw invalid("the prefix is lowercase: '0\(Character(Unicode.Scalar(prefix | 0x20)))'")
        case _ where isDigit(prefix) || prefix == ASCII.underscore:
            throw invalid("a number can't have a leading zero")
        default:
            break
        }
    }

    // int frac? exp?
    i = first == ASCII.zero ? i + 1 : try digits(from: i, isDigit)
    if byte(i) == ASCII.dot {
        guard let d = byte(i + 1), isDigit(d) else {
            throw invalid("expected a digit after '.', found \(describe(i + 1))")
        }
        i = try digits(from: i + 1, isDigit)
    }
    let mantissaEnd = i
    guard let e = byte(i), e == ASCII.e || e == ASCII.E else {
        try checkEnd(i)
        let plain = !b[start..<i].contains(ASCII.underscore)
        return (i, plain ? text(start, i) : String(decoding: withoutSeparators(start, i), as: UTF8.self))
    }
    i += 1
    if let sign = byte(i), sign == ASCII.plus || sign == ASCII.minus { i += 1 }
    guard let d = byte(i), isDigit(d) else {
        throw invalid("expected a digit in the exponent, found \(describe(i))")
    }
    let exponentDigits = i
    i = try digits(from: i, isDigit)
    try checkEnd(i)

    // The exponent normalized: no `+`, no leading zeros, no `-` on zero.
    let significant = withoutSeparators(exponentDigits, i).drop { $0 == ASCII.zero }
    if let limits, !isWithin(significant, limits.maxExponent) {
        throw NumberError(
            code: .exponentTooLarge, message: "the exponent is larger than the limit of \(limits.maxExponent)",
            at: start)
    }
    let exponentNegative = b[exponentDigits - 1] == ASCII.minus && !significant.isEmpty
    let mantissa = withoutSeparators(start, mantissaEnd)
    var normalized = mantissa + [ASCII.e] + (exponentNegative ? [ASCII.minus] : []) + significant
    if significant.isEmpty { normalized.append(ASCII.zero) }
    // Already normalized: the text is mantissa, `e`, exponent as written.
    if normalized.elementsEqual(b[start..<i]) { return (i, text(start, i)) }
    return (i, String(decoding: normalized, as: UTF8.self))
}

/// The base-2 logarithm of 10.
private let log2Of10 = 3.321928094887362

/// The decimal form of a non-negative integer from its digits in `base`,
/// most significant first (`base` 2 or 16). Quadratic in the number of
/// digits, which the number limit bounds (spec §7), but the digits go in 32
/// bits at a time (8 hex digits, 32 binary ones), not one by one: a literal
/// at the hex limit takes about a hundred passes over its limbs instead of
/// 829 (spec §7, "Work").
func decimal(digits: [UInt8], base: Int) -> String {
    // Limbs of nine decimal digits, least significant first.
    let limbBase: UInt64 = 1_000_000_000
    let bits = UInt64(base.trailingZeroBitCount)
    let width = 32 / Int(bits)  // digits in 32 bits
    var limbs: [UInt64] = [0]
    for start in stride(from: 0, to: digits.count, by: width) {
        let chunk = digits[start..<min(start + width, digits.count)]
        // limb < 10^9, scale ≤ 2^32 and carry < 2^32 + 10: x stays below 2^63.
        let scale: UInt64 = 1 << (bits * UInt64(chunk.count))
        var carry = chunk.reduce(0) { $0 << bits | UInt64($1) }
        for k in limbs.indices {
            let x = limbs[k] * scale + carry
            limbs[k] = x % limbBase
            carry = x / limbBase
        }
        while carry > 0 {
            limbs.append(carry % limbBase)
            carry /= limbBase
        }
    }
    // The most significant limb as is, the others padded to nine digits.
    var text = Array(String(limbs[limbs.count - 1]).utf8)  // at least one limb
    text.reserveCapacity(text.count + 9 * (limbs.count - 1))
    for limb in limbs.dropLast().reversed() {
        var rest = limb
        text.append(contentsOf: repeatElement(ASCII.zero, count: 9))
        for k in (text.count - 9..<text.count).reversed() {
            text[k] += UInt8(rest % 10)
            rest /= 10
        }
    }
    return String(decoding: text, as: UTF8.self)
}
