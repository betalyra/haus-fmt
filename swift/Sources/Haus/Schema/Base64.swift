// Base64 (RFC 4648 §4), for the bytes of schema-based JSON (spec §16.3).

private let base64Alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)

/// The value of each base64 digit; nil for other bytes.
private let base64Values: [UInt8?] = (0...255).map { c in base64Alphabet.firstIndex(of: UInt8(c)).map(UInt8.init) }

/// Writes `bytes` in base64 with padding.
func writeBase64(_ bytes: [UInt8], to out: inout Output) {
    for start in stride(from: 0, to: bytes.count, by: 3) {
        let end = min(start + 3, bytes.count)
        var n: UInt32 = 0
        for i in start..<start + 3 { n = n << 8 | (i < end ? UInt32(bytes[i]) : 0) }
        for k in 0..<4 {
            out.append(k <= end - start ? base64Alphabet[Int(n >> (18 - 6 * k) & 0x3F)] : UInt8(ascii: "="))
        }
        guard out.goesOn() else { return }
    }
}

/// Decodes canonical padded base64 (RFC 4648 §4): no whitespace, no URL
/// alphabet, zero pad bits. Nil for anything else.
func fromBase64(_ s: String) -> [UInt8]? {
    let digits = Array(s.utf8)
    guard digits.count % 4 == 0 else { return nil }
    let padding = digits.reversed().prefix { $0 == UInt8(ascii: "=") }.count
    guard padding <= 2 else { return nil }
    var out: [UInt8] = []
    out.reserveCapacity(digits.count / 4 * 3)
    for start in stride(from: 0, to: digits.count, by: 4) {
        let group = digits[start..<(start + 4)]
        let pad = start + 4 == digits.count ? padding : 0
        var n: UInt32 = 0
        for c in group.dropLast(pad) {
            guard let v = base64Values[Int(c)] else { return nil }
            n = n << 6 | UInt32(v)
        }
        n <<= 6 * UInt32(pad)
        // The pad bits are zero.
        guard n & ((1 << (8 * UInt32(pad))) - 1) == 0 else { return nil }
        for k in 0..<(3 - pad) { out.append(UInt8(truncatingIfNeeded: n >> (16 - 8 * UInt32(k)))) }
    }
    return out
}
