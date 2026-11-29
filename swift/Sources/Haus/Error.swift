/// An error reported by this package. Every error has a ``Code`` from the
/// catalogue (spec §17); an error in text has a ``position`` (spec §8), one in
/// a value written from code a ``path`` (`$.items[2]`). A package's rule's
/// rejection (`rule-rejected`) carries the type id and the rule's name
/// (``type``, ``rule``); a codec's (`codec-rejected`) the type id and the
/// codec's error (``underlyingError``); `missing-rule` every type the program
/// lacks a rule for (``missing``).
///
/// `HausError` is `Hashable` and `Sendable`: two errors are equal when their
/// code, message, position, path, expected, found, type, rule and missing are; the
/// ``underlyingError``, an application's value, takes no part in equality
/// or hashing.
///
/// ```swift
/// do {
///     _ = try parse("{ ok: true }")
/// } catch {
///     print(error.code, error.position!) // booleanLiteral 1:7
/// }
/// ```
public struct HausError: Error, Sendable, Hashable, CustomStringConvertible {
    /// The members, behind one reference: the parser and the writers throw
    /// errors through every level of nesting, and a small error keeps their
    /// stack frames small.
    private final class Details: Sendable {
        let code: Code
        let message: String
        let position: SourcePosition?
        let path: String?
        let expected: String?
        let found: String?
        let type: String?
        let rule: String?
        let missing: [MissingRule]
        let underlying: (any Error)?

        init(
            _ code: Code, _ message: String, _ position: SourcePosition?, _ path: String?, _ expected: String?,
            _ found: String?, type: String? = nil, rule: String? = nil, missing: [MissingRule] = [],
            underlying: (any Error)? = nil
        ) {
            self.code = code
            self.message = message
            self.position = position
            self.path = path
            self.expected = expected
            self.found = found
            self.type = type
            self.rule = rule
            self.missing = missing
            self.underlying = underlying
        }

        var members: [AnyHashable?] { [code, message, position, path, expected, found, type, rule, missing] }
    }

    /// A type the schema reaches whose package's rule the program has no
    /// implementation of, an entry of ``missing`` (`missing-rule`,
    /// spec/packages.md §7).
    public struct MissingRule: Sendable, Hashable {
        /// The type's id: `@acme/ids@1#Id`.
        public let type: String
        /// The rule's name, as the package's manifest gives it: `ulid`.
        public let rule: String

        public init(type: String, rule: String) {
            self.type = type
            self.rule = rule
        }
    }

    private let details: Details

    /// Which mistake this is: the same in every binding.
    public var code: Code { details.code }
    /// What went wrong, for people, without the position. Messages differ
    /// between bindings; codes don't.
    public var message: String { details.message }
    /// Where the error is in the text, for an error in text.
    public var position: SourcePosition? { details.position }
    /// The place in the value, for an error in a value (spec §15): `$.items[2].price`.
    public var path: String? { details.path }
    /// What should be there, where that is natural: `"','"`.
    public var expected: String? { details.expected }
    /// What is there instead, where that is natural: `"'{'"`, `"end of input"`.
    public var found: String? { details.found }
    /// The id of the type whose codec or package's rule rejected the value
    /// (`@haus-fmt/money@1#Currency`), in `codec-rejected` and `rule-rejected`.
    public var type: String? { details.type }
    /// The name of the package's rule that rejected the value (`iso`), in
    /// `rule-rejected`.
    public var rule: String? { details.rule }
    /// Every type the schema reaches whose package's rule the program has no
    /// implementation of, sorted by type id, in `missing-rule`; empty in
    /// every other error.
    public var missing: [MissingRule] { details.missing }
    /// In `codec-rejected`, the error the codec threw (spec §13.4): its cause.
    /// It is no member of ``json``.
    public var underlyingError: (any Error)? { details.underlying }

    init(
        _ code: Code, _ message: String, position: SourcePosition? = nil, path: String? = nil,
        expected: String? = nil, found: String? = nil
    ) {
        details = Details(code, message, position, path, expected, found)
    }

    /// The error with the type id, the rule and the cause of a codec's or a
    /// package's rule's rejection.
    func rejected(type: String, rule: String? = nil, underlying: (any Error)? = nil) -> HausError {
        HausError(
            Details(
                code, message, position, path, expected, found, type: type, rule: rule, underlying: underlying))
    }

    /// `missing-rule`, at no place: the program has no implementation of the
    /// rules of the types `missing`, sorted by type id, which `message` names.
    static func missingRule(_ missing: [MissingRule], _ message: String) -> HausError {
        HausError(Details(.missingRule, message, nil, nil, nil, nil, missing: missing))
    }

    private init(_ details: Details) { self.details = details }

    public static func == (a: HausError, b: HausError) -> Bool { a.details.members == b.details.members }
    public func hash(into hasher: inout Hasher) { hasher.combine(details.members) }

    /// A concrete fix: the catalogue's fix for the code.
    public var hint: String { code.hint }

    /// The documentation of the code.
    public var docs: String { "https://haus-fmt.org/docs/errors#\(code.rawValue)" }

    /// `line:column: message [code]`, leaving out what the error doesn't have.
    public var description: String {
        let place = position.map { "\($0.line):\($0.column): " } ?? path.map { "\($0): " } ?? ""
        return "\(place)\(message) [\(code.rawValue)]"
    }

    /// The error's JSON form (spec §17): code, message, line, column, path,
    /// expected, found, type, rule, missing, hint and docs, leaving out
    /// members that don't apply.
    public var json: String {
        let strings: [(String, String?)] = [
            ("path", path), ("expected", expected), ("found", found), ("type", type), ("rule", rule),
        ]
        var members = [("code", jsonString(code.rawValue)), ("message", jsonString(message))]
        if let position {
            members += [("line", String(position.line)), ("column", String(position.column))]
        }
        members += strings.compactMap { name, value in value.map { (name, jsonString($0)) } }
        if !missing.isEmpty {
            let each = missing.map { m in
                "{\(jsonString("type")):\(jsonString(m.type)),\(jsonString("rule")):\(jsonString(m.rule))}"
            }
            members.append(("missing", "[" + each.joined(separator: ",") + "]"))
        }
        members.append(("hint", jsonString(hint)))
        members.append(("docs", jsonString(docs)))
        return "{" + members.map { "\(jsonString($0)):\($1)" }.joined(separator: ",") + "}"
    }
}

/// A place in text (spec §8): a 1-based line, and a 1-based column counted in
/// code points.
public struct SourcePosition: Sendable, Hashable, CustomStringConvertible {
    public let line: Int
    public let column: Int

    public init(line: Int, column: Int) {
        self.line = line
        self.column = column
    }

    public var description: String { "\(line):\(column)" }
}

/// The position of byte offset `i` of valid UTF-8 text whose first byte is
/// at `start` (spec §8).
func sourcePosition(of i: Int, in b: Bytes, from start: SourcePosition = SourcePosition(line: 1, column: 1))
    -> SourcePosition
{
    let i = min(i, b.count)
    var lines = 0
    var lineStart = 0
    for k in 0..<i where b[k] == ASCII.lf {
        lines += 1
        lineStart = k + 1
    }
    let column = codePoints(in: b[lineStart..<i]) + 1
    return SourcePosition(line: start.line + lines, column: lines == 0 ? start.column + column - 1 : column)
}

// ── text for messages ───────────────────────────────────────────

/// `text` quoted for an error message: quotes and backslashes escaped,
/// control, bidi and line-separator characters as `\u{…}`, and at most 40
/// characters between the quotes as shown, after escaping (spec §9).
func quoteForMessage(_ text: String) -> String {
    let body = capped(text) { c in
        switch c {
        case "\"", "\\": "\\\(c)"
        case _ where needsEscape(c.value): unicodeEscape(c.value)
        default: String(c)
        }
    }
    return "\"" + body + "\""
}

/// `text` as a message shows it (spec §9): each character as `shown` writes
/// it, and at most 40 characters as shown. A longer text keeps the whole
/// pieces that fit in 39 and ends with `…`, so a cut never falls inside an
/// escape.
func capped(_ text: String, _ shown: (Unicode.Scalar) -> String) -> String {
    let maxCharacters = 40
    var pieces: [String] = []
    var used = 0
    for c in text.unicodeScalars {
        let piece = shown(c)
        used += piece.unicodeScalars.count
        // Past 40 as shown: cut, keeping what fits in 39.
        if used > maxCharacters {
            var kept = 0
            let fits = pieces.prefix { p in
                kept += p.unicodeScalars.count
                return kept < maxCharacters
            }
            return fits.joined() + "…"
        }
        pieces.append(piece)
    }
    return pieces.joined()
}

/// `\u{…}` with uppercase hex digits and no leading zeros (spec §12).
func unicodeEscape(_ c: UInt32) -> String {
    "\\u{" + String(c, radix: 16, uppercase: true) + "}"
}

/// `U+0007`: a code point as people write it, at least four hex digits.
func codePointName(_ c: UInt32) -> String {
    let hex = String(c, radix: 16, uppercase: true)
    return "U+" + String(repeating: "0", count: max(0, 4 - hex.count)) + hex
}

/// A JSON string, with the characters writers never write raw escaped
/// (spec §16).
func jsonString(_ s: String) -> String {
    var out: [UInt8] = []
    appendJSONString(s, to: &out)
    return String(decoding: out, as: UTF8.self)
}
