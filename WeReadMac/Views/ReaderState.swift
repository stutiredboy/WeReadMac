import Foundation

@MainActor
final class ReaderState: ObservableObject {
    @Published private(set) var isReaderView: Bool = false
    @Published private(set) var currentBookId: String?
    private var readerPath: String?

    func update(from url: URL?) {
        let host = url?.host?.lowercased() ?? ""
        let next = (host == "weread.qq.com" || host.hasSuffix(".weread.qq.com"))
            && (url?.path.hasPrefix("/web/reader/") ?? false)
        let path = next ? url?.path(percentEncoded: true) : nil
        if path != readerPath {
            readerPath = path
            currentBookId = nil
        }
        if next != isReaderView {
            isReaderView = next
        }
    }

    func recordBook(_ bookId: String, from path: String?) {
        // An earlier page's delayed response can still be saved, but must not redirect this reader.
        guard let readerPath, path == readerPath, !bookId.isEmpty, currentBookId != bookId else { return }
        currentBookId = bookId
    }
}
