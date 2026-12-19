import XCTest
import CoreData
import WebKit
@testable import WeReadMac

final class NotesDeleteServiceTests: XCTestCase {
    private var store: NotesStore!
    private var service: NotesDeleteService!
    private var book: Book!

    override func setUpWithError() throws {
        try super.setUpWithError()
        store = NotesStore(inMemory: true)
        // The test host may have a live, signed-in WebView. Never use it here.
        service = NotesDeleteService(store: store, webViewProvider: { nil })
        book = try insert(Book.self)
        book.bookId = "26707036"
        book.title = "Test Book"
        book.author = "Author"
        book.createdAt = Date()
        book.updatedAt = Date()
    }

    override func tearDown() {
        book = nil
        service = nil
        store = nil
        super.tearDown()
    }

    // Resolve entities in the test store even when the app host has loaded its own model.
    private func insert<T: NSManagedObject>(_ type: T.Type) throws -> T {
        let object = NSEntityDescription.insertNewObject(forEntityName: String(describing: type), into: store.viewContext)
        return try XCTUnwrap(object as? T)
    }

    private func createHighlight(id: String) throws -> Highlight {
        let highlight = try insert(Highlight.self)
        highlight.highlightId = id
        highlight.text = "Highlighted text"
        highlight.highlightType = "straight"
        highlight.createdAt = Date()
        highlight.capturedAt = Date()
        highlight.book = book
        try store.viewContext.save()
        return highlight
    }

    private func createThought(reviewId: String?) throws -> Thought {
        let thought = try insert(Thought.self)
        thought.thoughtId = UUID().uuidString
        thought.reviewId = reviewId
        thought.thoughtText = "A thought"
        thought.createdAt = Date()
        thought.capturedAt = Date()
        thought.book = book
        try store.viewContext.save()
        return thought
    }

    private func deleteAndWait(_ start: (@escaping (NotesDeleteResult) -> Void) -> Void) throws -> NotesDeleteResult {
        let done = expectation(description: "Deletion completed")
        var result: NotesDeleteResult?
        start {
            XCTAssertTrue(Thread.isMainThread)
            result = $0
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        return try XCTUnwrap(result)
    }

    private func assertLocalOnly(_ result: NotesDeleteResult, reasonContains text: String = "",
                                 file: StaticString = #filePath, line: UInt = #line) {
        guard case let .deletedLocallyOnly(reason) = result else {
            return XCTFail("Expected local deletion only, got \(result)", file: file, line: line)
        }
        XCTAssertFalse(reason.isEmpty, file: file, line: line)
        if !text.isEmpty {
            XCTAssertTrue(reason.contains(text), reason, file: file, line: line)
        }
    }

    func testCanDeleteHighlightOnServer() {
        for id in ["CB_book", "CB_book_5_100-200", "26707036_14_100-200", "book1_5_0-100",
                   "CB_O'Reilly\\book_5_0-100", "book'\\id_14_100-200"] {
            XCTAssertTrue(NotesDeleteService.canDeleteHighlightOnServer(highlightId: id), id)
        }
        for id in ["", UUID().uuidString, "555", "CB_", "book_14", "book__0-10", "book_14_", "'\\"] {
            XCTAssertFalse(NotesDeleteService.canDeleteHighlightOnServer(highlightId: id), id)
        }
    }

    func testDeleteHighlightNoWebView() throws {
        let highlight = try createHighlight(id: "26707036_14_100-200")
        let merged = expectation(forNotification: NSManagedObjectContext.didMergeChangesObjectIDsNotification,
                                 object: store.viewContext) { change in
            change.userInfo?[NSDeletedObjectIDsKey] != nil
        }
        let result = try deleteAndWait { service.deleteHighlight(highlight, completion: $0) }
        assertLocalOnly(result, reasonContains: "主窗口")
        wait(for: [merged], timeout: 2)
        XCTAssertEqual(try store.viewContext.count(for: Highlight.fetchRequest()), 0)
        XCTAssertTrue(NotesSearchService(store: store).allNotes().isEmpty)
    }

    func testDeleteThoughtNoWebView() throws {
        let thought = try createThought(reviewId: "rev-123")
        let result = try deleteAndWait { service.deleteThought(thought, completion: $0) }
        assertLocalOnly(result, reasonContains: "主窗口")
        XCTAssertEqual(try store.viewContext.count(for: Thought.fetchRequest()), 0)
    }

    func testMissingLocalRecordDoesNotTriggerRemoteDeletion() throws {
        service = NotesDeleteService(store: store) {
            XCTFail("A failed local delete must not send a request")
            return nil
        }
        let highlight = try createHighlight(id: "26707036_14_100-200")
        let id = highlight.objectID
        let other = store.newBackgroundContext()
        try other.performAndWait {
            other.delete(try other.existingObject(with: id))
            try other.save()
        }
        let result = try deleteAndWait { service.deleteHighlight(highlight, completion: $0) }
        XCTAssertEqual(result, .failedLocally)
    }

    func testLocalIDsSkipServerAndDeletedHighlightLeavesSearchResults() throws {
        service = NotesDeleteService(store: store) {
            XCTFail("Local notes should not require a WebView")
            return nil
        }
        let highlight = try createHighlight(id: UUID().uuidString)
        let search = NotesSearchService(store: store)
        XCTAssertFalse(search.search(keyword: "Highlighted").isEmpty)
        assertLocalOnly(try deleteAndWait { service.deleteHighlight(highlight, completion: $0) })
        XCTAssertTrue(search.search(keyword: "Highlighted").isEmpty)

        for reviewId in [nil, ""] {
            let thought = try createThought(reviewId: reviewId)
            assertLocalOnly(try deleteAndWait { service.deleteThought(thought, completion: $0) })
        }
        XCTAssertEqual(try store.viewContext.count(for: Thought.fetchRequest()), 0)
    }

    @MainActor
    func testServerDeleteUsesStructuredArgumentsForBothEndpoints() throws {
        let webView = RecordingWebView()
        service = NotesDeleteService(store: store) { webView }
        let bookmarkId = "CB_O'Reilly\\book_14_100-200"
        let reviewId = "16108167_O'Reilly\\review"
        let highlight = try createHighlight(id: bookmarkId)
        let thought = try createThought(reviewId: reviewId)

        XCTAssertEqual(try deleteAndWait { service.deleteHighlight(highlight, completion: $0) }, .deletedBoth)
        XCTAssertEqual(try deleteAndWait { service.deleteThought(thought, completion: $0) }, .deletedBoth)

        XCTAssertEqual(webView.calls.count, 2)
        let first = try XCTUnwrap(webView.calls.first)
        let last = try XCTUnwrap(webView.calls.last)
        XCTAssertEqual(first.script, last.script)
        XCTAssertFalse(first.script.contains(bookmarkId))
        XCTAssertFalse(last.script.contains(reviewId))
        XCTAssertEqual(first.arguments["path"] as? String, "/web/book/removeBookmark")
        XCTAssertEqual(first.arguments["payload"] as? [String: String], ["bookmarkId": bookmarkId])
        XCTAssertEqual(last.arguments["path"] as? String, "/web/review/delete")
        XCTAssertEqual(last.arguments["payload"] as? [String: String], ["reviewId": reviewId])
        XCTAssertEqual(try store.viewContext.count(for: Highlight.fetchRequest()), 0)
        XCTAssertEqual(try store.viewContext.count(for: Thought.fetchRequest()), 0)
    }

    @MainActor
    func testWrongPageAndNetworkFailureDoNotUndoLocalDeletion() throws {
        let webView = RecordingWebView()
        service = NotesDeleteService(store: store) { webView }
        webView.url = URL(string: "https://open.weixin.qq.com/")
        let highlight = try createHighlight(id: "CB_book_5_0-100")
        assertLocalOnly(try deleteAndWait { service.deleteHighlight(highlight, completion: $0) })
        XCTAssertTrue(webView.calls.isEmpty)

        webView.url = URL(string: "https://weread.qq.com/")
        webView.error = URLError(.notConnectedToInternet)
        let thought = try createThought(reviewId: "rev-123")
        assertLocalOnly(try deleteAndWait { service.deleteThought(thought, completion: $0) }, reasonContains: "网络")
        XCTAssertEqual(webView.calls.count, 1)
        XCTAssertEqual(try store.viewContext.count(for: Highlight.fetchRequest()), 0)
        XCTAssertEqual(try store.viewContext.count(for: Thought.fetchRequest()), 0)
    }

    func testServerResultRequiresSuccessfulHTTPAndBusinessCodes() {
        func result(_ status: Int, _ body: String) -> NotesDeleteResult {
            NotesDeleteService.serverResult(["status": status, "body": body])
        }
        XCTAssertEqual(result(200, "{}"), .deletedBoth)
        XCTAssertEqual(result(200, #"{"errcode":0.0}"#), .deletedBoth)
        XCTAssertEqual(result(299, #"{"errcode":0,"errCode":"0"}"#), .deletedBoth)
        XCTAssertEqual(result(204, ""), .deletedBoth)
        for status in [199, 300, 401, 403, 500] {
            assertLocalOnly(result(status, #"{"errcode":0}"#), reasonContains: String(status))
        }
        assertLocalOnly(result(200, #"{"errcode":-2012}"#), reasonContains: "-2012")
        assertLocalOnly(result(200, #"{"errcode":0,"errCode":"42"}"#), reasonContains: "42")
        assertLocalOnly(result(200, #"{"errCode":"invalid"}"#))
        assertLocalOnly(result(200, "<html>Login</html>"))
        assertLocalOnly(NotesDeleteService.serverResult(nil))
    }

    @MainActor
    func testWebKitAwaitsPageFetchForOfficialHighlightAndThought() throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        let page = TestPage()
        webView.navigationDelegate = page
        // Local HTML only. Block network access even if the page's fetch stub is bypassed.
        webView.loadHTMLString("""
            <meta http-equiv="Content-Security-Policy" content="connect-src 'none'">
            <script>
            window.fetch = async (path, options) => {
                await new Promise(resolve => setTimeout(resolve, 10));
                const data = JSON.parse(options.body);
                if (options.method !== 'POST' || options.credentials !== 'include') throw Error();
                if (path === '/web/book/removeBookmark' && data.bookmarkId === '26707036_14_100-200')
                    return new Response('{"errcode":0}', {status: 200});
                if (path === '/web/review/delete' && typeof data.reviewId === 'string')
                    return new Response('{"errCode":-42}', {status: 200});
                throw Error();
            };
            </script>
            """, baseURL: URL(string: "https://weread.qq.com/"))
        wait(for: [page.loaded], timeout: 5)
        service = NotesDeleteService(store: store) { webView }

        let highlight = try createHighlight(id: "26707036_14_100-200")
        XCTAssertEqual(try deleteAndWait { service.deleteHighlight(highlight, completion: $0) }, .deletedBoth)
        let thought = try createThought(reviewId: "16108167_O'Reilly\\review")
        let result = try deleteAndWait { service.deleteThought(thought, completion: $0) }
        assertLocalOnly(result, reasonContains: "-42")
    }
}

private final class RecordingWebView: NotesDeleteWebView {
    var url = URL(string: "https://weread.qq.com/web/reader/")
    var calls: [(script: String, arguments: [String: Any])] = []
    var error: Error?

    func callAsyncJavaScript(_ functionBody: String, arguments: [String: Any],
                             in frame: WKFrameInfo?, contentWorld: WKContentWorld) async throws -> Any? {
        XCTAssertNil(frame)
        XCTAssertTrue(contentWorld === WKContentWorld.page)
        calls.append((functionBody, arguments))
        if let error { throw error }
        return ["status": 200, "body": "{}"]
    }
}

private final class TestPage: NSObject, WKNavigationDelegate {
    let loaded = XCTestExpectation(description: "Local WebKit page loaded")

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded.fulfill()
    }
}
