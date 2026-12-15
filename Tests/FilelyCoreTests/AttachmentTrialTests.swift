import Foundation
import XCTest
@testable import FilelyCore

final class AttachmentTrialTests: XCTestCase {
    func testOnlyNewGmailAttachmentLinksCountAndBatchSourcesStaySeparate() {
        var observer = AttachmentObserver()
        let base = ["previous": "old.pdf"]
        func see(_ picker: String?, _ seconds: TimeInterval, _ chips: [String:String], _ names: Set<String> = []) -> [AttachmentTrial.Entry] {
            observer.observe(pickerID: picker, draft: .init(scope: "draft1", completed: chips, uploading: false, capturedAt: seconds), selectedNames: names, now: seconds)
        }
        XCTAssertTrue(see(nil, 0, base).isEmpty)
        XCTAssertTrue(see("p", 1, base).isEmpty)
        observer.suggestionsShown(in: "p", usedPretrained: false, now: 1.3)
        observer.suggestionsShown(in: "p", usedPretrained: true, now: 1.8)
        observer.suggestionAttempted(in: "p", name: "report.pdf")
        observer.suggestionAccepted(in: "p", name: "report.pdf")
        XCTAssertTrue(see(nil, 2, base).isEmpty)
        let withSuggested = ["previous":"old.pdf", "new":"report.pdf"]
        let suggested = see(nil, 3, withSuggested)
        XCTAssertEqual(suggested.map(\.source), [.suggestion]); XCTAssertEqual(suggested.first?.firstSuggestionMilliseconds, 300)
        XCTAssertEqual(suggested.first?.pretrainedMilliseconds, 800); XCTAssertEqual(suggested.first?.usedPretrained, true)
        XCTAssertTrue(see(nil, 4, withSuggested).isEmpty)
        XCTAssertTrue(see("p2", 5, withSuggested, ["one.pdf", "two.pdf"]).isEmpty)
        var batch = withSuggested; batch["f1"] = "one.pdf"; batch["f2"] = "two.pdf"
        XCTAssertEqual(see(nil, 6, batch).map(\.source), [.picker, .picker])
        XCTAssertTrue(see(nil, 7, batch).isEmpty)
    }

    func testCancellationFailureScopeSwitchAndMissingSelection() {
        var observer = AttachmentObserver()
        func see(_ id: String?, _ t: Double, _ scope: String = "a", _ chips: [String:String] = [:], _ selected: Set<String> = []) -> [AttachmentTrial.Entry] {
            observer.observe(pickerID: id, draft: .init(scope: scope, completed: chips, uploading: false, capturedAt: t), selectedNames: selected, now: t)
        }
        _ = see("cancel", 0); XCTAssertTrue(see(nil, 1).isEmpty)
        XCTAssertTrue(see(nil, 12, "a", ["unrelated":"late.pdf"]).isEmpty)
        _ = see("failed", 13, "a", [:], ["test.pdf"])
        observer.suggestionAttempted(in: "failed", name: "test.pdf")
        XCTAssertEqual(see(nil, 14, "a", ["m":"test.pdf"]).map(\.source), [.unclassified])
        _ = see("switch", 15, "a", [:], ["other"])
        XCTAssertTrue(see(nil, 16, "b", ["b1":"other"]).isEmpty)
        _ = see("too-fast-to-read-selection", 17, "b", ["b1":"other"])
        XCTAssertEqual(see(nil, 18, "b", ["b1":"other", "b2":"unseen"]).map(\.source), [.unclassified])
    }

    func testSlowUploadsMustFinishAndOldPendingUploadsAreExcluded() {
        var observer = AttachmentObserver()
        func sample(_ picker: String?, _ time: Double, _ uploading: Bool, _ chips: [String:String]) -> [AttachmentTrial.Entry] {
            observer.observe(pickerID: picker, draft: .init(scope: "draft", completed: chips, uploading: uploading, capturedAt: time), selectedNames: ["large.zip"], now: time)
        }
        _ = sample("a", 0, false, [:]); XCTAssertTrue(sample(nil, 2, true, [:]).isEmpty)
        XCTAssertTrue(sample(nil, 90, true, [:]).isEmpty)
        XCTAssertEqual(sample(nil, 92, false, ["large":"large.zip"]).map(\.source), [.picker])
        _ = sample("b", 100, true, ["large":"large.zip"])
        XCTAssertTrue(sample(nil, 104, false, ["large":"large.zip", "older":"before.pdf"]).isEmpty)
    }

    func testAttachmentLinkRequiresACompletedGmailURLAndStripsOnlySize() {
        let real = "https://mail.google.com/mail/u/0/?view=att&realattid=f_test&disp=safe"
        let attachment = GmailAttachmentLink.parse(url: real, label: "Résumé (final).pdf (138K)")
        XCTAssertEqual(attachment?.name, "Résumé (final).pdf"); XCTAssertEqual(attachment?.id, "f_test")
        XCTAssertNil(GmailAttachmentLink.parse(url: real.replacingOccurrences(of: "mail.google.com", with: "example.org"), label: "copy.pdf"))
        XCTAssertNil(GmailAttachmentLink.parse(url: "https://mail.google.com/?view=att", label: "uploading"))
    }

    func testLedgerDedupPersistsCapsAndPreservesUnreadableData() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("trial.json")
        let event = AttachmentTrial.Entry(source: .suggestion, firstSuggestionMilliseconds: 420, pretrainedMilliseconds: 420, usedPretrained: true)
        XCTAssertEqual(try AttachmentTrial.load(at: file).entries.count, 0)
        XCTAssertEqual(try AttachmentTrial.record([event, event], at: file).entries.count, 1)
        let more = (0..<30).map { _ in AttachmentTrial.Entry(source: .picker, firstSuggestionMilliseconds: nil, pretrainedMilliseconds: nil, usedPretrained: false) }
        let result = try AttachmentTrial.record(more, at: file)
        XCTAssertTrue(result.isComplete); XCTAssertEqual(result.suggestedCount, 1); XCTAssertEqual(result.manualCount, 19)
        XCTAssertEqual(result.medianSuggestionMilliseconds, 420); XCTAssertEqual(result.pretrainedSuggestedCount, 1)
        XCTAssertEqual(try AttachmentTrial.load(at: file), result)
        let broken = Data("{broken".utf8); try broken.write(to: file)
        XCTAssertThrowsError(try AttachmentTrial.record([event], at: file)); XCTAssertEqual(try Data(contentsOf: file), broken)
    }
}
