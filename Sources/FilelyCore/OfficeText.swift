import Compression
import Foundation

/// Reads selected OOXML members in memory. Limits apply to expanded XML, independently of ZIP size.
enum OfficeText {
    static func excerpt(at url: URL, characterLimit: Int) -> String? {
        guard let archive = OfficeArchive(url: url) else { return nil }
        let members: [String]
        switch url.pathExtension.lowercased() {
        case "docx":
            members = ["word/document.xml"]
        case "pptx":
            members = archive.numberedMembers(prefix: "ppt/slides/slide", limit: 32)
        case "xlsx":
            members = ["xl/workbook.xml", "xl/sharedStrings.xml"]
                + archive.numberedMembers(prefix: "xl/worksheets/sheet", limit: 8)
        default:
            return nil
        }
        var remainingXML = 8 * 1_024 * 1_024
        var remainingText = characterLimit
        var parts: [String] = []
        var foundPart = false
        for name in members {
            guard remainingXML > 0, remainingText > 0, !Task.isCancelled else { break }
            guard let xml = archive.prefix(of: name, limit: min(1_024 * 1_024, remainingXML)) else { continue }
            foundPart = true
            remainingXML -= xml.count
            // XMLParser never needs a DTD for OOXML. Reject declarations instead of expanding custom entities.
            if xml.range(of: Data("<!DOCTYPE".utf8)) != nil { continue }
            let reader = OfficeXMLReader(characterLimit: remainingText)
            let parser = XMLParser(data: xml)
            parser.shouldProcessNamespaces = true
            parser.shouldResolveExternalEntities = false
            parser.externalEntityResolvingPolicy = .never
            parser.delegate = reader
            // A capped XML prefix can end before a closing tag. Retain the text already read.
            _ = parser.parse()
            let part = reader.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !part.isEmpty {
                parts.append(part)
                remainingText -= part.count + 1
            }
        }
        return foundPart ? parts.joined(separator: "\n") : nil
    }
}

private final class OfficeXMLReader: NSObject, XMLParserDelegate {
    let limit: Int
    var text = ""
    private var count = 0
    private var readingText = false
    private var sharedStringCell = false

    init(characterLimit: Int) { limit = characterLimit }

    private func append(_ value: String, parser: XMLParser) {
        let piece = value.prefix(limit - count)
        text.append(contentsOf: piece)
        count += piece.count
        if count >= limit { parser.abortParsing() }
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String]) {
        switch elementName {
        case "sheet":
            if let name = attributes["name"] { append(name + "\n", parser: parser) }
        case "c":
            sharedStringCell = attributes["t"] == "s"
        case "t":
            readingText = true
        case "v":
            // The shared-string table already supplies these text values. Numeric indices aren't file evidence.
            readingText = !sharedStringCell
        case "tab", "br":
            append(" ", parser: parser)
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if readingText { append(string, parser: parser) }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "t", "v":
            readingText = false
        case "p", "si", "row":
            if !text.isEmpty && text.last != "\n" { append("\n", parser: parser) }
        case "c":
            if !text.isEmpty && text.last != "\n" { append(" ", parser: parser) }
        default:
            break
        }
    }
}

/// OOXML uses standard single-disk ZIP with stored or deflated members. Read the central directory
/// rather than trusting sizes in local headers, which can be omitted when a data descriptor is used.
private struct OfficeArchive {
    private struct Entry {
        let offset: Int
        let compressedSize: Int
        let size: Int
        let method: Int
    }

    private let data: Data
    private var entries: [String: Entry] = [:]

    init?(url: URL) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count >= 22 else { return nil }
        self.data = data
        // The fixed end-of-central-directory record can be followed by up to 65,535 comment bytes.
        let start = max(0, data.count - 65_557)
        var end = data.count - 22
        while end >= start {
            if data[end] == 0x50, data.u32(end) == 0x06054b50, end + 22 + data.u16(end + 20) == data.count { break }
            end -= 1
        }
        guard end >= start, data.u16(end + 4) == 0, data.u16(end + 6) == 0 else { return nil }
        let count = data.u16(end + 10)
        var cursor = data.u32(end + 16)
        guard count <= 16_384, cursor + data.u32(end + 12) <= end else { return nil }
        for _ in 0..<count {
            guard cursor + 46 <= end, data.u32(cursor) == 0x02014b50 else { return nil }
            let startName = cursor + 46
            let endName = startName + data.u16(cursor + 28)
            let next = endName + data.u16(cursor + 30) + data.u16(cursor + 32)
            guard next <= end else { return nil }
            if data.u16(cursor + 8) & 1 == 0, endName - startName <= 200,
               let name = String(data: data[startName..<endName], encoding: .utf8), name.hasSuffix(".xml") {
                entries[name] = Entry(offset: data.u32(cursor + 42), compressedSize: data.u32(cursor + 20),
                                      size: data.u32(cursor + 24), method: data.u16(cursor + 10))
            }
            cursor = next
        }
    }

    func numberedMembers(prefix: String, limit: Int) -> [String] {
        entries.keys.compactMap { name -> (Int, String)? in
            guard name.hasPrefix(prefix), name.hasSuffix(".xml"),
                  let number = Int(name.dropFirst(prefix.count).dropLast(4)), number > 0 else { return nil }
            return (number, name)
        }.sorted { $0.0 < $1.0 }.prefix(limit).map(\.1)
    }

    func prefix(of name: String, limit: Int) -> Data? {
        guard let entry = entries[name], entry.offset + 30 <= data.count,
              data.u32(entry.offset) == 0x04034b50 else { return nil }
        let start = entry.offset + 30 + data.u16(entry.offset + 26) + data.u16(entry.offset + 28)
        guard entry.size > 0, entry.compressedSize > 0, start + entry.compressedSize <= data.count else { return nil }
        let length = min(entry.size, limit)
        if entry.method == 0 {
            guard entry.size == entry.compressedSize else { return nil }
            return data.subdata(in: start..<(start + length))
        }
        guard entry.method == 8 else { return nil }
        var output = Data(count: length)
        let written = output.withUnsafeMutableBytes { destination in
            data.withUnsafeBytes { source in
                compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, length,
                                          source.bindMemory(to: UInt8.self).baseAddress! + start, entry.compressedSize,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        return written == length ? output : nil
    }
}

private extension Data {
    // All offsets are validated against a fixed-size ZIP record before these reads.
    func u16(_ offset: Int) -> Int { Int(self[offset]) | (Int(self[offset + 1]) << 8) }
    func u32(_ offset: Int) -> Int { u16(offset) | (u16(offset + 2) << 16) }
}
