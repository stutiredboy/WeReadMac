import CoreData
import XCTest
@testable import WeReadMac

@MainActor
final class NotesImportServiceTests: XCTestCase {
    private let timestamp = Date(timeIntervalSince1970: 1_775_193_600)

    private func exportedBackup() throws -> Data {
        let source = NotesStore(inMemory: true)
        let context = source.viewContext
        let books = (1...2).map { index in
            let book = Book(context: context)
            book.bookId = "b\(index)"
            book.title = "书名 \(index)"
            book.author = "作者 \(index)"
            book.coverURL = "https://example.org/\(index).png"
            book.createdAt = timestamp
            book.updatedAt = timestamp

            let thought = Thought(context: context)
            thought.book = book
            thought.thoughtId = "t\(index)"
            thought.reviewId = index == 1 ? "review-1" : nil
            thought.thoughtText = "想法 \(index)\n\n第二段 📖"
            thought.passageText = "原文 \(index)\r\n下一行"
            thought.chapterUid = "\(index)"
            thought.chapterTitle = "第 \(index) 章"
            thought.range = "10-25"
            thought.createdAt = timestamp
            thought.updatedAt = index == 1 ? timestamp.addingTimeInterval(180) : nil
            thought.capturedAt = timestamp
            return book
        }
        for i in 0..<15 {
            let highlight = Highlight(context: context)
            highlight.book = books[i % 2]
            highlight.highlightId = "h\(i)"
            highlight.text = "彩色划线 \(i)\n第二行"
            highlight.highlightType = ["straight", "marker", "wavy"][i % 3]
            highlight.colorStyle = NSNumber(value: i % 5 + 1)
            highlight.styleRaw = NSNumber(value: i % 3)
            highlight.chapterUid = "\(i % 2 + 1)"
            highlight.chapterTitle = "第 \(i % 2 + 1) 章"
            highlight.range = "\(i)-\(i + 1)"
            highlight.createdAt = timestamp.addingTimeInterval(Double(i))
            highlight.capturedAt = timestamp
        }
        try context.save()
        return Data(NotesExportService(store: source).exportToJSON(books: books).utf8)
    }

    func testExportedFileRoundTripsAllBooksNotesStylesAndTimestamps() async throws {
        let backup = try exportedBackup()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try backup.write(to: file)

        let store = NotesStore(inMemory: true)
        let summary = try await NotesImportService(store: store).importJSON(from: file)
        XCTAssertEqual(summary.importedBooks, 2)
        XCTAssertEqual(summary.importedHighlights, 15)
        XCTAssertEqual(summary.importedThoughts, 2)
        XCTAssertEqual(summary.skippedDuplicates, 0)

        let books = try store.viewContext.fetch(Book.fetchRequest()).sorted { $0.displayTitle < $1.displayTitle }
        XCTAssertEqual(books.map(\.bookId), ["b1", "b2"])
        let restored = NotesExportService(store: store).exportToJSON(books: books)
        // Compare the whole exported payload except for the time the backup itself was made.
        func payload(_ data: Data) throws -> NSArray {
            let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try XCTUnwrap(root["books"] as? NSArray)
        }
        XCTAssertEqual(try payload(Data(restored.utf8)), try payload(backup))

        let highlights = books.flatMap(\.visibleHighlights)
        XCTAssertEqual(Set(highlights.compactMap { $0.colorStyle?.intValue }), [1, 2, 3, 4, 5])
        XCTAssertEqual(Set(highlights.compactMap { $0.styleRaw?.intValue }), [0, 1, 2])
        XCTAssertTrue(highlights.allSatisfy { $0.capturedAt != nil })
        let thought = try XCTUnwrap(books.first?.visibleThoughts.first)
        XCTAssertEqual(thought.reviewId, "review-1")
        XCTAssertEqual(thought.passageText, "原文 1\r\n下一行")
        XCTAssertEqual(thought.thoughtText, "想法 1\n\n第二段 📖")
        XCTAssertEqual(thought.createdAt, timestamp)
        XCTAssertEqual(thought.updatedAt, timestamp.addingTimeInterval(180))
        XCTAssertNil(books.last?.visibleThoughts.first?.reviewId)
    }

    func testSecondImportSkipsEveryNoteWithoutDuplicatingBooks() async throws {
        let backup = try exportedBackup()
        let store = NotesStore(inMemory: true)
        let service = NotesImportService(store: store)
        _ = try await service.importJSON(backup)
        let repeatImport = try await service.importJSON(backup)
        XCTAssertEqual(repeatImport.importedBooks, 0)
        XCTAssertEqual(repeatImport.importedHighlights, 0)
        XCTAssertEqual(repeatImport.importedThoughts, 0)
        XCTAssertEqual(repeatImport.skippedHighlights, 15)
        XCTAssertEqual(repeatImport.skippedThoughts, 2)
        XCTAssertEqual(repeatImport.skippedDuplicates, 17)
        XCTAssertEqual(try store.viewContext.count(for: Book.fetchRequest()), 2)
        XCTAssertEqual(try store.viewContext.count(for: Highlight.fetchRequest()), 15)
        XCTAssertEqual(try store.viewContext.count(for: Thought.fetchRequest()), 2)
    }

    func testMergingFillsOnlyMissingFieldsAndPreservesLocalEditsAndHiddenNotes() async throws {
        let store = NotesStore(inMemory: true)
        let service = NotesImportService(store: store)
        let backup = try exportedBackup()
        _ = try await service.importJSON(backup)
        let context = store.viewContext
        let book = try XCTUnwrap(context.fetch(Book.fetchRequest()).first { $0.bookId == "b1" })
        book.title = "本地书名"
        book.author = "  "
        book.coverURL = nil
        book.readerPath = "/web/reader/abc"
        let highlight = try XCTUnwrap(book.visibleHighlights.first)
        highlight.text = "本地划线"
        highlight.highlightType = "wavy"
        highlight.colorStyle = nil
        highlight.styleRaw = nil
        highlight.chapterTitle = ""
        highlight.range = "local-range"
        let hidden = try XCTUnwrap(book.visibleHighlights.last)
        hidden.serverDeleted = true
        hidden.colorStyle = 99
        hidden.styleRaw = 9
        hidden.chapterTitle = "本地章节"
        let thought = try XCTUnwrap(book.visibleThoughts.first)
        thought.thoughtText = "我的新版想法"
        thought.updatedAt = timestamp.addingTimeInterval(500)
        thought.reviewId = nil
        thought.chapterTitle = " "
        thought.passageText = nil
        try context.save()
        context.reset()

        let merged = try await service.importJSON(backup)
        XCTAssertEqual(merged.importedBooks, 0)
        XCTAssertEqual(merged.skippedDuplicates, 17)
        let result = try XCTUnwrap(context.fetch(Book.fetchRequest()).first { $0.bookId == "b1" })
        XCTAssertEqual(result.title, "本地书名")
        XCTAssertEqual(result.author, "作者 1")
        XCTAssertEqual(result.coverURL, "https://example.org/1.png")
        XCTAssertEqual(result.readerPath, "/web/reader/abc")
        let restored = try XCTUnwrap(result.visibleHighlights.first)
        XCTAssertEqual(restored.text, "本地划线")
        XCTAssertEqual(restored.highlightType, "wavy")
        XCTAssertEqual(restored.colorStyle, 1)
        XCTAssertEqual(restored.styleRaw, 0)
        XCTAssertEqual(restored.chapterTitle, "第 1 章")
        XCTAssertEqual(restored.range, "local-range")
        let deleted = try XCTUnwrap(context.fetch(Highlight.fetchRequest()).first { $0.serverDeleted })
        XCTAssertEqual(deleted.colorStyle, 99)
        XCTAssertEqual(deleted.styleRaw, 9)
        XCTAssertEqual(deleted.chapterTitle, "本地章节")
        let updated = try XCTUnwrap(result.visibleThoughts.first)
        XCTAssertEqual(updated.thoughtText, "我的新版想法")
        XCTAssertEqual(updated.updatedAt, timestamp.addingTimeInterval(500))
        XCTAssertEqual(updated.reviewId, "review-1")
        XCTAssertEqual(updated.chapterTitle, "第 1 章")
        XCTAssertEqual(updated.passageText, "原文 1\r\n下一行")
    }

    func testDuplicateIDsInOneFileAndReviewIDPrecedence() async throws {
        let store = NotesStore(inMemory: true)
        let data = Data("""
        {"version":"1.0","books":[
          {"bookId":"b","title":"未知书籍","author":"未知作者","highlights":[],"thoughts":[
            {"thoughtId":"t1","reviewId":"r1","thoughtText":"第一条","createdAt":"2026-01-01T00:00:00Z"},
            {"thoughtId":"t2","thoughtText":"第二条","createdAt":"2026-01-02T00:00:00Z"}
          ]},
          {"bookId":"b","title":"真实书名","highlights":[],"thoughts":[
            {"thoughtId":"t2","reviewId":"r1","thoughtText":"旧版","passageText":"原文","createdAt":"2026-01-01T00:00:00Z"},
            {"thoughtId":"t2","reviewId":"r2","thoughtText":"旧版","createdAt":"2026-01-02T00:00:00Z"},
            {"thoughtId":"r2","thoughtText":"旧版","chapterTitle":"下篇","createdAt":"2026-01-02T00:00:00Z"}
          ]}
        ]}
        """.utf8)
        let service = NotesImportService(store: store)
        let first = try await service.importJSON(data)
        XCTAssertEqual(first.importedBooks, 1)
        XCTAssertEqual(first.importedThoughts, 2)
        XCTAssertEqual(first.skippedThoughts, 3)
        let second = try await service.importJSON(data)
        XCTAssertEqual(second.skippedThoughts, 5)
        let book = try XCTUnwrap(store.viewContext.fetch(Book.fetchRequest()).first)
        XCTAssertEqual(book.title, "真实书名")
        XCTAssertEqual(book.author, "")
        XCTAssertEqual(book.visibleThoughts.map(\.thoughtText), ["第一条", "第二条"])
        XCTAssertEqual(book.visibleThoughts.map(\.reviewId), ["r1", "r2"])
        XCTAssertEqual(book.visibleThoughts.map(\.passageText), ["原文", nil])
        XCTAssertEqual(book.visibleThoughts.map(\.chapterTitle), [nil, "下篇"])
    }

    func testImportAfterQueuedCaptureKeepsNewerReviewAndUpdatesOpenWindow() async throws {
        let store = NotesStore(inMemory: true)
        let window = NotesWindowModel(store: store)
        window.open(bookId: "b1")
        let backup = try exportedBackup()
        let capture = NotesCaptureService(store: store)
        capture.processReviewList(payload: ["reviews": [
            ["bookId": "b1", "reviewId": "review-1", "content": "线上新版本", "abstract": "新版原文"]
        ]])
        let summary = try await NotesImportService(store: store).importJSON(backup)
        XCTAssertEqual(summary.importedBooks, 1)
        XCTAssertEqual(summary.importedThoughts, 1)
        XCTAssertEqual(summary.skippedThoughts, 1)
        let deadline = ContinuousClock.now + .seconds(2)
        while window.results.count != 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(window.results.count, 2)
        let selected = try XCTUnwrap(window.selectedBook)
        XCTAssertEqual(selected.id, "b1")
        XCTAssertEqual(selected.availableColorStyles, [1, 2, 3, 4, 5])
        XCTAssertEqual(selected.thoughts.map(\.thoughtText), ["线上新版本"])
        XCTAssertEqual(selected.thoughts.first?.passageText, "新版原文")
        XCTAssertEqual(selected.thoughts.first?.chapterTitle, "第 1 章")
        XCTAssertEqual(try store.viewContext.count(for: Thought.fetchRequest()), 2)
    }

    func testMalformedFilesAndInvalidRecordsNeverWritePartialData() async throws {
        let store = NotesStore(inMemory: true)
        let service = NotesImportService(store: store)
        let good = #"{"highlightId":"h","text":"划线","highlightType":"straight","createdAt":"2026-01-01T00:00:00Z"}"#
        let prefix = #"{"version":"1.0","books":[{"bookId":"b","highlights":["# + good
        let cases = [
            "", "not json", "[]", "{}", #"{"version":"1.0"}"#, #"{"books":[]}"#,
            #"{"version":"1.0","books":{}}"#, #"{"version":"1.0","books":[]}"#,
            #"{"version":"1.0","books":[{"bookId":"b","highlights":[],"thoughts":[]}]}"#,
            prefix + "]", prefix + #",{}],"thoughts":[]}]}"#,
            prefix + #"],"thoughts":[{"thoughtId":"t","createdAt":"2026-01-01T00:00:00Z"}]}]}"#,
            prefix + #"],"thoughts":[{"thoughtId":" ","thoughtText":"想法","createdAt":"2026-01-01T00:00:00Z"}]}]}"#,
            prefix + #"],"thoughts":[]},{"bookId":"  ","highlights":[],"thoughts":[]}]}"#
        ]
        let valid = prefix + #"],"thoughts":[]}]}"#
        let invalidFields = [
            valid.replacingOccurrences(of: "1.0", with: "2.0"),
            valid.replacingOccurrences(of: "划线", with: "  "),
            valid.replacingOccurrences(of: "2026-01-01T00:00:00Z", with: "yesterday"),
            valid.replacingOccurrences(of: "2026-01-01", with: "2026-11-31"),
            valid.replacingOccurrences(of: "T00:00:00Z", with: "T99:90:00Z"),
            valid.replacingOccurrences(of: #""text""#, with: #""styleRaw":32768,"text""#),
            valid.replacingOccurrences(of: #""text""#, with: #""colorStyle":true,"text""#)
        ]
        for input in cases + invalidFields {
            do {
                _ = try await service.importJSON(Data(input.utf8))
                XCTFail("不应导入 \(input)")
            } catch let error as NotesImportError {
                XCTAssertTrue(error.localizedDescription.contains("备份"), error.localizedDescription)
            }
            XCTAssertEqual(try store.viewContext.count(for: Book.fetchRequest()), 0)
            XCTAssertEqual(try store.viewContext.count(for: Highlight.fetchRequest()), 0)
            XCTAssertEqual(try store.viewContext.count(for: Thought.fetchRequest()), 0)
        }
    }

    func testConflictAfterInsertsRollsBackAndNextSaveStaysClean() async throws {
        let store = NotesStore(inMemory: true)
        let service = NotesImportService(store: store)
        let backup = try exportedBackup()
        let conflict = String(decoding: backup, as: UTF8.self).replacingOccurrences(of: #""h1""#, with: #""h0""#)
        do {
            _ = try await service.importJSON(Data(conflict.utf8))
            XCTFail("同一个 ID 不能属于两本书")
        } catch NotesImportError.invalidFormat {
            let writer = store.writeContext
            let hasChanges = await writer.perform { writer.hasChanges }
            XCTAssertFalse(hasChanges)
        }
        XCTAssertEqual(try store.viewContext.count(for: Book.fetchRequest()), 0)
        let summary = try await service.importJSON(backup)
        XCTAssertEqual(summary.importedBooks, 2)
        XCTAssertEqual(summary.skippedDuplicates, 0)
        XCTAssertEqual(try store.viewContext.count(for: Highlight.fetchRequest()), 15)
    }

    func testSaveValidationFailureRollsBackInsertsAndMetadataChanges() async throws {
        let backup = try exportedBackup()
        let store = NotesStore(inMemory: true)
        let service = NotesImportService(store: store)
        let existing = Book(context: store.viewContext)
        existing.bookId = "b1"
        existing.createdAt = timestamp
        existing.updatedAt = timestamp
        try store.viewContext.save()

        // Force Core Data validation to fail only after the whole backup has been merged.
        let center = NotificationCenter.default
        let observer = center.addObserver(forName: .NSManagedObjectContextWillSave, object: store.writeContext,
                                          queue: nil) { notification in
            let context = notification.object as? NSManagedObjectContext
            let highlight = context?.insertedObjects.first { $0 is Highlight } as? Highlight
            highlight?.createdAt = nil
        }
        do {
            defer { center.removeObserver(observer) }
            _ = try await service.importJSON(backup)
            XCTFail("保存失败时必须抛出错误")
        } catch NotesImportError.saveFailed {}

        store.viewContext.reset()
        let books = try store.viewContext.fetch(Book.fetchRequest())
        XCTAssertEqual(books.map(\.bookId), ["b1"])
        XCTAssertEqual(books.first?.title, "")
        XCTAssertEqual(try store.viewContext.count(for: Highlight.fetchRequest()), 0)
        XCTAssertEqual(try store.viewContext.count(for: Thought.fetchRequest()), 0)
        let retry = try await service.importJSON(backup)
        XCTAssertEqual(retry.importedBooks, 1)
        XCTAssertEqual(retry.importedHighlights, 15)
        XCTAssertEqual(retry.importedThoughts, 2)
    }
}
