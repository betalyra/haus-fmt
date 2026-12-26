/// Checks a value against limits (spec §7): that a reader with them reads it
/// back when it is written. A value is within the limits it was built with,
/// so this matters for one that was parsed or built with larger limits, and
/// for a ``HausValue/string(_:)``, ``HausValue/bytes(_:)`` or variant on its
/// own, which no container has measured. It checks the length
/// (`text-too-long`, at `$`), each number (`number-too-long`,
/// `exponent-too-large`) and the nesting (`nesting-too-deep`; a record
/// payload, `Tag { … }`, counts one level, and an empty container a level).
/// The error's ``HausError/path`` says where the problem is, such as
/// `$.items[2]`.
public func checkValue(_ value: HausValue, limits: Limits = Limits()) throws(HausError) {
    let limits = try limits.checked()
    // Before the walk, whose work the length bounds.
    try value.extent.checkLength(limits, path: "$")
    try checkParts(value, limits, depth: 0, path: [])
}

/// Checks the numbers and the nesting of a value inside containers `depth`
/// levels deep, at `path`. It doesn't recurse.
func checkParts(
    _ value: HausValue, _ limits: Limits, depth: Int, path: @autoclosure () -> [PathStep]
) throws(HausError) {
    var stack: [WalkFrame] = []
    func fail(_ code: HausError.Code, _ message: String) -> HausError {
        // The item each container is at.
        let steps = stack.map { frame -> PathStep in
            frame.fields.isEmpty ? .index(frame.next - 1) : .key(frame.fields[frame.next - 1].key)
        }
        return HausError(code, message, path: pathString(path() + steps))
    }
    var current = value
    while true {
        if let frame = WalkFrame(current) {
            guard depth + stack.count < limits.maxDepth else {
                throw fail(.nestingTooDeep, "nesting deeper than the limit of \(limits.maxDepth)")
            }
            stack.append(frame)
        } else if case .number(let n) = current, let (code, message) = numberLimitError(n.literal, limits) {
            throw fail(code, message)
        }
        while let frame = stack.last, frame.next == frame.count { stack.removeLast() }
        guard let top = stack.indices.last else { return }
        let i = stack[top].next
        stack[top].next = i + 1
        current = stack[top].fields.isEmpty ? stack[top].values[i] : stack[top].fields[i].value
    }
}

/// The error of a normalized number literal over the number limits (spec
/// §7): its code and message, or nil.
func numberLimitError(_ literal: String, _ limits: Limits) -> (HausError.Code, String)? {
    let text = literal.utf8
    if text.count > limits.maxNumberLength {
        return (
            .numberTooLong, "a number of \(text.count) characters, more than the limit of \(limits.maxNumberLength)"
        )
    }
    let isInRange = withUTF8(literal) { b in
        guard let e = b.firstIndex(of: ASCII.e) else { return true }
        return isWithin(b[(e + 1)...].drop { $0 == ASCII.minus }, limits.maxExponent)
    }
    return isInRange ? nil : (.exponentTooLarge, "an exponent larger than the limit of \(limits.maxExponent)")
}

/// Whether the integer of these decimal digits is at most `limit`.
func isWithin(_ digits: some Sequence<UInt8>, _ limit: Int) -> Bool {
    var value = 0
    for digit in digits {
        let (tens, overflow) = value.multipliedReportingOverflow(by: 10)
        let (sum, carry) = tens.addingReportingOverflow(Int(digit - ASCII.zero))
        guard !overflow, !carry, sum <= limit else { return false }
        value = sum
    }
    return true
}
