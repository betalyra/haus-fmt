import Foundation
import Haus

/// What stops the benchmark: a wrong setting, a missing file, a check that failed.
struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// Runs `body`; an error of haus or Foundation says what was being done.
func about<T>(_ what: String, _ body: () throws -> T) throws -> T {
    do { return try body() } catch let e as Failure { throw e } catch { throw Failure("\(what): \(error)") }
}

/// A file's text, checked as UTF-8.
func readText(_ url: URL) throws -> String {
    guard let text = String(data: try about(url.path) { try Data(contentsOf: url) }, encoding: .utf8) else {
        throw Failure("\(url.path): not UTF-8")
    }
    return text
}

/// `gh-archive` is not measured: public GitHub events with user names in them (personal data).
let excluded = "gh-archive"

/// The settings, from the environment (`HAUS_BENCH_*`, ../../README.md): the other languages' names.
struct Settings {
    struct Options: Encodable {
        var time_ms = 3000
        var warmup_ms = 1000
        var quick = false
    }

    /// bench/, from this file's place.
    static let bench = URL(fileURLWithPath: #filePath).appendingPathComponent("../../../../..").standardizedFileURL

    let out: URL
    let sources: [String]
    let options: Options
    /// Only these tasks (by id); no results are written.
    let tasks: Set<String>?
    /// Results as `speed-swift.<tag>.json`: for comparing two builds.
    let tag: String?

    init(environment env: [String: String]) throws {
        func list(_ name: String) -> [String]? { env[name]?.split(separator: ",").map(String.init) }
        func milliseconds(_ name: String) throws -> Int? {
            guard let text = env[name] else { return nil }
            guard let n = Int(text), n > 0 else { throw Failure("\(name): not a number of milliseconds: \(text)") }
            return n
        }
        out = env["HAUS_BENCH_OUT"].map { URL(fileURLWithPath: $0) } ?? Self.bench.appendingPathComponent(".out")
        let all = try Self.manifestSources()
        sources = list("HAUS_BENCH_SOURCES") ?? all.filter { $0 != excluded }
        for name in sources {
            if name == excluded { throw Failure("\(name) is not measured: personal data") }
            if !all.contains(name) { throw Failure("no corpus source \(name) in sources.haus") }
        }
        let quick = !["", "0"].contains(env["HAUS_BENCH_QUICK"] ?? "")
        var options = quick ? Options(time_ms: 300, warmup_ms: 100, quick: true) : Options()
        options.time_ms = try milliseconds("HAUS_BENCH_TIME_MS") ?? options.time_ms
        options.warmup_ms = try milliseconds("HAUS_BENCH_WARMUP_MS") ?? options.warmup_ms
        self.options = options
        tasks = list("HAUS_BENCH_TASKS").map(Set.init)
        tag = env["HAUS_BENCH_TAG"]
    }

    /// The names of the corpus sources in the manifest, in its order.
    private static func manifestSources() throws -> [String] {
        let url = bench.appendingPathComponent("sources.haus")
        let manifest = try about(url.path) { try parse(readText(url)) }
        return try manifest.items("corpus", of: url).map { try $0.text("name", of: url) }
    }
}

/// The fields of the manifest and of a corpus's index.
extension HausValue {
    func text(_ key: String, of url: URL) throws -> String {
        guard case .string(let text)? = self[key] else { throw Failure("\(url.path): no string \(key)") }
        return text
    }

    func items(_ key: String, of url: URL) throws -> [HausValue] {
        guard case .array(let items)? = self[key] else { throw Failure("\(url.path): no array \(key)") }
        return Array(items)
    }
}
