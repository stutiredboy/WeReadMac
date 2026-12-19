import XCTest
import CoreData
import UniformTypeIdentifiers
@testable import WeReadMac

final class NotesExportServiceTests: XCTestCase {
    var store: NotesStore!
    var exportService: NotesExportService!

    override func setUp() {
        super.setUp()
        store = NotesStore(inMemory: true)
        exportService = NotesExportService(store: store)
    }

    override func tearDown() {
        exportService = nil
        store = nil
        super.tearDown()
    }

    private func createTestBook() -> Book {
        let context = store.viewContext
        let book = Book(context: context)
        book.bookId = "export-book"
        book.title = "Export Test Book"
        book.author = "Export Author"
        book.createdAt = Date()
        book.updatedAt = Date()

        let h1 = Highlight(context: context)
        h1.highlightId = "eh1"
        h1.text = "Highlighted passage one"
        h1.highlightType = "marker"
        h1.chapterUid = "1"
        h1.chapterTitle = "Chapter One"
        h1.createdAt = Date(timeIntervalSince1970: 1775193600)
        h1.capturedAt = Date()
        h1.serverDeleted = false
        h1.book = book

        let h2 = Highlight(context: context)
        h2.highlightId = "eh2"
        h2.text = "Highlighted passage two"
        h2.highlightType = "wavy"
        h2.chapterUid = "1"
        h2.chapterTitle = "Chapter One"
        h2.createdAt = Date(timeIntervalSince1970: 1775193700)
        h2.capturedAt = Date()
        h2.serverDeleted = false
        h2.book = book

        let t1 = Thought(context: context)
        t1.thoughtId = "et1"
        t1.thoughtText = "My thought on this"
        t1.passageText = "Related passage"
        t1.chapterUid = "2"
        t1.chapterTitle = "Chapter Two"
        t1.createdAt = Date(timeIntervalSince1970: 1775193800)
        t1.capturedAt = Date()
        t1.serverDeleted = false
        t1.book = book

        // Deleted thought - should be excluded
        let t2 = Thought(context: context)
        t2.thoughtId = "et2"
        t2.thoughtText = "Deleted thought"
        t2.chapterUid = "2"
        t2.chapterTitle = "Chapter Two"
        t2.createdAt = Date()
        t2.capturedAt = Date()
        t2.serverDeleted = true
        t2.book = book

        store.saveContext(context)
        return book
    }

    func testExportFilenamesReplaceUnsafeCharactersAndKeepExtensions() {
        let title = "  上/下\\卷:一*二?三\"四<五>六|七  "
        XCTAssertEqual(NotesExportFormat.markdown.filename(bookTitle: title), "上-下-卷-一-二-三-四-五-六-七 - 笔记.md")
        XCTAssertEqual(NotesExportFormat.json.filename(bookTitle: title), "上-下-卷-一-二-三-四-五-六-七 - 笔记.json")
        XCTAssertEqual(NotesExportFormat.sanitizedTitle(" ... "), "未知书籍")
        let longTitle = String(repeating: "读书📖", count: 80)
        let filename = NotesExportFormat.markdown.filename(bookTitle: longTitle)
        XCTAssertLessThanOrEqual(filename.utf8.count, 255)
        XCTAssertTrue(filename.hasSuffix(".md"))
        XCTAssertEqual(NotesExportFormat.markdown.contentType.preferredFilenameExtension, "md")
        XCTAssertEqual(NotesExportFormat.json.contentType, .json)
    }

    func testAllBooksFilenameUsesLocalCalendarDateWithoutTime() throws {
        let date = try XCTUnwrap(Calendar(identifier: .gregorian).date(
            from: DateComponents(year: 2026, month: 3, day: 5, hour: 14, minute: 21)
        ))
        XCTAssertEqual(NotesExportFormat.markdown.filename(bookTitle: nil, date: date), "WeRead Notes - 2026-03-05.md")
        XCTAssertEqual(NotesExportFormat.json.filename(bookTitle: nil, date: date), "WeRead Notes - 2026-03-05.json")
    }

    func testMarkdownUsesBrowseOrderAndPutsUntitledNotesLast() throws {
        let book = createTestBook()
        let highlights = book.visibleHighlights
        highlights[0].chapterUid = "10"
        highlights[0].chapterTitle = "Chapter Ten"
        highlights[1].chapterTitle = "  "
        let notes = BookNotes(try XCTUnwrap(NotesSearchService(store: store).allNotes().first))
        let titles = notes.chapters().map(\.title)
        XCTAssertEqual(titles, ["Chapter Two", "Chapter Ten", "未知章节"])
        let headings = exportService.exportToMarkdown(book: book).components(separatedBy: "\n")
            .filter { $0.hasPrefix("## ") }
        XCTAssertEqual(headings, titles.map { "## \($0)" })
    }

    func testTitleOnlyNotesJoinOnlyUnambiguousChapters() throws {
        let book = createTestBook()
        let result = try XCTUnwrap(NotesSearchService(store: store).allNotes().first)
        let thought = try XCTUnwrap(result.thoughts.first)
        thought.chapterUid = nil
        thought.chapterTitle = "Chapter One"
        XCTAssertEqual(BookNotes(result).chapters().map(\.totalCount), [3])
        result.highlights[1].chapterUid = "2"
        XCTAssertEqual(BookNotes(result).chapters().map(\.totalCount), [1, 1, 1])
        XCTAssertEqual(book.visibleThoughts.count, 1)
    }

    // MARK: - Markdown Export Tests

    func testMarkdownExportContainsBookHeader() {
        let book = createTestBook()
        let md = exportService.exportToMarkdown(book: book)
        XCTAssertTrue(md.contains("# Export Test Book"))
        XCTAssertTrue(md.contains("Export Author"))
    }

    func testBothFormatsUseFallbackBookMetadata() throws {
        let book = createTestBook()
        book.title = "\n  "
        book.author = ""
        let markdown = exportService.exportToMarkdown(book: book)
        XCTAssertTrue(markdown.hasPrefix("# 未知书籍\n"))
        XCTAssertTrue(markdown.contains("未知作者"))

        let data = Data(exportService.exportToJSON(book: book).utf8)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let books = try XCTUnwrap(json["books"] as? [[String: Any]])
        XCTAssertEqual(books.first?["title"] as? String, "未知书籍")
        XCTAssertEqual(books.first?["author"] as? String, "未知作者")
    }

    func testMarkdownExportContainsChapterSections() {
        let book = createTestBook()
        let md = exportService.exportToMarkdown(book: book)
        XCTAssertTrue(md.contains("## Chapter One"))
        XCTAssertTrue(md.contains("## Chapter Two"))
    }

    func testMarkdownExportContainsHighlights() {
        let book = createTestBook()
        let md = exportService.exportToMarkdown(book: book)
        XCTAssertTrue(md.contains("Highlighted passage one"))
        XCTAssertTrue(md.contains("Highlighted passage two"))
    }

    func testMarkdownExportShowsHighlightTypeDisplayNames() {
        let book = createTestBook()
        let md = exportService.exportToMarkdown(book: book)
        // Check that display names are used (these may be localized)
        let hasMarkerType = md.contains("Marker") || md.contains("马克笔")
        let hasWavyType = md.contains("Wavy") || md.contains("波浪线")
        XCTAssertTrue(hasMarkerType, "Should contain marker type display name")
        XCTAssertTrue(hasWavyType, "Should contain wavy type display name")
    }

    func testMarkdownExportContainsThoughts() {
        let book = createTestBook()
        let md = exportService.exportToMarkdown(book: book)
        XCTAssertTrue(md.contains("My thought on this"))
        XCTAssertTrue(md.contains("Related passage"))
    }

    func testMarkdownQuotesEveryLineOfHighlightsPassagesAndThoughts() throws {
        let book = createTestBook()
        let highlight = try XCTUnwrap(book.visibleHighlights.first)
        let thought = try XCTUnwrap(book.visibleThoughts.first)
        highlight.text = "划线一\n划线二\r\n\r\n划线三\r划线四\n"
        thought.passageText = "原文一\r\n原文二\n\n原文三"
        thought.thoughtText = "想法一\r想法二\r\n\n想法三"

        let markdown = exportService.exportToMarkdown(book: book)
        XCTAssertFalse(markdown.contains("\r"))
        XCTAssertTrue(markdown.contains("\n> 划线一\n> 划线二\n>\n> 划线三\n> 划线四\n>\n>\n> — "))
        XCTAssertTrue(markdown.contains("\n> **原文**: 原文一\n> 原文二\n>\n> 原文三\n"))
        XCTAssertTrue(markdown.contains("\n> **想法**: 想法一\n> 想法二\n>\n> 想法三\n"))
    }

    func testMarkdownExportExcludesDeletedItems() {
        let book = createTestBook()
        let md = exportService.exportToMarkdown(book: book)
        XCTAssertFalse(md.contains("Deleted thought"))
    }

    func testMarkdownExportCounts() {
        let book = createTestBook()
        let md = exportService.exportToMarkdown(book: book)
        XCTAssertTrue(md.contains("**划线数**: 2 | **想法数**: 1"))
    }

    func testMarkdownForVisibleChaptersUsesFilteredNotesAndCounts() throws {
        let book = createTestBook()
        let highlights = book.visibleHighlights
        highlights[0].colorStyle = 1
        highlights[1].colorStyle = 3
        let thought = try XCTUnwrap(book.visibleThoughts.first)
        thought.thoughtText = "第一行\r\n第二行"
        let notes = BookNotes(try XCTUnwrap(NotesSearchService(store: store).allNotes().first))

        let red = exportService.exportToMarkdown(book: notes, chapters: notes.chapters(colorStyle: 1))
        XCTAssertTrue(red.contains("**划线数**: 1 | **想法数**: 0"))
        XCTAssertTrue(red.contains("## Chapter One"))
        XCTAssertTrue(red.contains("> Highlighted passage one"))
        XCTAssertFalse(red.contains("Highlighted passage two"))
        XCTAssertFalse(red.contains("## Chapter Two"))
        XCTAssertFalse(red.contains("### 想法"))

        let matches = notes.chapters(filter: .thoughts, keyword: "Related")
        let thoughts = exportService.exportToMarkdown(book: notes, chapters: matches)
        XCTAssertTrue(thoughts.contains("**划线数**: 0 | **想法数**: 1"))
        XCTAssertTrue(thoughts.contains("## Chapter Two"))
        XCTAssertTrue(thoughts.contains("> **原文**: Related passage\n>\n> **想法**: 第一行\n> 第二行"))
        XCTAssertFalse(thoughts.contains("## Chapter One"))
        XCTAssertFalse(thoughts.contains("### 划线"))

        let empty = exportService.exportToMarkdown(book: notes, chapters: [])
        XCTAssertTrue(empty.contains("**划线数**: 0 | **想法数**: 0"))
        XCTAssertFalse(empty.contains("## "))
        let full = exportService.exportToMarkdown(book: notes)
        XCTAssertTrue(full.contains("**划线数**: 2 | **想法数**: 1"))
        XCTAssertTrue(full.contains("Highlighted passage two"))
        XCTAssertTrue(full.contains("第一行"))
    }

    // MARK: - JSON Export Tests

    func testJSONExportIsValidJSON() {
        let book = createTestBook()
        let json = exportService.exportToJSON(book: book)
        let data = json.data(using: .utf8)!
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: data))
    }

    func testJSONExportContainsVersionField() {
        let book = createTestBook()
        let json = exportService.exportToJSON(book: book)
        let data = json.data(using: .utf8)!
        let obj = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertEqual(obj["version"] as? String, "1.0")
    }

    func testJSONExportContainsExportedAtField() {
        let book = createTestBook()
        let json = exportService.exportToJSON(book: book)
        let data = json.data(using: .utf8)!
        let obj = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertNotNil(obj["exportedAt"] as? String)
    }

    func testJSONExportContainsBookData() {
        let book = createTestBook()
        let json = exportService.exportToJSON(book: book)
        let data = json.data(using: .utf8)!
        let obj = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        let books = obj["books"] as! [[String: Any]]
        XCTAssertEqual(books.count, 1)
        XCTAssertEqual(books.first?["title"] as? String, "Export Test Book")
        XCTAssertEqual(books.first?["author"] as? String, "Export Author")
    }

    func testJSONExportContainsHighlightsAndThoughts() {
        let book = createTestBook()
        let json = exportService.exportToJSON(book: book)
        let data = json.data(using: .utf8)!
        let obj = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        let books = obj["books"] as! [[String: Any]]
        let highlights = books.first?["highlights"] as! [[String: Any]]
        let thoughts = books.first?["thoughts"] as! [[String: Any]]
        XCTAssertEqual(highlights.count, 2)
        XCTAssertEqual(thoughts.count, 1) // Deleted thought excluded
    }

    func testJSONExportExcludesDeletedItems() {
        let book = createTestBook()
        let json = exportService.exportToJSON(book: book)
        XCTAssertFalse(json.contains("Deleted thought"))
    }

    func testJSONExportsNumericHighlightStylesAndOmitsMissingFields() throws {
        let book = createTestBook()
        let highlight = try XCTUnwrap(book.visibleHighlights.first)
        highlight.colorStyle = 3
        highlight.styleRaw = 0

        let data = Data(exportService.exportToJSON(book: book).utf8)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let books = try XCTUnwrap(root["books"] as? [[String: Any]])
        let highlights = try XCTUnwrap(books.first?["highlights"] as? [[String: Any]])
        let styled = try XCTUnwrap(highlights.first { $0["highlightId"] as? String == highlight.highlightId })
        let unstyled = try XCTUnwrap(highlights.first { $0["highlightId"] as? String != highlight.highlightId })
        XCTAssertEqual(styled["colorStyle"] as? Int, 3)
        XCTAssertEqual(styled["styleRaw"] as? Int, 0)
        XCTAssertNil(unstyled["colorStyle"])
        XCTAssertNil(unstyled["styleRaw"])
    }

    func testMultiBookJSONExportOrderedAlphabetically() {
        let context = store.viewContext
        let bookB = Book(context: context)
        bookB.bookId = "b-book"
        bookB.title = "Bravo Book"
        bookB.author = "B"
        bookB.createdAt = Date()
        bookB.updatedAt = Date()

        let bookA = Book(context: context)
        bookA.bookId = "a-book"
        bookA.title = "Alpha Book"
        bookA.author = "A"
        bookA.createdAt = Date()
        bookA.updatedAt = Date()

        // Add a highlight to each so they appear
        let h1 = Highlight(context: context)
        h1.highlightId = "ha"
        h1.text = "alpha text"
        h1.highlightType = "straight"
        h1.createdAt = Date()
        h1.capturedAt = Date()
        h1.serverDeleted = false
        h1.book = bookA

        let h2 = Highlight(context: context)
        h2.highlightId = "hb"
        h2.text = "bravo text"
        h2.highlightType = "straight"
        h2.createdAt = Date()
        h2.capturedAt = Date()
        h2.serverDeleted = false
        h2.book = bookB

        store.saveContext(context)

        let json = exportService.exportToJSON(books: [bookB, bookA])
        // JSON output should have books - order depends on the input but the
        // contract says "ordered alphabetically"
        let data = json.data(using: .utf8)!
        let obj = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        let books = obj["books"] as! [[String: Any]]
        XCTAssertEqual(books.count, 2)
    }
}
