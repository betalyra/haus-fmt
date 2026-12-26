import Foundation
import Haus

enum Group: String, Encodable { case parse, typed, write }
enum Input: String, Encodable {
    case corpus
    case perDoc = "per doc"
}
enum Format: String, Encodable { case json, haus }

struct Task {
    let id: String
    let group: Group
    let input: Input
    let format: Format
    /// The library calls, as the report shows them.
    let impl: String
    /// Bytes read or written by one run.
    let bytes: Int
    /// Runs the task on every document; gives a size, which goes into the checksum.
    let run: () throws -> Int
}

/// The tasks, in the other languages' order.
func tasks(_ i: Inputs) -> [Task] {
    let documents = i.corpus.documents
    let allHaus = i.corpus.allHaus, allJSON = i.corpus.allJSON
    let allHausBytes = allHaus.utf8.count
    let hausBytes = documents.reduce(0) { $0 + $1.haus.utf8.count }
    let jsonBytes = documents.reduce(0) { $0 + $1.json.count }
    let readsJSON = "JSONSerialization.jsonObject", writesJSON = "JSONSerialization.data"

    func write(_ options: FormatOptions) -> () throws -> Int {
        { try i.values.reduce(0) { try $0 + stringify($1, options).utf8.count } }
    }
    return [
        Task(
            id: "parse-corpus-json", group: .parse, input: .corpus, format: .json, impl: readsJSON, bytes: allJSON.count
        ) {
            (try readJSON(allJSON) as? [Any])?.count ?? 0
        },
        Task(
            id: "parse-corpus-haus", group: .parse, input: .corpus, format: .haus, impl: "parseAll", bytes: allHausBytes
        ) {
            try parseAll(allHaus).count
        },
        Task(id: "parse-doc-json", group: .parse, input: .perDoc, format: .json, impl: readsJSON, bytes: jsonBytes) {
            try documents.reduce(0) { try $0 + (readJSON($1.json) is NSNull ? 0 : 1) }
        },
        Task(id: "parse-doc-haus", group: .parse, input: .perDoc, format: .haus, impl: "parse", bytes: hausBytes) {
            try documents.reduce(0) { n, d in
                if case .array = try parse(d.haus) { n } else { n + 1 }
            }
        },
        Task(
            id: "typed-corpus-haus", group: .typed, input: .corpus, format: .haus, impl: "parseAll + SchemaType.decode",
            bytes: allHausBytes
        ) {
            try zip(parseAll(allHaus), i.types).reduce(0) { try $0 + ($1.1.decode($1.0)[0] == nil ? 1 : 2) }
        },
        Task(
            id: "typed-doc-haus", group: .typed, input: .perDoc, format: .haus, impl: "parse + SchemaType.decode",
            bytes: hausBytes
        ) {
            try zip(documents, i.types).reduce(0) { try $0 + ($1.1.decode(parse($1.0.haus))[0] == nil ? 1 : 2) }
        },
        Task(
            id: "write-corpus-json", group: .write, input: .corpus, format: .json, impl: writesJSON,
            bytes: allJSON.count
        ) {
            try writeJSON(i.jsonAll).count
        },
        Task(
            id: "write-corpus-haus", group: .write, input: .corpus, format: .haus,
            impl: "stringifyAll minimised (stream)",
            bytes: allHausBytes
        ) {
            try stringifyAll(i.values, minimisedStream).utf8.count
        },
        Task(id: "write-doc-json", group: .write, input: .perDoc, format: .json, impl: writesJSON, bytes: jsonBytes) {
            try i.jsonValues.reduce(0) { try $0 + writeJSON($1).count }
        },
        Task(
            id: "write-doc-haus-minimised", group: .write, input: .perDoc, format: .haus, impl: "stringify minimised",
            bytes: hausBytes, run: write(minimised)),
        Task(
            id: "write-doc-haus-compact", group: .write, input: .perDoc, format: .haus, impl: "stringify compact",
            bytes: i.compactBytes, run: write(compact)),
        Task(
            id: "write-doc-haus-typed", group: .write, input: .perDoc, format: .haus,
            impl: "SchemaType.encode + stringify minimised (typed)", bytes: i.typedBytes
        ) {
            try zip(i.decoded, i.types).reduce(0) { try $0 + typedWrite($1.0, $1.1).utf8.count }
        },
    ]
}
