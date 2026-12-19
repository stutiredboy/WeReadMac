import CoreData
import Foundation
import UniformTypeIdentifiers

enum NotesExportFormat: String {
    case markdown = "md"
    case json

    var contentType: UTType {
        switch self {
        case .markdown: return UTType(filenameExtension: "md") ?? .plainText
        case .json: return .json
        }
    }

    func filename(bookTitle: String?, date: Date = Date()) -> String {
        if let bookTitle {
            return "\(Self.sanitizedTitle(bookTitle)) - 笔记.\(rawValue)"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "WeRead Notes - \(formatter.string(from: date)).\(rawValue)"
    }

    static func sanitizedTitle(_ title: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let cleaned = title.components(separatedBy: invalid).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        // Leave room for the suffix on volumes with a 255-byte component limit.
        var result = ""
        for character in cleaned {
            guard result.utf8.count + character.utf8.count <= 220 else { break }
            result.append(character)
        }
        return result.isEmpty ? "未知书籍" : result
    }
}

final class NotesExportService {
    private let store: NotesStore
    private let dateFormatter: DateFormatter
    private let isoFormatter: ISO8601DateFormatter

    init(store: NotesStore = .shared) {
        self.store = store
        self.dateFormatter = DateFormatter()
        self.dateFormatter.dateFormat = "yyyy-MM-dd HH:mm"
        self.isoFormatter = ISO8601DateFormatter()
        self.isoFormatter.formatOptions = [.withInternetDateTime]
    }

    // MARK: - Markdown Export

    func exportToMarkdown(books: [Book]) -> String {
        books.map { exportToMarkdown(book: $0) }.joined(separator: "\n\n---\n\n")
    }

    func exportToMarkdown(book: Book) -> String {
        let result = BookSearchResult(book: book, highlights: book.visibleHighlights, thoughts: book.visibleThoughts)
        return exportToMarkdown(book: BookNotes(result))
    }

    private func markdownBlockquoteLines(prefix: String = "", text: String) -> [String] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return normalized.components(separatedBy: "\n").enumerated().map { index, line in
            let content = index == 0 ? prefix + line : line
            return content.isEmpty ? ">" : "> \(content)"
        }
    }

    func exportToMarkdown(book: BookNotes, chapters: [BookNotes.Chapter]? = nil) -> String {
        let chapters = chapters ?? book.chapters()
        let highlightCount = chapters.reduce(0) { $0 + $1.highlights.count }
        let thoughtCount = chapters.reduce(0) { $0 + $1.thoughts.count }
        var lines = [String]()

        lines.append("# \(book.title)")
        lines.append("")
        lines.append("**作者**: \(book.author)  ")
        lines.append("**导出时间**: \(dateFormatter.string(from: Date()))  ")
        lines.append("**划线数**: \(highlightCount) | **想法数**: \(thoughtCount)")

        for chapter in chapters {
            lines.append("")
            lines.append("---")
            lines.append("")
            lines.append("## \(chapter.title)")

            if !chapter.highlights.isEmpty {
                lines.append("")
                lines.append("### 划线")

                for h in chapter.highlights {
                    lines.append("")
                    lines.append(contentsOf: markdownBlockquoteLines(text: h.text))
                    lines.append(">")
                    let date = h.createdAt.map { dateFormatter.string(from: $0) } ?? ""
                    lines.append("> — *\(h.typeName)* · \(date)")
                }
            }

            if !chapter.thoughts.isEmpty {
                lines.append("")
                lines.append("### 想法")

                for t in chapter.thoughts {
                    lines.append("")
                    if let passage = t.passageText, !passage.isEmpty {
                        lines.append(contentsOf: markdownBlockquoteLines(prefix: "**原文**: ", text: passage))
                        lines.append(">")
                    }
                    lines.append(contentsOf: markdownBlockquoteLines(prefix: "**想法**: ", text: t.thoughtText))
                    lines.append(">")
                    let date = t.createdAt.map { dateFormatter.string(from: $0) } ?? ""
                    lines.append("> — \(date)")
                }
            }
        }

        return lines.joined(separator: "\n")
    }

    // MARK: - JSON Export

    func exportToJSON(books: [Book]) -> String {
        let booksData = books.map { jsonForBook($0) }
        let root: [String: Any] = [
            "exportedAt": isoFormatter.string(from: Date()),
            "version": "1.0",
            "books": booksData
        ]
        return jsonPrettyString(root) ?? "{}"
    }

    func exportToJSON(book: Book) -> String {
        exportToJSON(books: [book])
    }

    private func jsonForBook(_ book: Book) -> [String: Any] {
        var dict: [String: Any] = [
            "bookId": book.bookId ?? "",
            "title": book.displayTitle,
            "author": book.displayAuthor
        ]
        if let coverURL = book.coverURL { dict["coverURL"] = coverURL }

        dict["highlights"] = book.visibleHighlights.map { h -> [String: Any] in
            var item: [String: Any] = [
                "highlightId": h.highlightId ?? "",
                "text": h.text ?? "",
                "highlightType": h.highlightType ?? "straight",
                "createdAt": h.createdAt.map { isoFormatter.string(from: $0) } ?? ""
            ]
            if let colorStyle = h.colorStyle { item["colorStyle"] = colorStyle.intValue }
            if let styleRaw = h.styleRaw { item["styleRaw"] = styleRaw.intValue }
            if let v = h.chapterUid { item["chapterUid"] = v }
            if let v = h.chapterTitle { item["chapterTitle"] = v }
            if let v = h.range { item["range"] = v }
            return item
        }

        dict["thoughts"] = book.visibleThoughts.map { t -> [String: Any] in
            var item: [String: Any] = [
                "thoughtId": t.thoughtId ?? "",
                "thoughtText": t.thoughtText ?? "",
                "createdAt": t.createdAt.map { isoFormatter.string(from: $0) } ?? ""
            ]
            if let v = t.reviewId { item["reviewId"] = v }
            if let v = t.passageText { item["passageText"] = v }
            if let v = t.chapterUid { item["chapterUid"] = v }
            if let v = t.chapterTitle { item["chapterTitle"] = v }
            if let v = t.range { item["range"] = v }
            if let v = t.updatedAt { item["updatedAt"] = isoFormatter.string(from: v) }
            return item
        }

        return dict
    }

    // MARK: - Helpers

    private func jsonPrettyString(_ obj: Any) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
