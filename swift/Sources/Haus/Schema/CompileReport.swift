// The compile report (test-suite/rules/formats.md, Appendix B): what a schema costs to load
// and its rules to check, for comparing two implementations. It reads the
// numbers off the schema: nothing is counted again for it.

extension SchemaLoader {
    /// The lines of the report, sorted by their bytes.
    func compileReport() -> [String] {
        var lines = ["cost \(cost.total) \(cost.entries) \(cost.pairs)"]
        for (u, unit) in units.enumerated() where !unit.isStandard {
            var operations = [Int](repeating: 0, count: unit.file.types.count)
            for rule in rules[u].rules {
                let id = graph.defs[graph.firstOf[u] + rule.place].id
                var uses = 0
                for c in rule.clauses {
                    operations[rule.place] = max(operations[rule.place], c.operations)
                    for n in c.names {
                        lines.append("argument \(id) \(c.tag ?? "-") \(c.tag == nil ? "-" : c.path(n)) \(n.total)")
                    }
                    for use in c.uses {
                        lines.append(use.line(id, uses))
                        uses += 1
                    }
                }
            }
            for (name, use) in rules[u].patterns { lines.append(use.line("\(unit.id)#\(name)", 0)) }
            for (d, operations) in operations.enumerated() {
                let def = graph.defs[graph.firstOf[u] + d]
                lines.append("type \(def.id) \(def.entries) \(operations)")
            }
        }
        return lines.sorted(by: precedes)
    }
}

extension PatternUse {
    fileprivate func line(_ id: String, _ k: Int) -> String {
        "use \(id) \(k) \(nodes) \(positions) \(runs) \(width)"
    }
}

extension ClauseCertificate {
    /// Where the argument of a name is, from the value.
    fileprivate func path(_ n: Name) -> String {
        var steps = [n.arg]
        var of = n.of
        while of > 0 {
            steps.append(nests[of - 1].arg)
            of = nests[of - 1].of
        }
        return "$" + steps.reversed().map { "[\($0)]" }.joined()
    }
}
