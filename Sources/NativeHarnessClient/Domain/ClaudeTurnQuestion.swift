import Foundation
import Markdown

enum ClaudeTurnQuestion {
    static let readLimit: UInt64 = 1_048_576

    static func isOnlyQuoted(_ message: String) -> Bool {
        var reading = Reading()
        reading.visit(Document(parsing: message))
        return reading.quoted.contains(where: asks) && !reading.own.contains(where: asks)
    }

    static func message(id: String, in transcript: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: transcript) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > readLimit ? size - readLimit : 0)
        guard let tail = try? handle.readToEnd() else { return nil }
        let wanted = Data(id.utf8)
        for line in tail.split(separator: 10).reversed() where line.range(of: wanted) != nil {
            guard let value = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  value["uuid"] as? String == id, value["type"] as? String == "assistant" else { continue }
            let content = (value["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            return content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                .joined(separator: "\n")
        }
        return nil
    }

    private static func asks(_ text: String) -> Bool {
        text.contains(/[?؟]["'”’»)*_\]]*(?:\s|$)|？|か(?:。|\s*$)/)
    }

    private struct Reading: MarkupWalker {
        var own: [String] = []
        var quoted: [String] = []
        private var quotes = 0

        private mutating func keep(_ text: String) {
            if quotes > 0 { quoted.append(text) } else { own.append(text) }
        }

        mutating func visitBlockQuote(_ quote: BlockQuote) {
            quotes += 1
            descendInto(quote)
            quotes -= 1
        }

        mutating func visitCodeBlock(_ block: CodeBlock) { quoted.append(block.code) }
        mutating func visitHTMLBlock(_ block: HTMLBlock) { keep(block.rawHTML) }
        mutating func visitParagraph(_ paragraph: Paragraph) { keep(paragraph.plainText) }
        mutating func visitHeading(_ heading: Heading) { keep(heading.plainText) }
        mutating func visitTableCell(_ cell: Table.Cell) { keep(cell.plainText) }
    }
}
