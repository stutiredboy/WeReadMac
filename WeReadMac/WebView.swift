import SwiftUI
import WebKit

func shouldIgnoreNavigationError(_ error: NSError) -> Bool {
    // Opening an external link cancels the frame load through WebKit's navigation policy.
    (error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled)
        || (error.domain == "WebKitErrorDomain" && error.code == 102)
}

@MainActor
final class WebViewHolder {
    static let shared = WebViewHolder()
    private let webViews = NSHashTable<WKWebView>.weakObjects()

    var webView: WKWebView? {
        let views = webViews.allObjects
        if let active = views.first(where: { $0.window?.isKeyWindow == true }) {
            return active
        }
        // The notes window can be key. Prefer the frontmost remaining reader.
        for window in NSApp.orderedWindows {
            if let reader = views.first(where: { $0.window === window }) {
                return reader
            }
        }
        return views.first
    }

    func register(_ webView: WKWebView) {
        webViews.add(webView)
    }

    func unregister(_ webView: WKWebView) {
        webViews.remove(webView)
    }

    func openInReader(_ url: URL, openWindow: (URL) -> Void) {
        guard weReadReaderURL(for: url.path(percentEncoded: true)) == url else { return }
        guard let webView, let window = webView.window, window.isVisible || window.isMiniaturized else {
            openWindow(url)
            return
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if webView.url != url {
            webView.load(URLRequest(url: url))
        }
    }
}

struct WebView: NSViewRepresentable {
    let url: URL
    let readerState: ReaderState

    static func makeConfiguration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.applicationNameForUserAgent = UserAgentSettings.applicationName

        // Inject JavaScript interceptor for notes capture
        let contentController = configuration.userContentController
        if let jsURL = Bundle.main.url(forResource: "intercept", withExtension: "js"),
           let jsSource = try? String(contentsOf: jsURL, encoding: .utf8) {
            let userScript = WKUserScript(
                source: jsSource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
            contentController.addUserScript(userScript)
        }
        return configuration
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = Self.makeConfiguration()
        let captureHandler = NotesCaptureHandler(captureService: .shared, readerState: readerState)
        configuration.userContentController.add(captureHandler, name: "notesCapture")
        context.coordinator.captureHandler = captureHandler

        let webView = WKWebView(frame: .zero, configuration: configuration)
        context.coordinator.attach(to: webView)
        webView.allowsBackForwardNavigationGestures = true
        webView.load(URLRequest(url: url))

        // Set window frame autosave name once the view is in the window
        DispatchQueue.main.async { [weak webView] in
            webView?.window?.setFrameAutosaveName("WeReadMainWindow")
        }

        // A newly opened reader can already have a URL during makeNSView. Publish
        // after SwiftUI's update and read the latest URL in case a message arrived first.
        context.coordinator.urlObservation = webView.observe(\.url, options: [.initial]) { [weak readerState] view, _ in
            DispatchQueue.main.async { [weak view] in
                guard let view else { return }
                readerState?.update(from: view.url)
            }
        }

        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
        WebViewHolder.shared.unregister(nsView)
        nsView.navigationDelegate = nil
        nsView.uiDelegate = nil
        coordinator.webView = nil
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "notesCapture")
        nsView.configuration.userContentController.removeAllUserScripts()
        coordinator.captureHandler = nil
        coordinator.urlObservation?.invalidate()
        coordinator.urlObservation = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let defaults: UserDefaults
        private var pendingRetryURL: URL?
        weak var webView: WKWebView?
        var captureHandler: NotesCaptureHandler?
        var urlObservation: NSKeyValueObservation?

        init(defaults: UserDefaults = .standard) {
            self.defaults = defaults
            super.init()
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        func attach(to webView: WKWebView) {
            self.webView = webView
            pendingRetryURL = nil
            webView.navigationDelegate = self
            webView.uiDelegate = self
            webView.customUserAgent = customUserAgent
            WebViewHolder.shared.register(webView)
            observeNavigationCommands()
        }

        private var customUserAgent: String? {
            let value = defaults.string(forKey: UserAgentSettings.key) ?? ""
            return value.isEmpty ? nil : value
        }

        // MARK: - WKNavigationDelegate

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }

            switch evaluateNavigationPolicy(for: url) {
            case .allow:
                decisionHandler(.allow)
            case .external:
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
            }
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            let nsError = error as NSError
            guard !shouldIgnoreNavigationError(nsError) else { return }

            pendingRetryURL = retryURL(for: nsError)
            webView.loadHTMLString(networkErrorHTML(for: nsError), baseURL: nil)
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            if isHTTPURL(webView.url) {
                pendingRetryURL = nil
            }
        }

        // MARK: - WKUIDelegate

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            guard let url = navigationAction.request.url else { return nil }
            switch evaluateNavigationPolicy(for: url) {
            case .external:
                NSWorkspace.shared.open(url)
            case .allow:
                webView.load(URLRequest(url: url))
            }
            return nil
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping () -> Void
        ) {
            let alert = NSAlert()
            alert.messageText = message
            alert.addButton(withTitle: "确定")
            alert.runModal()
            completionHandler()
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping (Bool) -> Void
        ) {
            let alert = NSAlert()
            alert.messageText = message
            alert.addButton(withTitle: "确定")
            alert.addButton(withTitle: "取消")
            let response = alert.runModal()
            completionHandler(response == .alertFirstButtonReturn)
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptTextInputPanelWithPrompt prompt: String,
            defaultText: String?,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping (String?) -> Void
        ) {
            let alert = NSAlert()
            alert.messageText = prompt
            alert.addButton(withTitle: "确定")
            alert.addButton(withTitle: "取消")
            let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
            textField.stringValue = defaultText ?? ""
            alert.accessoryView = textField
            let response = alert.runModal()
            completionHandler(response == .alertFirstButtonReturn ? textField.stringValue : nil)
        }

        // MARK: - Navigation Commands

        private func observeNavigationCommands() {
            NotificationCenter.default.addObserver(
                self, selector: #selector(reload),
                name: .webViewReload, object: nil
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(goBack),
                name: .webViewGoBack, object: nil
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(goForward),
                name: .webViewGoForward, object: nil
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(handleUserAgentChanged),
                name: .userAgentChanged, object: nil
            )
        }

        @objc func reload() {
            guard let webView, webView.window?.isKeyWindow == true else { return }
            if let retryURL = pendingRetryURL, !isHTTPURL(webView.url) {
                webView.load(URLRequest(url: retryURL))
            } else {
                webView.reload()
            }
        }

        @objc func goBack() {
            guard let webView, webView.window?.isKeyWindow == true else { return }
            webView.goBack()
        }

        @objc func goForward() {
            guard let webView, webView.window?.isKeyWindow == true else { return }
            webView.goForward()
        }

        @objc func handleUserAgentChanged() {
            guard let webView else { return }
            webView.customUserAgent = customUserAgent
            webView.reload()
        }
    }
}
