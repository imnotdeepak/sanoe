import CryptoKit
import Foundation

/// Two-process write/read check for the P0.3 benchmark. The UI test runner and the app are two
/// separate iOS processes that open the same store file and write at the same time, which is the
/// situation the widget extension will create (§9). The full widget spike (App Group container,
/// locked device, suspended app, App Intents) is P0.7; see docs/test-reports for what remains.
nonisolated enum CrossProcessCheck {
    enum EnvironmentKey {
        static let directory = "SANOE_P03_XPROC_DIR"
        static let framework = "SANOE_P03_XPROC_FRAMEWORK"
        static let mode = "SANOE_P03_XPROC_MODE"
        static let count = "SANOE_P03_XPROC_COUNT"
        static let shared = "SANOE_P03_XPROC_SHARED"
    }

    enum Mode {
        static let concurrent = "concurrent"
        static let batches = "batches"
    }

    struct Report: Codable, Sendable {
        var writer: String
        var framework: PersistenceFramework
        var mode: String
        var processID: Int32
        var attempted = 0
        var applied = 0
        var duplicates = 0
        /// Setup or harness errors (store open, markers). Failed writes are recorded separately.
        var errors: [String] = []
        /// Writes that threw, as "domain code", with their operation IDs so a replay can retry them.
        var writeFailures: [String] = []
        var failedOperationIDs: [UUID] = []
        var committedBatches = 0
        var conflictRetries = 0
        var firstWriteAt: Date?
        var lastWriteAt: Date?
        var writeMilliseconds: [Double] = []
    }

    static let trackerID = UUID.derived("p03", "cross-process", "tracker")
    static let timeZoneID = "America/Toronto"
    static let batchSize = 10

    static var tracker: TrackerValue {
        let created = Date(timeIntervalSince1970: 1_764_000_000)
        return TrackerValue(
            trackerID: trackerID, typeID: "water", name: "Water", canonicalUnit: .milliliter, isArchived: false,
            createdAt: created, updatedAt: created)
    }

    /// 08:00 on 2026-11-29 in Toronto; every command lands on that local day.
    static var baseTimestamp: Date {
        let calendar = Calendar.gregorian(in: TimeZone(identifier: timeZoneID) ?? .gmt)
        return calendar.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 8)) ?? Date()
    }

    static func layout(_ directory: URL) -> StoreLayout { StoreLayout(root: directory) }

    static func readyMarker(_ directory: URL, writer: String) -> URL { directory.appending(path: "\(writer)-ready") }
    static func goMarker(_ directory: URL) -> URL { directory.appending(path: "go") }
    static func progressFile(_ directory: URL, writer: String) -> URL {
        directory.appending(path: "\(writer)-progress")
    }
    static func reportFile(_ directory: URL, writer: String) -> URL {
        directory.appending(path: "\(writer)-report.json")
    }
    static func pidFile(_ directory: URL, writer: String) -> URL { directory.appending(path: "\(writer).pid") }

    /// Creates the store with one water tracker before either writer starts.
    static func prepareStore(_ framework: PersistenceFramework, directory: URL) async throws {
        let store = try PrototypeStores.openPrimary(framework, layout: layout(directory), author: "setup")
        try await store.seed(trackers: [tracker], goalRevisions: [])
        try await store.close()
    }

    static func command(namespace: String, index: Int, quantity: Double, note: String?) -> LogEntryCommand {
        LogEntryCommand(
            operationID: .derived(namespace, "operation", String(index)),
            entryID: .derived(namespace, "entry", String(index)), trackerID: trackerID,
            timestamp: baseTimestamp.addingTimeInterval(Double(index % 36_000)), timeZoneID: timeZoneID,
            quantity: quantity, unit: .milliliter, source: .widget, note: note)
    }

    /// One writer's commands: `count` of its own (250 ml) with `sharedCount` commands that every writer
    /// also submits (100 ml, same operation and entry IDs) spread evenly through the sequence.
    static func commands(writer: String, count: Int, sharedCount: Int) -> [LogEntryCommand] {
        var result = (0..<count).map { command(namespace: writer, index: $0, quantity: 250, note: writer) }
        let stride = max(1, count / max(1, sharedCount))
        for index in (0..<sharedCount).reversed() {
            let shared = command(namespace: "shared", index: index, quantity: 100, note: "shared")
            result.insert(shared, at: min(result.count, index * stride))
        }
        return result
    }

    static func commandsForBatch(writer: String, batch: Int) -> [LogEntryCommand] {
        (0..<batchSize).map {
            command(
                namespace: "\(writer)-batch-\(batch)", index: batch * batchSize + $0, quantity: 50,
                note: "batch-\(batch)")
        }
    }

    /// Each command is its own transaction, so the two processes interleave as finely as possible.
    static func runConcurrentWriter(
        _ framework: PersistenceFramework, directory: URL, writer: String, count: Int, sharedCount: Int,
        waitForGo: Bool
    ) async -> Report {
        var report = Report(
            writer: writer, framework: framework, mode: Mode.concurrent,
            processID: ProcessInfo.processInfo.processIdentifier)
        do {
            let store = try PrototypeStores.openPrimary(framework, layout: layout(directory), author: writer)
            try touch(readyMarker(directory, writer: writer))
            if waitForGo, !(await waitForFile(goMarker(directory), timeout: .seconds(120))) {
                report.errors.append("timed out waiting for go marker")
                return report
            }
            for command in commands(writer: writer, count: count, sharedCount: sharedCount) {
                report.attempted += 1
                let start = ContinuousClock.now
                do {
                    let outcome = try await store.log([command], fault: .none)
                    report.writeMilliseconds.append(milliseconds(start.duration(to: .now)))
                    switch outcome.first {
                    case .applied: report.applied += 1
                    case .duplicate: report.duplicates += 1
                    case nil: report.errors.append("no outcome")
                    }
                    report.firstWriteAt = report.firstWriteAt ?? Date()
                    report.lastWriteAt = Date()
                } catch {
                    let error = error as NSError
                    report.writeFailures.append("\(error.domain) \(error.code)")
                    report.failedOperationIDs.append(command.operationID)
                }
            }
            report.conflictRetries = await store.conflictRetryCount()
            try await store.close()
        } catch {
            report.errors.append(String(describing: error))
        }
        return report
    }

    /// Writes `batchSize` entries per transaction and records each committed batch index in a progress
    /// file, so a test can kill this process mid-stream and check that every batch is all or nothing.
    static func runBatchWriter(_ framework: PersistenceFramework, directory: URL, writer: String, maxBatches: Int)
        async -> Report
    {
        var report = Report(
            writer: writer, framework: framework, mode: Mode.batches,
            processID: ProcessInfo.processInfo.processIdentifier)
        do {
            let store = try PrototypeStores.openPrimary(framework, layout: layout(directory), author: writer)
            try touch(readyMarker(directory, writer: writer))
            for batch in 0..<maxBatches {
                let commands = commandsForBatch(writer: writer, batch: batch)
                report.attempted += commands.count
                let outcomes = try await store.log(commands, fault: .none)
                report.applied += outcomes.filter { $0 == .applied }.count
                report.committedBatches = batch + 1
                try Data(String(batch).utf8).write(to: progressFile(directory, writer: writer), options: .atomic)
            }
            try await store.close()
        } catch {
            report.errors.append(String(describing: error))
        }
        return report
    }

    static func save(_ report: Report, directory: URL) {
        guard let data = try? JSONEncoder().encode(report) else { return }
        try? data.write(to: reportFile(directory, writer: report.writer), options: .atomic)
    }

    static func loadReport(directory: URL, writer: String) -> Report? {
        guard let data = try? Data(contentsOf: reportFile(directory, writer: writer)) else { return nil }
        return try? JSONDecoder().decode(Report.self, from: data)
    }

    static func touch(_ url: URL) throws { try Data().write(to: url, options: .atomic) }

    static func waitForFile(_ url: URL, timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if FileManager.default.fileExists(atPath: url.path) { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return FileManager.default.fileExists(atPath: url.path)
    }

    static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
    }

    #if DEBUG
        /// App side of the check. The UI test launches the app with the SANOE_P03_* variables; without
        /// them this does nothing. Debug builds only.
        static func runAppSideIfRequested() {
            let environment = ProcessInfo.processInfo.environment
            guard let path = environment[EnvironmentKey.directory],
                let framework = environment[EnvironmentKey.framework].flatMap(PersistenceFramework.init(rawValue:))
            else { return }
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            let mode = environment[EnvironmentKey.mode] ?? Mode.concurrent
            let count = environment[EnvironmentKey.count].flatMap { Int($0) } ?? 300
            let sharedCount = environment[EnvironmentKey.shared].flatMap { Int($0) } ?? 50
            Task.detached(priority: .userInitiated) {
                try? Data(String(ProcessInfo.processInfo.processIdentifier).utf8)
                    .write(to: pidFile(directory, writer: "app"), options: .atomic)
                let report =
                    mode == Mode.batches
                    ? await runBatchWriter(framework, directory: directory, writer: "app", maxBatches: count)
                    : await runConcurrentWriter(
                        framework, directory: directory, writer: "app", count: count, sharedCount: sharedCount,
                        waitForGo: true)
                save(report, directory: directory)
            }
        }
    #endif
}

nonisolated extension UUID {
    /// Name-based UUID from SHA-256 of the parts (RFC 9562 version 8 layout), so separate processes
    /// and fixture runs derive identical IDs without sharing state.
    static func derived(_ parts: String...) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(parts.joined(separator: "\u{1F}").utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(
            uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9],
                bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
            ))
    }
}
