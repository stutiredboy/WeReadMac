import Foundation

let weReadHomeURL = URL(string: "https://weread.qq.com")!

func normalizedReaderPath(_ path: String?) -> String? {
    let prefix = "/web/reader/"
    guard let path, path.hasPrefix(prefix) else { return nil }
    // The bridge sends location.pathname. Accept a single opaque book hash only.
    let hash = path.dropFirst(prefix.count)
    guard !hash.isEmpty, hash.allSatisfy({
        $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
    }) else { return nil }
    return path
}

func readerPath(for url: URL?) -> String? {
    guard let url, url.scheme == "https", let host = url.host?.lowercased(),
          host == "weread.qq.com" || host.hasSuffix(".weread.qq.com") else { return nil }
    return normalizedReaderPath(url.path(percentEncoded: true))
}

func weReadReaderURL(for path: String?) -> URL? {
    guard let path = normalizedReaderPath(path),
          let url = URL(string: path, relativeTo: weReadHomeURL)?.absoluteURL,
          evaluateNavigationPolicy(for: url) == .allow else { return nil }
    return url
}

enum NavigationPolicy: Equatable {
    case allow
    case external
}

func evaluateNavigationPolicy(for url: URL) -> NavigationPolicy {
    guard let host = url.host?.lowercased() else { return .allow }

    // Allow weread and related qq.com domains (covers WeChat OAuth login flow)
    if host == "weread.qq.com" || host.hasSuffix(".weread.qq.com") {
        return .allow
    }
    if host.hasSuffix(".qq.com") {
        return .allow
    }

    return .external
}
