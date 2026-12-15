import XCTest
@testable import FilelyCore

final class AttachmentFormatTests: XCTestCase {
    func testCurrentRequestsAndUnrelatedFormats() {
        let schedule = AttachmentFormatIntent(query: "I'm sending the festival schedule in Word so you can edit the lineup.")
        XCTAssertTrue(schedule.permits("DOCX"))
        XCTAssertFalse(schedule.permits("pdf"))
        let notebook = AttachmentFormatIntent(query: "Here's the notebook for the garden simulation so you can rerun the cells.")
        XCTAssertEqual(notebook.extensions, ["ipynb"])
        XCTAssertTrue(AttachmentFormatIntent(query: "Here’s the notebook from our meeting.").extensions.isEmpty)
        XCTAssertFalse(AttachmentFormatIntent(query: "Please send the slides on working in teams.").permits("txt"))
        XCTAssertEqual(AttachmentFormatIntent(query: "I'm sending the PNG.").extensions, ["png"])
    }

    func testNamedArtifactsAndExplicitImageFamilies() {
        let image = AttachmentFormatIntent(query: "Can you send the image that plots rainfall by month?")
        XCTAssertTrue(image.permits("svg"))
        XCTAssertTrue(image.permits("gif"))
        XCTAssertFalse(image.permits("pdf"))
        let deck = AttachmentFormatIntent(query: "Could you send the short slide deck on the spring garden fundraiser?")
        XCTAssertTrue(deck.permits("pptx"))
        XCTAssertTrue(deck.permits("pdf"))
        XCTAssertFalse(deck.permits("txt"))
        let sheet = AttachmentFormatIntent(query: "Please send me the June budget spreadsheet.")
        XCTAssertTrue(sheet.permits("xlsx"))
        XCTAssertTrue(sheet.permits("csv"))
        XCTAssertFalse(sheet.permits("pdf"))
        XCTAssertEqual(AttachmentFormatIntent(query: "Please send the .docx file.").extensions, ["docx"])
        XCTAssertTrue(AttachmentFormatIntent(query: "Could you send me the figure for my slide deck?").extensions.isEmpty)
        XCTAssertTrue(AttachmentFormatIntent(query: "Please send the report about image classification.").extensions.isEmpty)
        XCTAssertTrue(AttachmentFormatIntent(query: "Please send me the image classification report.").extensions.isEmpty)
    }

    func testStandaloneFormatQualifiesThePrecedingAttachment() {
        XCTAssertEqual(AttachmentFormatIntent(query: "Please send the spreadsheet. As a PDF, please.").extensions, ["pdf"])
        XCTAssertEqual(AttachmentFormatIntent(query: "Please send the spreadsheet. PDF please.").extensions, ["pdf"])
        XCTAssertEqual(AttachmentFormatIntent(query: "PDF please").extensions, ["pdf"])
        XCTAssertTrue(AttachmentFormatIntent(query: "Yesterday I saved it as a PDF.").extensions.isEmpty)
    }

    func testLaterRequestedOutputOverridesTheGenericAttachmentFamily() {
        let deck = AttachmentFormatIntent(query: "Could you send the short slide deck on our garden fundraiser? I want the short version for volunteers, as a PowerPoint.")
        XCTAssertTrue(deck.permits("pptx"))
        XCTAssertFalse(deck.permits("pdf"))
        XCTAssertFalse(deck.permits("key"))
        let sheet = AttachmentFormatIntent(query: "Please send the budget spreadsheet. I need the June version as CSV.")
        XCTAssertEqual(sheet.extensions, ["csv"])
        let image = AttachmentFormatIntent(query: "Here's the image. I need a copy in PNG or JPEG.")
        XCTAssertEqual(image.extensions, ["jpeg", "jpg", "png"])
        XCTAssertEqual(AttachmentFormatIntent(query: "Please send the spreadsheet as CSV. Here's the spreadsheet we discussed.").extensions, ["csv"])
        let either = AttachmentFormatIntent(query: "Please send the spreadsheet as CSV. Or send it as XLSX.")
        XCTAssertEqual(either.extensions, ["csv", "xlsx"])
        let extra = AttachmentFormatIntent(query: "Please attach the slides. Also send a copy as PNG.")
        XCTAssertTrue(extra.permits("pdf"))
        XCTAssertTrue(extra.permits("png"))
    }

    func testAlternativesAndExclusions() {
        let either = AttachmentFormatIntent(query: "Please attach my resume as PDF or a Word document.")
        XCTAssertTrue(either.permits("pdf"))
        XCTAssertTrue(either.permits("docx"))
        XCTAssertFalse(either.permits("png"))
        let negative = AttachmentFormatIntent(query: "Don't send me the PDF; attach the Word document.")
        XCTAssertTrue(negative.permits("docx"))
        XCTAssertFalse(negative.permits("pdf"))
        let onlyNegative = AttachmentFormatIntent(query: "Please send the proposal, but not as a PDF.")
        XCTAssertFalse(onlyNegative.permits("pdf"))
        XCTAssertTrue(onlyNegative.permits("pages"))
        let negatedOutput = AttachmentFormatIntent(query: "Don't send the June schedule as a PDF.")
        XCTAssertFalse(negatedOutput.permits("pdf"))
        XCTAssertTrue(negatedOutput.permits("docx"))
        let alternatives = AttachmentFormatIntent(query: "Please send a spreadsheet as a PDF or PNG.")
        XCTAssertEqual(alternatives.extensions, ["pdf", "png"])
        XCTAssertTrue(AttachmentFormatIntent(query: "Please send a PDF or anything else you have.").extensions.isEmpty)
    }

    func testHistoricalAndIncidentalMentionsDoNotFilterTheAttachment() {
        for query in ["Yesterday I sent it as a PDF. Please attach the schedule.",
                      "Please send the schedule we previously viewed in Word.",
                      "Can you send the chart from the PDF?",
                      "Please send the word count for the essay.",
                      "My team usually works in Word. Please send the schedule.",
                      "I'd like the schedule, not necessarily in Word.",
                      "No need to send a PDF. Here's the schedule.",
                      "I don't need a PDF. Please send the updated schedule."] {
            let format = AttachmentFormatIntent(query: query)
            XCTAssertTrue(format.extensions.isEmpty, query)
            XCTAssertTrue(format.excludedExtensions.isEmpty, query)
        }
    }

    func testNativeScorerUsesTheConstraintWhenTheTargetIsMissing() {
        let pdf = IndexedFile(url: URL(fileURLWithPath: "/sample/June schedule.pdf"))
        let word = IndexedFile(url: URL(fileURLWithPath: "/sample/June schedule.docx"))
        let context = CapturedContext(text: "Please send the June schedule in Word.", source: "test")
        let ranker = FileRanker(semanticReranking: false)
        XCTAssertEqual(ranker.rank(files: [pdf, word], context: context).map(\.id), [word.id])
        XCTAssertTrue(ranker.rank(files: [pdf], context: context).isEmpty)
    }
}
