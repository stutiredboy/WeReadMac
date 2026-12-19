import CoreData

struct NotesImportSummary: Equatable {
    fileprivate(set) var importedBooks = 0
    fileprivate(set) var importedHighlights = 0
    fileprivate(set) var importedThoughts = 0
    fileprivate(set) var skippedHighlights = 0
    fileprivate(set) var skippedThoughts = 0
    var skippedDuplicates: Int { skippedHighlights + skippedThoughts }
}

enum NotesImportError: LocalizedError {
    case unreadableFile
    case invalidJSON
    case unsupportedVersion
    case invalidFormat(String)
    case noNotes
    case saveFailed

    var errorDescription: String? {
        switch self {
        case .unreadableFile: return "无法读取备份文件，请检查文件是否存在并允许访问。"
        case .invalidJSON: return "文件为空或 JSON 已损坏，请重新选择完整的备份文件。"
        case .unsupportedVersion: return "不支持此备份版本，请选择 WeReadMac 导出的 1.0 版 JSON 备份。"
        case .invalidFormat(let reason): return "备份格式不正确，\(reason)。未导入任何数据。"
        case .noNotes: return "备份中没有可导入的划线或想法。"
        case .saveFailed: return "无法将笔记保存到本地数据库，本次导入已撤销。请检查磁盘空间后重试。"
        }
    }
}

private func nonBlank(_ value: String?) -> String? {
    guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return value
}

private struct NotesBackup: Decodable {
    struct BookEntry: Decodable {
        let bookId: String
        let title, author, coverURL: String?
        let highlights: [HighlightEntry]
        let thoughts: [ThoughtEntry]
    }

    struct HighlightEntry: Decodable {
        let highlightId, text, highlightType: String
        let colorStyle, styleRaw: Int16?
        let chapterUid, chapterTitle, range: String?
        let createdAt: Date
    }

    struct ThoughtEntry: Decodable {
        let thoughtId, thoughtText: String
        let reviewId, passageText, chapterUid, chapterTitle, range: String?
        let createdAt: Date
        let updatedAt: Date?
    }

    let version: String
    let exportedAt: Date?
    let books: [BookEntry]

    static func decode(_ data: Data) throws -> NotesBackup {
        // JSONDecoder's ISO 8601 parser can normalize invalid dates (e.g. November 31).
        func formatter(_ format: String) -> DateFormatter {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = format
            formatter.isLenient = false
            return formatter
        }
        let seconds = formatter("yyyy-MM-dd'T'HH:mm:ssXXXXX")
        let milliseconds = formatter("yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            let formatter = value.contains(".") ? milliseconds : seconds
            guard let date = formatter.date(from: value) else {
                throw NotesImportError.invalidFormat("日期字段 \(decoder.codingPath.last?.stringValue ?? "") 不是有效的 ISO 8601 时间")
            }
            return date
        }
        let backup: NotesBackup
        do {
            backup = try decoder.decode(NotesBackup.self, from: data)
        } catch let error as NotesImportError {
            throw error
        } catch DecodingError.dataCorrupted(let context) where context.codingPath.isEmpty {
            throw NotesImportError.invalidJSON
        } catch DecodingError.keyNotFound(let key, _) {
            throw NotesImportError.invalidFormat("缺少必填字段 \(key.stringValue)")
        } catch {
            throw NotesImportError.invalidFormat("请检查版本、书籍数组、笔记字段类型及日期格式")
        }

        guard backup.version == "1.0" else { throw NotesImportError.unsupportedVersion }
        guard backup.books.contains(where: { !$0.highlights.isEmpty || !$0.thoughts.isEmpty }) else {
            throw NotesImportError.noNotes
        }
        for (index, book) in backup.books.enumerated() {
            guard nonBlank(book.bookId) != nil else {
                throw NotesImportError.invalidFormat("第 \(index + 1) 本书缺少书籍 ID")
            }
            guard book.highlights.allSatisfy({
                nonBlank($0.highlightId) != nil && nonBlank($0.text) != nil && nonBlank($0.highlightType) != nil
            }) else {
                throw NotesImportError.invalidFormat("第 \(index + 1) 本书有划线缺少 ID、正文或样式")
            }
            guard book.thoughts.allSatisfy({ nonBlank($0.thoughtId) != nil && nonBlank($0.thoughtText) != nil }) else {
                throw NotesImportError.invalidFormat("第 \(index + 1) 本书有想法缺少 ID 或正文")
            }
        }
        return backup
    }
}

final class NotesImportService {
    private let store: NotesStore

    init(store: NotesStore = .shared) {
        self.store = store
    }

    func importJSON(from url: URL) async throws -> NotesImportSummary {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { throw NotesImportError.unreadableFile }
        return try await importJSON(data)
    }

    func importJSON(_ data: Data) async throws -> NotesImportSummary {
        let backup = try NotesBackup.decode(data)
        let context = store.writeContext
        return try await context.perform(schedule: .enqueued) {
            do {
                let summary = try Self.merge(backup, in: context)
                if context.hasChanges { try context.save() }
                return summary
            } catch {
                context.rollback()
                throw error as? NotesImportError ?? NotesImportError.saveFailed
            }
        }
    }

    private static func merge(_ backup: NotesBackup, in context: NSManagedObjectContext) throws -> NotesImportSummary {
        // Include hidden notes in the lookup so restoring an older backup never revives them.
        // Update the indexes as we go to catch duplicates within this file before the single save.
        let bookRequest = Book.fetchRequest()
        bookRequest.predicate = NSPredicate(format: "bookId IN %@", backup.books.map(\.bookId))
        var books = [String: Book]()
        for book in try context.fetch(bookRequest) {
            if let id = book.bookId { books[id] = book }
        }

        let highlightRequest = Highlight.fetchRequest()
        let highlightIds = backup.books.flatMap { $0.highlights.map(\.highlightId) }
        highlightRequest.predicate = NSPredicate(format: "highlightId IN %@", highlightIds)
        var highlights = [String: Highlight]()
        for highlight in try context.fetch(highlightRequest) {
            if let id = highlight.highlightId { highlights[id] = highlight }
        }

        let thoughtRequest = Thought.fetchRequest()
        let ids = backup.books.flatMap { book in
            book.thoughts.map(\.thoughtId) + book.thoughts.compactMap { nonBlank($0.reviewId) }
        }
        thoughtRequest.predicate = NSPredicate(format: "reviewId IN %@ OR thoughtId IN %@", ids, ids)
        var byReviewId = [String: Thought]()
        var byThoughtId = [String: Thought]()
        for thought in try context.fetch(thoughtRequest) {
            if let id = nonBlank(thought.reviewId) { byReviewId[id] = thought }
            if let id = thought.thoughtId { byThoughtId[id] = thought }
        }

        var summary = NotesImportSummary()
        let now = Date()
        for entry in backup.books {
            let book: Book
            if let existing = books[entry.bookId] {
                book = existing
            } else {
                book = Book(context: context)
                book.bookId = entry.bookId
                book.createdAt = now
                book.updatedAt = now
                books[entry.bookId] = book
                summary.importedBooks += 1
            }
            // The exporter substitutes display labels for missing metadata. Leave those
            // fields empty so later reader visits can still supply the actual values.
            book.fillMissingMetadata(title: entry.title == Book.unknownTitle ? nil : entry.title,
                                     author: entry.author == Book.unknownAuthor ? nil : entry.author,
                                     coverURL: entry.coverURL)

            for item in entry.highlights {
                if let existing = highlights[item.highlightId] {
                    guard existing.book == book else {
                        throw NotesImportError.invalidFormat("同一条划线对应了不同的书籍")
                    }
                    if existing.colorStyle == nil, let color = item.colorStyle { existing.colorStyle = NSNumber(value: color) }
                    if existing.styleRaw == nil, let style = item.styleRaw { existing.styleRaw = NSNumber(value: style) }
                    if nonBlank(existing.chapterTitle) == nil, let title = nonBlank(item.chapterTitle) {
                        existing.chapterTitle = title
                    }
                    summary.skippedHighlights += 1
                    continue
                }

                let highlight = Highlight(context: context)
                highlight.book = book
                highlight.highlightId = item.highlightId
                highlight.text = item.text
                highlight.highlightType = item.highlightType
                highlight.colorStyle = item.colorStyle.map { NSNumber(value: $0) }
                highlight.styleRaw = item.styleRaw.map { NSNumber(value: $0) }
                highlight.chapterUid = item.chapterUid
                highlight.chapterTitle = item.chapterTitle
                highlight.range = item.range
                highlight.createdAt = item.createdAt
                highlight.capturedAt = now
                highlights[item.highlightId] = highlight
                summary.importedHighlights += 1
            }

            for item in entry.thoughts {
                // The reader can use a server review ID as the local thought ID.
                let reviewId = nonBlank(item.reviewId)
                let match = reviewId.flatMap { byReviewId[$0] ?? byThoughtId[$0] }
                    ?? byThoughtId[item.thoughtId] ?? byReviewId[item.thoughtId]
                if let existing = match {
                    guard existing.book == book else {
                        throw NotesImportError.invalidFormat("同一条想法对应了不同的书籍")
                    }
                    if nonBlank(existing.reviewId) == nil, let reviewId {
                        existing.reviewId = reviewId
                        byReviewId[reviewId] = existing
                    }
                    if nonBlank(existing.chapterTitle) == nil, let title = nonBlank(item.chapterTitle) {
                        existing.chapterTitle = title
                    }
                    if nonBlank(existing.passageText) == nil, let passage = nonBlank(item.passageText) {
                        existing.passageText = passage
                    }
                    summary.skippedThoughts += 1
                    continue
                }

                let thought = Thought(context: context)
                thought.book = book
                thought.thoughtId = item.thoughtId
                thought.reviewId = reviewId
                thought.thoughtText = item.thoughtText
                thought.passageText = item.passageText
                thought.chapterUid = item.chapterUid
                thought.chapterTitle = item.chapterTitle
                thought.range = item.range
                thought.createdAt = item.createdAt
                thought.updatedAt = item.updatedAt
                thought.capturedAt = now
                byThoughtId[item.thoughtId] = thought
                if let reviewId { byReviewId[reviewId] = thought }
                summary.importedThoughts += 1
            }
        }
        return summary
    }
}
