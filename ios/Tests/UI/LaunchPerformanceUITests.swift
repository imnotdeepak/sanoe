import XCTest

/// P0.15 app-level performance baseline (§15): launch, time until the app responds, idle memory on
/// Today and frame hitches while switching tabs. Each test repeats its measurement so
/// ios/scripts/performance.sh can report p50/p95 from the result bundle.
///
/// They run only when SANOE_BENCHMARK=1 (set by the SanoePerformance test plan that performance.sh
/// uses), so the default CI run skips them. Use a Release build on a physical iPhone for budget numbers;
/// simulator runs only check that the measurements work.
final class LaunchPerformanceUITests: XCTestCase {
    /// Measured iterations per test; XCTest adds one unmeasured warm-up run before them.
    private static let iterations = 10

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SANOE_BENCHMARK"] == "1", "Set SANOE_BENCHMARK=1 to run benchmarks")
    }

    private var options: XCTMeasureOptions {
        let options = XCTMeasureOptions()
        options.iterationCount = Self.iterations
        return options
    }

    /// Launch until the first frame. XCTest terminates the app before each iteration, so after the
    /// warm-up these are warm launches (the app's files are in the OS cache). A true cold launch needs a
    /// device restart; see the P0.15 report.
    @MainActor
    func testLaunch() {
        measure(metrics: [XCTApplicationLaunchMetric()], options: options) {
            XCUIApplication().launch()
        }
    }

    /// Launch until the app has drawn its first frame and its main thread can handle input: §15's
    /// "time to interact", measured apart from the launch above.
    @MainActor
    func testLaunchUntilResponsive() {
        measure(metrics: [XCTApplicationLaunchMetric(waitUntilResponsive: true)], options: options) {
            XCUIApplication().launch()
        }
    }

    /// Memory of the app process after Today has appeared and the app has been idle for 5 seconds. The
    /// metric reads the app's memory when each iteration ends; the next launch restarts the app.
    @MainActor
    func testIdleMemoryOnToday() {
        let app = XCUIApplication()
        measure(metrics: [XCTMemoryMetric(application: app)], options: options) {
            app.launch()
            XCTAssertTrue(app.navigationBars["Today"].waitForExistence(timeout: 10), "Today did not appear")
            Thread.sleep(forTimeInterval: 5)
        }
    }

    /// Frame hitches while switching through all four tabs and back to Today.
    @MainActor
    func testTabSwitchHitches() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.navigationBars["Today"].waitForExistence(timeout: 10), "Today did not appear")
        measure(metrics: [XCTHitchMetric(application: app)], options: options) {
            for title in ["Progress", "Health", "Profile", "Today"] {
                app.tabBars.buttons[title].tap()
                XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5), "\(title) did not appear")
            }
        }
    }
}
