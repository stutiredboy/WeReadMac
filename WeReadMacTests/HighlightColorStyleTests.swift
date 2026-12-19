import XCTest
import CoreData
import SwiftUI
@testable import WeReadMac

final class NoteKeywordHighlightTests: XCTestCase {
    private func marked(_ text: String, opacity: Double) -> AttributedString {
        var result = AttributedString(text)
        result.backgroundColor = Color.yellow.opacity(opacity)
        return result
    }

    func testChineseMatchesAreNonOverlappingAndOnlyChangeBackground() {
        let result = highlightedAttributedText("📖哈哈哈，哈哈！", keyword: " 哈哈\n", colorScheme: .light)
        let match = marked("哈哈", opacity: 0.45)
        XCTAssertEqual(result, AttributedString("📖") + match + AttributedString("哈，") + match + AttributedString("！"))
    }

    func testCaseAndDiacriticsAreIgnoredWithoutChangingOriginalText() {
        let decomposed = "re\u{301}sume\u{301}"
        let result = highlightedAttributedText("Résumé / \(decomposed) / RESUME", keyword: "resume", colorScheme: .dark)
        let separator = AttributedString(" / ")
        XCTAssertEqual(result, marked("Résumé", opacity: 0.32) + separator
            + marked(decomposed, opacity: 0.32) + separator + marked("RESUME", opacity: 0.32))
    }

    func testEmptyBlankAndMissingKeywordsLeaveTextUnstyled() {
        let text = "原文 *Swift*  \n"
        for keyword in ["", "  \n", "　", "missing"] {
            XCTAssertEqual(highlightedAttributedText(text, keyword: keyword, colorScheme: .light),
                           AttributedString(text))
        }
    }
}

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

    func testInkContrastAndMarkerOpacityInBothAppearances() throws {
        func linear(_ channel: CGFloat) -> CGFloat {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }

        for scheme in [ColorScheme.light, .dark] {
            for style in Int16(1)...5 {
                let description = "colorStyle \(style), \(scheme)"
                let ink = try XCTUnwrap(HighlightColorPalette.foregroundColor(forColorStyle: style, colorScheme: scheme))
                let color = try XCTUnwrap(NSColor(ink).usingColorSpace(.sRGB))
                let luminance = 0.2126 * linear(color.redComponent)
                    + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
                XCTAssertEqual(color.alphaComponent, 1, description)
                if scheme == .light {
                    XCTAssertGreaterThanOrEqual(1.05 / (luminance + 0.05), 4.5, description)
                } else {
                    // Use #333333 to cover lighter dark surfaces as well as the #1E1E1E list.
                    XCTAssertGreaterThanOrEqual((luminance + 0.05) / (linear(0x33 / 255) + 0.05), 6, description)
                }

                let marker = try XCTUnwrap(HighlightColorPalette.markerBackgroundColor(
                    forColorStyle: style, colorScheme: scheme
                ))
                let background = try XCTUnwrap(NSColor(marker).usingColorSpace(.sRGB))
                let original = try XCTUnwrap(HighlightColorPalette.color(forColorStyle: style))
                let swatch = try XCTUnwrap(NSColor(original).usingColorSpace(.sRGB))
                XCTAssertEqual(background.alphaComponent, scheme == .light ? 0.24 : 0.30, accuracy: 0.001, description)
                XCTAssertEqual(background.redComponent, swatch.redComponent, accuracy: 0.001, description)
                XCTAssertEqual(background.greenComponent, swatch.greenComponent, accuracy: 0.001, description)
                XCTAssertEqual(background.blueComponent, swatch.blueComponent, accuracy: 0.001, description)
            }
        }
    }

    func testUncoloredHistoricalNotesKeepSystemAppearance() {
        for style: Int16? in [nil, 0, -1, 6, 99] {
            for scheme in [ColorScheme.light, .dark] {
                XCTAssertNil(HighlightColorPalette.foregroundColor(forColorStyle: style, colorScheme: scheme))
                XCTAssertNil(HighlightColorPalette.markerBackgroundColor(forColorStyle: style, colorScheme: scheme))
            }
        }
    }

    func testColorNamesMapping() {
        XCTAssertEqual(HighlightColorPalette.name(forColorStyle: 1), "红色")
        XCTAssertEqual(HighlightColorPalette.name(forColorStyle: 2), "紫色")
        XCTAssertEqual(HighlightColorPalette.name(forColorStyle: 3), "蓝色")
        XCTAssertEqual(HighlightColorPalette.name(forColorStyle: 4), "绿色")
        XCTAssertEqual(HighlightColorPalette.name(forColorStyle: 5), "黄色")
        for style: Int16? in [nil, 0, -1, 6, 99] {
            XCTAssertNil(HighlightColorPalette.name(forColorStyle: style))
        }
    }
}
