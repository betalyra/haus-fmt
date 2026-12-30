// The batch runner of the rule language (test-suite/rules/formats.md, Appendix A):
//
//   haus-rule-runner DIR N
//
// For each k in 0 … N−1 (five digits), loads DIR/k.rules and answers the
// lines of DIR/k.cases (`TYPE HEX`, `@TYPE HEX`, `=TYPE HEX`), one output
// line each, on standard output. Exits 1 if it can't read its input, after
// printing what it read so far.

import Foundation
@_spi(RuleRunner) import Haus

func run() -> Int32 {
    let args = CommandLine.arguments
    guard args.count == 3, let n = Int(args[2]) else {
        FileHandle.standardError.write(Data("usage: haus-rule-runner DIR N\n".utf8))
        return 2
    }
    let dir = URL(fileURLWithPath: args[1])
    func bytes(_ name: String) -> [UInt8]? {
        (try? Data(contentsOf: dir.appendingPathComponent(name))).map { [UInt8]($0) }
    }
    var out: [UInt8] = []
    defer { FileHandle.standardOutput.write(Data(out)) }
    for k in 0..<n {
        let key = String(format: "%05d", k)
        guard let rules = bytes("\(key).rules") else { return 1 }
        let (lines, read) = RuleBatchFile.output(key: key, rules: rules, cases: { bytes("\(key).cases") })
        for line in lines {
            out += line.utf8
            out.append(UInt8(ascii: "\n"))
        }
        if !read { return 1 }
        if out.count > 1 << 16 {
            FileHandle.standardOutput.write(Data(out))
            out = []
        }
    }
    return 0
}

exit(run())
