// The limits fuzzer's mode (fuzz/README.md, "Limits"), `swift-runner --limits FILE`:
// a case a line, `DEPTH NUMBERLENGTH EXPONENT TEXTLENGTH KIND HEX`, each with
// limits of its own (spec §7). KIND says what is done with the bytes: `parse`
// (one value), `stream` (in pieces), `json-read` and `json-lines`
// (self-describing JSON), `json-import`, or `write`: parsed with the default
// limits, then encoded as an `Any` with the case's. It prints `ok` and the
// canonical forms, a comma between two, or `err PLACE CODE REASON`, PLACE
// being LINE:COLUMN for haus text, else the path, and after it `:LINE:COLUMN`
// where the error has one.
import Haus

func limitsLine() -> (String) -> String {
    guard let anything = try? HausSchema(parsing: "type A = Any").type("A") else { fail("no type A") }
    var i = -1
    return { line in
        i += 1
        return limited(line, i, anything)
    }
}

private func limited(_ line: String, _ i: Int, _ anything: SchemaType) -> String {
    let parts = line.split(separator: " ", omittingEmptySubsequences: false)
    let numbers = parts.prefix(4).compactMap { Int($0) }
    guard parts.count == 6, numbers.count == 4 else { return "crash bad line" }
    let limits = Limits(
        maxDepth: numbers[0], maxNumberLength: numbers[1], maxExponent: numbers[2], maxTextLength: numbers[3])
    let bytes = unhex(parts[5])
    do throws(HausError) {
        let values = try limitedValues(String(parts[4]), bytes, i, limits, anything)
        return "ok " + values.map(canonical).joined(separator: ",")
    } catch {
        let at = error.position.map { "\($0.line):\($0.column)" }
        let isText = parts[4] == "parse" || parts[4] == "stream"
        let place = isText ? at ?? "0:0" : (error.path ?? "$") + (at.map { ":" + $0 } ?? "")
        return "err \(place) \(error.code.rawValue) \(error.message)"
    }
}

private func limitedValues(
    _ kind: String, _ bytes: [UInt8], _ i: Int, _ limits: Limits, _ anything: SchemaType
) throws(HausError) -> [HausValue] {
    switch kind {
    case "parse": return [try parse(bytes: bytes, limits: limits)]
    case "stream":
        var reader = StreamReader(limits: limits)
        var values: [HausValue] = []
        for piece in pieces(bytes, i) {
            reader.push(piece)
            while let v = try reader.next() { values.append(v) }
        }
        reader.finish()
        while let v = try reader.next() { values.append(v) }
        return values
    case "json-read": return [try fromHausJSON(bytes: bytes, limits: limits)]
    case "json-import": return [try importJSON(bytes: bytes, limits: limits)]
    case "json-lines": return try fromHausJSONLines(bytes: bytes, limits: limits)
    case "write": return [try anything.encode(parse(bytes: bytes), limits: limits)]
    default: fail("unknown kind \(kind)")
    }
}

/// The pieces of case `i` (`chunks`), or pieces of 64 KiB of a long text.
private func pieces(_ bytes: [UInt8], _ i: Int) -> [ArraySlice<UInt8>] {
    guard bytes.count > 1 << 20 else { return chunks(bytes, i) }
    return stride(from: 0, to: bytes.count, by: 1 << 16).map { bytes[$0..<min(bytes.count, $0 + 1 << 16)] }
}
