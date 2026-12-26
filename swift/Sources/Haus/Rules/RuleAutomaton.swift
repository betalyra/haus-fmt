// Patterns (spec/rules.md §5): what they cost, counted without expanding
// them (§7.3); their expansion (§5.5), in which a named pattern is a copy of
// what it expanded to where it was defined; their position automaton; and the
// check that no text has two readings, on rows of bits (§9.6).
//
// Every pass goes through the nodes of a pattern in a loop, parents before
// or after their children, never by recursion.

// ── character sets ──────────────────────────────────────────────

/// A range of code points, both ends included.
struct CharRange: Hashable, Sendable {
    var low: UInt32
    var high: UInt32
}

/// A set of code points: sorted, disjoint, non-adjacent ranges.
struct CharSet: Sendable {
    let ranges: [CharRange]

    /// The set of what the ranges hold together.
    init(_ ranges: [CharRange]) {
        var out: [CharRange] = []
        for r in ranges.sorted(by: { $0.low < $1.low }) {
            if let last = out.last, r.low <= last.high + 1 {
                out[out.count - 1].high = max(last.high, r.high)
            } else {
                out.append(r)
            }
        }
        self.ranges = out
    }

    init(_ ends: (Unicode.Scalar, Unicode.Scalar)...) {
        self.init(ends.map { CharRange(low: $0.0.value, high: $0.1.value) })
    }

    /// Whether all of it is in `other`, which has few ranges.
    func isWithin(_ other: CharSet) -> Bool {
        ranges.allSatisfy { r in other.ranges.contains { $0.low <= r.low && r.high <= $0.high } }
    }

    static let digit = CharSet(("0", "9"))
    static let upper = CharSet(("A", "Z"))
    /// The characters of a tag.
    static let word = CharSet(("0", "9"), ("A", "Z"), ("_", "_"), ("a", "z"))

    /// The built-in character sets (§5.1).
    static let builtin: [(name: String, set: CharSet)] = [
        ("digit", digit), ("upper", upper), ("lower", CharSet(("a", "z"))),
        ("alpha", CharSet(("A", "Z"), ("a", "z"))), ("alnum", CharSet(("0", "9"), ("A", "Z"), ("a", "z"))),
    ]
}

// ── what a pattern costs ────────────────────────────────────────

/// The number of characters of a pattern's longest text, or of the length
/// first of an `is` (§9.2); nil if it has none.
typealias TextBound = Int?

/// What is known of a pattern without expanding it.
struct PatternSum {
    // N, P and R (§7.3).
    var nodes = 1
    var positions = 0
    var runs = 0
    /// The operations of its captures, their ranges, and its uses of named
    /// patterns with conditions (§7.4), without the conditions'.
    var operations = 0
    /// The entries of the ranges and conditions of the named patterns it uses (§7.2).
    var entries = 0
    var longest: TextBound = 0
    var bound: TextBound = 0
    /// Whether it has a capture, or uses a named pattern with captures or conditions.
    var isTagged = false
    /// Whether it reads digits only, as written.
    var isDigits = true
    /// Whether it accepts the empty text.
    var isEmpty = true

    /// What a use adds to the load cost as it is: P × (P + R).
    var pairs: Int { satMul(positions, satAdd(positions, runs)) }

    /// One character of a set of so many runs.
    static func character(runs: Int, isDigits: Bool) -> PatternSum {
        PatternSum(positions: 1, runs: runs, longest: 1, bound: 1, isDigits: isDigits, isEmpty: false)
    }

    /// Adds the counts of a part.
    fileprivate mutating func add(_ part: PatternSum) {
        nodes = satAdd(nodes, part.nodes)
        positions = satAdd(positions, part.positions)
        runs = satAdd(runs, part.runs)
        operations = satAdd(operations, part.operations)
        entries = satAdd(entries, part.entries)
        isTagged = isTagged || part.isTagged
        isDigits = isDigits && part.isDigits
    }
}

/// The length of a text of two parts, if both have one.
private func both(_ a: TextBound, _ b: TextBound, _ with: (Int, Int) -> Int) -> TextBound {
    guard let a, let b else { return nil }
    return with(a, b)
}

/// The smaller of two bounds, nil being no bound.
func smallerBound(_ a: TextBound, _ b: TextBound) -> TextBound {
    guard let a, let b else { return a ?? b }
    return min(a, b)
}

/// A capture of a pattern (§5.4).
struct CaptureInfo {
    let name: String
    let pos: Int
    let mayBeAbsent: Bool
    /// The ends of the range of an integer capture, as written.
    var ends: [FlatExpr] = []
    /// And worked out.
    var range = RuleInterval(low: 0, high: 0)

    var isInteger: Bool { !ends.isEmpty }
}

/// What the scope step collects of a pattern as written.
struct PatternCaptures {
    /// Its own captures.
    var list: [CaptureInfo] = []
    /// Their places by their nodes.
    fileprivate var places: [Int32: Int] = [:]
    /// The first integer capture of too many digits, an error of the step
    /// after (§8.2).
    fileprivate(set) var tooLarge: SchemaFailure?
}

/// The most digits of an integer capture (§5.4).
private let maxCaptureDigits = 18

extension RuleChecker {
    /// Checks the scope and kinds of the pattern `root` (§8.2) and sums it
    /// up. `taken` are the names bound in the clause so far, to which its
    /// captures are added.
    func sum(_ root: Int32, taken: inout Set<String>) throws(SchemaFailure) -> (PatternSum, PatternCaptures) {
        let nodes = file.rules.patterns
        let start = Int(nodes[Int(root)].start)
        let count = Int(root) - start + 1
        try step(count, at: nodes[Int(root)].pos)
        // Whether each stands in a repetition, or in an option or alternative.
        var isRepeated = [Bool](repeating: false, count: count)
        var isOptional = isRepeated
        for i in (start...Int(root)).reversed() {
            let (repeats, option) =
                switch nodes[i].form {
                case .star, .count: (true, false)
                case .opt, .alt: (false, true)
                default: (false, false)
                }
            for k in nodes[i].children {
                isRepeated[Int(k) - start] = isRepeated[i - start] || repeats
                isOptional[Int(k) - start] = isOptional[i - start] || option
            }
        }
        var captures = PatternCaptures()
        var sums: [PatternSum] = []
        sums.reserveCapacity(count)
        for i in start...Int(root) {
            let node = nodes[i]
            func of(_ k: Int32) -> PatternSum { sums[Int(k) - start] }
            var s = PatternSum()
            switch node.form {
            case .literal(let text):
                let n = codePoints(in: text.utf8)
                (s.nodes, s.positions, s.runs, s.longest, s.bound) = (1 + n, n, n, n, n)
                (s.isDigits, s.isEmpty) = (text.utf8.allSatisfy(isDigit), n == 0)
            case .range(let a, let b):
                s = .character(runs: 1, isDigits: try charRange(a, b, node.pos).high <= 0x39)
            case .ref(let name):
                s = try use(of: name, isRepeated: isRepeated[i - start], node.pos)
            case .seq(let parts):
                for p in parts.map(of) {
                    s.add(p)
                    s.isEmpty = s.isEmpty && p.isEmpty
                    s.longest = both(s.longest, p.longest, satAdd)
                    s.bound = both(s.bound, p.bound, satAdd)
                }
            case .alt(let parts):
                s.isEmpty = false
                for p in parts.map(of) {
                    s.add(p)
                    s.isEmpty = s.isEmpty || p.isEmpty
                    s.longest = both(s.longest, p.longest, max)
                    s.bound = both(s.bound, p.bound, max)
                }
            case .group(let k):
                s = of(k)
            case .opt(let k):
                s = of(k)
                s.nodes = satAdd(s.nodes, 1)
                s.isEmpty = true
            case .star(let k):
                s = of(k)
                s.nodes = satAdd(s.nodes, 1)
                s.isEmpty = true
                s.longest = s.longest == 0 ? 0 : nil
                s.bound = s.longest
            case .count(let k, let least, let most):
                s = try repeated(of(k), least, most, node.pos)
            case .capture(let name, let k, let range):
                guard !isRepeated[i - start] else {
                    throw invalid(node.pos, "a capture can't stand in a repetition")
                }
                guard taken.insert(name).inserted else {
                    throw invalid(node.pos, "\(quoteForMessage(name)) is bound twice")
                }
                var capture = CaptureInfo(name: name, pos: node.pos, mayBeAbsent: isOptional[i - start])
                s = of(k)
                if let (low, high) = range {
                    try checkInteger(s, node.pos, &captures)
                    capture.ends = [try rangeEnd(low), try rangeEnd(high)]
                    s.operations = satAdd(s.operations, 1)
                }
                s.operations = satAdd(s.operations, 1)
                s.nodes = satAdd(s.nodes, 1)
                s.isTagged = true
                captures.places[Int32(i)] = captures.list.count
                captures.list.append(capture)
            }
            sums.append(s)
        }
        return (sums[count - 1], captures)
    }

    /// The sum of a name in a pattern: a character set or a named pattern.
    private func use(of name: String, isRepeated: Bool, _ pos: Int) throws(SchemaFailure) -> PatternSum {
        if let set = charSetOf[name].map({ charSets[Int($0)] }) {
            return .character(runs: set.ranges.count, isDigits: set.isWithin(.digit))
        }
        guard let p = patternOf[name] else {
            throw invalid(pos, "\(quoteForMessage(name)) is not a character set or pattern defined before")
        }
        let s = patterns[Int(p)].sum
        if isRepeated && s.isTagged {
            throw invalid(
                pos,
                "the pattern \(quoteForMessage(name)) has captures or conditions, so it can't stand in a repetition")
        }
        return s
    }

    /// The sum of `p*least..most`, or `p*least..` without `most`.
    private func repeated(_ p: PatternSum, _ least: Int, _ most: Int?, _ pos: Int) throws(SchemaFailure) -> PatternSum {
        var s = p
        let copies: Int
        if let most {  // so many copies, the last most − least in options; p*0 counts like p*1
            guard most >= least else { throw invalid(pos, "a count's last end is below its first") }
            copies = max(most, 1)
            s.nodes = satAdd(satAdd(1, satMul(copies, p.nodes)), most - least)
            s.longest = most == 0 ? 0 : p.longest.map { satMul(most, $0) }
            s.bound = most == 0 ? 0 : p.bound.map { satMul(most, $0) }
        } else {  // least copies, then a star of one more
            copies = satAdd(least, 1)
            s.nodes = satAdd(satAdd(1, satMul(least, p.nodes)), satAdd(1, p.nodes))
            s.longest = p.longest == 0 ? 0 : nil
            s.bound = s.longest
        }
        s.positions = satMul(copies, p.positions)
        s.runs = satMul(copies, p.runs)
        s.isEmpty = p.isEmpty || least == 0
        return s
    }

    /// Checks what an integer capture reads (§5.4).
    private func checkInteger(_ s: PatternSum, _ pos: Int, _ captures: inout PatternCaptures) throws(SchemaFailure) {
        guard s.isDigits && !s.isEmpty else {
            throw invalid(pos, "an integer capture reads digits only, and not the empty text")
        }
        if s.longest ?? .max > maxCaptureDigits && captures.tooLarge == nil {
            captures.tooLarge = tooLarge(pos, "an integer capture of more than \(maxCaptureDigits) digits")
        }
    }

    private func rangeEnd(_ root: Int32) throws(SchemaFailure) -> FlatExpr {
        var scope = RuleScope()
        let e = try flatten(root, &scope)
        guard try kind(of: e) == .integer else {
            throw invalid(file.rules.exprs[Int(root)].pos, "a capture's range is constant integer expressions")
        }
        return e
    }
}

// ── the expansion ───────────────────────────────────────────────

/// The most tags (captures, and uses of named patterns with conditions) that
/// are told apart: each is an operation of the clause that uses the pattern.
let maxTags = maxCaseOperations

/// A set of tags, a bit for each number: two words, for up to 128 of them.
struct TagSet: Hashable, Sendable {
    private var low: UInt64 = 0
    private var high: UInt64 = 0

    init() {}

    /// The set of one tag; empty for one past ``maxTags``, which no clause
    /// can have.
    init(_ tag: Int) {
        guard tag < maxTags else { return }
        if tag < 64 { low = 1 << UInt64(tag) } else { high = 1 << UInt64(tag - 64) }
    }

    static func |= (a: inout TagSet, b: TagSet) { (a.low, a.high) = (a.low | b.low, a.high | b.high) }

    static func | (a: TagSet, b: TagSet) -> TagSet {
        var a = a
        a |= b
        return a
    }

    static func & (a: TagSet, b: TagSet) -> TagSet {
        var a = a
        (a.low, a.high) = (a.low & b.low, a.high & b.high)
        return a
    }

    /// The tags with n added to their numbers. (Swift's shifts give 0 for
    /// 64 and more, and go the other way for a negative n.)
    func shifted(_ n: Int) -> TagSet {
        var moved = TagSet()
        moved.low = low << n
        moved.high = high << n | low >> (64 - n)
        return moved
    }

    @inline(__always)
    func forEach(_ body: (Int) -> Void) {
        forEachBit(low, body)
        forEachBit(high) { body(64 + $0) }
    }
}

/// The tags opened and closed at one place of a text.
struct TagEvents: Hashable, Sendable {
    var open = TagSet()
    var closed = TagSet()

    static func | (a: TagEvents, b: TagEvents) -> TagEvents {
        TagEvents(open: a.open | b.open, closed: a.closed | b.closed)
    }

    /// The events of the tags with n added to their numbers.
    fileprivate func shifted(_ n: Int) -> TagEvents { TagEvents(open: open.shifted(n), closed: closed.shifted(n)) }
}

/// A capture, or a use of a named pattern with conditions. Their numbers go
/// innermost first and left to right, as they are checked (§9.2).
struct PatternTag {
    enum Kind {
        /// A capture, by its place among those of its pattern, and its range
        /// if it is an integer.
        case capture(Int, RuleInterval?)
        /// The named pattern.
        case use(Int32)
    }

    enum Owner {
        /// Of the pattern itself.
        case own
        /// Of the use with this tag.
        case use(Int)
        /// Nothing sees it.
        case none
    }

    let kind: Kind
    var owner: Owner
}

/// A pattern's expansion (§5.5): its parts, each after those inside it.
struct Expansion {
    struct Part {
        enum Kind {
            /// Reads a character of the position a.
            case position
            /// Reads nothing: the empty text, with tags.
            case nothing
            /// a, then b
            case seq
            /// a or b
            case alt
            /// a?
            case opt
            /// a*
            case star
            /// The tag b around a.
            case tag
        }

        var kind: Kind
        var a: Int32 = -1
        var b: Int32 = -1
        /// Whether it accepts the empty text, whether it crosses tags then,
        /// and which.
        var isEmpty = false
        var isTagged = false
        var events = TagEvents()

        /// Gives it the empty readings of its two parts together.
        fileprivate mutating func read(_ x: EmptyReading, _ y: EmptyReading) {
            (isEmpty, isTagged, events) = (true, x.isTagged || y.isTagged, x.events | y.events)
        }
    }

    fileprivate typealias EmptyReading = (isEmpty: Bool, isTagged: Bool, events: TagEvents)

    /// The empty text without tags is no part: -1.
    static let nothing: Int32 = -1

    private(set) var parts: [Part] = []
    fileprivate(set) var root = nothing
    /// By position: its character set.
    private(set) var sets: [Int32] = []
    /// The first ``maxTags``.
    private(set) var tags: [PatternTag] = []
    /// How many tags there are; past ``maxTags``, only their number counts.
    private var tagCount = 0
    /// Whether two readings are found: a part with two different empty
    /// readings (§9.6, "At most one empty reading per node").
    private(set) var isAmbiguous = false

    private mutating func add(_ p: Part) -> Int32 {
        parts.append(p)
        return Int32(parts.count - 1)
    }

    /// The empty reading of a part, if it has one.
    private func emptyReading(_ p: Int32) -> EmptyReading {
        guard p >= 0 else { return (true, false, TagEvents()) }
        let part = parts[Int(p)]
        return (part.isEmpty, part.isTagged, part.events)
    }

    private func readsNothing(_ p: Int32) -> Bool { p < 0 || parts[Int(p)].kind == .nothing }

    fileprivate mutating func position(_ set: Int32) -> Int32 {
        sets.append(set)
        return add(Part(kind: .position, a: Int32(sets.count - 1)))
    }

    fileprivate mutating func seq(_ a: Int32, _ b: Int32) -> Int32 {
        if a < 0 { return b }
        if b < 0 { return a }
        let (x, y) = (emptyReading(a), emptyReading(b))
        var p = Part(kind: readsNothing(a) && readsNothing(b) ? .nothing : .seq, a: a, b: b)
        if x.isEmpty && y.isEmpty { p.read(x, y) }
        return add(p)
    }

    /// The parts of an alternative cross different tags, so two empty
    /// readings are one only when neither crosses any.
    fileprivate mutating func alt(_ a: Int32, _ b: Int32) -> Int32 {
        let (x, y) = (emptyReading(a), emptyReading(b))
        if x.isEmpty && y.isEmpty && (x.isTagged || y.isTagged) { isAmbiguous = true }
        if a < 0 { return opt(b) }
        if b < 0 { return opt(a) }
        var p = Part(kind: readsNothing(a) && readsNothing(b) ? .nothing : .alt, a: a, b: b)
        if x.isEmpty || y.isEmpty { p.read(x, y) }
        return add(p)
    }

    fileprivate mutating func opt(_ a: Int32) -> Int32 {
        let x = emptyReading(a)
        if x.isEmpty && x.isTagged { isAmbiguous = true }
        return x.isEmpty ? a : add(Part(kind: .opt, a: a, isEmpty: true))
    }

    fileprivate mutating func star(_ a: Int32) -> Int32 {
        if a < 0 || parts[Int(a)].kind == .star { return a }
        let x = emptyReading(a)
        if x.isEmpty && x.isTagged { isAmbiguous = true }
        return add(Part(kind: .star, a: a, isEmpty: true))
    }

    /// Puts a new tag around a.
    fileprivate mutating func tag(_ t: PatternTag, _ a: Int32) -> Int32 {
        let n = tagCount
        tagCount += 1
        if n < maxTags { tags.append(t) }
        let own = TagEvents(open: TagSet(n), closed: TagSet(n))
        let x = emptyReading(a)
        return add(
            Part(
                kind: readsNothing(a) ? .nothing : .tag, a: a, b: Int32(n), isEmpty: x.isEmpty, isTagged: x.isEmpty,
                events: x.isEmpty ? x.events | own : TagEvents()))
    }

    /// Adds a copy of parts that start at `base`, their positions and tags
    /// moved on, and gives the copy of `root`.
    private mutating func copy(
        _ copied: [Part], _ root: Int32, base: Int, positions: Int, tags: Int
    ) -> Int32 {
        let delta = Int32(parts.count - base)
        for var p in copied {
            switch p.kind {
            case .position: p.a += Int32(positions)
            case .tag:
                p.a += delta
                p.b += Int32(tags)
            case .nothing: break
            case .seq, .alt:
                p.a += delta
                p.b += delta
            case .opt, .star: p.a += delta
            }
            if tags > 0 { p.events = p.events.shifted(tags) }
            parts.append(p)
        }
        return root + delta
    }

    /// Where the parts and positions of an expression start.
    fileprivate struct Mark {
        let parts: Int
        let positions: Int
    }

    fileprivate var mark: Mark { Mark(parts: parts.count, positions: sets.count) }

    /// Takes away the parts and positions made since, which have no tags.
    fileprivate mutating func remove(from: Mark) {
        parts.removeSubrange(from.parts...)
        sets.removeSubrange(from.positions...)
    }

    /// `p*least..most` or `p*least..`: the first copy is `one`, whose parts
    /// start at `from`, and the others are copied from it. There are no tags
    /// in it.
    fileprivate mutating func repeated(_ one: Int32, from: Mark, _ least: Int, _ most: Int?) -> Int32 {
        guard one >= 0 else { return Self.nothing }  // whatever the count
        let copies = most ?? least + 1
        // Arrays of their own: with slices, the first append would copy all parts so far.
        let (part, set) = (Array(parts[from.parts...]), Array(sets[from.positions...]))
        var all = [one]
        all.reserveCapacity(copies)
        while all.count < copies {
            let moved = sets.count - from.positions
            sets += set
            all.append(copy(part, one, base: from.parts, positions: moved, tags: 0))
        }
        var out = Self.nothing
        for k in all[..<least] { out = seq(out, k) }
        let rest = all[least...]
        guard let last = rest.last else { return out }
        if most == nil { return seq(out, star(last)) }
        var tail = opt(last)
        for k in rest.dropLast().reversed() { tail = opt(seq(k, tail)) }
        return seq(out, tail)
    }

    /// A use of the named pattern `n`, whose expansion is `of`: a copy of it,
    /// inside a tag if it has conditions. Its captures are its own.
    fileprivate mutating func use(_ of: Expansion, _ n: Int32, hasConditions: Bool) -> Int32 {
        let base = tagCount
        var root = Self.nothing
        if of.root >= 0 {
            let moved = sets.count
            sets += of.sets
            root = copy(of.parts, of.root, base: 0, positions: moved, tags: min(base, maxTags))
        }
        tagCount += of.tagCount
        for var t in of.tags.prefix(maxTags - tags.count) {
            switch t.owner {
            case .own: t.owner = hasConditions ? .use(tagCount) : .none  // the tag made below
            case .use(let k): t.owner = .use(base + k)
            case .none: break
            }
            tags.append(t)
        }
        return hasConditions ? tag(PatternTag(kind: .use(n), owner: .none), root) : root
    }
}

extension RuleChecker {
    /// Expands the pattern `root`, whose cost is paid.
    func expand(_ root: Int32, _ captures: PatternCaptures) throws(SchemaFailure) -> Expansion {
        let nodes = file.rules.patterns
        let start = Int(nodes[Int(root)].start)
        var x = Expansion()
        var marks: [Expansion.Mark] = []
        var made: [Int32] = []
        for i in start...Int(root) {
            marks.append(x.mark)
            func of(_ k: Int32) -> Int32 { made[Int(k) - start] }
            func markOf(_ k: Int32) -> Expansion.Mark { marks[Int(nodes[Int(k)].start) - start] }
            let part: Int32
            switch nodes[i].form {
            case .literal(let text):
                try step(text.utf8.count, at: nodes[i].pos)
                part = text.unicodeScalars.reduce(Expansion.nothing) { out, c in
                    x.seq(out, x.position(charSet(of: CharRange(low: c.value, high: c.value))))
                }
            case .range(let a, let b):
                let (low, high) = (a.unicodeScalars.first?.value ?? 0, b.unicodeScalars.first?.value ?? 0)
                part = x.position(charSet(of: CharRange(low: low, high: high)))
            case .ref(let name):
                if let set = charSetOf[name] {
                    part = x.position(set)
                } else if let n = patternOf[name] {
                    let p = patterns[Int(n)]
                    try step(p.expansion.parts.count, at: nodes[i].pos)
                    part = x.use(p.expansion, n, hasConditions: !p.conditions.isEmpty)
                } else {
                    part = Expansion.nothing  // the scope step found it
                }
            case .seq(let parts):
                try step(parts.count, at: nodes[i].pos)
                part = parts.reduce(Expansion.nothing) { x.seq($0, of($1)) }
            case .alt(let parts):
                try step(parts.count, at: nodes[i].pos)
                part = parts.dropFirst().reduce(of(parts[0])) { x.alt($0, of($1)) }
            case .group(let k): part = of(k)
            case .opt(let k): part = x.opt(of(k))
            case .star(let k): part = x.star(of(k))
            case .count(let k, _, 0?):  // the empty text, whatever p is
                x.remove(from: markOf(k))
                part = Expansion.nothing
            case .count(let k, let least, let most):
                let copied = x.mark.parts - markOf(k).parts
                if copied > 0 { try step((most ?? least + 1) * (1 + copied), at: nodes[i].pos) }
                part = x.repeated(of(k), from: markOf(k), least, most)
            case .capture(_, let k, _):
                let place = captures.places[Int32(i)] ?? 0
                let capture = captures.list[place]
                part = x.tag(
                    PatternTag(kind: .capture(place, capture.isInteger ? capture.range : nil), owner: .own), of(k))
            }
            made.append(part)
        }
        x.root = made[made.count - 1]
        return x
    }

    /// The set of one range, one for each.
    private func charSet(of range: CharRange) -> Int32 {
        if let s = rangeSets[range] { return s }
        let s = Int32(charSets.count)
        charSets.append(CharSet([range]))
        rangeSets[range] = s
        return s
    }

    /// The automaton of an expansion and its width (§7.5), if no text has two readings.
    func automaton(_ x: Expansion, _ pos: Int) throws(SchemaFailure) -> (PositionAutomaton, width: Int) {
        if !x.isAmbiguous {
            let a = PositionAutomaton(x, charSets, cost)
            let width = a.width(cost)
            if cost.isOver { throw SchemaFailure(pos, .stepBudget, tooManySteps) }
            if let width { return (a, width) }
        }
        throw invalid(pos, "an ambiguous pattern: some text has two readings")
    }
}

// ── rows ────────────────────────────────────────────────────────

/// Rows of bits over the states of an automaton, 64 to a word.
struct BitRows: Sendable {
    let words: Int
    private(set) var bits: [UInt64]

    init(rows: Int, columns: Int) {
        words = (columns + 63) / 64
        bits = Array(repeating: 0, count: rows * words)
    }

    var count: Int { bits.count / words }

    func contains(_ row: Int, _ column: Int32) -> Bool {
        bits[row * words + Int(column >> 6)] & (1 << UInt64(column & 63)) != 0
    }

    mutating func insert(_ row: Int, _ column: Int32) {
        bits[row * words + Int(column >> 6)] |= 1 << UInt64(column & 63)
    }

    /// Adds the bits of a row of `other`.
    mutating func formUnion(_ row: Int, _ other: BitRows, _ from: Int) {
        for w in 0..<words { bits[row * words + w] |= other.bits[from * words + w] }
    }

    fileprivate mutating func set(_ row: Int, _ value: Row) {
        for (w, word) in value.enumerated() { bits[row * words + w] = word }
    }

    subscript(_ row: Int) -> ArraySlice<UInt64> { bits[(row * words)..<((row + 1) * words)] }

    /// For each row, the words between the first and the last that aren't zero.
    fileprivate func spans() -> [Range<Int>] {
        (0..<count).map { row in
            let r = self[row]
            guard let first = r.firstIndex(where: { $0 != 0 }), let last = r.lastIndex(where: { $0 != 0 }) else {
                return 0..<0
            }
            return (first - r.startIndex)..<(last - r.startIndex + 1)
        }
    }
}

/// A row on its own, shared by the parts it is the same for; empty for one
/// without bits.
private typealias Row = [UInt64]

private func | (a: Row, b: Row) -> Row {
    if a.isEmpty { return b }
    if b.isEmpty { return a }
    return zip(a, b).map { $0 | $1 }
}

/// Calls `body` with the places of the bits of a word.
@inline(__always)
func forEachBit(_ word: UInt64, _ body: (Int) -> Void) {
    var word = word
    while word != 0 {
        body(word.trailingZeroBitCount)
        word &= word - 1
    }
}

// ── the automaton ───────────────────────────────────────────────

/// A pattern's position automaton (§5.5). State 0 is the start; state i + 1
/// the position i, which reads one character of its set.
struct PositionAutomaton {
    /// How many states there are.
    let states: Int
    /// By state: the states after it.
    private(set) var targets: BitRows
    /// One row: the states that may end the text.
    private(set) var final: BitRows
    /// The code points are cut into classes at the ends of the sets' runs:
    /// where each starts, from 0.
    let bounds: [UInt32]
    /// By class: the states that read it.
    let reads: BitRows
    /// By state, from 1 on: its set, among the distinct ones.
    private let setOf: [Int]
    /// The distinct sets.
    private let sets: [CharSet]

    /// Its row operations are steps of `cost`; once there are too many, it is
    /// left unfinished.
    init(_ x: Expansion, _ charSets: [CharSet], _ cost: LoadCost) {
        states = x.sets.count + 1
        var numbers: [Int32: Int] = [:]
        var distinct: [CharSet] = []
        setOf = x.sets.map { s in
            if let n = numbers[s] { return n }
            numbers[s] = distinct.count
            distinct.append(charSets[Int(s)])
            return distinct.count - 1
        }
        sets = distinct
        var bounds: [UInt32] = [0]
        for s in distinct { for r in s.ranges { bounds += [r.low, r.high + 1] } }
        bounds.sort()
        var last: UInt32?
        bounds = bounds.filter { b in
            defer { last = b }
            return b != last
        }
        self.bounds = bounds
        var reads = BitRows(rows: bounds.count, columns: states)
        for (i, s) in setOf.enumerated() {
            let classes = Self.classes(distinct[s], bounds)
            guard cost.step(1 + classes.count) else { break }
            for c in classes { reads.insert(c, Int32(i + 1)) }
        }
        self.reads = reads
        targets = BitRows(rows: states, columns: states)
        final = BitRows(rows: 1, columns: states)
        if cost.step(2 * x.parts.count) { link(x) }
    }

    /// The classes of a set.
    private static func classes(_ s: CharSet, _ bounds: [UInt32]) -> [Int] {
        var out: [Int] = []
        for r in s.ranges {
            var c = bounds.partitioningIndex { $0 >= r.low }
            while c < bounds.count && bounds[c] <= r.high {
                out.append(c)
                c += 1
            }
        }
        return out
    }

    /// Finds the states after each state (§9.6's note, the first part):
    /// bottom up the row of the first positions of each part, then top down
    /// the row of the positions that may follow its end, with whether the
    /// text may end there. A row that is another's is shared.
    private mutating func link(_ x: Expansion) {
        guard x.root >= 0 else {
            final.insert(0, 0)
            return
        }
        let words = targets.words
        var first = [Row](repeating: [], count: x.parts.count)
        for (i, p) in x.parts.enumerated() {
            switch p.kind {
            case .position:
                var row = Row(repeating: 0, count: words)
                row[Int(p.a + 1) >> 6] = 1 << UInt64((p.a + 1) & 63)
                first[i] = row
            case .seq: first[i] = x.parts[Int(p.a)].isEmpty ? first[Int(p.a)] | first[Int(p.b)] : first[Int(p.a)]
            case .alt: first[i] = first[Int(p.a)] | first[Int(p.b)]
            case .opt, .star, .tag: first[i] = first[Int(p.a)]
            case .nothing: break
            }
        }
        var after = [Row](repeating: [], count: x.parts.count)
        var ends = [Bool](repeating: false, count: x.parts.count)
        ends[Int(x.root)] = true
        for i in (0...Int(x.root)).reversed() {
            let p = x.parts[i]
            let (a, b) = (Int(p.a), Int(p.b))
            switch p.kind {
            case .position:
                targets.set(a + 1, after[i])
                if ends[i] { final.insert(0, Int32(a + 1)) }
            case .seq:
                (after[b], ends[b]) = (after[i], ends[i])
                let isEmpty = x.parts[b].isEmpty
                (after[a], ends[a]) = (isEmpty ? first[b] | after[i] : first[b], isEmpty && ends[i])
            case .alt:
                (after[a], ends[a]) = (after[i], ends[i])
                (after[b], ends[b]) = (after[i], ends[i])
            case .opt, .tag: (after[a], ends[a]) = (after[i], ends[i])
            case .star: (after[a], ends[a]) = (first[a] | after[i], ends[i])
            case .nothing: break
            }
        }
        targets.set(0, first[Int(x.root)])
        if x.parts[Int(x.root)].isEmpty { final.insert(0, 0) }
    }

    /// Whether the pattern accepts tags only (§4.3): no empty text, a first
    /// character of `[A-Z]`, then `[A-Za-z0-9_]`.
    var acceptsOnlyTags: Bool {
        let isWord = sets.map { $0.isWithin(.word) }
        let isUpper = sets.map { $0.isWithin(.upper) }
        return !final.contains(0, 0)
            && setOf.enumerated().allSatisfy { i, s in
                isWord[s] && (isUpper[s] || !targets.contains(0, Int32(i + 1)))
            }
    }

    // ── ambiguity ───────────────────────────────────────────────

    /// The pattern's width (§7.5); nil if some text has two readings (§5.5),
    /// or once `cost` has too many steps.
    func width(_ cost: LoadCost) -> Int? {
        guard states > 1 else { return 1 }
        // For each distinct set, the positions whose sets meet it: the rows
        // of its classes together (§9.6's note, the second part).
        var meets = BitRows(rows: sets.count, columns: states)
        for (n, s) in sets.enumerated() {
            let classes = Self.classes(s, bounds)
            guard cost.step(1 + classes.count) else { return nil }
            for c in classes { meets.formUnion(n, reads, c) }
        }
        let isFinal = (0..<states).map { final.contains(0, Int32($0)) }
        guard let seen = pairSearch(states, targets, meets, [0] + setOf, isFinal, cost) else { return nil }
        return degeneracy(states, words: targets.words, seen, cost) + 1
    }
}

/// The pair search of §9.6's note (the third part), on rows of bits:
/// `targets` has the row T(s) of each state s (0 the start, then the
/// positions), `meets` at row `of[x]` the positions whose sets meet position
/// x's, `isFinal` whether each state may end the text. It gives nil if two
/// different readings of one text exist: two different states reached by one
/// text step into one state (two paths meet), or both may end it. If none do,
/// it gives for each position the row of those that some text reaches with it.
///
/// From each pair (p, q), started at (start, start), the new pairs are (x, y)
/// for x in T(p) and y in T(q) ∧ meets(x); a pair of one state twice is one
/// path so far. The pairs found from (p, q) through x don't depend on p, so
/// the rows taken[q] (the x already taken for q) and seen[x] (the y already
/// paired with x) make each (x, q) row taken once and each pair found once:
/// at most 2(P + 1)² row operations. The only stop that depends on p, x = y
/// with p ≠ q, is the test T(p) ∧ T(q), made for every pair. Every position
/// reads some character and reaches the end, so stopping where two paths meet
/// is exact. Pairs and rows are steps of `cost`, which end the search when
/// there are too many. A row operation looks only at the words between the first and
/// the last of T(p) or T(q) that aren't zero: in most patterns a state is
/// followed by few others, near each other.
///
/// This function is the whole search: the Lean model proves the method
/// (spec/lean, Proofs/MaskedSearch.lean), and a change to it changes only
/// this function.
func pairSearch(
    _ n: Int, _ targets: BitRows, _ meets: BitRows, _ of: [Int], _ isFinal: [Bool], _ cost: LoadCost
) -> [UInt64]? {
    let words = targets.words
    let spans = targets.spans()
    var taken = [UInt64](repeating: 0, count: n * words)
    var seen = taken
    var stack: [(Int32, Int32)] = [(0, 0)]
    let isUnambiguous = taken.withUnsafeMutableBufferPointer { taken -> Bool in
        seen.withUnsafeMutableBufferPointer { seen -> Bool in
            targets.bits.withUnsafeBufferPointer { t -> Bool in
                meets.bits.withUnsafeBufferPointer { m -> Bool in
                    while let (p, q) = stack.popLast() {
                        let (tp, tq) = (Int(p) * words, Int(q) * words)
                        let (inP, inQ) = (spans[Int(p)], spans[Int(q)])
                        if p != q {
                            var w = max(inP.lowerBound, inQ.lowerBound)
                            let end = min(inP.upperBound, inQ.upperBound)
                            while w < end {
                                if t[tp + w] & t[tq + w] != 0 { return false }  // two paths meet
                                w += 1
                            }
                        }
                        var turns = 1
                        for w in inP {
                            var xs = t[tp + w] & ~taken[tq + w]
                            turns += xs.nonzeroBitCount
                            taken[tq + w] |= xs
                            while xs != 0 {
                                let x = w * 64 + xs.trailingZeroBitCount
                                xs &= xs - 1
                                let (row, sx) = (of[x] * words, x * words)
                                for v in inQ {
                                    var ys = t[tq + v] & m[row + v] & ~seen[sx + v]
                                    while ys != 0 {
                                        let bit = ys & (~ys + 1)
                                        let y = v * 64 + ys.trailingZeroBitCount
                                        ys &= ys - 1
                                        seen[sx + v] |= bit
                                        seen[y * words + x >> 6] |= 1 << UInt64(x & 63)
                                        if x != y && isFinal[x] && isFinal[y] { return false }  // both may end
                                        stack.append((Int32(x), Int32(y)))
                                    }
                                }
                            }
                        }
                        guard cost.step(turns) else { return false }
                    }
                    return true
                }
            }
        }
    }
    return isUnambiguous ? seen : nil
}

/// Takes away, again and again, a vertex with the fewest neighbours left, and
/// gives the largest number of neighbours any had then. `graph` has the row
/// of each vertex's neighbours; itself doesn't count.
private func degeneracy(_ n: Int, words: Int, _ graph: [UInt64], _ cost: LoadCost) -> Int {
    var degree = [Int](repeating: 0, count: n)
    // Where each vertex was put; it moved on if its degree is another.
    var byDegree = [[Int32]](repeating: [], count: n + 1)
    for v in 0..<n {
        for w in 0..<words { degree[v] += graph[v * words + w].nonzeroBitCount }
        if graph[v * words + v >> 6] & (1 << UInt64(v & 63)) != 0 { degree[v] -= 1 }
        byDegree[degree[v]].append(Int32(v))
    }
    guard cost.step(n + degree.reduce(0, +)) else { return 0 }
    var isGone = [Bool](repeating: false, count: n)
    var most = 0
    var d = 0
    while d < byDegree.count {
        guard let v = byDegree[d].popLast().map(Int.init) else {
            d += 1
            continue
        }
        if isGone[v] || degree[v] != d { continue }
        isGone[v] = true
        most = max(most, d)
        for w in 0..<words {
            forEachBit(graph[v * words + w]) { bit in
                let u = w * 64 + bit
                guard !isGone[u] else { return }
                degree[u] -= 1
                byDegree[degree[u]].append(Int32(u))
            }
        }
        if d > 0 { d -= 1 }
    }
    return most
}
