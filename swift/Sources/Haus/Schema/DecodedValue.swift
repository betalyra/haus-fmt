/// A value decoded with a schema (spec §15): the value an encoder writes
/// back, in which every value of a `Secret` type stays hidden. A secret is no
/// haus value, so a ``HausValue`` holds none: the canonical form, the hash,
/// comparing and the writers take the value only when it holds no secret
/// (``value``), or when the program reveals its secrets (``reveal()``).
///
/// ```swift
/// let decoded = try schema.type("Account").decode(parse(#"{ user: "ada", key: "sk-123" }"#))
/// print(decoded)                    // { user: "ada", key: <redacted> }
/// decoded["user"]?.value            // "ada"
/// decoded["key"]?.reveal()          // "sk-123"
/// ```
///
/// To write it back with its secrets, encode it with the option that says so:
/// `type.encode(decoded, revealSecrets: true)`.
public struct DecodedValue: Sendable {
    /// The value, its secrets in full.
    let held: HausValue
    /// Its type, which says where its secrets are; nil for a part without
    /// one (of an `Any` or an unknown value), which has none.
    let node: SchemaNode?
    /// The schema's types, which `node` is one of.
    let types: SchemaTypes

    /// The value, or nil when it holds a secret.
    public var value: HausValue? { hasSecrets ? nil : held }

    /// The value with every secret in it, in full: what the canonical form,
    /// the hash and the writers take. Call it only where the secrets may be
    /// seen.
    public func reveal() -> HausValue { held }

    /// Whether a secret is inside, or it is one.
    public var hasSecrets: Bool {
        var found = false
        forEachSecret { _ in
            found = true
            return false
        }
        return found
    }

    /// The places of the secrets inside (spec §15 paths: `$.key`,
    /// `$.vault["a"]`). They name the secrets, and show nothing of them.
    public var secretPaths: [String] {
        var paths: [String] = []
        forEachSecret { path in
            paths.append(pathString(path))
            return true
        }
        return paths
    }

    /// The field `key` of a record or a variant whose one argument is a
    /// record (`Tag { … }`); nil otherwise, and for a secret, which shows
    /// nothing of itself.
    public subscript(key: String) -> DecodedValue? {
        guard !Self.isSecret(node), let record = Self.record(held, node), let value = record.fields[key] else {
            return nil
        }
        return DecodedValue(held: value, node: record.type(key), types: types)
    }

    /// The element at `index` of an array, or argument of a variant; nil if
    /// there is none, and for a secret.
    public subscript(index: Int) -> DecodedValue? {
        guard !Self.isSecret(node), let value = held[index] else { return nil }
        return DecodedValue(held: value, node: Self.itemType(index, of: held, node), types: types)
    }

    // ── the parts and their types ───────────────────────────────

    private static func isSecret(_ node: SchemaNode?) -> Bool {
        if case .secret? = node?.resolved.kind { true } else { false }
    }

    /// The fields of a record, or of the one record argument of a variant.
    private struct Fields {
        let fields: HausRecord
        /// The type that has them.
        let kind: SchemaNode.Kind?
        /// The path from the value to them.
        let path: [PathStep]

        func type(_ key: String) -> SchemaNode? {
            switch kind {
            case .map(let element)?: element
            case .record(let shape)?: shape.field(key)?.type
            default: nil
            }
        }
    }

    /// The fields of `v`; nil if it has none, or they are a secret.
    private static func record(_ v: HausValue, _ node: SchemaNode?) -> Fields? {
        switch v {
        case .record(let r):
            return Fields(fields: r, kind: node?.resolved.kind, path: [])
        case .variant(let tag, let args) where args.count == 1:
            guard case .record(let r) = args[0] else { return nil }
            if case .variant(let shape)? = node?.resolved.kind, let record = shape.caseOf(tag.name)?.record {
                return Fields(fields: r, kind: .record(record), path: [])
            }
            let type = itemType(0, of: v, node)
            return isSecret(type) ? nil : Fields(fields: r, kind: type?.resolved.kind, path: [.index(0)])
        default:
            return nil
        }
    }

    /// The type of the item at `i` of `v`, an array or a variant.
    private static func itemType(_ i: Int, of v: HausValue, _ node: SchemaNode?) -> SchemaNode? {
        switch (node?.resolved.kind, v) {
        case (.array(let element)?, .array), (.maybe(let element)?, .variant): return element
        case (.variant(let shape)?, .variant(let tag, _)):
            switch shape.caseOf(tag.name)?.payload {
            case .positional(let items)?: return items.indices.contains(i) ? items[i] : nil
            case .named(let record)?: return record
            default: return nil
            }
        default: return nil
        }
    }

    private struct Part {
        let path: [PathStep]
        let key: String?
        let value: HausValue
        let node: SchemaNode?
    }

    /// The container that `v` is, and its parts; nil for a value without any.
    private static func parts(_ v: HausValue, _ node: SchemaNode?) -> (opening: Opening, parts: [Part])? {
        if let record = record(v, node) {
            let parts = record.fields.fields.map { key, x in
                Part(path: record.path + [.key(key)], key: key, value: x, node: record.type(key))
            }
            let opening: Opening =
                if case .variant(let tag, _) = v {
                    .recordPayload(tag: tag, empty: parts.isEmpty)
                } else {
                    .record(empty: parts.isEmpty)
                }
            return (opening, parts)
        }
        let (opening, items): (Opening, [HausValue])
        switch v {
        case .array(let array): (opening, items) = (.array, array.elements)
        case .variant(let tag, let args) where !args.isEmpty: (opening, items) = (.payload(tag: tag), args.elements)
        default: return nil
        }
        let parts = items.enumerated().map { i, x in
            Part(path: [.index(i)], key: nil, value: x, node: itemType(i, of: v, node))
        }
        return (opening, parts)
    }

    /// Calls `body` with the path of each secret, until it returns false. It
    /// doesn't recurse.
    private func forEachSecret(_ body: ([PathStep]) -> Bool) {
        var pending = [Part(path: [], key: nil, value: held, node: node)]
        while let part = pending.popLast() {
            if Self.isSecret(part.node) {
                guard body(part.path) else { return }
            } else if part.node?.holdsSecret == true, let (_, parts) = Self.parts(part.value, part.node) {
                pending += parts.reversed().map {
                    Part(path: part.path + $0.path, key: nil, value: $0.value, node: $0.node)
                }
            }
        }
    }
}

extension DecodedValue: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// The value in the compact layout (spec §11), each secret as `<redacted>`.
    public var description: String {
        /// What is still to write, the next last.
        enum Piece {
            case value(HausValue, SchemaNode?)
            case key(String)
            case separator
            case close(Opening)
        }
        return Output.text { out in
            let spelling = HausSpelling.compact
            var pending = [Piece.value(held, node)]
            while let piece = pending.popLast() {
                switch piece {
                case .key(let key): spelling.key(key, to: &out)
                case .separator: spelling.separator(to: &out)
                case .close(let opening): spelling.close(opening, to: &out)
                case .value(let v, let node):
                    if Self.isSecret(node) {
                        out.text(redacted)
                    } else if node?.holdsSecret == true, let (opening, parts) = Self.parts(v, node) {
                        spelling.open(opening, to: &out)
                        pending.append(.close(opening))
                        for (i, part) in parts.enumerated().reversed() {
                            pending.append(.value(part.value, part.node))
                            if let key = part.key { pending.append(.key(key)) }
                            if i > 0 { pending.append(.separator) }
                        }
                    } else {
                        write(v, spelling, to: &out)
                    }
                }
            }
        }
    }

    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}
