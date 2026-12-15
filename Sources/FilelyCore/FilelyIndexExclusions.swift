import Foundation

/// A .filelyignore file lists exact child names, one per line. A listed directory
/// is pruned with all its descendants. Each scan takes a fresh copy of the rules.
public final class FilelyIndexExclusions {
    private var rules: [URL: Set<String>] = [:]

    public init() {}

    public func contains(_ url: URL) -> Bool {
        var child = url.standardizedFileURL
        while child.path != "/" {
            let parent = child.deletingLastPathComponent()
            if excludedChildren(of: parent).contains(child.lastPathComponent) { return true }
            child = parent
        }
        return false
    }

    func excludedChildren(of directory: URL) -> Set<String> {
        let key = directory.standardizedFileURL
        if let names = rules[key] { return names }
        let manifest = key.appendingPathComponent(".filelyignore")
        let names = readManifest(manifest)
        rules[key] = names
        return names
    }

    private func readManifest(_ url: URL) -> Set<String> {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .ubiquitousItemDownloadingStatusKey]
        guard let info = try? url.resourceValues(forKeys: keys), info.isRegularFile == true,
              info.isSymbolicLink != true, info.ubiquitousItemDownloadingStatus != .notDownloaded,
              let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: 16_385), bytes.count <= 16_384,
              let text = String(data: bytes, encoding: .utf8) else { return [] }
        return Set(text.split(whereSeparator: \.isNewline).map(String.init))
    }
}
