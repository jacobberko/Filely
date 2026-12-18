import FilelyCore
import Foundation
import NaturalLanguage

@main
struct ParityTest {
    static func main() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func file(_ path: String, _ body: String = "", _ age: Int = 0) -> IndexedFile {
            IndexedFile(url: URL(fileURLWithPath: "/fixtures/" + path),
                        contentExcerpt: body, modifiedAt: now.addingTimeInterval(-Double(age) * 86_400))
        }
        let files: [IndexedFile] = [
            file("Careers/Résumé final.PDF", "Distributed systems computer vision and robotics", 4),
            file("Careers/Resume draft.pdf", "Distributed systems computer vision and robotics", 157),
            file("Careers/Resume.docx", "Software engineer compiler", 5),
            file("Resume/Photo.png"),
            file("Operators/Unsigned office agreement.pdf", "Signature needed", 3),
            file("Operators/Signed office contract.pdf", "Signature received", 79),
            file("Office/Costs.xlsx", "Tax expenses", 0),
            file("Reports/Budget v2.csv", "Tax expense expense estimate", 31),
            file("Reports/Budget v3.csv", "Office supplies tax", 4),
            file("Reports/Budget draft.csv", "Office supplies tax", 27),
            file("Tax/Budget.pptx", "Projections for 2025 and beyond", 43),
            file("Tax/Budget.pdf", "Projections", 13),
            file("Notes/lecture 17.pdf", String(repeating: "operators precedence ", count: 100)),
            file("Notes/homework 17 questions.PDF", "Debugging expressions"),
            file("Notes/homework 17 answers.PDF", "Operators precedence assignment"),
            file("Tests/Screenshot.png", "Office", 13),
            file("Tests/Screenshot.jpg", "Office", 13),
            file("Tests/No extension"),
            file("Assets/empty.pdf")
        ]
        let requests: [(String, Int)] = [
            ("", 10), ("the and", 10), ("absentnonsense", 5), ("Tax budget", 0),
            ("Budget expense tax", 1), ("Send the latest CV", 5), ("Final resume as PDF", 3),
            ("A Word version of the resume", 5), ("Please send office contract signed", 10),
            ("Send the unsigned agreement", 10), ("Attachment as PDF or Word", 10),
            ("Budget projections, not PDF", 5), ("Share budget slides as a PowerPoint", 10),
            ("Tax budget spreadsheet as CSV", 5), ("Latest budget v2 estimate", 20),
            ("Most recent 2025 budget", 3), ("debugging assignment 17", 3),
            ("Precedence", 3), ("Lecture 17 operators", 20), ("Operators costs", 10),
            ("Office", 10), ("Screenshot", 10), ("Photo", 3), ("Empty", 1),
            ("Asset priorities", 4), ("Send office as JPEG", 10), ("Tax as ZIP", 3),
            ("Office as PNG or JPG", 1), ("Tests", 10), ("No extension", 3)
        ]
        var checks = 0
        for semantic in [false, true] {
            let standard = FileRanker(semanticReranking: semantic)
            let prepared = PreparedFileRanker(files: files, semanticReranking: semantic)
            for (text, limit) in requests {
                let query = CapturedContext(text: text, source: "Parity", capturedAt: now)
                let expected = standard.rank(files: files, context: query, limit: limit)
                let actual = prepared.rank(context: query, limit: limit)
                precondition(expected.map(\.id) == actual.map(\.id), "File order differed for \(text)")
                for (left, right) in zip(expected, actual) {
                    precondition(left.reason == right.reason, "Explanation differed for \(text)")
                    precondition(abs(left.score - right.score) < 1e-9, "Score differed for \(text)")
                }
                checks += 1
            }
        }
        precondition(PreparedFileRanker(files: []).rank(context: CapturedContext(text: "Tax", source: "Parity")).isEmpty)
        print("Passed \(checks) comparisons and empty snapshot check. English embedding available: \(NLEmbedding.sentenceEmbedding(for: .english) != nil)")
    }
}
