import Foundation
import Haus

/// One document of the exported corpus.
struct Document {
    let id: String
    /// The name of its type in the schema.
    let root: String
    /// Minimised haus and minified JSON: the wire forms, which the tasks read.
    let haus: String
    let json: Data
    let pretty: String
}

/// `bench/.out/<source>/corpus/`, as `bench convert` writes it.
struct Corpus {
    let source: String
    let schema: String
    let documents: [Document]
    /// Every document as one haus stream, and as one JSON array.
    let allHaus: String
    let allJSON: Data

    init(source: String, out: URL) throws {
        self.source = source
        let dir = out.appendingPathComponent(source).appendingPathComponent("corpus")
        let indexURL = dir.appendingPathComponent("index.haus")
        guard FileManager.default.fileExists(atPath: indexURL.path) else {
            throw Failure(
                "no corpus for \(source) in \(dir.path): run `pnpm --filter haus-bench convert` (from typescript/) first"
            )
        }
        let index = try about(indexURL.path) { try parse(readText(indexURL)) }
        func file(_ name: String) -> URL { dir.appendingPathComponent(name) }
        schema = try readText(file(index.text("schema", of: indexURL)))
        documents = try index.items("documents", of: indexURL).map { entry in
            let name = try entry.text("file", of: indexURL)
            return Document(
                id: try entry.text("id", of: indexURL),
                root: try entry.text("root", of: indexURL),
                haus: try readText(file("\(name).haus")),
                json: try Data(contentsOf: file("\(name).json")),
                pretty: try readText(file("\(name).pretty.haus")))
        }
        if documents.isEmpty { throw Failure("\(source): no documents: run convert first") }
        allHaus = try readText(file("all.haus"))
        allJSON = try Data(contentsOf: file("all.json"))
    }
}

let minimised = FormatOptions(layout: .minimised)
let compact = FormatOptions(layout: .compact)
let minimisedStream = FormatOptions(layout: .minimised, stream: true)

func readJSON(_ data: Data) throws -> Any { try JSONSerialization.jsonObject(with: data) }

/// Minified, `/` as it is (Foundation writes `\/` otherwise): the corpus's own form.
func writeJSON(_ value: Any) throws -> Data {
    try JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes])
}

/// The typed write: the decoded value checked with its type and encoded, written minimised.
func typedWrite(_ value: DecodedValue, _ type: SchemaType) throws -> String {
    try stringify(type.encode(value), minimised)
}

/// What the tasks read and write, prepared and checked once before the timing.
struct Inputs {
    let corpus: Corpus
    let types: [SchemaType]
    let values: [HausValue]
    let decoded: [DecodedValue]
    /// The documents as values of the source's Swift types; nil if gen.ts has none for it.
    let typed: [any TypedDocument]?
    let jsonValues: [Any]
    let jsonAll: Any
    let compactBytes: Int
    let typedBytes: Int
    /// The documents JSONSerialization writes back as another document (numbers as `NSNumber`).
    let jsonNotStable: Int

    init(_ corpus: Corpus) throws {
        let schema = try about("the schema") { try HausSchema(parsing: corpus.schema) }
        self.corpus = corpus
        types = try corpus.documents.map { d in try about(d.id) { try schema.type(d.root) } }
        values = try corpus.documents.map { d in try about(d.id) { try parse(d.haus) } }
        decoded = try corpus.documents.indices.map { [types, values] i in
            try about(corpus.documents[i].id) { try types[i].decode(values[i]) }
        }
        typed = try swiftTypes[corpus.source].map { [types] readers in
            try zip(corpus.documents, types).map { d, type in
                guard let read = readers[d.root] else {
                    throw Failure("no Swift type for \(d.root): run `node gen.ts` in bench/speed/swift and build again")
                }
                return try about(d.id) { try read(d, type) }
            }
        }
        jsonValues = try corpus.documents.map { d in try about("\(d.id): JSONSerialization") { try readJSON(d.json) } }
        jsonAll = try about("all.json: JSONSerialization") { try readJSON(corpus.allJSON) }
        compactBytes = try values.reduce(0) { try $0 + stringify($1, compact).utf8.count }
        typedBytes = try zip(decoded, types).reduce(0) { try $0 + typedWrite($1.0, $1.1).utf8.count }
        jsonNotStable = try zip(corpus.documents, jsonValues).reduce(0) { n, pair in
            let (document, value) = pair
            return try about("\(document.id): the JSON written back") {
                try importJSON(bytes: writeJSON(value)) == importJSON(bytes: document.json) ? n : n + 1
            }
        }
        try check()
    }

    /// The other languages' checks: what is timed gives the right values.
    private func check() throws {
        for (i, d) in corpus.documents.enumerated() {
            try about(d.id) {
                // A written file ends with a line feed; the corpus's documents don't.
                guard try stringify(values[i], minimised) == d.haus + "\n" else {
                    throw Failure("\(d.id): parse, then stringify minimised, is not the same text")
                }
                guard try parse(d.pretty) == values[i] else {
                    throw Failure("\(d.id): the pretty text reads as another value")
                }
                _ = try types[i].decode(parse(typedWrite(decoded[i], types[i])))
            }
        }
        guard try about("all.haus", { try parseAll(corpus.allHaus) }) == values else {
            throw Failure("the haus corpus stream reads as other values")
        }
        guard try stringifyAll(values, minimisedStream) == corpus.allHaus else {
            throw Failure("the haus corpus stream isn't what stringifyAll writes for the documents")
        }
        guard (jsonAll as? [Any])?.count == values.count else {
            throw Failure("the JSON corpus array has the wrong length")
        }
    }
}
