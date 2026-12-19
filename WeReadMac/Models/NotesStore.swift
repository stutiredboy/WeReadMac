import CoreData
import os

extension Book {
    var displayTitle: String { Self.nonBlank(title) ?? "未知书籍" }
    var displayAuthor: String { Self.nonBlank(author) ?? "未知作者" }

    private static func nonBlank(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    func fillMissingMetadata(title: String?, author: String?) {
        if Self.nonBlank(self.title) == nil, let title = Self.nonBlank(title) { self.title = title }
        if Self.nonBlank(self.author) == nil, let author = Self.nonBlank(author) { self.author = author }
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

        container.loadPersistentStores { _, error in
            if let error = error as NSError? {
                self.logger.error("CoreData store failed to load: \(error.localizedDescription)")
            }
        }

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
