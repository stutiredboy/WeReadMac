import XCTest
import CoreData
@testable import WeReadMac

final class NotesStoreTests: XCTestCase {
    var store: NotesStore!

    override func setUp() {
        super.setUp()
        store = NotesStore(inMemory: true)
    }

    override func tearDown() {
        store = nil
        super.tearDown()
    }

    func testContainerLoads() {
        XCTAssertNotNil(store.container.persistentStoreCoordinator.persistentStores.first)
        XCTAssertEqual(NotesStore.shared.container.persistentStoreCoordinator.persistentStores.first?.type, NSInMemoryStoreType)
    }

    func testMigratingPreviousSQLiteStorePreservesBookAndNotes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("NotesModel.sqlite")

        try autoreleasepool {
            let bundle = try XCTUnwrap(Bundle.main.url(forResource: "NotesModel", withExtension: "momd"))
            let oldModel = try XCTUnwrap(NSManagedObjectModel(contentsOf: bundle.appendingPathComponent("NotesModelV1.mom")))
            XCTAssertNil(oldModel.entitiesByName["Book"]?.attributesByName["readerPath"])
            let coordinator = NSPersistentStoreCoordinator(managedObjectModel: oldModel)
            let oldStore = try coordinator.addPersistentStore(type: .sqlite, at: url)
            let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
            context.persistentStoreCoordinator = coordinator
            let book = NSEntityDescription.insertNewObject(forEntityName: "Book", into: context)
            book.setValue("old", forKey: "bookId")
            book.setValue("旧书", forKey: "title")
            book.setValue(Date(), forKey: "createdAt")
            book.setValue(Date(), forKey: "updatedAt")
            let note = NSEntityDescription.insertNewObject(forEntityName: "Highlight", into: context)
            note.setValue("h", forKey: "highlightId")
            note.setValue("旧笔记", forKey: "text")
            note.setValue(Date(), forKey: "createdAt")
            note.setValue(Date(), forKey: "capturedAt")
            note.setValue(book, forKey: "book")
            try context.save()
            try coordinator.remove(oldStore)
        }

        let migrated = NotesStore(storeURL: url)
        let coordinator = migrated.container.persistentStoreCoordinator
        let migratedStore = try XCTUnwrap(coordinator.persistentStore(for: url))
        defer { try? coordinator.remove(migratedStore) }
        let book = try XCTUnwrap(migrated.viewContext.fetch(Book.fetchRequest()).first)
        XCTAssertEqual(book.title, "旧书")
        XCTAssertEqual(book.visibleHighlights.first?.text, "旧笔记")
        XCTAssertNil(book.readerPath)
        book.readerPath = "/web/reader/abc123"
        try migrated.viewContext.save()
        migrated.viewContext.reset()
        XCTAssertEqual(try migrated.viewContext.fetch(Book.fetchRequest()).first?.readerPath, "/web/reader/abc123")
    }

    func testStoresShareModelButKeepSeparatePersistentStores() {
        let second = NotesStore(inMemory: true)
        XCTAssertTrue(store.container.managedObjectModel === second.container.managedObjectModel)
        XCTAssertFalse(store.container.persistentStoreCoordinator === second.container.persistentStoreCoordinator)
    }

    func testViewContextIsAvailable() {
        XCTAssertNotNil(store.viewContext)
    }

    func testBackgroundContextIsDifferentFromViewContext() {
        let bgContext = store.newBackgroundContext()
        XCTAssertNotEqual(bgContext, store.viewContext)
    }

    func testSaveBookToContext() {
        let context = store.viewContext
        let book = Book(context: context)
        book.bookId = "test-book-1"
        book.title = "Test Book"
        book.author = "Test Author"
        book.createdAt = Date()
        book.updatedAt = Date()

        store.saveContext(context)

        let request: NSFetchRequest<Book> = Book.fetchRequest()
        request.predicate = NSPredicate(format: "bookId == %@", "test-book-1")
        let results = try? context.fetch(request)
        XCTAssertEqual(results?.count, 1)
        XCTAssertEqual(results?.first?.title, "Test Book")
    }

    func testBookDisplayNamesHandleMissingBlankAndNormalValues() {
        let book = Book(context: store.viewContext)
        for value in [nil, "", " \n\t　"] as [String?] {
            book.title = value
            book.author = value
            XCTAssertEqual(book.displayTitle, "未知书籍")
            XCTAssertEqual(book.displayAuthor, "未知作者")
        }
        book.title = "Swift Programming"
        book.author = "Apple Developer"
        XCTAssertEqual(book.displayTitle, "Swift Programming")
        XCTAssertEqual(book.displayAuthor, "Apple Developer")
        book.title = " 书名 \n"
        book.author = "\n 作者 "
        XCTAssertEqual(book.displayTitle, "书名")
        XCTAssertEqual(book.displayAuthor, "作者")
    }

    func testSaveHighlightWithBookRelationship() {
        let context = store.viewContext
        let book = Book(context: context)
        book.bookId = "test-book-2"
        book.title = "Book Two"
        book.author = "Author Two"
        book.createdAt = Date()
        book.updatedAt = Date()

        let highlight = Highlight(context: context)
        highlight.highlightId = "h1"
        highlight.text = "highlighted text"
        highlight.highlightType = "marker"
        highlight.createdAt = Date()
        highlight.capturedAt = Date()
        highlight.serverDeleted = false
        highlight.book = book

        store.saveContext(context)

        let request: NSFetchRequest<Highlight> = Highlight.fetchRequest()
        request.predicate = NSPredicate(format: "highlightId == %@", "h1")
        let results = try? context.fetch(request)
        XCTAssertEqual(results?.count, 1)
        XCTAssertEqual(results?.first?.book?.bookId, "test-book-2")
    }

    func testSaveThoughtWithBookRelationship() {
        let context = store.viewContext
        let book = Book(context: context)
        book.bookId = "test-book-3"
        book.title = "Book Three"
        book.author = "Author Three"
        book.createdAt = Date()
        book.updatedAt = Date()

        let thought = Thought(context: context)
        thought.thoughtId = "t1"
        thought.thoughtText = "my thought"
        thought.passageText = "the passage"
        thought.createdAt = Date()
        thought.capturedAt = Date()
        thought.serverDeleted = false
        thought.book = book

        store.saveContext(context)

        let request: NSFetchRequest<Thought> = Thought.fetchRequest()
        request.predicate = NSPredicate(format: "thoughtId == %@", "t1")
        let results = try? context.fetch(request)
        XCTAssertEqual(results?.count, 1)
        XCTAssertEqual(results?.first?.book?.bookId, "test-book-3")
    }

    func testBackgroundContextSaveMergesToViewContext() {
        let expectation = expectation(description: "Background save merges")
        let bgContext = store.newBackgroundContext()

        bgContext.perform {
            let book = Book(context: bgContext)
            book.bookId = "bg-book"
            book.title = "Background Book"
            book.author = "BG Author"
            book.createdAt = Date()
            book.updatedAt = Date()
            self.store.saveContext(bgContext)

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                let request: NSFetchRequest<Book> = Book.fetchRequest()
                request.predicate = NSPredicate(format: "bookId == %@", "bg-book")
                let results = try? self.store.viewContext.fetch(request)
                XCTAssertEqual(results?.count, 1)
                expectation.fulfill()
            }
        }

        wait(for: [expectation], timeout: 3.0)
    }

    func testSaveContextWithNoChangesDoesNotThrow() {
        let context = store.viewContext
        // No changes made
        store.saveContext(context)
        // Should not throw or cause issues
    }
}
