/// One of the three standard layouts (spec §11).
public enum Layout: String, Sendable, Hashable, CaseIterable {
    /// For people who edit: one entry per line, comments and blank lines kept.
    case pretty
    /// Each top-level item on one line, with spaces, comments dropped: for
    /// logs and streams people look at.
    case compact
    /// Compact without whitespace between tokens: for the wire and storage.
    case minimised
}

/// How to write text: the layout, and in the pretty layout the indentation
/// and line width.
///
/// `indent` and `width` are whole numbers of zero or more, taken literally
/// (spec §11): 0 is 0. Options with a negative one, or an indent above
/// ``maxIndent``, can't be made: the initializer that takes them throws
/// ``FormatOptionsError``.
///
/// ```swift
/// let options = try FormatOptions(indent: 4, width: 100)
/// ```
public struct FormatOptions: Sendable, Hashable {
    /// The largest indent: 16 (spec §11).
    public static let maxIndent = 16

    public var layout: Layout
    /// The number of spaces per level in the pretty layout. Default 2.
    public private(set) var indent: Int
    /// The line width in code points, which decides whether a short scalar
    /// array or a positional payload fits on one line in the pretty layout.
    /// Default 80.
    public private(set) var width: Int
    /// Whether the file is a stream (spec §11), in every layout: then every
    /// top-level item is followed by a comma, a single one too, so a log with
    /// one entry so far keeps the comma the next one is appended after (in
    /// pretty, the comma counts toward the width), and the text limit is that
    /// of each item. Without it a single item has no comma; a file of several
    /// items, or of none, is written the same either way. Read by
    /// ``format(_:_:)`` and ``stringifyAll(_:_:)``; ``stringify(_:_:)`` writes
    /// one value and ignores it. Default `false`.
    public var stream: Bool
    /// The limits of the text read (``format(_:_:)``). The text written has
    /// their ``Limits/maxTextLength`` too: in every layout when text is
    /// formatted, in the pretty one when values are written (spec §11,
    /// "Sizes").
    public var limits: Limits

    /// Options with the default indent (2) and width (80).
    public init(layout: Layout = .pretty, stream: Bool = false, limits: Limits = Limits()) {
        self.layout = layout
        self.indent = 2
        self.width = 80
        self.stream = stream
        self.limits = limits
    }

    /// Options with an indent of at most ``maxIndent`` and a width: whole
    /// numbers of zero or more. Others are a misuse of the API and throw
    /// ``FormatOptionsError`` (it has no error code of spec §17).
    public init(
        layout: Layout = .pretty, indent: Int = 2, width: Int = 80, stream: Bool = false, limits: Limits = Limits()
    ) throws(FormatOptionsError) {
        guard indent >= 0 else { throw FormatOptionsError("indent must be 0 or more, not \(indent)") }
        guard indent <= Self.maxIndent else {
            throw FormatOptionsError("indent must be \(Self.maxIndent) or less, not \(indent)")
        }
        guard width >= 0 else { throw FormatOptionsError("width must be 0 or more, not \(width)") }
        self.layout = layout
        self.indent = indent
        self.width = width
        self.stream = stream
        self.limits = limits
    }
}

/// Format options that can't be used: a negative indent or width, or an
/// indent above ``FormatOptions/maxIndent`` (spec §11). A misuse of the API,
/// not a mistake in text, so it is no ``HausError`` and has no error code.
public struct FormatOptionsError: Error, Sendable, Hashable, CustomStringConvertible {
    /// What is wrong: `indent must be 0 or more, not -1`.
    public let message: String

    init(_ message: String) { self.message = message }

    public var description: String { message }
}

/// Reformats haus text in a standard layout (spec §11). Numbers, byte
/// strings and `"…"` strings keep their spelling. The pretty layout keeps
/// comments and blank lines; compact and minimised drop them (see
/// ``hasComments(_:limits:)`` for tools that rewrite files in place).
///
/// It fails with `text-too-long` when the result would be longer than the
/// text limit of the options, as no reader with that limit reads it back:
/// indentation can make text many times longer. With
/// ``FormatOptions/stream`` the limit is that of each item, in the text read
/// and the text written.
public func format(_ text: String, _ options: FormatOptions = FormatOptions()) throws(HausError) -> String {
    let file = try formatterTree(text, options)
    return try Output.text(limit: options.limits.maxTextLength, perItem: options.stream) { out in
        Printer(options).file(file, to: &out)
    }
}

/// Gives `sink` the text that ``format(_:_:)`` returns, in pieces of UTF-8:
/// it is never held whole. It fails as ``format(_:_:)`` does (over the text
/// limit, the sink has the text up to there), and with the sink's error.
public func format(
    _ text: String, _ options: FormatOptions = FormatOptions(), to sink: ([UInt8]) throws -> Void
) throws {
    let file = try formatterTree(text, options)
    try Output.pieces(to: sink, limit: options.limits.maxTextLength, perItem: options.stream) { out in
        Printer(options).file(file, to: &out)
    }
}

/// The syntax tree of text to format. As a stream it can be longer than the
/// text limit, which is then that of each item.
private func formatterTree(_ text: String, _ options: FormatOptions) throws(HausError) -> FileNode {
    var limits = options.limits
    if options.stream && text.utf8.count > limits.maxTextLength {
        var reader = StreamReader(limits: limits)
        reader.push(text)
        reader.finish()
        while try reader.next() != nil {}
        limits.maxTextLength = .max
    }
    return try parseTree(text, limits: limits)
}

/// Whether haus text has comments, which the compact and minimised layouts
/// drop (spec §11: a tool that rewrites a file in place in those layouts
/// refuses when it has comments, unless asked to drop them).
public func hasComments(_ text: String, limits: Limits = Limits()) throws(HausError) -> Bool {
    try parseTree(text, limits: limits).hasComments
}

/// Writes one value in a layout, as a file holding it alone, with a line
/// break at the end. With no source text, numbers are written normalized and
/// in decimal, byte strings in lowercase hex without spaces, and strings with
/// the fewest escapes.
///
/// ```swift
/// try stringify(.record(["a": 1]), FormatOptions(layout: .compact)) // "{ a: 1 }\n"
/// ```
///
/// A value that exists is written, whatever limits it was built with (spec
/// §11). It fails only in the pretty layout, when the text would be longer
/// than ``Limits/maxTextLength`` of the options (`text-too-long`):
/// indentation can make it many times longer than the value.
public func stringify(_ value: HausValue, _ options: FormatOptions = FormatOptions()) throws(HausError) -> String {
    let file = ValueFile(value, options)
    return try Output.text(limit: file.limit, size: file.size) { file.write(to: &$0) }
}

/// Gives `sink` the text that ``stringify(_:_:)`` returns, in pieces of
/// UTF-8: besides the value, it holds memory only for the open brackets and
/// a line. It fails as ``stringify(_:_:)`` does, and with the sink's error.
public func stringify(
    _ value: HausValue, _ options: FormatOptions = FormatOptions(), to sink: ([UInt8]) throws -> Void
) throws {
    let file = ValueFile(value, options)
    try Output.pieces(to: sink, limit: file.limit) { file.write(to: &$0) }
}

/// Writes values as a file (spec §6): one value alone, two or more as a
/// stream with a comma after each; with ``FormatOptions/stream``, a single
/// value has a comma after it too, and the text limit of the pretty layout is
/// that of each value (its error is at the value's index, `$[3]`). See
/// ``stringify(_:_:)``.
///
/// ```swift
/// try stringifyAll([.variant("Ping", [])], FormatOptions(layout: .compact, stream: true)) // "Ping,\n"
/// ```
public func stringifyAll(_ values: [HausValue], _ options: FormatOptions = FormatOptions()) throws(HausError) -> String
{
    let file = ValueFile(all: values, options)
    return try Output.text(limit: file.limit, perItem: options.stream, size: file.size) { file.write(to: &$0) }
}

/// Gives `sink` the text that ``stringifyAll(_:_:)`` returns, in pieces. See
/// ``stringify(_:_:to:)``.
public func stringifyAll(
    _ values: [HausValue], _ options: FormatOptions = FormatOptions(), to sink: ([UInt8]) throws -> Void
) throws {
    let file = ValueFile(all: values, options)
    try Output.pieces(to: sink, limit: file.limit, perItem: options.stream) { file.write(to: &$0) }
}

/// Values to write as a file.
private struct ValueFile {
    let values: [HausValue]
    let options: FormatOptions
    /// A comma follows each value.
    let stream: Bool

    init(_ value: HausValue, _ options: FormatOptions) {
        (values, self.options, stream) = ([value], options, false)
    }

    init(all values: [HausValue], _ options: FormatOptions) {
        (self.values, self.options) = (values, options)
        stream = options.stream || values.count > 1
    }

    /// The text limit: only the pretty layout has one.
    var limit: Int? { options.layout == .pretty ? options.limits.maxTextLength : nil }

    /// The characters of the text in the minimised layout; 0 in the others,
    /// which are longer.
    var size: Int {
        options.layout == .minimised ? values.reduce(0) { $0 + Int($1.extent.length) + 2 } : 0
    }

    func write(to out: inout Output) {
        guard options.layout != .pretty else {
            return PrettyWriter(options).file(values, stream: stream, to: &out)
        }
        let spelling = options.layout == .compact ? HausSpelling.compact : .minimised
        for value in values {
            Haus.write(value, spelling, to: &out)
            if stream { out.append(ASCII.comma) }
            out.append(ASCII.lf)
        }
    }
}

// ── paths ───────────────────────────────────────────────────────

/// One step of a path (spec §15): a key or an index.
enum PathStep {
    case key(String)
    case index(Int)
}

/// A path from `$` (spec §15): `.key` for an identifier, `["key"]` with the
/// key in canonical form otherwise, `[i]` for an index.
func pathString(_ steps: [PathStep]) -> String {
    steps.reduce(into: "$") { path, step in
        switch step {
        case .index(let i): path += "[\(i)]"
        case .key(let key) where isIdentifier(key): path += "." + key
        case .key(let key):
            var quoted: [UInt8] = []
            appendQuoted(key, to: &quoted)
            path += "[" + String(decoding: quoted, as: UTF8.self) + "]"
        }
    }
}

// ── syntax nodes to text ────────────────────────────────────────

/// Writes a syntax tree in a layout.
struct Printer {
    let indent: Int
    let width: Int
    let layout: Layout
    /// Told that the file is a stream: a comma after a single item too.
    let stream: Bool

    init(_ options: FormatOptions) {
        indent = options.indent
        width = options.width
        layout = options.layout
        stream = options.stream
    }

    func file(_ file: FileNode, to out: inout Output) {
        let stream = stream || file.items.count > 1
        if layout == .pretty {
            var first = true
            var multiline = false
            for (i, item) in file.items.enumerated() {
                guard out.goesOn() else { return }
                leading(item, level: 0, first: &first, forceBlank: i > 0 && multiline, to: &out)
                multiline = entry(item, level: 0, comma: stream, to: &out)
            }
            comments(file.dangling, level: 0, first: &first, to: &out)
        } else {
            for item in file.items {
                guard out.goesOn() else { return }
                compact(item.node, to: &out)
                if stream { out.itemComma() }
                out.append(ASCII.lf)
            }
        }
    }

    // ── pretty ──────────────────────────────────────────────────

    /// A blank line if one is wanted and this isn't the first thing in its container.
    func blankLine(_ blank: Bool, first: inout Bool, to out: inout Output) {
        if blank && !first { out.append(ASCII.lf) }
        first = false
    }

    /// Comments on lines of their own. `forceBlank` asks for a blank line
    /// before the first.
    func comments(
        _ comments: [Comment], level: Int, first: inout Bool, forceBlank: Bool = false, to out: inout Output
    ) {
        for (i, comment) in comments.enumerated() {
            blankLine(comment.blank || forceBlank && i == 0, first: &first, to: &out)
            out.spaces(level * indent)
            out += comment.text
            out.append(ASCII.lf)
            guard out.goesOn() else { return }
        }
    }

    /// The comments above an item and the blank line before it. `forceBlank`
    /// asks for a blank line before whatever comes first.
    func leading(_ item: Item, level: Int, first: inout Bool, forceBlank: Bool, to out: inout Output) {
        comments(item.leading, level: level, first: &first, forceBlank: forceBlank, to: &out)
        blankLine(item.blank || forceBlank && item.leading.isEmpty, first: &first, to: &out)
    }

    /// An item on its line(s), and whether its value took more than one line.
    /// The pretty layout recurses through here,
    /// `value(_:level:column:suffix:to:)` and `container(_:level:to:)`, which
    /// keep small frames (also in a debug build, which inlines nothing): their
    /// work is done by functions that return before the recursion goes on.
    func entry(_ item: Item, level: Int, comma: Bool, to out: inout Output) -> Bool {
        let column = startEntry(item, level: level, to: &out)
        let multiline = value(item.node, level: level, column: column, suffix: comma ? 1 : 0, to: &out)
        endEntry(item, level: level, comma: comma, to: &out)
        return multiline
    }

    /// Writes the indent and key of an entry: the column its value starts at.
    func startEntry(_ item: Item, level: Int, to out: inout Output) -> Int {
        out.spaces(level * indent)
        guard let key = item.key else { return level * indent }
        out.key(key)
        out += ": ".utf8
        return level * indent + keyLength(key) + 2
    }

    /// Ends an entry: its comma, and the comments on its last line.
    func endEntry(_ item: Item, level: Int, comma: Bool, to out: inout Output) {
        if comma && level == 0 {
            out.itemComma()
        } else if comma {
            out.append(ASCII.comma)
        }
        for comment in item.trailing {
            out.append(ASCII.space)
            out += comment.text
        }
        out.append(ASCII.lf)
    }

    /// A value in the pretty layout, starting at `column` (in code points),
    /// with `suffix` characters to follow it on its last line: whether it took
    /// more than one line.
    func value(_ node: Node, level: Int, column: Int, suffix: Int, to out: inout Output) -> Bool {
        switch start(node, level: level, column: column, suffix: suffix, to: &out) {
        case .line: false
        case .lines: true
        case .container: container(node, level: level, to: &out)
        }
    }

    /// How a value was written, if it was.
    enum Written {
        case line, lines
        /// Its container comes next.
        case container
    }

    /// Writes a value that has no entries on lines of their own, or the start
    /// of one that has.
    func start(_ node: Node, level: Int, column: Int, suffix: Int, to out: inout Output) -> Written {
        switch node.value {
        case .string(let s) where s.utf8.contains(ASCII.lf):
            out.blockString(s, indent: (level + 1) * indent)
            return .lines
        case .record:
            return .container
        case .array:
            guard !node.items.isEmpty, let w = inlineWidth(node), column + w + suffix <= width else {
                return .container
            }
            compact(node, to: &out)
        case .variant(let tag, _):
            switch node.form {
            case .bare:
                out.text(tag.name)
            case .braces:
                out.text(tag.name)
                out.append(ASCII.space)
                return .container
            case .parens:
                guard let w = inlineWidth(node), column + w + suffix <= width else {
                    out.text(tag.name)
                    return .container
                }
                compact(node, to: &out)
            }
        default:
            scalar(node, to: &out)
        }
        return .line
    }

    /// The brackets of a record, array or payload.
    func brackets(_ node: Node) -> (open: UInt8, close: UInt8) {
        switch (node.value, node.form) {
        case (.array, _): (ASCII.openBracket, ASCII.closeBracket)
        case (.variant, .parens): (ASCII.openParen, ASCII.closeParen)
        default: (ASCII.openBrace, ASCII.closeBrace)
        }
    }

    /// A record, array or payload, one entry per line: whether it has any.
    func container(_ node: Node, level: Int, to out: inout Output) -> Bool {
        guard openContainer(node, to: &out) else { return false }
        var first = true
        var i = 0
        while i < node.items.count && out.goesOn() {
            leading(node.items[i], level: level + 1, first: &first, forceBlank: false, to: &out)
            _ = entry(node.items[i], level: level + 1, comma: true, to: &out)
            i += 1
        }
        comments(node.dangling, level: level + 1, first: &first, to: &out)
        out.spaces(level * indent)
        out.append(brackets(node).close)
        return true
    }

    /// Writes the opening bracket and line break of a container: false if it
    /// is empty, written whole.
    func openContainer(_ node: Node, to out: inout Output) -> Bool {
        let (open, close) = brackets(node)
        guard !node.items.isEmpty || !node.dangling.isEmpty else {
            out += [open, close]
            return false
        }
        out += [open, ASCII.lf]
        return true
    }

    /// The width of a value written on one line in the compact layout, or nil
    /// if the pretty layout never writes it on one line: it holds a
    /// non-empty record, a non-scalar array, a multi-line string or a comment.
    func inlineWidth(_ node: Node) -> Int? {
        if let known = node.inlineWidth { return known }
        let w = measure(node, scalar: false)
        node.inlineWidth = .some(w)
        return w
    }

    /// The width of a scalar value written on one line in the compact layout,
    /// or nil if it isn't allowed as an element of an inline array: any array
    /// or record (even empty), a record variant, a positional variant with a
    /// non-scalar argument, a multi-line string or a comment.
    func scalarWidth(_ node: Node) -> Int? {
        if let known = node.scalarWidth { return known }
        let w = measure(node, scalar: true)
        node.scalarWidth = .some(w)
        return w
    }

    /// The characters of a scalar as written in the source.
    private func sourceLength(_ node: Node) -> Int {
        node.text.withUnsafeBufferPointer { codePoints($0, from: 0, to: $0.count) }
    }

    func measure(_ node: Node, scalar: Bool) -> Int? {
        let empty = node.items.isEmpty && node.dangling.isEmpty
        switch node.value {
        case .string(let s):
            if s.utf8.contains(ASCII.lf) { return nil }
            return node.text.isEmpty ? quotedLength(s) : sourceLength(node)
        case .record:
            return !scalar && empty ? 2 : nil
        case .array:
            guard !scalar, node.dangling.isEmpty else { return nil }
            if node.items.isEmpty { return 2 }
            var w = 2 + 2 * (node.items.count - 1)
            for item in node.items {
                guard item.leading.isEmpty, item.trailing.isEmpty, let a = scalarWidth(item.node) else {
                    return nil
                }
                w += a
            }
            return w
        case .variant(let tag, _):
            switch node.form {
            case .bare: return tag.name.utf8.count
            case .braces: return !scalar && empty ? tag.name.utf8.count + 3 : nil
            case .parens:
                guard node.dangling.isEmpty else { return nil }
                var w = tag.name.utf8.count + 2 + 2 * (node.items.count - 1)
                for item in node.items {
                    guard item.leading.isEmpty, item.trailing.isEmpty,
                        let a = scalar ? scalarWidth(item.node) : inlineWidth(item.node)
                    else {
                        return nil
                    }
                    w += a
                }
                return w
            }
        case .number, .bytes:
            return sourceLength(node)
        }
    }

    /// A number, byte string or single-line string.
    func scalar(_ node: Node, to out: inout Output) {
        if case .string(let s) = node.value, node.text.isEmpty {
            out.quoted(s)  // a block string
        } else {
            out.spelling(node.text)
        }
    }

    // ── compact and minimised ───────────────────────────────────

    /// A value on one line, in the compact or minimised layout.
    func compact(_ node: Node, to out: inout Output) {
        switch (node.value, node.form) {
        case (.record, _):
            fields(node, to: &out)
        case (.array, _):
            items(node, to: &out)
        case (.variant(let tag, _), let form):
            out.text(tag.name)
            switch form {
            case .bare: break
            case .braces:
                space(to: &out)
                fields(node, to: &out)
            case .parens: items(node, to: &out)
            }
        default:
            scalar(node, to: &out)
        }
    }

    /// A space, except in the minimised layout.
    func space(to out: inout Output) {
        if layout != .minimised { out.append(ASCII.space) }
    }

    /// A comma between items, and a space after it except in the minimised layout.
    func separator(to out: inout Output) {
        out.append(ASCII.comma)
        space(to: &out)
    }

    func items(_ node: Node, to out: inout Output) {
        let (open, close) = brackets(node)
        out.append(open)
        var i = 0
        while i < node.items.count && out.goesOn() {
            if i > 0 { separator(to: &out) }
            compact(node.items[i].node, to: &out)
            i += 1
        }
        out.append(close)
    }

    func fields(_ node: Node, to out: inout Output) {
        out.append(ASCII.openBrace)
        if !node.items.isEmpty { space(to: &out) }
        var i = 0
        while i < node.items.count && out.goesOn() {
            if i > 0 { separator(to: &out) }
            if let key = node.items[i].key { out.key(key) }
            out.append(ASCII.colon)
            space(to: &out)
            compact(node.items[i].node, to: &out)
            i += 1
        }
        if !node.items.isEmpty { space(to: &out) }
        out.append(ASCII.closeBrace)
    }
}
