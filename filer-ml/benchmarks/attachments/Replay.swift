import Foundation
import FilelyCore
import NaturalLanguage

private struct Doc: Decodable {
    let id, name, folder, text: String
    let modified_at: Date?
}

private struct Query: Decodable {
    let query: String
}

private struct Trial: Encodable {
    let prepared: Bool
    let nativeMs: Double
    let totalMs: Double
    let nativeIDs, mlIDs: [Int]
}

private struct Results: Encodable {
    let count: Int
    let appleEmbedding: Bool
    let lexicalShortlist: Bool
    let preparationMs: Double
    let pairs: [[Trial]]
}

@main
enum Replay {
    static func main() async throws {
        let lexicalOnly = CommandLine.arguments.last == "--lexical-shortlist"
        let args = CommandLine.arguments.dropFirst().dropLast(lexicalOnly ? 1 : 0).map { URL(fileURLWithPath: $0) }
        precondition(args.count == 6, "Expected docs, queries, config, worker, scratch cache and output")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let docs = try decoder.decode([Doc].self, from: Data(contentsOf: args[0]))
        let queries = try decoder.decode([Query].self, from: Data(contentsOf: args[1]))
        let files = docs.enumerated().map { i, doc in
            // Opaque paths avoid reading real files. The scorer only uses the immediate parent.
            let path = URL(fileURLWithPath: "/fixture/\(i)").appendingPathComponent(doc.folder).appendingPathComponent(doc.name)
            return IndexedFile(url: path, name: doc.name, contentExcerpt: doc.text,
                               modifiedAt: doc.modified_at ?? .distantPast)
        }
        let ids = Dictionary(uniqueKeysWithValues: files.enumerated().map { ($0.element.id, $0.offset) })
        let worker = PretrainedSearch(configURL: args[2], scriptURL: args[3], cacheURL: args[4])
        let clock = { ProcessInfo.processInfo.systemUptime * 1000 }
        let start = clock()
        // In experimental mode only the model-ready path skips the optional
        // native embedding pass. The worker still runs BGE and MiniLM.
        let prepared = PreparedFileRanker(files: files, semanticReranking: !lexicalOnly)
        let prep = clock() - start
        try await worker.index(files, revision: 1)
        let native = FileRanker()
        func search(_ text: String, useIndex: Bool) async throws -> Trial {
            let context = CapturedContext(text: text, source: "Replay", capturedAt: Date(timeIntervalSince1970: 1797595200))
            let t = clock()
            let shortlist = useIndex ? prepared.rank(context: context, limit: 10) :
                native.rank(files: files, context: context, limit: 10)
            let elapsed = clock() - t
            let results = try await worker.rank(query: text, appIDs: shortlist.map(\.id), revision: 1)
            let total = clock() - t
            return Trial(prepared: useIndex, nativeMs: elapsed, totalMs: total,
                         nativeIDs: shortlist.map { ids[$0.id]! }, mlIDs: results.map { ids[$0.id]! })
        }
        for fast in [false, true] {
            _ = try await search("Please send the meeting schedule for next week.", useIndex: fast)
        }
        var pairs = [[Trial]]()
        for (i, q) in queries.enumerated() {
            let first = i % 2 == 1
            let a = try await search(q.query, useIndex: first)
            let b = try await search(q.query, useIndex: !first)
            pairs.append(first ? [b, a] : [a, b])
            if (i+1) % 5 == 0 {
                FileHandle.standardError.write(Data("\(i+1) of \(queries.count) pairs complete\n".utf8))
            }
        }
        let result = Results(count: files.count, appleEmbedding: NLEmbedding.sentenceEmbedding(for: .english) != nil,
                             lexicalShortlist: lexicalOnly, preparationMs: prep, pairs: pairs)
        try JSONEncoder().encode(result).write(to: args[5], options: .withoutOverwriting)
    }
}
