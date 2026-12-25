// Writing values without recursion, for every writer that writes a value on
// one line: the compact and minimised layouts, the canonical form and
// self-describing JSON. The containers being written are on a stack of their
// own, so how deep a value is never depends on the thread's stack, in a
// debug build either.

/// How a writer spells values.
protocol Spelling {
    /// Whether the fields of a record are written sorted by key (the canonical form).
    var sortsKeys: Bool { get }
    /// A number, string, byte string or tag without arguments.
    func leaf(_ v: HausValue, to out: inout Output)
    func open(_ c: Opening, to out: inout Output)
    func close(_ c: Opening, to out: inout Output)
    /// Between two items of a container.
    func separator(to out: inout Output)
    /// Before the value of a field.
    func key(_ key: String, to out: inout Output)
}

/// A container a writer opens.
enum Opening {
    case array
    /// A record, and whether it has no fields.
    case record(empty: Bool)
    /// `Tag(…)`
    case payload(tag: HausTag)
    /// `Tag { … }`, and whether the record has no fields.
    case recordPayload(tag: HausTag, empty: Bool)
}

/// A container on the stack of a walk: its items (values, or the fields of a
/// record), and the next one.
struct WalkFrame {
    let opening: Opening
    let values: [HausValue]
    let fields: [HausRecord.Field]
    var next = 0

    init(_ opening: Opening, values: [HausValue] = [], fields: [HausRecord.Field] = []) {
        self.opening = opening
        self.values = values
        self.fields = fields
    }

    /// The container `v` opens; nil for a value without items.
    init?(_ v: HausValue) {
        switch v {
        case .array(let items):
            self.init(.array, values: items.elements)
        case .record(let r):
            self.init(.record(empty: r.isEmpty), fields: r.fields)
        case .variant(let tag, let args) where !args.isEmpty:
            if args.count == 1, case .record(let r) = args[0] {
                // Tag { … }: the record is the payload's one level.
                self.init(.recordPayload(tag: tag, empty: r.isEmpty), fields: r.fields)
            } else {
                self.init(.payload(tag: tag), values: args.elements)
            }
        case .variant, .number, .string, .bytes:
            return nil
        }
    }

    var count: Int { fields.isEmpty ? values.count : fields.count }
}

/// Writes `value` with a spelling, or the start of it if `out` stops before its end.
func write<S: Spelling>(_ value: HausValue, _ spelling: S, to out: inout Output) {
    // The innermost container being written, and the ones around it.
    var top: WalkFrame?
    var stack: [WalkFrame] = []
    var current = value
    while out.goesOn() {
        if let frame = WalkFrame(current) {
            spelling.open(frame.opening, to: &out)
            if let top { stack.append(top) }
            top = spelling.sortsKeys ? sorted(frame) : frame
        } else {
            spelling.leaf(current, to: &out)
        }
        // The next item, after closing the containers that are done.
        while let frame = top, frame.next == frame.count {
            spelling.close(frame.opening, to: &out)
            top = stack.popLast()
        }
        guard let i = top?.next else { return }
        top?.next = i + 1
        if i > 0 { spelling.separator(to: &out) }
        guard let frame = top else { return }
        if frame.fields.isEmpty {
            current = frame.values[i]
        } else {
            spelling.key(frame.fields[i].key, to: &out)
            current = frame.fields[i].value
        }
    }
}

/// The frame with its fields sorted by key.
private func sorted(_ frame: WalkFrame) -> WalkFrame {
    let fields = frame.fields
    guard zip(fields, fields.dropFirst()).contains(where: { precedes($1.key, $0.key) }) else { return frame }
    return WalkFrame(frame.opening, fields: fields.sorted { precedes($0.key, $1.key) })
}

// ── spellings ───────────────────────────────────────────────────

/// haus on one line: the compact layout, the minimised layout (no spaces),
/// or the canonical form (minimised, with records sorted by key).
struct HausSpelling: Spelling {
    /// Spaces between tokens, as in the compact layout.
    let spaces: Bool
    let sortsKeys: Bool

    static let compact = HausSpelling(spaces: true, sortsKeys: false)
    static let minimised = HausSpelling(spaces: false, sortsKeys: false)
    static let canonical = HausSpelling(spaces: false, sortsKeys: true)

    func leaf(_ v: HausValue, to out: inout Output) {
        switch v {
        case .number(let n): out += n.literal.utf8
        case .string(let s): out.quoted(s)
        case .bytes(let bytes): out.bytesLiteral(bytes)
        case .variant(let tag, _): out.text(tag.name)
        case .array, .record: break
        }
    }

    func open(_ c: Opening, to out: inout Output) {
        switch c {
        case .array: out.append(ASCII.openBracket)
        case .record(let empty): openBrace(empty, &out)
        case .payload(let tag):
            out.text(tag.name)
            out.append(ASCII.openParen)
        case .recordPayload(let tag, let empty):
            out.text(tag.name)
            if spaces { out.append(ASCII.space) }
            openBrace(empty, &out)
        }
    }

    private func openBrace(_ empty: Bool, _ out: inout Output) {
        out.append(ASCII.openBrace)
        if spaces && !empty { out.append(ASCII.space) }
    }

    func close(_ c: Opening, to out: inout Output) {
        switch c {
        case .array: out.append(ASCII.closeBracket)
        case .payload: out.append(ASCII.closeParen)
        case .record(let empty), .recordPayload(_, let empty):
            if spaces && !empty { out.append(ASCII.space) }
            out.append(ASCII.closeBrace)
        }
    }

    func separator(to out: inout Output) {
        out.append(ASCII.comma)
        if spaces { out.append(ASCII.space) }
    }

    func key(_ key: String, to out: inout Output) {
        out.key(key)
        out.append(ASCII.colon)
        if spaces { out.append(ASCII.space) }
    }
}

/// Self-describing JSON (spec §16.2), without the envelope.
struct SelfDescribingSpelling: Spelling {
    var sortsKeys: Bool { false }

    func leaf(_ v: HausValue, to out: inout Output) {
        switch v {
        case .string(let s):
            out.quoted(s, escaping: escapeJSON)
        case .number(let n):
            out += #"{"_num":""#.utf8
            out += n.literal.utf8
            out += #""}"#.utf8
        case .bytes(let bytes):
            out += #"{"_bytes":""#.utf8
            out.hex(bytes)
            out += #""}"#.utf8
        case .variant(let tag, _):
            tagMember(tag, &out)
            out.append(ASCII.closeBrace)
        case .array, .record:
            break
        }
    }

    /// `{"_tag":"Tag"`.
    private func tagMember(_ tag: HausTag, _ out: inout Output) {
        out += #"{"_tag":"#.utf8
        out.quoted(tag.name, escaping: escapeJSON)
    }

    func open(_ c: Opening, to out: inout Output) {
        switch c {
        case .array:
            out.append(ASCII.openBracket)
        case .record:
            out += #"{"_rec":{"#.utf8
        case .payload(let tag):
            tagMember(tag, &out)
            out += #","_args":["#.utf8
        case .recordPayload(let tag, _):
            tagMember(tag, &out)
            out += #","_args":[{"_rec":{"#.utf8
        }
    }

    func close(_ c: Opening, to out: inout Output) {
        switch c {
        case .array: out.append(ASCII.closeBracket)
        case .record: out += "}}".utf8
        case .payload: out += "]}".utf8
        case .recordPayload: out += "}}]}".utf8
        }
    }

    func separator(to out: inout Output) { out.append(ASCII.comma) }

    func key(_ key: String, to out: inout Output) {
        out.quoted(key, escaping: escapeJSON)
        out.append(ASCII.colon)
    }
}
