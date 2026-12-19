import Combine
import CoreData

@MainActor
final class NotesWindowModel: ObservableObject {
    @Published private(set) var results: [BookNotes] = []
    @Published private(set) var selectedBookId: String?
    @Published var searchText = "" {
        didSet {
            guard searchText != oldValue else { return }
            if searchDebounce == .zero || searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                refresh()
            } else {
                searchPending = true
            }
        }
    }
    @Published var pendingDeletion: NSManagedObjectID?
    @Published var deleteWarning: String?

    var selectedBook: BookNotes? { results.first { $0.id == selectedBookId } }

    private let store: NotesStore
    private let searchService: NotesSearchService
    private let deleteService: NotesDeleteService
    private let searchDebounce: DispatchQueue.SchedulerTimeType.Stride
    private var searchPending = false
    private var subscriptions = Set<AnyCancellable>()
    private var requestedBookId: String?

    init(store: NotesStore = .shared, deleteService: NotesDeleteService? = nil,
         searchDebounce: DispatchQueue.SchedulerTimeType.Stride = .milliseconds(150)) {
        self.store = store
        self.searchService = NotesSearchService(store: store)
        self.deleteService = deleteService ?? NotesDeleteService(store: store)
        self.searchDebounce = searchDebounce

        if searchDebounce != .zero {
            $searchText
                .removeDuplicates()
                .dropFirst()
                .debounce(for: searchDebounce, scheduler: DispatchQueue.main)
                .sink { [weak self] _ in
                    // Clearing the field or refreshing explicitly already consumed this input.
                    guard let self, self.searchPending else { return }
                    self.refresh()
                }
                .store(in: &subscriptions)
        }

        // Object changes include edits on the view context. Merge IDs also cover background
        // updates to objects that no window has registered (e.g. a new search match).
        let center = NotificationCenter.default
        let context = store.viewContext
        center.publisher(for: .NSManagedObjectContextObjectsDidChange, object: context)
            .merge(with: center.publisher(for: NSManagedObjectContext.didMergeChangesObjectIDsNotification,
                                          object: context))
            .map { _ in () }
            .throttle(for: .milliseconds(150), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] in
                // A pending search will include the merged changes when it runs.
                guard let self, !self.searchPending else { return }
                self.refresh()
            }
            .store(in: &subscriptions)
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
        searchPending = false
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
