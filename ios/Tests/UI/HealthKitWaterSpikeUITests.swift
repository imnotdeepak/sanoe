import XCTest

/// P0.6 spike on the simulator: drives the debug HealthKit water screen through access, export, edit,
/// stale resave, delete and import, and records each result as an attachment for the test report.
final class HealthKitWaterSpikeUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testWaterExportEditDeleteAndImport() throws {
        let app = XCUIApplication()
        app.launch()

        app.tabBars.buttons["Profile"].tap()
        let link = app.buttons["HealthKit water test"]
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()

        tap("p06.requestAccess", in: app)
        grantWaterAccessIfAsked(app)
        let access = waitForResult(containing: "Write access", in: app)
        record(access, named: "1-access")
        XCTAssertTrue(access.contains("Write access: authorized"), access)

        tap("p06.log", in: app)
        let logged = waitForResult(containing: "Logged 250 ml", in: app)
        record(logged, named: "2-log")
        XCTAssertTrue(logged.contains("Health has 1 sample for this entry (250 ml, version 1)"), logged)

        tap("p06.edit", in: app)
        let edited = waitForResult(containing: "Edited to 400 ml", in: app)
        record(edited, named: "3-edit")
        XCTAssertTrue(edited.contains("Health has 1 sample for this entry (400 ml, version 2)"), edited)

        tap("p06.stale", in: app)
        let stale = waitForResult(containing: "Resaved revision 1", in: app)
        record(stale, named: "4-stale-resave")
        XCTAssertTrue(stale.contains("(400 ml, version 2)"), "A stale revision must not replace a newer one: \(stale)")

        tap("p06.delete", in: app)
        let deleted = waitForResult(containing: "Deleted", in: app)
        record(deleted, named: "5-delete")
        XCTAssertTrue(deleted.contains("Health has 0 samples for this entry"), deleted)

        tap("p06.resetAnchor", in: app)
        tap("p06.import", in: app)
        let imported = waitForResult(containing: "Imported", in: app)
        record(imported, named: "6-import")
        XCTAssertTrue(imported.contains("Imported 0 sample(s) from other sources"), imported)
    }

    @MainActor
    private func tap(_ identifier: String, in app: XCUIApplication) {
        let button = app.buttons[identifier]
        if !button.waitForExistence(timeout: 5) || !button.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(button.waitForExistence(timeout: 5), "Missing button \(identifier)")
        button.tap()
    }

    /// The HealthKit sheet appears only on the first request for this simulator and app.
    ///
    /// Up to iOS 26 its "Turn On All" cell and bottom "Allow" button carry accessibility identifiers. iOS 27.0
    /// changes it (seen on an iPhone 17 simulator at the default text size):
    /// - The cell reads "Select All" but keeps its identifier.
    /// - "Allow" is plain text at the end of the scrolling sheet. XCTest sometimes lists it, with a frame
    ///   above the screen, and sometimes not at all, so the test scrolls to the end and taps where it sits.
    /// - A second page asks how much past data to share, with Allow disabled until an option is chosen.
    ///   The test chooses "All Recorded Data and Future Data" because the import step needs history.
    /// The positions were measured on an iPhone 17 simulator at the default text size.
    @MainActor
    private func grantWaterAccessIfAsked(_ app: XCUIApplication) {
        let selectAll = firstExisting(
            [app.cells["UIA.Health.AuthSheet.AllCategoryButton"], app.descendants(matching: .any)["Turn On All"]],
            timeout: 8
        )
        guard let selectAll else { return }
        selectAll.tap()
        tapAllow(in: app, scrolling: true, pointsAboveBottom: 194)

        let firstPageGone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: selectAll)
        guard XCTWaiter.wait(for: [firstPageGone], timeout: 10) == .completed else {
            record(app.debugDescription, named: "sheet-hierarchy")
            XCTFail("The HealthKit sheet stayed on its first page after tapping Allow")
            return
        }
        // Before iOS 27 the sheet has closed by now and the request has finished. Otherwise this is the
        // iOS 27 history page (the app's own buttons still exist behind it, so they are no signal).
        let requestFinished = expectation(
            for: NSPredicate(format: "label CONTAINS %@", "Write access"), evaluatedWith: app.staticTexts["p06.result"])
        guard XCTWaiter.wait(for: [requestFinished], timeout: 3) != .completed else { return }
        let allHistory = app.descendants(matching: .any)["All Recorded Data and Future Data"]
        if allHistory.exists && allHistory.isHittable {
            allHistory.tap()
        } else {
            tapFromBottom(in: app, points: 262)
        }
        tapAllow(in: app, scrolling: false, pointsAboveBottom: 127)
    }

    /// Taps the sheet's Allow button as an element when XCTest can, otherwise at its measured position.
    @MainActor
    private func tapAllow(in app: XCUIApplication, scrolling: Bool, pointsAboveBottom: CGFloat) {
        let allow = app.buttons["UIA.Health.Allow.Button"]
        if allow.waitForExistence(timeout: 2) && allow.isHittable {
            allow.tap()
            return
        }
        if scrolling {
            for _ in 0..<3 { app.swipeUp() }
        }
        tapFromBottom(in: app, points: pointsAboveBottom)
    }

    @MainActor
    private func tapFromBottom(in app: XCUIApplication, points: CGFloat) {
        let window = app.windows.firstMatch.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: window.midX, dy: window.maxY - points))
            .tap()
    }

    @MainActor
    private func firstExisting(_ candidates: [XCUIElement], timeout: TimeInterval) -> XCUIElement? {
        let deadline = Date.now.addingTimeInterval(timeout)
        repeat {
            if let match = candidates.first(where: \.exists) { return match }
            RunLoop.current.run(until: .now.addingTimeInterval(0.25))
        } while Date.now < deadline
        return nil
    }

    @MainActor
    private func waitForResult(containing text: String, in app: XCUIApplication) -> String {
        let result = app.staticTexts["p06.result"]
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        let found = expectation(for: predicate, evaluatedWith: result)
        wait(for: [found], timeout: 15)
        return result.label
    }

    private func record(_ text: String, named name: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = "p06-\(name).txt"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
