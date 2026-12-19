import XCTest

final class LaunchTests: XCTestCase {

    func testAppLaunches() throws {
        let app = XCUIApplication()
        app.launch()

        // Verify the main window exists
        XCTAssertTrue(app.windows.count > 0, "App should have at least one window")
    }

    func testNotesSearchKeyboardFocus() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()

        app.typeKey("n", modifierFlags: [.command, .shift])
        let field = app.windows["notes-search"].textFields["搜索笔记、章节或书名"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))

        // Send keys to the app so the test never focuses the field for us.
        app.typeText("123")
        XCTAssertEqual(field.value as? String, "123")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertEqual(field.value as? String, "")

        app.typeKey(.tab, modifierFlags: [])
        app.typeKey("f", modifierFlags: .command)
        app.typeText("456")
        XCTAssertEqual(field.value as? String, "456")
    }
}
