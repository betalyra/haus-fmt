// The items of arrays and variants, with what every container records when
// it is built (spec §7.2): how deep it is, and how long it is written out. So
// the limits are checked where a value is built, with one addition per part,
// and never when it is used, however often its parts are shared.

/// The length and depth of a value (spec §7.2, §7.3).
struct Extent: Sendable, Equatable {
    /// The characters of its canonical form, a shared part as often as it is
    /// written. It stops counting at `UInt32.max`, which is over any limit.
    private(set) var length: UInt32
    /// Its levels of nesting. Two bytes, so that a ``HausValue`` keeps its size.
    private(set) var depth: UInt16

    /// No value: the arguments of a tag alone.
    static let none = Extent(length: 0, depth: 0)
    /// A container's opening bracket, before its parts are added.
    static let opening = Extent(length: 1, depth: 0)

    private init(length: UInt32, depth: UInt16) {
        self.length = length
        self.depth = depth
    }

    /// A value of `length` characters without parts.
    init(length: Int) { self.init(length: UInt32(clamping: length), depth: 0) }

    /// The opening of a container and these parts of it, not ``closed`` yet.
    init(parts: [HausValue]) {
        self = .opening
        // By index in a buffer: a copy of each part would count references.
        parts.withUnsafeBufferPointer { for i in $0.indices { add($0[i]) } }
    }

    @inline(__always)
    private mutating func lengthen(_ n: UInt32) {
        let (sum, overflow) = length.addingReportingOverflow(n)
        length = overflow ? .max : sum
    }

    /// Adds a part of the container, and the comma or closing bracket after it.
    @inline(__always)
    mutating func add(_ part: borrowing HausValue) {
        let part = part.extent
        lengthen(part.length)
        lengthen(1)
        depth = max(depth, part.depth)
    }

    /// Adds a key and its colon.
    @inline(__always)
    mutating func add(key: String) {
        lengthen(UInt32(clamping: keyLength(key)))
        lengthen(1)
    }

    /// The extent of a container of the parts added: a level more.
    var closed: Extent { Extent(length: max(length, 2), depth: depth == .max ? .max : depth + 1) }

    /// The extent of a variant with these arguments.
    func tagged(_ tag: HausTag) -> Extent {
        var extent = self
        extent.lengthen(UInt32(clamping: tag.name.utf8.count))
        return extent
    }

    /// Whether a value of this length is over the text limit. The comma and
    /// the line break that may follow it in a file count (spec §7.2).
    func isTooLong(_ limits: Limits) -> Bool {
        length == .max || Int64(length) + 2 > Int64(limits.maxTextLength)
    }

    /// Fails if a value built in code is over the limits (`nesting-too-deep`,
    /// `text-too-long`).
    func check(_ limits: Limits) throws(HausError) {
        if depth > limits.maxDepth {
            throw HausError(.nestingTooDeep, "nesting deeper than the limit of \(limits.maxDepth)")
        }
        try checkLength(limits, path: nil)
    }

    /// Fails with `text-too-long`, at `path`, for a value over the text limit.
    func checkLength(_ limits: Limits, path: String?) throws(HausError) {
        guard isTooLong(limits) else { return }
        throw HausError(
            .textTooLong,
            "a value of more than \(max(limits.maxTextLength, 2) - 2) characters written out, the text limit without the comma and the line break after it",
            path: path)
    }
}

extension HausValue {
    /// An array whose limits were checked, or are checked later: a parser's,
    /// or an encoder's with limits of its own.
    static func unchecked(_ elements: [HausValue]) -> HausValue { .array(HausArray(unchecked: elements)) }

    /// A variant whose limits were checked, or are checked later.
    static func unchecked(_ tag: HausTag, _ args: [HausValue]) -> HausValue {
        .variant(tag, HausArguments(unchecked: args))
    }

    /// Its length and depth: recorded in its containers, and counted here for
    /// a string.
    var extent: Extent {
        switch self {
        case .number(let n): return Extent(length: n.literal.utf8.count)
        case .string(let s): return Extent(length: quotedLength(s))
        // Two digits a byte, and x"".
        case .bytes(let b): return Extent(length: 2 * b.count + 3)
        case .array(let items): return items.extent
        case .record(let r): return r.extent
        case .variant(let tag, let args): return args.extent.tagged(tag)
        }
    }
}

/// The elements of an array of haus: a collection of ``HausValue``s, whose
/// ``elements`` are a Swift array.
///
/// It is within the limits of spec §7 when it is built (by default at most
/// 256 levels, and 16 Mi characters written out, a part that stands in several
/// places counting in each), so that using it takes no more work than writing
/// it.
public struct HausArray: RandomAccessCollection, Sendable, Hashable {
    /// The elements, in order.
    public let elements: [HausValue]
    let extent: Extent

    /// An array of the elements, in order. It fails with `nesting-too-deep`
    /// or `text-too-long` for one over the limits.
    public init(_ elements: [HausValue], limits: Limits = Limits()) throws(HausError) {
        self.init(unchecked: elements)
        try extent.check(limits.checked())
    }

    /// See ``HausValue/unchecked(_:)``. `parts` is `Extent(parts: elements)`,
    /// for a caller that counted the elements already.
    init(unchecked elements: [HausValue], parts: Extent? = nil) {
        self.elements = elements
        extent = (parts ?? Extent(parts: elements)).closed
    }

    public var startIndex: Int { elements.startIndex }
    public var endIndex: Int { elements.endIndex }
    public subscript(position: Int) -> HausValue { elements[position] }

    public static func == (a: HausArray, b: HausArray) -> Bool { HausValue.array(a) == .array(b) }
    public func hash(into hasher: inout Hasher) { HausValue.array(self).hash(into: &hasher) }
}

/// The arguments of a variant: none for a tag alone, one record for
/// `Tag { … }`. A collection of ``HausValue``s, within the limits as a
/// ``HausArray`` is.
public struct HausArguments: RandomAccessCollection, Sendable, Hashable {
    /// The arguments, in order.
    public let elements: [HausValue]
    /// The extent of the variant, without its tag.
    let extent: Extent

    /// The arguments of a variant, in order. It fails with
    /// `nesting-too-deep` or `text-too-long` if they are over the limits.
    public init(_ elements: [HausValue], limits: Limits = Limits()) throws(HausError) {
        self.init(unchecked: elements)
        try extent.check(limits.checked())
    }

    /// See ``HausValue/unchecked(_:_:)``. `parts` is `Extent(parts: elements)`,
    /// for a caller that counted the arguments already.
    init(unchecked elements: [HausValue], parts: Extent? = nil) {
        self.elements = elements
        if elements.isEmpty {
            extent = .none
        } else if elements.count == 1, case .record(let r) = elements[0] {
            extent = r.extent  // `Tag { … }`: the record is the payload's one level
        } else {
            extent = (parts ?? Extent(parts: elements)).closed
        }
    }

    public var startIndex: Int { elements.startIndex }
    public var endIndex: Int { elements.endIndex }
    public subscript(position: Int) -> HausValue { elements[position] }

    public static func == (a: HausArguments, b: HausArguments) -> Bool {
        HausArray(unchecked: a.elements, parts: .opening) == HausArray(unchecked: b.elements, parts: .opening)
    }
    public func hash(into hasher: inout Hasher) { hashItems(elements, into: &hasher, levels: HausValue.hashedLevels) }
}

/// The items of an array or variant being read, for the parsers, whose
/// limits are checked as they read: each item is counted as it is added, not
/// all of them again at the end.
struct ItemsBuilder {
    private(set) var items: [HausValue] = []
    private var parts = Extent.opening

    @inline(__always)
    mutating func append(_ v: consuming HausValue) {
        parts.add(v)
        items.append(v)
    }

    var array: HausValue { .array(HausArray(unchecked: items, parts: parts)) }

    func variant(_ tag: HausTag) -> HausValue { .variant(tag, HausArguments(unchecked: items, parts: parts)) }
}
