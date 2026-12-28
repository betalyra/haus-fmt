// Decoding with a schema (spec §15). The result is a haus value: the one an
// encoder writes back, with floats in their one spelling, integers in
// decimal (-0 as 0), and the fields an open record ignores left out. Parts
// the type keeps as they are are the input's own values. Where its secrets
// are, the type says (``DecodedValue``).

/// Decodes (or, encoding, checks) one value with a type. Its functions
/// return the value decoded, or nil when that is the value given, unchanged.
/// With `reading`, the value is JSON read as by the import, and is read as
/// schema-based JSON (§16.3, SchemaJSON.swift).
///
/// It doesn't recurse: a value is first planned (checked, and its parts that
/// go one level deeper listed, ``Plan``), and the containers being decoded are
/// on a stack of their own, from which the path of an error is made. So values
/// as deep as the depth limit decode on the 512 KiB stack of a thread of
/// Swift's concurrency pool.
struct SchemaWalker {
    let limits: Limits
    let encoding: Bool
    let reading: Bool
    /// The path of the value the walk began with.
    private let start: [PathStep]
    /// The containers being decoded, the innermost last.
    private var open: [OpenParts] = []
    /// How many levels deep the value being decoded is, counted as spec §7.3
    /// counts values built in code: the ``OpenParts/levels`` of `open`.
    private(set) var depth = 0
    var meter: Meter
    /// Whether the types' rules are checked: not on a rule's examples (spec/rules.md §4.4).
    var rules = true
    /// Encoding: whether a `Secret` is written in full (spec §15, "Encoding a
    /// secret"); else it is `cannot-encode`, at the secret.
    var revealSecrets = false

    /// A walker for the value `root`, at `path`.
    init(
        _ root: HausValue, limits: Limits, encoding: Bool = false, reading: Bool = false, path: [PathStep] = []
    ) {
        self.limits = limits
        self.encoding = encoding
        self.reading = reading
        start = path
        meter = Meter(root)
    }

    /// The path of the value being decoded.
    var path: [PathStep] { start + open.flatMap(\.path) }

    // ── errors ──────────────────────────────────────────────────

    /// An error at the value being decoded, or at `step` of it.
    @inline(never)
    func fail(_ code: HausError.Code, _ message: String, at step: PathStep? = nil) -> HausError {
        HausError(code, message, path: pathString(step.map { path + [$0] } ?? path))
    }

    @inline(never)
    func mismatch(_ v: HausValue, _ t: SchemaNode) -> HausError {
        fail(.typeMismatch, "expected \(t.described), found \(found(v, for: t))")
    }

    @inline(never)
    func tooDeep() -> HausError { fail(.nestingTooDeep, "nesting deeper than \(limits.maxDepth) levels") }

    /// Counts steps, and fails for more than the input allows.
    @inline(__always)
    mutating func count(_ steps: Int64) throws(HausError) {
        if let most = meter.count(steps) {
            throw fail(
                .stepBudget, "decoding takes more than \(most) steps, more than any schema needs for this value")
        }
    }

    // ── the walk ────────────────────────────────────────────────

    /// What decoding a value takes.
    enum Plan {
        /// Nothing deeper: the value decoded, nil if unchanged.
        case done(HausValue?)
        /// A container, whose parts decode one level deeper.
        case parts(Parts)
        /// A `Secret a`: the value, decoded as `a`.
        case secret(SchemaNode)
    }

    /// Decodes `v` with `t`, an error inside a `Secret` being at the secret.
    mutating func value(_ v: HausValue, _ t: SchemaNode) throws(HausError) -> HausValue? {
        do {
            return try walk(v, t)
        } catch {
            guard let i = open.firstIndex(where: { $0.secret != nil }), let item = open[i].secret else { throw error }
            open.removeLast(open.count - i)
            throw invalidSecret(item)
        }
    }

    /// Decodes `root` with its type. The containers around the value being
    /// decoded are in `open`, so that no nesting takes the thread's stack.
    private mutating func walk(_ root: HausValue, _ type: SchemaNode) throws(HausError) -> HausValue? {
        var (v, t) = (root, type)
        while true {
            var out: HausValue?
            if try !begin(v, t, &out) {
                let inst = ruled(t)
                if inst != nil || depth >= limits.maxDepth { try check(out ?? v, inst) }
                if open.isEmpty { return out }
                end(out)
            }
            // The next part, after the containers that are at their end.
            while true {
                if let next = try nextPart() {
                    (v, t) = next
                    break
                }
                let ended = open[open.count - 1].ruled
                let y = close()
                if ended != nil || depth >= limits.maxDepth {
                    let top = open.count - 1
                    try check(y ?? (top < 0 ? root : open[top].parts.item(open[top].at)), ended)
                }
                if open.isEmpty { return y }
                end(y)
            }
        }
    }

    /// The type `t` stands for, if it has a rule to check.
    @inline(__always)
    private func ruled(_ t: SchemaNode) -> Instance? {
        guard rules, case .ref(let inst) = t.kind, inst.last.rule != nil else { return nil }
        return inst.last
    }

    /// Checks `v`, the value that its shape decoded, and the rule of its type.
    @inline(never)
    private mutating func check(_ v: HausValue, _ inst: Instance?) throws(HausError) {
        if depth >= limits.maxDepth { try checkLevel(v) }
        if let inst, let rule = inst.rule { try check(v, rule, of: inst) }
    }

    /// Checks that `v`, decoded where no level is left, is none: a level with
    /// nothing in it to nest is one too (spec §7.3), an empty record or array,
    /// or a `Date` or `Uuid`, which JSON writes as a string.
    @inline(never)
    func checkLevel(_ v: HausValue) throws(HausError) {
        switch v {
        case .number, .string, .bytes: return
        case .array, .record: throw tooDeep()
        case .variant(_, let args): if !args.isEmpty { throw tooDeep() }
        }
    }

    /// Checks the rule of the type `inst` on `v`, the value its shape
    /// decoded, after its parts (spec/rules.md §9.1): a rejection is
    /// `rule-rejected` here, with the type's id and the rule's message
    /// (§9.5), and `cannot-encode` when encoding.
    @inline(never)
    mutating func check(_ v: HausValue, _ rule: CompiledRule, of inst: Instance) throws(HausError) {
        var steps: Int64 = 0
        let message = rule.rejection(of: v, &steps)
        try count(steps)
        guard let message else { return }
        if encoding {
            throw fail(.cannotEncode, "type \(cutID(inst.id)): \(message)").rejected(type: inst.id)
        }
        throw fail(.ruleRejected, message).rejected(type: inst.id)
    }

    /// Starts decoding `v` with `t`: whether it has parts to decode one level
    /// deeper, which are then the innermost of `open`. Otherwise `out` is its
    /// value (nil if unchanged).
    @inline(never)
    mutating func begin(_ v: HausValue, _ t: SchemaNode, _ out: inout HausValue?) throws(HausError) -> Bool {
        switch try plan(v, t) {
        case .parts(let parts):
            if depth >= limits.maxDepth && parts.keepsSome { throw tooDeep() }
            // Tag { … } is one level, the record's (spec §7.3).
            let levels = parts.holdOnlyRecord(json: reading) ? 0 : 1
            if open.isEmpty { open.reserveCapacity(8) }
            // A rule stands only on a variant.
            open.append(OpenParts(parts, ruled: parts.tag == nil ? nil : ruled(t), levels: levels))
            depth += levels
            return true
        case .done(let value):
            out = value
            return false
        case .secret(let item):
            try openSecret(v, item)
            return true
        }
    }

    /// The next part of the innermost container that isn't a scalar, with its type, after decoding the scalars before it; nil at its end.
    @inline(never)
    mutating func nextPart() throws(HausError) -> (HausValue, SchemaNode)? {
        let top = open.count - 1
        while open[top].at < open[top].parts.count {
            guard let type = open[top].parts.type(open[top].at) else {
                open[top].at += 1
                continue
            }
            let part = open[top].parts.item(open[top].at)
            guard !reading, let scalar = Scalar(type.resolved.kind) else { return (part, type) }
            try count(1 + characters(part))
            let y = try self.scalar(part, scalar, type)
            if depth >= limits.maxDepth { try checkLevel(y ?? part) }
            end(y)
        }
        return nil
    }

    /// Ends the part that the innermost container is at, decoded as `y` (nil
    /// if unchanged).
    @inline(never)
    mutating func end(_ y: HausValue?) {
        let top = open.count - 1
        if let y { open[top].set(y) }
        open[top].at += 1
    }

    /// Ends the innermost container: its value, nil if unchanged.
    @inline(never)
    mutating func close() -> HausValue? {
        let last = open.removeLast()
        depth -= last.levels
        if last.secret != nil { return last.results?.first }
        return last.parts.assemble(last.results, fresh: reading)
    }

    /// The plan for `v` with `t`, after counting its steps.
    @inline(never)
    mutating func plan(_ v: HausValue, _ t: SchemaNode) throws(HausError) -> Plan {
        let rt = t.resolved
        if case .secret(let item) = rt.kind {
            try count(1)
            return .secret(item)
        }
        try count(1 + characters(v))
        return reading ? try planJSON(v, rt, t) : try planDecode(v, rt, t)
    }

    /// The type of each field of `r`, in one pass: none for one that an open
    /// record drops, and for `"_tag"` in the JSON of a `payload`. It fails for
    /// a missing field, and one that a closed record doesn't list.
    @inline(never)
    mutating func types(
        of r: HausRecord, _ shape: RecordShape, payload: Bool = false
    ) throws(HausError) -> Parts.Types {
        var places = [Int32](repeating: -1, count: r.count)
        var (required, characters, dropped) = (0, 0, 0)
        var next = 0  // where the next field is, if they come in the order of the type
        for i in r.fields.indices {
            characters += r.fields[i].key.utf8.count
            guard let place = shape.place(r.fields[i].key, likely: next),
                !(payload && sameCodePoints(r.fields[i].key, "_tag"))
            else {
                dropped += 1
                continue
            }
            if !shape.fields[place].optional { required += 1 }
            places[i] = Int32(place)
            next = place + 1
        }
        try count(Int64(characters))
        if required < shape.required { throw missingFields(of: shape, in: r) }
        let types = Parts.Types.fields(shape, places, dropsSome: dropped > 0)
        if shape.closed && dropped > 0,
            let i = places.indices.first(where: { places[$0] < 0 && !(payload && sameCodePoints(r[$0].key, "_tag")) })
        {
            let key = r[i].key
            throw fail(.unknownField, "\(quoteKey(key)) is not a field of this closed record", at: .key(key))
        }
        return types
    }

    /// The parts of a map, its keys counted.
    mutating func entries(_ r: HausRecord, _ element: SchemaNode) throws(HausError) -> Parts {
        try count(r.fields.reduce(0) { $0 + Int64($1.key.utf8.count) })
        return Parts(.fields(r), .all(element))
    }

    /// Opens the value `v` of a `Secret item`: it is decoded as
    /// `item`, and any error inside is replaced by one at the secret itself,
    /// with its type only (spec §15): messages quote values, keys and tags of
    /// the data, and paths may name keys. Encoding refuses it (`cannot-encode`,
    /// at the secret, "decode.secret.encode-refused") unless the program passes
    /// `revealSecrets`.
    @inline(never)
    mutating func openSecret(_ v: HausValue, _ item: SchemaNode) throws(HausError) {
        if encoding && !revealSecrets {
            // Nothing of what was given: it may be the secret itself.
            throw fail(.cannotEncode, secretRefused)
        }
        var inner = item
        while case .secret(let next) = inner.resolved.kind {
            try count(1)
            inner = next
        }
        open.append(OpenParts(Parts(.items([v]), .all(inner), steps: .none), ruled: nil, levels: 0, secret: item))
    }

    @inline(never)
    func invalidSecret(_ item: SchemaNode) -> HausError {
        fail(.invalidSecret, "expected \(item.described) (a Secret: the value is not shown)")
    }

    // ── plans ───────────────────────────────────────────────────

    mutating func planDecode(_ v: HausValue, _ rt: SchemaNode, _ t: SchemaNode) throws(HausError) -> Plan {
        switch (rt.kind, v) {
        case (.array(let element), .array(let items)):
            return .parts(Parts(.items(items.elements), .all(element)))
        case (.map(let element), .record(let r)):
            return .parts(try entries(r, element))
        case (.record(let shape), .record(let r)):
            return .parts(Parts(.fields(r), try types(of: r, shape)))
        case (.variant(let shape), _):
            return try planVariant(v, shape, t)
        case (.maybe(let element), _):
            switch v {
            case .variant(let tag, let args) where args.isEmpty && tag.name == "None":
                return .done(nil)
            case .variant(let tag, let args) where args.count == 1 && tag.name == "Some":
                return .parts(Parts(.items(args.elements), .all(element), tag: tag))
            default:
                throw notCase(v, "None", "Some", "expected None or Some(…) (\(t.described)), found \(found(v, for: t))")
            }
        case (.secret(let item), _):
            return .secret(item)
        case (.time(let name), _):
            return .done(try scalar(v, .time(name), t))
        case (.builtin(let b), _):
            return .done(try scalar(v, .builtin(b), t))
        case (.param, _), (.ref, _):
            return .done(nil)
        case (.array, _), (.map, _), (.record, _):
            throw mismatch(v, t)
        }
    }

    mutating func planVariant(_ v: HausValue, _ shape: VariantShape, _ t: SchemaNode) throws(HausError) -> Plan {
        guard case .variant(let tag, let args) = v else { throw mismatch(v, t) }
        guard let c = shape.caseOf(tag.name) else {
            if shape.open { return .done(try raw(v)) }
            throw unknownTag(tag.name, shape, t)
        }
        switch c.payload {
        case .none:
            if !args.isEmpty { throw wrongPayload(t, "\(tag) takes no payload") }
            return .done(nil)
        case .record(let fields):
            // Tag { … }: the record is at the variant's level and place.
            guard args.count == 1, case .record(let r) = args[0] else { throw notOneRecord(tag, args, t) }
            return .parts(Parts(.fields(r), try types(of: r, fields), tag: tag))
        case .named(let named):
            guard args.count == 1, case .record(let r) = args[0] else { throw notOneRecord(tag, args, t) }
            return try planNamed(r, named, tag)
        case .positional(let items):
            if items.count != args.count { throw wrongArguments(tag.name, items, args.count, t) }
            return .parts(Parts(.items(args.elements), .each(items), tag: tag))
        }
    }

    /// The plan for the record `r` of a case `Tag R` by name, at the variant's
    /// level and place as that of a case written `Tag { … }`; `r` is a value of
    /// its own.
    mutating func planNamed(_ r: HausRecord, _ named: SchemaNode, _ tag: HausTag) throws(HausError) -> Plan {
        guard case .record(let fields) = named.resolved.kind else { throw mismatch(.record(r), named) }
        try count(1)
        return .parts(Parts(.fields(r), try types(of: r, fields, payload: reading), tag: tag))
    }

    @inline(never)
    func missingFields(of shape: RecordShape, in r: HausRecord) -> HausError {
        let missing = shape.fields.lazy.filter { !$0.optional && r[$0.key] == nil }.prefix(6).map(\.key)
        let shown = missing.prefix(5).map(quoteKey) + (missing.count > 5 ? ["…"] : [])
        return fail(.missingField, "missing field\(shown.count > 1 ? "s" : "") \(shown.joined(separator: ", "))")
    }

    @inline(never)
    func unknownTag(_ tag: String, _ shape: VariantShape, _ t: SchemaNode) -> HausError {
        let shown = t.holdsSecret ? "the tag found (not shown)" : quoteForMessage(tag)
        return fail(.unknownTag, "\(shown) is not allowed here: expected \(shape.tagList)")
    }

    /// The error for a wrong payload where `t` is expected. If that holds a
    /// secret, the value may be the secret without its wrapper, so that
    /// nothing of it is shown, not its tag either (spec §15, "Secrets").
    @inline(never)
    func wrongPayload(_ t: SchemaNode, _ message: @autoclosure () -> String) -> HausError {
        fail(
            .wrongPayload,
            t.holdsSecret ? "expected \(t.described), found a variant with a payload that doesn't fit" : message())
    }

    @inline(never)
    func notOneRecord(_ tag: HausTag, _ args: HausArguments, _ t: SchemaNode) -> HausError {
        let what =
            switch args.count {
            case 0: "no payload"
            case 1: found(args[0], for: t)
            default: "\(args.count) arguments"
            }
        return wrongPayload(t, "\(tag) takes one argument, a record; found \(what)")
    }

    @inline(never)
    func wrongArguments(_ tag: String, _ items: [SchemaNode], _ count: Int, _ t: SchemaNode) -> HausError {
        let described = items.map(\.described).joined(separator: ", ")
        return wrongPayload(
            t, "\(tag) takes \(items.count) argument\(items.count == 1 ? "" : "s") (\(described)), found \(count)")
    }

    /// The error for a value that isn't one of the cases of a closed variant
    /// with the two tags (`Bool`, `Maybe`): a known tag with the wrong
    /// payload, an unknown tag, or not a variant at all.
    @inline(never)
    func notCase(_ v: HausValue, _ a: String, _ b: String, _ message: @autoclosure () -> String) -> HausError {
        guard case .variant(let tag, _) = v else { return fail(.typeMismatch, message()) }
        return fail(tag.name == a || tag.name == b ? .wrongPayload : .unknownTag, message())
    }

    // ── scalars ─────────────────────────────────────────────────

    /// A type whose values are decoded without going deeper.
    enum Scalar {
        case builtin(Builtin)
        case time(String)

        /// Nil for a type with parts, and for a reference.
        init?(_ kind: SchemaNode.Kind) {
            switch kind {
            case .builtin(let b): self = .builtin(b)
            case .time(let name): self = .time(name)
            default: return nil
            }
        }
    }

    /// Decodes `v`, whose steps are counted, with a scalar type `t`.
    mutating func scalar(_ v: HausValue, _ scalar: Scalar, _ t: SchemaNode) throws(HausError) -> HausValue? {
        switch scalar {
        case .builtin(let b): try builtin(v, b, t)
        case .time(let name): try time(v, name, t)
        }
    }

    mutating func builtin(_ v: HausValue, _ b: Builtin, _ t: SchemaNode) throws(HausError) -> HausValue? {
        switch (b, v) {
        case (.any, _): return try raw(v)
        case (.string, .string), (.bytes, .bytes): return nil
        case (.bool, .variant(let tag, let args)):
            if tag.name == "True" || tag.name == "False" {
                if args.isEmpty { return nil }
                throw fail(.wrongPayload, "expected \(t.described), found \(found(v)) with a payload")
            }
            throw fail(.unknownTag, "expected \(t.described) (True or False), found \(found(v))")
        case (.float32, .variant(let tag, let args)), (.float64, .variant(let tag, let args)):
            if args.isEmpty && ["NaN", "Infinity", "NegInfinity"].contains(tag) { return nil }
        case (.float32, .number(let n)): return try float(n, .bits32)
        case (.float64, .number(let n)): return try float(n, .bits64)
        case (.decimal, .number(let n)):
            try checkNumber(n)
            return nil
        case (_, .number(let n)) where b.isInteger:
            return try integer(n, b)
        default:
            break
        }
        throw mismatch(v, t)
    }

    /// Checks a number against the number limits: when encoding, as a parser
    /// or a JSON reader has.
    func checkNumber(_ n: HausNumber) throws(HausError) {
        guard encoding, let (code, message) = numberLimitError(n.literal, limits) else { return }
        throw fail(code, message)
    }

    func integer(_ n: HausNumber, _ b: Builtin) throws(HausError) -> HausValue? {
        try checkNumber(n)
        let text = n.literal
        guard n.isInteger else {
            throw fail(.notAnInteger, "expected a whole number (\(b.rawValue)), found \(short(text))")
        }
        let zero = text == "0" || text == "-0"
        if let range = b.range, !zero, !fits(text, range) { throw outOfRange(text, b, range) }
        // -0 is 0 (spec §15).
        return zero && text != "0" ? .number(HausNumber(0)) : nil
    }

    @inline(never)
    func outOfRange(_ text: String, _ b: Builtin, _ range: (bits: Int, signed: Bool)) -> HausError {
        let half = UInt64(1) << (range.bits - 1)
        let (lo, hi) = range.signed ? ("-\(half)", "\(half - 1)") : ("0", "\(UInt64.max >> (64 - range.bits))")
        return fail(.outOfRange, "\(short(text)) is out of range for \(b.rawValue) (\(lo) to \(hi))")
    }

    /// Rounds a number to the nearest float of the width, directly from its
    /// exact decimal value, and writes it in its one spelling (spec §15).
    func float(_ n: HausNumber, _ width: FloatWidth) throws(HausError) -> HausValue? {
        try checkNumber(n)
        if isSpelledFloat(n.literal, width) { return nil }
        let f = roundToFloat(n.literal, width)
        if f.isInfinite {
            throw fail(.outOfRange, "\(short(n.literal)) is too large for \(width == .bits32 ? "Float32" : "Float64")")
        }
        let spelled = floatSpelling(f, width)
        return spelled == n.literal ? nil : .number(HausNumber(normalized: spelled))
    }

    /// Checks a value kept as it is (an `Any`, an unknown tag): its numbers
    /// and its nesting, within the limits (spec §9.8).
    func raw(_ v: HausValue) throws(HausError) -> HausValue? {
        try checkParts(v, limits, depth: depth, path: path)
        return nil
    }

    mutating func time(_ v: HausValue, _ name: String, _ t: SchemaNode) throws(HausError) -> HausValue? {
        guard case .variant(let tag, let args) = v, tag.name == name else { throw mismatch(v, t) }
        guard args.count == 1, case .string(let text) = args[0] else {
            throw fail(.typeMismatch, #"write \#(name)("…") with one string"#)
        }
        // Its rule: at most 96 operations, and 64 steps for each character (spec §15).
        try count(97 + 65 * Int64(text.utf8.count))
        if let why = timeError(name, text) {
            throw fail(.invalidTime, why, at: .index(0))
        }
        return nil
    }
}

/// Whether the integer `text` (digits with an optional `-`) is in the range.
func fits(_ text: String, _ range: (bits: Int, signed: Bool)) -> Bool {
    if range.signed {
        guard let n = Int64(text) else { return false }
        return range.bits == 64 || (-(Int64(1) << (range.bits - 1))..<(Int64(1) << (range.bits - 1))).contains(n)
    }
    guard let n = UInt64(text) else { return false }
    return range.bits == 64 || n < UInt64(1) << range.bits
}

/// At most 30 characters of a number's text, for messages.
func short(_ text: String) -> String {
    text.utf8.count > 30 ? String(text.unicodeScalars.prefix(30)) + "…" : text
}

/// A short description of a value, for messages.
func found(_ v: HausValue) -> String {
    switch v {
    case .string(let s):
        s.utf8.count > 80 || s.unicodeScalars.count > 20 ? "a string" : "the string \(quoteForMessage(s))"
    case .number(let n): "the number \(short(n.literal))"
    case .variant(let tag, _): "the tag \(quoteForMessage(tag.name))"
    default: kind(v)
    }
}

/// The kind of a value, which shows nothing of it.
func kind(_ v: HausValue) -> String {
    switch v {
    case .string: "a string"
    case .number: "a number"
    case .bytes: "bytes"
    case .array: "an array"
    case .record: "a record"
    case .variant: "a variant"
    }
}

/// The description of a value found where `t` is expected. If that holds a
/// secret, the value may be the secret without its wrapper, so only its kind
/// is named (spec §15, "Secrets").
func found(_ v: HausValue, for t: SchemaNode) -> String { t.holdsSecret ? kind(v) : found(v) }
