// Schema-based JSON (spec §16.3): the values of a type written as the JSON a
// JSON consumer expects, and read back with the type. Reading parses the
// JSON as the import does (§16.1) and walks that value with the type, as
// decoding walks haus values (§15), so that every rule of decoding and the
// meter apply alike; the result is the decoded value, the one an encoder
// writes back.

extension SchemaType {
    /// Writes `value` as the type's schema-based JSON (spec §16.3), on one
    /// line without spaces. The value is checked and encoded as
    /// ``encode(_:limits:revealSecrets:)-(HausValue,_,_)`` does first, so it
    /// can be a value built in code; what an open record doesn't list is left
    /// out. The JSON itself has no limit. A value of a record case with a
    /// field named `_tag` or `_args` has no schema-based form
    /// (`no-json-form`). A `Secret` is `cannot-encode`, at the secret, unless
    /// `revealSecrets` is set (spec §15, "Encoding a secret").
    public func toJSON(
        _ value: HausValue, limits: Limits = Limits(), revealSecrets: Bool = false
    ) throws(HausError) -> String {
        let encoded = try encode(value, limits: limits, revealSecrets: revealSecrets)
        return try Output.text(limit: nil) { (out) throws(HausError) in try writeJSON(encoded, to: &out) }
    }

    /// Writes a decoded value as schema-based JSON: its secrets only with
    /// `revealSecrets`, `cannot-encode` otherwise.
    public func toJSON(
        _ value: DecodedValue, limits: Limits = Limits(), revealSecrets: Bool = false
    ) throws(HausError) -> String {
        try toJSON(value.held, limits: limits, revealSecrets: revealSecrets)
    }

    /// Gives `sink` the schema-based JSON of `value`, in pieces of UTF-8. It
    /// fails as ``toJSON(_:limits:revealSecrets:)-(HausValue,_,_)`` does, and
    /// with the sink's error.
    public func toJSON(
        _ value: HausValue, limits: Limits = Limits(), revealSecrets: Bool = false, to sink: ([UInt8]) throws -> Void
    ) throws {
        let encoded = try encode(value, limits: limits, revealSecrets: revealSecrets)
        try Output.pieces(to: sink) { (out) throws(HausError) in try writeJSON(encoded, to: &out) }
    }

    /// Writes the JSON of a value the type encoded.
    private func writeJSON(_ encoded: HausValue, to out: inout Output) throws(HausError) {
        var writer = SchemaJSONWriter()
        try writer.value(encoded, node, to: &out)
    }

    /// Reads the type's schema-based JSON (spec §16.3), and returns the
    /// decoded value: what ``decode(_:limits:)`` gives for the haus value the
    /// JSON stands for. The rules of decoding apply (§15): open records
    /// ignore members they don't list, a tag an open variant doesn't list
    /// reads as an unknown value. Errors in the JSON text have its position;
    /// errors in the value have the path of the JSON member, such as
    /// `$.items[2].price`. The text limit is that of the JSON text; its
    /// nesting is limited to 4·d + 1 for the depth limit d.
    public func fromJSON(_ text: String, limits: Limits = Limits()) throws(HausError) -> DecodedValue {
        try fromJSON(bytes: text.utf8, limits: limits)
    }

    /// Reads schema-based JSON in UTF-8. See ``fromJSON(_:limits:)``.
    public func fromJSON(bytes: some Collection<UInt8>, limits: Limits = Limits()) throws(HausError) -> DecodedValue {
        let limits = try limits.checked()
        return try withBytes(bytes) { (b) throws(HausError) in
            try read(readJSON(b, limits: limits, mode: .schema, skipBOM: true), limits)
        }
    }

    /// The value of JSON read as by the import.
    private func read(_ j: HausValue, _ limits: Limits) throws(HausError) -> DecodedValue {
        var walker = SchemaWalker(j, limits: limits, reading: true)
        return decoded(try walker.value(j, node) ?? j)
    }

    /// Writes values as JSON Lines (spec §16, "Streams"): the schema-based
    /// JSON of each, followed by a line feed. For a `Stream` definition each
    /// value is one of the stream. An error's path starts with the value's
    /// index, `$[3].total`.
    public func toJSONLines(
        _ values: [HausValue], limits: Limits = Limits(), revealSecrets: Bool = false
    ) throws(HausError) -> String {
        try Output.text(limit: nil) { (out) throws(HausError) in
            for (i, value) in values.enumerated() {
                do throws(HausError) {
                    try writeJSON(encode(value, limits: limits, revealSecrets: revealSecrets), to: &out)
                } catch {
                    throw error.inLine(i)
                }
                out.append(ASCII.lf)
            }
        }
    }

    /// Writes decoded values as JSON Lines: their secrets only with
    /// `revealSecrets`, `cannot-encode` otherwise.
    public func toJSONLines(
        _ values: [DecodedValue], limits: Limits = Limits(), revealSecrets: Bool = false
    ) throws(HausError) -> String {
        try toJSONLines(values.map(\.held), limits: limits, revealSecrets: revealSecrets)
    }

    /// Reads a whole text of JSON Lines with the type: every value, or the
    /// first error. See ``jsonLinesReader(limits:)``.
    public func fromJSONLines(_ text: String, limits: Limits = Limits()) throws(HausError) -> [DecodedValue] {
        try fromJSONLines(bytes: text.utf8, limits: limits)
    }

    /// Reads a whole text of JSON Lines in UTF-8 with the type.
    public func fromJSONLines(bytes: some Collection<UInt8>, limits: Limits = Limits()) throws(HausError)
        -> [DecodedValue]
    {
        var reader = jsonLinesReader(limits: limits)
        return try reader.readAll(bytes)
    }

    /// A reader of JSON Lines (spec §16, "Streams") from chunks, each line
    /// the schema-based JSON of a value of the type (of a stream's value,
    /// for a `Stream` definition). A line has at most the characters of the
    /// text limit. Errors in a line's text have the line's number; errors in a
    /// value have a path that starts with its index, `$[3].total`.
    public func jsonLinesReader(limits: Limits = Limits()) -> JSONLinesReader<DecodedValue> {
        JSONLinesReader(limits: limits) { (b, limits, first) throws(HausError) in
            try read(readJSON(b, limits: limits, mode: .schema, skipBOM: first, isChecked: true), limits)
        }
    }
}

// ── reading ─────────────────────────────────────────────────────

extension SchemaWalker {
    /// The plan for reading the JSON `j` (as the import reads it) with the
    /// type `t`, whose resolved form is `rt`.
    mutating func planJSON(_ j: HausValue, _ rt: SchemaNode, _ t: SchemaNode) throws(HausError) -> Plan {
        if t.isStdUuid {
            guard case .string = j else { throw jsonMismatch(j, t, "a string") }
            return .done(.unchecked(HausTag(valid: "Uuid"), [j]))
        }
        switch (rt.kind, j) {
        case (.builtin(let b), _):
            return .done(try readBuiltin(j, b, t))
        case (.time(let name), .string(let s)):
            try count(97 + 64 * Int64(s.utf8.count))
            if let why = timeError(name, s) { throw fail(.invalidTime, why) }
            return .done(.unchecked(HausTag(valid: name), [j]))
        case (.time, _):
            throw jsonMismatch(j, t, "a string")
        case (.array(let element), .array(let items)):
            return .parts(Parts(.items(items.elements), .all(element)))
        case (.array, _):
            throw jsonMismatch(j, t, "an array")
        case (.map(let element), .record(let r)):
            return .parts(try entries(r, element))
        case (.record(let shape), .record(let r)):
            return .parts(Parts(.fields(r), try types(of: r, shape)))
        case (.map, _), (.record, _):
            throw jsonMismatch(j, t, "an object")
        case (.maybe(let element), _):
            return try planMaybe(j, element, rt, t)
        case (.secret(let item), _):
            return .secret(item)
        case (.variant(let shape), _):
            return try planVariantJSON(j, shape, t)
        case (.param, _), (.ref, _):
            // A type parameter: only in the template of a generic type, which values aren't read with.
            try checkParts(j, limits, depth: depth, path: path)
            return .done(j)
        }
    }

    @inline(never)
    func jsonMismatch(_ j: HausValue, _ t: SchemaNode, _ form: String) -> HausError {
        fail(.typeMismatch, "expected \(t.described) (\(form)), found \(describe(j, for: t))")
    }

    /// The description of the JSON found where `t` is expected: only its kind
    /// if `t` holds a secret, as ``found(_:for:)``.
    private func describe(_ j: HausValue, for t: SchemaNode) -> String {
        guard t.holdsSecret else { return describeJSON(j) }
        return switch j {
        case .string: "a string"
        case .number: "a number"
        case .array: "an array"
        case .record: "an object"
        case .variant, .bytes: "true, false or null"
        }
    }

    mutating func readBuiltin(_ j: HausValue, _ b: Builtin, _ t: SchemaNode) throws(HausError) -> HausValue {
        switch (b, j) {
        case (.string, .string):
            return j
        case (.bytes, .string(let s)):
            guard let bytes = fromBase64(s) else {
                throw fail(.invalidBase64, "expected base64 with padding (RFC 4648 §4), found \(describeJSON(j))")
            }
            return .bytes(bytes)
        case (.bool, .variant("True", _)), (.bool, .variant("False", _)):
            return j
        case (.int8, .number(let n)), (.int16, .number(let n)), (.int32, .number(let n)),
            (.uint8, .number(let n)), (.uint16, .number(let n)), (.uint32, .number(let n)):
            return try integer(n, b) ?? j
        case (.int, .string(let s)), (.int64, .string(let s)), (.uint64, .string(let s)):
            return try intString(s, b)
        case (.float32, .number(let n)): return try float(n, .bits32) ?? j
        case (.float64, .number(let n)): return try float(n, .bits64) ?? j
        case (.float32, .string(let s)), (.float64, .string(let s)):
            switch s {
            case "NaN": return .tag("NaN")
            case "Infinity": return .tag("Infinity")
            case "-Infinity": return .tag("NegInfinity")
            default: break
            }
        case (.decimal, .string(let s)):
            return try decimalString(s)
        case (.any, _):
            var form = SelfDescribing(limits: limits, path: path)
            return try form.value(j, depth: depth)
        default:
            break
        }
        throw jsonMismatch(j, t, jsonForm(of: b))
    }

    /// The JSON a builtin type reads, for messages.
    func jsonForm(of b: Builtin) -> String {
        switch b {
        case .string: "a string"
        case .decimal: "a string of a number"
        case .bytes: "a string in base64 with padding"
        case .bool: "true or false"
        case .int, .int64, .uint64: "a string of a decimal integer"
        case .float32, .float64: #"a number, "NaN", "Infinity" or "-Infinity""#
        case .any: "any JSON"
        default: "a number"
        }
    }

    /// `Int`, `Int64` and `UInt64`, written as a string of a decimal integer:
    /// `-?(0|[1-9][0-9]*)`, `"-0"` being 0.
    func intString(_ s: String, _ b: Builtin) throws(HausError) -> HausValue {
        guard isDecimalInteger(s) else {
            throw fail(
                isJSONNumber(s) ? .notAnInteger : .invalidNumber,
                "expected a decimal integer in a string (\(b.rawValue)), found \(quoteForMessage(s))")
        }
        // A sized type checks its range: a number too long for the limit is out of range for it.
        if b == .int && s.utf8.count > limits.maxNumberLength {
            throw fail(
                .numberTooLong,
                "a number of \(s.utf8.count) characters, more than the limit of \(limits.maxNumberLength)")
        }
        let n = HausNumber(normalized: s)
        return try integer(n, b) ?? .number(n)
    }

    /// A `Decimal`: a JSON number literal in a string, normalized (spec §2).
    func decimalString(_ s: String) throws(HausError) -> HausValue {
        guard isJSONNumber(s) else {
            throw fail(.invalidNumber, "expected a number literal in a string (Decimal), found \(quoteForMessage(s))")
        }
        let n = HausNumber(normalized: normalizeJSONNumber(s))
        if let (code, message) = numberLimitError(n.literal, limits) { throw fail(code, message) }
        return .number(n)
    }

    mutating func planMaybe(_ j: HausValue, _ element: SchemaNode, _ rt: SchemaNode, _ t: SchemaNode)
        throws(HausError) -> Plan
    {
        if rt.jsonNull {
            if case .variant("None", _) = j { return .done(.tag("None")) }
            // Some(x) is one level deeper than the JSON shows.
            return .parts(Parts(.items([j]), .all(element), tag: "Some", steps: .none))
        }
        guard case .record(let r) = j else {
            throw jsonMismatch(j, t, #"{"_tag": "None"} or {"_tag": "Some", "value": …}"#)
        }
        switch try tagMember(r, t) {
        case "None":
            try onlyMembers(r, nil)
            return .done(.tag("None"))
        case "Some":
            let x = try member(r, "value")
            return .parts(Parts(.items([x]), .all(element), tag: "Some", steps: .value))
        case let tag:
            let shown = t.holdsSecret ? "the tag found (not shown)" : quoteForMessage(tag)
            throw fail(.unknownTag, "\(shown) is not allowed here: expected None or Some")
        }
    }

    /// The `"_tag"` of an object: `missing-member` without one,
    /// `invalid-tag` if it isn't a string or isn't a tag (§16.3), at the object.
    func tagMember(_ r: HausRecord, _ t: SchemaNode) throws(HausError) -> String {
        guard let j = r["_tag"] else {
            throw fail(.missingMember, #"expected the member "_tag", found \#(describe(.record(r), for: t))"#)
        }
        guard case .string(let s) = j, isTag(s) else {
            throw fail(.invalidTag, "expected a tag ([A-Z][A-Za-z0-9_]*) in '_tag', found \(describe(j, for: t))")
        }
        return s
    }

    /// The member `name` of an object with `"_tag"` (and no other).
    mutating func member(_ r: HausRecord, _ name: String) throws(HausError) -> HausValue {
        guard let x = r[name] else { throw fail(.missingMember, #"the case needs the member "\#(name)""#) }
        try onlyMembers(r, name)
        return x
    }

    /// Checks that an object has no members besides `"_tag"` and `name`.
    mutating func onlyMembers(_ r: HausRecord, _ name: String?) throws(HausError) {
        for (key, _) in r.fields where !sameCodePoints(key, "_tag") && !(name.map { sameCodePoints(key, $0) } ?? false)
        {
            throw fail(.unexpectedMember, "unexpected member \(quoteForMessage(key))", at: .key(key))
        }
    }

    mutating func planVariantJSON(_ j: HausValue, _ shape: VariantShape, _ t: SchemaNode) throws(HausError) -> Plan {
        if shape.isEnum {
            guard case .string(let s) = j else { throw jsonMismatch(j, t, "a string") }
            guard isTag(s) else {
                throw fail(
                    .invalidTag,
                    "expected a tag ([A-Z][A-Za-z0-9_]*), \(shape.tagList), found \(quoteForMessage(s))")
            }
            guard let c = shape.caseOf(s) else { throw unknownTag(s, shape, t) }
            return .done(.tag(c.hausTag))
        }
        guard case .record(let r) = j else { throw jsonMismatch(j, t, #"an object with "_tag""#) }
        let tag = try tagMember(r, t)
        guard let c = shape.caseOf(tag) else {
            if !shape.open { throw unknownTag(tag, shape, t) }
            return .done(try unknownJSON(HausTag(valid: tag), r))
        }
        if let reserved = c.reservedField { throw fail(.noJsonForm, noJSONForm(reserved)) }
        switch c.payload {
        case .none:
            try onlyMembers(r, nil)
            return .done(.tag(c.hausTag))
        case .record(let fields):
            // The record's fields beside "_tag", at the variant's level and place.
            return .parts(Parts(.fields(r), try types(of: r, fields, payload: true), tag: c.hausTag))
        case .named(let named):
            return try planNamed(r, named, c.hausTag)
        case .positional(let items) where items.count == 1:
            let x = try member(r, "value")
            return .parts(Parts(.items([x]), .each(items), tag: c.hausTag, steps: .value))
        case .positional(let items):
            let args = try values(try member(r, "values"), items, tag, t)
            return .parts(Parts(.items(args), .each(items), tag: c.hausTag, steps: .values))
        }
    }

    /// The members of an object besides `"_tag"`.
    private func withoutTag(_ r: HausRecord) -> HausRecord {
        HausRecord(distinct: r.fields.filter { !sameCodePoints($0.key, "_tag") })
    }

    /// The `"values"` of a case with several arguments. A wrong payload is at
    /// the variant (§15), as in haus text.
    func values(_ x: HausValue, _ items: [SchemaNode], _ tag: String, _ t: SchemaNode) throws(HausError)
        -> [HausValue]
    {
        guard case .array(let a) = x, a.count == items.count else {
            let what = if case .array(let a) = x { "\(a.count)" } else { describe(x, for: t) }
            throw wrongPayload(t, #"\#(tag) takes \#(items.count) arguments, as an array in "values"; found \#(what)"#)
        }
        return a.elements
    }

    /// A tag an open variant doesn't list (§16.3): the bare tag; with
    /// `"_args"` alone, its arguments as self-describing values; otherwise
    /// its other members as a record payload, by the import.
    func unknownJSON(_ tag: HausTag, _ r: HausRecord) throws(HausError) -> HausValue {
        if r.count == 1 { return .tag(tag) }
        if r.count == 2, let args = r["_args"] {
            var form = SelfDescribing(limits: limits, path: path)
            return try form.variant(tag, args, depth: depth)
        }
        let v = HausValue.unchecked(tag, [.record(withoutTag(r))])
        try checkParts(v, limits, depth: depth, path: path)
        return v
    }
}

/// The message of `no-json-form`: a record case with the field `field`,
/// named `_tag` or `_args`. The case isn't named, as it may be a secret's.
func noJSONForm(_ field: String) -> String {
    "the case has a field named \(field), so it has no schema-based JSON form"
}

/// Whether `s` is `-?(0|[1-9][0-9]*)`.
func isDecimalInteger(_ s: String) -> Bool {
    let digits = s.utf8.dropFirst(s.utf8.first == ASCII.minus ? 1 : 0)
    guard let first = digits.first, first != ASCII.zero || digits.count == 1 else { return false }
    return digits.allSatisfy(isDigit)
}

/// Whether `s` is a JSON number literal (RFC 8259), as the JSON reader reads
/// one: `-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?`. Over the number
/// limits or not, it is one.
func isJSONNumber(_ s: String) -> Bool {
    withUTF8(s) { b in
        var reader = JSONReader(b, limits: Limits(), mode: .schema)
        do throws(HausError) {
            _ = try reader.number()
        } catch {
            if error.code == .jsonSyntax { return false }
        }
        return reader.pos == b.count
    }
}

/// A JSON number literal normalized (spec §2): the exponent as `e`, without
/// `+` and leading zeros, and no `-` on a zero exponent: `1E+05` is `1e5`.
func normalizeJSONNumber(_ s: String) -> String {
    guard let e = s.firstIndex(where: { $0 == "e" || $0 == "E" }) else { return s }
    let exponent = s[s.index(after: e)...]
    let negative = exponent.hasPrefix("-")
    let digits = exponent.drop { $0 == "+" || $0 == "-" }.drop { $0 == "0" }
    if digits.isEmpty { return s[..<e] + "e0" }
    return String(s[..<e]) + (negative ? "e-" : "e") + String(digits)
}

// ── writing ─────────────────────────────────────────────────────

/// Writes a value that the type encoded, with its type. As in decoding, the
/// containers being written (``Opened``) are on a stack of their own, so that
/// no nesting takes the thread's stack.
struct SchemaJSONWriter {
    private var path: [PathStep] = []
    /// Inside a `Secret`: how many steps lead to it, the outermost. An error
    /// there is at the secret, and shows nothing of it (spec §15).
    private var secretSteps: Int?

    /// A container being written: its parts, how they are separated, and its end.
    final class Opened {
        let parts: Parts
        /// Write the parts' keys: `"key":` (records and maps).
        let keyed: Bool
        /// Write a comma before the first part too (the fields beside `"_tag"`).
        let commaFirst: Bool
        let close: String
        /// The part to write next.
        var at = 0
        /// The parts written so far.
        var written = 0
        /// The writer's ``secretSteps`` outside it.
        var outerSecret: Int?

        init(_ parts: Parts, keyed: Bool = false, commaFirst: Bool = false, close: String) {
            self.parts = parts
            self.keyed = keyed
            self.commaFirst = commaFirst
            self.close = close
        }
    }

    @inline(never)
    func fail(_ code: HausError.Code, _ message: String) -> HausError {
        guard let secretSteps else { return HausError(code, message, path: pathString(path)) }
        return HausError(
            .invalidSecret, "the secret has no schema-based JSON form (its value is not shown)",
            path: pathString(Array(path.prefix(secretSteps))))
    }

    /// A value that its type didn't encode: not reached.
    @inline(never)
    func cannotEncode(_ v: HausValue, _ t: SchemaNode) -> HausError {
        fail(.cannotEncode, "expected \(t.described), found \(kind(v))")
    }

    /// Writes `root`, which `type` encoded.
    mutating func value(_ root: HausValue, _ type: SchemaNode, to out: inout Output) throws(HausError) {
        var stack: [Opened] = []
        var (v, t) = (root, type)
        while true {
            let outer = secretSteps
            if let opened = try open(v, t, to: &out) {
                opened.outerSecret = outer
                stack.append(opened)
            } else {
                secretSteps = outer
                if stack.isEmpty { return }
                path.removeLast()
            }
            // The next part, after the containers that are at their end.
            while let top = stack.last {
                if out.goesOn(), let next = nextPart(top, to: &out) {
                    (v, t) = next
                    break
                }
                out += top.close.utf8
                secretSteps = top.outerSecret
                stack.removeLast()
                if stack.isEmpty { return }
                path.removeLast()
            }
        }
    }

    /// Starts the next part of a container, and returns it with its type; nil
    /// at its end.
    private mutating func nextPart(_ opened: Opened, to out: inout Output) -> (HausValue, SchemaNode)? {
        while opened.at < opened.parts.count {
            let i = opened.at
            opened.at += 1
            if let type = start(opened, i, to: &out) { return (opened.parts.item(i), type) }
        }
        return nil
    }

    /// Starts part `i` of a container: writes its separator and key, and
    /// returns its type; nil for a field the record type doesn't list (an
    /// open record ignores it).
    @inline(never)
    private mutating func start(_ opened: Opened, _ i: Int, to out: inout Output) -> SchemaNode? {
        guard let type = opened.parts.type(i) else { return nil }
        let step = opened.parts.step(i)
        if opened.written > 0 || opened.commaFirst { out.append(ASCII.comma) }
        opened.written += 1
        if opened.keyed, case .key(let key) = step {
            string(key, to: &out)
            out.append(ASCII.colon)
        }
        path.append(step)
        return type
    }

    private func string(_ s: String, to out: inout Output) { out.quoted(s, escaping: escapeJSON) }

    /// The fields of a record, with their types.
    private func fields(_ r: HausRecord, _ shape: RecordShape) -> Parts {
        var next = 0
        let places = r.fields.map { field -> Int32 in
            guard let place = shape.place(field.key, likely: next) else { return -1 }
            next = place + 1
            return Int32(place)
        }
        return Parts(.fields(r), .fields(shape, places, dropsSome: places.contains(-1)))
    }

    /// Writes a scalar whole, or a container up to its parts, which it returns.
    @inline(never)
    private mutating func open(_ v: HausValue, _ type: SchemaNode, to out: inout Output) throws(HausError) -> Opened? {
        var t = type
        while case .secret(let item) = t.resolved.kind {
            t = item
            if secretSteps == nil { secretSteps = path.count }
        }
        if t.isStdUuid {
            guard case .variant(_, let args) = v, args.count == 1, case .string(let s) = args[0] else {
                throw cannotEncode(v, t)
            }
            string(s, to: &out)
            return nil
        }
        let rt = t.resolved
        switch (rt.kind, v) {
        case (.array(let element), .array(let items)):
            out.append(ASCII.openBracket)
            return Opened(Parts(.items(items.elements), .all(element)), close: "]")
        case (.map(let element), .record(let r)):
            out.append(ASCII.openBrace)
            return Opened(Parts(.fields(r), .all(element)), keyed: true, close: "}")
        case (.record(let shape), .record(let r)):
            out.append(ASCII.openBrace)
            return Opened(fields(r, shape), keyed: true, close: "}")
        case (.maybe(let element), _):
            return try maybe(v, element, rt, to: &out)
        case (.variant(let shape), .variant(let tag, let args)):
            return try variant(tag.name, args.elements, shape, t, to: &out)
        default:
            try scalar(v, rt, t, to: &out)
            return nil
        }
    }

    /// A string, number, byte string, boolean, float, time or `Any`.
    private func scalar(_ v: HausValue, _ rt: SchemaNode, _ t: SchemaNode, to out: inout Output) throws(HausError) {
        switch (rt.kind, v) {
        case (.builtin(.string), .string(let s)):
            string(s, to: &out)
        case (.time, .variant(_, let args)) where args.count == 1:
            guard case .string(let s) = args[0] else { throw cannotEncode(v, t) }
            string(s, to: &out)
        case (.builtin(.bytes), .bytes(let b)):
            out.append(ASCII.quote)
            writeBase64(b, to: &out)
            out.append(ASCII.quote)
        case (.builtin(.bool), .variant(let tag, _)):
            out += (tag == "True" ? "true" : "false").utf8
        case (.builtin(.int), .number(let n)), (.builtin(.int64), .number(let n)), (.builtin(.uint64), .number(let n)),
            (.builtin(.decimal), .number(let n)):
            string(n.literal, to: &out)
        case (.builtin(let b), .number(let n)) where b.isInteger || b == .float32 || b == .float64:
            out += n.literal.utf8
        case (.builtin(.float32), .variant(let tag, _)), (.builtin(.float64), .variant(let tag, _)):
            string(tag == "NegInfinity" ? "-Infinity" : tag.name, to: &out)
        case (.builtin(.any), _):
            write(v, SelfDescribingSpelling(), to: &out)
        default:
            throw cannotEncode(v, t)
        }
    }

    private func maybe(
        _ v: HausValue, _ element: SchemaNode, _ rt: SchemaNode, to out: inout Output
    ) throws(HausError) -> Opened? {
        switch v {
        case .variant("None", _):
            out += (rt.jsonNull ? "null" : #"{"_tag":"None"}"#).utf8
            return nil
        case .variant(_, let args) where args.count == 1:
            let some = Parts(.items(args.elements), .all(element))
            if rt.jsonNull { return Opened(some, close: "") }
            out += #"{"_tag":"Some","value":"#.utf8
            return Opened(some, close: "}")
        default:
            throw cannotEncode(v, rt)
        }
    }

    private func variant(
        _ tag: String, _ args: [HausValue], _ shape: VariantShape, _ t: SchemaNode, to out: inout Output
    ) throws(HausError) -> Opened? {
        if shape.isEnum {
            string(tag, to: &out)
            return nil
        }
        out += #"{"_tag":"#.utf8
        string(tag, to: &out)
        guard let c = shape.caseOf(tag) else {
            // An unknown value.
            if !args.isEmpty {
                out += #","_args":"#.utf8
                write(.unchecked(args), SelfDescribingSpelling(), to: &out)
            }
            out.append(ASCII.closeBrace)
            return nil
        }
        if let reserved = c.reservedField { throw fail(.noJsonForm, noJSONForm(reserved)) }
        switch c.payload {
        case .none:
            out.append(ASCII.closeBrace)
            return nil
        case .record, .named:
            guard args.count == 1, case .record(let r) = args[0], let shape = c.record else {
                throw cannotEncode(.unchecked(args), t)
            }
            return Opened(fields(r, shape), keyed: true, commaFirst: true, close: "}")
        case .positional(let items):
            out += (items.count == 1 ? #","value":"# : #","values":["#).utf8
            return Opened(Parts(.items(args), .each(items)), close: items.count == 1 ? "}" : "]}")
        }
    }
}
