import XCTest

final class TabShellUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testEachTabOpensItsScreen() throws {
        let app = XCUIApplication()
        app.launch()

        for title in ["Today", "Progress", "Health", "Profile"] {
            let tabButton = app.tabBars.buttons[title]
            XCTAssertTrue(tabButton.waitForExistence(timeout: 5), "Missing tab: \(title)")
            tabButton.tap()
            XCTAssertTrue(
                app.navigationBars[title].waitForExistence(timeout: 5),
                "The \(title) tab did not show its screen"
            )
        }
    }
}
