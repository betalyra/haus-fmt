// Matching a text with a pattern's automaton in one pass, one path for each
// live position (spec/rules.md §9.6). For a live state and a character, the
// states after it that read the character are the and of two rows. Sets of
// live states are cached as the states of a DFA, made when the schema is
// loaded, if all of them fit a bound that the pattern's cost gives; else the
// text is matched on the rows.

/// A place in a text: its byte, and how many characters are before it.
struct TextMark {
    var at = -1
    var char = -1

    var isSet: Bool { at >= 0 }
}

/// Elements that never change, read without checks or reference counts.
/// Whoever reads one computes its places from the same automaton.
final class FixedArray<Element: Sendable>: @unchecked Sendable {
    private let start: UnsafeMutablePointer<Element>
    let count: Int

    init(_ elements: some Collection<Element>) {
        count = elements.count
        start = .allocate(capacity: count)
        _ = UnsafeMutableBufferPointer(start: start, count: count).initialize(fromContentsOf: Array(elements))
    }

    deinit {
        start.deinitialize(count: count)
        start.deallocate()
    }

    @inline(__always)
    subscript(_ i: Int) -> Element {
        assert(i >= 0 && i < count)
        return start[i]
    }
}

// ── the tags crossed ────────────────────────────────────────────

/// The tags crossed between each state and those after it (§9.6, "An edge's
/// tags are fixed by the tree"), as numbers among the events.
struct TagCrossings {
    /// A state entered, with the events on the way to it.
    private struct Entry {
        let state: Int32
        let events: Int32
    }

    let states: Int
    /// By state and state after it (state × states + state).
    private(set) var between: [Int32]
    /// By state: those crossed after it at the end of the text.
    private(set) var atEnd: [Int32]
    /// The events; number 0 is none.
    private(set) var events = [TagEvents()]
    private var numbers = [TagEvents(): Int32(0)]
    /// The tags that something reads: only they count.
    private let wanted: TagEvents
    // By state, the list it was last in, to join two.
    private var mark: [Int32]
    private var lists: Int32 = 0

    /// The events of an expansion with `states` states. A part's first states
    /// and those after it are found as the automaton's rows are.
    init(_ x: Expansion, states: Int, wanted: TagEvents) {
        self.states = states
        self.wanted = wanted
        between = Array(repeating: 0, count: states * states)
        atEnd = Array(repeating: 0, count: states)
        mark = Array(repeating: 0, count: states)
        guard x.root >= 0 else { return }
        var first = [[Entry]](repeating: [], count: x.parts.count)
        for (i, p) in x.parts.enumerated() {
            let (a, b) = (Int(p.a), Int(p.b))
            switch p.kind {
            case .position: first[i] = [Entry(state: p.a + 1, events: 0)]
            case .seq:
                first[i] = first[a]
                if x.parts[a].isEmpty { first[i] = joined(first[a], behind(x.parts[a].events, first[b])) }
            case .alt: first[i] = joined(first[a], first[b])
            case .opt, .star: first[i] = first[a]
            case .tag: first[i] = behind(TagEvents(open: Self.bit(p.b)), first[a])
            case .nothing: break
            }
        }
        var after = [[Entry]](repeating: [], count: x.parts.count)
        // The events on the way to the end of the text; -1 if it can't end there.
        var ends = [Int32](repeating: -1, count: x.parts.count)
        ends[Int(x.root)] = 0
        for i in (0...Int(x.root)).reversed() {
            let p = x.parts[i]
            let (a, b) = (Int(p.a), Int(p.b))
            switch p.kind {
            case .position:
                for y in after[i] { between[(a + 1) * states + Int(y.state)] = y.events }
                atEnd[a + 1] = max(ends[i], 0)
            case .seq:
                (after[b], ends[b]) = (after[i], ends[i])
                after[a] = first[b]
                let part = x.parts[b]
                if part.isEmpty {
                    after[a] = joined(first[b], behind(part.events, after[i]))
                    ends[a] = behind(part.events, ends[i])
                }
            case .alt:
                (after[a], ends[a]) = (after[i], ends[i])
                (after[b], ends[b]) = (after[i], ends[i])
            case .opt: (after[a], ends[a]) = (after[i], ends[i])
            case .star: (after[a], ends[a]) = (joined(first[a], after[i]), ends[i])
            case .tag:
                let closing = TagEvents(closed: Self.bit(p.b))
                (after[a], ends[a]) = (behind(closing, after[i]), behind(closing, ends[i]))
            case .nothing: break
            }
        }
        for y in first[Int(x.root)] { between[Int(y.state)] = y.events }
        let root = x.parts[Int(x.root)]
        if root.isEmpty { atEnd[0] = number(root.events) }
    }

    /// The bit of a tag; none for one past ``maxTags``, which no clause can have.
    private static func bit(_ tag: Int32) -> UInt64 { tag < maxTags ? 1 << UInt64(tag) : 0 }

    private mutating func number(_ e: TagEvents) -> Int32 {
        let e = TagEvents(open: e.open & wanted.open, closed: e.closed & wanted.closed)
        if let n = numbers[e] { return n }
        let n = Int32(events.count)
        numbers[e] = n
        events.append(e)
        return n
    }

    /// The events `end` with `e` crossed before.
    private mutating func behind(_ e: TagEvents, _ end: Int32) -> Int32 {
        end < 0 ? end : number(e | events[Int(end)])
    }

    /// The entries with the tags `e` crossed before.
    private mutating func behind(_ e: TagEvents, _ entries: [Entry]) -> [Entry] {
        if number(e) == 0 { return entries }
        var (last, with): (Int32, Int32) = (-1, 0)
        var out: [Entry] = []
        out.reserveCapacity(entries.count)
        for y in entries {
            if y.events != last { (last, with) = (y.events, number(e | events[Int(y.events)])) }
            out.append(Entry(state: y.state, events: with))
        }
        return out
    }

    /// Both lists together, each state once.
    private mutating func joined(_ p: [Entry], _ q: [Entry]) -> [Entry] {
        if p.isEmpty { return q }
        if q.isEmpty { return p }
        lists += 1
        for y in p { mark[Int(y.state)] = lists }
        return p + q.filter { mark[Int($0.state)] != lists }
    }
}

// ── the DFA ─────────────────────────────────────────────────────

/// The DFA of an automaton. State 0 is the start.
private struct Determinized: Sendable {
    /// What a step into a state of a set comes from: its place in the set
    /// before, and the events on the way.
    struct Back: Sendable {
        let from: Int32
        let events: Int32
    }

    struct Step: Sendable {
        let next: Int32
        let events: Int32
    }

    /// By state and class (state × classes + class): the next state × classes,
    /// or -1 if no position reads the character.
    let next: FixedArray<Int32>
    /// By state: the place in its set of the state that may end the text, or
    /// -1; and the events at the end.
    let final: FixedArray<Int32>
    let atEnd: FixedArray<Int32>
    /// With tags, when every state is one position: the next state and the events.
    let forward: FixedArray<Step>?
    /// With tags otherwise: where the steps' sets start in `backs`.
    let step: FixedArray<Int32>?
    let backs: FixedArray<Back>?

    /// The most entries of its table.
    private static let maxEntries = 1 << 16

    /// Nil if its table has more entries, or takes more steps to make, than
    /// `cost` allows.
    init?(_ a: PositionAutomaton, _ crossings: TagCrossings?, cost: Int) {
        let (classes, words) = (a.bounds.count, a.targets.words)
        let most = min(cost, Self.maxEntries)
        guard classes <= most else { return nil }
        var numbers: [[UInt64]: Int32] = [:]
        var sets: [[Int32]] = []
        func add(_ row: [UInt64]) -> Int32 {
            if let n = numbers[row] { return n }
            let n = Int32(sets.count)
            numbers[row] = n
            var set: [Int32] = []
            for (w, word) in row.enumerated() { forEachBit(word) { set.append(Int32(w * 64 + $0)) } }
            sets.append(set)
            return n
        }
        var start = [UInt64](repeating: 0, count: words)
        start[0] = 1
        _ = add(start)
        var next: [Int32] = []
        var final: [Int32] = []
        var atEnd: [Int32] = []
        var work = 0
        var s = 0
        while s < sets.count {
            guard sets.count * classes <= most else { return nil }
            let set = sets[s]
            let end = set.firstIndex { a.final.contains(0, $0) }
            final.append(end.map(Int32.init) ?? -1)
            atEnd.append(end.flatMap { i in crossings?.atEnd[Int(set[i])] } ?? 0)
            var all = [UInt64](repeating: 0, count: words)
            for p in set { for (w, word) in a.targets[Int(p)].enumerated() { all[w] |= word } }
            for c in 0..<classes {
                work += set.count + words
                guard work <= 4 * cost else { return nil }
                let row = zip(all, a.reads[c]).map { $0 & $1 }
                next.append(row.contains { $0 != 0 } ? add(row) * Int32(classes) : -1)
            }
            s += 1
        }
        self.next = FixedArray(next)
        self.final = FixedArray(final)
        self.atEnd = FixedArray(atEnd)
        guard let crossings else {
            (forward, step, backs) = (nil, nil, nil)
            return
        }
        // In an unambiguous pattern each state is entered from one of the set before.
        var steps: [Int32] = []
        var all: [Back] = []
        for (i, to) in next.enumerated() {
            steps.append(Int32(all.count))
            guard to >= 0 else { continue }
            let from = sets[i / classes]
            for q in sets[Int(to) / classes] {
                let k = from.firstIndex { a.targets.contains(Int($0), q) } ?? 0
                all.append(
                    Back(from: Int32(k), events: crossings.between[Int(from[k]) * crossings.states + Int(q)]))
            }
        }
        if sets.allSatisfy({ $0.count == 1 }) {
            forward = FixedArray(
                next.enumerated().map { Step(next: $1, events: $1 < 0 ? 0 : all[Int(steps[$0])].events) })
            (step, backs) = (nil, nil)
        } else {
            forward = nil
            (step, backs) = (FixedArray(steps), FixedArray(all))
        }
    }
}

// ── matching ────────────────────────────────────────────────────

/// A pattern as a clause matches it.
final class PatternMatcher: Sendable {
    /// How many tags it has: a match notes two marks for each, where it opens
    /// and where it closes.
    let tags: Int
    private let words: Int
    private let states: Int
    private let targets: FixedArray<UInt64>
    private let reads: FixedArray<UInt64>
    private let final: FixedArray<UInt64>
    private let bounds: FixedArray<UInt32>
    /// The class of each ASCII character.
    private let ascii: FixedArray<Int32>
    // The tags crossed; nil if nothing reads any.
    private let between: FixedArray<Int32>?
    private let atEnd: FixedArray<Int32>?
    private let events: FixedArray<TagEvents>
    private let dfa: Determinized?

    /// `wanted` are the events that something reads, and `cost` what the
    /// pattern costs to load.
    init(_ a: PositionAutomaton, _ x: Expansion, wanted: TagEvents, cost: Int) {
        tags = x.tags.count
        let crossings = wanted == TagEvents() ? nil : TagCrossings(x, states: a.states, wanted: wanted)
        words = a.targets.words
        states = a.states
        targets = FixedArray(a.targets.bits)
        reads = FixedArray(a.reads.bits)
        final = FixedArray(a.final.bits)
        bounds = FixedArray(a.bounds)
        ascii = FixedArray((0..<128 as Range<UInt32>).map { c in Int32(a.bounds.partitioningIndex { $0 > c } - 1) })
        between = crossings.map { FixedArray($0.between) }
        atEnd = crossings.map { FixedArray($0.atEnd) }
        events = FixedArray(crossings?.events ?? [TagEvents()])
        dfa = Determinized(a, crossings, cost: cost)
    }

    /// The class of the character at `at`, valid UTF-8, which it moves past.
    @inline(__always)
    private func nextClass(_ text: Bytes, _ at: inout Int) -> Int {
        let b = text[at]
        if b < 0x80 {
            at += 1
            return Int(ascii[Int(b)])
        }
        let c = scalar(at: at, in: text)
        at += b < 0xE0 ? 2 : b < 0xF0 ? 3 : 4
        var (low, high) = (0, bounds.count)
        while low < high {
            let middle = (low + high) / 2
            if bounds[middle] > c { high = middle } else { low = middle + 1 }
        }
        return low - 1
    }

    /// Notes the place where tags are crossed.
    @inline(__always)
    private func note(_ n: Int32, _ mark: TextMark, _ marks: UnsafeMutableBufferPointer<TextMark>) {
        guard n != 0 else { return }
        let e = events[Int(n)]
        forEachBit(e.open) { marks[2 * $0] = mark }
        forEachBit(e.closed) { marks[2 * $0 + 1] = mark }
    }

    /// Matches a text in one pass (§9.2, "The match"): whether the pattern
    /// accepts it. `marks`, two unset ones for each tag, get the places of
    /// the tags of its one reading.
    func match(_ text: Bytes, _ marks: UnsafeMutableBufferPointer<TextMark>) -> Bool {
        guard let dfa else { return simulate(text, marks) }
        if between == nil { return accepts(text, dfa) }
        if let forward = dfa.forward { return run(text, dfa, forward, marks) }
        // Following the reading back takes 4 bytes a character.
        guard text.count <= 1 << 12, let step = dfa.step, let backs = dfa.backs else { return simulate(text, marks) }
        return withUnsafeTemporaryAllocation(of: Int32.self, capacity: text.count) { taken in
            runBack(text, dfa, step, backs, taken, marks)
        }
    }

    private func accepts(_ text: Bytes, _ dfa: Determinized) -> Bool {
        let (next, count) = (dfa.next, text.count)
        var (s, at) = (0, 0)
        while at < count {
            s = Int(next[s + nextClass(text, &at)])
            if s < 0 { return false }
        }
        return dfa.final[s / bounds.count] >= 0
    }

    /// For a DFA whose states are single positions: the one reading is the
    /// path walked.
    private func run(
        _ text: Bytes, _ dfa: Determinized, _ forward: FixedArray<Determinized.Step>,
        _ marks: UnsafeMutableBufferPointer<TextMark>
    ) -> Bool {
        let count = text.count
        var (s, at, char) = (0, 0, 0)
        while at < count {
            let place = TextMark(at: at, char: char)
            let step = forward[s + nextClass(text, &at)]
            s = Int(step.next)
            if s < 0 { return false }
            note(step.events, place, marks)
            char += 1
        }
        s /= bounds.count
        guard dfa.final[s] >= 0 else { return false }
        note(dfa.atEnd[s], TextMark(at: at, char: char), marks)
        return true
    }

    /// For any DFA: the reading is followed back from the end.
    private func runBack(
        _ text: Bytes, _ dfa: Determinized, _ step: FixedArray<Int32>, _ backs: FixedArray<Determinized.Back>,
        _ taken: UnsafeMutableBufferPointer<Int32>, _ marks: UnsafeMutableBufferPointer<TextMark>
    ) -> Bool {
        let count = text.count
        var (s, at, char) = (0, 0, 0)
        while at < count {
            let i = s + nextClass(text, &at)
            s = Int(dfa.next[i])
            if s < 0 { return false }
            taken[char] = Int32(i)
            char += 1
        }
        s /= bounds.count
        var from = Int(dfa.final[s])
        guard from >= 0 else { return false }
        note(dfa.atEnd[s], TextMark(at: at, char: char), marks)
        while char > 0 {
            char -= 1
            at -= 1
            while isContinuation(text[at]) { at -= 1 }
            let back = backs[Int(step[Int(taken[char])]) + from]
            note(back.events, TextMark(at: at, char: char), marks)
            from = Int(back.from)
        }
        return true
    }

    /// Matches on the rows of the automaton, one path for each live state.
    private func simulate(_ text: Bytes, _ marks: UnsafeMutableBufferPointer<TextMark>) -> Bool {
        /// A live state, and the last crossing on the way to it.
        struct Path {
            let state: Int
            var last: Int32
        }
        var live = [Path(state: 0, last: -1)]
        var next: [Path] = []
        var crossed = Crossings()
        let count = text.count
        var (at, char) = (0, 0)
        while at < count {
            let place = TextMark(at: at, char: char)
            let row = nextClass(text, &at) * words
            next.removeAll(keepingCapacity: true)
            for p in live {
                for w in 0..<words {
                    forEachBit(targets[p.state * words + w] & reads[row + w]) { bit in
                        var q = Path(state: w * 64 + bit, last: p.last)
                        if let between {
                            let e = between[p.state * states + q.state]
                            if e != 0 { q.last = crossed.add(e, place, after: p.last) }
                        }
                        next.append(q)
                    }
                }
            }
            if next.isEmpty { return false }
            swap(&live, &next)
            char += 1
            if crossed.isLong {
                var ends = live.map(\.last)
                crossed.compact(&ends)
                for i in live.indices { live[i].last = ends[i] }
            }
        }
        guard let end = live.first(where: { final[$0.state >> 6] & (1 << UInt64($0.state & 63)) != 0 }) else {
            return false
        }
        if let atEnd { note(atEnd[end.state], TextMark(at: at, char: char), marks) }
        crossed.forEach(from: end.last) { note($0, $1, marks) }
        return true
    }
}

/// The places where the live paths of a match crossed tags: a path keeps its
/// last one, and shares those before with other paths. A path crosses each
/// tag twice at most, so what live paths need is bounded, however long the
/// text is; the rest is dropped from time to time.
struct Crossings {
    private struct Crossing {
        /// The one before on the path, or -1.
        var before: Int32
        let events: Int32
        let at: TextMark
    }

    private var list: [Crossing] = []
    private var limit = 1024

    /// How many are kept.
    var count: Int { list.count }

    /// Whether it is time to drop what no path needs.
    var isLong: Bool { list.count > limit }

    mutating func add(_ events: Int32, _ at: TextMark, after before: Int32) -> Int32 {
        list.append(Crossing(before: before, events: events, at: at))
        return Int32(list.count - 1)
    }

    /// Keeps what leads to `ends`, and gives their places after that.
    mutating func compact(_ ends: inout [Int32]) {
        var moved = [Int32](repeating: -1, count: list.count)
        for end in ends {
            var i = end
            while i >= 0, moved[Int(i)] < 0 {
                moved[Int(i)] = 0
                i = list[Int(i)].before
            }
        }
        var kept: [Crossing] = []
        for (i, var c) in list.enumerated() where moved[i] == 0 {
            if c.before >= 0 { c.before = moved[Int(c.before)] }  // it comes before this one
            moved[i] = Int32(kept.count)
            kept.append(c)
        }
        ends = ends.map { $0 < 0 ? $0 : moved[Int($0)] }
        list = kept
        limit = max(1024, 2 * kept.count)
    }

    func forEach(from last: Int32, _ body: (Int32, TextMark) -> Void) {
        var i = last
        while i >= 0 {
            body(list[Int(i)].events, list[Int(i)].at)
            i = list[Int(i)].before
        }
    }
}
