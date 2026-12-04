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

    var positions: Int { sets.count - 1 }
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

/// The result of matching a text: the tag offsets of its one reading, in
/// code points (`-1` for a tag that took no part), or nil if the pattern
/// doesn't accept the text.
func match(_ a: Automaton, _ text: [Unicode.Scalar]) -> [Int32]? {
    // The live paths: their states, and their tag offsets, `slots` to a path, in one array.
    let slots = a.tags.count * 2
    var states: [Int32] = [0]
    var offsets = [Int32](repeating: -1, count: slots)
    var nextStates: [Int32] = []
    var nextOffsets: [Int32] = []
    var mark = [Int](repeating: -1, count: a.sets.count)
    for (i, c) in text.enumerated() {
        guard let cls = a.classes.of(c.value) else { return nil }
        nextStates.removeAll(keepingCapacity: true)
        nextOffsets.removeAll(keepingCapacity: true)
        for (k, s) in states.enumerated() {
            for e in a.edges[Int(s)] where a.classes.members.contains(cls, Int(e.target)) {
                // At most one path enters a position: the pattern is unambiguous.
                if mark[Int(e.target)] == i { continue }
                mark[Int(e.target)] = i
                let row = nextOffsets.count
                nextStates.append(e.target)
                for j in k * slots..<(k + 1) * slots { nextOffsets.append(offsets[j]) }
                if e.seq != 0 {
                    for event in a.seqs[Int(e.seq)] { nextOffsets[row + Int(event)] = Int32(i) }
                }
            }
        }
        if nextStates.isEmpty { return nil }
        swap(&states, &nextStates)
        swap(&offsets, &nextOffsets)
    }
    for (k, s) in states.enumerated() {
        guard let f = a.finals[Int(s)] else { continue }
        var result = Array(offsets[k * slots..<(k + 1) * slots])
        for event in a.seqs[Int(f)] { result[Int(event)] = Int32(text.count) }
        return result
    }
    return nil
}
