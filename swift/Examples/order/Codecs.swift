// Codecs: the application chooses Swift types for named haus types (spec
// §13.4), set on the compiled schema. Each one is handed the value the
// schema decoded, after the types' rules, and encodes back to it, so the
// haus text never changes.
import Foundation
import Haus

/// A codec's rejection of a value, with the reason.
struct Rejection: Error, CustomStringConvertible {
    let description: String
}

/// Integer cents, as payment APIs want them: `Money(44.40, EUR)` ↔
/// `Amount(cents: 4440, currency: "EUR")`.
struct Amount: Codable {
    let cents: Int
    /// Three capital letters: the rule of @haus-fmt/money's Currency checked it.
    let currency: String
}

/// The codec of @haus-fmt/money's `Money` for ``Amount``: more than 2
/// decimal places is an error. The currency's shape is Currency's rule, in
/// the package's schema, checked before any codec.
struct Cents: SchemaCodec {
    let typeID = "@haus-fmt/money@1#Money"

    func decode(_ value: HausValue) throws -> Amount {
        guard case .variant(_, let args) = value, case .number(let amount) = args[0],
            case .variant(let currency, _) = args[1]
        else { throw Rejection(description: "not Money") }
        guard let cents = scaled(amount.literal, by: 2) else {
            throw Rejection(description: "\(amount.literal) has more than 2 decimal places")
        }
        return Amount(cents: cents, currency: currency.name)
    }

    func encode(_ amount: Amount) throws -> HausValue {
        .variant(
            "Money",
            [.number(try HausNumber(decimal(amount.cents, scale: 2))), .variant(try HausTag(amount.currency), [])])
    }
}

/// `literal`, a normalized number (`44.40`, `-1.5e3`), times 10^`scale`, if
/// that is an integer that fits an `Int`.
func scaled(_ literal: String, by scale: Int) -> Int? {
    let negative = literal.hasPrefix("-")
    let parts = literal.drop { $0 == "-" }.split(separator: "e")
    let mantissa = parts[0].split(separator: ".", omittingEmptySubsequences: false)
    let fraction = mantissa.count > 1 ? mantissa[1] : ""
    let shift = (parts.count > 1 ? Int(parts[1])! : 0) - fraction.count + scale
    let digits = String(mantissa[0] + fraction)
    let whole =
        shift >= 0
        ? digits + String(repeating: "0", count: shift)
        : digits.dropLast(-shift).isEmpty ? "0" : String(digits.dropLast(-shift))
    guard shift >= 0 || digits.suffix(-shift).allSatisfy({ $0 == "0" }), let n = Int(whole) else { return nil }
    return negative ? -n : n
}

/// `n` / 10^`scale`, with `scale` decimal places: 4440 → `44.40`.
func decimal(_ n: Int, scale: Int) -> String {
    let digits = String(n.magnitude)
    let padded = String(repeating: "0", count: max(0, scale + 1 - digits.count)) + digits
    return (n < 0 ? "-" : "") + padded.dropLast(scale) + "." + padded.suffix(scale)
}

/// A point in GeoJSON order, longitude first.
struct LngLat: Codable {
    let lng: Double
    let lat: Double
}

/// The codec of @haus-fmt/geo's `LatLng` for ``LngLat``: `LatLng(38.7223,
/// -9.1393)` ↔ `[-9.1393, 38.7223]`. The swap happens here, once; the ranges
/// are LatLng's rule, in the package's schema.
struct GeoJSON: SchemaCodec {
    let typeID = "@haus-fmt/geo@1#LatLng"

    func decode(_ value: HausValue) throws -> LngLat {
        guard case .variant(_, let args) = value, case .number(let lat) = args[0], case .number(let lng) = args[1],
            let latitude = Double(lat.literal), let longitude = Double(lng.literal)
        else { throw Rejection(description: "not LatLng") }
        return LngLat(lng: longitude, lat: latitude)
    }

    func encode(_ point: LngLat) throws -> HausValue {
        .variant("LatLng", [.number(try HausNumber("\(point.lat)")), .number(try HausNumber("\(point.lng)"))])
    }
}

/// std/time types take codecs too: `Date("2026-11-09")` ↔ a Foundation `Date`
/// at midnight UTC.
struct DayAsDate: SchemaCodec {
    let typeID = "std/time#Date"
    static let calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    func decode(_ value: HausValue) throws -> Date {
        // std/time already checked the date: this can't fail for a valid Date.
        guard case .variant(_, let args) = value, case .string(let text) = args[0] else {
            throw Rejection(description: "not a Date")
        }
        let parts = text.split(separator: "-").compactMap { Int($0) }
        let components = DateComponents(year: parts[0], month: parts[1], day: parts[2])
        guard let date = Self.calendar.date(from: components) else { throw Rejection(description: "no such day") }
        return date
    }

    func encode(_ date: Date) throws -> HausValue {
        .variant("Date", [.string(Self.text(date))])
    }

    /// `2026-11-09`.
    static func text(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    /// The name of the day of the week: `Monday`.
    static func weekday(_ date: Date) -> String {
        calendar.weekdaySymbols[calendar.component(.weekday, from: date) - 1]
    }
}
