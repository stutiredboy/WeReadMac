import Foundation

@MainActor
final class ReaderState: ObservableObject {
    @Published private(set) var isReaderView: Bool = false
    @Published private(set) var currentBookId: String?
    @Published private(set) var currentBookTitle: String?
    private var currentPath: String?

    var windowTitle: String {
        guard isReaderView, let currentBookTitle else { return "WeReadMac" }
        return currentBookTitle
    }

    func update(from url: URL?) {
        let path = readerPath(for: url)
        guard path != currentPath else { return }
        currentPath = path
        currentBookId = nil
        currentBookTitle = nil
        isReaderView = path != nil
    }

    func recordBook(_ bookId: String, from path: String?, title: String? = nil) {
        // An earlier page's delayed response can still be saved, but must not redirect this reader.
        guard let currentPath, path == currentPath, !bookId.isEmpty else { return }
        if currentBookId != bookId {
            currentBookId = bookId
            currentBookTitle = nil
        }
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty, title != currentBookTitle {
            currentBookTitle = title
        }
    }
}
