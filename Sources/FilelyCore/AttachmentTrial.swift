import Darwin
import Foundation

/// The ledger contains no draft text, file names, paths, or Gmail identifiers.
public struct AttachmentTrial: Codable, Equatable {
    public static let limit = 20
    public enum Source: String, Codable { case suggestion, picker, unclassified }
    public struct Entry: Codable, Equatable, Identifiable {
        public let id: UUID
        public let source: Source
        public let firstSuggestionMilliseconds: Int?
        public let pretrainedMilliseconds: Int?
        public let usedPretrained: Bool

        public init(id: UUID = UUID(), source: Source, firstSuggestionMilliseconds: Int?, pretrainedMilliseconds: Int?, usedPretrained: Bool) {
            self.id = id
            self.source = source
            self.firstSuggestionMilliseconds = firstSuggestionMilliseconds
            self.pretrainedMilliseconds = pretrainedMilliseconds
            self.usedPretrained = usedPretrained
        }
    }
    public private(set) var entries: [Entry] = []
    public init() {}
    public var isComplete: Bool { entries.count == Self.limit }
    public var suggestedCount: Int { entries.filter { $0.source == .suggestion }.count }
    public var manualCount: Int { entries.filter { $0.source == .picker }.count }
    public var unclassifiedCount: Int { entries.filter { $0.source == .unclassified }.count }
    public var pretrainedCount: Int { entries.filter(\.usedPretrained).count }
    public var pretrainedSuggestedCount: Int { entries.filter { $0.usedPretrained && $0.source == .suggestion }.count }
    public var medianSuggestionMilliseconds: Int? { median(entries.compactMap(\.firstSuggestionMilliseconds)) }
    public var medianPretrainedMilliseconds: Int? { median(entries.compactMap(\.pretrainedMilliseconds)) }
    private func median(_ values: [Int]) -> Int? {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return nil }
        let left = sorted[(sorted.count - 1) / 2], right = sorted[sorted.count / 2]
        return left + (right - left) / 2
    }
    public static var storageURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Filely/attachment-trial-v1.json")
    }
    public static func load(at url: URL = storageURL) throws -> Self {
        do {
            let trial = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
            guard trial.entries.count <= limit, Set(trial.entries.map(\.id)).count == trial.entries.count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return trial
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return Self() }
    }
    /// Re-read under the file lock. A retry reuses the same event UUID.
    public static func record(_ events: [Entry], at url: URL = storageURL) throws -> Self {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let fd = open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        var trial = try load(at: url)
        let initialCount = trial.entries.count
        var seen = Set(trial.entries.map(\.id))
        for entry in events where !trial.isComplete && seen.insert(entry.id).inserted { trial.entries.append(entry) }
        if trial.entries.count != initialCount {
            try JSONEncoder().encode(trial).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        return trial
    }
}

/// Names and opaque Gmail attachment IDs live only as long as the foreground draft is observed.
public struct TrialDraftSnapshot {
    public let scope: String
    public let completed: [String: String] // Gmail attachment ID -> filename
    public let uploading: Bool
    public let capturedAt: TimeInterval
    public init(scope: String, completed: [String:String], uploading: Bool, capturedAt: TimeInterval) {
        self.scope = scope; self.completed = completed; self.uploading = uploading; self.capturedAt = capturedAt
    }
}

public struct AttachmentObserver {
    private struct Attempt {
        let pickerID: String
        let start: TimeInterval
        var closed: TimeInterval?
        var selectedNames = Set<String>()
        var attemptedSuggestion: String?
        var acceptedSuggestion: String?
        var lastVisibleUpload: TimeInterval?
        var hadPriorUpload = false
        var firstMilliseconds: Int?
        var pretrainedMilliseconds: Int?
        var pretrainedVisible = false
    }
    private var scope: String?
    private var known = Set<String>()
    private var attempts: [Attempt] = []
    public init() {}
    public mutating func suggestionsShown(in id: String, usedPretrained: Bool, now: TimeInterval) {
        guard let i = attempts.lastIndex(where: { $0.pickerID == id && $0.closed == nil }) else { return }
        let elapsed = max(0, Int(((now - attempts[i].start) * 1000).rounded()))
        if attempts[i].firstMilliseconds == nil { attempts[i].firstMilliseconds = elapsed }
        if usedPretrained && attempts[i].pretrainedMilliseconds == nil { attempts[i].pretrainedMilliseconds = elapsed }
        attempts[i].pretrainedVisible = usedPretrained
    }
    public mutating func suggestionAttempted(in id: String, name: String) {
        guard let i = attempts.lastIndex(where: { $0.pickerID == id && $0.closed == nil }) else { return }
        attempts[i].attemptedSuggestion = name
    }
    public mutating func suggestionAccepted(in id: String, name: String) {
        guard let i = attempts.lastIndex(where: { $0.pickerID == id }) else { return }
        attempts[i].acceptedSuggestion = name
    }
    public mutating func observe(pickerID: String?, draft: TrialDraftSnapshot, selectedNames: Set<String>, now: TimeInterval) -> [AttachmentTrial.Entry] {
        if scope != draft.scope {
            scope = draft.scope; attempts.removeAll(); known = Set(draft.completed.keys)
        }
        for i in attempts.indices where attempts[i].closed == nil && attempts[i].pickerID != pickerID { attempts[i].closed = now }
        // Allow larger files to finish while an upload is visible. A canceled picker never creates an entry.
        for i in attempts.indices where attempts[i].closed != nil && draft.uploading {
            attempts[i].lastVisibleUpload = draft.capturedAt
        }
        attempts.removeAll { attempt in
            guard let closed = attempt.closed else { return false }
            return now - closed > 300 || now - max(closed, attempt.lastVisibleUpload ?? closed) > 8
        }
        if let pickerID {
            if let i = attempts.lastIndex(where: { $0.pickerID == pickerID }) {
                attempts[i].closed = nil
                if !selectedNames.isEmpty { attempts[i].selectedNames = selectedNames }
            } else {
                attempts.append(Attempt(pickerID: pickerID, start: now, selectedNames: selectedNames, hadPriorUpload: draft.uploading))
            }
        }
        let added = Set(draft.completed.keys).subtracting(known)
        known.formUnion(added)
        var entries = [AttachmentTrial.Entry]()
        for id in added.sorted() {
            guard let name = draft.completed[id] else { continue }
            let closed = attempts.indices.filter { i in
                guard let close = attempts[i].closed else { return false }
                // A cached pre-picker sample cannot confirm a later selection.
                return !attempts[i].hadPriorUpload && draft.capturedAt >= attempts[i].start && now - close <= 300
            }
            guard !closed.isEmpty else { continue }
            let matching = closed.filter { attempts[$0].acceptedSuggestion == name || attempts[$0].selectedNames.contains(name) }
            let i = matching.last ?? closed.last!
            let attempt = attempts[i]
            let method: AttachmentTrial.Source
            if matching.count == 1 && attempt.acceptedSuggestion == name { method = .suggestion; attempts[i].acceptedSuggestion = nil }
            else if matching.count == 1 && attempt.selectedNames.contains(name) && attempt.attemptedSuggestion != name { method = .picker }
            else { method = .unclassified }
            entries.append(.init(source: method, firstSuggestionMilliseconds: attempt.firstMilliseconds,
                                 pretrainedMilliseconds: attempt.pretrainedMilliseconds, usedPretrained: attempt.pretrainedVisible))
            attempts[i].selectedNames.remove(name)
        }
        if !added.isEmpty && !draft.uploading {
            attempts.removeAll { $0.closed != nil && $0.selectedNames.isEmpty && $0.acceptedSuggestion == nil }
        }
        return entries
    }
}

public enum GmailAttachmentLink {
    /// Gmail exposes completed draft attachments as authenticated view=att links.
    /// The opaque attachment ID stays in RAM only. No URL is ever opened.
    public static func parse(url: String, label: String) -> (id: String, name: String)? {
        let absolute = url.hasPrefix("mail.google.com/") ? "https://" + url : url
        guard let parts = URLComponents(string: absolute), parts.scheme == "https", parts.host == "mail.google.com" else { return nil }
        let items = parts.queryItems ?? []
        guard items.contains(URLQueryItem(name: "view", value: "att")),
              let id = items.first(where: { $0.name == "realattid" })?.value, !id.isEmpty else { return nil }
        let name = label.replacingOccurrences(of: #"\s+\([\d.,]+\s*[KMGT]?B?\)$"#, with: "", options: [.regularExpression, .caseInsensitive])
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (id, name)
    }
}
