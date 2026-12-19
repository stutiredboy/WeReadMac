import XCTest
import CoreData
import WebKit
@testable import WeReadMac

final class InterceptJSTests: XCTestCase {
    func testInterceptJSExistsInBundle() {
        let url = Bundle.main.url(forResource: "intercept", withExtension: "js")
        // In test host context, the bundle is the app bundle
        // This test verifies the resource was properly added
        if url == nil {
            // When running tests, check the test bundle as well
            let testBundle = Bundle(for: type(of: self))
            let testUrl = testBundle.url(forResource: "intercept", withExtension: "js")
            XCTAssertTrue(url != nil || testUrl != nil, "intercept.js should be loadable from the app or test bundle")
        }
    }

    func testInterceptJSContentIsNotEmpty() {
        let url = Bundle.main.url(forResource: "intercept", withExtension: "js")
            ?? Bundle(for: type(of: self)).url(forResource: "intercept", withExtension: "js")

        if let url = url {
            let content = try? String(contentsOf: url, encoding: .utf8)
            XCTAssertNotNil(content)
            XCTAssertFalse(content?.isEmpty ?? true)
            XCTAssertTrue(content?.contains("notesCapture") ?? false, "intercept.js should reference notesCapture message handler")
        }
    }

    // Run the bundled interceptor with WebKit's Request, Response and TextDecoder.
    // Only the transports and the native message sink are replaced. No network access.
    @MainActor
    private func runInterceptor(_ scenario: String) async throws -> [String] {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "intercept", withExtension: "js"))
        let source = try String(contentsOf: url, encoding: .utf8)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        let result = try await webView.callAsyncJavaScript("""
            const messages = [];
            const tick = () => new Promise(resolve => setTimeout(resolve, 0));
            const json = (data, status = 200) => new Response(JSON.stringify(data), { status });
            const post = body => ({ method: 'POST', body: JSON.stringify(body) });
            let respond = async () => json({});
            const window = {
                location: new URL('https://weread.qq.com/web/reader/test'),
                fetch: (...args) => respond(...args),
                webkit: { messageHandlers: { notesCapture: { postMessage: m => messages.push(m) } } }
            };
            class XMLHttpRequest extends EventTarget {
                open() {}
                send() {}
                start(url, body, method = 'POST') {
                    this.open(method, url);
                    this.send(JSON.stringify(body));
                }
                finish(status, data, asJSON = false) {
                    this.status = status;
                    this.responseType = asJSON ? 'json' : '';
                    this.response = data;
                    this.responseText = asJSON ? '' : JSON.stringify(data);
                    this.dispatchEvent(new Event('load'));
                }
            }
            \(source)
            \(scenario)
            """, arguments: [:], in: nil, contentWorld: .page)
        return try XCTUnwrap(result as? [String])
    }

    @MainActor
    func testFetchConfirmsAddAndReadsRequestWithoutConsumingPageStreams() async throws {
        let result = try await runInterceptor("""
            let resolveAdd;
            respond = () => new Promise(resolve => { resolveAdd = resolve; });
            const add = window.fetch('/web/book/addBookmark', post({
                bookId: 'book', markText: '5L2g5aW9', style: 1, colorStyle: 2
            }));
            const before = messages.length;
            respond = async () => json({});
            resolveAdd(json({ bookmark: { bookmarkId: 'real-id' } }, 201));
            const page = await (await add).json();
            await tick();

            let requestColor;
            respond = async input => {
                requestColor = (await input.json()).colorStyle;
                return json({ errCode: '0' });
            };
            const request = new Request('https://weread.qq.com/web/book/updateBookmark',
                post({ bookmarkId: 'real-id', colorStyle: 5, style: 0 }));
            await window.fetch(request);
            await tick();
            return [String(before), page.bookmark.bookmarkId, String(requestColor),
                ...messages.map(m => [m.type, m.method, m.body.bookmarkId, m.body.markText,
                    m.body.style, m.body.colorStyle].join('/'))];
            """)
        XCTAssertEqual(result, ["0", "real-id", "5", "highlight/POST/real-id/你好/1/2", "updateHighlight/POST/real-id//0/5"])
    }

    @MainActor
    func testFetchRejectsHTTPBusinessNetworkAndNonJSONFailures() async throws {
        let result = try await runInterceptor("""
            const update = () => window.fetch('/web/book/updateBookmark', post({ bookmarkId: 'h', colorStyle: 3 }));
            for (const reply of [json({}, 503), json({ errcode: -1 }), json({ errCode: '7' }), new Response('<html>')]) {
                respond = async () => reply;
                await update();
            }
            respond = async () => json({ errcode: 0, errCode: 1 });
            await window.fetch('/web/book/addBookmark', post({ bookId: 'book', markText: 'x' }));
            respond = async () => { throw new Error('offline'); };
            const error = await update().then(() => 'unexpected success', e => e.message);
            await tick();
            return [error, ...messages.map(m => m.type)];
            """)
        XCTAssertEqual(result, ["offline"])
    }

    @MainActor
    func testXHRRequiresConfirmationAndExplicitDeletion() async throws {
        let result = try await runInterceptor("""
            const xhr = new XMLHttpRequest();
            const update = () => xhr.start('/web/book/updateBookmark', { bookmarkId: 'h', style: 0 });
            update();
            xhr.dispatchEvent(new Event('error'));
            update();
            xhr.finish(403, {});
            update();
            xhr.finish(200, { errCode: 1 }, true);
            for (const url of ['/web/book/lookup', '/web/book/lookup?next=remove', '//example.org/removeBookmark']) {
                xhr.start(url, { bookmarkId: 'h' });
                xhr.finish(200, {});
            }
            xhr.start('/web/book/removeBookmark', { bookmarkId: 'failed' });
            xhr.finish(200, { errcode: '2' });
            update();
            const before = messages.length;
            xhr.finish(200, { errcode: 0 }, true);
            xhr.start('/web/book/addBookmark', { bookId: 'b', markText: 'text' });
            xhr.finish(200, { bookmark: { bookmarkId: 'added' } });
            xhr.start('/web/book/removeBookmark', { bookmarkId: 'removed' });
            xhr.finish(200, {});
            xhr.start('/web/book/mark', { bookmarkId: 'deleted' }, 'DELETE');
            xhr.finish(204, null);
            return [String(before), ...messages.map(m => m.type + '/' + m.body.bookmarkId)];
            """)
        XCTAssertEqual(result, ["0", "updateHighlight/h", "highlight/added", "deleteHighlight/removed", "deleteHighlight/deleted"])
    }

    @MainActor
    func testAddBookmarkUsesServerIdInPriorityOrder() async throws {
        let result = try await runInterceptor("""
            const xhr = new XMLHttpRequest();
            for (const data of [
                { bookmark: { bookmarkId: 'first' }, updated: [{ bookmarkId: 'second' }], bookmarkId: 'third' },
                { updated: [{ bookmarkId: 42 }, { bookmarkId: 'ignored' }], bookmarkId: 'third' },
                { bookmarkId: 'top' },
                { updated: { 0: { bookmarkId: 'invalid' } }, bookmarkId: 'fallback' }
            ]) {
                xhr.start('/web/book/addBookmark', { bookId: 'b', markText: 'text' });
                xhr.finish(200, data);
            }
            return messages.map(m => m.body.bookmarkId ?? '');
            """)
        XCTAssertEqual(result, ["first", "42", "top", "fallback"])
    }

    @MainActor
    func testThoughtWritesIgnoreHTTPBusinessAndNetworkFailures() async throws {
        let result = try await runInterceptor("""
            for (const [url, body] of [
                ['/web/review/add', { bookId: 'b', content: 'new' }],
                ['/web/review/update', { bookId: 'b', reviewId: 'r', content: 'edit' }]
            ]) {
                const xhr = new XMLHttpRequest();
                const failures = [[500, { reviewId: 'failed' }], [200, { errcode: -1 }], [200, { errCode: '7' }]];
                for (const [status, data] of failures) {
                    respond = async () => json(data, status);
                    await window.fetch(url, post(body));
                    xhr.start(url, body);
                    xhr.finish(status, data, true);
                }
                respond = async () => { throw new Error('offline'); };
                await window.fetch(url, post(body)).catch(() => {});
                xhr.start(url, body);
                xhr.dispatchEvent(new Event('error'));
            }
            await tick();
            return messages.map(m => m.type);
            """)
        XCTAssertEqual(result, [])
    }

    @MainActor
    func testThoughtWritesWaitForSuccessAndSendOneMessagePerWrite() async throws {
        let result = try await runInterceptor("""
            respond = async url => url === '/web/review/add'
                ? json({ errcode: 0, review: { reviewId: 42 } }, 201) : json({});
            const add = window.fetch('/web/review/add', post({ bookId: 'b', content: 'new' }));
            const beforeAdd = messages.length;
            await add;
            await tick();

            const xhr = new XMLHttpRequest();
            xhr.start('/web/review/update', { bookId: 'b', reviewId: '42', content: 'edited' });
            const beforeEdit = messages.length;
            xhr.finish(200, { errCode: '0' }, true);
            xhr.start('/web/review/add', { bookId: 'b', content: 'no id' });
            xhr.finish(200, {});
            return [String(beforeAdd), String(beforeEdit), typeof messages[0]?.body.reviewId,
                ...messages.map(m => [m.type, m.body.content, m.body.reviewId].join('/'))];
            """)
        XCTAssertEqual(result, ["0", "1", "string", "thought/new/42", "updateThought/edited/42", "thought/no id/"])
    }

    @MainActor
    func testDecodeOnceAndPreserveUnalignedInvalidOrControlText() async throws {
        let result = try await runInterceptor("""
            const xhr = new XMLHttpRequest();
            for (const markText of ['5L2g5aW9', btoa('YWJjZGVm'), 'YWJjZGVmZw', 'wygxMjM=', 'YWJjAA==', 'var i = 0;']) {
                xhr.start('/web/book/addBookmark', { bookId: 'b', markText });
                xhr.finish(200, {});
            }
            xhr.start('/web/review/add', { bookId: 'b', content: btoa('YWJjZGVm') });
            xhr.finish(200, { reviewId: 'review', review: { reviewId: 'ignored' } });
            return messages.map(m => [m.type, m.body.markText || m.body.content, m.body.reviewId].join('/'));
            """)
        XCTAssertEqual(result, [
            "highlight/你好/", "highlight/YWJjZGVm/", "highlight/YWJjZGVmZw/", "highlight/wygxMjM=/",
            "highlight/YWJjAA==/", "highlight/var i = 0;/", "thought/YWJjZGVm/review"
        ])
    }

    @MainActor
    func testPersonalReviewListsForwardPlaintextAndRemovalOnlyDeltas() async throws {
        let result = try await runInterceptor("""
            const url = '/web/review/list?bookId=b&mine=1&listType=11';
            const xhr = new XMLHttpRequest();
            xhr.open('GET', url);
            xhr.send();
            const before = messages.length;
            window.location.pathname = '/web/reader/next';
            xhr.finish(200, { reviews: [{ review: { bookId: 'b', content: 'YWJjZGVm' } }] }, true);
            respond = async () => json({ reviews: [], removed: ['deleted'] });
            const page = await (await window.fetch(url)).json();
            await tick();
            return [String(before), page.removed[0], ...messages.map(m => [
                m.type, m.method, m.body.reviews?.[0]?.review.content || m.body.removed?.[0] || m.body.bookId,
                m.readerPath
            ].join(' '))];
            """)
        XCTAssertEqual(result, ["1", "deleted", "readingBook GET b /web/reader/test",
                                "reviewList GET YWJjZGVm /web/reader/test", "readingBook GET b /web/reader/next",
                                "reviewList GET deleted /web/reader/next"])
    }

    @MainActor
    func testPublicAndConflictingReviewListsNeverCaptureOrFetchMetadata() async throws {
        let result = try await runInterceptor("""
            const data = { reviews: [{ reviewId: 'public', bookId: 'b', content: 'public' }], removed: ['mine'] };
            const extra = [];
            respond = async url => {
                if (!url.includes('review/list')) extra.push(url);
                return json(data);
            };
            const xhr = new XMLHttpRequest();
            for (const params of ['', 'mine=0', 'listType=3', 'mine=0&listType=11', 'mine=1&mine=0',
                                  'mine=1&listType=3', 'next=mine=1', 'mine=10']) {
                const url = '/web/review/list?bookId=b&' + params;
                await window.fetch(url);
                xhr.start(url, { bookId: 'b', content: 'public' });
                xhr.finish(200, data);
            }
            await window.fetch('/web/review/list?listType=11', post({ bookId: 'b', mine: 0 }));
            await window.fetch('https://example.org/web/review/list?bookId=b&mine=1');
            await tick();
            return [...extra, ...messages.map(m => m.type)];
            """)
        XCTAssertEqual(result, [])
    }

    @MainActor
    func testReviewListRequiresSuccessfulNonEmptyDelta() async throws {
        let result = try await runInterceptor("""
            const xhr = new XMLHttpRequest();
            xhr.start('/web/review/list', { bookId: 123, mine: 1 });
            xhr.finish(200, { reviews: [], removed: [] });
            window.location.pathname = '/web/shelf';
            const url = '/web/review/list?bookId=b&mine=1';
            for (const reply of [json({ removed: ['id'] }, 403), json({ errcode: -1, removed: ['id'] }),
                                 json({ reviews: {}, removed: 'id' }), new Response('<html>')]) {
                respond = async () => reply;
                await window.fetch(url);
            }
            xhr.start(url, null, 'GET');
            xhr.finish(200, { errCode: '7', reviews: [{}] });
            xhr.start('/web/review/list?listType=11', { bookId: 'b' });
            xhr.finish(200, { removed: ['id'] });
            await tick();
            return messages.map(m => [m.type, m.body.bookId, m.readerPath].join(' '));
            """)
        XCTAssertEqual(result, ["readingBook 123 /web/reader/test", "reviewList b /web/shelf"])
    }

    @MainActor
    func testReviewPagesRequestMetadataOnceAndReuseChapterTitles() async throws {
        let result = try await runInterceptor("""
            let books = 0, chapters = 0;
            respond = async (url, init) => {
                if (url === '/web/book/info?bookId=b') {
                    books++;
                    return json({ title: 'Title', author: 'Author', cover: 'Cover' });
                }
                if (url === '/web/book/chapterInfos' && JSON.parse(init.body).bookIds[0] === 'b') {
                    chapters++;
                    return json({ data: [{ updated: [{ chapterUid: 7, title: 'Chapter' }] }] });
                }
                return json({});
            };
            const xhr = new XMLHttpRequest();
            for (const reviewId of ['one', 'two']) {
                xhr.start('/web/review/list?mine=1', null, 'GET');
                xhr.finish(200, { reviews: [{ reviewId, review: { bookId: 'b', chapterUid: 7, content: 'text' } }] });
                await tick();
            }
            const info = messages.find(m => m.type === 'bookInfo')?.body;
            return [String(books), String(chapters), messages[0]?.type,
                [info?.title, info?.author, info?.cover].join('/'),
                ...messages.filter(m => m.type === 'chapterInfos').map(m => m.body.chapters['7'])];
            """)
        XCTAssertEqual(result, ["1", "1", "reviewList", "Title/Author/Cover", "Chapter", "Chapter"])
    }

    @MainActor
    func testPersonalReviewListDoesNotChangeAddUpdateOrDelete() async throws {
        let result = try await runInterceptor("""
            const xhr = new XMLHttpRequest();
            xhr.start('/web/review/add', { bookId: 'b', content: '5L2g5aW9' });
            xhr.finish(200, { review: { reviewId: 'id' } });
            xhr.start('/web/review/list?mine=1', null, 'GET');
            xhr.finish(200, { reviews: [{ reviewId: 'id', bookId: 'b', content: '5L2g5aW9' }] });
            xhr.start('/web/review/update', { reviewId: 'id', content: 'edited' });
            xhr.finish(200, {});
            await window.fetch('/web/review/delete', post({ reviewId: 'id' }));
            await tick();
            return messages.map(m => [m.type, m.body.reviewId, m.body.content || m.body.reviews?.[0].content].join('/'));
            """)
        XCTAssertEqual(result, ["thought/id/你好", "reviewList//5L2g5aW9", "updateThought/id/edited", "deleteThought/id/"])
    }

    @MainActor
    func testConsecutiveBookmarkListsForwardRemovalOnlyDeltasAndPlaintext() async throws {
        let result = try await runInterceptor("""
            const url = '/web/book/bookmarklist?bookId=b';
            const xhr = new XMLHttpRequest();
            xhr.open('GET', url);
            xhr.send();
            xhr.finish(200, { updated: [{ bookId: 'b', bookmarkId: 'id', markText: 'YWJjZGVm' }] });
            respond = async () => json({ removed: ['id'] });
            await window.fetch(url);
            await tick();
            return messages.map(m => m.type + '/' + (m.type === 'readingBook' ? m.body.bookId :
                m.body.removed ? m.body.removed[0] : m.body.updated[0].markText));
            """)
        XCTAssertEqual(result, ["readingBook/b", "bookmarkList/YWJjZGVm", "readingBook/b", "bookmarkList/id"])
    }

    @MainActor
    func testReadingContextPrecedesEmptyDeltaAndStaysBoundToRequestPage() async throws {
        let result = try await runInterceptor("""
            const xhr = new XMLHttpRequest();
            xhr.start('/web/book/bookmarklist', { bookId: 123 });
            const beforeResponse = messages.length;
            xhr.finish(200, { updated: [] });
            xhr.start('/web/book/addBookmark', { bookId: '123', markText: 'text' });
            window.location.pathname = '/web/reader/next';
            xhr.finish(200, {});
            await window.fetch('/web/book/bookmarklist?bookId=CB_next');
            window.location.pathname = '/web/shelf';
            await window.fetch('/web/book/bookmarklist?bookId=other');
            await tick();
            return [String(beforeResponse), ...messages.map(m => m.type + '/' + m.body.bookId + m.readerPath)];
            """)
        XCTAssertEqual(result, ["1", "readingBook/123/web/reader/test", "highlight/123/web/reader/test",
                                "readingBook/CB_next/web/reader/next"])
    }

    @MainActor
    func testReaderStateRejectsLateResponsesAndClearsOnExit() throws {
        let reader = ReaderState()
        let first = try XCTUnwrap(URL(string: "https://weread.qq.com/web/reader/first"))
        let second = try XCTUnwrap(URL(string: "https://weread.qq.com/web/reader/second"))
        reader.update(from: first)
        reader.recordBook("a", from: first.path)
        XCTAssertEqual(reader.currentBookId, "a")
        reader.update(from: second)
        XCTAssertNil(reader.currentBookId)
        reader.recordBook("b", from: second.path)
        reader.recordBook("a", from: first.path)
        XCTAssertEqual(reader.currentBookId, "b")
        reader.update(from: URL(string: "https://weread.qq.com/web/shelf"))
        reader.recordBook("b", from: second.path)
        XCTAssertFalse(reader.isReaderView)
        XCTAssertNil(reader.currentBookId)
    }

    @MainActor
    func testBookAndChapterMetadataRetryUntilUsable() async throws {
        let result = try await runInterceptor("""
            let books = 0, chapters = 0;
            respond = async url => {
                if (url.includes('/info?')) {
                    books++;
                    if (books === 1) return json({ errcode: 1, title: 'error' });
                    if (books === 2) return json({ author: 'no title' });
                    return json({ title: 'Title' });
                }
                chapters++;
                if (chapters === 1) return json({ errCode: 1 });
                if (chapters === 2) return json({ data: [{ updated: [] }] });
                return json({ data: [{ updated: [{ chapterUid: 7, title: 'Chapter' }] }] });
            };
            for (let n = 0; n < 4; n++) {
                const xhr = new XMLHttpRequest();
                xhr.start('/web/book/addBookmark', { bookId: 'b', chapterUid: 7, markText: 'text' });
                xhr.finish(200, {});
                await tick();
            }
            return [String(books), String(chapters), ...messages.map(m => m.type), messages.at(-1).body.chapterTitle];
            """)
        XCTAssertEqual(result.prefix(5), ["3", "3", "highlight", "highlight", "highlight"])
        XCTAssertEqual(result.dropFirst(5).prefix(2).sorted(), ["bookInfo", "chapterInfos"])
        XCTAssertEqual(result.suffix(2), ["highlight", "Chapter"])
    }

    @MainActor
    func testWebKitReviewListIdentifiesBookAndSuppliesServerDeleteId() async throws {
        let store = NotesStore(inMemory: true)
        let capture = NotesCaptureService(store: store)
        let reader = ReaderState()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let handler = NotesCaptureHandler(captureService: capture, readerState: reader)
        configuration.userContentController.add(handler, name: "notesCapture")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        let url = try XCTUnwrap(Bundle.main.url(forResource: "intercept", withExtension: "js"))
        let source = try String(contentsOf: url, encoding: .utf8)
        let coordinator = store.container.persistentStoreCoordinator
        let saved = expectation(forNotification: .NSManagedObjectContextDidSave, object: nil) { notification in
            (notification.object as? NSManagedObjectContext)?.persistentStoreCoordinator === coordinator
        }

        // No bookId in the request or bookInfo. Only the nested review can identify this reader.
        // Exercise the real delete script, with all network traffic blocked.
        webView.loadHTMLString("""
            <meta http-equiv="Content-Security-Policy" content="connect-src 'none'">
            <script>
            window.fetch = async (path, init) => {
                if (path === '/web/review/list?mine=1') {
                    return new Response(JSON.stringify({ reviews: [
                        { reviewId: 'server_id', review: { bookId: 'book', content: 'YWJjZGVm', type: 1 } }
                    ] }));
                }
                if (path === '/web/review/delete' && init.method === 'POST' && init.credentials === 'include'
                    && JSON.parse(init.body).reviewId === 'server_id') return new Response('{"errcode":0}');
                return new Response('{}', { status: 400 });
            };
            \(source)
            window.fetch('/web/review/list?mine=1');
            </script>
            """, baseURL: URL(string: "https://weread.qq.com/web/reader/test"))
        await fulfillment(of: [saved], timeout: 5)
        XCTAssertEqual(reader.currentBookId, "book")
        let thought = try XCTUnwrap(store.viewContext.fetch(Thought.fetchRequest()).first)
        XCTAssertEqual(thought.thoughtText, "YWJjZGVm")
        let deletion = NotesDeleteService(store: store) { webView }
        let result = await withCheckedContinuation { continuation in
            deletion.deleteThought(thought) { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(result, .deletedBoth)
        await capture.waitForPendingWrites()
        XCTAssertEqual(try store.viewContext.count(for: Thought.fetchRequest()), 0)
    }

    @MainActor
    func testWebKitBridgeSavesConfirmedHighlightAndMetadataInOrder() async throws {
        let store = NotesStore(inMemory: true)
        let service = NotesCaptureService(store: store)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(NotesCaptureHandler(captureService: service), name: "notesCapture")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        let url = try XCTUnwrap(Bundle.main.url(forResource: "intercept", withExtension: "js"))
        let source = try String(contentsOf: url, encoding: .utf8)

        let coordinator = store.container.persistentStoreCoordinator
        let saved = expectation(forNotification: .NSManagedObjectContextDidSave, object: nil) { notification in
            (notification.object as? NSManagedObjectContext)?.persistentStoreCoordinator === coordinator
        }
        saved.expectedFulfillmentCount = 3 // highlight, bookInfo, chapterInfos

        // Only replace the network. Use the page's real WebKit message bridge.
        _ = try await webView.callAsyncJavaScript("""
            window.fetch = async url => {
                const data = url.includes('chapterInfos') ? { data: [{ updated: [{ chapterUid: 7, title: 'Chapter' }] }] }
                    : url.includes('/info?') ? { title: 'Title' } : { bookmark: { bookmarkId: 'server-id' } };
                return new Response(JSON.stringify(data));
            };
            \(source)
            await window.fetch('https://weread.qq.com/web/book/addBookmark', {
                method: 'POST',
                body: JSON.stringify({ bookId: 'book', chapterUid: 7, range: '0-8',
                    markText: btoa('YWJjZGVm'), style: 2, colorStyle: 3 })
            });
            """, arguments: [:], in: nil, contentWorld: .page)
        await fulfillment(of: [saved], timeout: 5)
        let highlights = try store.viewContext.fetch(Highlight.fetchRequest())
        XCTAssertEqual(highlights.count, 1)
        let h = try XCTUnwrap(highlights.first)
        XCTAssertEqual(h.highlightId, "server-id")
        XCTAssertEqual(h.text, "YWJjZGVm")
        XCTAssertEqual(h.styleRaw?.int16Value, 2)
        XCTAssertEqual(h.colorStyle?.int16Value, 3)
        XCTAssertEqual(h.book?.title, "Title")
        XCTAssertEqual(h.chapterTitle, "Chapter")
    }
}
