import CoreData
import WebKit
import XCTest
@testable import WeReadMac

final class WebViewTests: XCTestCase {
    func testEscapeHTMLPreservesTextAndEscapesAllFiveSpecialCharacters() {
        XCTAssertEqual(escapeHTML(#"<script>alert("中文" & 'test')</script>"#),
                       "&lt;script&gt;alert(&quot;中文&quot; &amp; &#39;test&#39;)&lt;/script&gt;")
        XCTAssertEqual(escapeHTML("网络错误 &amp;"), "网络错误 &amp;amp;")
        XCTAssertEqual(escapeHTML(""), "")
    }

    func testRetryFallsBackToHomeForMissingOrUnsafeURL() {
        for url in [nil, "javascript:alert(1)", "data:text/html,test", "about:blank", "https://example.com/"] {
            var info: [String: Any] = [:]
            if let url { info[NSURLErrorFailingURLErrorKey] = URL(string: url) }
            let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet, userInfo: info)
            XCTAssertTrue(networkErrorHTML(for: error).contains(#"href="https://weread.qq.com""#))
        }
    }

    @MainActor
    func testCancelledAndPolicyInterruptedNavigationsLeaveThePageIntact() {
        let coordinator = WebView.Coordinator()
        let webView = RecordingWebView()
        for error in [
            NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled),
            NSError(domain: "WebKitErrorDomain", code: 102)
        ] {
            coordinator.webView(webView, didFailProvisionalNavigation: nil, withError: error)
            XCTAssertTrue(webView.commands.isEmpty, "\(error.domain) \(error.code)")
        }
    }

    func testNavigationErrorCodesAreSpecificToTheirDomains() {
        XCTAssertFalse(shouldIgnoreNavigationError(NSError(domain: NSURLErrorDomain, code: 102)))
        XCTAssertFalse(shouldIgnoreNavigationError(NSError(domain: "WebKitErrorDomain", code: NSURLErrorCancelled)))
    }

    @MainActor
    func testReloadRetriesFailedURLUntilAnHTTPPageCommits() throws {
        let webView = RecordingWebView()
        let window = TestWindow(webView)
        window.key = true
        let coordinator = WebView.Coordinator()
        coordinator.attach(to: webView)
        defer {
            WebView.dismantleNSView(webView, coordinator: coordinator)
            window.close()
        }

        let failedURL = try XCTUnwrap(URL(string: "https://weread.qq.com/web/reader/abc?a=1&b=2#chapter"))
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet,
                            userInfo: [NSURLErrorFailingURLErrorKey: failedURL])
        coordinator.webView(webView, didFailProvisionalNavigation: nil, withError: error)
        coordinator.webView(webView, didCommit: nil)
        XCTAssertEqual(webView.url?.absoluteString, "about:blank")
        NotificationCenter.default.post(name: .webViewReload, object: nil)
        XCTAssertEqual(webView.commands, ["html", "load"])
        XCTAssertEqual(webView.lastRequest?.url, failedURL)

        webView.currentURL = nil
        NotificationCenter.default.post(name: .webViewReload, object: nil)
        XCTAssertEqual(webView.commands, ["html", "load", "load"])

        webView.currentURL = weReadHomeURL
        NotificationCenter.default.post(name: .webViewReload, object: nil)
        coordinator.webView(webView, didCommit: nil)
        webView.currentURL = nil
        NotificationCenter.default.post(name: .webViewReload, object: nil)
        XCTAssertEqual(webView.commands, ["html", "load", "load", "reload", "reload"])
    }

    @MainActor
    func testWindowTitleTracksBookAndClearsOnNavigation() throws {
        let reader = ReaderState()
        let first = try XCTUnwrap(URL(string: "https://weread.qq.com/web/reader/one"))
        let second = try XCTUnwrap(URL(string: "https://weread.qq.com/web/reader/two"))
        XCTAssertEqual(reader.windowTitle, "WeReadMac")
        reader.update(from: first)
        reader.recordBook("1", from: first.path, title: " \n")
        XCTAssertEqual(reader.windowTitle, "WeReadMac")
        reader.recordBook("1", from: first.path, title: " 第一本 \n")
        reader.recordBook("1", from: first.path)
        reader.update(from: URL(string: first.absoluteString + "?chapter=3#page"))
        XCTAssertEqual(reader.windowTitle, "第一本")

        reader.update(from: second)
        XCTAssertEqual(reader.windowTitle, "WeReadMac")
        reader.recordBook("2", from: second.path, title: "第二本")
        reader.recordBook("1", from: first.path, title: "迟到的书名")
        XCTAssertEqual(reader.windowTitle, "第二本")
        reader.recordBook("3", from: second.path)
        XCTAssertNil(reader.currentBookTitle)
        reader.recordBook("3", from: second.path, title: "第三本")
        reader.update(from: URL(string: "https://weread.qq.com/web/shelf"))
        reader.recordBook("3", from: second.path, title: "第三本")
        XCTAssertEqual(reader.windowTitle, "WeReadMac")
        XCTAssertNil(reader.currentBookId)
    }

    @MainActor
    func testReadingBookUsesMainFrameURLBeforeReaderObservationCatchesUp() async throws {
        let reader = ReaderState()
        let first = try XCTUnwrap(URL(string: "https://weread.qq.com/web/reader/first"))
        reader.update(from: first)
        reader.recordBook("a", from: first.path)
        let webView = makeWebView()
        let store = NotesStore(inMemory: true)
        let service = NotesCaptureService(store: store)
        service.processThought(payload: ["bookId": "b", "bookTitle": "旧书", "content": "旧笔记"], rawMessage: [:])
        service.processThought(payload: ["bookId": "a", "content": "第一本的笔记"], rawMessage: [:])
        await service.waitForPendingWrites()
        let handler = NotesCaptureHandler(captureService: service, readerState: reader)
        webView.configuration.userContentController.add(handler, name: "notesCapture")
        let observer = LoadObserver()
        webView.navigationDelegate = observer

        // Leave ReaderState on the first page to simulate a delayed URL observation.
        webView.loadHTMLString("""
            <script>
              history.pushState({}, "", "/web/reader/second");
              const bridge = window.webkit.messageHandlers.notesCapture;
              bridge.postMessage({type: "readingBook", body: {bookId: "b"}, readerPath: location.pathname});
              bridge.postMessage({type: "readingBook", body: {bookId: "a"}, readerPath: "/web/reader/first"});
            </script>
            """, baseURL: first)
        await fulfillment(of: [observer.finished], timeout: 5)
        await service.waitForPendingWrites()
        XCTAssertEqual(webView.url?.path, "/web/reader/second")
        XCTAssertEqual(reader.currentBookId, "b")
        XCTAssertEqual(reader.windowTitle, "旧书")
        let books = try store.viewContext.fetch(Book.fetchRequest())
        XCTAssertEqual(books.first { $0.bookId == "b" }?.readerPath, "/web/reader/second")
        XCTAssertNil(books.first { $0.bookId == "a" }?.readerPath)

        let reportedPath = try await webView.evaluateJavaScript("""
            bridge.postMessage({type: "bookInfo", body: {bookId: "b", title: "新书名"}, readerPath: location.pathname});
            location.pathname;
            """)
        XCTAssertEqual(reportedPath as? String, "/web/reader/second")
        XCTAssertEqual(reader.windowTitle, "新书名")
    }

    @MainActor
    func testFirstPersonalReviewSavesItsBookAndReaderPathTogether() async throws {
        let store = NotesStore(inMemory: true)
        let service = NotesCaptureService(store: store)
        let reader = ReaderState()
        let webView = makeWebView()
        let handler = NotesCaptureHandler(captureService: service, readerState: reader)
        webView.configuration.userContentController.add(handler, name: "notesCapture")
        let observer = LoadObserver()
        webView.navigationDelegate = observer
        webView.loadHTMLString("""
            <script>
              window.webkit.messageHandlers.notesCapture.postMessage({
                type: "reviewList", readerPath: location.pathname,
                body: {reviews: [{bookId: "book", review: {
                  reviewId: "review", bookTitle: "新书", content: "历史想法", type: 1
                }}]}
              });
            </script>
            """, baseURL: URL(string: "https://weread.qq.com/web/reader/history"))
        await fulfillment(of: [observer.finished], timeout: 5)
        await service.waitForPendingWrites()
        let book = try XCTUnwrap(NotesSearchService(store: store).allNotes().first.map(BookNotes.init))
        XCTAssertEqual(book.thoughts.first?.thoughtText, "历史想法")
        XCTAssertEqual(book.readerURL?.absoluteString, "https://weread.qq.com/web/reader/history")
        XCTAssertEqual(reader.currentBookId, "book")
        XCTAssertEqual(reader.windowTitle, "新书")
    }

    @MainActor
    func testReviewListResolvesLocalTitleAndBookInfoCanTitleABookWithoutNotes() async throws {
        let store = NotesStore(inMemory: true)
        let service = NotesCaptureService(store: store)
        service.processThought(payload: ["bookId": "old", "bookTitle": "旧书", "content": "想法"], rawMessage: [:])
        await service.waitForPendingWrites()
        let reader = ReaderState()
        let webView = makeWebView()
        let handler = NotesCaptureHandler(captureService: service, readerState: reader)
        webView.configuration.userContentController.add(handler, name: "notesCapture")
        let observer = LoadObserver()
        webView.navigationDelegate = observer
        webView.loadHTMLString("""
            <script>
              const bridge = window.webkit.messageHandlers.notesCapture;
              bridge.postMessage({type: "reviewList", readerPath: location.pathname,
                body: {reviews: [{review: {bookId: "old"}}]}});
            </script>
            """, baseURL: URL(string: "https://weread.qq.com/web/reader/old"))
        await fulfillment(of: [observer.finished], timeout: 5)
        XCTAssertEqual(reader.windowTitle, "旧书")
        let path = try await webView.evaluateJavaScript("""
            history.pushState({}, "", "/web/reader/new");
            bridge.postMessage({type: "bookInfo", readerPath: location.pathname,
                body: {bookId: "new", title: "还没写笔记的书"}});
            location.pathname;
            """)
        await service.waitForPendingWrites()
        XCTAssertEqual(path as? String, "/web/reader/new")
        XCTAssertEqual(reader.windowTitle, "还没写笔记的书")
        let books = try store.viewContext.fetch(Book.fetchRequest())
        XCTAssertEqual(books.count, 1)
        XCTAssertEqual(books.first?.readerPath, "/web/reader/old")
    }

    @MainActor
    func testBridgeRecordsMainFrameBookmarkPathWithoutReaderStateAndIgnoresIframe() async throws {
        let store = NotesStore(inMemory: true)
        let service = NotesCaptureService(store: store)
        let webView = makeWebView()
        let handler = NotesCaptureHandler(captureService: service)
        webView.configuration.userContentController.add(handler, name: "notesCapture")
        let observer = LoadObserver()
        webView.navigationDelegate = observer
        webView.loadHTMLString("""
            <script>
              window.webkit.messageHandlers.notesCapture.postMessage({
                type: "bookmarkList", readerPath: location.pathname,
                body: {updated: [{bookId: 123, bookmarkId: "h", markText: "Main frame"}]}
              });
            </script>
            <iframe srcdoc="<script>
              window.webkit.messageHandlers.notesCapture.postMessage({
                type: 'thought', readerPath: '/web/reader/real',
                body: {bookId: 'frame', content: 'Subframe'}
              });
            </script>"></iframe>
            """, baseURL: URL(string: "https://weread.qq.com/web/reader/real"))
        await fulfillment(of: [observer.finished], timeout: 5)
        await service.waitForPendingWrites()
        let books = try store.viewContext.fetch(Book.fetchRequest())
        XCTAssertEqual(books.count, 2)
        XCTAssertEqual(books.first { $0.bookId == "123" }?.readerPath, "/web/reader/real")
        XCTAssertNil(books.first { $0.bookId == "frame" }?.readerPath)
    }

    @MainActor
    func testNetworkErrorShowsLiteralTextAndRetriesFailedReaderURL() async throws {
        let message = #"<script>alert("错误")</script> & '离线'"#
        let url = try XCTUnwrap(URL(string: "https://weread.qq.com/web/reader/abc?a=1&b=2#chapter"))
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet, userInfo: [
            NSLocalizedDescriptionKey: message, NSURLErrorFailingURLErrorKey: url
        ])
        let webView = makeWebView()
        let observer = LoadObserver()
        webView.navigationDelegate = observer
        WebView.Coordinator().webView(webView, didFailProvisionalNavigation: nil, withError: error)
        await fulfillment(of: [observer.finished], timeout: 5)

        let result = try await webView.evaluateJavaScript("""
            [document.querySelector("p").textContent, document.querySelector("a").href,
             String(document.querySelectorAll("script").length)]
            """)
        XCTAssertEqual(result as? [String], [message, url.absoluteString, "0"])
    }

    @MainActor
    func testCustomUserAgentAndResetReloadThePageWithWebKitDefault() async throws {
        let suite = "WebViewTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let webView = makeWebView()
        let coordinator = WebView.Coordinator(defaults: defaults)
        coordinator.attach(to: webView)
        defer { WebView.dismantleNSView(webView, coordinator: coordinator) }

        func loadAndReadUA(in view: WKWebView, _ action: () -> Void) async throws -> String {
            let observer = LoadObserver()
            view.navigationDelegate = observer
            action()
            await fulfillment(of: [observer.finished], timeout: 5)
            let result = try await view.evaluateJavaScript("navigator.userAgent")
            return try XCTUnwrap(result as? String)
        }

        let request = URLRequest(url: try XCTUnwrap(URL(string: "data:text/html,reader")))
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let reference = WKWebView(frame: .zero, configuration: configuration)
        let systemUA = try await loadAndReadUA(in: reference) { reference.load(request) }
        let initial = try await loadAndReadUA(in: webView) { webView.load(request) }
        XCTAssertEqual(initial, systemUA + " WeReadMac/1.0")

        let custom = try await loadAndReadUA(in: webView) {
            defaults.set("Foo", forKey: UserAgentSettings.key)
            NotificationCenter.default.post(name: .userAgentChanged, object: nil)
        }
        XCTAssertEqual(custom, "Foo")
        let restored = try await loadAndReadUA(in: webView) {
            defaults.set("", forKey: UserAgentSettings.key)
            NotificationCenter.default.post(name: .userAgentChanged, object: nil)
        }
        XCTAssertEqual(restored, initial)
    }

    @MainActor
    func testOpenInReaderReusesKeyWindowWithoutReloadingTheSameURL() throws {
        let holder = WebViewHolder()
        let first = RecordingWebView(), second = RecordingWebView()
        let a = TestWindow(first), b = TestWindow(second)
        defer { a.close(); b.close() }
        holder.register(first)
        holder.register(second)
        b.key = true
        let target = try XCTUnwrap(URL(string: "https://weread.qq.com/web/reader/abc123"))
        second.currentURL = weReadHomeURL
        holder.openInReader(target) { _ in XCTFail("Should reuse the reader") }
        XCTAssertEqual(second.lastRequest?.url, target)
        second.currentURL = target
        holder.openInReader(target) { _ in XCTFail("Should focus the existing reader") }
        XCTAssertEqual(b.frontCount, 2)
        XCTAssertEqual(second.commands, ["load"])
        XCTAssertTrue(first.commands.isEmpty)
        XCTAssertEqual(a.frontCount, 0)
    }

    @MainActor
    func testOpenInReaderOpensNewWindowOnlyForValidReaderURL() throws {
        let holder = WebViewHolder()
        let target = try XCTUnwrap(URL(string: "https://weread.qq.com/web/reader/abc123"))
        var requests: [URL] = []
        for address in ["https://evil.com/web/reader/abc123", "https://weread.qq.com/web/shelf",
                        "http://weread.qq.com/web/reader/abc123"] {
            holder.openInReader(try XCTUnwrap(URL(string: address))) { requests.append($0) }
        }
        holder.openInReader(target) { requests.append($0) }
        XCTAssertEqual(requests, [target])
    }

    @MainActor
    func testHolderDoesNotKeepAWebViewAlive() {
        let holder = WebViewHolder()
        let remaining = makeWebView()
        holder.register(remaining)
        weak var released: WKWebView?
        autoreleasepool {
            let temporary = makeWebView()
            released = temporary
            holder.register(temporary)
        }
        XCTAssertNil(released)
        XCTAssertTrue(holder.webView === remaining)
        holder.unregister(remaining)
        XCTAssertNil(holder.webView)
    }

    @MainActor
    func testHolderFollowsKeyWindowAndFallsBackBeforeClosedViewIsReleased() {
        let holder = WebViewHolder()
        let first = makeWebView(), second = makeWebView()
        let a = TestWindow(first), b = TestWindow(second)
        defer {
            a.close()
            b.close()
        }
        holder.register(first)
        holder.register(second)
        a.key = true
        XCTAssertTrue(holder.webView === first)
        a.key = false
        b.key = true
        XCTAssertTrue(holder.webView === second)
        holder.unregister(second)
        XCTAssertTrue(holder.webView === first)
    }

    @MainActor
    func testNavigationCommandsAreWindowScopedButUserAgentChangesReachAllWindows() {
        let first = RecordingWebView(), second = RecordingWebView()
        let a = TestWindow(first), b = TestWindow(second)
        defer {
            a.close()
            b.close()
        }
        let firstCoordinator = WebView.Coordinator(), secondCoordinator = WebView.Coordinator()
        firstCoordinator.attach(to: first)
        secondCoordinator.attach(to: second)
        defer { WebView.dismantleNSView(first, coordinator: firstCoordinator) }

        a.key = true
        for name in [Notification.Name.webViewReload, .webViewGoBack, .webViewGoForward] {
            NotificationCenter.default.post(name: name, object: nil)
        }
        XCTAssertEqual(first.commands, ["reload", "back", "forward"])
        XCTAssertTrue(second.commands.isEmpty)
        a.key = false
        b.key = true
        NotificationCenter.default.post(name: .webViewReload, object: nil)
        NotificationCenter.default.post(name: .userAgentChanged, object: nil)
        XCTAssertEqual(first.commands, ["reload", "back", "forward", "reload"])
        XCTAssertEqual(second.commands, ["reload", "reload"])

        WebView.dismantleNSView(second, coordinator: secondCoordinator)
        XCTAssertNil(second.navigationDelegate)
        XCTAssertNil(second.uiDelegate)
    }

    @MainActor
    func testDismantleRemovesObserversBeforeCoordinatorIsReleased() {
        let original = RecordingWebView()
        let replacement = RecordingWebView()
        weak var released: WeReadMac.WebView.Coordinator?
        autoreleasepool {
            let coordinator = WebView.Coordinator()
            released = coordinator
            coordinator.attach(to: original)
            WebView.dismantleNSView(original, coordinator: coordinator)

            // Reuse the same observer so a stale registration would deliver twice.
            coordinator.attach(to: replacement)
            NotificationCenter.default.post(name: .userAgentChanged, object: nil)
            XCTAssertTrue(original.commands.isEmpty)
            XCTAssertEqual(replacement.commands, ["reload"])
            WebView.dismantleNSView(replacement, coordinator: coordinator)
        }
        XCTAssertNil(released)
    }

    @MainActor
    private func makeWebView() -> WKWebView {
        let configuration = WebView.makeConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        return WKWebView(frame: .zero, configuration: configuration)
    }
}

@MainActor
private final class LoadObserver: NSObject, WKNavigationDelegate {
    let finished = XCTestExpectation(description: "Page loaded")

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finished.fulfill()
    }
}

// Exercise window routing without ordering windows on the user's desktop.
private final class TestWindow: NSWindow {
    var key = false
    var frontCount = 0
    override var isKeyWindow: Bool { key }
    override var isVisible: Bool { key }
    override func makeKeyAndOrderFront(_ sender: Any?) { frontCount += 1 }

    init(_ webView: WKWebView) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                   styleMask: .titled, backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        contentView = webView
    }
}

private final class RecordingWebView: WKWebView {
    var commands: [String] = []
    var currentURL: URL?
    var lastRequest: URLRequest?
    override var url: URL? { currentURL }

    override func loadHTMLString(_ string: String, baseURL: URL?) -> WKNavigation? {
        commands.append("html")
        currentURL = URL(string: "about:blank")
        return nil
    }

    override func load(_ request: URLRequest) -> WKNavigation? {
        commands.append("load")
        lastRequest = request
        return nil
    }

    override func reload() -> WKNavigation? {
        commands.append("reload")
        return nil
    }

    override func goBack() -> WKNavigation? {
        commands.append("back")
        return nil
    }

    override func goForward() -> WKNavigation? {
        commands.append("forward")
        return nil
    }
}
