import Combine
import CoreData

// SwiftUI can keep an old row alive while diffing a list or presenting an alert.
// Copy display values on the view context and resolve IDs again only for actions.
struct BookNotes: Identifiable {
    struct HighlightItem: Identifiable {
        let id: NSManagedObjectID
        let text: String
        let highlightType: String?
        let colorStyle: Int16?
        let chapterTitle: String?
        let createdAt: Date?
    }

    struct ThoughtItem: Identifiable {
        let id: NSManagedObjectID
        let thoughtText: String
        let passageText: String?
        let chapterTitle: String?
        let createdAt: Date?
    }

    let id: String
    let title: String
    let author: String
    let highlights: [HighlightItem]
    let thoughts: [ThoughtItem]
    var totalCount: Int { highlights.count + thoughts.count }

    init(_ result: BookSearchResult) {
        id = result.id
        title = result.book.displayTitle
        author = result.book.displayAuthor
        highlights = result.highlights.map {
            HighlightItem(id: $0.objectID, text: $0.text ?? "", highlightType: $0.highlightType,
                          colorStyle: $0.colorStyle?.int16Value, chapterTitle: $0.chapterTitle, createdAt: $0.createdAt)
        }
        thoughts = result.thoughts.map {
            ThoughtItem(id: $0.objectID, thoughtText: $0.thoughtText ?? "", passageText: $0.passageText,
                        chapterTitle: $0.chapterTitle, createdAt: $0.createdAt)
        }
    }
}

@MainActor
final class NotesWindowModel: ObservableObject {
    @Published private(set) var results: [BookNotes] = []
    @Published private(set) var selectedBookId: String?
    @Published var searchText = "" {
        didSet { refresh() }
    }
    @Published var pendingDeletion: NSManagedObjectID?
    @Published var deleteWarning: String?

    var selectedBook: BookNotes? { results.first { $0.id == selectedBookId } }

    private let store: NotesStore
    private let searchService: NotesSearchService
    private let deleteService: NotesDeleteService
    private var changes: AnyCancellable?
    private var requestedBookId: String?

    init(store: NotesStore = .shared, deleteService: NotesDeleteService? = nil) {
        self.store = store
        self.searchService = NotesSearchService(store: store)
        self.deleteService = deleteService ?? NotesDeleteService(store: store)

        // Object changes include edits on the view context. Merge IDs also cover background
        // updates to objects that no window has registered (e.g. a new search match).
        let center = NotificationCenter.default
        let context = store.viewContext
        changes = center.publisher(for: .NSManagedObjectContextObjectsDidChange, object: context)
            .merge(with: center.publisher(for: NSManagedObjectContext.didMergeChangesObjectIDsNotification,
                                          object: context))
            .map { _ in () }
            .throttle(for: .milliseconds(150), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] in self?.refresh() }
    }

    func open(bookId: String?) {
        requestedBookId = bookId
        selectedBookId = nil
        refresh()
    }

    func selectBook(_ id: String?) {
        guard let id, results.contains(where: { $0.id == id }) else { return }
        requestedBookId = nil
        selectedBookId = id
    }

    func refresh() {
        results = searchService.search(keyword: searchText).map(BookNotes.init)
        // A click can precede the first bookmark merge. Honor it once, unless the user
        // has since selected another book. Ordinary refreshes preserve manual selection.
        if let requestedBookId, results.contains(where: { $0.id == requestedBookId }) {
            selectBook(requestedBookId)
        } else if selectedBook == nil {
            selectedBookId = results.first?.id
        }
        if let id = pendingDeletion, !results.contains(where: { book in
            book.highlights.contains { $0.id == id } || book.thoughts.contains { $0.id == id }
        }) {
            pendingDeletion = nil
        }
    }

    func booksForExport(bookId: String?) -> [Book] {
        searchService.allNotes().filter { bookId == nil || $0.id == bookId }.map(\.book)
    }

    func delete(_ id: NSManagedObjectID) {
        deleteWarning = nil
        guard let note = try? store.viewContext.existingObject(with: id), !note.isDeleted else {
            refresh()
            return
        }
        if let highlight = note as? Highlight, !highlight.serverDeleted {
            deleteService.deleteHighlight(highlight, completion: handleDeleteResult)
        } else if let thought = note as? Thought, !thought.serverDeleted {
            deleteService.deleteThought(thought, completion: handleDeleteResult)
        }
    }

    private func handleDeleteResult(_ result: NotesDeleteResult) {
        switch result {
        case .deletedBoth:
            break
        case .deletedLocallyOnly(let reason):
            deleteWarning = "已从本地移除，但未能确认微信读书已同步删除。\(reason)"
        case .failedLocally:
            deleteWarning = "本地删除失败，未向微信读书发送删除请求。请重试。"
        }
    }
}
