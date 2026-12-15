import CoreText
import Foundation
import ImageIO
import XCTest
@testable import FilelyCore

final class RichContentTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func office(_ name: String, parts: [String: String]) throws -> URL {
        let archive = root.appendingPathComponent(name)
        let source = root.appendingPathComponent(UUID().uuidString)
        for (path, content) in parts {
            let member = source.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: member.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: member, atomically: true, encoding: .utf8)
        }
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = source
        zip.arguments = ["-q", archive.path] + parts.keys.sorted()
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)
        return archive
    }

    func testOfficeTextUsesWordRunsSlidesInNumericOrderAndWorkbookValues() throws {
        let indexer = FolderIndexer()
        let word = try office("brief.docx", parts: [
            "word/document.xml": "<w:document xmlns:w='urn:w'><w:p><w:r><w:t>Customer </w:t></w:r><w:r><w:t>retention</w:t></w:r></w:p></w:document>"
        ])
        XCTAssertEqual(indexer.contentExcerpt(at: word), "Customer retention")
        let deck = try office("lecture.pptx", parts: [
            "ppt/slides/slide10.xml": "<p><t>Repeat purchase rate</t></p>",
            "ppt/slides/slide2.xml": "<p><t>First purchases</t></p>",
            "ppt/slideMasters/slideMaster1.xml": "<p><t>Template noise</t></p>"
        ])
        XCTAssertEqual(indexer.contentExcerpt(at: deck), "First purchases\nRepeat purchase rate")
        let workbook = try office("picks.xlsx", parts: [
            "xl/workbook.xml": "<workbook><sheets><sheet name='Winner picks'/></sheets></workbook>",
            "xl/sharedStrings.xml": "<sst><si><t>Forecast team</t></si></sst>",
            "xl/worksheets/sheet1.xml": "<worksheet><row><c t='s'><v>0</v></c><c t='inlineStr'><is><t>Week number</t></is></c><c><v>17</v></c></row></worksheet>"
        ])
        let result = indexer.contentExcerpt(at: workbook)
        for text in ["Winner picks", "Forecast team", "Week number", "17"] { XCTAssertTrue(result.contains(text)) }
        XCTAssertFalse(result.contains("0"))
    }

    func testOversizedDeflatedMemberRetainsOnlyBoundedPrefix() throws {
        let xml = "<doc><p><t>Budget slides " + String(repeating: "numbers ", count: 200_000) + "</t></p></doc>"
        let file = try office("giant.docx", parts: ["word/document.xml": xml])
        let text = FolderIndexer(maximumTextCharacters: 256).contentExcerpt(at: file)
        XCTAssertTrue(text.hasPrefix("Budget slides"))
        XCTAssertLessThanOrEqual(text.count, 256)
    }

    func testNotebookCapturesHeadingsAndCodeAndOmitsOutputsAndMetadata() throws {
        let file = root.appendingPathComponent("work.ipynb")
        let contents = ##"{"metadata":{"secret":"metadata only"},"cells":[{"cell_type":"code","source":["plot(hourly_activity)"],"outputs":[{"text":"old output"}]},{"cell_type":"markdown","source":"# Daily sleep chart"}]}"##
        try contents.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(FolderIndexer().contentExcerpt(at: file), "# Daily sleep chart\nplot(hourly_activity)")
    }

    private func chart(_ url: URL, label: String?) throws {
        let width = 1000, height = 240
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let label {
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 48, nil)
            let line = NSAttributedString(string: label, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
            ])
            context.textPosition = CGPoint(x: 30, y: 130)
            CTLineDraw(CTLineCreateWithAttributedString(line), context)
        }
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    func testChartOCRAndBlankImageCaching() async throws {
        let indexer = FolderIndexer()
        let chartURL = root.appendingPathComponent("chart.png")
        try chart(chartURL, label: "Hourly Activity")
        try chart(root.appendingPathComponent("blank.png"), label: nil)
        let initial = await indexer.index(folder: root)
        let recognized = try XCTUnwrap(initial.files.first { $0.name == "chart.png" })
        XCTAssertTrue(recognized.contentExcerpt.localizedCaseInsensitiveContains("Hourly Activity"), recognized.contentExcerpt)
        let blank = try XCTUnwrap(initial.files.first { $0.name == "blank.png" })
        XCTAssertEqual(blank.contentExcerpt, "")
        let revision = try XCTUnwrap(blank.contentExtractionRevision)

        // An unchanged blank result from this extractor must skip Vision, even if it could now recognize text.
        let prior = IndexedFile(url: chartURL, contentExcerpt: "", modifiedAt: recognized.modifiedAt,
                                fileSize: recognized.fileSize, typeLabel: "Image", contentExtractionRevision: revision)
        let cached = await indexer.index(folder: root, previousFiles: [prior, blank])
        XCTAssertEqual(cached.files.first { $0.name == "chart.png" }?.contentExcerpt, "")
        let refreshed = await indexer.index(folder: root, previousFiles: cached.files, invalidatedPaths: [chartURL.path])
        XCTAssertTrue(try XCTUnwrap(refreshed.files.first { $0.name == "chart.png" }).contentExcerpt
            .localizedCaseInsensitiveContains("Hourly Activity"))
    }
}
