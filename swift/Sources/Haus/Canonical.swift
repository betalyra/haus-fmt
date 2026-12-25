#if canImport(CryptoKit)
    import CryptoKit
#endif

/// The canonical form of a value (spec §12): one exact text, so that two
/// values are equal exactly when their canonical forms are identical.
/// Records are sorted by key, numbers normalized and in decimal, and there is
/// no whitespace outside strings.
///
/// ```swift
/// let v = try parse(#"Order { total: 19.90, id: 0xFF, "x-y": 1e+5 }"#)
/// canonical(v) // Order{id:255,total:19.90,"x-y":1e5}
/// ```
///
/// Every value has one, however deep or long: no limit applies.
public func canonical(_ value: HausValue) -> String {
    Output.text { write(value, HausSpelling.canonical, to: &$0) }
}

/// Gives `sink` the canonical form of a value, in pieces of UTF-8. It fails
/// only with the sink's error.
public func canonical(_ value: HausValue, to sink: ([UInt8]) throws -> Void) throws {
    try Output.pieces(to: sink) { write(value, HausSpelling.canonical, to: &$0) }
}

#if canImport(CryptoKit)
    /// The SHA-256 digest of the canonical form of a value, as 64 lowercase
    /// hex digits (spec §12).
    ///
    /// The hash is unkeyed: anyone who can guess a document can confirm the
    /// guess with its hash (spec §9).
    public func hash(_ value: HausValue) -> String { hashAll([value]) }

    /// The hash of a list of values, such as a whole file (spec §12): the
    /// SHA-256 digest of their canonical forms joined by `,`. A list of one
    /// value hashes like the value, and the empty list to the digest of the
    /// empty text. The items of a stream are hashed one by one with
    /// ``hash(_:)``.
    public func hashAll(_ values: [HausValue]) -> String {
        var digest = SHA256()
        for (i, value) in values.enumerated() {
            if i > 0 { digest.update(data: [ASCII.comma]) }
            Output.pieces(toTotal: { digest.update(data: $0) }) { write(value, HausSpelling.canonical, to: &$0) }
        }
        var hex: [UInt8] = []
        appendHex(digest.finalize(), to: &hex)
        return String(decoding: hex, as: UTF8.self)
    }
#endif

/// The lowercase hex digits.
private let hexDigits = Array("0123456789abcdef".utf8)

/// Appends two lowercase hex digits per byte.
func appendHex(_ bytes: some Sequence<UInt8>, to out: inout [UInt8]) {
    for byte in bytes {
        out.append(hexDigits[Int(byte >> 4)])
        out.append(hexDigits[Int(byte & 0xF)])
    }
}

/// Whether key `a` sorts before key `b`: by their code points, which is the
/// order of their UTF-8 bytes (spec §12).
func precedes(_ a: String, _ b: String) -> Bool {
    a.utf8.lexicographicallyPrecedes(b.utf8)
}
