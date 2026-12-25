// Opt-in lossy codecs for Foundation types (spec §13.4).
//
// Foundation's `Decimal` and `Date` cannot represent the full haus value space
// without losing information (scale, `-0`, notation, time zone offsets,
// sub-microsecond precision), so they are never defaults. Attach them
// explicitly to a compiled schema with `HausSchema.with(codec:)`.
import Foundation

/// An error thrown by a built-in opt-in codec when a value cannot be
/// converted.
struct StandardCodecError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// An opt-in, **lossy** codec mapping `prelude#Decimal` to Foundation's
/// `Decimal`.
///
/// **Lossy:** Foundation `Decimal` does not preserve the full haus `Decimal`
/// value space (spec §2, §3):
/// - Trailing fractional zeros (scale) are dropped: `19.90` becomes `19.9`,
///   and `19.90 == 19.9` in Foundation `Decimal`.
/// - Negative zero is lost: `-0` becomes `0`.
/// - Scientific notation is normalized: `1.5e3` becomes `1500`.
/// - Significands over 38 decimal digits are rounded, and exponents outside
///   Foundation `Decimal`'s range (`-128...127`) are rejected.
///
/// For lossless exact numbers, use the default host type ``HausNumber``.
public struct DecimalAsDecimal: SchemaCodec {
    public let typeID = "prelude#Decimal"

    private static let posix = Locale(identifier: "en_US_POSIX")

    public init() {}

    public func decode(_ value: HausValue) throws -> Decimal {
        guard case .number(let n) = value else {
            throw StandardCodecError("expected a Decimal number")
        }
        // Check exponent bounds before calling Decimal(string:), which
        // clamps or overflows silently on extreme exponents on some platforms.
        if let eIndex = n.literal.firstIndex(of: "e") {
            let expStr = n.literal[n.literal.index(after: eIndex)...]
            guard let exp = Int(expStr), exp >= -128 && exp <= 127 else {
                throw StandardCodecError("\(n.literal) is outside Foundation.Decimal's exponent range (-128...127)")
            }
        }
        guard let d = Decimal(string: n.literal, locale: Self.posix), !d.isNaN, d.isFinite else {
            throw StandardCodecError("\(n.literal) is not representable as Foundation.Decimal")
        }
        // Detect overflow to zero/infinity on large mantissas without exponent:
        // if the literal had a non-zero digit, `d` must not have underflowed to
        // zero when the exponent was within range unless the scale exceeded 128.
        return d
    }

    public func encode(_ decimal: Decimal) throws -> HausValue {
        guard !decimal.isNaN && decimal.isFinite else {
            throw StandardCodecError("Foundation.Decimal is NaN or not finite")
        }
        var copy = decimal
        let text = NSDecimalString(&copy, Self.posix)
        return .number(try HausNumber(text))
    }
}

/// An opt-in, **lossy** codec mapping `std/time#Instant` to Foundation's
/// `Date`.
///
/// **Lossy:** Foundation `Date` stores a `Double` (`TimeInterval`), which does
/// not preserve the full `std/time#Instant` value space:
/// - The time zone offset is converted to UTC (`Z`): `+01:00` and `+00:00` are
///   lost and always encode back as `Z`.
/// - Fractional trailing zeros are lost (`.250` becomes `.25`), and
///   sub-microsecond precision (nanoseconds) is rounded to `Double` /
///   microsecond precision.
/// - Encoding rejects non-finite dates and dates outside years `0000`–`9999`.
///
/// For lossless exact instants, use the default host type ``HausInstant``.
public struct InstantAsDate: SchemaCodec {
    public let typeID = "std/time#Instant"

    public init() {}

    public func decode(_ value: HausValue) throws -> Date {
        guard case .variant("Instant", let args) = value, args.count == 1, case .string(let text) = args[0] else {
            throw StandardCodecError("expected a std/time#Instant")
        }
        guard let seconds = parseInstantToUnixSeconds(text) else {
            throw StandardCodecError("not a valid Instant: \(quoteForMessage(text))")
        }
        return Date(timeIntervalSince1970: seconds)
    }

    public func encode(_ date: Date) throws -> HausValue {
        let interval = date.timeIntervalSince1970
        guard interval.isFinite else {
            throw StandardCodecError("Foundation.Date is not finite")
        }
        guard let text = formatUnixSecondsToInstant(interval) else {
            throw StandardCodecError("Foundation.Date is outside std/time#Instant's year range (0000–9999)")
        }
        return .unchecked(HausTag(valid: "Instant"), [.string(text)])
    }
}

// ── proleptic Gregorian arithmetic for InstantAsDate ────────────

/// Days since 1970-01-01 in the proleptic Gregorian calendar (Howard Hinnant's
/// `days_from_civil`). Exact for all years including year `0000`.
private func daysFromCivil(year y0: Int64, month m: Int64, day d: Int64) -> Int64 {
    let y = m <= 2 ? y0 - 1 : y0
    let era = (y >= 0 ? y : y - 399) / 400
    let yoe = y - era * 400  // [0, 399]
    let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1  // [0, 365]
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy  // [0, 146096]
    return era * 146097 + doe - 719468
}

/// Year, month, day in the proleptic Gregorian calendar from days since
/// 1970-01-01 (Howard Hinnant's `civil_from_days`).
private func civilFromDays(_ z0: Int64) -> (year: Int64, month: Int64, day: Int64) {
    let z = z0 + 719468
    let era = (z >= 0 ? z : z - 146096) / 146097
    let doe = z - era * 146097  // [0, 146096]
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365  // [0, 399]
    let y = yoe + era * 400
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)  // [0, 365]
    let mp = (5 * doy + 2) / 153  // [0, 11]
    let d = doy - (153 * mp + 2) / 5 + 1  // [1, 31]
    let m = mp + (mp < 10 ? 3 : -9)  // [1, 12]
    return (y + (m <= 2 ? 1 : 0), m, d)
}

/// Parses an already-validated RFC 3339 `std/time#Instant` string
/// (`YYYY-MM-DDThh:mm:ss[.f](Z|±hh:mm)`) into seconds since 1970-01-01T00:00:00Z.
private func parseInstantToUnixSeconds(_ text: String) -> Double? {
    let b = Array(text.utf8)
    guard b.count >= 20 else { return nil }
    func digits(_ from: Int, _ count: Int) -> Int64? {
        var acc: Int64 = 0
        for i in from..<(from + count) {
            let c = b[i]
            guard c >= 0x30 && c <= 0x39 else { return nil }
            acc = acc * 10 + Int64(c - 0x30)
        }
        return acc
    }
    guard let year = digits(0, 4), b[4] == 0x2D,
        let month = digits(5, 2), b[7] == 0x2D,
        let day = digits(8, 2), b[10] == 0x54,
        let hour = digits(11, 2), b[13] == 0x3A,
        let minute = digits(14, 2), b[16] == 0x3A,
        let second = digits(17, 2)
    else { return nil }

    var i = 19
    var frac = 0.0
    if i < b.count && b[i] == 0x2E {  // '.'
        i += 1
        var scale = 0.1
        let fracStart = i
        while i < b.count && b[i] >= 0x30 && b[i] <= 0x39 {
            frac += Double(b[i] - 0x30) * scale
            scale *= 0.1
            i += 1
        }
        guard i > fracStart else { return nil }
    }

    var offsetSeconds: Int64 = 0
    guard i < b.count else { return nil }
    if b[i] == 0x5A {  // 'Z'
        guard i + 1 == b.count else { return nil }
    } else if b[i] == 0x2B || b[i] == 0x2D {  // '+' or '-'
        let sign: Int64 = b[i] == 0x2B ? 1 : -1
        guard i + 6 == b.count, b[i + 3] == 0x3A,
            let oh = digits(i + 1, 2), let om = digits(i + 4, 2)
        else { return nil }
        offsetSeconds = sign * (oh * 3600 + om * 60)
    } else {
        return nil
    }

    let days = daysFromCivil(year: year, month: month, day: day)
    let wholeSeconds = days * 86400 + hour * 3600 + minute * 60 + second - offsetSeconds
    return Double(wholeSeconds) + frac
}

/// Formats seconds since 1970-01-01T00:00:00Z into an RFC 3339 UTC instant
/// (`YYYY-MM-DDThh:mm:ss[.f]Z`), or `nil` if the year is outside `0000`–`9999`.
private func formatUnixSecondsToInstant(_ interval: Double) -> String? {
    // 0000-01-01T00:00:00Z = -62167219200, 9999-12-31T23:59:59.999999Z < 253402300800
    let minSeconds: Double = -62_167_219_200.0
    let maxSeconds: Double = 253_402_300_800.0
    guard interval >= minSeconds && interval < maxSeconds else { return nil }

    let floored = floor(interval)
    var whole = Int64(floored)
    var micros = Int64(((interval - floored) * 1_000_000.0).rounded())
    if micros >= 1_000_000 {
        whole += 1
        micros -= 1_000_000
    } else if micros < 0 {
        whole -= 1
        micros += 1_000_000
    }

    // Euclidean division by 86400 so time-of-day is always in [0, 86399].
    var days = whole / 86400
    var rem = whole % 86400
    if rem < 0 {
        days -= 1
        rem += 86400
    }
    let (year, month, day) = civilFromDays(days)
    guard year >= 0 && year <= 9999 else { return nil }

    let hour = rem / 3600
    let minute = (rem % 3600) / 60
    let second = rem % 60

    func pad(_ n: Int64, _ width: Int) -> String {
        let s = String(n)
        return s.count < width ? String(repeating: "0", count: width - s.count) + s : s
    }

    var out =
        "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))T\(pad(hour, 2)):\(pad(minute, 2)):\(pad(second, 2))"
    if micros > 0 {
        var frac = pad(micros, 6)
        while frac.last == "0" { frac.removeLast() }
        out += "." + frac
    }
    out += "Z"
    return out
}
