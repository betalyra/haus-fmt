/// Counts the steps of one decode, and ends one that takes more than any
/// schema that loads can need (spec §15, "The cost of decoding"): a mistake of
/// this package, found before it grows with the input (spec §9, item 8).
///
/// Counting the input takes a pass over it, so that is put off until the
/// steps pass what is surely allowed: 8 for each character of the canonical
/// form, whose length the value has (an escaped character, the longest, has 8
/// and allows 65; what else a value is written with has at most 7, and it
/// allows 225).
struct Meter {
    /// The most steps for each value of the input, for each character of its
    /// strings, numbers, tags and keys and hex digit of its bytes (counted as
    /// bytes of UTF-8, in the steps and in what they allow), and once.
    static let perValue: Int64 = 225
    static let perCharacter: Int64 = 65
    static let once: Int64 = 1024

    private let root: HausValue
    private(set) var steps: Int64 = 0
    private var most: Int64
    /// `most` is what the input allows.
    private var isCounted = false

    init(_ root: HausValue) {
        self.root = root
        most = Self.once + 8 * Int64(root.extent.length)
    }

    /// Adds `n` steps: the most allowed, if they are more than that.
    @inline(__always)
    mutating func count(_ n: Int64) -> Int64? {
        steps += n
        return steps <= most ? nil : recount()
    }

    @inline(never)
    private mutating func recount() -> Int64? {
        if !isCounted {
            isCounted = true
            most = Self.allowed(root)
        }
        return steps <= most ? nil : most
    }

    /// The most steps that decoding `v` may take.
    static func allowed(_ v: HausValue) -> Int64 {
        var n = once
        var pending = [v]
        while let v = pending.popLast() {
            n += perValue + perCharacter * characters(v)
            switch v {
            case .array(let items): pending += items.elements
            case .variant(_, let args): pending += args.elements
            case .record(let r):
                for (key, x) in r.fields {
                    n += perCharacter * Int64(key.utf8.count)
                    pending.append(x)
                }
            case .number, .string, .bytes: break
            }
        }
        return n
    }
}

/// The characters of `v` itself, without its keys and its parts.
func characters(_ v: HausValue) -> Int64 {
    switch v {
    case .string(let s): Int64(s.utf8.count)
    case .number(let n): Int64(n.literal.utf8.count)
    case .bytes(let b): 2 * Int64(b.count)
    case .variant(let tag, _): Int64(tag.name.utf8.count)
    case .array, .record: 0
    }
}
