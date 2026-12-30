/// Reads the top-level values of a file or stream (spec §6) from chunks of
/// UTF-8, one value at a time. It gives the values and the first error in the
/// order of the stream, whatever the chunks: a value as soon as the comma
/// after it is read, and an error in a value no later than that. A line break
/// in a `"…"` string, text after an opening `"""` and a closing bracket that
/// doesn't match end a value where they are, without waiting for a comma, and
/// so does a `#haus` at the start of the stream (`version-directive`).
/// Errors carry the line and column in the whole input. UTF-8 is checked as
/// each chunk arrives (spec §4).
///
/// ```swift
/// var reader = StreamReader(strict: true)
/// for try await chunk in socket {
///     reader.push(chunk)
///     while let value = try reader.next() { handle(value) }
/// }
/// reader.finish()
/// while let value = try reader.next() { handle(value) } // stream-truncated if the last value has no comma
/// ```
///
/// Read so, with ``next()`` called until it gives nil after each chunk, it
/// holds at most the chunk and the text of one value, whose characters
/// ``Limits/maxTextLength`` bounds (`text-too-long`).
///
/// ``HausValues`` does the same for an `AsyncSequence` of chunks.
public struct StreamReader: Sendable {
    private let limits: Limits
    /// Requires a comma after the last value (spec §6).
    public let strict: Bool
    /// The error of the limits, or the first error read: sticky.
    private var failure: HausError?
    /// The input from the start of the current value on.
    private var input = InputBuffer()
    /// The current value is the first of the stream.
    private var first = true
    /// The position of the current value in the whole input.
    private var line = 1
    private var column = 1
    private var scanner = StreamScanner()

    /// A reader with these limits; with `strict`, a stream must end with a
    /// comma after its last value, so that one cut off after a
    /// complete-looking value is reported (`stream-truncated`) instead of
    /// read as valid.
    public init(limits: Limits = Limits(), strict: Bool = false) {
        self.limits = limits
        self.strict = strict
        do {
            _ = try limits.checked()
        } catch {
            failure = error
        }
    }

    /// Adds a chunk of UTF-8 to the input. After ``finish()`` there is no more
    /// input: calling it then is a mistake in the program, not in the data,
    /// and stops the program (a failed precondition).
    public mutating func push(_ chunk: some Collection<UInt8>) {
        precondition(!input.ended, "StreamReader: push after finish")
        // After an error nothing more is read.
        guard failure == nil else { return }
        scanner.position -= input.push(chunk)
    }

    /// Adds a chunk of text to the input, as bytes are added: never after
    /// ``finish()``.
    public mutating func push(_ chunk: String) {
        push(chunk.utf8)
    }

    /// Ends the input: ``next()`` then reads the last value, which in strict
    /// mode must be followed by a comma.
    public mutating func finish() { input.finish() }

    /// The next value; nil if it needs more input, or after ``finish()`` if
    /// there are no more values. After an error, it throws that error again.
    public mutating func next() throws(HausError) -> HausValue? {
        if let failure { throw failure }
        do {
            return try read()
        } catch {
            failure = error
            input = InputBuffer()
            throw error
        }
    }

    /// The next value, or nil if more input is needed or there is none.
    private mutating func read() throws(HausError) -> HausValue? {
        while true {
            switch scan() {
            case .comma(let at):
                // Without a value only for whitespace and comments: impossible before a comma, but harmless.
                if let value = try take(to: at + 1) { return value }
            case .end(let at):
                _ = try take(to: at)
                // The parser finds a mistake at every such place: not reached.
                throw HausError(
                    .unexpectedCloser, "a value that can't go on", position: SourcePosition(line: line, column: column))
            case .tooLong:
                // At the first character counted: after the previous comma, or
                // the first of the stream, after a byte order mark (spec §7.2).
                throw limits.textTooLong(
                    "a top-level value",
                    at: SourcePosition(line: line, column: column + (first && scanner.hasMark ? 1 : 0)))
            case .more:
                return try rest()
            }
        }
    }

    /// Scans on for the end of the current value.
    private mutating func scan() -> StreamScanner.Found {
        let (start, first, limit) = (input.start, first, limits.maxTextLength)
        // Taken out, so that it is changed in place while the input is read.
        var scanner = StreamScanner()
        swap(&scanner, &self.scanner)
        defer { self.scanner = scanner }
        return input.withText { b in scanner.scan(b, from: start, first: first, limit: limit) }
    }

    /// The rest of the input, after the last comma, once it has ended.
    private mutating func rest() throws(HausError) -> HausValue? {
        let (start, end) = (input.start, scanner.position)
        // Text after an opening """ ends the value at a carriage return, before an invalid byte after it.
        if input.isInvalid && scanner.mode != .openingReturn {
            move(to: end)
            throw HausError(.invalidUtf8, "invalid UTF-8", position: SourcePosition(line: line, column: column))
        }
        guard input.ended || input.isInvalid, start < end else { return nil }
        let value = try take(to: end)
        if value != nil && strict {
            throw HausError(
                .streamTruncated, "the stream ends without a comma after its last value, which may be cut off",
                position: SourcePosition(line: line, column: column), expected: "','", found: "end of input")
        }
        return value
    }

    /// Parses the text of the current value, up to `end`: whitespace and
    /// comments, at most one value, and the comma after it, if any. It moves
    /// past it. Nil if there is no value.
    private mutating func take(to end: Int) throws(HausError) -> HausValue? {
        let value = try input.withText { (b) throws(HausError) in
            var p = Parser(Bytes(rebasing: b[input.start..<end]), limits: limits, keep: false)
            p.fileStart = first
            p.isChecked = true
            (p.line, p.column) = (line, column)
            // Two values would need a comma between them, which ends the text.
            return try p.file().values.first
        }
        move(to: end)
        first = false
        scanner = StreamScanner(from: end)
        return value
    }

    /// Moves the current place to `end`, keeping its position.
    private mutating func move(to end: Int) {
        let position = input.withText { b in
            let text = Bytes(rebasing: b[input.start..<end])
            return sourcePosition(of: text.count, in: text, from: SourcePosition(line: line, column: column))
        }
        (line, column) = (position.line, position.column)
        input.start = end
    }
}

/// Finds where the values of a stream end (spec §6). It knows where strings,
/// comments and brackets are, as the parser takes them; the parser checks
/// everything else. It reads a byte at a time, and never needs the next one.
struct StreamScanner {
    /// What the scanner is inside of, or what it has just read when the next
    /// byte decides what that is.
    enum Mode: UInt8 {
        case code
        /// A `/`, which may start a comment.
        case afterSlash
        case lineComment
        case blockComment
        /// A `"`, which starts a string.
        case afterQuote
        /// Two: an empty string, or the start of an opening `"""`.
        case afterQuotes
        case string
        /// After a backslash.
        case stringEscape
        /// On the line of an opening `"""`.
        case opening
        /// There, after a carriage return.
        case openingReturn
        case blockString
        case blockEscape
        case bytes
    }

    /// What a scan found.
    enum Found {
        /// The comma after the value, at this offset.
        case comma(Int)
        /// The value can't go on: its text ends at this offset, with an error in it.
        case end(Int)
        /// More characters than the text limit.
        case tooLong
        /// The value goes on after the input so far.
        case more
    }

    /// How far it has read.
    var position = 0
    private(set) var mode = Mode.code
    /// The stream starts with a byte order mark.
    private(set) var hasMark = false
    /// The characters of the value so far, without a byte order mark.
    private var characters = 0
    /// The closers of the open brackets.
    private var open: [UInt8] = []
    /// In code: the previous byte is `[A-Za-z0-9_]`.
    private var word = false
    /// In code: the previous byte is an `x` that starts a word.
    private var bytesPrefix = false
    /// In a block comment: how deep, and the previous byte if it is a `/` or `*` not used yet.
    private var comments = 0
    private var last: UInt8 = 0
    /// In a block string: the quotes just read.
    private var quotes = 0

    init(from position: Int = 0) { self.position = position }

    /// For each byte, the modes in which it may change something, a bit each.
    /// In a mode that has no long runs, every byte may.
    private static let stops: [UInt16] = {
        let runs: [(mode: Mode, stops: String)] = [
            (.code, ",{}[]()/\"x"), (.lineComment, "\n"), (.blockComment, "/*"), (.string, "\"\\\n"),
            (.blockString, "\"\\"), (.bytes, "\"\n"),
        ]
        var table = [UInt16](repeating: runs.reduce(.max) { $0 & ~(1 << $1.mode.rawValue) }, count: 256)
        for run in runs {
            for c in run.stops.utf8 { table[Int(c)] |= 1 << run.mode.rawValue }
        }
        return table
    }()

    /// Goes past a run of bytes that change nothing.
    private mutating func skipRun(_ b: Bytes) {
        let (from, stops, bit) = (position, Self.stops, UInt16(1) << mode.rawValue)
        while position < b.count && stops[Int(b[position])] & bit == 0 { position += 1 }
        guard position > from else { return }
        characters += codePoints(b, from: from, to: position)
        (word, bytesPrefix, last, quotes) = (isIdent(b[position - 1]), false, 0, 0)
    }

    /// Where the `s` of a `#haus` that starts the stream ends, if it does (spec §10).
    private func directiveEnd(_ b: Bytes, from start: Int) -> Int? {
        let at = start + (hasMark ? byteOrderMark.count : 0)
        return b[at...].starts(with: "#haus".utf8) ? at + "#haus".utf8.count : nil
    }

    /// Reads on in the input so far, where the current value starts at
    /// `start`, up to the end of the value.
    mutating func scan(_ b: Bytes, from start: Int, first: Bool, limit: Int) -> Found {
        if first && position == start && !hasMark && b[start...].starts(with: byteOrderMark) {
            // The byte order mark isn't part of the first value.
            (position, hasMark) = (start + byteOrderMark.count, true)
        }
        // A version directive ends the item at its `s`: a later version wrote the rest (spec §6).
        if first, let end = directiveEnd(b, from: start), limit >= "#hau".utf8.count { return .end(end) }
        while true {
            skipRun(b)
            // Whether a carriage return after an opening """ counts, the next byte says.
            guard characters <= limit || mode == .openingReturn else { return .tooLong }
            guard position < b.count else { return .more }
            if let found = step(b, limit) { return found }
        }
    }

    /// Reads the byte at the position, or only changes the mode for it.
    private mutating func step(_ b: Bytes, _ limit: Int) -> Found? {
        let c = b[position]
        switch mode {
        case .code:
            var (isWord, isPrefix) = (false, false)
            switch c {
            case ASCII.comma: if open.isEmpty { return .comma(position) }
            case ASCII.openBrace: open.append(ASCII.closeBrace)
            case ASCII.openBracket: open.append(ASCII.closeBracket)
            case ASCII.openParen: open.append(ASCII.closeParen)
            case ASCII.closeBrace, ASCII.closeBracket, ASCII.closeParen:
                guard open.last == c else { return .end(position + 1) }
                open.removeLast()
            case ASCII.slash: mode = .afterSlash
            case ASCII.quote: mode = bytesPrefix ? .bytes : .afterQuote
            case ASCII.x: (isWord, isPrefix) = (true, !word)
            default: isWord = isIdent(c)
            }
            (word, bytesPrefix) = (isWord, isPrefix)
        case .afterSlash:
            switch c {
            case ASCII.slash: mode = .lineComment
            case ASCII.star: (mode, comments, last) = (.blockComment, 1, 0)
            default:
                mode = .code
                return nil
            }
        case .lineComment:
            mode = .code  // a line feed
        case .blockComment:
            switch (last, c) {
            case (ASCII.slash, ASCII.star): (comments, last) = (comments + 1, 0)
            case (ASCII.star, ASCII.slash): (comments, last) = (comments - 1, 0)
            default: last = c
            }
            if comments == 0 { mode = .code }
        case .afterQuote:
            guard c == ASCII.quote else {
                mode = .string
                return nil
            }
            mode = .afterQuotes
        case .afterQuotes:
            guard c == ASCII.quote else {
                mode = .code
                return nil
            }
            mode = .opening
        case .string, .stringEscape, .bytes:
            if c == ASCII.lf { return .end(position + 1) }
            if mode == .stringEscape {
                mode = .string
            } else {
                mode = c == ASCII.backslash ? .stringEscape : .code
            }
        case .opening:
            switch c {
            case ASCII.space, ASCII.tab: break
            case ASCII.lf: (mode, quotes) = (.blockString, 0)
            case ASCII.cr: mode = .openingReturn
            default:
                var next = position + 1
                while next < b.count && isContinuation(b[next]) { next += 1 }
                return .end(next)
            }
        case .openingReturn:
            // Without a line feed after it, the value ends at the carriage return, which is counted.
            guard c == ASCII.lf else { return characters - 1 > limit ? .tooLong : .end(position) }
            (mode, quotes) = (.blockString, 0)
        case .blockString:
            if c == ASCII.backslash {
                (mode, quotes) = (.blockEscape, 0)
            } else {
                quotes += 1
                if quotes == 3 { mode = .code }
            }
        case .blockEscape:
            mode = .blockString
        }
        if !isContinuation(c) { characters += 1 }
        position += 1
        return nil
    }
}

/// The values of a stream of UTF-8 chunks, read by a ``StreamReader``.
///
/// ```swift
/// for try await value in HausValues(chunks, strict: true) { handle(value) }
/// ```
///
/// A value is given as soon as its comma arrives. An error of `chunks` comes
/// after the values before it.
public struct HausValues<Chunks: AsyncSequence>: AsyncSequence
where Chunks.Element: Collection, Chunks.Element.Element == UInt8 {
    public typealias Element = HausValue

    let chunks: Chunks
    let limits: Limits
    let strict: Bool

    public init(_ chunks: Chunks, limits: Limits = Limits(), strict: Bool = false) {
        self.chunks = chunks
        self.limits = limits
        self.strict = strict
    }

    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(chunks: chunks.makeAsyncIterator(), reader: StreamReader(limits: limits, strict: strict))
    }

    public struct AsyncIterator: AsyncIteratorProtocol {
        var chunks: Chunks.AsyncIterator
        var reader: StreamReader
        var ended = false

        public mutating func next() async throws -> HausValue? {
            while true {
                if let value = try reader.next() { return value }
                if ended { return nil }
                do {
                    if let chunk = try await chunks.next() {
                        reader.push(chunk)
                        continue
                    }
                } catch {
                    // The values before the source's error were given; what
                    // follows them was cut off, and is no value.
                    ended = true
                    throw error
                }
                reader.finish()
                ended = true
            }
        }
    }
}

extension HausValues: Sendable where Chunks: Sendable {}
