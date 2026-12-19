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

    @MainActor
    private func savedHighlight() async throws -> Highlight {
        await service.waitForPendingWrites()
        let highlights = try store.viewContext.fetch(Highlight.fetchRequest())
        XCTAssertEqual(highlights.count, 1)
        return try XCTUnwrap(highlights.first)
    }

    @MainActor
    func testProcessHighlightPersistsStyleAndColorStyle() async throws {
        let payload: [String: Any] = [
            "bookId": "B1", "chapterUid": 1, "range": "229-239",
            "markText": "测试文本", "style": NSNumber(value: 2), "colorStyle": 3
        ]
        service.processHighlight(payload: payload, rawMessage: ["body": payload])

        let h = try await savedHighlight()
        XCTAssertEqual(h.styleRaw?.int16Value, 2)
        XCTAssertEqual(h.colorStyle?.int16Value, 3)
        XCTAssertEqual(h.highlightType, "wavy")
    }

    @MainActor
    func testProcessUpdateHighlightUpdatesExistingRecord() async throws {
        let payload: [String: Any] = [
            "bookId": "B2", "chapterUid": 1, "range": "229-239",
            "markText": "abc", "style": 2, "colorStyle": 3
        ]
        service.processHighlight(payload: payload, rawMessage: ["body": payload])
        service.processUpdateHighlight(payload: [
            "bookmarkId": "B2_1_229-239", "style": 0, "colorStyle": NSNumber(value: 5)
        ])

        let h = try await savedHighlight()
        XCTAssertEqual(h.highlightId, "B2_1_229-239")
        XCTAssertEqual(h.highlightType, "straight")
        XCTAssertEqual(h.styleRaw?.int16Value, 0)
        XCTAssertEqual(h.colorStyle?.int16Value, 5)
    }

    @MainActor
    func testPartialUpdatesUseServerIdAndIgnoreInvalidNumbers() async throws {
        service.processHighlight(payload: [
            "bookId": "B4", "bookmarkId": "server-id", "chapterUid": 1, "range": "0-10",
            "markText": "x", "style": 1, "colorStyle": 3
        ], rawMessage: [:])
        service.processUpdateHighlight(payload: ["bookmarkId": "server-id", "colorStyle": 4])
        service.processUpdateHighlight(payload: ["bookmarkId": "server-id", "style": false, "colorStyle": 65537])
        service.processUpdateHighlight(payload: ["bookmarkId": "server-id", "style": 2.5, "colorStyle": NSNull()])

        let h = try await savedHighlight()
        XCTAssertEqual(h.highlightId, "server-id")
        XCTAssertEqual(h.highlightType, "marker")
        XCTAssertEqual(h.styleRaw?.int16Value, 1)
        XCTAssertEqual(h.colorStyle?.int16Value, 4)
    }

    @MainActor
    func testProcessHighlightWithoutColorFieldsLeavesNil() async throws {
        let payload: [String: Any] = [
            "bookId": "B3", "chapterUid": 1, "range": "0-10", "markText": "x"
        ]
        service.processHighlight(payload: payload, rawMessage: ["body": payload])

        let h = try await savedHighlight()
        XCTAssertNil(h.colorStyle)
        XCTAssertNil(h.styleRaw)
        XCTAssertEqual(h.highlightType, "straight")
    }

    func testColorPaletteMapping() {
        XCTAssertNil(HighlightColorPalette.color(forColorStyle: nil))
        XCTAssertNil(HighlightColorPalette.color(forColorStyle: 99))
        XCTAssertNil(HighlightColorPalette.color(forColorStyle: 0))
        for colorStyle in Int16(1)...5 {
            XCTAssertNotNil(HighlightColorPalette.color(forColorStyle: colorStyle), "colorStyle \(colorStyle)")
        }
    }
}
