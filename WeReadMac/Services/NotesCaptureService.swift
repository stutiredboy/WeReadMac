import CoreData
import os

struct ReaderLocation {
    let bookId: String
    let path: String

    init?(bookId: String, path: String?) {
        guard !bookId.isEmpty, let path = normalizedReaderPath(path) else { return nil }
        self.bookId = bookId
        self.path = path
    }
}

final class NotesCaptureService {
    // All reader windows write to the same store and must share its capture queue.
    static let shared = NotesCaptureService()

    private let store: NotesStore
    private let writeContext: NSManagedObjectContext
    private let logger = Logger(subsystem: "com.wereadmac.app", category: "NotesCaptureService")

    init(store: NotesStore = .shared) {
        self.store = store
        writeContext = store.newBackgroundContext()
        // The capture queue outlives individual batches and must see saves from other contexts.
        writeContext.automaticallyMergesChangesFromParent = true
    }

    // Queue the entire read-modify-save operation so dependent bridge messages see prior saves.
    private func performWrite(reader: ReaderLocation? = nil,
                              _ changes: @escaping (NSManagedObjectContext) throws -> Void = { _ in }) {
        let context = writeContext
        context.perform {
            do {
                try changes(context)
                // Include a book inserted by this batch. A visit alone must neither create
                // a book nor move it to the top of the notes list.
                if let reader, let book = try self.fetchBook(id: reader.bookId, context: context),
                   book.readerPath != reader.path {
                    book.readerPath = reader.path
                }
                if context.hasChanges { try context.save() }
            } catch {
                // A failed batch must not be committed by the next message.
                context.rollback()
                self.logger.error("Notes capture failed: \(error.localizedDescription)")
            }
        }
    }

    func waitForPendingWrites() async {
        await writeContext.perform(schedule: .enqueued) {}
    }

    func processReadingBook(_ reader: ReaderLocation) {
        performWrite(reader: reader)
    }

    @MainActor
    func bookTitle(for bookId: String) -> String? {
        try? fetchBook(id: bookId, context: store.viewContext)?.title
    }

    // MARK: - Highlight Capture

    func processHighlight(payload: [String: Any], rawMessage: [String: Any], reader: ReaderLocation? = nil) {
        performWrite(reader: reader) { context in
            guard let markText = payload["markText"] as? String, !markText.isEmpty else {
                self.logger.warning("Highlight payload missing markText")
                return
            }

            guard let bookId = self.extractBookId(from: payload) else {
                self.logger.warning("Highlight payload missing bookId")
                return
            }

            let highlightId = self.extractHighlightId(from: payload)
            if let existing = try self.fetchHighlight(id: highlightId, context: context) {
                // A bookmark list may have arrived before the add response.
                self.applyStyle(from: payload, to: existing)
                return
            }

            let highlight = try self.insertHighlight(
                id: highlightId, text: markText, bookId: bookId, payload: payload,
                createdAt: self.extractDate(from: rawMessage), context: context
            )
            highlight.chapterTitle = payload["chapterTitle"] as? String
        }
    }

    func processUpdateHighlight(payload: [String: Any]) {
        performWrite { context in
            guard let bookmarkId = self.stringValue(payload["bookmarkId"]), !bookmarkId.isEmpty else {
                self.logger.warning("updateHighlight payload missing bookmarkId")
                return
            }

            guard let highlight = try self.fetchHighlight(id: bookmarkId, context: context) else {
                self.logger.info("updateHighlight: no local highlight for \(bookmarkId)")
                return
            }

            self.applyStyle(from: payload, to: highlight)
        }
    }

    func processDeleteHighlight(payload: [String: Any]) {
        performWrite { context in
            guard let id = self.stringValue(payload["bookmarkId"]), !id.isEmpty,
                  let highlight = try self.fetchHighlight(id: id, context: context) else { return }
            context.delete(highlight)
        }
    }

    // MARK: - Thought Capture

    func processThought(payload: [String: Any], rawMessage: [String: Any], reader: ReaderLocation? = nil) {
        performWrite(reader: reader) { context in
            guard let content = payload["content"] as? String, !content.isEmpty else {
                self.logger.warning("Thought payload missing content")
                return
            }

            guard let bookId = self.extractBookId(from: payload) else {
                self.logger.warning("Thought payload missing bookId")
                return
            }

            let reviewId = self.identifier(payload["reviewId"])
            // The list can arrive before the add response, including for a legacy local ID.
            if let reviewId, let existing = try self.fetchThoughts(ids: [reviewId], context: context).first {
                if (existing.reviewId ?? "").isEmpty { existing.reviewId = reviewId }
                return
            }
            let book = try self.fetchOrCreateBook(bookId: bookId, payload: payload, context: context)
            self.insertThought(id: reviewId, content: content, book: book, payload: payload,
                               createdAt: self.extractDate(from: rawMessage), context: context)
        }
    }

    func processThoughtReviewId(payload: [String: Any]) {
        performWrite { context in
            guard let reviewId = payload["reviewId"] as? String, !reviewId.isEmpty else { return }
            guard let bookId = self.extractBookId(from: payload) else {
                self.logger.warning("thoughtReviewId payload missing bookId")
                return
            }

            let content = payload["content"] as? String

            // Find the most recently captured thought for this book that has no reviewId yet
            let request: NSFetchRequest<Thought> = Thought.fetchRequest()
            var predicates = [
                NSPredicate(format: "book.bookId == %@", bookId),
                NSPredicate(format: "reviewId == nil")
            ]
            if let content, !content.isEmpty {
                predicates.append(NSPredicate(format: "thoughtText == %@", content))
            }
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
            request.sortDescriptors = [NSSortDescriptor(key: "capturedAt", ascending: false)]
            request.fetchLimit = 1

            if let thought = try context.fetch(request).first {
                thought.reviewId = reviewId
            } else {
                self.logger.info("No matching thought found for reviewId: \(reviewId)")
            }
        }
    }

    func processThoughtUpdate(payload: [String: Any], rawMessage: [String: Any]) {
        performWrite { context in
            guard let reviewId = payload["reviewId"] as? String else { return }

            let request: NSFetchRequest<Thought> = Thought.fetchRequest()
            request.predicate = NSPredicate(format: "reviewId == %@", reviewId)

            if let thought = try context.fetch(request).first {
                if let content = payload["content"] as? String {
                    thought.thoughtText = content
                }
                if let abstract = payload["abstract"] as? String {
                    thought.passageText = abstract
                }
                thought.updatedAt = Date()
                thought.rawPayload = self.jsonString(from: payload)
            }
        }
    }

    func processDeleteThought(payload: [String: Any]) {
        performWrite { context in
            guard let reviewId = payload["reviewId"] as? String else { return }

            let request: NSFetchRequest<Thought> = Thought.fetchRequest()
            request.predicate = NSPredicate(format: "reviewId == %@", reviewId)

            if let thought = try context.fetch(request).first {
                context.delete(thought)
            }
        }
    }

    // MARK: - Book Info

    func processBookInfo(payload: [String: Any], reader: ReaderLocation? = nil) {
        performWrite(reader: reader) { context in
            guard let bookId = self.extractBookId(from: payload) else { return }

            guard let book = try self.fetchBook(id: bookId, context: context) else {
                self.logger.info("Book not found for info update: \(bookId)")
                return
            }

            book.fillMissingMetadata(title: payload["title"] as? String, author: payload["author"] as? String)
            if let cover = payload["cover"] as? String, !cover.isEmpty, book.coverURL?.isEmpty != false {
                book.coverURL = cover
            }

            if book.hasChanges {
                book.updatedAt = Date()
            }
        }
    }

    // MARK: - Chapter Info

    func processChapterInfos(payload: [String: Any]) {
        performWrite { context in
            guard let bookId = self.extractBookId(from: payload),
                  let chapters = payload["chapters"] as? [String: String] else { return }

            // Update highlights with missing chapterTitle
            let hRequest: NSFetchRequest<Highlight> = Highlight.fetchRequest()
            hRequest.predicate = NSPredicate(
                format: "book.bookId == %@ AND (chapterTitle == nil OR chapterTitle == '')",
                bookId
            )
            for h in try context.fetch(hRequest) {
                if let uid = h.chapterUid, let title = chapters[uid] {
                    h.chapterTitle = title
                }
            }

            // Update thoughts with missing chapterTitle
            let tRequest: NSFetchRequest<Thought> = Thought.fetchRequest()
            tRequest.predicate = NSPredicate(
                format: "book.bookId == %@ AND (chapterTitle == nil OR chapterTitle == '')",
                bookId
            )
            for t in try context.fetch(tRequest) {
                if let uid = t.chapterUid, let title = chapters[uid] {
                    t.chapterTitle = title
                }
            }
        }
    }

    // MARK: - Bookmark List Sync

    func processBookmarkList(payload: [String: Any], reader: ReaderLocation? = nil) {
        performWrite(reader: reader) { context in
            let updated = (payload["updated"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
            let removed = payload["removed"] as? [Any] ?? []
            let removedIds = Set(removed.compactMap { item in
                item as? String ?? (item as? [String: Any])?["bookmarkId"] as? String
            }.filter { !$0.isEmpty })
            let ids = removedIds.union(updated.compactMap { $0["bookmarkId"] as? String })
            guard !ids.isEmpty else { return }

            let request: NSFetchRequest<Highlight> = Highlight.fetchRequest()
            request.predicate = NSPredicate(format: "highlightId IN %@", Array(ids))
            var byId: [String: Highlight] = [:]
            for highlight in try context.fetch(request) {
                guard let id = highlight.highlightId else { continue }
                if removedIds.contains(id) {
                    context.delete(highlight)
                } else {
                    byId[id] = highlight
                }
            }

            for entry in updated {
                // A removal wins if a response lists the same ID in both arrays.
                guard let id = entry["bookmarkId"] as? String, !id.isEmpty, !removedIds.contains(id) else { continue }

                let highlight: Highlight
                if let existing = byId[id] {
                    highlight = existing
                    self.applyStyle(from: entry, to: existing)
                } else {
                    guard let bookId = self.extractBookId(from: entry),
                          let text = entry["markText"] as? String, !text.isEmpty else { continue }
                    let createdAt = (entry["createTime"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
                    highlight = try self.insertHighlight(
                        id: id, text: text, bookId: bookId, payload: entry, createdAt: createdAt, context: context
                    )
                    byId[id] = highlight
                }
                if let chapter = entry["chapterName"] as? String,
                   !chapter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   chapter != highlight.chapterTitle {
                    highlight.chapterTitle = chapter
                }
            }
        }
    }

    // MARK: - Personal Review List Sync

    // The list can wrap a review and leave its identifiers on the outer object.
    func reviewFields(from item: Any) -> [String: Any]? {
        guard let entry = item as? [String: Any] else { return nil }
        guard let nested = entry["review"] else { return entry }
        guard var review = nested as? [String: Any] else { return nil }
        if identifier(review["reviewId"]) == nil { review["reviewId"] = entry["reviewId"] }
        if extractBookId(from: review) == nil { review["bookId"] = entry["bookId"] }
        return review
    }

    func processReviewList(payload: [String: Any], reader: ReaderLocation? = nil) {
        performWrite(reader: reader) { context in
            let removed = payload["removed"] as? [Any] ?? []
            var removedIds = Set(removed.compactMap { item in
                self.identifier((item as? [String: Any])?["reviewId"] ?? (item as? String))
            })
            let reviews = (payload["reviews"] as? [Any] ?? []).compactMap(self.parseThought)
            let ids = removedIds.union(reviews.map(\.id))
            guard !ids.isEmpty else { return }

            var byId = [String: Thought]()
            for thought in try self.fetchThoughts(ids: Array(ids), context: context) {
                let keys = [thought.reviewId, thought.thoughtId].compactMap { $0 }
                if !removedIds.isDisjoint(with: keys) {
                    // Older thoughts can have separate local and server IDs. Neither may be reinserted.
                    removedIds.formUnion(keys)
                    context.delete(thought)
                } else {
                    for key in keys { byId[key] = thought }
                }
            }

            var books = [String: Book]()
            for review in reviews where !removedIds.contains(review.id) {
                let fields = review.fields
                if let thought = byId[review.id] {
                    if (thought.reviewId ?? "").isEmpty { thought.reviewId = review.id }
                    if thought.thoughtText != review.content { thought.thoughtText = review.content }
                    if let passage = fields["abstract"] as? String, passage != thought.passageText {
                        thought.passageText = passage
                    }
                    if let title = self.chapterTitle(from: fields), title != thought.chapterTitle {
                        thought.chapterTitle = title
                    }
                    if thought.hasChanges {
                        if !thought.isInserted { thought.updatedAt = Date() }
                        thought.rawPayload = self.jsonString(from: fields)
                    }
                    continue
                }

                guard let bookId = self.extractBookId(from: fields) ?? self.extractBookId(from: payload) else { continue }
                let book = try books[bookId] ?? self.fetchOrCreateBook(bookId: bookId, payload: fields, context: context)
                books[bookId] = book
                let createdAt = (fields["createTime"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
                byId[review.id] = self.insertThought(id: review.id, content: review.content, book: book,
                                                     payload: fields, createdAt: createdAt, context: context)
            }
        }
    }

    private func parseThought(_ item: Any) -> (id: String, content: String, fields: [String: Any])? {
        // Type 1 is a passage thought. Older list entries may omit the type.
        guard let fields = reviewFields(from: item),
              fields["type"] == nil || stringValue(fields["type"]) == "1",
              let id = identifier(fields["reviewId"]),
              let content = fields["content"] as? String,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (id, content, fields)
    }

    // MARK: - Helpers

    private func identifier(_ value: Any?) -> String? {
        guard let id = stringValue(value),
              !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return id
    }

    private func fetchThoughts(ids: [String], context: NSManagedObjectContext) throws -> [Thought] {
        let request: NSFetchRequest<Thought> = Thought.fetchRequest()
        request.predicate = NSPredicate(format: "reviewId IN %@ OR thoughtId IN %@", ids, ids)
        return try context.fetch(request)
    }

    private func chapterTitle(from payload: [String: Any]) -> String? {
        for key in ["chapterName", "chapterTitle"] {
            if let title = payload[key] as? String, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return title
            }
        }
        return nil
    }

    @discardableResult
    private func insertThought(
        id: String?, content: String, book: Book, payload: [String: Any],
        createdAt: Date?, context: NSManagedObjectContext
    ) -> Thought {
        book.updatedAt = Date()
        let thought = Thought(context: context)
        thought.reviewId = id
        thought.thoughtId = id ?? UUID().uuidString
        thought.thoughtText = content
        thought.passageText = payload["abstract"] as? String
        thought.chapterUid = stringValue(payload["chapterUid"])
        thought.chapterTitle = chapterTitle(from: payload)
        thought.range = payload["range"] as? String
        thought.createdAt = createdAt ?? Date()
        thought.capturedAt = Date()
        thought.rawPayload = jsonString(from: payload)
        thought.serverDeleted = false
        thought.book = book
        return thought
    }

    private func fetchHighlight(id: String, context: NSManagedObjectContext) throws -> Highlight? {
        let request: NSFetchRequest<Highlight> = Highlight.fetchRequest()
        request.predicate = NSPredicate(format: "highlightId == %@", id)
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    private func insertHighlight(
        id: String, text: String, bookId: String, payload: [String: Any],
        createdAt: Date?, context: NSManagedObjectContext
    ) throws -> Highlight {
        let book = try fetchOrCreateBook(bookId: bookId, payload: payload, context: context)
        book.updatedAt = Date()

        let highlight = Highlight(context: context)
        highlight.highlightId = id
        highlight.text = text
        highlight.chapterUid = stringValue(payload["chapterUid"])
        highlight.range = payload["range"] as? String
        highlight.createdAt = createdAt ?? Date()
        highlight.capturedAt = Date()
        highlight.rawPayload = jsonString(from: payload)
        highlight.serverDeleted = false
        highlight.book = book
        applyStyle(from: payload, to: highlight)
        return highlight
    }

    private func fetchBook(id: String, context: NSManagedObjectContext) throws -> Book? {
        let request: NSFetchRequest<Book> = Book.fetchRequest()
        request.predicate = NSPredicate(format: "bookId == %@", id)
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    private func fetchOrCreateBook(bookId: String, payload: [String: Any], context: NSManagedObjectContext) throws -> Book {
        if let existing = try fetchBook(id: bookId, context: context) {
            // Enrich metadata if we now have better data
            existing.fillMissingMetadata(title: payload["bookTitle"] as? String, author: payload["bookAuthor"] as? String)
            return existing
        }

        let book = Book(context: context)
        book.bookId = bookId
        book.title = payload["bookTitle"] as? String ?? ""
        book.author = payload["bookAuthor"] as? String ?? ""
        book.coverURL = payload["coverURL"] as? String
        book.createdAt = Date()
        book.updatedAt = Date()
        return book
    }

    func extractBookId(from payload: [String: Any]) -> String? {
        identifier(payload["bookId"])
    }

    private func extractHighlightId(from payload: [String: Any]) -> String {
        if let id = stringValue(payload["bookmarkId"]), !id.isEmpty { return id }
        if let bookId = extractBookId(from: payload),
           let chapterUid = stringValue(payload["chapterUid"]),
           let range = payload["range"] as? String {
            return "\(bookId)_\(chapterUid)_\(range)"
        }
        return UUID().uuidString
    }

    private func int16Value(from value: Any?) -> Int16? {
        // Swift Int bridges to NSNumber, as do numeric WKScriptMessage fields.
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int16(exactly: number)
    }

    private func applyStyle(from payload: [String: Any], to highlight: Highlight) {
        if let style = int16Value(from: payload["style"]) {
            let type = mapHighlightStyle(style)
            if highlight.styleRaw?.int16Value != style { highlight.styleRaw = NSNumber(value: style) }
            if highlight.highlightType != type { highlight.highlightType = type }
        }
        if let color = int16Value(from: payload["colorStyle"]), highlight.colorStyle?.int16Value != color {
            highlight.colorStyle = NSNumber(value: color)
        }
    }

    private func mapHighlightStyle(_ style: Int16) -> String {
        switch style {
        case 0: return "straight"
        case 1: return "marker"
        case 2: return "wavy"
        default: return "straight"
        }
    }

    private func stringValue(_ value: Any?) -> String? {
        if let str = value as? String { return str }
        // JSON booleans also bridge to NSNumber and must never identify a record.
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let integer = Int(exactly: number) else { return nil }
        return String(integer)
    }

    private func extractDate(from message: [String: Any]) -> Date? {
        guard let timestamp = message["timestamp"] as? Double else { return nil }
        return Date(timeIntervalSince1970: timestamp / 1000.0)
    }

    private func jsonString(from dict: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else { return nil }
        return str
    }
}
