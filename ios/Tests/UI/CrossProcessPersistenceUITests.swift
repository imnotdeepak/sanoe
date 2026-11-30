import Darwin
import SQLite3
import XCTest

/// P0.3 two-process store check. The UI test runner and the Sanoe app are separate processes; both
/// open the same store file and write to it, as the widget extension and app will (§9). On the
/// simulator the runner's temporary directory stands in for the App Group container, which needs
/// the P0.7 entitlement and a device.
final class CrossProcessPersistenceUITests: XCTestCase {
    private let ownCommands = 300
    private let sharedCommands = 50

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor func testCoreDataAppAndSecondProcessWriteOneStoreConcurrently() async throws {
        try await concurrentWriters(.coreData)
    }

    @MainActor func testSwiftDataAppAndSecondProcessWriteOneStoreConcurrently() async throws {
        try await concurrentWriters(.swiftData)
    }

    @MainActor func testCoreDataStoreSurvivesAWriterKilledMidTransaction() async throws {
        try await killedWriter(.coreData)
    }

    @MainActor func testSwiftDataStoreSurvivesAWriterKilledMidTransaction() async throws {
        try await killedWriter(.swiftData)
    }

    private var day: LocalDay {
        LocalDay.containing(CrossProcessCheck.baseTimestamp, in: TimeZone(identifier: CrossProcessCheck.timeZoneID)!)
    }

    private func makeDirectory(_ label: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "sanoe-p03-xproc-\(label)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @MainActor private func launchApp(_ framework: PersistenceFramework, _ directory: URL, mode: String, count: Int)
        -> XCUIApplication
    {
        let app = XCUIApplication()
        app.launchEnvironment = [
            CrossProcessCheck.EnvironmentKey.directory: directory.path,
            CrossProcessCheck.EnvironmentKey.framework: framework.rawValue,
            CrossProcessCheck.EnvironmentKey.mode: mode,
            CrossProcessCheck.EnvironmentKey.count: String(count),
            CrossProcessCheck.EnvironmentKey.shared: String(sharedCommands),
        ]
        app.launch()
        return app
    }

    @MainActor private func concurrentWriters(_ framework: PersistenceFramework) async throws {
        let directory = try makeDirectory(framework.rawValue)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await CrossProcessCheck.prepareStore(framework, directory: directory)
        let app = launchApp(framework, directory, mode: CrossProcessCheck.Mode.concurrent, count: ownCommands)
        defer { app.terminate() }

        let appReady = await CrossProcessCheck.waitForFile(
            CrossProcessCheck.readyMarker(directory, writer: "app"), timeout: .seconds(60))
        XCTAssertTrue(appReady, "the app never opened the shared store")
        try CrossProcessCheck.touch(CrossProcessCheck.goMarker(directory))
        let runner = await CrossProcessCheck.runConcurrentWriter(
            framework, directory: directory, writer: "runner", count: ownCommands, sharedCount: sharedCommands,
            waitForGo: false)
        let appFinished = await CrossProcessCheck.waitForFile(
            CrossProcessCheck.reportFile(directory, writer: "app"), timeout: .seconds(180))
        XCTAssertTrue(appFinished, "the app did not finish writing")
        let appReport = try XCTUnwrap(CrossProcessCheck.loadReport(directory: directory, writer: "app"))

        // State as the two writers left it.
        let store = try PrototypeStores.openPrimary(
            framework, layout: CrossProcessCheck.layout(directory), author: "verifier")
        let entriesBefore = try await store.allEntries(includingDeleted: true)
        let summaryBefore = try await store.summaries(on: day).first
        let matchedBefore = try await store.allSummaryTotals() == (try await store.recomputeAllTotalsFromEntries())

        // Replay every command from both writers, as a durable widget-command outbox would retry until
        // each operation has an outcome (P0.7). Writes that failed are applied now; the rest are
        // duplicates. A correct store converges to exactly one entry per operation.
        var replayApplied = 0
        var replayFailures: [String] = []
        var seen = Set<UUID>()
        let everyCommand =
            CrossProcessCheck.commands(writer: "app", count: ownCommands, sharedCount: sharedCommands)
            + CrossProcessCheck.commands(writer: "runner", count: ownCommands, sharedCount: sharedCommands)
        for command in everyCommand where seen.insert(command.operationID).inserted {
            do {
                if try await store.log([command], fault: .none) == [.applied] { replayApplied += 1 }
            } catch {
                replayFailures.append(String(describing: error))
            }
        }
        let entries = try await store.allEntries(includingDeleted: true)
        let summary = try await store.summaries(on: day).first
        let storedTotals = try await store.allSummaryTotals()
        let recomputed = try await store.recomputeAllTotalsFromEntries()
        let authors = Set(try await store.historyAuthors())
        try await store.close()

        let expectedEntries = 2 * ownCommands + sharedCommands
        let expectedTotal = Double(2 * ownCommands) * 250 + Double(sharedCommands) * 100
        let writeFailures = appReport.writeFailures + runner.writeFailures
        let appliedTwice = appReport.applied + runner.applied + replayApplied - entries.count
        let findings: [String: String] = [
            "framework": framework.rawValue,
            "appProcessID": String(appReport.processID),
            "runnerProcessID": String(runner.processID),
            "appApplied": String(appReport.applied),
            "appDuplicates": String(appReport.duplicates),
            "runnerApplied": String(runner.applied),
            "runnerDuplicates": String(runner.duplicates),
            "appConflictRetries": String(appReport.conflictRetries),
            "runnerConflictRetries": String(runner.conflictRetries),
            "appErrors": appReport.errors.joined(separator: " | "),
            "runnerErrors": runner.errors.joined(separator: " | "),
            "appWriteFailures": appReport.writeFailures.joined(separator: ", "),
            "runnerWriteFailures": runner.writeFailures.joined(separator: ", "),
            "appWriteP50ms": percentile(appReport.writeMilliseconds, 0.5),
            "appWriteP95ms": percentile(appReport.writeMilliseconds, 0.95),
            "runnerWriteP50ms": percentile(runner.writeMilliseconds, 0.5),
            "runnerWriteP95ms": percentile(runner.writeMilliseconds, 0.95),
            "writesOverlapped": String(overlapped(appReport, runner)),
            "beforeReplay.storedEntries": String(entriesBefore.count),
            "beforeReplay.summaryTotal": String(summaryBefore?.total ?? -1),
            "beforeReplay.summaryEntryCount": String(summaryBefore?.entryCount ?? -1),
            "beforeReplay.summariesMatchRecompute": String(matchedBefore),
            "replayApplied": String(replayApplied),
            "replayFailures": replayFailures.joined(separator: " | "),
            "storedEntries": String(entries.count),
            "distinctOperationIDs": String(Set(entries.map(\.operationID)).count),
            "operationsReportedAppliedTwice": String(appliedTwice),
            "summaryTotal": String(summary?.total ?? -1),
            "summaryEntryCount": String(summary?.entryCount ?? -1),
            "expectedTotal": String(expectedTotal),
            "summariesMatchRecompute": String(storedTotals == recomputed),
            "historyAuthors": authors.sorted().joined(separator: ","),
        ]
        attach(findings, name: "p03-cross-process-\(framework.rawValue).json")

        XCTAssertEqual(appReport.errors, [])
        XCTAssertEqual(runner.errors, [])
        XCTAssertNotEqual(appReport.processID, runner.processID)
        XCTAssertTrue(overlapped(appReport, runner), "the two processes did not write at the same time")
        // A write may fail under contention, but only with a retryable conflict, never silently.
        let conflictCodes = SaveConflict.codes.map { "\(NSCocoaErrorDomain) \($0)" }
        XCTAssertTrue(
            writeFailures.allSatisfy { conflictCodes.contains($0) }, "non-conflict write failure: \(writeFailures)")
        XCTAssertEqual(replayFailures, [])
        XCTAssertLessThanOrEqual(replayApplied, writeFailures.count, "the replay applied a write that had succeeded")
        XCTAssertEqual(entries.count, expectedEntries, "lost or duplicated entries")
        XCTAssertEqual(Set(entries.map(\.operationID)).count, entries.count, "duplicate operation IDs stored")
        XCTAssertTrue(authors.isSuperset(of: ["app", "runner"]), "history does not show both writers")
        // Race-dependent results. Core Data's error merge policy makes the loser of a race fail and
        // retry, so these must hold. SwiftData has no merge policy: a stale summary write silently
        // replaces a newer one, and two inserts of one operation merge through #Unique, so both
        // writers can report it as applied (ADR 0003). For SwiftData they are recorded, not required.
        let raceDependent = {
            XCTAssertEqual(appliedTwice, 0, "an operation was reported as applied by both processes")
            XCTAssertEqual(summary?.total, expectedTotal, "the daily summary lost or double-counted an update")
            XCTAssertEqual(summary?.entryCount, expectedEntries)
            XCTAssertEqual(storedTotals, recomputed)
        }
        if framework == .swiftData {
            XCTExpectFailure("SwiftData does not detect cross-process write races", options: .nonStrict()) {
                raceDependent()
            }
        } else {
            raceDependent()
        }
    }

    @MainActor private func killedWriter(_ framework: PersistenceFramework) async throws {
        let directory = try makeDirectory("kill-\(framework.rawValue)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try await CrossProcessCheck.prepareStore(framework, directory: directory)
        let app = launchApp(framework, directory, mode: CrossProcessCheck.Mode.batches, count: 100_000)
        defer { app.terminate() }

        let progressFile = CrossProcessCheck.progressFile(directory, writer: "app")
        let deadline = ContinuousClock.now.advanced(by: .seconds(120))
        while (readInt(progressFile) ?? -1) < 30, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let pid = try XCTUnwrap(readInt(CrossProcessCheck.pidFile(directory, writer: "app")).map { pid_t($0) })
        XCTAssertEqual(kill(pid, SIGKILL), 0, "could not SIGKILL the app (errno \(errno))")
        while kill(pid, 0) == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let lastReported = try XCTUnwrap(readInt(progressFile))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: CrossProcessCheck.reportFile(directory, writer: "app").path))

        let storeURL = CrossProcessCheck.layout(directory).primaryStoreURL(framework)
        let integrity = integrityCheck(storeURL)
        let store = try PrototypeStores.openPrimary(
            framework, layout: CrossProcessCheck.layout(directory), author: "verifier")
        let entries = try await store.allEntries(includingDeleted: true)
        let batches = Dictionary(grouping: entries) { $0.note ?? "none" }
        let committed = batches.count
        let complete = batches.values.allSatisfy { $0.count == CrossProcessCheck.batchSize }
        let contiguous = Set(batches.keys) == Set((0..<committed).map { "batch-\($0)" })
        let storedTotals = try await store.allSummaryTotals()
        let recomputed = try await store.recomputeAllTotalsFromEntries()
        let water = CrossProcessCheck.command(namespace: "after-kill", index: 0, quantity: 250, note: nil)
        let afterKill = try await store.log([water], fault: .none)
        try await store.close()

        attach(
            [
                "framework": framework.rawValue, "lastReportedBatch": String(lastReported),
                "batchesInStore": String(committed), "allBatchesComplete": String(complete),
                "batchesContiguous": String(contiguous), "sqliteIntegrityCheck": integrity,
                "summariesMatchRecompute": String(storedTotals == recomputed),
                "writeAfterKill": afterKill.map(\.rawValue).joined(),
            ],
            name: "p03-kill-\(framework.rawValue).json")

        XCTAssertEqual(integrity, "ok")
        XCTAssertTrue(complete, "a batch was partially committed")
        XCTAssertTrue(contiguous, "batches are missing")
        XCTAssertGreaterThanOrEqual(committed, lastReported + 1, "a batch reported as committed was lost")
        XCTAssertLessThanOrEqual(committed, lastReported + 2)
        XCTAssertEqual(storedTotals, recomputed)
        XCTAssertEqual(afterKill, [.applied])
    }

    private func overlapped(_ first: CrossProcessCheck.Report, _ second: CrossProcessCheck.Report) -> Bool {
        guard let firstStart = first.firstWriteAt, let firstEnd = first.lastWriteAt,
            let secondStart = second.firstWriteAt,
            let secondEnd = second.lastWriteAt
        else { return false }
        return firstStart < secondEnd && secondStart < firstEnd
    }

    private func percentile(_ values: [Double], _ fraction: Double) -> String {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return "n/a" }
        let rank = max(1, Int((fraction * Double(sorted.count)).rounded(.up)))
        return String(format: "%.3f", sorted[min(sorted.count, rank) - 1])
    }

    private func readInt(_ url: URL) -> Int? {
        (try? String(contentsOf: url, encoding: .utf8)).flatMap {
            Int($0.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private func integrityCheck(_ url: URL) -> String {
        var database: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return "open failed" }
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "PRAGMA integrity_check", -1, &statement, nil) == SQLITE_OK else {
            return "prepare failed"
        }
        defer { sqlite3_finalize(statement) }
        var rows: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW { rows.append(String(cString: sqlite3_column_text(statement, 0))) }
        return rows.joined(separator: "; ")
    }

    @MainActor private func attach(_ findings: [String: String], name: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let json = (try? encoder.encode(findings)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        print("[cross-process] \(name) \(json)")
        let attachment = XCTAttachment(string: json)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
