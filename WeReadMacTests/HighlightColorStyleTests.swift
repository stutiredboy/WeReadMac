import XCTest
import CoreData
import SwiftUI
@testable import WeReadMac

final class HighlightColorStyleTests: XCTestCase {
    var store: NotesStore!
    var service: NotesCaptureService!

    override func setUp() {
        super.setUp()
        store = NotesStore(inMemory: true)
        service = NotesCaptureService(store: store)
    }

    override func tearDown() {
        service = nil
        store = nil
        super.tearDown()
    }

    func testProcessHighlightPersistsStyleAndColorStyle() {
        let expectation = expectation(description: "highlight persisted")
        let payload: [String: Any] = [
            "bookId": "B1",
            "chapterUid": 1,
            "range": "229-239",
            "markText": "测试文本",
            "style": 2,
            "colorStyle": 3
        ]
        service.processHighlight(payload: payload, rawMessage: ["body": payload])

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let request: NSFetchRequest<Highlight> = Highlight.fetchRequest()
            let h = try? self.store.viewContext.fetch(request).first
            XCTAssertNotNil(h)
            XCTAssertEqual(h?.styleRaw?.int16Value, 2)
            XCTAssertEqual(h?.colorStyle?.int16Value, 3)
            XCTAssertEqual(h?.highlightType, "wavy")
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    func testProcessUpdateHighlightUpdatesExistingRecord() {
        let expectation = expectation(description: "highlight updated")
        let addPayload: [String: Any] = [
            "bookId": "B2",
            "chapterUid": 1,
            "range": "229-239",
            "markText": "abc",
            "style": 2,
            "colorStyle": 3
        ]
        service.processHighlight(payload: addPayload, rawMessage: ["body": addPayload])

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let updatePayload: [String: Any] = [
                "bookmarkId": "B2_1_229-239",
                "style": 0,
                "colorStyle": 5
            ]
            self.service.processUpdateHighlight(payload: updatePayload)

            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let request: NSFetchRequest<Highlight> = Highlight.fetchRequest()
                request.predicate = NSPredicate(format: "highlightId == %@", "B2_1_229-239")
                let h = try? self.store.viewContext.fetch(request).first
                XCTAssertNotNil(h)
                XCTAssertEqual(h?.highlightType, "straight")
                XCTAssertEqual(h?.styleRaw?.int16Value, 0)
                XCTAssertEqual(h?.colorStyle?.int16Value, 5)
                expectation.fulfill()
            }
        }
        wait(for: [expectation], timeout: 5.0)
    }

    func testProcessHighlightWithoutColorFieldsLeavesNil() {
        let expectation = expectation(description: "no color fields")
        let payload: [String: Any] = [
            "bookId": "B3",
            "chapterUid": 1,
            "range": "0-10",
            "markText": "x"
        ]
        service.processHighlight(payload: payload, rawMessage: ["body": payload])

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let request: NSFetchRequest<Highlight> = Highlight.fetchRequest()
            let h = try? self.store.viewContext.fetch(request).first
            XCTAssertNotNil(h)
            XCTAssertNil(h?.colorStyle)
            XCTAssertNil(h?.styleRaw)
            XCTAssertEqual(h?.highlightType, "straight")
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    func testColorPaletteMapping() {
        XCTAssertNil(HighlightColorPalette.color(forColorStyle: nil))
        XCTAssertNil(HighlightColorPalette.color(forColorStyle: 99))
        XCTAssertNotNil(HighlightColorPalette.color(forColorStyle: 0))
        XCTAssertNotNil(HighlightColorPalette.color(forColorStyle: 5))
    }
}
