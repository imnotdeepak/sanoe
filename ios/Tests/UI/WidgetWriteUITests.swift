import Darwin
import XCTest

/// P0.7 two-process check. The UI-test runner plays the widget extension: it queues commands the
/// way `LogWaterIntent` does, while the Sanoe app (a separate process) drains them into the store.
/// The runner never opens the store until the app has stopped, matching the single-writer design.
/// On the simulator the runner's temporary directory stands in for the App Group container.
final class WidgetWriteUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func makeDirectory(_ label: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "sanoe-p07-\(label)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @MainActor private func launchApp(_ directory: URL, mode: WidgetWriteCheck.Mode) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = [
            WidgetWriteCheck.EnvironmentKey.directory: directory.path,
            WidgetWriteCheck.EnvironmentKey.mode: mode.rawValue,
        ]
        app.launch()
        return app
    }

    private func waitForFile(_ url: URL, timeout: Duration = .seconds(60)) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if FileManager.default.fileExists(atPath: url.path) { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    private func report(_ directory: URL) throws -> WidgetWriteCheck.Report {
        try JSONDecoder().decode(
            WidgetWriteCheck.Report.self, from: Data(contentsOf: WidgetWriteCheck.reportFile(directory)))
    }

    private func command(_ ml: Double) -> WidgetLogCommand {
        WidgetLogCommand(
            trackerID: WidgetWriteSpike.waterTrackerID, timestamp: .now, timeZone: .current, milliliters: ml)
    }

    /// Entries and summed total the store holds, read after the app has stopped.
    private func storeContents(_ directory: URL) async throws -> (entries: Int, operations: Int, total: Double) {
        let store = try PrototypeStores.openPrimary(
            .coreData, layout: StoreLayout(root: WidgetWriteCheck.storeRoot(directory)), author: "verifier")
        let entries = try await store.allEntries(includingDeleted: true)
        let summaries = try await store.allSummaryTotals()
        let recomputed = try await store.recomputeAllTotalsFromEntries()
        try await store.close()
        XCTAssertEqual(summaries, recomputed, "stored summaries differ from a recompute")
        return (entries.count, Set(entries.map(\.operationID)).count, entries.reduce(0) { $0 + $1.quantity })
    }

    /// Records a finding in the result bundle even when the test passes.
    private func keep(_ text: String) {
        let attachment = XCTAttachment(string: text)
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func kill(_ directory: URL) async throws {
        let text = try String(contentsOf: WidgetWriteCheck.pidFile(directory), encoding: .utf8)
        let pid = try XCTUnwrap(pid_t(text))
        XCTAssertEqual(Darwin.kill(pid, SIGKILL), 0, "could not SIGKILL the app (errno \(errno))")
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while Darwin.kill(pid, 0) == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// The runner queues 300 taps from 4 concurrent tasks while the app drains every 10 ms.
    @MainActor func testAppDrainsTapsQueuedByASecondProcessExactlyOnce() async throws {
        let directory = try makeDirectory("concurrent")
        defer { try? FileManager.default.removeItem(at: directory) }
        let inbox = WidgetCommandInbox(root: WidgetWriteCheck.inboxRoot(directory))
        let app = launchApp(directory, mode: .drainLoop)
        defer { app.terminate() }
        let started = await waitForFile(WidgetWriteCheck.pidFile(directory))
        XCTAssertTrue(started, "the app did not start the check")

        let amounts: [Double] = [150, 250, 500]
        let queued = (0..<300).map { command(amounts[$0 % 3]) }
        let expectedTotal = queued.reduce(0) { $0 + $1.milliliters }
        let start = ContinuousClock.now
        try await withThrowingTaskGroup(of: Void.self) { group in
            for lane in 0..<4 {
                let mine = stride(from: lane, to: queued.count, by: 4).map { queued[$0] }
                group.addTask {
                    for tap in mine {
                        try inbox.enqueue(tap)
                        try await Task.sleep(for: .milliseconds(2))
                    }
                }
            }
            try await group.waitForAll()
        }
        let enqueueSeconds = (ContinuousClock.now - start) / .seconds(1)
        try Data().write(to: WidgetWriteCheck.stopMarker(directory))
        let finished = await waitForFile(WidgetWriteCheck.reportFile(directory), timeout: .seconds(120))
        XCTAssertTrue(finished, "the app did not finish draining")
        let appReport = try report(directory)
        app.terminate()

        let contents = try await storeContents(directory)
        let snapshot = inbox.readSnapshot()
        let leftover = inbox.pending()
        keep(
            """
            p07 concurrent: queued \(queued.count) in \(String(format: "%.2f", enqueueSeconds)) s; \
            app drains \(appReport.drains), applied \(appReport.applied), duplicates \(appReport.duplicates), \
            quarantined \(appReport.quarantined); store entries \(contents.entries), total \(contents.total); \
            snapshot \(snapshot?.totalMilliliters ?? -1); left \(leftover.commands.count) \
            unreadable \(leftover.unreadable.count); app process \(appReport.processName); \
            taps created by \(appReport.createdBy)
            """)
        XCTAssertGreaterThan(appReport.drains, 1, "the app should drain while taps arrive")
        XCTAssertEqual(appReport.applied, queued.count)
        XCTAssertEqual(appReport.quarantined, 0)
        XCTAssertEqual(contents.entries, queued.count)
        XCTAssertEqual(contents.operations, queued.count)
        XCTAssertEqual(contents.total, expectedTotal)
        XCTAssertEqual(snapshot?.totalMilliliters, expectedTotal)
        XCTAssertTrue(leftover.commands.isEmpty && leftover.unreadable.isEmpty)
    }

    @MainActor func testADrainKilledAfterTheStoreWriteIsReplayedExactlyOnce() async throws {
        try await killedDrain(.stopAfterStoreWrite)
    }

    @MainActor func testADrainKilledAfterPublishingIsReplayedExactlyOnce() async throws {
        try await killedDrain(.stopAfterSnapshot)
    }

    @MainActor private func killedDrain(_ mode: WidgetWriteCheck.Mode) async throws {
        let directory = try makeDirectory(mode.rawValue)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inbox = WidgetCommandInbox(root: WidgetWriteCheck.inboxRoot(directory))
        let queued = (0..<50).map { _ in command(250) }
        for tap in queued { try inbox.enqueue(tap) }

        let first = launchApp(directory, mode: mode)
        let paused = await waitForFile(WidgetWriteCheck.pausedMarker(directory))
        XCTAssertTrue(paused, "the app did not reach the cut-off point")
        try await kill(directory)
        _ = first

        // State the killed app left: every file is still queued, and the widget must not double count.
        let afterKill = inbox.pending().commands
        XCTAssertEqual(afterKill.count, queued.count)
        let dayKey = WidgetDay.key(.now, in: .current)
        let shown = WidgetCommandInbox.displayTotal(snapshot: inbox.readSnapshot(), pending: afterKill, dayKey: dayKey)
        XCTAssertEqual(shown, 12_500, "the widget total after the kill")

        try FileManager.default.removeItem(at: WidgetWriteCheck.pidFile(directory))
        let second = launchApp(directory, mode: .drainOnce)
        defer { second.terminate() }
        let finished = await waitForFile(WidgetWriteCheck.reportFile(directory))
        XCTAssertTrue(finished, "the relaunched app did not drain")
        let replay = try report(directory)
        second.terminate()

        let contents = try await storeContents(directory)
        keep(
            """
            p07 \(mode.rawValue): replay applied \(replay.applied), duplicates \(replay.duplicates); \
            store entries \(contents.entries), total \(contents.total); widget showed \(shown) after the kill
            """)
        XCTAssertEqual(replay.applied, 0)
        XCTAssertEqual(replay.duplicates, queued.count)
        XCTAssertEqual(contents.entries, queued.count)
        XCTAssertEqual(contents.total, 12_500)
        XCTAssertEqual(inbox.readSnapshot()?.totalMilliliters, 12_500)
        XCTAssertTrue(inbox.pending().commands.isEmpty)
    }
}
