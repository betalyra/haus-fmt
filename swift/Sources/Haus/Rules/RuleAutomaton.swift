// Patterns as automata (spec/rules.md §5.5, §9.2, §9.6): a pattern's
// expansion, its position automaton (Glushkov's, with the tags of captures
// and of named patterns with conditions crossed on its edges), the exact
// ambiguity check over pairs of states, and the one-pass match that keeps at
// most one path per position.

/// A set of code points: sorted, disjoint, non-adjacent ranges.
struct CodePointSet: Hashable, Sendable {
    var ranges: [ClosedRange<UInt32>]

    init(_ ranges: [ClosedRange<UInt32>]) {
        let sorted = ranges.sorted { $0.lowerBound < $1.lowerBound }
        var out: [ClosedRange<UInt32>] = []
        for r in sorted {
            if let last = out.last, r.lowerBound <= last.upperBound &+ 1 {
                out[out.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound)
            } else {
                out.append(r)
            }
        }
        self.ranges = out
    }

    init(char c: Unicode.Scalar) { self.init([c.value...c.value]) }

    func contains(_ c: UInt32) -> Bool {
        var lo = 0
        var hi = ranges.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if ranges[mid].upperBound < c { lo = mid + 1 } else { hi = mid }
        }
        return lo < ranges.count && ranges[lo].contains(c)
    }

    func union(_ other: CodePointSet) -> CodePointSet { CodePointSet(ranges + other.ranges) }

    /// Whether every code point of the set is in `other`.
    func isSubset(of other: CodePointSet) -> Bool {
        ranges.allSatisfy { r in
            other.ranges.contains { $0.lowerBound <= r.lowerBound && r.upperBound <= $0.upperBound }
        }
    }

    static let digit = CodePointSet([0x30...0x39])
    static let upper = CodePointSet([0x41...0x5A])
    static let lower = CodePointSet([0x61...0x7A])
    static let alpha = upper.union(lower)
    static let alnum = alpha.union(digit)
    /// The characters of a tag after the first (core §4): `[A-Za-z0-9_]`.
    static let tagChars = alnum.union(CodePointSet([0x5F...0x5F]))

    static func builtin(_ name: String) -> CodePointSet? {
        switch name {
        case "digit": digit
        case "upper": upper
        case "lower": lower
        case "alpha": alpha
        case "alnum": alnum
        default: nil
        }
    }
}

// ── expansions ──────────────────────────────────────────────────

/// A node of a pattern's expansion (§5.5), in post-order like the file's arenas.
struct XNode: Sendable {
    enum Form: Sendable {
        case empty
        /// A position, reading one code point of the set.
        case pos(Int32)
        case seq([Int32])
        case alt([Int32])
        case opt(Int32)
        case star(Int32)
        /// A tag around its child: a capture, or a use of a named pattern with conditions.
        case tag(Int32, Int32)
    }

    var form: Form
    var start: Int32

    var children: [Int32] {
        switch form {
        case .empty, .pos: []
        case .seq(let c), .alt(let c): c
        case .opt(let c), .star(let c), .tag(_, let c): [c]
        }
    }

    /// The node with its children and tags moved by the offsets.
    func moved(by d: Int32, tags t: Int32) -> XNode {
        let form: Form =
            switch self.form {
            case .empty: .empty
            case .pos(let s): .pos(s)
            case .seq(let c): .seq(c.map { $0 + d })
            case .alt(let c): .alt(c.map { $0 + d })
            case .opt(let c): .opt(c + d)
            case .star(let c): .star(c + d)
            case .tag(let g, let c): .tag(g + t, c + d)
            }
        return XNode(form: form, start: start + d)
    }
}

/// What a tag of an expansion stands for.
enum XTag: Sendable {
    /// A capture: its name, its range if it is an integer capture, and
    /// whether it is the pattern's own (not inside a named pattern).
    case capture(String, range: ClosedRange<Int64>?, own: Bool)
    /// A use of a named pattern with conditions: the pattern (its index
    /// among the file's named patterns), and the tags of its captures, by
    /// its capture slots.
    case marker(Int, slots: [Int32])
}

/// A pattern's expansion: its nodes, its tags, and the sets its positions read.
struct Expansion: Sendable {
    var nodes: [XNode] = []
    var tags: [XTag] = []

    var root: Int32 { Int32(nodes.count - 1) }

    mutating func add(_ form: XNode.Form) -> Int32 {
        let i = Int32(nodes.count)
        let start = XNode(form: form, start: i).children.first.map { nodes[Int($0)].start } ?? i
        nodes.append(XNode(form: form, start: start))
        return i
    }

    /// Appends a copy of the subtree from `from` to `to` (inclusive) of
    /// `source`, with `tags`, the tags it uses, numbered after this
    /// expansion's (their captures no longer its own); returns its root.
    mutating func append(_ source: [XNode], _ from: Int32, _ to: Int32, tags: [XTag] = []) -> Int32 {
        let d = Int32(nodes.count) - from
        let t = Int32(self.tags.count)
        for i in from...to { nodes.append(source[Int(i)].moved(by: d, tags: t)) }
        for tag in tags {
            switch tag {
            case .capture(let n, let range, _): self.tags.append(.capture(n, range: range, own: false))
            case .marker(let p, let slots): self.tags.append(.marker(p, slots: slots.map { $0 + t }))
            }
        }
        return to + d
    }
}

// ── the position automaton ──────────────────────────────────────

/// A tag sequence crossed on an edge: each event is `tag * 2`, opening, or `tag * 2 + 1`, closing.
typealias TagSeq = [UInt16]

/// An edge of the automaton: its target position and its tag sequence (an index into ``Automaton/seqs``).
struct Edge: Sendable {
    let target: Int32
    let seq: Int32
}

/// The position automaton of an expansion. State 0 is the start; state
/// `i` ≥ 1 is position `i`.
struct Automaton: Sendable {
    /// The set each state reads (the start's is empty).
    var sets: [CodePointSet]
    var edges: [[Edge]]
    /// The tag sequence to the end, for states that may end a text.
    var finals: [Int32?]
    var seqs: [TagSeq]
    var tags: [XTag]
    /// The alphabet in classes, and the states that read each.
    var classes: CharClasses
    /// The tables of the one-pass match.
    let tables: MatchTables

    init(
        sets: [CodePointSet], edges: [[Edge]], finals: [Int32?], seqs: [TagSeq], tags: [XTag], classes: CharClasses
    ) {
        (self.sets, self.edges, self.finals, self.seqs, self.tags, self.classes) =
            (sets, edges, finals, seqs, tags, classes)
        tables = MatchTables(edges: edges, finals: finals, seqs: seqs, classes: classes)
    }

    var positions: Int { sets.count - 1 }
}

/// An automaton's edges, tag sequences and classes in flat, immutable
/// buffers, for the one-pass match: reading them takes no reference
/// counting and no bounds checks in the loop over a text.
final class MatchTables: @unchecked Sendable {
    let states: Int
    /// The edges of state `s` are `edgeStart[s]..<edgeStart[s + 1]`.
    let edgeStart: UnsafeMutableBufferPointer<Int32>
    let edgeTarget: UnsafeMutableBufferPointer<Int32>
    let edgeSeq: UnsafeMutableBufferPointer<Int32>
    /// The events of tag sequence `q` are `seqStart[q]..<seqStart[q + 1]`.
    let seqStart: UnsafeMutableBufferPointer<Int32>
    let seqEvents: UnsafeMutableBufferPointer<UInt16>
    /// The tag sequence to the end of each state, or -1.
    let finals: UnsafeMutableBufferPointer<Int32>
    /// The class of each ASCII code point, or -1 if no state reads it.
    let asciiClass: UnsafeMutableBufferPointer<Int32>
    /// For each class, the states that read it, in rows of 64-bit words.
    let members: UnsafeMutableBufferPointer<UInt64>
    let width: Int
    let cuts: [UInt32]
    /// For a state and a class (`state * classCount + class`), the one edge
    /// that reads the class, -1 if none does, -2 if several do; empty for
    /// an automaton too large for the table.
    let only: UnsafeMutableBufferPointer<Int32>
    let hasOnly: Bool
    let classCount: Int

    init(edges: [[Edge]], finals: [Int32?], seqs: [TagSeq], classes: CharClasses) {
        func buffer<T>(_ xs: [T]) -> UnsafeMutableBufferPointer<T> {
            let b = UnsafeMutableBufferPointer<T>.allocate(capacity: max(xs.count, 1))
            _ = b.initialize(from: xs)
            return b
        }
        states = edges.count
        let flat = edges.flatMap { $0 }
        edgeStart = buffer(edges.reduce(into: [Int32(0)]) { $0.append($0.last! + Int32($1.count)) })
        edgeTarget = buffer(flat.map(\.target))
        edgeSeq = buffer(flat.map(\.seq))
        seqStart = buffer(seqs.reduce(into: [Int32(0)]) { $0.append($0.last! + Int32($1.count)) })
        seqEvents = buffer(seqs.flatMap { $0 })
        self.finals = buffer(finals.map { $0 ?? -1 })
        asciiClass = buffer((0..<128).map { c in classes.of(UInt32(c)).map(Int32.init) ?? -1 })
        members = buffer(classes.members.words)
        width = classes.members.width
        cuts = classes.cuts
        classCount = classes.cuts.count
        var only: [Int32] = []
        hasOnly = states * classCount <= 1 << 16
        if hasOnly {
            only = Array(repeating: -1, count: states * classCount)
            var e: Int32 = 0
            for (s, out) in edges.enumerated() {
                for edge in out {
                    for c in 0..<classCount where classes.members.contains(c, Int(edge.target)) {
                        only[s * classCount + c] = only[s * classCount + c] == -1 ? e : -2
                    }
                    e += 1
                }
            }
        }
        self.only = buffer(only)
    }

    deinit {
        for b in [edgeStart, edgeTarget, edgeSeq, seqStart, finals, asciiClass, only] { b.deallocate() }
        seqEvents.deallocate()
        members.deallocate()
    }

    /// The class of a code point; -1 if no state reads it.
    @inline(__always) func classOf(_ c: UInt32) -> Int {
        if c < 128 { return Int(asciiClass[Int(c)]) }
        let k = cuts.partitioningIndex { $0 > c }
        return k - 1
    }

    /// Whether class `cls` is in the set of state `s`.
    @inline(__always) func reads(_ cls: Int, _ s: Int) -> Bool {
        members[cls * width + s >> 6] & (1 << UInt64(s & 63)) != 0
    }
}

/// Why a pattern can't be compiled: it is ambiguous.
struct Ambiguity: Error {
    let message: String
}

/// Builds the automaton of an expansion, and checks that it is unambiguous
/// (§5.5). The search over pairs of states may be skipped (`pairsChecked`)
/// when the same expansion, up to a tag around it, has passed it already.
func buildAutomaton(
    _ x: Expansion, sets setTable: [CodePointSet], pairsChecked: Bool = false
) throws(Ambiguity) -> Automaton {
    // Per node: its ε-readings (tag sequences of the empty text), and its
    // first and last positions with the tags before and after them.
    typealias Ends = [Int32: Set<TagSeq>]
    var eps: [Set<TagSeq>?] = Array(repeating: nil, count: x.nodes.count)
    var first: [Ends] = Array(repeating: [:], count: x.nodes.count)
    var last: [Ends] = Array(repeating: [:], count: x.nodes.count)
    var posOf: [Int32] = Array(repeating: 0, count: x.nodes.count)
    var sets: [CodePointSet] = [CodePointSet([])]
    var follow: [Int64: Set<TagSeq>] = [:]
    let ambiguous = Ambiguity(message: "the pattern is ambiguous: some text has two readings")

    func addAll(_ into: inout Ends, _ from: Ends, prefix: Set<TagSeq>? = nil, suffix: Set<TagSeq>? = nil) {
        for (p, seqs) in from {
            for s in seqs {
                if let prefix {
                    for e in prefix { into[p, default: []].insert(e + s) }
                } else if let suffix {
                    for e in suffix { into[p, default: []].insert(s + e) }
                } else {
                    into[p, default: []].insert(s)
                }
            }
        }
    }
    func link(_ a: Ends, _ b: Ends, _ follow: inout [Int64: Set<TagSeq>]) throws(Ambiguity) {
        for (p, sa) in a {
            for (q, sb) in b {
                let key = Int64(p) << 32 | Int64(q)
                for s in sa {
                    for t in sb {
                        follow[key, default: []].insert(s + t)
                        if follow[key]!.count > 1 { throw ambiguous }
                    }
                }
            }
        }
    }

    for (i, n) in x.nodes.enumerated() {
        switch n.form {
        case .empty:
            eps[i] = [[]]
        case .pos(let s):
            sets.append(setTable[Int(s)])
            let p = Int32(sets.count - 1)
            posOf[i] = p
            first[i] = [p: [[]]]
            last[i] = [p: [[]]]
        case .seq(let items):
            var e: Set<TagSeq>? = [[]]
            var f: Ends = [:]
            var l: Ends = [:]
            for c in items.map(Int.init) {
                // Positions that end what is read so far, then start c.
                try link(l, first[c], &follow)
                if let e { addAll(&f, first[c], prefix: e) }
                var nl: Ends = [:]
                if let ce = eps[c] { addAll(&nl, l, suffix: ce) }
                addAll(&nl, last[c])
                l = nl
                if let pe = e, let ce = eps[c] {
                    var ne = Set<TagSeq>()
                    for a in pe { for b in ce { ne.insert(a + b) } }
                    e = ne
                } else {
                    e = nil
                }
            }
            (eps[i], first[i], last[i]) = (e, f, l)
        case .alt(let items):
            var e: Set<TagSeq>?
            var f: Ends = [:]
            var l: Ends = [:]
            for c in items.map(Int.init) {
                if let ce = eps[c] { e = (e ?? []).union(ce) }
                addAll(&f, first[c])
                addAll(&l, last[c])
            }
            (eps[i], first[i], last[i]) = (e, f, l)
        case .opt(let c):
            eps[i] = (eps[Int(c)] ?? []).union([[]])
            (first[i], last[i]) = (first[Int(c)], last[Int(c)])
        case .star(let c):
            // No tags inside a repetition (§5.4): every sequence here is empty.
            try link(last[Int(c)], first[Int(c)], &follow)
            eps[i] = [[]]
            (first[i], last[i]) = (first[Int(c)], last[Int(c)])
        case .tag(let g, let c):
            let open = Set([TagSeq([UInt16(g) * 2])])
            let close = Set([TagSeq([UInt16(g) * 2 + 1])])
            eps[i] = eps[Int(c)].map { inner in Set(inner.map { [UInt16(g) * 2] + $0 + [UInt16(g) * 2 + 1] }) }
            addAll(&first[i], first[Int(c)], prefix: open)
            addAll(&last[i], last[Int(c)], suffix: close)
        }
        // Two readings of the empty text of a part, or two tag sequences
        // before or after one position, give a text two readings.
        if let e = eps[i], e.count > 1 { throw ambiguous }
        if first[i].values.contains(where: { $0.count > 1 }) || last[i].values.contains(where: { $0.count > 1 }) {
            throw ambiguous
        }
    }

    let root = x.nodes.count - 1
    let count = sets.count
    var seqs: [TagSeq] = [[]]
    var seqIndex: [TagSeq: Int32] = [[]: 0]
    func index(_ s: TagSeq) -> Int32 {
        if let i = seqIndex[s] { return i }
        seqs.append(s)
        seqIndex[s] = Int32(seqs.count - 1)
        return Int32(seqs.count - 1)
    }
    var edges: [[Edge]] = Array(repeating: [], count: count)
    for (q, s) in first[root] { edges[0].append(Edge(target: q, seq: index(s.first!))) }
    for (key, s) in follow {
        edges[Int(key >> 32)].append(Edge(target: Int32(truncatingIfNeeded: key), seq: index(s.first!)))
    }
    for i in edges.indices { edges[i].sort { $0.target < $1.target } }
    var finals: [Int32?] = Array(repeating: nil, count: count)
    if let e = eps[root] { finals[0] = index(e.first!) }
    for (p, s) in last[root] { finals[Int(p)] = index(s.first!) }
    let automaton = Automaton(
        sets: sets, edges: edges, finals: finals, seqs: seqs, tags: x.tags, classes: CharClasses(sets))
    if !pairsChecked { try checkPairs(automaton) }
    return automaton
}

/// A matrix of bits, each row in 64-bit words.
struct BitRows: Sendable {
    let width: Int
    private(set) var words: [UInt64]

    init(rows: Int, columns: Int) {
        width = (columns + 63) / 64
        words = Array(repeating: 0, count: rows * width)
    }

    func contains(_ row: Int, _ column: Int) -> Bool {
        words[row * width + column >> 6] & (1 << UInt64(column & 63)) != 0
    }

    /// Sets the bit; returns whether it was clear.
    mutating func insert(_ row: Int, _ column: Int) -> Bool {
        let i = row * width + column >> 6
        let bit: UInt64 = 1 << UInt64(column & 63)
        defer { words[i] |= bit }
        return words[i] & bit == 0
    }

    /// Sets each bit of `other`'s row `from` in row `row`; both have the same columns.
    mutating func formUnion(_ row: Int, with other: BitRows, _ from: Int) {
        for k in 0..<width { words[row * width + k] |= other.words[from * width + k] }
    }

    /// Calls `body` with each column set in row `row`.
    func forEach(in row: Int, _ body: (Int) -> Void) {
        forEachCommon(row, self, row, body)
    }

    /// Calls `body` with each column set in both `self`'s row `row` and `other`'s row `from`.
    func forEachCommon<E>(
        _ row: Int, _ other: BitRows, _ from: Int, _ body: (Int) throws(E) -> Void
    ) throws(E) {
        for k in 0..<width {
            var w = words[row * width + k] & other.words[from * width + k]
            while w != 0 {
                try body(k << 6 | w.trailingZeroBitCount)
                w &= w &- 1
            }
        }
    }
}

/// The alphabet in classes: the code points between two boundaries of the
/// sets of an automaton's states. A class is in a set or out of it whole.
struct CharClasses: Sendable {
    /// The first code point of each class, ascending.
    let cuts: [UInt32]
    /// For each class, the states whose sets contain it.
    let members: BitRows

    init(_ sets: [CodePointSet]) {
        var bounds = Set<UInt32>()
        for s in sets {
            for r in s.ranges {
                bounds.insert(r.lowerBound)
                if r.upperBound < UInt32.max { bounds.insert(r.upperBound + 1) }
            }
        }
        let cuts = bounds.sorted()
        var members = BitRows(rows: cuts.count, columns: sets.count)
        for (state, set) in sets.enumerated() {
            for r in set.ranges {
                var c = cuts.partitioningIndex { $0 >= r.lowerBound }
                while c < cuts.count && cuts[c] <= r.upperBound {
                    _ = members.insert(c, state)
                    c += 1
                }
            }
        }
        (self.cuts, self.members) = (cuts, members)
    }

    /// The class of a code point; nil if no state reads it.
    func of(_ c: UInt32) -> Int? {
        let k = cuts.partitioningIndex { $0 > c }
        return k == 0 ? nil : k - 1
    }

    /// For each of the `count` states, the states whose sets meet its own.
    func meetingRows(count: Int) -> BitRows {
        var meets = BitRows(rows: count, columns: count)
        for c in cuts.indices {
            members.forEach(in: c) { p in meets.formUnion(p, with: members, c) }
        }
        return meets
    }
}

extension Array where Element: Comparable {
    /// The first index whose element satisfies `belongs`, for a predicate
    /// false on a prefix of the array and true on the rest.
    func partitioningIndex(where belongs: (Element) -> Bool) -> Int {
        var lo = 0
        var hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            if belongs(self[mid]) { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }
}

/// The rest of the ambiguity check (§5.5, §9.6): two paths that read the
/// same text and part (reach a pair of different states), then end
/// together, or meet again. Every state of a position automaton is reached
/// by some text and leads to some end, so the pairs reached are those of two
/// readings of some text, and two paths that meet again give two readings.
private func checkPairs(_ a: Automaton) throws(Ambiguity) {
    var search = PairSearch(a)
    try search.run()
}

/// The pairs of states that two different paths reach reading the same
/// text, on rows of bits: from a pair `(p, q)`, the next pairs are `(x, y)`
/// for each target `x` of `p` and each `y` in `targets(q) ∧ meets(x)`. Each
/// unordered pair is visited once; the search stops at the first ambiguity.
private struct PairSearch {
    let a: Automaton
    /// For each state, the targets of its edges.
    let targets: BitRows
    /// For each state, the states whose sets meet its own.
    let meets: BitRows
    /// The unordered pairs reached, as `(p, q)` with `p` < `q`.
    var seen: BitRows
    var pending: [(Int, Int)] = []
    let ambiguous = Ambiguity(message: "the pattern is ambiguous: some text has two readings")

    init(_ a: Automaton) {
        let n = a.sets.count
        var targets = BitRows(rows: n, columns: n)
        for (s, edges) in a.edges.enumerated() {
            for e in edges { _ = targets.insert(s, Int(e.target)) }
        }
        self.a = a
        self.targets = targets
        meets = a.classes.meetingRows(count: n)
        seen = BitRows(rows: n, columns: n)
    }

    mutating func run() throws(Ambiguity) {
        // Two paths part where two edges of one state read one character.
        for s in a.edges.indices {
            for e in a.edges[s] {
                let x = Int(e.target)
                try targets.forEachCommon(s, meets, x) { y throws(Ambiguity) in if y > x { try reach(x, y) } }
            }
        }
        while let (p, q) = pending.popLast() {
            for e in a.edges[p] {
                let x = Int(e.target)
                // Two paths that meet again: a text has two readings.
                if targets.contains(q, x) && meets.contains(x, x) { throw ambiguous }
                if a.edges[q].count < targets.width {
                    // Fewer edges than words in a row: test them one by one.
                    for f in a.edges[q] where meets.contains(x, Int(f.target)) { try reach(x, Int(f.target)) }
                } else {
                    try targets.forEachCommon(q, meets, x) { y throws(Ambiguity) in try reach(x, y) }
                }
            }
        }
    }

    mutating func reach(_ x: Int, _ y: Int) throws(Ambiguity) {
        let (p, q) = x < y ? (x, y) : (y, x)
        guard seen.insert(p, q) else { return }
        // Both may end here: the text read so far has two readings.
        if a.finals[p] != nil && a.finals[q] != nil { throw ambiguous }
        pending.append((p, q))
    }
}

/// Matches `text`, valid UTF-8, and hands `body` the tag offsets of its one
/// reading, in bytes from the text's start (`-1` for a tag that took no
/// part), or nil if the pattern doesn't accept the text. A text whose every
/// character has one edge to take is read on one path, with no other
/// memory than its tags; any other is read again on all its paths.
func match<R>(_ a: Automaton, _ text: UnsafeBufferPointer<UInt8>, _ body: (UnsafeBufferPointer<Int32>?) -> R) -> R {
    let t = a.tables
    if t.hasOnly, case .done(let r) = matchOnePath(t, slots: a.tags.count * 2, text, body) { return r }
    return matchPaths(a, text, body)
}

/// What reading a text on one path gave.
private enum OnePath<R> {
    case done(R)
    /// A character has two edges to take.
    case several
}

/// Reads `text` on the one path of a table of single edges.
private func matchOnePath<R>(
    _ t: MatchTables, slots: Int, _ text: UnsafeBufferPointer<UInt8>, _ body: (UnsafeBufferPointer<Int32>?) -> R
) -> OnePath<R> {
    withUnsafeTemporaryAllocation(of: Int32.self, capacity: slots) { offsets -> OnePath<R> in
        offsets.initialize(repeating: -1)
        var s = 0
        var p = 0
        while p < text.count {
            let at = Int32(p)
            let cls = t.classOf(nextScalar(text, &p))
            if cls < 0 { return .done(body(nil)) }
            let e = Int(t.only[s * t.classCount + cls])
            if e == -1 { return .done(body(nil)) }
            if e == -2 { return .several }
            s = Int(t.edgeTarget[e])
            let q = Int(t.edgeSeq[e])
            if q != 0 {
                for j in Int(t.seqStart[q])..<Int(t.seqStart[q + 1]) { offsets[Int(t.seqEvents[j])] = at }
            }
        }
        let f = Int(t.finals[s])
        guard f >= 0 else { return .done(body(nil)) }
        for j in Int(t.seqStart[f])..<Int(t.seqStart[f + 1]) { offsets[Int(t.seqEvents[j])] = Int32(text.count) }
        return .done(body(UnsafeBufferPointer(offsets)))
    }
}

/// Reads `text` on all its paths, which live on the stack.
private func matchPaths<R>(
    _ a: Automaton, _ text: UnsafeBufferPointer<UInt8>, _ body: (UnsafeBufferPointer<Int32>?) -> R
) -> R {
    let t = a.tables
    let slots = a.tags.count * 2
    let n = t.states
    // The live paths: their states, and their tag offsets, `slots` to a path,
    // twice (now and next), and the step at which each state was entered.
    let size = 2 * n + 2 * n * slots + n
    return withUnsafeTemporaryAllocation(of: Int32.self, capacity: size) { scratch -> R in
        let base = scratch.baseAddress!
        var states = base
        var nextStates = base + n
        var offsets = base + 2 * n
        var nextOffsets = offsets + n * slots
        let mark = nextOffsets + n * slots
        mark.initialize(repeating: -1, count: n)
        states[0] = 0
        offsets.initialize(repeating: -1, count: slots)
        var live = 1
        var step: Int32 = 0
        var p = 0
        while p < text.count {
            let at = Int32(p)
            let c = nextScalar(text, &p)
            let cls = t.classOf(c)
            if cls < 0 { return body(nil) }
            // One live path and one edge that reads the character: the path
            // moves on in place.
            if live == 1 && t.hasOnly {
                let e = Int(t.only[Int(states[0]) * t.classCount + cls])
                if e == -1 { return body(nil) }
                if e >= 0 {
                    states[0] = t.edgeTarget[e]
                    let q = Int(t.edgeSeq[e])
                    if q != 0 {
                        for j in Int(t.seqStart[q])..<Int(t.seqStart[q + 1]) { offsets[Int(t.seqEvents[j])] = at }
                    }
                    step += 1
                    continue
                }
            }
            var next = 0
            for k in 0..<live {
                let s = Int(states[k])
                for e in Int(t.edgeStart[s])..<Int(t.edgeStart[s + 1]) {
                    let target = Int(t.edgeTarget[e])
                    // At most one path enters a position: the pattern is unambiguous.
                    guard t.reads(cls, target), mark[target] != step else { continue }
                    mark[target] = step
                    nextStates[next] = Int32(target)
                    let row = nextOffsets + next * slots
                    row.update(from: offsets + k * slots, count: slots)
                    let q = Int(t.edgeSeq[e])
                    if q != 0 {
                        for j in Int(t.seqStart[q])..<Int(t.seqStart[q + 1]) { row[Int(t.seqEvents[j])] = at }
                    }
                    next += 1
                }
            }
            if next == 0 { return body(nil) }
            swap(&states, &nextStates)
            swap(&offsets, &nextOffsets)
            live = next
            step += 1
        }
        for k in 0..<live {
            let f = Int(t.finals[Int(states[k])])
            guard f >= 0 else { continue }
            let row = offsets + k * slots
            for j in Int(t.seqStart[f])..<Int(t.seqStart[f + 1]) { row[Int(t.seqEvents[j])] = Int32(text.count) }
            return body(UnsafeBufferPointer(start: row, count: slots))
        }
        return body(nil)
    }
}

/// The code point at byte `p` of valid UTF-8, moving `p` past it.
@inline(__always)
func nextScalar(_ text: UnsafeBufferPointer<UInt8>, _ p: inout Int) -> UInt32 {
    let b = UInt32(text[p])
    if b < 0x80 {
        p += 1
        return b
    }
    func cont(_ k: Int) -> UInt32 { UInt32(text[p + k]) & 0x3F }
    let c: UInt32
    let length: Int
    if b < 0xE0 {
        (c, length) = ((b & 0x1F) << 6 | cont(1), 2)
    } else if b < 0xF0 {
        (c, length) = ((b & 0x0F) << 12 | cont(1) << 6 | cont(2), 3)
    } else {
        (c, length) = ((b & 0x07) << 18 | cont(1) << 12 | cont(2) << 6 | cont(3), 4)
    }
    p += length
    return c
}
