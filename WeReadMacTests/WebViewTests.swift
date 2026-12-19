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
    func testReadingBookUsesMainFrameURLBeforeReaderObservationCatchesUp() async throws {
        let reader = ReaderState()
        let first = try XCTUnwrap(URL(string: "https://weread.qq.com/web/reader/first"))
        reader.update(from: first)
        reader.recordBook("a", from: first.path)
        let webView = makeWebView()
        let service = NotesCaptureService(store: NotesStore(inMemory: true))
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
        XCTAssertEqual(webView.url?.path, "/web/reader/second")
        XCTAssertEqual(reader.currentBookId, "b")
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
    override var isKeyWindow: Bool { key }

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
