// Warnings about schema files (spec §14): the first ones by file and place
// are kept, the rest only counted, and their places are found in one pass
// over each file.

extension Array {
    /// The first index whose element satisfies `belongs`, for a predicate
    /// false on a prefix of the array and true on the rest.
    func partitioningIndex(where belongs: (Element) -> Bool) -> Int {
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high) / 2
            if belongs(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

/// The most warnings a schema gives, all its files together (spec §14).
let maxWarnings = 200

/// A warning at an offset of a schema file.
private struct Notice {
    let unit: Int
    let pos: Int
    let code: HausError.Code
    var message = ""

    func comes(before other: Notice) -> Bool { (unit, pos) < (other.unit, other.pos) }
}

/// The warnings about a schema's files. Nothing is made for one past the
/// first ``maxWarnings``.
struct Notices {
    /// Sorted by file and place; those of one place in the order they were found.
    private var kept: [Notice] = []
    private(set) var found = 0

    /// How many warnings aren't kept.
    var leftOut: Int { found - kept.count }

    mutating func add(_ unit: Int, _ pos: Int, _ code: HausError.Code, _ message: () -> String) {
        found += 1
        var notice = Notice(unit: unit, pos: pos, code: code)
        let at = kept.partitioningIndex { notice.comes(before: $0) }
        guard at < maxWarnings else { return }
        notice.message = message()
        if kept.count == maxWarnings { kept.removeLast() }
        kept.insert(notice, at: at)
    }

    /// The warnings about a file, with their places in its text.
    func about(_ unit: Int, text: [UInt8]) -> [HausError] {
        var at = 0
        var place = SourcePosition(line: 1, column: 1)
        return kept.filter { $0.unit == unit }.map { notice in
            place = text[at...].withUnsafeBufferPointer { sourcePosition(of: notice.pos - at, in: $0, from: place) }
            at = notice.pos
            return HausError(notice.code, notice.message, position: place)
        }
    }
}
