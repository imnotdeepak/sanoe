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

    /// The HealthKit sheet appears only on the first request for this simulator and app. On iOS 26.5 its
    /// "Turn On All" cell and bottom "Allow" button carry these accessibility identifiers; labels are fallbacks.
    @MainActor
    private func grantWaterAccessIfAsked(_ app: XCUIApplication) {
        let turnOnAll = firstExisting(
            [app.cells["UIA.Health.AuthSheet.AllCategoryButton"], app.descendants(matching: .any)["Turn On All"]],
            timeout: 8
        )
        guard let turnOnAll else { return }
        turnOnAll.tap()
        let allow = firstExisting([app.buttons["UIA.Health.Allow.Button"], app.buttons["Allow"]], timeout: 5)
        XCTAssertNotNil(allow, "The HealthKit sheet has no Allow button")
        allow?.tap()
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
