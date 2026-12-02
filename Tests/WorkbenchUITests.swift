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
        let command = app.textFields["terminal-command"]
        XCTAssertTrue(command.waitForExistence(timeout: 10))
        command.tap()
        command.typeText("touch note.txt\n")
        XCTAssertTrue(app.staticTexts["$ touch note.txt"].waitForExistence(timeout: 10))
        app.buttons["Done"].tap()
        app.buttons["Files"].tap()
        XCTAssertTrue(app.webViews.staticTexts["note.txt"].firstMatch.waitForExistence(timeout: 10) ||
                      app.webViews.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "note.txt"))
                          .firstMatch.waitForExistence(timeout: 3))
    }
}
