/// Decides, for every `Maybe` of a schema of `count` types, whether its
/// schema-based JSON writes `None` as `null` (spec §16.3): when its item's
/// JSON can't be `null`, and it doesn't reach itself through `Maybe`,
/// `Secret` and names only (`type T = Maybe T`). A `Maybe` is identified by
/// where it is written; each is looked at once.
func markJSONNull(_ maybes: [SchemaNode], count: Int) {
    enum State { case new, busy, done }
    var state = [State](repeating: .new, count: count)
    for maybe in maybes {
        var way: [SchemaNode] = []
        var at: SchemaNode? = maybe
        while let m = at, state[Int(m.id)] == .new {
            state[Int(m.id)] = .busy
            way.append(m)
            at = itemMaybe(m)
        }
        if let m = at, state[Int(m.id)] == .busy {
            // It reaches itself, and so do all from it on.
            while let last = way.popLast() {
                state[Int(last.id)] = .done
                if last === m { break }
            }
        }
        while let m = way.popLast() {
            m.jsonNull = !(at?.jsonNull ?? false)
            state[Int(m.id)] = .done
            at = m
        }
    }
}

/// The `Maybe` that the item of a `Maybe` is, directly or through names and
/// `Secret`; nil if it is none.
private func itemMaybe(_ maybe: SchemaNode) -> SchemaNode? {
    var t = maybe.element?.resolved
    while case .secret(let item)? = t?.kind { t = item.resolved }  // at most maxSecrets
    if case .maybe? = t?.kind { return t }
    return nil
}
