import XCTest
import CoreData
@testable import WeReadMac

final class NotesCaptureServiceTests: XCTestCase {
    var store: NotesStore!
    var service: NotesCaptureService!

    override func setUp() {
        super.setUp()
        store = NotesStore(inMemory: true)
        service = NotesCaptureService(store: store)
    }

    override func tearDown() {
        service = nil
        store = nil
        super.tearDown()
    }

    @MainActor
    func testReadingBookOnlyBackfillsAnExistingBookWithoutReorderingNotes() async throws {
        let visit = try XCTUnwrap(ReaderLocation(bookId: "book", path: "/web/reader/abc123"))
        service.processReadingBook(visit)
        service.processBookInfo(payload: ["bookId": "book", "title": "Title"], reader: visit)
        await service.waitForPendingWrites()
        XCTAssertTrue(try store.viewContext.fetch(Book.fetchRequest()).isEmpty)

        service.processHighlight(payload: ["bookId": "book", "markText": "Saved note"], rawMessage: [:])
        await service.waitForPendingWrites()
        let book = try XCTUnwrap(store.viewContext.fetch(Book.fetchRequest()).first)
        XCTAssertNil(book.readerPath)
        let updatedAt = book.updatedAt

        service.processReadingBook(visit)
        service.processBookInfo(payload: ["bookId": "book"],
                                reader: ReaderLocation(bookId: "book", path: "/web/shelf"))
        await service.waitForPendingWrites()
        store.viewContext.refresh(book, mergeChanges: false)
        XCTAssertEqual(book.readerPath, visit.path)
        XCTAssertEqual(book.updatedAt, updatedAt)
        XCTAssertEqual(book.highlights?.count, 1)
    }

    @MainActor
    func testCapturesSaveReaderPathWithNewNotesAndUpdateExistingBooks() async throws {
        service.processHighlight(payload: ["bookId": "a", "markText": "First"], rawMessage: [:],
                                 reader: ReaderLocation(bookId: "a", path: "/web/reader/one"))
        service.processThought(payload: ["bookId": "b", "content": "Second"], rawMessage: [:],
                               reader: ReaderLocation(bookId: "b", path: "/web/reader/two"))
        service.processBookmarkList(payload: ["updated": [
            ["bookId": "c", "bookmarkId": "hc", "markText": "Third"],
            ["bookId": "d", "bookmarkId": "hd", "markText": "Unrelated"]
        ]], reader: ReaderLocation(bookId: "c", path: "/web/reader/three"))
        await service.waitForPendingWrites()

        let books = try store.viewContext.fetch(Book.fetchRequest())
        XCTAssertEqual(books.count, 4)
        let byId = Dictionary(uniqueKeysWithValues: books.map { ($0.bookId, $0) })
        XCTAssertEqual(byId["a"]?.readerPath, "/web/reader/one")
        XCTAssertEqual(byId["b"]?.readerPath, "/web/reader/two")
        XCTAssertEqual(byId["c"]?.readerPath, "/web/reader/three")
        XCTAssertNil(byId["d"]?.readerPath)

        service.processBookInfo(payload: ["bookId": "a", "title": "Title"],
                                reader: ReaderLocation(bookId: "a", path: "/web/reader/new"))
        service.processBookmarkList(payload: ["bookId": "b", "updated": []],
                                    reader: ReaderLocation(bookId: "b", path: "/web/reader/empty"))
        await service.waitForPendingWrites()
        store.viewContext.refreshAllObjects()
        XCTAssertEqual(byId["a"]?.readerPath, "/web/reader/new")
        XCTAssertEqual(byId["b"]?.readerPath, "/web/reader/empty")
    }

    // MARK: - Highlight Tests (US1)

    func testProcessHighlightCreatesHighlightAndBook() {
        let expectation = expectation(description: "Highlight saved")
        let payload: [String: Any] = [
            "bookId": "book1",
            "markText": "This is highlighted text",
            "style": 0,
            "chapterUid": 5,
            "chapterTitle": "Chapter Five",
            "range": "0-100",
            "bookTitle": "Test Book",
            "bookAuthor": "Test Author"
        ]
        let rawMessage: [String: Any] = [
            "type": "highlight",
            "url": "https://i.weread.qq.com/book/bookmark",
            "method": "POST",
            "timestamp": 1775193600000.0,
            "body": payload
        ]

        service.processHighlight(payload: payload, rawMessage: rawMessage)

        // Give background context time to save and merge
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let request: NSFetchRequest<Highlight> = Highlight.fetchRequest()
            let highlights = try? self.store.viewContext.fetch(request)
            XCTAssertEqual(highlights?.count, 1)

            let h = highlights?.first
            XCTAssertEqual(h?.text, "This is highlighted text")
            XCTAssertEqual(h?.highlightType, "straight") // style 0 = straight
            XCTAssertEqual(h?.chapterUid, "5")
            XCTAssertEqual(h?.chapterTitle, "Chapter Five")
            XCTAssertEqual(h?.range, "0-100")
            XCTAssertEqual(h?.highlightId, "book1_5_0-100")
            XCTAssertNotNil(h?.rawPayload)
            XCTAssertEqual(h?.serverDeleted, false)

            // Verify book was created
            XCTAssertEqual(h?.book?.bookId, "book1")
            XCTAssertEqual(h?.book?.title, "Test Book")
            XCTAssertEqual(h?.book?.author, "Test Author")

            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    func testHighlightStyleMapping() {
        let expectation = expectation(description: "Styles mapped")
        let styles: [(Int, String)] = [(0, "straight"), (1, "marker"), (2, "wavy"), (99, "straight")]

        for (index, (style, _)) in styles.enumerated() {
            let payload: [String: Any] = [
                "bookId": "book-style-\(index)",
                "markText": "text \(index)",
                "style": style
            ]
            let rawMessage: [String: Any] = ["type": "highlight", "timestamp": 1775193600000.0, "body": payload]
            service.processHighlight(payload: payload, rawMessage: rawMessage)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            for (index, (_, expected)) in styles.enumerated() {
                let request: NSFetchRequest<Highlight> = Highlight.fetchRequest()
                request.predicate = NSPredicate(format: "book.bookId == %@", "book-style-\(index)")
                let results = try? self.store.viewContext.fetch(request)
                XCTAssertEqual(results?.first?.highlightType, expected, "Style \(index) should map to \(expected)")
            }
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    func testHighlightMissingMarkTextIsIgnored() {
        let expectation = expectation(description: "No highlight saved")
        let payload: [String: Any] = ["bookId": "book1"]
        let rawMessage: [String: Any] = ["type": "highlight", "timestamp": 1775193600000.0, "body": payload]

        service.processHighlight(payload: payload, rawMessage: rawMessage)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let request: NSFetchRequest<Highlight> = Highlight.fetchRequest()
            let highlights = try? self.store.viewContext.fetch(request)
            XCTAssertEqual(highlights?.count, 0)
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    func testHighlightMissingBookIdIsIgnored() {
        let expectation = expectation(description: "No highlight saved")
        let payload: [String: Any] = ["markText": "some text"]
        let rawMessage: [String: Any] = ["type": "highlight", "timestamp": 1775193600000.0, "body": payload]

        service.processHighlight(payload: payload, rawMessage: rawMessage)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let request: NSFetchRequest<Highlight> = Highlight.fetchRequest()
            let highlights = try? self.store.viewContext.fetch(request)
            XCTAssertEqual(highlights?.count, 0)
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    func testDuplicateHighlightsAreStoredSeparately() {
        let expectation = expectation(description: "Duplicates stored")
        let payload: [String: Any] = [
            "bookId": "book1",
            "markText": "same text",
            "style": 0
        ]
        let rawMessage: [String: Any] = ["type": "highlight", "timestamp": 1775193600000.0, "body": payload]

        service.processHighlight(payload: payload, rawMessage: rawMessage)
        service.processHighlight(payload: payload, rawMessage: rawMessage)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let request: NSFetchRequest<Highlight> = Highlight.fetchRequest()
            let highlights = try? self.store.viewContext.fetch(request)
            // Each gets a unique UUID since no bookmarkId is provided
            XCTAssertEqual(highlights?.count, 2)
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    func testDeleteHighlightRemovesRecord() {
        let expectation = expectation(description: "Highlight deleted")
        // First create a highlight
        let context = store.viewContext
        let book = Book(context: context)
        book.bookId = "book-del"
        book.title = "Del Book"
        book.author = "Author"
        book.createdAt = Date()
        book.updatedAt = Date()

        let highlight = Highlight(context: context)
        highlight.highlightId = "book-del_5_0-100"
        highlight.text = "to be deleted"
        highlight.highlightType = "straight"
        highlight.chapterUid = "5"
        highlight.range = "0-100"
        highlight.createdAt = Date()
        highlight.capturedAt = Date()
        highlight.serverDeleted = false
        highlight.book = book
        store.saveContext(context)

        // Now process delete
        let deletePayload: [String: Any] = ["bookmarkId": "book-del_5_0-100"]
        service.processDeleteHighlight(payload: deletePayload)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let request: NSFetchRequest<Highlight> = Highlight.fetchRequest()
            request.predicate = NSPredicate(format: "highlightId == %@", "book-del_5_0-100")
            let results = try? self.store.viewContext.fetch(request)
            XCTAssertEqual(results?.count, 0, "Highlight should be deleted from CoreData")
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    // MARK: - Thought Tests (US2)

    func testProcessThoughtCreatesThoughtAndBook() {
        let expectation = expectation(description: "Thought saved")
        let payload: [String: Any] = [
            "bookId": "book-t1",
            "content": "My thought about this",
            "abstract": "The passage being annotated",
            "chapterUid": 3,
            "reviewId": "rev-1",
            "bookTitle": "Thought Book",
            "bookAuthor": "Thought Author"
        ]
        let rawMessage: [String: Any] = ["type": "thought", "timestamp": 1775193600000.0, "body": payload]

        service.processThought(payload: payload, rawMessage: rawMessage)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let request: NSFetchRequest<Thought> = Thought.fetchRequest()
            let thoughts = try? self.store.viewContext.fetch(request)
            XCTAssertEqual(thoughts?.count, 1)

            let t = thoughts?.first
            XCTAssertEqual(t?.thoughtText, "My thought about this")
            XCTAssertEqual(t?.passageText, "The passage being annotated")
            XCTAssertEqual(t?.chapterUid, "3")
            XCTAssertEqual(t?.thoughtId, "rev-1")
            XCTAssertEqual(t?.reviewId, "rev-1")
            XCTAssertEqual(t?.serverDeleted, false)
            XCTAssertEqual(t?.book?.bookId, "book-t1")

            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    @MainActor
    func testNumericReviewIdAllowsAnImmediateThoughtUpdate() async throws {
        service.processThought(payload: ["bookId": "book", "content": "original", "reviewId": 42], rawMessage: [:])
        service.processThoughtUpdate(payload: ["reviewId": "42", "content": "edited"], rawMessage: [:])
        await service.waitForPendingWrites()

        let thoughts = try store.viewContext.fetch(Thought.fetchRequest())
        XCTAssertEqual(thoughts.count, 1)
        let thought = try XCTUnwrap(thoughts.first)
        XCTAssertEqual(thought.reviewId, "42")
        XCTAssertEqual(thought.thoughtId, "42")
        XCTAssertEqual(thought.thoughtText, "edited")
    }

    @MainActor
    func testThoughtsWithMissingOrEmptyReviewIdsKeepDistinctLocalIds() async throws {
        service.processThought(payload: ["bookId": "book", "content": "one"], rawMessage: [:])
        service.processThought(payload: ["bookId": "book", "content": "two", "reviewId": ""], rawMessage: [:])
        await service.waitForPendingWrites()

        let thoughts = try store.viewContext.fetch(Thought.fetchRequest())
        XCTAssertEqual(thoughts.count, 2)
        XCTAssertTrue(thoughts.allSatisfy { $0.reviewId == nil })
        XCTAssertEqual(Set(thoughts.compactMap { UUID(uuidString: $0.thoughtId ?? "") }).count, 2)
    }

    func testProcessThoughtUpdateModifiesExistingThought() {
        let expectation = expectation(description: "Thought updated")
        // Create a thought first
        let context = store.viewContext
        let book = Book(context: context)
        book.bookId = "book-upd"
        book.title = "Update Book"
        book.author = "Author"
        book.createdAt = Date()
        book.updatedAt = Date()

        let thought = Thought(context: context)
        thought.thoughtId = UUID().uuidString
        thought.reviewId = "rev-update-1"
        thought.thoughtText = "original thought"
        thought.passageText = "original passage"
        thought.createdAt = Date()
        thought.capturedAt = Date()
        thought.serverDeleted = false
        thought.book = book
        store.saveContext(context)

        // Now update it
        let updatePayload: [String: Any] = [
            "reviewId": "rev-update-1",
            "content": "updated thought text",
            "abstract": "updated passage"
        ]
        let rawMessage: [String: Any] = ["type": "updateThought", "timestamp": 1775193600000.0, "body": updatePayload]
        service.processThoughtUpdate(payload: updatePayload, rawMessage: rawMessage)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let request: NSFetchRequest<Thought> = Thought.fetchRequest()
            request.predicate = NSPredicate(format: "reviewId == %@", "rev-update-1")
            let results = try? self.store.viewContext.fetch(request)
            XCTAssertEqual(results?.first?.thoughtText, "updated thought text")
            XCTAssertEqual(results?.first?.passageText, "updated passage")
            XCTAssertNotNil(results?.first?.updatedAt)
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    func testThoughtMissingContentIsIgnored() {
        let expectation = expectation(description: "No thought saved")
        let payload: [String: Any] = ["bookId": "book1"]
        let rawMessage: [String: Any] = ["type": "thought", "timestamp": 1775193600000.0, "body": payload]

        service.processThought(payload: payload, rawMessage: rawMessage)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let request: NSFetchRequest<Thought> = Thought.fetchRequest()
            let thoughts = try? self.store.viewContext.fetch(request)
            XCTAssertEqual(thoughts?.count, 0)
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    func testDeleteThoughtRemovesRecord() {
        let expectation = expectation(description: "Thought deleted")
        let context = store.viewContext
        let book = Book(context: context)
        book.bookId = "book-tdel"
        book.title = "Del Book"
        book.author = "Author"
        book.createdAt = Date()
        book.updatedAt = Date()

        let thought = Thought(context: context)
        thought.thoughtId = "tid-del-1"
        thought.reviewId = "rev-del-1"
        thought.thoughtText = "to be deleted"
        thought.createdAt = Date()
        thought.capturedAt = Date()
        thought.serverDeleted = false
        thought.book = book
        store.saveContext(context)

        let deletePayload: [String: Any] = ["reviewId": "rev-del-1"]
        service.processDeleteThought(payload: deletePayload)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let request: NSFetchRequest<Thought> = Thought.fetchRequest()
            request.predicate = NSPredicate(format: "reviewId == %@", "rev-del-1")
            let results = try? self.store.viewContext.fetch(request)
            XCTAssertEqual(results?.count, 0, "Thought should be deleted from CoreData")
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    func testDeleteThoughtNoMatchingReviewId() {
        let expectation = expectation(description: "No crash on missing reviewId")
        let deletePayload: [String: Any] = ["reviewId": "nonexistent-review-id"]
        service.processDeleteThought(payload: deletePayload)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    // MARK: - Personal review list

    @MainActor
    func testReviewListUnwrapsPlaintextAndDeduplicatesWithinAndAcrossBatches() async throws {
        let nested: [String: Any] = ["reviewId": "outer", "review": [
            "bookId": 42, "content": "YWJjZGVm", "abstract": "5L2g5aW9", "type": 1,
            "chapterUid": 9, "chapterName": "第一章", "range": "12-34", "createTime": 1_700_000_000
        ] as [String: Any]]
        let flat: [String: Any] = [
            "bookId": "42", "reviewId": 123, "content": "  保留换行\n", "createTime": 123.5,
            "chapterName": "  ", "chapterTitle": "第二章"
        ]
        let inner: [String: Any] = ["bookId": "42", "review": [
            "reviewId": "inner", "content": "想法", "createTime": NSNumber(value: 456)
        ] as [String: Any]]
        let payload = ["reviews": [nested, flat, inner, nested]]
        service.processReviewList(payload: payload)
        service.processReviewList(payload: payload)
        service.processThought(payload: ["bookId": "42", "reviewId": "outer", "content": "late add"], rawMessage: [:])
        await service.waitForPendingWrites()

        let books = try store.viewContext.fetch(Book.fetchRequest())
        XCTAssertEqual(books.count, 1)
        let book = try XCTUnwrap(books.first)
        XCTAssertEqual(book.bookId, "42")
        let thoughts = book.visibleThoughts
        XCTAssertEqual(thoughts.compactMap(\.reviewId), ["123", "inner", "outer"])
        XCTAssertTrue(thoughts.allSatisfy { $0.thoughtId == $0.reviewId && $0.updatedAt == nil && $0.rawPayload != nil })
        XCTAssertEqual(thoughts.map(\.createdAt), [123.5, 456, 1_700_000_000].map(Date.init(timeIntervalSince1970:)))
        XCTAssertEqual(thoughts.first?.thoughtText, "  保留换行\n")
        XCTAssertEqual(thoughts.first?.chapterTitle, "第二章")
        let thought = try XCTUnwrap(thoughts.last)
        XCTAssertEqual(thought.thoughtText, "YWJjZGVm")
        XCTAssertEqual(thought.passageText, "5L2g5aW9")
        XCTAssertEqual(thought.chapterUid, "9")
        XCTAssertEqual(thought.chapterTitle, "第一章")
        XCTAssertEqual(thought.range, "12-34")
    }

    @MainActor
    func testReviewListUpdatesLiveAndLegacyThoughtsWithoutRegressingMissingFields() async throws {
        service.processThought(payload: [
            "bookId": "b", "reviewId": "live", "content": "old", "abstract": "before", "chapterTitle": "original"
        ], rawMessage: ["timestamp": 123000.0])
        service.processThought(payload: ["bookId": "b", "content": "legacy"], rawMessage: [:])
        service.processThoughtReviewId(payload: ["bookId": "b", "reviewId": "server", "content": "legacy"])
        let delta: [String: Any] = ["reviews": [
            ["review": ["reviewId": "live", "content": "edited", "abstract": "after", "chapterName": "updated"]],
            ["reviewId": "server", "content": "new", "chapterTitle": "chapter"]
        ] as [[String: Any]]]
        service.processReviewList(payload: delta)
        await service.waitForPendingWrites()
        let thoughts = try store.viewContext.fetch(Thought.fetchRequest())
        XCTAssertEqual(thoughts.count, 2)
        let live = try XCTUnwrap(thoughts.first { $0.reviewId == "live" })
        let legacy = try XCTUnwrap(thoughts.first { $0.reviewId == "server" })
        XCTAssertNotEqual(legacy.thoughtId, legacy.reviewId)
        XCTAssertEqual(legacy.thoughtText, "new")
        XCTAssertEqual(legacy.chapterTitle, "chapter")
        XCTAssertEqual(live.thoughtText, "edited")
        XCTAssertEqual(live.createdAt, Date(timeIntervalSince1970: 123))
        let updatedAt = try XCTUnwrap(live.updatedAt)

        service.processReviewList(payload: delta)
        service.processReviewList(payload: ["reviews": [
            ["reviewId": "live", "content": "edited", "chapterTitle": " \n"]
        ]])
        await service.waitForPendingWrites()
        XCTAssertEqual(live.passageText, "after")
        XCTAssertEqual(live.chapterTitle, "updated")
        XCTAssertEqual(live.updatedAt, updatedAt)
    }

    @MainActor
    func testReviewListMatchesThoughtIdAndPrioritizesBothRemovalFormats() async throws {
        let entries = ["old", "remove", "both", "1"].map { ["reviewId": $0, "bookId": "b", "content": "initial"] }
        service.processReviewList(payload: ["reviews": entries])
        await service.waitForPendingWrites()
        let existing = try store.viewContext.fetch(Thought.fetchRequest())
        for thought in existing where thought.thoughtId == "old" || thought.thoughtId == "remove" {
            thought.reviewId = nil
        }
        let both = try XCTUnwrap(existing.first { $0.reviewId == "both" })
        both.thoughtId = "local-uuid"
        try store.viewContext.save()

        service.processReviewList(payload: ["removed": ["remove", "unknown", ["reviewId": true]] as [Any]])
        service.processReviewList(payload: [
            "reviews": [entries[2], ["reviewId": "old", "content": "backfilled"],
                        ["reviewId": "never-insert", "bookId": "b", "content": "ignore"]],
            "removed": [["reviewId": "both"], ["reviewId": "never-insert"]]
        ])
        await service.waitForPendingWrites()
        let remaining = try store.viewContext.fetch(Thought.fetchRequest())
        XCTAssertEqual(remaining.compactMap(\.thoughtId).sorted(), ["1", "old"])
        let old = try XCTUnwrap(remaining.first { $0.thoughtId == "old" })
        XCTAssertEqual(old.reviewId, "old")
        XCTAssertEqual(old.thoughtText, "backfilled")
    }

    @MainActor
    func testReviewListIgnoresLikesOtherTypesAndMalformedEntries() async throws {
        service.processReviewList(payload: ["reviews": "bad", "removed": [NSNull(), "", [:]] as [Any]])
        service.processReviewList(payload: ["reviews": [
            NSNull(), 12, ["review": "bad"], ["bookId": "b", "content": "missing id"],
            ["reviewId": "no-book", "content": "missing book"],
            ["reviewId": "like", "bookId": "b", "like": 1],
            ["reviewId": "blank", "bookId": "b", "content": " 　\n"],
            ["reviewId": "bool", "bookId": "b", "content": "not a thought", "type": true],
            ["reviewId": "other", "review": ["bookId": "b", "content": "not a thought", "type": 4]],
            ["reviewId": "empty", "bookId": "b", "content": ""]
        ] as [Any]])
        await service.waitForPendingWrites()
        XCTAssertEqual(try store.viewContext.count(for: Thought.fetchRequest()), 0)
        XCTAssertEqual(try store.viewContext.count(for: Book.fetchRequest()), 0)
    }

    @MainActor
    func testSyncedThoughtsCanBeBrowsedSearchedCopiedAndExported() async throws {
        service.processReviewList(payload: [
            "bookId": "b", "reviews": [["reviewId": "r", "content": "历史想法", "abstract": "相关原文", "chapterUid": 7]]
        ])
        service.processBookInfo(payload: ["bookId": "b", "title": "书名", "author": "作者", "cover": "https://example.org/c.jpg"])
        service.processChapterInfos(payload: ["bookId": "b", "chapters": ["7": "章节名"]])
        await service.waitForPendingWrites()

        let browse = NotesWindowModel(store: store)
        browse.open(bookId: "b")
        let notes = try XCTUnwrap(browse.selectedBook)
        let chapter = try XCTUnwrap(notes.chapters(filter: .thoughts, keyword: "原文").first)
        XCTAssertEqual(chapter.title, "章节名")
        XCTAssertEqual(chapter.thoughts.first?.copyText, "相关原文\n\n历史想法")
        XCTAssertEqual(notes.coverURL?.absoluteString, "https://example.org/c.jpg")
        let search = NotesSearchService(store: store)
        for query in ["历史想法", "原文", "章节名", "书名"] {
            XCTAssertEqual(search.search(keyword: query).flatMap(\.thoughts).compactMap(\.reviewId), ["r"])
        }
        let export = NotesExportService(store: store)
        let books = browse.booksForExport(bookId: "b")
        let markdown = export.exportToMarkdown(books: books)
        let json = export.exportToJSON(books: books)
        for text in ["书名", "作者", "章节名", "相关原文", "历史想法"] {
            XCTAssertTrue(markdown.contains(text))
            XCTAssertTrue(json.contains(text))
        }
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let book = try XCTUnwrap((root["books"] as? [[String: Any]])?.first)
        let thought = try XCTUnwrap((book["thoughts"] as? [[String: Any]])?.first)
        XCTAssertEqual(thought["reviewId"] as? String, "r")
        XCTAssertEqual(thought["thoughtId"] as? String, "r")
    }

    // MARK: - ThoughtReviewId Tests

    func testProcessThoughtReviewIdAssignsId() {
        let expectation = expectation(description: "ReviewId assigned")
        let context = store.viewContext
        let book = Book(context: context)
        book.bookId = "book-rev"
        book.title = "Review Book"
        book.author = "Author"
        book.createdAt = Date()
        book.updatedAt = Date()

        let thought = Thought(context: context)
        thought.thoughtId = UUID().uuidString
        thought.thoughtText = "My deep thought"
        thought.createdAt = Date()
        thought.capturedAt = Date()
        thought.serverDeleted = false
        thought.book = book
        store.saveContext(context)

        let payload: [String: Any] = [
            "reviewId": "16108167_885BNTrVd",
            "bookId": "book-rev",
            "content": "My deep thought"
        ]
        service.processThoughtReviewId(payload: payload)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let request: NSFetchRequest<Thought> = Thought.fetchRequest()
            request.predicate = NSPredicate(format: "book.bookId == %@", "book-rev")
            let results = try? self.store.viewContext.fetch(request)
            XCTAssertEqual(results?.first?.reviewId, "16108167_885BNTrVd")
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    func testProcessThoughtReviewIdNoMatch() {
        let expectation = expectation(description: "No match, no crash")
        let payload: [String: Any] = [
            "reviewId": "16108167_noMatch",
            "bookId": "nonexistent-book",
            "content": "no matching thought"
        ]
        service.processThoughtReviewId(payload: payload)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let request: NSFetchRequest<Thought> = Thought.fetchRequest()
            let results = try? self.store.viewContext.fetch(request)
            XCTAssertEqual(results?.count, 0)
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    func testProcessThoughtReviewIdSkipsAlreadyAssigned() {
        let expectation = expectation(description: "Already assigned skipped")
        let context = store.viewContext
        let book = Book(context: context)
        book.bookId = "book-rev2"
        book.title = "Book"
        book.author = "Author"
        book.createdAt = Date()
        book.updatedAt = Date()

        let thought = Thought(context: context)
        thought.thoughtId = UUID().uuidString
        thought.reviewId = "existing-review-id"
        thought.thoughtText = "Already has reviewId"
        thought.createdAt = Date()
        thought.capturedAt = Date()
        thought.serverDeleted = false
        thought.book = book
        store.saveContext(context)

        let payload: [String: Any] = [
            "reviewId": "new-review-id",
            "bookId": "book-rev2",
            "content": "Already has reviewId"
        ]
        service.processThoughtReviewId(payload: payload)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let request: NSFetchRequest<Thought> = Thought.fetchRequest()
            request.predicate = NSPredicate(format: "book.bookId == %@", "book-rev2")
            let results = try? self.store.viewContext.fetch(request)
            XCTAssertEqual(results?.first?.reviewId, "existing-review-id")
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    // MARK: - Integration: Book Reuse

    @MainActor
    func testMultipleAnnotationsReuseExistingBook() async throws {
        let payload1: [String: Any] = [
            "bookId": "shared-book",
            "markText": "highlight one",
            "style": 0,
            "bookTitle": "Shared Book",
            "bookAuthor": "Shared Author"
        ]
        let payload2: [String: Any] = [
            "bookId": "shared-book",
            "content": "thought one",
            "abstract": "passage"
        ]
        let raw1: [String: Any] = ["type": "highlight", "timestamp": 1775193600000.0, "body": payload1]
        let raw2: [String: Any] = ["type": "thought", "timestamp": 1775193600000.0, "body": payload2]

        service.processHighlight(payload: payload1, rawMessage: raw1)
        service.processThought(payload: payload2, rawMessage: raw2)
        await service.waitForPendingWrites()

        let books = try store.viewContext.fetch(Book.fetchRequest())
        XCTAssertEqual(books.count, 1)
        let book = try XCTUnwrap(books.first)
        XCTAssertEqual(book.bookId, "shared-book")
        XCTAssertEqual(book.title, "Shared Book")
        XCTAssertEqual(book.highlights?.count, 1)
        XCTAssertEqual(book.thoughts?.count, 1)
    }

    @MainActor
    func testQueuedCapturesKeepBookChapterAndReviewMetadataWithoutDoubleDecoding() async throws {
        let text = "YWJjZGVm" // Plaintext at the bridge, also valid Base64 for "abcdef".
        for index in 0..<12 {
            service.processHighlight(payload: [
                "bookId": "book", "chapterUid": 7, "bookmarkId": "h\(index)", "markText": text
            ], rawMessage: [:])
        }
        service.processBookInfo(payload: ["bookId": "book", "title": "Title", "author": "Author"])
        service.processThought(payload: [
            "bookId": "book", "chapterUid": 7, "content": text, "abstract": text
        ], rawMessage: [:])
        service.processThoughtReviewId(payload: ["bookId": "book", "reviewId": "review", "content": text])
        service.processChapterInfos(payload: ["bookId": "book", "chapters": ["7": "Chapter"]])
        await service.waitForPendingWrites()

        let books = try store.viewContext.fetch(Book.fetchRequest())
        XCTAssertEqual(books.count, 1)
        XCTAssertEqual(books.first?.title, "Title")
        XCTAssertEqual(books.first?.author, "Author")
        let highlights = try store.viewContext.fetch(Highlight.fetchRequest())
        XCTAssertEqual(highlights.count, 12)
        XCTAssertTrue(highlights.allSatisfy { $0.text == text && $0.chapterTitle == "Chapter" })
        let thought = try XCTUnwrap(store.viewContext.fetch(Thought.fetchRequest()).first)
        XCTAssertEqual(thought.reviewId, "review")
        XCTAssertEqual(thought.thoughtText, text)
        XCTAssertEqual(thought.passageText, text)
        XCTAssertEqual(thought.chapterTitle, "Chapter")
    }
}
