import Foundation

func escapeHTML(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;", options: .literal)
        .replacingOccurrences(of: "<", with: "&lt;", options: .literal)
        .replacingOccurrences(of: ">", with: "&gt;", options: .literal)
        .replacingOccurrences(of: "\"", with: "&quot;", options: .literal)
        .replacingOccurrences(of: "'", with: "&#39;", options: .literal)
}

func isHTTPURL(_ url: URL?) -> Bool {
    guard let url, url.host?.isEmpty == false, let scheme = url.scheme?.lowercased() else { return false }
    return scheme == "https" || scheme == "http"
}

func retryURL(for error: NSError) -> URL {
    // Hostless schemes (including about:blank) can navigate, but are not retry targets.
    guard let url = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL,
          isHTTPURL(url), evaluateNavigationPolicy(for: url) == .allow else {
        return weReadHomeURL
    }
    return url
}

func networkErrorHTML(for error: NSError) -> String {
    let message = escapeHTML(error.localizedDescription)
    let href = escapeHTML(retryURL(for: error).absoluteString)
    return """
        <!doctype html>
        <html lang="zh-CN">
        <head>
          <meta charset="utf-8">
          <meta name="color-scheme" content="light dark">
          <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'">
          <title>无法连接到微信读书</title>
          <style>
            body {
              margin: 0; min-height: 100vh; box-sizing: border-box; padding: 32px;
              display: grid; place-items: center; text-align: center;
              font: 15px/1.6 -apple-system, sans-serif; background: #fff; color: #48484a;
            }
            main { max-width: 28em; min-width: 0; overflow-wrap: anywhere; }
            h1 { margin: 0; font-size: 22px; font-weight: 600; }
            p { margin: 10px 0 24px; }
            a {
              display: inline-block; padding: 8px 24px; border-radius: 10px;
              color: #0062cc; background: #e8f2ff; font-weight: 600; text-decoration: none;
            }
            a:hover { text-decoration: underline; }
            a:focus-visible { outline: 2px solid currentColor; outline-offset: 3px; }
            @media (prefers-color-scheme: dark) {
              body { background: #1e1e1e; color: #d1d1d6; }
              a { color: #4da3ff; background: #182f47; }
            }
          </style>
        </head>
        <body>
          <main>
            <h1>无法连接到微信读书</h1>
            <p>\(message)</p>
            <a href="\(href)">点击重试</a>
          </main>
        </body>
        </html>
        """
}
