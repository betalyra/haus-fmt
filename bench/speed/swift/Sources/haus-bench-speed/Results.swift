import Foundation

struct Machine: Encodable {
    let cpu: String
    let cores: Int
    let memory_gb: Int
    let os: String
    let runtime: String
    /// Swift counts references: there is no collector to run between the tasks.
    var gc = false

    /// Whose JSONSerialization, JSONDecoder and JSONEncoder are measured.
    #if canImport(Darwin)
        private static let foundation = "macOS's Foundation"
    #else
        private static let foundation = "swift-foundation"
    #endif

    init() throws {
        let lines = try Self.output(
            "/bin/sh", Settings.bench.appendingPathComponent("speed/machine.sh").path
        ).split(separator: "\n").map(String.init)
        guard lines.count == 4, let cores = Int(lines[1]), let memory = Int(lines[2]) else {
            throw Failure("speed/machine.sh: \(lines)")
        }
        (cpu, self.cores, memory_gb, os) = (lines[0], cores, memory, lines[3])
        // `Apple Swift version 6.4.2 (…)`, `Swift version 6.4.2 (…)`: the compiler on the PATH, which built this.
        let version = try Self.output("/usr/bin/env", "swiftc", "--version").split(separator: "\n").first ?? ""
        runtime =
            "swift " + (version.components(separatedBy: "version ").last ?? "").prefix { $0 != " " }
            + " (release), \(Self.foundation)"
    }

    /// What a program writes to its standard output.
    private static func output(_ program: String, _ arguments: String...) throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

/// `speed-swift.json`: the shape every language writes (`SpeedOut` in
/// bench/size/src/results.ts), so `bench report` puts them side by side.
struct Results: Encodable {
    var lang = "swift"
    var harness = "own timer (ContinuousClock): warm-up, then equal batches"
    let machine: Machine
    let options: Settings.Options
    let documents: [String]
    let jsonNotStable: Int
    let rows: [Row]
    let checksum: Int

    func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try about(url.path) { try encoder.encode(self).write(to: url) }
    }
}
