import XCTest
import CoreData
@testable import WeReadMac

final class BookmarkListSyncTests: XCTestCase {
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

    // MARK: - T005: Basic Sync with Field Mappings

    func testProcessBookmarkListCreatesHighlightsWithCorrectFieldMappings() {
        let expectation = expectation(description: "Bookmarks synced")
        let payload: [String: Any] = [
            "synckey": 1774941740,
            "updated": [
                [
                    "bookId": "CB_Test123",
                    "chapterUid": 373,
                    "bookVersion": 0,
                    "colorStyle": 5,
                    "type": 1,
                    "style": 1,
                    "range": "142-182",
                    "markText": "他仰首看去，天边时不时有几道遁光闪过",
                    "createTime": 1774940453,
                    "bookmarkId": "CB_Test123_373_142-182",
                    "chapterName": "再改颜容入瑶阴",
                    "chapterIdx": 373
                ],
                [
                    "bookId": "CB_Test123",
                    "chapterUid": 371,
                    "bookVersion": 0,
                    "colorStyle": 3,
                    "type": 1,
                    "style": 2,
                    "range": "1985-2023",
                    "markText": "水一齐跃出顶门，把法诀一运",
                    "createTime": 1774939887,
                    "bookmarkId": "CB_Test123_371_1985-2023",
                    "chapterName": "真人遗宝，赤砂雷珠",
                    "chapterIdx": 371
                ],
                [
                    "bookId": "CB_Test123",
                    "chapterUid": 100,
                    "style": 0,
                    "range": "0-50",
                    "markText": "第三条划线",
                    "createTime": 1774930000,
                    "bookmarkId": "CB_Test123_100_0-50",
                    "chapterName": "序章",
                    "chapterIdx": 100
                ]
            ] as [[String: Any]]
        ]

        service.processBookmarkList(payload: payload)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let request: NSFetchRequest<Highlight> = Highlight.fetchRequest()
            request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: true)]
            let highlights = try? self.store.viewContext.fetch(request)

            XCTAssertEqual(highlights?.count, 3, "Should create 3 highlights")

            // Verify first highlight field mappings
            let h1 = highlights?.first(where: { $0.highlightId == "CB_Test123_373_142-182" })
            XCTAssertNotNil(h1)
            XCTAssertEqual(h1?.text, "他仰首看去，天边时不时有几道遁光闪过", "markText should be stored as plaintext, not base64 decoded")
            XCTAssertEqual(h1?.highlightType, "marker", "style 1 should map to marker")
            XCTAssertEqual(h1?.styleRaw?.int16Value, 1)
            XCTAssertEqual(h1?.colorStyle?.int16Value, 5)
            XCTAssertEqual(h1?.chapterUid, "373")
            XCTAssertEqual(h1?.chapterTitle, "再改颜容入瑶阴", "chapterName should map to chapterTitle")
            XCTAssertEqual(h1?.range, "142-182")
            XCTAssertEqual(h1?.serverDeleted, false)
            XCTAssertNotNil(h1?.capturedAt)
            XCTAssertNotNil(h1?.rawPayload)

            // Verify createTime is in seconds (not milliseconds)
            let expectedDate = Date(timeIntervalSince1970: 1774940453)
            XCTAssertEqual(h1?.createdAt?.timeIntervalSince1970 ?? 0, expectedDate.timeIntervalSince1970, accuracy: 1.0)

            // Verify second highlight style mapping
            let h2 = highlights?.first(where: { $0.highlightId == "CB_Test123_371_1985-2023" })
            XCTAssertEqual(h2?.highlightType, "wavy", "style 2 should map to wavy")
            XCTAssertEqual(h2?.styleRaw?.int16Value, 2)
            XCTAssertEqual(h2?.colorStyle?.int16Value, 3)

            // Verify third highlight style mapping
            let h3 = highlights?.first(where: { $0.highlightId == "CB_Test123_100_0-50" })
            XCTAssertEqual(h3?.highlightType, "straight", "style 0 should map to straight")
            XCTAssertEqual(h3?.styleRaw?.int16Value, 0)
            XCTAssertNil(h3?.colorStyle)

            // Verify book was created
            let bookRequest: NSFetchRequest<Book> = Book.fetchRequest()
            let books = try? self.store.viewContext.fetch(bookRequest)
            XCTAssertEqual(books?.count, 1, "All highlights share one book")
            XCTAssertEqual(books?.first?.bookId, "CB_Test123")

            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    // MARK: - T006: Deduplication

    func testProcessBookmarkListDeduplicatesOnSecondCall() {
        let expectation = expectation(description: "No duplicates")
        let payload: [String: Any] = [
            "updated": [
                [
                    "bookId": "CB_Dedup",
                    "chapterUid": 1,
                    "style": 0,
                    "range": "0-10",
                    "markText": "dedup text",
                    "createTime": 1774940000,
                    "bookmarkId": "CB_Dedup_1_0-10",
                    "chapterName": "Chapter 1"
                ]
            ] as [[String: Any]]
        ]

        service.processBookmarkList(payload: payload)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            // Call again with same payload
            self.service.processBookmarkList(payload: payload)

            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let request: NSFetchRequest<Highlight> = Highlight.fetchRequest()
                let highlights = try? self.store.viewContext.fetch(request)
                XCTAssertEqual(highlights?.count, 1, "Should not create duplicate")
                expectation.fulfill()
            }
        }
        wait(for: [expectation], timeout: 5.0)
    }

    // MARK: - T007: Partial Sync

    func testProcessBookmarkListUpdatesStyleAndChapterWithoutReplacingLocalText() {
        let expectation = expectation(description: "Partial sync")

        // Pre-populate 2 bookmarks
        let context = store.viewContext
        let book = Book(context: context)
        book.bookId = "CB_Partial"
        book.title = ""
        book.author = ""
        book.createdAt = Date()
        book.updatedAt = Date()

        let existing1 = Highlight(context: context)
        existing1.highlightId = "CB_Partial_1_0-10"
        existing1.text = "existing text 1"
        existing1.highlightType = "straight"
        existing1.styleRaw = 0
        existing1.colorStyle = 1
        existing1.chapterTitle = "Old chapter"
        existing1.range = "original range"
        existing1.chapterUid = "1"
        existing1.createdAt = Date()
        existing1.capturedAt = Date()
        existing1.serverDeleted = false
        existing1.book = book

        let existing2 = Highlight(context: context)
        existing2.highlightId = "CB_Partial_2_0-20"
        existing2.text = "existing text 2"
        existing2.highlightType = "marker"
        existing2.colorStyle = 5
        existing2.chapterUid = "2"
        existing2.createdAt = Date()
        existing2.capturedAt = Date()
        existing2.serverDeleted = false
        existing2.book = book

        store.saveContext(context)

        // Sync with 5 bookmarks (2 existing + 3 new)
        let payload: [String: Any] = [
            "updated": [
                ["bookId": "CB_Partial", "chapterUid": 1, "style": 2, "colorStyle": 4, "range": "0-10", "markText": "text 1", "createTime": 1774940000, "bookmarkId": "CB_Partial_1_0-10", "chapterName": "Ch1"],
                ["bookId": "CB_Partial", "chapterUid": 2, "style": 1, "range": "0-20", "markText": "text 2", "createTime": 1774940001, "bookmarkId": "CB_Partial_2_0-20", "chapterName": "Ch2"],
                ["bookId": "CB_Partial", "chapterUid": 3, "style": 2, "range": "0-30", "markText": "new text 3", "createTime": 1774940002, "bookmarkId": "CB_Partial_3_0-30", "chapterName": "Ch3"],
                ["bookId": "CB_Partial", "chapterUid": 4, "style": 0, "range": "0-40", "markText": "new text 4", "createTime": 1774940003, "bookmarkId": "CB_Partial_4_0-40", "chapterName": "Ch4"],
                ["bookId": "CB_Partial", "chapterUid": 5, "style": 1, "range": "0-50", "markText": "new text 5", "createTime": 1774940004, "bookmarkId": "CB_Partial_5_0-50", "chapterName": "Ch5"]
            ] as [[String: Any]]
        ]

        service.processBookmarkList(payload: payload)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let request: NSFetchRequest<Highlight> = Highlight.fetchRequest()
            request.predicate = NSPredicate(format: "book.bookId == %@", "CB_Partial")
            let highlights = try? self.store.viewContext.fetch(request)
            XCTAssertEqual(highlights?.count, 5, "Should have 5 total (2 existing + 3 new)")

            // Only fields supplied for style and chapter enrichment should change.
            let ex1 = highlights?.first(where: { $0.highlightId == "CB_Partial_1_0-10" })
            XCTAssertEqual(ex1?.text, "existing text 1", "Existing highlight should not be overwritten")
            XCTAssertEqual(ex1?.range, "original range")
            XCTAssertEqual(ex1?.styleRaw?.int16Value, 2)
            XCTAssertEqual(ex1?.highlightType, "wavy")
            XCTAssertEqual(ex1?.colorStyle?.int16Value, 4)
            XCTAssertEqual(ex1?.chapterTitle, "Ch1")

            let ex2 = highlights?.first(where: { $0.highlightId == "CB_Partial_2_0-20" })
            XCTAssertEqual(ex2?.text, "existing text 2", "Existing highlight should not be overwritten")
            XCTAssertEqual(ex2?.styleRaw?.int16Value, 1)
            XCTAssertEqual(ex2?.colorStyle?.int16Value, 5, "An omitted color must not clear the existing value")
            XCTAssertEqual(ex2?.chapterTitle, "Ch2")

            // Verify new ones exist
            let new3 = highlights?.first(where: { $0.highlightId == "CB_Partial_3_0-30" })
            XCTAssertNotNil(new3)
            XCTAssertEqual(new3?.text, "new text 3")

            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    // MARK: - T008: Edge Cases

    @MainActor
    func testBookmarkListBackfillsHistoricalColorAndPreservesMissingFields() async throws {
        service.processHighlight(payload: [
            "bookId": "book", "bookmarkId": "old", "markText": "original", "chapterTitle": "Local chapter"
        ], rawMessage: ["timestamp": 123000.0])
        service.processBookmarkList(payload: ["updated": [
            ["bookmarkId": "old", "style": NSNumber(value: 1), "colorStyle": NSNumber(value: 2)]
        ]])
        service.processBookmarkList(payload: ["updated": [
            ["bookmarkId": "old", "chapterName": "  ", "style": NSNull(), "colorStyle": NSNull()]
        ]])
        await service.waitForPendingWrites()

        let highlights = try store.viewContext.fetch(Highlight.fetchRequest())
        XCTAssertEqual(highlights.count, 1)
        let h = try XCTUnwrap(highlights.first)
        XCTAssertEqual(h.colorStyle?.int16Value, 2)
        XCTAssertEqual(h.styleRaw?.int16Value, 1)
        XCTAssertEqual(h.highlightType, "marker")
        XCTAssertEqual(h.text, "original")
        XCTAssertEqual(h.chapterTitle, "Local chapter")
        XCTAssertEqual(h.createdAt, Date(timeIntervalSince1970: 123))
    }

    @MainActor
    func testSuccessiveBookmarkListsApplyPartialUpdatesAndDeduplicateWithinBatch() async throws {
        let entry: [String: Any] = [
            "bookId": "book", "bookmarkId": "id", "markText": "YWJjZGVm",
            "colorStyle": NSNumber(value: 2), "style": NSNumber(value: 1)
        ]
        service.processBookmarkList(payload: ["updated": [entry, entry]])
        service.processBookmarkList(payload: ["updated": [
            ["bookId": "book", "bookmarkId": "id", "colorStyle": 5]
        ]])
        await service.waitForPendingWrites()

        let highlights = try store.viewContext.fetch(Highlight.fetchRequest())
        XCTAssertEqual(highlights.count, 1)
        let h = try XCTUnwrap(highlights.first)
        XCTAssertEqual(h.text, "YWJjZGVm")
        XCTAssertEqual(h.styleRaw?.int16Value, 1)
        XCTAssertEqual(h.highlightType, "marker")
        XCTAssertEqual(h.colorStyle?.int16Value, 5)
    }

    @MainActor
    func testBookmarkListAppliesStringAndDictionaryRemovalsEvenWithoutUpdates() async throws {
        let entries = ["string", "dict", "both", "keep"].map {
            ["bookId": "book", "bookmarkId": $0, "markText": "text"]
        }
        service.processBookmarkList(payload: ["updated": entries])
        service.processBookmarkList(payload: ["removed": ["string", "unknown"]])
        service.processBookmarkList(payload: ["updated": [], "removed": [["bookmarkId": "dict"]]])
        service.processBookmarkList(payload: [
            "updated": [entries[2], ["bookId": "book", "bookmarkId": "new", "markText": "new text"]],
            "removed": [["bookmarkId": "both"]]
        ])
        await service.waitForPendingWrites()

        let highlights = try store.viewContext.fetch(Highlight.fetchRequest())
        XCTAssertEqual(highlights.compactMap(\.highlightId).sorted(), ["keep", "new"])
    }

    func testProcessBookmarkListEmptyUpdatedArray() {
        let expectation = expectation(description: "Empty array")
        let payload: [String: Any] = ["updated": [] as [[String: Any]]]

        service.processBookmarkList(payload: payload)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let request: NSFetchRequest<Highlight> = Highlight.fetchRequest()
            let highlights = try? self.store.viewContext.fetch(request)
            XCTAssertEqual(highlights?.count, 0)
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    func testProcessBookmarkListMissingUpdatedField() {
        let expectation = expectation(description: "Missing updated")
        let payload: [String: Any] = ["synckey": 123]

        service.processBookmarkList(payload: payload)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let request: NSFetchRequest<Highlight> = Highlight.fetchRequest()
            let highlights = try? self.store.viewContext.fetch(request)
            XCTAssertEqual(highlights?.count, 0)
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    func testProcessBookmarkListSkipsMalformedEntries() {
        let expectation = expectation(description: "Malformed skipped")
        let payload: [String: Any] = [
            "updated": [
                // Missing bookmarkId — should be skipped
                ["bookId": "CB_Mal", "chapterUid": 1, "style": 0, "range": "0-10", "markText": "text", "createTime": 1774940000, "chapterName": "Ch1"],
                // Missing markText — should be skipped
                ["bookId": "CB_Mal", "chapterUid": 2, "style": 0, "range": "0-20", "createTime": 1774940001, "bookmarkId": "CB_Mal_2_0-20", "chapterName": "Ch2"],
                // Valid entry — should be saved
                ["bookId": "CB_Mal", "chapterUid": 3, "style": 0, "range": "0-30", "markText": "valid text", "createTime": 1774940002, "bookmarkId": "CB_Mal_3_0-30", "chapterName": "Ch3"]
            ] as [[String: Any]]
        ]

        service.processBookmarkList(payload: payload)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let request: NSFetchRequest<Highlight> = Highlight.fetchRequest()
            let highlights = try? self.store.viewContext.fetch(request)
            XCTAssertEqual(highlights?.count, 1, "Only valid entry should be saved")
            XCTAssertEqual(highlights?.first?.highlightId, "CB_Mal_3_0-30")
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    // MARK: - T011: Search Compatibility (US2)

    func testSyncedBookmarksAreSearchable() {
        let expectation = expectation(description: "Searchable")
        let payload: [String: Any] = [
            "updated": [
                [
                    "bookId": "CB_Search",
                    "chapterUid": 1,
                    "style": 0,
                    "range": "0-50",
                    "markText": "独特的搜索测试文本",
                    "createTime": 1774940000,
                    "bookmarkId": "CB_Search_1_0-50",
                    "chapterName": "搜索章节"
                ]
            ] as [[String: Any]]
        ]

        service.processBookmarkList(payload: payload)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let searchService = NotesSearchService(store: self.store)
            let results = searchService.search(keyword: "独特的搜索测试文本")
            XCTAssertEqual(results.count, 1, "Synced bookmark should appear in search")
            XCTAssertEqual(results.first?.highlights.count, 1)
            XCTAssertEqual(results.first?.highlights.first?.text, "独特的搜索测试文本")
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    // MARK: - T012: Export Compatibility (US2)

    func testSyncedBookmarksAreExportable() {
        let expectation = expectation(description: "Exportable")

        // First create a book with title via processBookInfo so export has a title
        let bookInfoPayload: [String: Any] = ["bookId": "CB_Export", "title": "导出测试书", "author": "测试作者"]

        let payload: [String: Any] = [
            "updated": [
                [
                    "bookId": "CB_Export",
                    "chapterUid": 1,
                    "style": 0,
                    "range": "0-50",
                    "markText": "导出测试划线文本",
                    "createTime": 1774940000,
                    "bookmarkId": "CB_Export_1_0-50",
                    "chapterName": "导出章节"
                ]
            ] as [[String: Any]]
        ]

        service.processBookmarkList(payload: payload)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            // Update book info
            self.service.processBookInfo(payload: bookInfoPayload)

            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let bookRequest: NSFetchRequest<Book> = Book.fetchRequest()
                bookRequest.predicate = NSPredicate(format: "bookId == %@", "CB_Export")
                guard let book = try? self.store.viewContext.fetch(bookRequest).first else {
                    XCTFail("Book should exist")
                    expectation.fulfill()
                    return
                }

                let exportService = NotesExportService(store: self.store)

                // Test Markdown export
                let markdown = exportService.exportToMarkdown(book: book)
                XCTAssertTrue(markdown.contains("导出测试划线文本"), "Markdown should contain highlight text")
                XCTAssertTrue(markdown.contains("导出章节"), "Markdown should contain chapter name")
                XCTAssertTrue(markdown.contains("导出测试书"), "Markdown should contain book title")

                // Test JSON export
                let json = exportService.exportToJSON(book: book)
                XCTAssertTrue(json.contains("导出测试划线文本"), "JSON should contain highlight text")
                XCTAssertTrue(json.contains("CB_Export_1_0-50"), "JSON should contain highlightId")

                expectation.fulfill()
            }
        }
        wait(for: [expectation], timeout: 5.0)
    }

    // MARK: - T015: Background Context (US3)

    func testProcessBookmarkListUsesBackgroundContext() {
        let coordinator = store.container.persistentStoreCoordinator
        let saved = expectation(forNotification: .NSManagedObjectContextDidSave, object: nil) { notification in
            guard let context = notification.object as? NSManagedObjectContext else { return false }
            return context.persistentStoreCoordinator === coordinator && context.concurrencyType == .privateQueueConcurrencyType
        }
        let payload: [String: Any] = [
            "updated": [
                [
                    "bookId": "CB_BG",
                    "chapterUid": 1,
                    "style": 0,
                    "range": "0-10",
                    "markText": "background test",
                    "createTime": 1774940000,
                    "bookmarkId": "CB_BG_1_0-10",
                    "chapterName": "Ch1"
                ]
            ] as [[String: Any]]
        ]

        service.processBookmarkList(payload: payload)

        wait(for: [saved], timeout: 3.0)
        XCTAssertEqual(try store.viewContext.count(for: Highlight.fetchRequest()), 1)
    }

    // MARK: - T016: Error Handling (US3)

    func testProcessBookmarkListHandlesInvalidPayloadGracefully() {
        let expectation = expectation(description: "No crash")

        // Completely invalid structure
        let payload1: [String: Any] = ["updated": "not an array"]
        service.processBookmarkList(payload: payload1)

        // Updated is an array but entries are not dictionaries
        let payload2: [String: Any] = ["updated": [1, 2, 3]]
        service.processBookmarkList(payload: payload2)

        // Empty payload
        let payload3: [String: Any] = [:]
        service.processBookmarkList(payload: payload3)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let request: NSFetchRequest<Highlight> = Highlight.fetchRequest()
            let highlights = try? self.store.viewContext.fetch(request)
            XCTAssertEqual(highlights?.count, 0, "No data should be persisted from invalid payloads")
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }
}
