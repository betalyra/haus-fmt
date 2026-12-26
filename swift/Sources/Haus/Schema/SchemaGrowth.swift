// Generic types whose instances could grow without bound (spec §9.10), and
// the parts of a graph that lead back to themselves.

extension SchemaGraph {
    /// Checks the expansive-cycle rule: draw an edge from each parameter `a`
    /// of a definition `A` that occurs in the argument tᵢ of a reference
    /// `B t₁ … tₙ` in the body of `A` to the i-th parameter of `B`, expanding
    /// unless tᵢ is `a` itself; an expanding edge on a cycle could make
    /// instances that grow without bound (`type T a = < X (T (Pair a a)) >`).
    ///
    /// Drawn in linear time: an argument in which several parameters occur
    /// gets a vertex of its own that they lead to, and its edge stands for
    /// the edges of all of them. Paths between parameters, and so cycles, are
    /// the same.
    func checkGrowth() throws(LoadFailure) {
        var first: [Int32] = []  // the vertex of each definition's first parameter
        var owner: [Int32] = []
        for d in defs.indices {
            first.append(Int32(owner.count))
            owner += Array(repeating: Int32(d), count: defs[d].source.params.count)
        }
        guard !owner.isEmpty else { return }
        var edges = [[Int32]](repeating: [], count: owner.count)
        /// Arguments that aren't a parameter themselves.
        var passes: [(from: Int32, to: Int32, node: Int32)] = []
        /// Where the parameters in each node lead; -1 for none.
        var vertex = [Int32](repeating: -1, count: nodes.count)
        for n in nodes.indices {
            let node = nodes[n]
            try step(1 + node.args.count + node.members.count, node.def)
            var v: Int32 = -1
            var joined = false
            func join(_ k: Int32) {
                let w = vertex[Int(k)]
                if w < 0 || w == v { return }
                if v < 0 {
                    v = w
                } else if joined {
                    edges[Int(w)].append(v)
                } else {
                    let both = Int32(edges.count)
                    edges.append([])
                    edges[Int(v)].append(both)
                    edges[Int(w)].append(both)
                    (v, joined) = (both, true)
                }
            }
            if case .param(let p) = node.kind { v = first[Int(node.def)] + p }
            for i in node.args {
                let a = arguments[Int(i)]
                join(a)
                guard case .named(let d) = node.kind, vertex[Int(a)] >= 0 else { continue }
                let to = first[Int(d)] + (i - node.args.lowerBound)
                edges[Int(vertex[Int(a)])].append(to)
                if case .param = nodes[Int(a)].kind { continue }
                passes.append((vertex[Int(a)], to, Int32(n)))
            }
            for m in node.members {
                for i in members[Int(m)].args { join(arguments[Int(i)]) }
            }
            vertex[n] = v
        }
        try step(edges.reduce(edges.count) { $0 + $1.count }, Int32(owner[0]))
        let component = components(edges)
        for p in passes where component[Int(p.from)] == component[Int(p.to)] {
            let node = nodes[Int(p.node)]
            throw fail(
                node.def, node.pos, .growingRecursion, growing(edges, component, owner, first, from: p.from, to: p.to))
        }
    }

    /// The message for a parameter that leads to the vertex `from` and is
    /// passed on, inside a bigger type, to the parameter with the vertex `to`.
    private func growing(
        _ edges: [[Int32]], _ component: [Int32], _ owner: [Int32], _ first: [Int32], from: Int32, to: Int32
    ) -> String {
        // The last parameter on the way is the one passed on: from it, `from` is reached in one step.
        let params = shortestWay(edges, component, from: to, to: from).filter { $0 < owner.count }
        let a = params.last ?? to
        let of = owner[Int(a)]
        let param = quoteForMessage(defs[Int(of)].source.params[Int(a - first[Int(of)])])
        if a == to {
            return "\(name(of)) passes its parameter \(param) to itself inside a bigger type: instances could grow "
                + "without bound"
        }
        let target = of == owner[Int(to)] ? "itself" : name(owner[Int(to)])
        var shown = ([a] + params.prefix(params.count > 8 ? 6 : 8)).map { name(owner[Int($0)]) }
        if params.count > 8 { shown += ["…", name(of)] }
        return "\(name(of)) passes its parameter \(param) to \(target) inside a bigger type, and it comes back "
            + "(\(shown.joined(separator: " → "))): instances could grow without bound"
    }
}

/// A shortest way between two vertices of one component, both ends included.
private func shortestWay(_ edges: [[Int32]], _ component: [Int32], from: Int32, to: Int32) -> [Int32] {
    var before: [Int32: Int32] = [from: -1]
    var queue = [from]
    var next = 0
    while next < queue.count, queue[next] != to {
        for w in edges[Int(queue[next])] where before[w] == nil && component[Int(w)] == component[Int(from)] {
            before[w] = queue[next]
            queue.append(w)
        }
        next += 1
    }
    var way: [Int32] = []
    var v = to
    while v >= 0 {
        way.append(v)
        v = before[v] ?? -1
    }
    return way.reversed()
}

/// The strongly connected component of each vertex of a graph, the edges of
/// vertex v in `edges[v]` (Tarjan's algorithm, with a stack of its own rather
/// than recursion). An edge between two components leads to the smaller number.
func components(_ edges: [[Int32]]) -> [Int32] {
    let n = edges.count
    var index = [Int32](repeating: -1, count: n)
    var low = [Int32](repeating: 0, count: n)
    var component = [Int32](repeating: -1, count: n)
    var stack: [Int32] = []
    var work: [(vertex: Int32, next: Int)] = []
    var visited: Int32 = 0
    var count: Int32 = 0
    func visit(_ v: Int32) {
        (index[Int(v)], low[Int(v)]) = (visited, visited)
        visited += 1
        stack.append(v)
        work.append((v, 0))
    }
    for start in 0..<n where index[start] < 0 {
        visit(Int32(start))
        while let (vertex, next) = work.last {
            let v = Int(vertex)
            if next < edges[v].count {
                let w = edges[v][next]
                work[work.count - 1].next += 1
                if index[Int(w)] < 0 {
                    visit(w)
                } else if component[Int(w)] < 0 {
                    low[v] = min(low[v], index[Int(w)])
                }
                continue
            }
            work.removeLast()
            if let parent = work.last?.vertex { low[Int(parent)] = min(low[Int(parent)], low[v]) }
            guard low[v] == index[v] else { continue }
            while let w = stack.popLast() {
                component[Int(w)] = count
                if w == vertex { break }
            }
            count += 1
        }
    }
    return component
}
