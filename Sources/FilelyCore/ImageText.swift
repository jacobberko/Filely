import Foundation
import ImageIO
import Vision

enum ImageText {
    static func excerpt(at url: URL, characterLimit: Int) -> String? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
              CGImageSourceGetCount(source) > 0, !Task.isCancelled else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1_600,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.008
        let handler = VNImageRequestHandler(cgImage: image)
        do { try handler.perform([request]) } catch { return nil }
        var lines: [String] = []
        var remaining = characterLimit
        for observation in request.results ?? [] {
            guard remaining > 0, !Task.isCancelled else { break }
            guard let candidate = observation.topCandidates(1).first else { continue }
            let line = String(candidate.string.prefix(remaining))
            lines.append(line)
            remaining -= line.count + 1
        }
        return lines.joined(separator: "\n")
    }
}
