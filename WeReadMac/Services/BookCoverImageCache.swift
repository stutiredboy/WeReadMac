import AppKit

@MainActor
final class BookCoverImageCache {
    static let shared = BookCoverImageCache()

    typealias FetchData = @MainActor (URL) async throws -> Data

    private let fetchData: FetchData
    private let images = NSCache<NSURL, NSImage>()
    private var inFlight: [URL: Task<Void, Never>] = [:]

    init(fetchData: @escaping FetchData = { url in
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        return data
    }) {
        self.fetchData = fetchData
        images.countLimit = 100
    }

    func cachedImage(for url: URL) -> NSImage? {
        images.object(forKey: url as NSURL)
    }

    func image(for url: URL) async -> NSImage? {
        if let image = cachedImage(for: url) { return image }

        // A disappearing sidebar row must not cancel a load shared with the detail pane.
        if inFlight[url] == nil {
            inFlight[url] = Task {
                defer { inFlight[url] = nil }
                guard let data = try? await fetchData(url),
                      let image = NSImage(data: data), image.isValid else { return }
                images.setObject(image, forKey: url as NSURL)
            }
        }
        await inFlight[url]?.value
        return cachedImage(for: url)
    }
}
