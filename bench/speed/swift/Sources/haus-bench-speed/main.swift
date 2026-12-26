// Speed of the haus Swift binding against Foundation's JSONSerialization, and
// JSONDecoder and JSONEncoder with the same Swift types (gen.ts), on
// the corpus `bench convert` exported (`bench/.out/<source>/corpus/`), the same
// documents every other language reads. The tasks, the checks before the timing
// and the settings are those of the other languages (../../README.md, "Speed
// (Swift)"). Results: `bench/.out/<source>/speed-swift.json`.
import Foundation

func bench(_ source: String, settings: Settings, machine: Machine) throws {
    let inputs = try Inputs(Corpus(source: source, out: settings.out))
    let all = try tasks(inputs)
    // Each task once, untimed: the same sum in every run of the benchmark.
    let checksum = try all.reduce(0) { try $0 + $1.run() }
    let ids = inputs.corpus.documents.map(\.id)

    print("\n\(source): \(machine.cpu), \(machine.runtime)\(settings.options.quick ? " (quick)" : "")")
    var rows: [Row] = [], timed = 0
    for task in all where settings.tasks?.contains(task.id) ?? true {
        let row = try measure(task, docs: ids.count, options: settings.options, checksum: &timed)
        let name = "\(row.group) | \(row.input.rawValue) | \(row.impl)".padding(
            toLength: 88, withPad: " ", startingAt: 0)
        print(name + String(format: "%8.1f MB/s %9.2f µs/doc  p99 %.3f ms", row.mb_s, row.us_per_doc, row.p99_ms))
        fflush(nil)
        rows.append(row)
    }
    if timed == 0 { throw Failure("no task ran: the ids are \(all.map(\.id).joined(separator: ", "))") }
    if settings.tasks != nil {
        print("\(source): only some tasks (HAUS_BENCH_TASKS): no results written")
        return
    }
    let file = settings.out.appendingPathComponent(source)
        .appendingPathComponent(settings.tag.map { "speed-swift.\($0).json" } ?? "speed-swift.json")
    try Results(
        machine: machine, options: settings.options, documents: ids, jsonNotStable: inputs.jsonNotStable, rows: rows,
        checksum: checksum
    ).write(to: file)
    if let typed = inputs.typed {
        print("the Swift types left out an optional field that is None in \(typed.filter(\.dropsNone).count) documents")
    }
    print("JSONSerialization wrote \(inputs.jsonNotStable) documents back as another document; wrote \(file.path)")
}

do {
    let settings = try Settings(environment: ProcessInfo.processInfo.environment)
    let machine = try Machine()
    for source in settings.sources { try bench(source, settings: settings, machine: machine) }
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(1)
}
