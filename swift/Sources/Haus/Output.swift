/// Where a writer puts its text: in memory, or in pieces into a sink (spec
/// §7.1, "Memory of writers"). Writers append to it, and call ``goesOn()``
/// after each part, which counts the characters against the text limit, if
/// there is one (spec §11, "Sizes"), and passes pieces on to the sink. Once it
/// has stopped, at the limit or an error of the sink, nothing more is passed
/// on, and writers stop at their next part.
struct Output {
    /// Takes the text in pieces of UTF-8.
    typealias Sink = ([UInt8]) throws -> Void

    /// How many bytes are collected before they are counted and passed on.
    static let pieceSize = 16 << 10

    /// The text written and not passed on.
    private(set) var bytes: [UInt8] = []
    private let sink: Sink?
    /// The most characters, of each item of a stream or of the whole text; nil for no limit.
    private let limit: Int?
    private let perItem: Bool
    /// How many characters the limit still allows after `bytes[..<counted]`.
    private var left: Int
    private var counted = 0
    /// The size of `bytes` at which they are counted and passed on.
    private var checkpoint: Int
    /// The index of the item being written.
    private var item = 0
    /// The error that stopped it: of the limit, or the sink's.
    private var tooLong: HausError?
    private var sinkError: (any Error)?

    private init(sink: Sink?, limit: Int?, perItem: Bool) {
        self.sink = sink
        self.limit = limit
        self.perItem = perItem
        left = limit ?? 0
        checkpoint = sink == nil && limit == nil ? .max : Self.pieceSize
    }

    /// The text that `write` writes.
    static func text(_ write: (inout Output) -> Void) -> String {
        var out = Output(sink: nil, limit: nil, perItem: false)
        write(&out)
        return String(decoding: out.bytes, as: UTF8.self)
    }

    /// The text that `write` writes. `text-too-long` if it has more than
    /// `limit` characters, or with `perItem` an item of it has. It has about
    /// `size` bytes.
    static func text(
        limit: Int?, perItem: Bool = false, size: Int = 0, _ write: (inout Output) throws(HausError) -> Void
    ) throws(HausError) -> String {
        var out = Output(sink: nil, limit: limit, perItem: perItem)
        out.bytes.reserveCapacity(size)
        try write(&out)
        out.pass()
        if let tooLong = out.tooLong { throw tooLong }
        return String(decoding: out.bytes, as: UTF8.self)
    }

    /// Gives `sink` the text that `write` writes, in pieces. It fails with the
    /// sink's error, and as ``text(limit:perItem:_:)`` does.
    static func pieces(
        to sink: Sink, limit: Int? = nil, perItem: Bool = false, _ write: (inout Output) throws(HausError) -> Void
    ) throws {
        try withoutActuallyEscaping(sink) { sink in
            var out = Output(sink: sink, limit: limit, perItem: perItem)
            try write(&out)
            out.pass()
            out.empty()
            if let error = out.sinkError ?? out.tooLong { throw error }
        }
    }

    /// Gives `sink`, which has no errors, the text that `write` writes, in pieces.
    static func pieces(toTotal sink: ([UInt8]) -> Void, _ write: (inout Output) -> Void) {
        withoutActuallyEscaping(sink) { sink in
            var out = Output(sink: sink, limit: nil, perItem: false)
            write(&out)
            out.empty()
        }
    }

    private var stopped: Bool { tooLong != nil || sinkError != nil }

    /// Counts and passes on the text written, once there is a piece of it:
    /// whether to go on writing.
    @inline(__always)
    mutating func goesOn() -> Bool {
        if bytes.count >= checkpoint { pass() }
        return tooLong == nil && sinkError == nil
    }

    /// Counts the text written since the last call. Text over the limit is
    /// dropped: the sink gets what was counted.
    private mutating func pass() {
        if limit != nil {
            let from = counted
            let n = stopped ? 0 : bytes.withUnsafeBufferPointer { codePoints($0, from: from, to: $0.count) }
            if stopped || n > left {
                bytes.removeSubrange(counted...)
                empty()
                if !stopped { tooLong = tooLongError() }
                return
            }
            left -= n
        }
        counted = bytes.count
        if bytes.count >= Self.pieceSize { empty() }
        checkpoint = bytes.count + Self.pieceSize
    }

    /// Passes on the text written, if there is a sink.
    private mutating func empty() {
        guard let sink, !bytes.isEmpty else { return }
        if !stopped {
            do { try sink(bytes) } catch { sinkError = error }
        }
        bytes.removeAll(keepingCapacity: true)
        counted = 0
    }

    private func tooLongError() -> HausError {
        HausError(
            .textTooLong, "the text written is longer than \(limit ?? 0) characters, the text limit",
            path: perItem ? "$[\(item)]" : "$")
    }

    // ── writing ─────────────────────────────────────────────────

    @inline(__always)
    mutating func append(_ byte: UInt8) { bytes.append(byte) }

    @inline(__always)
    static func += (out: inout Output, text: some Sequence<UInt8>) { out.bytes += text }

    /// The comma after a top-level item. With a limit for each item it ends
    /// what is counted for the item, and isn't counted itself (spec §7.2).
    mutating func itemComma() {
        guard let limit, perItem else {
            bytes.append(ASCII.comma)
            return
        }
        pass()
        bytes.append(ASCII.comma)
        counted = bytes.count
        left = limit
        item += 1
    }

    /// Appends `b` with `append`, a piece of whole characters at a time.
    private mutating func inPieces(_ b: Bytes, _ append: (Bytes, inout [UInt8]) -> Void) {
        var from = 0
        while b.count - from > Self.pieceSize {
            var to = from + Self.pieceSize
            while to > from + 1 && isContinuation(b[to]) { to -= 1 }
            append(Bytes(rebasing: b[from..<to]), &bytes)
            from = to
            guard goesOn() else { return }
        }
        append(Bytes(rebasing: b[from...]), &bytes)
    }

    /// Text as it is.
    mutating func text(_ s: String) {
        withUTF8(s) { b in text(b) }
    }

    private mutating func text(_ b: Bytes) { inPieces(b) { $1 += $0 } }

    /// `s` in quotes, with the fewest escapes of `escape`.
    mutating func quoted(_ s: String, escaping escape: Escaping = Haus.escape) {
        bytes.append(ASCII.quote)
        withUTF8(s) { b in inPieces(b) { appendEscaped($0, to: &$1, escaping: escape) } }
        bytes.append(ASCII.quote)
    }

    /// A scalar as written in the source: see ``appendSpelling(_:to:)``.
    mutating func spelling(_ text: [UInt8]) {
        text.withUnsafeBufferPointer { b in inPieces(b) { appendSpelling($0, to: &$1) } }
    }

    /// Two lowercase hex digits per byte.
    mutating func hex(_ data: [UInt8]) {
        for start in stride(from: 0, to: data.count, by: Self.pieceSize) {
            appendHex(data[start..<min(start + Self.pieceSize, data.count)], to: &bytes)
            guard goesOn() else { return }
        }
    }

    /// The byte string literal `x"…"`.
    mutating func bytesLiteral(_ data: [UInt8]) {
        bytes += #"x""#.utf8
        hex(data)
        bytes.append(ASCII.quote)
    }

    /// The key of a record: bare if it is an identifier.
    mutating func key(_ key: String) {
        let isBare = withUTF8(key) { b in
            guard isIdentifier(b) else { return false }
            text(b)
            return true
        }
        if !isBare { quoted(key) }
    }

    mutating func spaces(_ n: Int) { bytes += repeatElement(ASCII.space, count: n) }

    /// A string with line feeds as a `"""` block string, its lines indented by
    /// `indent` spaces (spec §11).
    mutating func blockString(_ s: String, indent: Int) {
        bytes += #"""""#.utf8
        bytes.append(ASCII.lf)
        withUTF8(s) { b in
            var start = 0
            while true {
                let end = b[start...].firstIndex(of: ASCII.lf) ?? b.count
                if end > start {
                    spaces(indent)
                    blockLine(Bytes(rebasing: b[start..<end]))
                }
                bytes.append(ASCII.lf)
                guard end < b.count, goesOn() else { return }
                start = end + 1
            }
        }
        spaces(indent)
        bytes += #"""""#.utf8
    }

    /// One content line of a block string: a quote followed by two more is
    /// escaped, a carriage return is `\r`, and the last character is escaped
    /// if it is a space or tab, so that no line ends in one (spec §11).
    private mutating func blockLine(_ b: Bytes) {
        let blank = b.last.flatMap { $0 == ASCII.space || $0 == ASCII.tab ? $0 : nil }
        let end = blank == nil ? b.count : b.count - 1
        var plain = 0
        while let (at, special) = nextSpecial(b, from: plain, to: end) {
            inPieces(Bytes(rebasing: b[plain..<at])) { $1 += $0 }
            switch special {
            case .quote where !b[at...].starts(with: #"""""#.utf8): bytes.append(ASCII.quote)
            case .control(ASCII.tab): bytes.append(ASCII.tab)
            default: escape(special, at: at, in: b, to: &bytes)
            }
            plain = at + special.width
            guard goesOn() else { return }
        }
        inPieces(Bytes(rebasing: b[plain..<end])) { $1 += $0 }
        switch blank {
        case ASCII.space: bytes += #"\u{20}"#.utf8
        case ASCII.tab: bytes += #"\t"#.utf8
        default: break
        }
    }
}
