// Integers of any size, for the one place where a rule needs them: `len(x)`
// of something longer than the default text limit, which only a reader with a
// larger one lets in (spec/rules.md §6.5). Everything else fits 64 bits,
// which is checked when the schema is loaded.

/// An integer of any size: a sign and the digits in base 2^32, the lowest
/// first, without zeros at the end. Zero has no digits, and isn't negative.
struct WideInteger: Equatable {
    private(set) var isNegative: Bool
    private var digits: [UInt32]

    private init(_ isNegative: Bool, _ digits: [UInt32]) {
        self.digits = digits
        while self.digits.last == 0 { self.digits.removeLast() }
        self.isNegative = isNegative && !self.digits.isEmpty
    }

    init(_ x: Int64) {
        let m = x.magnitude
        self.init(x < 0, [UInt32(truncatingIfNeeded: m), UInt32(truncatingIfNeeded: m >> 32)])
    }

    /// The integer, if it fits 64 bits.
    var int64: Int64? {
        guard digits.count <= 2 else { return nil }
        let m = digits.reversed().reduce(UInt64(0)) { $0 << 32 | UInt64($1) }
        if isNegative { return m <= Int64.min.magnitude ? Int64(truncatingIfNeeded: 0 &- m) : nil }
        return Int64(exactly: m)
    }

    /// Below 0, 0 or above: the order of the two.
    func compare(_ other: WideInteger) -> Int {
        if isNegative != other.isNegative { return isNegative ? -1 : 1 }
        let order = Self.compare(digits, other.digits)
        return isNegative ? -order : order
    }

    static prefix func - (x: WideInteger) -> WideInteger { WideInteger(!x.isNegative, x.digits) }

    static func + (x: WideInteger, y: WideInteger) -> WideInteger {
        if x.isNegative == y.isNegative { return WideInteger(x.isNegative, sum(x.digits, y.digits)) }
        return compare(x.digits, y.digits) >= 0
            ? WideInteger(x.isNegative, difference(x.digits, y.digits))
            : WideInteger(y.isNegative, difference(y.digits, x.digits))
    }

    static func - (x: WideInteger, y: WideInteger) -> WideInteger { x + -y }

    static func * (x: WideInteger, y: WideInteger) -> WideInteger {
        var out = [UInt32](repeating: 0, count: x.digits.count + y.digits.count)
        for (i, a) in x.digits.enumerated() {
            var carry: UInt64 = 0
            for (j, b) in y.digits.enumerated() {
                // At most (2^32 − 1)^2 + 2·(2^32 − 1), which is 2^64 − 1.
                let t = UInt64(a) * UInt64(b) + UInt64(out[i + j]) + carry
                out[i + j] = UInt32(truncatingIfNeeded: t)
                carry = t >> 32
            }
            out[i + y.digits.count] = UInt32(truncatingIfNeeded: carry)
        }
        return WideInteger(x.isNegative != y.isNegative, out)
    }

    /// Divided by `k`, a positive literal, rounded down, and the rest.
    func divided(by k: Int64) -> (quotient: WideInteger, rest: WideInteger) {
        let k = WideInteger(max(k, 1))
        // A bit at a time: the numbers of a rule have few.
        var (quotient, rest) = ([UInt32](repeating: 0, count: digits.count), [UInt32]())
        for i in digits.indices.reversed() {
            for bit in (0..<32).reversed() {
                rest = Self.sum(rest, rest)
                if digits[i] >> UInt32(bit) & 1 != 0 { rest = Self.sum(rest, [1]) }
                if Self.compare(rest, k.digits) >= 0 {
                    rest = Self.difference(rest, k.digits)
                    quotient[i] |= 1 << UInt32(bit)
                }
            }
        }
        let (q, r) = (WideInteger(isNegative, quotient), WideInteger(isNegative, rest))
        return r.isNegative ? (q - WideInteger(1), r + k) : (q, r)
    }

    // ── digits without a sign ───────────────────────────────────

    /// The order of two, which have no zeros at the end.
    private static func compare(_ x: [UInt32], _ y: [UInt32]) -> Int {
        if x.count != y.count { return x.count < y.count ? -1 : 1 }
        for (a, b) in zip(x.reversed(), y.reversed()) where a != b { return a < b ? -1 : 1 }
        return 0
    }

    private static func sum(_ x: [UInt32], _ y: [UInt32]) -> [UInt32] {
        var out: [UInt32] = []
        var carry: UInt64 = 0
        for i in 0..<max(x.count, y.count) {
            let t = UInt64(i < x.count ? x[i] : 0) + UInt64(i < y.count ? y[i] : 0) + carry
            out.append(UInt32(truncatingIfNeeded: t))
            carry = t >> 32
        }
        if carry != 0 { out.append(1) }
        return out
    }

    /// `x` less `y`, which is at most `x`, without zeros at the end.
    private static func difference(_ x: [UInt32], _ y: [UInt32]) -> [UInt32] {
        var out: [UInt32] = []
        var borrow: UInt32 = 0
        for i in x.indices {
            let (a, under) = x[i].subtractingReportingOverflow(i < y.count ? y[i] : 0)
            let (b, underAgain) = a.subtractingReportingOverflow(borrow)
            out.append(b)
            borrow = under || underAgain ? 1 : 0
        }
        while out.last == 0 { out.removeLast() }
        return out
    }
}

extension ExprOp {
    /// The result of an operation on integers and conditions of any size: see
    /// ``result(_:_:_:)``.
    func result(_ a: WideInteger, _ b: WideInteger, _ c: WideInteger) -> WideInteger {
        switch self {
        case .neg: return -a
        case .not: return WideInteger(1) - a
        case .add: return a + b
        case .sub: return a - b
        case .mul: return a * b
        case .div: return b.int64.map { a.divided(by: $0).quotient } ?? WideInteger(0)
        case .mod: return b.int64.map { a.divided(by: $0).rest } ?? WideInteger(0)
        case .and: return WideInteger((a.int64 ?? 1) & (b.int64 ?? 1))
        case .or: return WideInteger((a.int64 ?? 1) | (b.int64 ?? 1))
        case .eq, .ne, .lt, .le, .gt, .ge: return WideInteger(holds(a.compare(b)) ? 1 : 0)
        case .inRange: return WideInteger(b.compare(a) <= 0 && a.compare(c) <= 0 ? 1 : 0)
        default: return a == WideInteger(0) ? c : b
        }
    }
}
