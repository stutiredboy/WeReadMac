import Combine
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

    private func makeSearchStore() throws -> NotesStore {
        let store = NotesStore(inMemory: true)
        let context = store.viewContext
        let book = Book(context: context)
        book.bookId = "book"
        book.createdAt = Date()
        book.updatedAt = Date()
        for text in ["拼音输入", "拼写", "English"] {
            let note = Highlight(context: context)
            note.highlightId = text
            note.text = text
            note.createdAt = Date()
            note.capturedAt = Date()
            note.book = book
        }
        try context.save()
        return store
    }

    func testBookNotesValidatesStoredPathAndSnapshotsReaderURL() throws {
        let store = try makeSearchStore()
        let result = try XCTUnwrap(NotesSearchService(store: store).allNotes().first)
        XCTAssertNil(BookNotes(result).readerURL)
        result.book.readerPath = "/web/reader/abc123"
        let snapshot = BookNotes(result)
        result.book.readerPath = "//evil.com/web/reader/x"
        XCTAssertNil(BookNotes(result).readerURL)
        let url = try XCTUnwrap(snapshot.readerURL)
        XCTAssertEqual(url.absoluteString, "https://weread.qq.com/web/reader/abc123")
        XCTAssertEqual(evaluateNavigationPolicy(for: url), .allow)
    }

    func testVisitEnablesReaderLinkInBothOpenNotesWindows() async throws {
        let store = try makeSearchStore()
        let browse = NotesWindowModel(store: store)
        let search = NotesWindowModel(store: store, searchDebounce: .zero)
        browse.open(bookId: "book")
        search.searchText = "English"
        XCTAssertNil(browse.selectedBook?.readerURL)
        XCTAssertNil(search.results.first?.readerURL)

        let capture = NotesCaptureService(store: store)
        capture.processReadingBook(try XCTUnwrap(ReaderLocation(bookId: "book", path: "/web/reader/abcdef")))
        let target = URL(string: "https://weread.qq.com/web/reader/abcdef")
        try await expectUpdate { browse.selectedBook?.readerURL == target && search.results.first?.readerURL == target }
        XCTAssertEqual(search.searchText, "English")
        XCTAssertEqual(browse.selectedBookId, "book")
    }

    func testDefaultDebouncePublishesOnlyLastSearchInBurst() async throws {
        let model = NotesWindowModel(store: try makeSearchStore())
        model.refresh()
        var updates: [[String]] = []
        let observer = model.$results.dropFirst().sink { books in
            updates.append(books.flatMap(\.highlights).map(\.text))
        }
        defer { observer.cancel() }

        let start = ContinuousClock.now
        for input in ["p", "pi", "pin", "拼", "拼音"] {
            model.searchText = input
        }
        XCTAssertTrue(updates.isEmpty)
        XCTAssertEqual(model.results.first?.totalCount, 3)
        try await expectUpdate { !updates.isEmpty }
        XCTAssertGreaterThanOrEqual(start.duration(to: .now), .milliseconds(140))
        XCTAssertEqual(updates, [["拼音输入"]])
    }

    func testZeroDebounceRefreshesSynchronouslyAndSkipsRepeatedFieldValues() throws {
        let model = NotesWindowModel(store: try makeSearchStore(), searchDebounce: .zero)
        var counts: [Int] = []
        let observer = model.$results.dropFirst().sink { counts.append($0.first?.totalCount ?? 0) }
        defer { observer.cancel() }

        model.searchText = "拼"
        XCTAssertEqual(counts, [2])
        model.searchText = "拼"
        model.searchText = "English"
        XCTAssertEqual(counts, [2, 1])
        model.searchText = ""
        model.searchText = ""
        XCTAssertEqual(counts, [2, 1, 3])
    }

    func testClearingSearchRefreshesImmediatelyAndCancelsPendingInput() async throws {
        let model = NotesWindowModel(store: try makeSearchStore())
        model.searchText = "拼写"
        try await expectUpdate { model.results.first?.totalCount == 1 }
        var counts: [Int] = []
        let observer = model.$results.dropFirst().sink { counts.append($0.first?.totalCount ?? 0) }
        defer { observer.cancel() }

        model.searchText = "English"
        model.searchText = ""
        XCTAssertEqual(counts, [3])
        model.searchText = "拼"
        model.searchText = " 　\n"
        XCTAssertEqual(counts, [3, 3])
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(counts, [3, 3])
    }

    func testBothWindowsFollowCaptureStyleMetadataAndDeletion() async throws {
        let store = NotesStore(inMemory: true)
        let capture = NotesCaptureService(store: store)
        let browse = NotesWindowModel(store: store)
        let search = NotesWindowModel(store: store, searchDebounce: .zero)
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

    func testOpenWindowsFollowReviewListInsertEditAndRemoval() async throws {
        let store = NotesStore(inMemory: true)
        let capture = NotesCaptureService(store: store)
        let browse = NotesWindowModel(store: store)
        let search = NotesWindowModel(store: store, searchDebounce: .zero)
        browse.open(bookId: "b")
        search.searchText = "原文"
        capture.processReviewList(payload: ["reviews": [
            ["bookId": "b", "reviewId": "r", "content": "想法", "abstract": "原文"]
        ]])
        try await expectUpdate {
            browse.selectedBook?.thoughts.count == 1 && search.results.first?.thoughts.count == 1
        }
        let original = try XCTUnwrap(browse.selectedBook?.thoughts.first)
        capture.processReviewList(payload: ["reviews": [
            ["reviewId": "r", "content": "想法", "abstract": "新段落"]
        ]])
        try await expectUpdate {
            browse.selectedBook?.thoughts.first?.passageText == "新段落" && search.results.isEmpty
        }
        search.searchText = "新段落"
        XCTAssertEqual(search.results.first?.thoughts.first?.id, original.id)
        capture.processReviewList(payload: ["removed": [["reviewId": "r"]]])
        try await expectUpdate { browse.results.isEmpty && search.results.isEmpty }
        XCTAssertTrue(browse.booksForExport(bookId: "b").isEmpty)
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

    func testBookColorFilterCoverURLAndBookQuery() async throws {
        let store = NotesStore(inMemory: true)
        let capture = NotesCaptureService(store: store)
        let model = NotesWindowModel(store: store)

        // Book "a": mixed colored/uncolored highlights, thoughts, valid https coverURL
        capture.processThought(payload: [
            "bookId": "a", "chapterUid": 10, "chapterTitle": "第一章", "content": "想法内容"
        ], rawMessage: [:])
        capture.processHighlight(payload: [
            "bookId": "a", "bookmarkId": "h1", "chapterUid": 10, "markText": "红色重点", "colorStyle": 1
        ], rawMessage: [:])
        capture.processHighlight(payload: [
            "bookId": "a", "bookmarkId": "h2", "chapterUid": 10, "markText": "红色另一条", "colorStyle": 1
        ], rawMessage: [:])
        capture.processHighlight(payload: [
            "bookId": "a", "bookmarkId": "h3", "chapterUid": 10, "markText": "黄色标注", "colorStyle": 5
        ], rawMessage: [:])
        capture.processHighlight(payload: [
            "bookId": "a", "bookmarkId": "h4", "chapterUid": 10, "markText": "无颜色历史划线"
        ], rawMessage: [:])
        capture.processHighlight(payload: [
            "bookId": "a", "bookmarkId": "h5", "chapterUid": 10, "markText": "未知颜色", "colorStyle": 99
        ], rawMessage: [:])
        capture.processBookInfo(payload: [
            "bookId": "a", "title": "Swift 设计指南", "author": "Zhang San",
            "cover": "https://cdn.weread.qq.com/cover/a.jpg"
        ])

        // Book "b": no colored highlights, malformed URL
        capture.processHighlight(payload: [
            "bookId": "b", "bookmarkId": "hb", "markText": "普通划线"
        ], rawMessage: [:])
        capture.processBookInfo(payload: [
            "bookId": "b", "title": "空白封面", "author": "李四", "cover": "not a valid url"
        ])

        // Book "c": blank coverURL
        capture.processHighlight(payload: [
            "bookId": "c", "bookmarkId": "hc", "markText": "普通划线"
        ], rawMessage: [:])
        capture.processBookInfo(payload: [
            "bookId": "c", "title": "无封面", "author": "王五", "cover": "   "
        ])

        // Book "d": file:// coverURL (should be rejected)
        capture.processHighlight(payload: [
            "bookId": "d", "bookmarkId": "hd", "markText": "普通划线"
        ], rawMessage: [:])
        capture.processBookInfo(payload: [
            "bookId": "d", "title": "本地路径封面", "author": "赵六", "cover": "file:///tmp/cover.png"
        ])

        try await expectUpdate {
            model.results.count == 4
                && model.results.first { $0.id == "a" }?.title == "Swift 设计指南"
                && model.results.first { $0.id == "d" }?.title == "本地路径封面"
        }
        let bookA = try XCTUnwrap(model.results.first { $0.id == "a" })
        let bookB = try XCTUnwrap(model.results.first { $0.id == "b" })
        let bookC = try XCTUnwrap(model.results.first { $0.id == "c" })
        let bookD = try XCTUnwrap(model.results.first { $0.id == "d" })

        // availableColorStyles: sorted unique known styles only
        XCTAssertEqual(bookA.availableColorStyles, [1, 5])
        XCTAssertTrue(bookB.availableColorStyles.isEmpty)

        // colorStyle: nil returns all highlights and thoughts
        let allChapters = bookA.chapters(filter: .all, colorStyle: nil)
        XCTAssertEqual(allChapters.count, 1)
        XCTAssertEqual(allChapters.first?.highlights.count, 5)
        XCTAssertEqual(allChapters.first?.thoughts.count, 1)

        // colorStyle: 1 with .all and .highlights returns only red highlights and hides thoughts
        let redAll = bookA.chapters(filter: .all, colorStyle: 1)
        XCTAssertEqual(redAll.first?.highlights.map(\.text), ["红色重点", "红色另一条"])
        XCTAssertEqual(redAll.first?.thoughts.count, 0)

        let redHighlights = bookA.chapters(filter: .highlights, colorStyle: 1)
        XCTAssertEqual(redHighlights.first?.highlights.map(\.text), ["红色重点", "红色另一条"])
        XCTAssertEqual(redHighlights.first?.thoughts.count, 0)

        // colorStyle: 1 with .thoughts returns empty
        XCTAssertTrue(bookA.chapters(filter: .thoughts, colorStyle: 1).isEmpty)

        // colorStyle: 1 + keyword matches text and resolved chapter title (even though title came from hidden thought)
        let redKeywordText = bookA.chapters(filter: .all, colorStyle: 1, keyword: "重点")
        XCTAssertEqual(redKeywordText.first?.highlights.map(\.text), ["红色重点"])
        let redKeywordChapter = bookA.chapters(filter: .all, colorStyle: 1, keyword: "第一章")
        XCTAssertEqual(redKeywordChapter.first?.title, "第一章")
        XCTAssertEqual(redKeywordChapter.first?.highlights.map(\.text), ["红色重点", "红色另一条"])
        XCTAssertEqual(redKeywordChapter.first?.thoughts.count, 0)

        // Unused color returns empty
        XCTAssertTrue(bookA.chapters(filter: .all, colorStyle: 4).isEmpty)

        // coverURL parsing
        XCTAssertEqual(bookA.coverURL, URL(string: "https://cdn.weread.qq.com/cover/a.jpg"))
        XCTAssertNil(bookB.coverURL)
        XCTAssertNil(bookC.coverURL)
        XCTAssertNil(bookD.coverURL)

        // matchesBookQuery
        XCTAssertTrue(bookA.matchesBookQuery(""))
        XCTAssertTrue(bookA.matchesBookQuery("  \n"))
        XCTAssertTrue(bookA.matchesBookQuery("swift"))
        XCTAssertTrue(bookA.matchesBookQuery("zhang san"))
        XCTAssertFalse(bookA.matchesBookQuery("不存在的书"))
    }
}
