import Foundation

/// File formats identified from the requested attachment and its output format.
public struct AttachmentFormatIntent: Sendable {
    public let extensions: [String]
    public let excludedExtensions: [String]

    public init(query: String) {
        let text = query.prefix(12_000).lowercased().replacingOccurrences(of: "’", with: "'")
        var included = Set<String>()
        var excluded = Set<String>()
        var hasOutputFormat = false
        let clauses = text.replacingOccurrences(of: #"[.!?](?=\s|$)|[;\n]"#, with: "\n", options: .regularExpression)
        for clause in clauses.split(separator: "\n") {
            let source = String(clause) as NSString
            let matches = Self.formatWords.matches(in: source as String, range: NSRange(location: 0, length: source.length))
            var requested = Set<String>()
            var specifiedFormat = Set<String>()
            let acceptsAny = Self.openAlternative.firstMatch(in: source as String)
            var previousEnd: Int?
            var previousWasNegative = false
            for match in matches {
                let end = NSMaxRange(match.range)
                let before = source.substring(to: match.range.location)
                let after = source.substring(from: end)
                let word = source.substring(with: match.range)
                let formats = Self.fileExtensions(for: word, clause: source as String)
                guard !formats.isEmpty else { continue }

                let between = previousEnd.map { source.substring(with: NSRange(location: $0, length: match.range.location - $0)) }
                let alternative = between.map { Self.alternative.firstMatch(in: $0) } ?? false
                let bareFormat = before.trimmingCharacters(in: .whitespaces).isEmpty && Self.pleaseSuffix.firstMatch(in: after)
                let specified = Self.formatPhrase.firstMatch(in: before) || bareFormat
                let direct = Self.requestedObject.firstMatch(in: before) || specified
                let lastRequest = before.range(of: Self.requestCue, options: [.regularExpression, .backwards])
                let negatedRequest = lastRequest.map { Self.negatedAction.firstMatch(in: String(before[..<$0.lowerBound])) } ?? false
                let negative = Self.negative.firstMatch(in: before) || (direct && negatedRequest) || (alternative && previousWasNegative)
                // A request for an image classification report or a word count names a topic.
                if !specified && (Self.topicUse.firstMatch(in: after) || (word == "word" && Self.languageUse.firstMatch(in: after))) { continue }
                if Self.optional.firstMatch(in: before) || (!negative && acceptsAny) { continue }
                if !negative && !alternative {
                    guard direct else { continue }
                    let suffix = lastRequest.map { String(before[$0.upperBound...]) } ?? before
                    if Self.background.firstMatch(in: suffix) { continue }
                }
                if negative {
                    excluded.formUnion(formats)
                } else if (specified && !alternative) || (alternative && !specifiedFormat.isEmpty) {
                    // An explicit output format overrides the artifact noun ("spreadsheet as PDF").
                    specifiedFormat.formUnion(formats)
                } else {
                    requested.formUnion(formats)
                }
                previousEnd = end
                previousWasNegative = negative
            }
            let additional = Self.additionalRequest.firstMatch(in: source as String)
            if !specifiedFormat.isEmpty {
                // An output format qualifies the attachment even when stated in a later sentence.
                // Explicit alternatives and additional attachments keep the earlier formats eligible.
                if additional { included.formUnion(specifiedFormat) } else { included = specifiedFormat }
                hasOutputFormat = true
            } else if !hasOutputFormat || additional {
                included.formUnion(requested)
            }
        }
        extensions = included.sorted()
        excludedExtensions = excluded.sorted()
    }

    public func permits(_ fileExtension: String) -> Bool {
        let ext = fileExtension.lowercased()
        return (extensions.isEmpty || extensions.contains(ext)) && !excludedExtensions.contains(ext)
    }

    private static func fileExtensions(for word: String, clause: String) -> [String] {
        switch word {
        case "word": return ["doc", "docx", "docm"]
        case "excel": return ["xls", "xlsx", "xlsm", "xlsb"]
        case "spreadsheet", "workbook": return ["xls", "xlsx", "xlsm", "xlsb", "csv", "tsv", "numbers", "ods"]
        case "powerpoint": return ["ppt", "pptx", "pptm", "pps", "ppsx"]
        case "jupyter notebook": return ["ipynb"]
        case "notebook":
            return runnable.firstMatch(in: clause) ? ["ipynb"] : []
        case "jpeg", "jpg": return ["jpeg", "jpg"]
        case "tiff", "tif": return ["tiff", "tif"]
        case "image", "images", "picture", "pictures", "photo", "photos", "photograph", "photographs", "screenshot", "screenshots":
            return ["png", "jpg", "jpeg", "heic", "heif", "webp", "gif", "avif", "tiff", "tif", "bmp", "svg"]
        case "slide deck", "slides", "deck", "presentation":
            return ["ppt", "pptx", "pptm", "pps", "ppsx", "key", "odp", "pdf"]
        default: return [word]
        }
    }

    private static let formatWords = try! NSRegularExpression(pattern: #"\b(?:jupyter notebook|slide deck|notebook|word|excel|spreadsheet|workbook|powerpoint|slides|deck|presentation|screenshots?|images?|pictures?|photographs?|photos?|pdf|docx?|docm|xlsx?|xlsm|xlsb|pptx?|pptm|ipynb|csv|tsv|ods|odt|odp|rtf|txt|md|png|jpe?g|svg|webp|gif|heic|tiff?|zip)\b"#)
    private static let requestCue = #"\b(?:send(?:ing)?|attach(?:ing)?|upload(?:ing)?|shar(?:e|ing)|want|need|here(?:'s| is| are))\b"#
    // A short noun phrase can name the project ("the Northwind budget spreadsheet").
    // Stop before phrases that refer to a source, a destination, or a discussion topic.
    private static let nounModifier = #"(?!(?:for|from|about|with|into|in|as|using|on|of|to|that|which|where|when|we|you|i|they|discussing|comparing|mentioning|showing|describing|and|but|or)\b)[\p{L}\p{N}'-]+"#
    private static let requestedObject = try! NSRegularExpression(pattern: requestCue + #"\s+(?:(?:"# + nounModifier + #")\s+){0,6}\.?$"#)
    private static let formatPhrase = try! NSRegularExpression(pattern: #"\b(?:as|in|format\s*:)\s*(?:(?:a|an|the|editable|microsoft)\s+){0,3}\.?$"#)
    private static let additionalRequest = try! NSRegularExpression(pattern: #"^\s*(?:or|alternatively|additionally|in addition)\b|\b(?:also|as well|too)\b"#)
    private static let pleaseSuffix = try! NSRegularExpression(pattern: #"^\s*(?:file|document|version|format|copy)?\s*,?\s*please\s*$"#)
    private static let alternative = try! NSRegularExpression(pattern: #"^\s*(?:version|document|file|format|copy)?\s*(?:/|,?\s*\bor\b)\s*(?:(?:as|in|a|an|the|microsoft)\s+)*\.?$"#)
    private static let negatedAction = try! NSRegularExpression(pattern: #"\b(?:don't|do not|never)\s+$"#)
    private static let negative = try! NSRegularExpression(pattern: #"\b(?:not|no|except|excluding|instead of|rather than|anything but|(?:do not|don't|never)\s+(?:send|attach|upload))\s+(?:(?:as|in|the|a|an|another|me|us|microsoft)\s+)*\.?$"#)
    private static let optional = try! NSRegularExpression(pattern: #"\b(?:not necessarily|no need (?:for|to send|to attach)|(?:do not|don't|doesn't)\s+(?:need|have)(?:\s+to be)?)\s+(?:(?:as|in|a|an|the)\s+)*\.?$"#)
    private static let openAlternative = try! NSRegularExpression(pattern: #"\b(?:any format|whatever format|or (?:anything|any other format)|format (?:is |does )?(?:optional|not matter))\b"#)
    private static let background = try! NSRegularExpression(pattern: #"\b(?:opened|read|saw|viewed|saved|printed|wrote|edited|made|built|sent|received|used|reviewed|previously|yesterday|already|discussed|got|available|work|works|working|exists)\b"#)
    private static let topicUse = try! NSRegularExpression(pattern: #"^\s+(?:classification|recognition|processing|editing|compression|tutorial|manual|viewer|editor|training|of cards)\b"#)
    private static let languageUse = try! NSRegularExpression(pattern: #"^\s+(?:count|limit|choice|problem|puzzle|for|of|on|about)\b"#)
    private static let runnable = try! NSRegularExpression(pattern: #"\b(?:jupyter|runnable|executable|(?:re)?run\b.{0,30}\bcells?)\b"#)
}

private extension NSRegularExpression {
    func firstMatch(in text: String) -> Bool {
        firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}
