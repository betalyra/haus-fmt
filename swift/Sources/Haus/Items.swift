// The items of arrays and variants, with what every container records when
// it is built (spec §7, "Values built in code"): how deep it is, and how many
// values it is written as. So the limits are checked where a value is built,
// with one addition per part, and never when it is used, however often its
// parts are shared.

/// The depth and size of a value (spec §7), as a container that holds it counts them.
struct Extent: Sendable, Equatable {
    /// The values it is written as: itself and all in it, a shared part as
    /// often as it is written. It stops counting at `UInt32.max`, which is
    /// above the limit.
    private(set) var size: UInt32
    /// Its levels of nesting. Two bytes, so that a ``HausValue`` keeps its size.
    private(set) var depth: UInt16

    /// One value and no level: a value that isn't a container, or a container
    /// before its parts are counted.
    static let one = Extent(size: 1, depth: 0)

    /// A container's own value and these parts of it, not yet a ``level``.
    init(parts: [HausValue]) {
        self = .one
        // By index in a buffer: a copy of each part would count references.
        parts.withUnsafeBufferPointer { for i in $0.indices { add($0[i]) } }
    }

    private init(size: UInt32, depth: UInt16) {
        self.size = size
        self.depth = depth
    }

    /// Counts a part of the container.
    @inline(__always)
    mutating func add(_ part: borrowing HausValue) {
        let part = part.extent
        let (sum, overflow) = size.addingReportingOverflow(part.size)
        size = overflow ? .max : sum
        depth = max(depth, part.depth)
    }

    /// The extent of a container of the parts counted: a level more.
    var level: Extent { Extent(size: size, depth: depth == .max ? .max : depth + 1) }

    /// Fails if a container is over the default limits (`nesting-too-deep`,
    /// `too-many-nodes`).
    func check() throws(HausError) {
        if depth > Limits.standard.maxDepth {
            throw HausError(
                .nestingTooDeep, "nesting deeper than the limit of \(Limits.standard.maxDepth)")
        }
        if size > Limits.standard.maxNodes {
            throw HausError(
                .tooManyNodes,
                "a value written as more than the limit of \(Limits.standard.maxNodes) values (a part counts as often as it is written)"
            )
        }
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

    /// Its depth and size, recorded when its containers were built.
    var extent: Extent {
        switch self {
        case .number, .string, .bytes: return .one
        case .array(let items): return items.extent
        case .record(let r): return r.extent
        case .variant(_, let args): return args.extent
        case .secret(let s):
            // The value it hides, which is no level of its own.
            var value = s.reveal()
            while case .secret(let inner) = value { value = inner.reveal() }
            return value.extent
        }
    }
}

/// The elements of an array of haus: a collection of ``HausValue``s, whose
/// ``elements`` are a Swift array.
///
/// It is within the default limits of spec §7 when it is built (at most 256
/// levels, and 64 Mi values written, a part that stands in several places
/// counting in each), so that using it takes no more work than writing it.
public struct HausArray: RandomAccessCollection, Sendable, Hashable {
    /// The elements, in order.
    public let elements: [HausValue]
    let extent: Extent

    /// An array of the elements, in order. It fails with `nesting-too-deep`
    /// or `too-many-nodes` for one over the default limits.
    public init(_ elements: [HausValue]) throws(HausError) {
        self.init(unchecked: elements)
        try extent.check()
    }

    /// See ``HausValue/unchecked(_:)``. `parts` is `Extent(parts: elements)`,
    /// for a caller that counted the elements already.
    init(unchecked elements: [HausValue], parts: Extent? = nil) {
        self.elements = elements
        extent = (parts ?? Extent(parts: elements)).level
    }

    public var startIndex: Int { elements.startIndex }
    public var endIndex: Int { elements.endIndex }
    public subscript(position: Int) -> HausValue { elements[position] }

    public static func == (a: HausArray, b: HausArray) -> Bool { HausValue.array(a) == .array(b) }
    public func hash(into hasher: inout Hasher) { HausValue.array(self).hash(into: &hasher) }
}

/// The arguments of a variant: none for a tag alone, one record for
/// `Tag { … }`. A collection of ``HausValue``s, within the default limits as a
/// ``HausArray`` is.
public struct HausArguments: RandomAccessCollection, Sendable, Hashable {
    /// The arguments, in order.
    public let elements: [HausValue]
    /// The extent of the variant.
    let extent: Extent

    /// The arguments of a variant, in order. It fails with
    /// `nesting-too-deep` or `too-many-nodes` if the variant would be over
    /// the default limits.
    public init(_ elements: [HausValue]) throws(HausError) {
        self.init(unchecked: elements)
        try extent.check()
    }

    /// See ``HausValue/unchecked(_:_:)``. `parts` is `Extent(parts: elements)`,
    /// for a caller that counted the arguments already.
    init(unchecked elements: [HausValue], parts: Extent? = nil) {
        self.elements = elements
        let parts = parts ?? Extent(parts: elements)
        // A tag alone is no level, and `Tag { … }` one, the record's (spec §7).
        switch elements.first {
        case nil: extent = parts
        case .record? where elements.count == 1: extent = parts
        default: extent = parts.level
        }
    }

    public var startIndex: Int { elements.startIndex }
    public var endIndex: Int { elements.endIndex }
    public subscript(position: Int) -> HausValue { elements[position] }

    public static func == (a: HausArguments, b: HausArguments) -> Bool {
        HausValue.unchecked(a.elements) == .unchecked(b.elements)
    }
    public func hash(into hasher: inout Hasher) { hashItems(elements, into: &hasher, levels: HausValue.hashedLevels) }
}

/// The items of an array or variant being read, for the parsers, whose
/// limits are checked as they read: each item is counted as it is added, not
/// all of them again at the end.
struct ItemsBuilder {
    private(set) var items: [HausValue] = []
    private var parts = Extent.one

    @inline(__always)
    mutating func append(_ v: HausValue) {
        parts.add(v)
        items.append(v)
    }

    var array: HausValue { .array(HausArray(unchecked: items, parts: parts)) }

    func variant(_ tag: HausTag) -> HausValue { .variant(tag, HausArguments(unchecked: items, parts: parts)) }
}
