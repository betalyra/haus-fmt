// JSON Lines (spec §16, "Streams"): one JSON text per value, each followed
// by a line feed. Readers accept a missing line feed after the last value
// and CR LF line ends; an empty line is an error. A byte order mark is
// ignored only at the start of the stream.

/// Reads JSON Lines (spec §16, "Streams") from chunks of UTF-8, one line at
/// a time: self-describing JSON (an envelope per line, §16.2) or the JSON
/// import (§16.1), and with ``SchemaType/jsonLinesReader(limits:)`` the
/// schema-based JSON of a type. A line has at most the characters of the text
/// limit, its end not counted (`text-too-long`), which bounds what the reader
/// holds when ``next()`` is called until it gives nil after each chunk.
///
/// ```swift
/// var reader = JSONLinesReader(.selfDescribing)
/// for try await chunk in socket {
///     reader.push(chunk)
///     while let value = try reader.next() { handle(value) }
/// }
/// reader.finish()
/// while let value = try reader.next() { handle(value) } // the last line may lack its line feed
/// ```
///
/// An error in a line's text has its line in the whole stream; an error
/// with a path starts with the line's index: `$[3]._value._num`.
public struct JSONLinesReader<Value>: Sendable {
    /// Reads one line, UTF-8 within the text limit: its text, the limits, and
    /// whether it is the first.
    typealias Convert = @Sendable (Bytes, Limits, _ first: Bool) throws(HausError) -> Value

    private let convert: Convert
    private let limits: Limits
    /// The error of the limits, or the first error read: sticky.
    private var failure: HausError?
    /// The input from the start of the current line on.
    private var input = InputBuffer()
    /// How far the input has been searched for the current line's line feed,
    /// and its characters up to there.
    private var scanned = 0
    private var characters = 0
    /// The index of the current line.
    private var line = 0

    init(limits: Limits, convert: @escaping Convert) {
        self.limits = limits
        self.convert = convert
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
        precondition(!input.ended, "JSONLinesReader: push after finish")
        guard failure == nil else { return }
        scanned -= input.push(chunk)
    }

    /// Adds a chunk of text to the input.
    public mutating func push(_ chunk: String) { push(chunk.utf8) }

    /// Ends the input: ``next()`` then reads the last line, which needs no
    /// line feed.
    public mutating func finish() { input.finish() }

    /// The next value; nil if it needs more input, or after ``finish()`` if
    /// there are no more lines. After an error, it throws that error again.
    public mutating func next() throws(HausError) -> Value? {
        if let failure { throw failure }
        do {
            return try read()
        } catch {
            failure = error
            input = InputBuffer()
            throw error
        }
    }

    private mutating func read() throws(HausError) -> Value? {
        let (from, start, first) = (scanned, input.start, line == 0)
        let (lineFeed, end, added, last, bom) = input.withText { b in
            let lineFeed = b[from...].firstIndex(of: ASCII.lf)
            let end = lineFeed ?? b.count
            return (
                lineFeed, end, codePoints(b, from: from, to: end), end > start ? b[end - 1] : nil,
                first && b[start..<end].starts(with: byteOrderMark)
            )
        }
        scanned = end
        characters += added
        // A carriage return at the end is of the line's end, or the next byte says.
        let returns = last == ASCII.cr && !(lineFeed == nil && input.isInvalid) ? 1 : 0
        if characters - returns - (bom ? 1 : 0) > limits.maxTextLength {
            throw limits.textTooLong("a line", at: SourcePosition(line: line + 1, column: bom ? 2 : 1))
        }
        // A byte order mark alone is no line.
        let isText = end - start > (bom ? byteOrderMark.count : 0)
        guard lineFeed != nil || input.ended && isText || input.isInvalid else { return nil }
        let n = line
        if lineFeed == nil && input.isInvalid {
            throw HausError(
                .invalidUtf8, "invalid UTF-8", position: SourcePosition(line: n + 1, column: characters + 1))
        }
        guard end - returns > start else {
            throw HausError(
                .jsonSyntax, "an empty line in JSON Lines", position: SourcePosition(line: n + 1, column: 1),
                expected: "a JSON value", found: "end of line")
        }
        line += 1
        characters = 0
        do {
            let value = try input.withText { (b) throws(HausError) in
                try convert(Bytes(rebasing: b[start..<(end - returns)]), limits, n == 0)
            }
            input.start = lineFeed.map { $0 + 1 } ?? end
            scanned = input.start
            return value
        } catch {
            throw error.inLine(n)
        }
    }

    /// Every value of a whole text, or the first error.
    mutating func readAll(_ bytes: some Collection<UInt8>) throws(HausError) -> [Value] {
        push(bytes)
        finish()
        var values: [Value] = []
        while let value = try next() { values.append(value) }
        return values
    }
}

/// How a ``JSONLinesReader`` without a schema reads each line.
public enum JSONLinesForm: Sendable {
    /// Self-describing JSON (§16.2): an envelope per line.
    case selfDescribing
    /// The JSON import (§16.1).
    case `import`
}

extension JSONLinesReader where Value == HausValue {
    /// A reader of `form`, with these limits for each value.
    public init(_ form: JSONLinesForm, limits: Limits = Limits()) {
        self.init(limits: limits) { (b, limits, first) throws(HausError) in
            switch form {
            case .selfDescribing: try readHausJSON(b, limits: limits, skipBOM: first, isChecked: true)
            case .import: try readJSON(b, limits: limits, mode: .import, skipBOM: first, isChecked: true)
            }
        }
    }
}

/// The input of a reader that gets it in chunks, from the start of the
/// current item on. Each chunk is checked to be UTF-8 when it arrives, and
/// nothing from the first invalid byte on is held (spec §7.1).
struct InputBuffer: Sendable {
    private var bytes: [UInt8] = []
    /// How much of `bytes` is UTF-8. After it come at most three bytes: a
    /// character cut short.
    private var checked = 0
    /// Where the current item starts.
    var start = 0
    /// The input isn't UTF-8 after the text here.
    private(set) var isInvalid = false
    /// No more input comes.
    private(set) var ended = false

    /// Adds a chunk. It returns how many bytes before ``start`` were dropped.
    mutating func push(_ chunk: some Collection<UInt8>) -> Int {
        guard !isInvalid else { return 0 }
        // The items read are dropped when that moves no more than them, or the chunk.
        let rest = bytes.count - start
        let dropped = start >= rest || rest <= chunk.count ? start : 0
        bytes.removeSubrange(..<dropped)
        start -= dropped
        checked -= dropped
        bytes += chunk
        if let fault = bytes[checked...].withUnsafeBufferPointer(firstUTF8Fault) {
            checked += fault.at
            if !fault.cutShort { endAtInvalidByte() }
        } else {
            checked = bytes.count
        }
        return dropped
    }

    mutating func finish() {
        ended = true
        if checked < bytes.count { endAtInvalidByte() }
    }

    private mutating func endAtInvalidByte() {
        isInvalid = true
        bytes.removeSubrange(checked...)
    }

    /// Calls `body` with the text here, all of it UTF-8, from its first byte.
    func withText<T, E: Error>(_ body: (Bytes) throws(E) -> T) throws(E) -> T {
        try bytes.withUnsafeBufferPointer { b in
            Result { () throws(E) in try body(Bytes(rebasing: b[..<checked])) }
        }.get()
    }
}

extension HausError {
    /// The error of line `n` (counted from 0) of a stream: its position in
    /// the whole stream, or its path starting with the line's index, `$[3]`.
    func inLine(_ n: Int) -> HausError {
        if let position {
            return with(position: SourcePosition(line: position.line + n, column: position.column), path: path)
        }
        return with(position: nil, path: "$[\(n)]" + (path?.dropFirst() ?? ""))
    }
}

/// Reads a whole text of self-describing JSON Lines (spec §16): every
/// value, or the first error. The text limit is that of each line.
public func fromHausJSONLines(_ text: String, limits: Limits = Limits()) throws(HausError) -> [HausValue] {
    try fromHausJSONLines(bytes: text.utf8, limits: limits)
}

/// Reads a whole text of self-describing JSON Lines in UTF-8. See
/// ``fromHausJSONLines(_:limits:)``.
public func fromHausJSONLines(bytes: some Collection<UInt8>, limits: Limits = Limits()) throws(HausError)
    -> [HausValue]
{
    var reader = JSONLinesReader(.selfDescribing, limits: limits)
    return try reader.readAll(bytes)
}

/// Reads a whole text of JSON Lines with the JSON import (spec §16.1).
public func importJSONLines(_ text: String, limits: Limits = Limits()) throws(HausError) -> [HausValue] {
    try importJSONLines(bytes: text.utf8, limits: limits)
}

/// Reads a whole text of JSON Lines in UTF-8 with the JSON import.
public func importJSONLines(bytes: some Collection<UInt8>, limits: Limits = Limits()) throws(HausError)
    -> [HausValue]
{
    var reader = JSONLinesReader(.import, limits: limits)
    return try reader.readAll(bytes)
}

/// Writes values as self-describing JSON Lines (spec §16): an envelope per
/// value, each followed by a line feed.
public func toHausJSONLines(_ values: [HausValue]) -> String {
    Output.text { writeHausJSONLines(values, to: &$0) }
}

/// Gives `sink` the text that ``toHausJSONLines(_:)`` returns, in pieces of
/// UTF-8. It fails only with the sink's error.
public func toHausJSONLines(_ values: [HausValue], to sink: ([UInt8]) throws -> Void) throws {
    try Output.pieces(to: sink) { writeHausJSONLines(values, to: &$0) }
}

private func writeHausJSONLines(_ values: [HausValue], to out: inout Output) {
    for value in values {
        writeHausJSON(value, to: &out)
        out.append(ASCII.lf)
    }
}
