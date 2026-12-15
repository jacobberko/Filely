import Foundation

/// Jupyter output can contain base64 images, dependencies and megabytes of logs. Index authored cells only.
enum NotebookText {
    private struct Notebook: Decodable {
        let cells: [Cell]
    }

    private struct Cell: Decodable {
        let cell_type: String
        let source: [String]

        private enum CodingKeys: String, CodingKey { case cell_type, source }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            cell_type = try values.decodeIfPresent(String.self, forKey: .cell_type) ?? ""
            if let lines = try? values.decode([String].self, forKey: .source) {
                source = lines
            } else {
                source = (try? values.decode(String.self, forKey: .source)).map { [$0] } ?? []
            }
        }
    }

    static func excerpt(at url: URL, characterLimit: Int) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let notebook = try? JSONDecoder().decode(Notebook.self, from: data) else { return nil }
        var parts: [String] = []
        var remaining = characterLimit
        // Markdown headings and explanations usually identify a notebook better than its import statements.
        for kind in ["markdown", "raw", "code"] {
            for cell in notebook.cells where cell.cell_type == kind {
                guard remaining > 0, !Task.isCancelled else { break }
                var cellText = ""
                var cellBudget = min(remaining, 1_600)
                for line in cell.source {
                    guard cellBudget > 0 else { break }
                    let piece = line.prefix(cellBudget)
                    cellText.append(contentsOf: piece)
                    cellBudget -= piece.count
                }
                if !cellText.isEmpty {
                    parts.append(cellText)
                    remaining -= cellText.count + 1
                }
            }
        }
        return parts.joined(separator: "\n")
    }
}
