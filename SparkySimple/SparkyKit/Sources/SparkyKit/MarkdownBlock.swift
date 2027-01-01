import Foundation

/// The few kinds of Markdown an answer uses. SwiftUI draws bold and links
/// inside a line itself, but not lists and headings.
public enum MarkdownBlock: Sendable, Hashable {
    case paragraph(String)
    case heading(String)
    case item(marker: String, text: String)

    public static func blocks(in markdown: String) -> [MarkdownBlock] {
        var result: [MarkdownBlock] = []
        var paragraph: [String] = []
        func endParagraph() {
            if !paragraph.isEmpty {
                result.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph = []
            }
        }
        for line in markdown.components(separatedBy: .newlines) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.isEmpty || text.allSatisfy({ $0 == "-" }) && text.count >= 3 {
                endParagraph()
            } else if let heading = text.firstMatch(of: /^#{1,6}\s+(.+)$/) {
                endParagraph()
                result.append(.heading(String(heading.1)))
            } else if let item = text.firstMatch(of: /^[-*•]\s+(.+)$/) {
                endParagraph()
                result.append(.item(marker: "•", text: String(item.1)))
            } else if let item = text.firstMatch(of: /^(\d+)[.)]\s+(.+)$/) {
                endParagraph()
                result.append(.item(marker: "\(item.1).", text: String(item.2)))
            } else if text.hasPrefix("|") {
                endParagraph()
                let cells = text.split(separator: "|")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                let isRule = cells.allSatisfy { $0.allSatisfy { "-: ".contains($0) } }
                if !isRule { result.append(.paragraph(cells.joined(separator: " · "))) }
            } else {
                paragraph.append(text)
            }
        }
        endParagraph()
        return result
    }
}
