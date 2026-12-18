import Foundation
import XCTest
@testable import FilelyCore

final class PreparedFileRankerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func file(_ path: String, _ text: String = "", daysOld: Double = 0) -> IndexedFile {
        IndexedFile(url: URL(fileURLWithPath: "/examples/" + path), contentExcerpt: text,
                    modifiedAt: now.addingTimeInterval(-daysOld * 86_400))
    }

    private func request(_ text: String) -> CapturedContext {
        CapturedContext(text: text, source: "Sample draft", capturedAt: now)
    }

    func testLexicalShortlistMatchesStandardLexicalScoresAcrossFormatChanges() {
        let files = [
            file("Notes/Résumé final.PDF", "Engineering and science", daysOld: 15),
            file("Notes/Resume draft.pdf", "Software engineering", daysOld: 45),
            file("Notes/Resume.docx", "Software engineering advisor"),
            file("Resume/Shipping.pdf", "Postage"),
            file("Notes/Orion proposal v2.pdf", "Orion quarterly revenue", daysOld: 80),
            file("Notes/Orion proposal v3.pdf", "Orion revenue"),
            file("Revenue/Budget.csv", String(repeating: "Revenue ", count: 100))
        ]
        let expectedRanker = FileRanker(semanticReranking: false)
        let prepared = PreparedFileRanker(files: files, semanticReranking: false)
        for text in ["Send the latest CV as a PDF", "Resume as Word", "final resume, not PDF",
                     "latest Orion proposal v2", "Orion revenue", "revenue as a PDF", "nothing matching"] {
            let context = request(text)
            let expected = expectedRanker.rank(files: files, context: context, limit: 10)
            let actual = prepared.rank(context: context, limit: 10)
            XCTAssertEqual(actual.map(\.id), expected.map(\.id), text)
            XCTAssertEqual(actual.map(\.reason), expected.map(\.reason), text)
            for (left, right) in zip(actual, expected) {
                XCTAssertEqual(left.score, right.score, accuracy: 1e-9, text)
            }
        }
    }

    func testRebuiltIndexDropsRemovedFileAndSupersededContentsAtSamePath() {
        let initial = PreparedFileRanker(files: [file("first.pdf", "Polar expedition"), file("second.pdf", "Expedition")],
                                         semanticReranking: false)
        let updated = PreparedFileRanker(files: [file("first.pdf", "Town council")], semanticReranking: false)
        XCTAssertEqual(initial.rank(context: request("Expedition")).count, 2)
        XCTAssertTrue(updated.rank(context: request("Expedition")).isEmpty)
        XCTAssertEqual(updated.rank(context: request("council")).first?.file.name, "first.pdf")
        XCTAssertTrue(initial.rank(context: request("council")).isEmpty)
    }

    func testTiesKeepFileOrderAndFolderMatchesAloneAreInsufficient() {
        let files = (0..<15).map { file("batch-\($0)/export.pdf", "Delta forecast") }
        let prepared = PreparedFileRanker(files: files, semanticReranking: false)
        XCTAssertEqual(prepared.rank(context: request("forecast"), limit: 10).map(\.id), files.prefix(10).map(\.id))
        XCTAssertTrue(prepared.rank(context: request("batch")).isEmpty)
        XCTAssertTrue(prepared.rank(context: request("forecast"), limit: 0).isEmpty)
    }
}
