// Floats (spec §15): a number rounded to the nearest float of the type,
// directly from its exact decimal value, and written in one spelling.

/// The bits of a float type: `Float32` or `Float64`.
enum FloatWidth {
    case bits32, bits64
}

/// The number `literal` (normalized, spec §2) rounded to the nearest float
/// of the width, ties to even, directly from its exact decimal value (for a
/// `Float32` never through a `Double`). A number too large for the type
/// gives an infinity of its sign; one too small, a zero of its sign.
func roundToFloat(_ literal: String, _ width: FloatWidth) -> Double {
    switch width {
    case .bits32: Double(Float(literal) ?? .nan)
    case .bits64: Double(literal) ?? .nan
    }
}

/// The value an encoder writes for a float (spec §15): a number in its one
/// spelling, or the tag `NaN`, `Infinity` or `NegInfinity`.
func floatValue(_ f: Double, _ width: FloatWidth) -> HausValue {
    switch f {
    case _ where f.isNaN: .tag("NaN")
    case .infinity: .tag("Infinity")
    case -.infinity: .tag("NegInfinity")
    default: .number(HausNumber(normalized: floatSpelling(f, width)))
    }
}

/// The one spelling of a finite float (spec §15): the fewest digits that
/// read back as the same float of the width (Swift's `description` gives
/// those, the closest of them), laid out as JavaScript's
/// `Number.prototype.toString` does, without `+` in the exponent.
func floatSpelling(_ f: Double, _ width: FloatWidth) -> String {
    let shortest = width == .bits32 ? Float(f).description : f.description
    let text = shortest.utf8
    guard let e = text.firstIndex(of: ASCII.e) else {
        // Without an exponent the layout is the same, but for the `.0` of a whole number.
        return text.suffix(2).elementsEqual(".0".utf8) ? String(shortest.dropLast(2)) : shortest
    }
    // The value is 0.d₁…dₖ × 10ⁿ, written d₁.d₂…dₖe(n − 1).
    let digits = text[..<e].filter(isDigit)
    let (k, n) = (digits.count, (Int(shortest[text.index(after: e)...]) ?? 0) + 1)
    let zeros = { (count: Int) in repeatElement(ASCII.zero, count: count) }
    var out: [UInt8] = f < 0 ? [ASCII.minus] : []
    switch n {
    case k...21:
        out += digits + zeros(n - k)
    case 1...21:
        out += digits[..<n] + [ASCII.dot] + digits[n...]
    case -5...0:
        out += [ASCII.zero, ASCII.dot] + zeros(-n) + digits
    default:
        out += digits[..<1] + (k > 1 ? [ASCII.dot] : []) + digits[1...] + "e\(n - 1)".utf8
    }
    return String(decoding: out, as: UTF8.self)
}

/// Whether the number `literal` is certain to be the one spelling of a float
/// of the width, as most numbers are: it has no exponent, no zero at the end
/// of a fraction, at most five zeros after `0.`, and so few digits (15 in a
/// `Float64`, 6 in a `Float32`) that no two such numbers round to one float.
/// Then no shorter one reads back as the float either.
func isSpelledFloat(_ literal: String, _ width: FloatWidth) -> Bool {
    withUTF8(literal) { b in
        var digits = 0  // from the first one that isn't zero
        var point: Int?
        for i in b.indices {
            switch b[i] {
            case ASCII.minus: break
            case ASCII.dot: point = i
            case ASCII.zero where digits == 0: break
            case let c where isDigit(c): digits += 1
            default: return false
            }
        }
        guard digits <= (width == .bits32 ? 6 : 15) else { return false }
        guard let point else { return true }
        let fraction = b.count - point - 1
        return b[b.count - 1] != ASCII.zero && fraction - digits <= 5
    }
}
