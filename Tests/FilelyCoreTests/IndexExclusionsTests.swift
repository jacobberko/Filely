import Foundation
import XCTest
@testable import FilelyCore

final class IndexExclusionsTests: XCTestCase {
    func testProjectRulesPruneReportsWithoutHidingUnrelatedFilesWithTheSameNames() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        let project = root.appendingPathComponent("Filely")
        let cases = project.appendingPathComponent("evaluation/private/run-01")
        let real = root.appendingPathComponent("course/evaluation")
        for directory in [cases, real] { try manager.createDirectory(at: directory, withIntermediateDirectories: true) }
        let testReport = cases.appendingPathComponent("report.md")
        let realReport = real.appendingPathComponent("report.md")
        let projectNotes = project.appendingPathComponent("WALKTHROUGH.md")
        for file in [testReport, realReport, projectNotes] {
            try "chart".write(to: file, atomically: true, encoding: .utf8)
        }
        let before = await FolderIndexer().index(folder: root)
        XCTAssertEqual(before.files.count, 3)
        try "evaluation\nWALKTHROUGH.md\n".write(to: project.appendingPathComponent(".filelyignore"), atomically: true, encoding: .utf8)
        let after = await FolderIndexer().index(folder: root, previousFiles: before.files)
        XCTAssertEqual(after.files.map(\.url.path), [realReport.standardizedFileURL.path])
        let inside = await FolderIndexer().index(folder: cases)
        XCTAssertTrue(inside.files.isEmpty)
    }
}
