import Foundation
import FilelyCore

/// Owns one offline model process. All pipe access runs on a dedicated serial
/// queue, including consumption of replies from requests the UI has cancelled.
final class PretrainedSearch: @unchecked Sendable {
    struct RankedFile: Decodable {
        let id: String
        let score: Double
    }

    enum Failure: LocalizedError {
        case configuration, missingWorker, unavailable, timedOut, invalidReply
        var errorDescription: String? {
            switch self {
            case .configuration: return "Local search setup is missing."
            case .missingWorker: return "The local search worker is missing."
            case .unavailable: return "The local search worker is unavailable."
            case .timedOut: return "The local search worker timed out."
            case .invalidReply: return "The local search worker returned an invalid result."
            }
        }
    }

    private struct Configuration: Decodable { let python: String }
    private struct Document: Encodable {
        let id: String
        let name: String
        let `extension`: String
        let folder: String
        let text: String
        let modified_at: Double
        init(_ file: IndexedFile) {
            id = file.id
            name = file.name
            self.extension = file.url.pathExtension.lowercased()
            folder = file.url.deletingLastPathComponent().lastPathComponent
            text = file.contentExcerpt
            modified_at = file.modifiedAt.timeIntervalSince1970
        }
    }

    private struct Request: Encodable {
        let op: String
        var id = UUID().uuidString
        var docs: [Document]?
        var query: String?
        var app_ids: [String]?
        var extensions: [String]?
        var excluded_extensions: [String]?
        var now: Double?
    }

    private struct Reply: Decodable {
        let id: String
        let ok: Bool
        let op: String
        let count: Int?
        let results: [RankedFile]?
    }

    private let queue = DispatchQueue(label: "Filely.pretrained", qos: .utility)
    private let configURL: URL
    private let scriptURL: URL?
    private let cacheURL: URL
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var indexedRevision: Int?

    init(configURL: URL? = nil, scriptURL: URL? = nil, cacheURL: URL? = nil) {
        let manager = FileManager.default
        self.configURL = configURL ?? manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Filely/PretrainedSearch/config.json")
        self.scriptURL = scriptURL ?? Bundle.main.url(forResource: "pretrained_search", withExtension: "py")
        self.cacheURL = cacheURL ?? manager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Filely/PretrainedSearch")
    }

    func index(_ files: [IndexedFile], revision: Int) async throws {
        try await perform {
            try self.startIfNeeded()
            let request = Request(op: "index", docs: files.map(Document.init))
            let reply = try self.exchange(request, timeout: 1200)
            guard reply.count == files.count else { throw Failure.invalidReply }
            self.indexedRevision = revision
        }
    }

    func rank(query: String, appIDs: [String], revision: Int, now: Double? = nil) async throws -> [RankedFile] {
        try await perform {
            guard self.process?.isRunning == true, self.indexedRevision == revision else { throw Failure.unavailable }
            let format = AttachmentFormatIntent(query: query)
            let request = Request(op: "rank", query: query, app_ids: appIDs,
                                  extensions: format.extensions, excluded_extensions: format.excludedExtensions, now: now)
            let reply = try self.exchange(request, timeout: 10)
            guard let results = reply.results, results.count <= 3, Set(results.map(\.id)).count == results.count,
                  results.allSatisfy({ $0.score.isFinite }) else { throw Failure.invalidReply }
            return results
        }
    }

    private func perform<T>(_ operation: @escaping () throws -> T) async throws -> T {
        let cancelled = Flag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    if cancelled.value { continuation.resume(throwing: CancellationError()); return }
                    do {
                        let result = try operation()
                        if cancelled.value { throw CancellationError() }
                        continuation.resume(returning: result)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: { cancelled.set() }
    }

    private func startIfNeeded() throws {
        if process?.isRunning == true { return }
        closeWorker()
        guard let scriptURL else { throw Failure.missingWorker }
        guard let data = try? Data(contentsOf: configURL),
              let config = try? JSONDecoder().decode(Configuration.self, from: data),
              config.python.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: config.python)
        else { throw Failure.configuration }

        let child = Process()
        child.executableURL = URL(fileURLWithPath: config.python)
        child.arguments = ["-B", "-u", scriptURL.path, "--config", configURL.path, "--cache", cacheURL.path]
        var environment = ProcessInfo.processInfo.environment
        environment["HF_HUB_OFFLINE"] = "1"
        environment["TRANSFORMERS_OFFLINE"] = "1"
        environment["HF_HUB_DISABLE_TELEMETRY"] = "1"
        environment["TOKENIZERS_PARALLELISM"] = "false"
        environment["DO_NOT_TRACK"] = "1"
        child.environment = environment
        let toWorker = Pipe(), fromWorker = Pipe()
        child.standardInput = toWorker
        child.standardOutput = fromWorker
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { throw Failure.unavailable }
        // The parent must close the child's pipe ends so worker death produces EOF.
        try? toWorker.fileHandleForReading.close()
        try? fromWorker.fileHandleForWriting.close()
        process = child
        _ = fcntl(toWorker.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        input = toWorker.fileHandleForWriting
        output = fromWorker.fileHandleForReading
    }

    private func exchange(_ request: Request, timeout: TimeInterval) throws -> Reply {
        guard let child = process, let input, let output else { throw Failure.unavailable }
        // A stalled worker must never leave future picker requests waiting forever.
        let expired = Flag()
        let watchdog = DispatchWorkItem {
            expired.set()
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)
        defer { watchdog.cancel() }
        do {
            var payload = try JSONEncoder().encode(request)
            payload.append(10)
            try input.write(contentsOf: payload)
            var bytes = Data()
            while bytes.last != 10 {
                let next = output.availableData
                guard !next.isEmpty, bytes.count + next.count <= 128 * 1024 else { throw Failure.invalidReply }
                bytes.append(next)
            }
            let reply = try JSONDecoder().decode(Reply.self, from: bytes)
            guard reply.id == request.id, reply.op == request.op else { throw Failure.invalidReply }
            guard reply.ok else { throw Failure.unavailable }
            return reply
        } catch {
            closeWorker()
            if expired.value { throw Failure.timedOut }
            throw error
        }
    }

    private func closeWorker() {
        try? input?.close()
        try? output?.close()
        if let process, process.isRunning { process.terminate() }
        process = nil
        input = nil
        output = nil
        indexedRevision = nil
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = false
        var value: Bool { lock.withLock { stored } }
        func set() { lock.withLock { stored = true } }
    }
}
