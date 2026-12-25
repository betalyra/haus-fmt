// Distinct, lossless `RawRepresentable` host types for the eight `std/time`
// types (spec §13.2, §13.4). Each holds its exact haus text without
// normalizing: `.250` and `.25`, `Z` and `+00:00` stay distinct values with
// exact haus equality.

/// Shared internal conformance for the eight `std/time` wrapper structs,
/// allowing `SchemaDecoder` and `SchemaEncoder` to dispatch them generically.
protocol HausTimeCoding: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible
where RawValue == String {
    static var hausTimeType: String { get }
    init(_ rawValue: String) throws(HausError)
    init(valid rawValue: String)
}

extension HausTimeCoding {
    public init(from decoder: any Decoder) throws {
        if let haus = decoder as? SchemaDecoder {
            self = try haus.time(Self.self)
        } else {
            self = try Self(decoder.singleValueContainer().decode(String.self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        if let haus = encoder as? SchemaEncoder {
            haus.store(.unchecked(HausTag(valid: Self.hausTimeType), [.string(rawValue)]))
        } else {
            var container = encoder.singleValueContainer()
            try container.encode(rawValue)
        }
    }
}

/// A `std/time#Date`: RFC 3339 full-date (`YYYY-MM-DD`, years `0000`–`9999`,
/// proleptic Gregorian calendar), kept as its exact haus spelling.
public struct HausDate: HausTimeCoding {
    static let hausTimeType = "Date"

    /// The exact validated haus spelling (`YYYY-MM-DD`).
    public let rawValue: String

    /// Validates `rawValue` against `std/time#Date`'s rule (exact spelling,
    /// no normalizing). Throws `invalid-time` if invalid.
    public init(_ rawValue: String) throws(HausError) {
        try checkTime(Self.hausTimeType, rawValue)
        self.rawValue = rawValue
    }

    /// Strict validating constructor accepting exact `std/time#Date` spellings only.
    public static func make(_ rawValue: String) throws(HausError) -> HausDate {
        try HausDate(rawValue)
    }

    /// `RawRepresentable`: returns `nil` unless `rawValue` is an exact valid `std/time#Date` spelling.
    public init?(rawValue: String) {
        guard timeError(Self.hausTimeType, rawValue) == nil else { return nil }
        self.rawValue = rawValue
    }

    init(valid rawValue: String) { self.rawValue = rawValue }

    public var description: String { rawValue }
}

/// A `std/time#Time`: RFC 3339 partial-time (`hh:mm:ss[.f]`, no leap second),
/// kept as its exact haus spelling (`.250` ≠ `.25`).
public struct HausTime: HausTimeCoding {
    static let hausTimeType = "Time"

    /// The exact validated haus spelling (`hh:mm:ss[.f]`).
    public let rawValue: String

    /// Validates `rawValue` against `std/time#Time`'s rule (exact spelling,
    /// no normalizing). Throws `invalid-time` if invalid.
    public init(_ rawValue: String) throws(HausError) {
        try checkTime(Self.hausTimeType, rawValue)
        self.rawValue = rawValue
    }

    /// Strict validating constructor accepting exact `std/time#Time` spellings only.
    public static func make(_ rawValue: String) throws(HausError) -> HausTime {
        try HausTime(rawValue)
    }

    /// `RawRepresentable`: returns `nil` unless `rawValue` is an exact valid `std/time#Time` spelling.
    public init?(rawValue: String) {
        guard timeError(Self.hausTimeType, rawValue) == nil else { return nil }
        self.rawValue = rawValue
    }

    init(valid rawValue: String) { self.rawValue = rawValue }

    public var description: String { rawValue }
}

/// A `std/time#DateTime`: RFC 3339 date-time without an offset
/// (`YYYY-MM-DDThh:mm:ss[.f]`), kept as its exact haus spelling.
public struct HausDateTime: HausTimeCoding {
    static let hausTimeType = "DateTime"

    /// The exact validated haus spelling (`YYYY-MM-DDThh:mm:ss[.f]`).
    public let rawValue: String

    /// Validates `rawValue` against `std/time#DateTime`'s rule (exact
    /// spelling, no normalizing). Throws `invalid-time` if invalid.
    public init(_ rawValue: String) throws(HausError) {
        try checkTime(Self.hausTimeType, rawValue)
        self.rawValue = rawValue
    }

    /// Strict validating constructor accepting exact `std/time#DateTime` spellings only.
    public static func make(_ rawValue: String) throws(HausError) -> HausDateTime {
        try HausDateTime(rawValue)
    }

    /// `RawRepresentable`: returns `nil` unless `rawValue` is an exact valid `std/time#DateTime` spelling.
    public init?(rawValue: String) {
        guard timeError(Self.hausTimeType, rawValue) == nil else { return nil }
        self.rawValue = rawValue
    }

    init(valid rawValue: String) { self.rawValue = rawValue }

    public var description: String { rawValue }
}

/// A `std/time#Instant`: RFC 3339 date-time with offset (`Z` or `±hh:mm`),
/// kept as its exact haus spelling (`Z` ≠ `+00:00`, `.250` ≠ `.25`).
public struct HausInstant: HausTimeCoding {
    static let hausTimeType = "Instant"

    /// The exact validated haus spelling (`YYYY-MM-DDThh:mm:ss[.f](Z|±hh:mm)`).
    public let rawValue: String

    /// Validates `rawValue` against `std/time#Instant`'s rule (exact
    /// spelling, no normalizing). Throws `invalid-time` if invalid.
    public init(_ rawValue: String) throws(HausError) {
        try checkTime(Self.hausTimeType, rawValue)
        self.rawValue = rawValue
    }

    /// Strict validating constructor accepting exact `std/time#Instant` spellings only.
    public static func make(_ rawValue: String) throws(HausError) -> HausInstant {
        try HausInstant(rawValue)
    }

    /// `RawRepresentable`: returns `nil` unless `rawValue` is an exact valid `std/time#Instant` spelling.
    public init?(rawValue: String) {
        guard timeError(Self.hausTimeType, rawValue) == nil else { return nil }
        self.rawValue = rawValue
    }

    init(valid rawValue: String) { self.rawValue = rawValue }

    public var description: String { rawValue }
}

/// A `std/time#ZonedDateTime`: RFC 9557 instant with one `[zone]`
/// (`YYYY-MM-DDThh:mm:ss[.f](Z|±hh:mm)[zone]`), kept as its exact haus spelling.
public struct HausZonedDateTime: HausTimeCoding {
    static let hausTimeType = "ZonedDateTime"

    /// The exact validated haus spelling.
    public let rawValue: String

    /// Validates `rawValue` against `std/time#ZonedDateTime`'s rule (exact
    /// spelling, no normalizing). Throws `invalid-time` if invalid.
    public init(_ rawValue: String) throws(HausError) {
        try checkTime(Self.hausTimeType, rawValue)
        self.rawValue = rawValue
    }

    /// Strict validating constructor accepting exact `std/time#ZonedDateTime` spellings only.
    public static func make(_ rawValue: String) throws(HausError) -> HausZonedDateTime {
        try HausZonedDateTime(rawValue)
    }

    /// `RawRepresentable`: returns `nil` unless `rawValue` is an exact valid `std/time#ZonedDateTime` spelling.
    public init?(rawValue: String) {
        guard timeError(Self.hausTimeType, rawValue) == nil else { return nil }
        self.rawValue = rawValue
    }

    init(valid rawValue: String) { self.rawValue = rawValue }

    public var description: String { rawValue }
}

/// A `std/time#Duration`: ISO 8601 duration (`-?P…`), kept as its exact haus
/// spelling (`PT0S` ≠ `PT0.000S`).
public struct HausDuration: HausTimeCoding {
    static let hausTimeType = "Duration"

    /// The exact validated haus spelling.
    public let rawValue: String

    /// Validates `rawValue` against `std/time#Duration`'s rule (exact
    /// spelling, no normalizing). Throws `invalid-time` if invalid.
    public init(_ rawValue: String) throws(HausError) {
        try checkTime(Self.hausTimeType, rawValue)
        self.rawValue = rawValue
    }

    /// Strict validating constructor accepting exact `std/time#Duration` spellings only.
    public static func make(_ rawValue: String) throws(HausError) -> HausDuration {
        try HausDuration(rawValue)
    }

    /// `RawRepresentable`: returns `nil` unless `rawValue` is an exact valid `std/time#Duration` spelling.
    public init?(rawValue: String) {
        guard timeError(Self.hausTimeType, rawValue) == nil else { return nil }
        self.rawValue = rawValue
    }

    init(valid rawValue: String) { self.rawValue = rawValue }

    public var description: String { rawValue }
}

/// A `std/time#YearMonth`: RFC 3339 year and month (`YYYY-MM`), kept as its
/// exact haus spelling.
public struct HausYearMonth: HausTimeCoding {
    static let hausTimeType = "YearMonth"

    /// The exact validated haus spelling (`YYYY-MM`).
    public let rawValue: String

    /// Validates `rawValue` against `std/time#YearMonth`'s rule (exact
    /// spelling, no normalizing). Throws `invalid-time` if invalid.
    public init(_ rawValue: String) throws(HausError) {
        try checkTime(Self.hausTimeType, rawValue)
        self.rawValue = rawValue
    }

    /// Strict validating constructor accepting exact `std/time#YearMonth` spellings only.
    public static func make(_ rawValue: String) throws(HausError) -> HausYearMonth {
        try HausYearMonth(rawValue)
    }

    /// `RawRepresentable`: returns `nil` unless `rawValue` is an exact valid `std/time#YearMonth` spelling.
    public init?(rawValue: String) {
        guard timeError(Self.hausTimeType, rawValue) == nil else { return nil }
        self.rawValue = rawValue
    }

    init(valid rawValue: String) { self.rawValue = rawValue }

    public var description: String { rawValue }
}

/// A `std/time#TimeZone`: syntactic IANA zone name or numeric offset
/// (`±hh:mm`), kept as its exact haus spelling.
public struct HausTimeZone: HausTimeCoding {
    static let hausTimeType = "TimeZone"

    /// The exact validated haus spelling.
    public let rawValue: String

    /// Validates `rawValue` against `std/time#TimeZone`'s rule (exact
    /// spelling, no normalizing). Throws `invalid-time` if invalid.
    public init(_ rawValue: String) throws(HausError) {
        try checkTime(Self.hausTimeType, rawValue)
        self.rawValue = rawValue
    }

    /// Strict validating constructor accepting exact `std/time#TimeZone` spellings only.
    public static func make(_ rawValue: String) throws(HausError) -> HausTimeZone {
        try HausTimeZone(rawValue)
    }

    /// `RawRepresentable`: returns `nil` unless `rawValue` is an exact valid `std/time#TimeZone` spelling.
    public init?(rawValue: String) {
        guard timeError(Self.hausTimeType, rawValue) == nil else { return nil }
        self.rawValue = rawValue
    }

    init(valid rawValue: String) { self.rawValue = rawValue }

    public var description: String { rawValue }
}
