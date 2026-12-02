import XCTest

final class WorkbenchUITests: XCTestCase {
    func testCreatesProjectAndOpensEditorOffline() throws {
        let app = XCUIApplication()
        app.launch()
        let projects = app.buttons["projects"]
        XCTAssertTrue(projects.waitForExistence(timeout: 15))
        let name = "Smoke-" + String(UUID().uuidString.prefix(8))
        if !app.textFields["Project name"].exists { projects.tap() }
        let field = app.textFields["Project name"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(name)
        app.buttons["Create Project"].tap()

        let terminal = app.buttons["Terminal"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 20))
        XCTAssertTrue(NSPredicate(format: "exists == false").evaluate(with: app.staticTexts["Loading editor"]) ||
                      app.staticTexts["Loading editor"].waitForNonExistence(timeout: 30))
        terminal.tap()
        let command = app.webViews.firstMatch.descendants(matching: .any)
            .matching(identifier: "Terminal input").firstMatch
        XCTAssertTrue(command.waitForExistence(timeout: 30))
        command.tap()
        command.typeText("touch note.txt\n")
        terminal.tap()
        app.buttons["Files"].tap()
        let file = app.webViews.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "note.txt")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 10))
        file.tap()
        let editor = app.webViews.firstMatch
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)).tap()
        app.typeText("First line\nSecond line")
        app.buttons["Save File"].tap()

        terminal.tap()
        XCTAssertTrue(command.waitForExistence(timeout: 10))
        command.tap()
        command.typeText("grep -q 'Second line' note.txt && touch verified.txt\n")
        terminal.tap()
        app.buttons["Files"].tap()
        let verified = app.webViews.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "verified.txt")).firstMatch
        XCTAssertTrue(verified.waitForExistence(timeout: 10))
    }
}
