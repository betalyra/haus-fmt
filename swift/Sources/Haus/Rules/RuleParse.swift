// The parser of the rule language (spec/rules.md §3), as more productions of
// the schema file parser: rules after types, and `chars`, `pattern` and `fn`
// definitions. Patterns, expressions and binders are read with explicit
// stacks, so that they never grow the call stack; how deep they nest is
// counted while they are read (§7.6).

/// The codes of the core for comments, whitespace and strings (§8.1), which
/// an error in a string of a rule keeps.
let textErrorCodes: Set<HausError.Code> = [
    .invalidUtf8, .unterminatedString, .stringLineBreak, .controlCharacter, .bidiControl, .invalidEscape,
    .invalidUnicodeEscape, .loneCarriageReturn, .unterminatedComment, .straySlash,
]

/// Those that an error in an example keeps: of block strings too, and of the
/// limits; any other error in an example is `schema-syntax`.
let exampleErrorCodes: Set<HausError.Code> = textErrorCodes.union([
    .blockStringOpening, .blockStringClosing, .blockStringIndent, .unterminatedBlockString, .numberTooLong,
    .exponentTooLarge, .nestingTooDeep,
])

/// An operator or a bracket still open in an expression.
private enum ExprFrame {
    case neg(Int)
    case not(Int)
    case binary(BinaryOp, Int)
    case paren(Int)
    case call(String, Int, args: Int)
    case ifCond(Int), ifThen(Int), ifElse(Int)
    case inLow(Int), inHigh(Int)

    /// The level of an operator; nil for a bracket.
    var level: Int? {
        switch self {
        case .neg: 7
        case .not: 3
        case .binary(let op, _): op.level
        default: nil
        }
    }

    /// The level of what a bracket holds: an expression, or a sum.
    var holds: Int {
        switch self {
        case .inLow, .inHigh: 5
        default: 0
        }
    }

    /// What closes a bracket, for messages.
    var closer: String {
        switch self {
        case .paren: "')'"
        case .call: "',' or ')'"
        case .ifCond: "'then'"
        case .ifThen: "'else'"
        case .inLow: "'..'"
        default: "more of the expression"
        }
    }
}

extension SchemaParser {
    // ── tokens ──────────────────────────────────────────────────

    /// A schema-syntax error at `at`.
    func syntax(_ at: Int, _ message: String) -> SchemaFailure {
        SchemaFailure(at, .schemaSyntax, message)
    }

    /// Starts a level of nesting as written (§7.6); the one that ends it
    /// takes 1 from `ruleDepth`.
    mutating func enterRule(_ at: Int) throws(SchemaFailure) {
        ruleDepth += 1
        if ruleDepth > maxRuleNesting {
            throw SchemaFailure(at, .ruleTooLarge, "nested deeper than \(maxRuleNesting) levels")
        }
    }

    /// Runs the data parser on the file's bytes from `pos`, and converts its
    /// errors to errors at their offset in the file: `keep` codes stay, any
    /// other is `schema-syntax`.
    func withDataParser<T>(
        keep: Set<HausError.Code>, _ body: (inout Parser) throws(HausError) -> T
    ) throws(SchemaFailure) -> (T, Int) {
        let start = pos
        let result: Result<(T, Int), HausError> = s.withUnsafeBufferPointer { b in
            var p = Parser(b, limits: Limits(), keep: false)
            p.fileStart = false
            p.pos = start
            do throws(HausError) {
                let v = try body(&p)
                return .success((v, p.pos))
            } catch {
                return .failure(error)
            }
        }
        switch result {
        case .success(let r): return r
        case .failure(let e):
            let at = e.position.map { offset(from: 0, line: $0.line, column: $0.column) } ?? start
            throw SchemaFailure(at, keep.contains(e.code) ? e.code : .schemaSyntax, e.message)
        }
    }

    /// A basic string at `pos` (never a block string, §3.2), without the
    /// blanks after it: its code points after escapes.
    mutating func rawString() throws(SchemaFailure) -> String {
        guard byte(pos) == ASCII.quote else { throw expected("a string") }
        // `"""` is the string "" and a '"', as in field names: no block strings here.
        if hasPrefix(#"""""#, at: pos) {
            pos += 2
            return ""
        }
        let (value, end) = try withDataParser(keep: textErrorCodes) { (p) throws(HausError) in
            try p.basicString()
        }
        pos = end
        return value
    }

    /// A basic string and the blanks after it.
    mutating func ruleString() throws(SchemaFailure) -> String {
        let s = try rawString()
        try ws()
        return s
    }

    /// Whether a digit is at `i`.
    func isDigitAt(_ i: Int) -> Bool { byte(i).map(isDigit) ?? false }

    /// A number of the rule language at `pos` (§3.2), possibly with a
    /// fraction, without the blanks after it: its digits, without `_`.
    mutating func number() throws(SchemaFailure) -> String {
        let start = pos
        guard isDigitAt(pos) else { throw expected("a number") }
        // At most 1000 characters, `_` and `.` counted, as a number literal of the core (§3.2).
        var end = start
        while isDigitAt(end) || byte(end) == ASCII.underscore || (byte(end) == ASCII.dot && isDigitAt(end + 1)) {
            end += 1
        }
        if end - start > 1000 {
            throw SchemaFailure(start, .numberTooLong, "a number of more than 1000 characters")
        }
        /// Where the digits that go on at `i` end, with single `_` between them.
        func digits(_ i: Int) -> Int {
            var i = i
            while isDigitAt(i) || (byte(i) == ASCII.underscore && isDigitAt(i + 1)) { i += 1 }
            return i
        }
        var i = start + 1
        if byte(start) != ASCII.zero { i = digits(i) }
        if byte(i) == ASCII.dot && isDigitAt(i + 1) { i = digits(i + 2) }
        if let c = byte(i), isLower(c | 0x20) {
            throw syntax(i, "a blank stands between a number and the word after it")
        }
        if isDigitAt(i) || byte(i) == ASCII.underscore {
            throw syntax(i, "a number is 0, or digits that don't start with 0, with single _ between digits")
        }
        if byte(i) == ASCII.dot && byte(i + 1) != ASCII.dot {
            throw syntax(i, "a '.' in a number stands between two digits")
        }
        pos = i
        return String(decoding: s[start..<i].filter { $0 != ASCII.underscore }, as: UTF8.self)
    }

    /// The digits of a count, without a leading zero.
    mutating func count() throws(SchemaFailure) -> String {
        let start = pos
        let digits = try number()
        if hasFraction(digits) { throw syntax(start, "a count has no fraction") }
        return digits
    }

    /// Whether a lowercase word (or `_`) starts at `pos`.
    func atLowerWord() -> Bool {
        guard let c = byte(pos) else { return false }
        return isLower(c) || c == ASCII.underscore
    }

    /// A name (§3.1) and the blanks after it.
    mutating func ruleName(_ what: String) throws(SchemaFailure) -> (String, Int) {
        let at = pos
        guard atLowerWord() else { throw expected(what) }
        let w = peekWord()
        guard canBeName(w) else {
            throw syntax(at, "\(quoteForMessage(w)) can't be a name: it is a word or a built-in character set")
        }
        pos += w.utf8.count
        try ws()
        return (w, at)
    }

    /// Reads the word `w`, which must be next.
    mutating func needWord(_ w: String) throws(SchemaFailure) {
        guard try keyword(w) else { throw expected("'\(w)'") }
    }

    // ── definitions ─────────────────────────────────────────────

    /// `fn name(a, …) = expression`
    mutating func fnDef(_ r: inout RuleFile) throws(SchemaFailure) -> FnDef {
        let at = pos
        try needWord("fn")
        let (name, _) = try ruleName("a function name")
        try need("(")
        var params: [(name: String, pos: Int)] = []
        if byte(pos) != ASCII.closeParen {
            repeat {
                let (p, ppos) = try ruleName("a parameter name")
                params.append((p, ppos))
            } while try symbol(",")
        }
        try need(")")
        try need("=")
        let body = try expression(&r, context: 0)
        return FnDef(name: name, params: params, body: body, pos: at)
    }

    /// `pattern name = pattern [where conditions]`
    mutating func patternDef(_ r: inout RuleFile) throws(SchemaFailure) -> PatternDef {
        let at = pos
        try needWord("pattern")
        let (name, _) = try ruleName("a pattern name")
        try need("=")
        let body = try pattern(&r)
        var conditions: [RuleCondition] = []
        if try keyword("where") {
            conditions = try conditionList(&r, endsAt: ["type", "fn", "pattern", "chars", "import"], atSign: true)
        }
        return PatternDef(name: name, body: body, conditions: conditions, pos: at)
    }

    /// `chars name = item | …`
    mutating func charsDef() throws(SchemaFailure) -> CharsDef {
        let at = pos
        try needWord("chars")
        let (name, _) = try ruleName("a character set name")
        try need("=")
        var items: [CharsDef.Item] = []
        repeat {
            let ipos = pos
            if byte(pos) == ASCII.quote {
                let a = try rawString()
                if hasPrefix("..", at: pos) && byte(pos + 2) == ASCII.quote {
                    pos += 2
                    items.append(.range(a, try rawString(), ipos))
                } else {
                    items.append(.char(a, ipos))
                }
                try ws()
            } else if atLowerWord(), canBePatternName(peekWord()) {
                let w = peekWord()
                pos += w.utf8.count
                try ws()
                items.append(.name(w, ipos))
            } else {
                throw expected("a character, a range \"a\"..\"f\" or a character set")
            }
        } while try symbol("|")
        return CharsDef(name: name, items: items, pos: at)
    }

    // ── rules ───────────────────────────────────────────────────

    /// `by "…" clause* example+`
    mutating func rule(_ r: inout RuleFile) throws(SchemaFailure) -> RuleText {
        let at = pos
        try needWord("by")
        guard byte(pos) == ASCII.quote else { throw expected(#"a string after by: by "RFC 3339, section 5.6""#) }
        let by = try ruleString()
        var clauses: [RuleClause] = []
        while peekWord() == "where" { clauses.append(try clause(&r)) }
        var examples: [RuleExample] = []
        while peekWord() == "ok" || peekWord() == "bad" { examples += try exampleList() }
        if examples.isEmpty {
            throw expected(clauses.isEmpty ? "'where' or an example (ok … or bad …)" : "an example: ok … or bad …")
        }
        return RuleText(by: by, clauses: clauses, examples: examples, pos: at)
    }

    mutating func clause(_ r: inout RuleFile) throws(SchemaFailure) -> RuleClause {
        let at = pos
        try needWord("where")
        if try keyword("tag") {
            try needWord("is")
            let p = try pattern(&r)
            let otherwise = try keyword("otherwise") ? try otherwiseText() : nil
            return .tag(pattern: p, otherwise: otherwise, pos: at)
        }
        let b = try binder(&r)
        try need(":")
        let conditions = try conditionList(&r, endsAt: ["where", "ok", "bad"], atSign: false)
        return .cases(binder: b, conditions: conditions, pos: at)
    }

    /// The string after `otherwise`.
    mutating func otherwiseText() throws(SchemaFailure) -> String {
        guard byte(pos) == ASCII.quote else { throw expected(#"a message after otherwise: otherwise "…""#) }
        return try ruleString()
    }

    /// Conditions separated by commas, with an optional comma after the
    /// last: after a comma, the list ends where one of `endsAt` follows (or
    /// `@` with `atSign`, or the end of the file for a named pattern).
    mutating func conditionList(
        _ r: inout RuleFile, endsAt: Set<String>, atSign: Bool
    ) throws(SchemaFailure) -> [RuleCondition] {
        var list = [try condition(&r)]
        while try symbol(",") {
            if endsAt.contains(peekWord()) { break }
            if atSign && (byte(pos) == UInt8(ascii: "@") || pos >= s.count) { break }
            list.append(try condition(&r))
        }
        return list
    }

    /// `name is pattern` or an expression, with an optional `otherwise "…"`.
    mutating func condition(_ r: inout RuleFile) throws(SchemaFailure) -> RuleCondition {
        let at = pos
        var form: RuleCondition.Form?
        if atLowerWord(), canBeName(peekWord()) {
            let w = peekWord()
            let save = pos
            pos += w.utf8.count
            try ws()
            if peekWord() == "is" {
                try needWord("is")
                form = .match(w, namePos: at, pattern: try pattern(&r))
            } else {
                pos = save
            }
        }
        let f: RuleCondition.Form
        if let form { f = form } else { f = .expr(try expression(&r, context: 0)) }
        let otherwise = try keyword("otherwise") ? try otherwiseText() : nil
        return RuleCondition(form: f, otherwise: otherwise, pos: at)
    }

    /// `ok VALUE, VALUE…` or `bad …`: each value one example, read by the data
    /// parser with the default limits (§3.3, §4.4).
    mutating func exampleList() throws(SchemaFailure) -> [RuleExample] {
        let ok = peekWord() == "ok"
        pos += ok ? 2 : 3
        try ws()
        var list = [try example(ok: ok)]
        while byte(pos) == UInt8(ascii: ",") {
            let comma = pos
            _ = try symbol(",")
            if pos >= s.count || atLowerWord() {
                throw syntax(comma, "a comma after an example's last value")
            }
            list.append(try example(ok: ok))
        }
        return list
    }

    /// One example's value at `pos`, and the blanks after it.
    mutating func example(ok: Bool) throws(SchemaFailure) -> RuleExample {
        let vpos = pos
        let (value, end) = try withDataParser(keep: exampleErrorCodes) { (p) throws(HausError) in try p.value().0 }
        pos = end
        try ws()
        return RuleExample(ok: ok, value: value, pos: vpos)
    }

    /// A binder `Tag` or `Tag(sub, …)`, read with a stack of the binders
    /// still open.
    mutating func binder(_ r: inout RuleFile) throws(SchemaFailure) -> Int32 {
        struct Open {
            let tag: String
            let pos: Int
            var subs: [BinderNode.Sub]
        }
        var open: [Open] = []
        while true {
            // A sub of the innermost open binder, or the outermost binder.
            let at = pos
            var item: BinderNode.Sub
            if let c = byte(pos), isUpper(c) {
                let tag = try upper("a tag: where Tag(…):")
                // The outermost binder is no level.
                if !open.isEmpty { try enterRule(at) }
                if byte(pos) == ASCII.openParen {
                    _ = try symbol("(")
                    open.append(Open(tag: tag.name, pos: at, subs: []))
                    continue
                }
                if !open.isEmpty { ruleDepth -= 1 }
                r.binders.append(BinderNode(tag: tag.name, subs: nil, pos: at))
                item = .binder(Int32(r.binders.count - 1))
            } else if open.isEmpty {
                throw expected("a tag: where Tag(…):")
            } else if peekWord() == "_" {
                pos += 1
                try ws()
                item = .skip(at)
            } else {
                let (name, npos) = try ruleName("_, a name or a binder")
                item = .name(name, npos)
            }
            // Close the binders the item ends.
            while true {
                guard !open.isEmpty else {
                    guard case .binder(let b) = item else { throw expected("a tag") }
                    return b
                }
                open[open.count - 1].subs.append(item)
                if try symbol(",") { break }
                try need(")")
                let o = open.removeLast()
                if !open.isEmpty { ruleDepth -= 1 }
                r.binders.append(BinderNode(tag: o.tag, subs: o.subs, pos: o.pos))
                item = .binder(Int32(r.binders.count - 1))
            }
        }
    }

    // ── patterns ────────────────────────────────────────────────

    /// Appends a pattern node.
    func addPattern(_ r: inout RuleFile, _ form: PatternNode.Form, _ at: Int) -> Int32 {
        let i = Int32(r.patterns.count)
        let start = PatternNode(form: form, pos: at, start: i).children.first.map { r.patterns[Int($0)].start } ?? i
        r.patterns.append(PatternNode(form: form, pos: at, start: start))
        return i
    }

    /// Whether the next token can start a part of a pattern (§3.3).
    func atPatternPart() -> Bool {
        guard let c = byte(pos) else { return false }
        if c == ASCII.quote || c == ASCII.openParen || c == ASCII.openBrace { return true }
        return atLowerWord() && canBePatternName(peekWord())
    }

    /// A pattern: alternatives of sequences of parts, read with a stack of
    /// the groups and captures still open.
    mutating func pattern(_ r: inout RuleFile) throws(SchemaFailure) -> Int32 {
        enum Kind {
            case top
            case group(Int)
            case capture(String, Int)
        }
        struct Frame {
            let kind: Kind
            var alts: [Int32] = []
            var seq: [Int32] = []
            var seqPos: Int
            let pos: Int
        }
        func close(_ f: Frame, _ p: SchemaParser, _ r: inout RuleFile) -> Int32 {
            let seq = f.seq.count == 1 ? f.seq[0] : p.addPattern(&r, .seq(f.seq), f.seqPos)
            let alts = f.alts + [seq]
            return alts.count == 1 ? alts[0] : p.addPattern(&r, .alt(alts), f.pos)
        }
        var frames = [Frame(kind: .top, seqPos: pos, pos: pos)]
        while true {
            // A part.
            var at = pos
            var node: Int32
            switch byte(pos) {
            case ASCII.quote?:
                let a = try rawString()
                if hasPrefix("..", at: pos) && byte(pos + 2) == ASCII.quote {
                    pos += 2
                    node = addPattern(&r, .range(a, try rawString()), at)
                } else {
                    node = addPattern(&r, .literal(a), at)
                }
            case ASCII.openParen?:
                try enterRule(at)
                pos += 1
                try ws()
                frames.append(Frame(kind: .group(at), seqPos: pos, pos: pos))
                continue
            case ASCII.openBrace?:
                try enterRule(at)
                pos += 1
                try ws()
                let (name, _) = try ruleName("a capture name: {name: pattern}")
                try need(":")
                frames.append(Frame(kind: .capture(name, at), seqPos: pos, pos: pos))
                continue
            default:
                guard atLowerWord(), canBePatternName(peekWord()) else { throw expected("a pattern") }
                let w = peekWord()
                pos += w.utf8.count
                node = addPattern(&r, .ref(w), at)
            }
            // The part is read: its suffix, then what follows it.
            while true {
                node = try suffix(&r, node, at)
                let end = pos
                try ws()
                frames[frames.count - 1].seq.append(node)
                if atPatternPart() {
                    guard pos > end else { throw syntax(pos, "a blank stands between two parts of a pattern") }
                    break
                }
                if byte(pos) == UInt8(ascii: "|") {
                    pos += 1
                    try ws()
                    let top = frames.count - 1
                    let parts = frames[top].seq
                    let seq = parts.count == 1 ? parts[0] : addPattern(&r, .seq(parts), frames[top].seqPos)
                    frames[top].alts.append(seq)
                    frames[top].seq = []
                    frames[top].seqPos = pos
                    break
                }
                let f = frames.removeLast()
                switch f.kind {
                case .top:
                    return close(f, self, &r)
                case .group(let gpos):
                    guard byte(pos) == ASCII.closeParen else { throw expected("')' or more of the pattern") }
                    pos += 1
                    ruleDepth -= 1
                    node = addPattern(&r, .group(close(f, self, &r)), gpos)
                    at = gpos
                case .capture(let name, let cpos):
                    var range: (Int32, Int32)?
                    if try keyword("in") {
                        let lo = try expression(&r, context: 5)
                        try need("..")
                        let hi = try expression(&r, context: 5)
                        range = (lo, hi)
                    }
                    guard byte(pos) == ASCII.closeBrace else { throw expected("'}' or more of the pattern") }
                    pos += 1
                    ruleDepth -= 1
                    node = addPattern(&r, .capture(name, close(f, self, &r), range: range), cpos)
                    at = cpos
                }
            }
        }
    }

    /// The suffix written directly after a part, if any: `?`, `*`, `*n`, `*n..m`, `*n..`.
    mutating func suffix(_ r: inout RuleFile, _ node: Int32, _ at: Int) throws(SchemaFailure) -> Int32 {
        if byte(pos) == UInt8(ascii: "?") {
            pos += 1
            return addPattern(&r, .opt(node), at)
        }
        guard byte(pos) == ASCII.star else { return node }
        pos += 1
        guard isDigitAt(pos) else { return addPattern(&r, .star(node), at) }
        let least = try count()
        let n = saturated(least)
        guard hasPrefix("..", at: pos) else { return addPattern(&r, .count(node, n, upper: n), at) }
        pos += 2
        guard isDigitAt(pos) else { return addPattern(&r, .count(node, n, upper: nil), at) }
        let most = try count()
        // Compared by their digits: a reversed count stays one when both ends are over ``satMax``.
        let isReversed = (most.utf8.count, most) < (least.utf8.count, least)
        return addPattern(&r, .count(node, n, upper: min(saturated(most), isReversed ? n - 1 : satMax)), at)
    }

    // ── expressions ─────────────────────────────────────────────

    /// Appends an expression node.
    func addExpr(_ r: inout RuleFile, _ form: ExprNode.Form, _ at: Int) -> Int32 {
        let i = Int32(r.exprs.count)
        let start = ExprNode(form: form, pos: at, start: i).children.first.map { r.exprs[Int($0)].start } ?? i
        r.exprs.append(ExprNode(form: form, pos: at, start: start))
        return i
    }

    /// The binary operator at `pos`, if one is (nil for `in`), and its length.
    func binaryOperator() -> (op: BinaryOp?, length: Int)? {
        if byte(pos + 1) == UInt8(ascii: "=") {
            switch byte(pos) {
            case UInt8(ascii: "=")?: return (.eq, 2)
            case UInt8(ascii: "!")?: return (.ne, 2)
            case UInt8(ascii: "<")?: return (.le, 2)
            case UInt8(ascii: ">")?: return (.ge, 2)
            default: break
            }
        }
        switch byte(pos) {
        case UInt8(ascii: "<")?: return (.lt, 1)
        case UInt8(ascii: ">")?: return (.gt, 1)
        case UInt8(ascii: "+")?: return (.add, 1)
        case UInt8(ascii: "-")?: return (.sub, 1)
        case UInt8(ascii: "*")?: return (.mul, 1)
        default: break
        }
        switch peekWord() {
        case "or": return (.or, 2)
        case "and": return (.and, 3)
        case "div": return (.div, 3)
        case "mod": return (.mod, 3)
        case "in": return (nil, 2)
        default: return nil
        }
    }

    /// A `literal` (§3.3): a number, possibly negative with no blank after
    /// the minus, or a string; and the blanks after it.
    mutating func literal() throws(SchemaFailure) -> RuleLiteral {
        if byte(pos) == ASCII.quote { return .text(try ruleString()) }
        var negative = false
        if byte(pos) == ASCII.minus {
            negative = true
            pos += 1
        }
        guard isDigitAt(pos) else {
            throw expected(negative ? "a number right after '-', with no blank" : "a number or a string")
        }
        let n = try number()
        try ws()
        return .number(negative: negative, n)
    }

    /// Adds the operator that is last among `frames`, applied to the last
    /// operands, as an operand.
    private mutating func applyOperator(_ r: inout RuleFile, _ frames: inout [ExprFrame], _ operands: inout [Int32]) {
        switch frames.removeLast() {
        case .neg(let at):
            ruleDepth -= 1
            operands.append(addExpr(&r, .neg(operands.removeLast()), at))
        case .not(let at):
            ruleDepth -= 1
            operands.append(addExpr(&r, .not(operands.removeLast()), at))
        case .binary(let op, let at):
            let b = operands.removeLast()
            let a = operands.removeLast()
            operands.append(addExpr(&r, .binary(op, a, b), at))
        default:
            break
        }
    }

    /// An expression (`context` 0) or a sum (`context` 5), read with a stack
    /// of operators and of the brackets still open (§3.3): precedence from
    /// loosest `if`, `or`, `and`, `not`, comparisons and `in` (not chained),
    /// `+ -`, `* div mod`, unary `-`; binary operators group to the left.
    mutating func expression(_ r: inout RuleFile, context: Int) throws(SchemaFailure) -> Int32 {
        var operands: [Int32] = []
        var frames: [ExprFrame] = []
        /// The level of the operand to read: 0 any expression, 2 a conjunction, 3 a negation, 5 a sum, …
        var level = context

        /// Whether the operand on top is an `in`, which nothing but `and`, `or` and a closer may follow.
        func topIsIn(_ r: RuleFile, _ operands: [Int32]) -> Bool {
            guard let t = operands.last else { return false }
            switch r.exprs[Int(t)].form {
            case .inRange, .inSet: return true
            default: return false
            }
        }

        while true {
            // ── an operand ──
            operand: while true {
                let at = pos
                guard let c = byte(pos) else { throw expected("an expression") }
                if isDigit(c) {
                    let n = try number()
                    try ws()
                    operands.append(addExpr(&r, .number(n), at))
                    break operand
                }
                if c == ASCII.quote {
                    operands.append(addExpr(&r, .text(try ruleString()), at))
                    break operand
                }
                if c == ASCII.openParen {
                    try enterRule(at)
                    pos += 1
                    try ws()
                    frames.append(.paren(at))
                    level = 0
                    continue operand
                }
                if c == ASCII.minus {
                    pos += 1
                    try ws()
                    if isDigitAt(pos) {  // a negative literal is no level
                        let literal = addExpr(&r, .number(try number()), at)
                        try ws()
                        operands.append(addExpr(&r, .neg(literal), at))
                        break operand
                    }
                    try enterRule(at)
                    frames.append(.neg(at))
                    level = 7
                    continue operand
                }
                guard atLowerWord() else { throw expected("an expression") }
                let w = peekWord()
                switch w {
                case "if":
                    guard level == 0 else { throw syntax(at, "an if inside an operand is written in parentheses") }
                    try enterRule(at)
                    pos += 2
                    try ws()
                    frames.append(.ifCond(at))
                    level = 0
                    continue operand
                case "not":
                    guard level <= 3 else { throw syntax(at, "a not inside an operand is written in parentheses") }
                    try enterRule(at)
                    pos += 3
                    try ws()
                    frames.append(.not(at))
                    level = 3
                    continue operand
                case "len", "has":
                    pos += w.utf8.count
                    try ws()
                    guard byte(pos) == ASCII.openParen else {
                        throw syntax(at, "\(w) stands only as a call: \(w)(x)")
                    }
                default:
                    guard canBeName(w) else {
                        throw syntax(
                            at,
                            "\(quoteForMessage(w)) can't stand in an expression: it is a word or a built-in character set"
                        )
                    }
                    pos += w.utf8.count
                    try ws()
                }
                if byte(pos) == ASCII.openParen {
                    try enterRule(pos)
                    pos += 1
                    try ws()
                    if byte(pos) == ASCII.closeParen {
                        ruleDepth -= 1
                        pos += 1
                        try ws()
                        operands.append(addExpr(&r, .call(w, []), at))
                        break operand
                    }
                    frames.append(.call(w, at, args: 0))
                    level = 0
                    continue operand
                }
                if hasPrefix("??", at: pos) {
                    pos += 2
                    try ws()
                    operands.append(addExpr(&r, .coalesce(w, try literal()), at))
                    break operand
                }
                operands.append(addExpr(&r, .name(w), at))
                break operand
            }
            // ── after an operand ──
            after: while true {
                let at = pos
                if let (op, length) = binaryOperator() {
                    let opLevel = op?.level ?? 4
                    let comparison = op?.isComparison ?? true
                    // Apply the operators that bind at least as tightly (comparisons: more tightly).
                    while let top = frames.last, let l = top.level, comparison ? l > 4 : l >= opLevel {
                        applyOperator(&r, &frames, &operands)
                    }
                    let holds = frames.last.map(\.holds) ?? context
                    if opLevel < holds {
                        if case .inHigh? = frames.last {
                            closeIn(&r, &frames, &operands)
                            continue after
                        }
                        guard let top = frames.last else { return operands[0] }
                        throw expected(top.closer)
                    }
                    if opLevel >= 4 && topIsIn(r, operands) {
                        throw syntax(at, "nothing but and, or or the end may follow an in: write it in parentheses")
                    }
                    if comparison, case .binary(let prev, _)? = frames.last, prev.isComparison {
                        throw syntax(at, "comparisons are not chained: a < b < c is written a < b and b < c")
                    }
                    pos += length
                    try ws()
                    guard let op else {
                        if byte(pos) == ASCII.openBrace {
                            pos += 1
                            try ws()
                            var set: [RuleLiteral] = []
                            repeat { set.append(try literal()) } while try symbol(",")
                            try need("}")
                            let a = operands.removeLast()
                            operands.append(addExpr(&r, .inSet(a, set), r.exprs[Int(a)].pos))
                            continue after
                        }
                        frames.append(.inLow(at))
                        level = 5
                        break after
                    }
                    frames.append(.binary(op, at))
                    switch op {
                    case .or: level = 2
                    case .and: level = 3
                    case .add, .sub: level = 6
                    case .mul, .div, .mod: level = 7
                    default: level = 5
                    }
                    break after
                }
                // A closer, or the end of the expression.
                while let top = frames.last, top.level != nil { applyOperator(&r, &frames, &operands) }
                guard let top = frames.last else {
                    return operands[0]
                }
                switch top {
                case .inHigh:
                    closeIn(&r, &frames, &operands)
                    continue after
                case .ifElse(let ipos):
                    ruleDepth -= 1
                    frames.removeLast()
                    let b = operands.removeLast()
                    let a = operands.removeLast()
                    let c = operands.removeLast()
                    operands.append(addExpr(&r, .ifThen(c, a, b), ipos))
                    continue after
                case .paren(let ppos):
                    guard byte(pos) == ASCII.closeParen else { throw expected("')'") }
                    ruleDepth -= 1
                    pos += 1
                    try ws()
                    frames.removeLast()
                    let a = operands.removeLast()
                    operands.append(addExpr(&r, .paren(a), ppos))
                    continue after
                case .call(let name, let cpos, let n):
                    if try symbol(",") {
                        frames[frames.count - 1] = .call(name, cpos, args: n + 1)
                        level = 0
                        break after
                    }
                    guard byte(pos) == ASCII.closeParen else { throw expected("',' or ')'") }
                    ruleDepth -= 1
                    pos += 1
                    try ws()
                    frames.removeLast()
                    let args = Array(operands.suffix(n + 1))
                    operands.removeLast(n + 1)
                    operands.append(addExpr(&r, .call(name, args), cpos))
                    continue after
                case .ifCond(let ipos):
                    guard try keyword("then") else { throw expected("'then'") }
                    frames[frames.count - 1] = .ifThen(ipos)
                    level = 0
                    break after
                case .ifThen(let ipos):
                    guard try keyword("else") else { throw expected("'else'") }
                    frames[frames.count - 1] = .ifElse(ipos)
                    level = 0
                    break after
                case .inLow(let ipos):
                    guard hasPrefix("..", at: pos) else { throw expected("'..'") }
                    pos += 2
                    try ws()
                    frames[frames.count - 1] = .inHigh(ipos)
                    level = 5
                    break after
                default:
                    throw expected("more of the expression")
                }
            }
        }

        func closeIn(_ r: inout RuleFile, _ frames: inout [ExprFrame], _ operands: inout [Int32]) {
            frames.removeLast()
            let hi = operands.removeLast()
            let lo = operands.removeLast()
            let a = operands.removeLast()
            operands.append(addExpr(&r, .inRange(a, lo, hi), r.exprs[Int(a)].pos))
        }
    }
}
