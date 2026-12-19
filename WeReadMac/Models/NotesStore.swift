import CoreData
import os

extension Book {
    static let unknownTitle = "未知书籍"
    static let unknownAuthor = "未知作者"
    var displayTitle: String { Self.nonBlank(title) ?? Self.unknownTitle }
    var displayAuthor: String { Self.nonBlank(author) ?? Self.unknownAuthor }

    private static func nonBlank(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    func fillMissingMetadata(title: String?, author: String?, coverURL: String? = nil) {
        if Self.nonBlank(self.title) == nil, let title = Self.nonBlank(title) { self.title = title }
        if Self.nonBlank(self.author) == nil, let author = Self.nonBlank(author) { self.author = author }
        if Self.nonBlank(self.coverURL) == nil, let coverURL = Self.nonBlank(coverURL) { self.coverURL = coverURL }
    }

    // Browsing, blank searches and both export formats must agree on visible notes.
    var visibleHighlights: [Highlight] {
        (highlights?.allObjects as? [Highlight] ?? [])
            .filter { !$0.isDeleted && !$0.serverDeleted }
            .sorted { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) }
    }

    var visibleThoughts: [Thought] {
        (thoughts?.allObjects as? [Thought] ?? [])
            .filter { !$0.isDeleted && !$0.serverDeleted }
            .sorted { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) }
    }
}

final class NotesStore {
    // The hosted unit tests also launch the SwiftUI app. Never migrate the user's
    // on-disk library just by running the test suite.
    static let shared = NotesStore(inMemory: NSClassFromString("XCTestCase") != nil)

    // Core Data resolves +entity by subclass across all loaded models.
    private static let sharedModel: NSManagedObjectModel = {
        guard let modelURL = Bundle.main.url(forResource: "NotesModel", withExtension: "momd"),
              let model = NSManagedObjectModel(contentsOf: modelURL) else {
            fatalError("Failed to load NotesModel.xcdatamodeld")
        }
        return model
    }()

    private let logger = Logger(subsystem: "com.wereadmac.app", category: "NotesStore")

    let container: NSPersistentContainer
    // Serialize imports with reader captures. reviewId can identify a thought
    // even when its unique Core Data key (thoughtId) is different.
    let writeContext: NSManagedObjectContext

    var viewContext: NSManagedObjectContext {
        container.viewContext
    }

    init(inMemory: Bool = false, storeURL: URL? = nil) {
        container = NSPersistentContainer(name: "NotesModel", managedObjectModel: Self.sharedModel)

        if inMemory {
            let description = NSPersistentStoreDescription()
            description.type = NSInMemoryStoreType
            container.persistentStoreDescriptions = [description]
        } else {
            if let description = container.persistentStoreDescriptions.first {
                if let storeURL { description.url = storeURL }
                // On macOS, data protection is provided by the app sandbox and
                // optional FileVault. We store in Application Support within the
                // sandboxed container, which is the standard secure location.
                description.shouldMigrateStoreAutomatically = true
                description.shouldInferMappingModelAutomatically = true
            }
        }

        container.loadPersistentStores { [logger] _, error in
            if let error = error as NSError? {
                logger.error("CoreData store failed to load: \(error.localizedDescription)")
            }
        }

        writeContext = container.newBackgroundContext()
        writeContext.automaticallyMergesChangesFromParent = true
        writeContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        container.viewContext.automaticallyMergesChangesFromParent = true
        container.viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
    }

    func newBackgroundContext() -> NSManagedObjectContext {
        let context = container.newBackgroundContext()
        context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        return context
    }

    func saveContext(_ context: NSManagedObjectContext) {
        guard context.hasChanges else { return }
        do {
            try context.save()
        } catch {
            logger.error("Failed to save context: \(error.localizedDescription)")
        }
    }
}
