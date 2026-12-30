// The modes of the fuzzers for the APIs that take no text of a case
// (fuzz/README.md, "Values built in code" and "Relative imports"), each a
// FILE of lines, as the Go runner's:
//
//   swift-runner --build FILE    build instructions (fuzz/README.md, "Values built in code"): `n:HEX` a number from
//                                a literal's text, `s:HEX` a string, `b:HEX` a byte string, `a:N`
//                                an array of the N values that follow, `r:N` a record of N fields
//                                (`k:HEX` and a value each), `v:HEX:N` a variant and its N
//                                arguments, in prefix order; text as hex of generalized UTF-8.
//                                Built with `HausNumber(_:)`, `HausRecord(_:)`, `HausTag(_:)`:
//                                `err CODE` if one refuses, else `ok C H W`, the canonical form
//                                (hex), the hash and `stringify`'s compact text (hex), each
//                                `!CODE` if it fails; the hash `-` where Swift has none (no
//                                CryptoKit, on Linux); `na` for a lone surrogate, which a Swift
//                                string can't hold
//   swift-runner --imports FILE  `ENTRY ROOT` (hex of UTF-8, `-` for no root): `HausSources.read(_:root:)`
//                                and `HausSchema.compile`, no packages given: `ok OWN IMPORTED`
//                                (type names sorted, joined by `,`, `-` for none) or `err CODE`
import Foundation
import Haus

// ── values built in code ────────────────────────────────────────

/// Why a case wasn't built: a constructor's error, text a Swift string can't
/// hold (a lone surrogate), or a line that isn't instructions.
enum BuildStop: Error {
    case refused(HausError)
    case notAString
    case bad
}

/// The constructor's result, or its error as a `BuildStop`.
func refusing<T>(_ body: () throws(HausError) -> T) throws(BuildStop) -> T {
    do throws(HausError) {
        return try body()
    } catch {
        throw .refused(error)
    }
}

/// The text of generalized UTF-8 in hex, if it is UTF-8.
func text(_ hex: Substring) throws(BuildStop) -> String {
    let bytes = unhex(hex)
    let s = String(decoding: bytes, as: UTF8.self)
    guard s.utf8.elementsEqual(bytes) else { throw .notAString }
    return s
}

struct Instructions {
    let tokens: [[Substring]]
    var at = 0

    init(_ line: String) {
        tokens = line.split(separator: " ").map { $0.split(separator: ":", omittingEmptySubsequences: false) }
    }

    mutating func next() throws(BuildStop) -> [Substring] {
        guard at < tokens.count, tokens[at].count >= 2 else { throw .bad }
        at += 1
        return tokens[at - 1]
    }

    /// Whether some text can't be a Swift string: then the case is `na`, whatever else it holds.
    var holdsNonStrings: Bool {
        tokens.contains { t in
            guard t.count >= 2, ["n", "s", "k", "v"].contains(t[0]) else { return false }
            let bytes = unhex(t[1])
            return !String(decoding: bytes, as: UTF8.self).utf8.elementsEqual(bytes)
        }
    }

    /// The next value, its parts built first.
    mutating func value() throws(BuildStop) -> HausValue {
        let t = try next()
        let count = { () throws(BuildStop) -> Int in
            guard let n = Int(t[t.count - 1]), n >= 0 else { throw .bad }
            return n
        }
        switch t[0] {
        case "n":
            let literal = try text(t[1])
            return .number(try refusing { () throws(HausError) in try HausNumber(literal) })
        case "s":
            let s = try text(t[1])
            return try refusing { () throws(HausError) in try .string(s, limits: Limits()) }
        case "b":
            let data = unhex(t[1])
            return try refusing { () throws(HausError) in try .bytes(data, limits: Limits()) }
        case "a":
            var items: [HausValue] = []
            for _ in 0..<(try count()) { items.append(try value()) }
            let built = items
            return try refusing { () throws(HausError) in try .array(built) }
        case "r":
            var fields: [HausRecord.Field] = []
            for _ in 0..<(try count()) {
                let k = try next()
                guard k[0] == "k" else { throw .bad }
                let key = try text(k[1])
                fields.append((key: key, value: try value()))
            }
            let built = fields
            return .record(try refusing { () throws(HausError) in try HausRecord(built) })
        case "v":
            guard t.count == 3 else { throw .bad }
            var args: [HausValue] = []
            for _ in 0..<(try count()) { args.append(try value()) }
            let name = try text(t[1])
            let built = args
            return try refusing { () throws(HausError) in try .variant(HausTag(name), built) }
        default: throw .bad
        }
    }
}

/// Lowercase hex of the bytes.
func hexOf(_ bytes: some Sequence<UInt8>) -> String {
    let digits = Array("0123456789abcdef".utf8)
    var out: [UInt8] = []
    for b in bytes {
        out.append(digits[Int(b >> 4)])
        out.append(digits[Int(b & 15)])
    }
    return String(decoding: out, as: UTF8.self)
}

/// `body`'s text, or `!CODE`.
func part(_ body: () throws(HausError) -> String) -> String {
    do throws(HausError) {
        return try body()
    } catch {
        return "!\(error.code.rawValue)"
    }
}

func buildLine(_ line: String) -> String {
    var instructions = Instructions(line)
    if instructions.holdsNonStrings { return "na" }
    var v: HausValue
    do throws(BuildStop) {
        v = try instructions.value()
    } catch {
        switch error {
        case .refused(let e): return "err \(e.code.rawValue)"
        case .notAString: return "na"
        case .bad: return "crash bad instructions"
        }
    }
    // A value deeper than the stack holds is released a level at a time.
    defer { v.release() }
    let c = hexOf(canonical(v).utf8)
    #if canImport(CryptoKit)
        let h = hash(v)
    #else
        let h = "-"
    #endif
    let w = part { () throws(HausError) in hexOf(try stringify(v, FormatOptions(layout: .compact)).utf8.dropLast()) }
    return "ok \(c) \(h) \(w)"
}

// ── relative imports ────────────────────────────────────────────

/// The names sorted by their UTF-8, joined by `,`; `-` for none.
func sortedNames(_ names: [String]) -> String {
    names.isEmpty ? "-" : names.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }.joined(separator: ",")
}

func importsLine(_ line: String) -> String {
    let parts = line.split(separator: " ")
    guard parts.count == 2 else { return "crash bad line" }
    let entry = String(decoding: unhex(parts[0]), as: UTF8.self)
    let root = parts[1] == "-" ? nil : String(decoding: unhex(parts[1]), as: UTF8.self)
    do throws(HausError) {
        let schema = try HausSchema.compile(try HausSources.read(entry, root: root))
        return "ok \(sortedNames(schema.definitions.map(\.name))) \(sortedNames(schema.imported.map(\.name)))"
    } catch {
        return "err \(error.code.rawValue)"
    }
}
