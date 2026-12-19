import CoreData
import XCTest
@testable import WeReadMac

@MainActor
final class NotesWindowModelTests: XCTestCase {
    private func expectUpdate(file: StaticString = #filePath, line: UInt = #line,
                              _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .milliseconds(500)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                return XCTFail("Windows did not update within 500 ms", file: file, line: line)
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testBothWindowsFollowCaptureStyleMetadataAndDeletion() async throws {
        let store = NotesStore(inMemory: true)
        let capture = NotesCaptureService(store: store)
        let browse = NotesWindowModel(store: store)
        let search = NotesWindowModel(store: store)
        browse.open(bookId: nil)
        search.searchText = "passage"
        let windows = [browse, search]

        capture.processHighlight(payload: [
            "bookId": "a", "bookmarkId": "h", "chapterUid": 5, "markText": "passage", "colorStyle": 1,
            "bookTitle": " \n", "bookAuthor": "　"
        ], rawMessage: [:])
        try await expectUpdate {
            windows.allSatisfy { $0.results.first?.highlights.first?.colorStyle == 1 }
        }
        XCTAssertEqual(browse.selectedBook?.title, "未知书籍")
        XCTAssertEqual(browse.selectedBook?.author, "未知作者")
        let original = try XCTUnwrap(browse.selectedBook?.highlights.first)

        capture.processUpdateHighlight(payload: ["bookmarkId": "h", "colorStyle": 3])
        try await expectUpdate {
            windows.allSatisfy { $0.results.first?.highlights.first?.colorStyle == 3 }
        }
        XCTAssertEqual(original.colorStyle, 1)
        XCTAssertEqual(browse.selectedBook?.highlights.first?.id, original.id)

        search.searchText = "Book title"
        XCTAssertTrue(search.results.isEmpty)
        capture.processBookInfo(payload: ["bookId": "a", "title": "Book title", "author": "Author"])
        try await expectUpdate {
            windows.allSatisfy { $0.results.first?.title == "Book title" && $0.results.first?.author == "Author" }
        }
        search.searchText = "Chapter"
        XCTAssertTrue(search.results.isEmpty)
        capture.processChapterInfos(payload: ["bookId": "a", "chapters": ["5": "Chapter"]])
        try await expectUpdate {
            windows.allSatisfy { $0.results.first?.highlights.first?.chapterTitle == "Chapter" }
        }

        browse.pendingDeletion = original.id
        capture.processDeleteHighlight(payload: ["bookmarkId": "h"])
        try await expectUpdate { windows.allSatisfy { $0.results.isEmpty } }
        XCTAssertNil(browse.pendingDeletion)
        XCTAssertNil(browse.selectedBookId)
        XCTAssertEqual(search.searchText, "Chapter")
    }

    func testOpenAndReopenPreferReaderOrLatestAndPreserveManualSelectionAcrossMerges() async throws {
        let store = NotesStore(inMemory: true)
        let capture = NotesCaptureService(store: store)
        let browse = NotesWindowModel(store: store)
        capture.processHighlight(payload: ["bookId": "a", "bookmarkId": "ha", "markText": "A"], rawMessage: [:])
        capture.processHighlight(payload: ["bookId": "b", "bookmarkId": "hb", "markText": "B"], rawMessage: [:])
        try await expectUpdate { browse.results.count == 2 }
        browse.open(bookId: nil)
        XCTAssertEqual(browse.selectedBookId, "b")
        browse.open(bookId: "a")
        XCTAssertEqual(browse.selectedBookId, "a")
        browse.selectBook("b")
        browse.open(bookId: "a")
        XCTAssertEqual(browse.selectedBookId, "a")

        browse.open(bookId: "c")
        XCTAssertEqual(browse.selectedBookId, "b")
        capture.processBookmarkList(payload: ["updated": [["bookId": "c", "bookmarkId": "hc", "markText": "C"]]])
        try await expectUpdate { browse.selectedBookId == "c" }
        browse.open(bookId: "d")
        browse.selectBook("a")
        capture.processThought(payload: ["bookId": "d", "content": "D"], rawMessage: [:])
        try await expectUpdate { browse.results.first?.id == "d" }
        XCTAssertEqual(browse.selectedBookId, "a")

        let highlight = try XCTUnwrap(browse.selectedBook?.highlights.first)
        let note = try XCTUnwrap(try store.viewContext.existingObject(with: highlight.id) as? Highlight)
        note.serverDeleted = true
        store.viewContext.processPendingChanges()
        try await expectUpdate { browse.selectedBookId == "d" }
        XCTAssertEqual(browse.results.count, 3)
        XCTAssertTrue(browse.booksForExport(bookId: "a").isEmpty)
    }

    func testSearchDeletionClearsOtherWindowsPendingConfirmationAndFallsBack() async throws {
        let store = NotesStore(inMemory: true)
        let capture = NotesCaptureService(store: store)
        let deletion = NotesDeleteService(store: store, webViewProvider: { nil })
        let browse = NotesWindowModel(store: store, deleteService: deletion)
        let search = NotesWindowModel(store: store, deleteService: deletion)
        search.searchText = "idea"
        capture.processHighlight(payload: ["bookId": "a", "markText": "A"], rawMessage: [:])
        capture.processThought(payload: ["bookId": "b", "content": "Idea"], rawMessage: [:])
        try await expectUpdate { browse.results.count == 2 && search.results.count == 1 }
        browse.selectBook("b")
        let target = try XCTUnwrap(search.results.first?.thoughts.first?.id)
        browse.pendingDeletion = target
        search.delete(target)
        try await expectUpdate {
            browse.selectedBookId == "a" && browse.pendingDeletion == nil && search.results.isEmpty
        }
        XCTAssertEqual(search.searchText, "idea")
        XCTAssertEqual(browse.selectedBook?.totalCount, 1)
    }

    func testBookFiltersMatchPassageThoughtAndResolvedChapterWithoutChangingExport() async throws {
        let store = NotesStore(inMemory: true)
        let capture = NotesCaptureService(store: store)
        let model = NotesWindowModel(store: store)
        let passage = String(repeating: "段落\n", count: 80) + "原文末尾"
        let thought = String(repeating: "思考 ", count: 100) + "Résumé"
        capture.processHighlight(payload: [
            "bookId": "a", "chapterUid": 2, "chapterTitle": " 第二章 ", "markText": "山间散步"
        ], rawMessage: [:])
        capture.processThought(payload: [
            "bookId": "a", "chapterUid": 2, "abstract": passage, "content": thought
        ], rawMessage: [:])
        capture.processThought(payload: ["bookId": "a", "content": "随想"], rawMessage: [:])
        capture.processHighlight(payload: ["bookId": "a", "markText": "没有章节"], rawMessage: [:])
        capture.processHighlight(payload: ["bookId": "b", "markText": "另一部书"], rawMessage: [:])
        try await expectUpdate { model.results.count == 2 }
        model.selectBook("a")
        let book = try XCTUnwrap(model.selectedBook)
        let chapters = book.chapters()
        XCTAssertEqual(chapters.map(\.title), ["第二章", "未知章节"])
        XCTAssertEqual(chapters.map(\.totalCount), [2, 2])
        XCTAssertEqual(book.chapters(filter: .thoughts, keyword: "第二章").first?.thoughts.count, 1)
        XCTAssertEqual(book.chapters(filter: .highlights, keyword: "散步").first?.highlights.first?.text, "山间散步")
        XCTAssertTrue(book.chapters(filter: .highlights, keyword: "原文末尾").isEmpty)
        let match = try XCTUnwrap(book.chapters(keyword: " 原文末尾\n").first?.thoughts.first)
        XCTAssertEqual(book.chapters(keyword: "resume").first?.thoughts.first?.id, match.id)
        XCTAssertEqual(match.copyText, "\(passage)\n\n\(thought)")
        XCTAssertEqual(book.chapters(filter: .thoughts, keyword: "随想").first?.thoughts.first?.copyText, "随想")
        XCTAssertEqual(model.selectedBookId, "a")
        XCTAssertEqual(model.booksForExport(bookId: "a").first?.visibleHighlights.count, 2)
        XCTAssertEqual(model.booksForExport(bookId: nil).count, 2)
    }
}
