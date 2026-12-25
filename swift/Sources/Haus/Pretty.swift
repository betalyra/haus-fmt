/// Writes values in the pretty layout (spec §11), as it walks them: what a
/// ``Printer`` writes for the text of the values, which has no comments and no
/// spellings to keep. It recurses once per level, through
/// `value(_:level:column:suffix:to:)` and `fields(_:level:to:)` or
/// `items(_:_:level:to:)`.
struct PrettyWriter {
    let indent: Int
    let width: Int

    init(_ options: FormatOptions) {
        indent = options.indent
        width = options.width
    }

    /// Writes the values of a file, as a stream if `stream`.
    func file(_ values: [HausValue], stream: Bool, to out: inout Output) {
        for (i, v) in values.enumerated() {
            let multiline = value(v, level: 0, column: 0, suffix: stream ? 1 : 0, to: &out)
            guard out.goesOn() else { return }
            if stream { out.itemComma() }
            out.append(ASCII.lf)
            if multiline && i < values.count - 1 { out.append(ASCII.lf) }
        }
    }

    /// Writes a value that starts at `column` of a line at `level`, with
    /// `suffix` characters to follow it on its last line: whether it took more
    /// than one line.
    private func value(_ v: HausValue, level: Int, column: Int, suffix: Int, to out: inout Output) -> Bool {
        switch v {
        case .string(let s) where s.utf8.contains(ASCII.lf):
            out.blockString(s, indent: (level + 1) * indent)
            return true
        case .record(let r):
            return fields(r, level: level, to: &out)
        case .array(let array) where !array.isEmpty && !fits(v, column, suffix):
            items(array.elements, (ASCII.openBracket, ASCII.closeBracket), level: level, to: &out)
            return true
        case .variant(let tag, let args) where !args.isEmpty:
            if args.count == 1, case .record(let r) = args[0] {
                out.text(tag.name)
                out.append(ASCII.space)
                return fields(r, level: level, to: &out)
            }
            if !fits(v, column, suffix) {
                out.text(tag.name)
                items(args.elements, (ASCII.openParen, ASCII.closeParen), level: level, to: &out)
                return true
            }
        default: break
        }
        write(v, HausSpelling.compact, to: &out)
        return false
    }

    /// Writes a record with a field on each line: whether it has any.
    private func fields(_ r: HausRecord, level: Int, to out: inout Output) -> Bool {
        guard !r.isEmpty else {
            out += "{}".utf8
            return false
        }
        out += "{\n".utf8
        let inner = (level + 1) * indent
        for i in r.fields.indices {
            guard out.goesOn() else { break }
            out.spaces(inner)
            out.key(r.fields[i].key)
            out += ": ".utf8
            let column = inner + keyLength(r.fields[i].key) + 2
            _ = value(r.fields[i].value, level: level + 1, column: column, suffix: 1, to: &out)
            out += ",\n".utf8
        }
        out.spaces(level * indent)
        out.append(ASCII.closeBrace)
        return true
    }

    /// Writes the elements of an array, or the arguments of a payload, one on each line.
    private func items(
        _ items: [HausValue], _ brackets: (open: UInt8, close: UInt8), level: Int, to out: inout Output
    ) {
        out.append(brackets.open)
        out.append(ASCII.lf)
        let inner = (level + 1) * indent
        for i in items.indices {
            guard out.goesOn() else { break }
            out.spaces(inner)
            _ = value(items[i], level: level + 1, column: inner, suffix: 1, to: &out)
            out += ",\n".utf8
        }
        out.spaces(level * indent)
        out.append(brackets.close)
    }

    /// Whether an array or a positional payload that starts at `column` stays
    /// on one line. It looks at no more of the value than fits: a value is at
    /// least as wide as its canonical form is long.
    private func fits(_ v: HausValue, _ column: Int, _ suffix: Int) -> Bool {
        let left = width - column - suffix
        return left >= 0 && Int64(v.extent.length) <= Int64(left) && remaining(left, after: v, scalar: false) >= 0
    }

    /// How many of `left` characters remain after `v` on one line, or less
    /// than 0 if there are too few or it never stays on one line: it holds a
    /// record with fields, an array of anything but scalars, or a string with a
    /// line feed. In an array, and so with `scalar`, no array and no record
    /// stays on one line, not even an empty one.
    private func remaining(_ left: Int, after v: HausValue, scalar: Bool) -> Int {
        switch v {
        case .number(let n): return left - n.literal.utf8.count
        case .string(let s): return s.utf8.contains(ASCII.lf) ? -1 : left - quotedLength(s)
        case .bytes: return left - Int(v.extent.length)
        case .array(let items):
            if scalar { return -1 }
            return items.isEmpty ? left - 2 : remaining(left, after: items.elements, scalar: true)
        case .record(let r): return scalar || !r.isEmpty ? -1 : left - 2
        case .variant(let tag, let args):
            let left = left - tag.name.utf8.count
            if args.isEmpty { return left }
            if args.count == 1, case .record(let r) = args[0] { return scalar || !r.isEmpty ? -1 : left - 3 }
            return remaining(left, after: args.elements, scalar: scalar)
        }
    }

    /// The same for the items of an array or payload, with its brackets.
    private func remaining(_ left: Int, after items: [HausValue], scalar: Bool) -> Int {
        var left = left - 2 * items.count
        for i in items.indices {
            guard left >= 0 else { return -1 }
            left = remaining(left, after: items[i], scalar: scalar)
        }
        return left
    }
}
