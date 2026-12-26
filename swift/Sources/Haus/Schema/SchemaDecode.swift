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
/// The recursion is `value` and `parts`: a value is first planned (checked,
/// and its parts that go one level deeper listed, ``Plan``) by a function
/// that returns before the parts are decoded. A debug build gives a function
/// a stack slot for every temporary, so this keeps the frames of the
/// recursion small, and values as deep as the depth limit decode on the
/// 512 KiB stack of a thread of Swift's concurrency pool.
struct SchemaWalker {
    let limits: Limits
    let encoding: Bool
    let reading: Bool
    var path: [PathStep]
    var depth = 0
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
        self.path = path
        meter = Meter(root)
    }

    // ── errors ──────────────────────────────────────────────────

    @inline(never)
    func fail(_ code: HausError.Code, _ message: String) -> HausError {
        HausError(code, message, path: pathString(path))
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

    // ── the recursion ───────────────────────────────────────────

    /// What decoding a value takes.
    enum Plan {
        /// Nothing deeper: the value decoded, nil if unchanged.
        case done(HausValue?)
        /// A container, whose parts decode one level deeper.
        case parts(Parts)
        /// A record case by name, `Tag R`: the record, decoded with `R` at
        /// the variant's level and place, is the payload of `tag`.
        case payload(tag: HausTag, HausValue, SchemaNode)
        /// A `Secret a`: the value, decoded as `a`.
        case secret(HausValue, SchemaNode)
    }

    /// Decodes `v` with `t`. A container's parts are decoded here too, one
    /// level deeper, so that the recursion has one frame per level.
    mutating func value(_ v: HausValue, _ t: SchemaNode) throws(HausError) -> HausValue? {
        var out: HausValue?
        if let parts = try parts(v, t, &out) {
            var results: [HausValue]?
            for i in 0..<parts.count {
                guard let type = parts.type(i) else { continue }
                try enter(parts, i)
                let y = try value(parts.item(i), type)
                try leave(parts, i, y, &results)
            }
            out = parts.assemble(results, fresh: reading)
        }
        if rules, case .ref(let inst) = t.kind, let rule = inst.last.rule {
            try check(out ?? v, rule, of: inst.last)
        }
        return out
    }

    /// Checks the rule of the type `inst` on `v`, the value its shape
    /// decoded, after its parts (spec/rules.md §9.1): a rejection is
    /// `rule-rejected` here, with the type's id and the rule's message
    /// (§9.5), and `cannot-encode` when encoding. Kept out of the recursion,
    /// whose frames stay small.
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

    /// The parts of `v` to decode one level deeper with `t`; nil if it has
    /// none, and then `out` is its value (nil if unchanged).
    @inline(never)
    mutating func parts(_ v: HausValue, _ t: SchemaNode, _ out: inout HausValue?) throws(HausError) -> Parts? {
        switch try plan(v, t) {
        case .parts(let parts): return parts
        case .done(let value): out = value
        case .payload(let tag, let record, let type): out = try value(record, type).map { .unchecked(tag, [$0]) }
        case .secret(let x, let item): out = try secret(x, item)
        }
        return nil
    }

    /// Starts part `i` of a container, one level deeper.
    @inline(never)
    mutating func enter(_ parts: Parts, _ i: Int) throws(HausError) {
        if depth >= limits.maxDepth { throw tooDeep() }
        depth += 1
        if let prefix = parts.prefix { path.append(prefix) }
        if let step = parts.step(i) { path.append(step) }
    }

    /// Ends part `i` of a container, decoded as `y`.
    @inline(never)
    mutating func leave(_ parts: Parts, _ i: Int, _ y: HausValue?, _ results: inout [HausValue]?) throws(HausError) {
        // An empty record, array or record payload is a level, as when
        // parsing (spec §7), though it has nothing in it to nest.
        if depth >= limits.maxDepth && isEmptyLevel(y ?? parts.item(i)) { throw tooDeep() }
        depth -= 1
        if parts.step(i) != nil { path.removeLast() }
        if parts.prefix != nil { path.removeLast() }
        if let y { parts.set(&results, i, y) }
    }

    /// The plan for `v` with `t`, after counting its steps.
    @inline(never)
    mutating func plan(_ v: HausValue, _ t: SchemaNode) throws(HausError) -> Plan {
        try count(1 + characters(v))
        let rt = t.resolved
        return reading ? try planJSON(v, rt, t) : try planDecode(v, rt, t)
    }

    /// The type of each field of `r`, in one pass: nil for one that an open
    /// record drops, and for `"_tag"` in the JSON of a `payload`. It fails for
    /// a missing field, and one that a closed record doesn't list.
    @inline(never)
    mutating func types(
        of r: HausRecord, _ shape: RecordShape, payload: Bool = false
    ) throws(HausError) -> Parts.Types {
        var types: [SchemaNode?] = []
        types.reserveCapacity(r.count)
        var (required, characters, unlisted) = (0, 0, String?.none)
        for (key, _) in r.fields {
            characters += key.utf8.count
            guard let f = payload && sameCodePoints(key, "_tag") ? nil : shape.field(key) else {
                if unlisted == nil && !(payload && sameCodePoints(key, "_tag")) { unlisted = key }
                types.append(nil)
                continue
            }
            if !f.optional { required += 1 }
            types.append(f.type)
        }
        try count(Int64(characters))
        if required < shape.required { throw missingFields(of: shape, in: r) }
        if shape.closed, let unlisted {
            path.append(.key(unlisted))
            throw fail(.unknownField, "\(quoteKey(unlisted)) is not a field of this closed record")
        }
        return .each(types)
    }

    /// The parts of a map, its keys counted.
    mutating func entries(_ r: HausRecord, _ element: SchemaNode) throws(HausError) -> Parts {
        try count(r.fields.reduce(0) { $0 + Int64($1.key.utf8.count) })
        return Parts(.fields(r), .all(element), .record)
    }

    /// Decodes `v` as `item`, and replaces any error inside by one at the
    /// secret itself, with its type only (spec §15): messages quote values,
    /// keys and tags of the data, and paths may name keys. Encoding refuses it
    /// (`cannot-encode`, at the secret, "decode.secret.encode-refused") unless
    /// the program passes `revealSecrets`.
    mutating func secret(_ v: HausValue, _ item: SchemaNode) throws(HausError) -> HausValue? {
        if encoding && !revealSecrets {
            // Nothing of what was given: it may be the secret itself.
            throw fail(.cannotEncode, "a Secret is written only with revealSecrets (spec §15)")
        }
        // Secrets directly around one another, at most ``maxSecrets``, take no stack.
        var inner = item
        while case .secret(let next) = inner.resolved.kind {
            inner = next
            try count(1)
        }
        let (at, depth) = (path.count, self.depth)
        do {
            return try value(v, inner)
        } catch {
            path.removeLast(path.count - at)
            self.depth = depth
            throw invalidSecret(item)
        }
    }

    @inline(never)
    func invalidSecret(_ item: SchemaNode) -> HausError {
        fail(.invalidSecret, "expected \(item.described) (a Secret: the value is not shown)")
    }

    // ── plans ───────────────────────────────────────────────────

    mutating func planDecode(_ v: HausValue, _ rt: SchemaNode, _ t: SchemaNode) throws(HausError) -> Plan {
        switch (rt.kind, v) {
        case (.array(let element), .array(let items)):
            return .parts(Parts(.items(items.elements), .all(element), .array))
        case (.map(let element), .record(let r)):
            return .parts(try entries(r, element))
        case (.record(let shape), .record(let r)):
            return .parts(Parts(.fields(r), try types(of: r, shape), .record))
        case (.variant(let shape), _):
            return try planVariant(v, shape, t)
        case (.maybe(let element), _):
            switch v {
            case .variant("None", let args) where args.isEmpty:
                return .done(nil)
            case .variant("Some", let args) where args.count == 1:
                return .parts(Parts(.items(args.elements), .each([element]), .variant("Some")))
            default:
                throw notCase(v, "None", "Some", "expected None or Some(…) (\(t.described)), found \(found(v, for: t))")
            }
        case (.secret(let item), _):
            return .secret(v, item)
        case (.time(let name), _):
            return .done(try time(v, name, t))
        case (.builtin(let b), _):
            return .done(try builtin(v, b, t))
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
            return .parts(Parts(.fields(r), try types(of: r, fields), .payload(tag)))
        case .named(let named):
            guard args.count == 1, case .record = args[0] else { throw notOneRecord(tag, args, t) }
            return .payload(tag: tag, args[0], named)
        case .positional(let items):
            if items.count != args.count { throw wrongArguments(tag.name, items, args.count, t) }
            return .parts(Parts(.items(args.elements), .each(items), .variant(tag)))
        }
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

    mutating func builtin(_ v: HausValue, _ b: Builtin, _ t: SchemaNode) throws(HausError) -> HausValue? {
        switch (b, v) {
        case (.any, _): return try raw(v)
        case (.string, .string), (.bytes, .bytes): return nil
        case (.bool, .variant(let tag, let args)):
            if tag == "True" || tag == "False" {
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
        let digits = text.utf8.drop { $0 == ASCII.minus }
        guard !digits.isEmpty, digits.allSatisfy(isDigit) else {
            throw fail(.notAnInteger, "expected a whole number (\(b.rawValue)), found \(short(text))")
        }
        let zero = digits.allSatisfy { $0 == ASCII.zero }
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
            path.append(.index(0))
            throw fail(.invalidTime, why)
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

/// Whether `v` is an empty record or array, or a variant with an empty
/// record payload (`Tag {}`): a level of nesting with nothing below it.
func isEmptyLevel(_ v: HausValue) -> Bool {
    switch v {
    case .array(let items): items.isEmpty
    case .record(let r): r.isEmpty
    case .variant(_, let args):
        if args.count == 1, case .record(let r) = args[0] { r.isEmpty } else { false }
    default: false
    }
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
