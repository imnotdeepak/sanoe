import Foundation
import Testing

@testable import Sanoe

/// P0.7: the widget queues durable commands and only the app writes the store.
@Suite(.serialized) struct WidgetWriteTests {
    private let zone = TimeZone(identifier: "America/Toronto")!
    private let tracker = WidgetWriteSpike.waterTrackerID
    /// 2026-11-29 12:00 in Toronto.
    private let noon = Date(timeIntervalSince1970: 1_795_971_600)

    private func command(_ ml: Double, at instant: Date? = nil) -> WidgetLogCommand {
        WidgetLogCommand(
            trackerID: tracker, timestamp: instant ?? noon, timeZone: zone, milliliters: ml, createdBy: "test")
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(
            path: "sanoe-p07-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func drainer(_ root: URL) async throws -> WidgetInboxDrainer {
        try await WidgetWriteSpikeHarness.drainer(directory: root)
    }

    @Test func commandsRoundTripAndKeepTheirLocalDay() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = WidgetCommandInbox(root: WidgetWriteCheck.inboxRoot(root))
        let late = command(250, at: noon.addingTimeInterval(11 * 3_600 + 59 * 60))  // 23:59 local
        try inbox.enqueue(late)
        let read = inbox.pending()
        #expect(read.unreadable.isEmpty)
        #expect(read.commands.count == 1)
        #expect(read.commands.first?.operationID == late.operationID)
        #expect(read.commands.first?.localDayKey == 20_261_129)
    }

    @Test func enqueueingTheSameOperationTwiceLeavesOneCommand() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = WidgetCommandInbox(root: WidgetWriteCheck.inboxRoot(root))
        let tap = command(250)
        try inbox.enqueue(tap)
        try inbox.enqueue(tap)
        #expect(inbox.pending().commands == [tap])
    }

    @Test func drainAppliesEachCommandOncePublishesAndEmptiesTheInbox() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let drainer = try await drainer(root)
        for ml in [150.0, 250, 500] { try drainer.inbox.enqueue(command(ml)) }

        let first = try await drainer.drain(now: noon, timeZone: zone)
        #expect(first.applied == 3)
        #expect(first.duplicates == 0)
        #expect(first.snapshot?.totalMilliliters == 900)
        #expect(drainer.inbox.pending().commands.isEmpty)
        #expect(drainer.inbox.readSnapshot()?.totalMilliliters == 900)

        let second = try await drainer.drain(now: noon, timeZone: zone)
        #expect(second.applied == 0)
        #expect(second.snapshot?.totalMilliliters == 900)
        let entries = try await drainer.store.entries(trackerID: tracker, on: LocalDay(key: 20_261_129))
        #expect(entries.count == 3)
        #expect(entries.allSatisfy { $0.source == .widget })
        try await drainer.store.close()
    }

    @Test func aDrainCutOffAfterTheStoreWriteIsReplayedAsDuplicates() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let drainer = try await drainer(root)
        for _ in 0..<4 { try drainer.inbox.enqueue(command(250)) }

        let cut = try await drainer.drain(now: noon, timeZone: zone, stop: .afterStoreWrite)
        #expect(cut.applied == 4)
        #expect(drainer.inbox.pending().commands.count == 4)

        let replay = try await drainer.drain(now: noon, timeZone: zone)
        #expect(replay.applied == 0)
        #expect(replay.duplicates == 4)
        #expect(replay.snapshot?.totalMilliliters == 1_000)
        #expect(drainer.inbox.pending().commands.isEmpty)
        try await drainer.store.close()
    }

    @Test func theWidgetDoesNotCountACommandTwiceAfterACutOffBeforeDeletion() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let drainer = try await drainer(root)
        try drainer.inbox.enqueue(command(500))
        try await drainer.drain(now: noon, timeZone: zone, stop: .afterSnapshot)
        let inbox = drainer.inbox
        try inbox.enqueue(command(150))  // A new tap after the cut-off.

        let pending = inbox.pending().commands
        #expect(pending.count == 2)
        let shown = WidgetCommandInbox.displayTotal(
            snapshot: inbox.readSnapshot(), pending: pending, dayKey: 20_261_129)
        #expect(shown == 650)

        let replay = try await drainer.drain(now: noon, timeZone: zone)
        #expect(replay.applied == 1)
        #expect(replay.duplicates == 1)
        #expect(replay.snapshot?.totalMilliliters == 650)
        try await drainer.store.close()
    }

    @Test func theWidgetIgnoresAnotherDaysSnapshotAndCommands() {
        let yesterday = WidgetSnapshot(
            localDayKey: 20_261_128, totalMilliliters: 2_000, includedOperationIDs: [], publishedAt: noon)
        let pending = [command(250), command(500, at: noon.addingTimeInterval(-86_400))]
        #expect(WidgetCommandInbox.displayTotal(snapshot: yesterday, pending: pending, dayKey: 20_261_129) == 250)
        #expect(WidgetCommandInbox.displayTotal(snapshot: nil, pending: [], dayKey: 20_261_129) == 0)
    }

    @Test func anUnreadableFileIsQuarantinedNotDeletedAndDoesNotBlockTheRest() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let drainer = try await drainer(root)
        try drainer.inbox.enqueue(command(250))
        let broken = drainer.inbox.fileURL(for: UUID())
        try Data("{not json".utf8).write(to: broken)

        let report = try await drainer.drain(now: noon, timeZone: zone)
        #expect(report.applied == 1)
        #expect(report.quarantined == 1)
        let kept = drainer.inbox.quarantineDirectory.appending(path: broken.lastPathComponent)
        #expect(FileManager.default.fileExists(atPath: kept.path))
        #expect(drainer.inbox.pending().commands.isEmpty)
        try await drainer.store.close()
    }

    @Test func entriesLoggedBeforeMidnightStayOnTheirDayWhenDrainedTheNextDay() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let drainer = try await drainer(root)
        try drainer.inbox.enqueue(command(250))
        let nextMorning = noon.addingTimeInterval(20 * 3_600)

        let report = try await drainer.drain(now: nextMorning, timeZone: zone)
        #expect(report.applied == 1)
        #expect(report.snapshot?.localDayKey == 20_261_130)
        #expect(report.snapshot?.totalMilliliters == 0)
        let summary = try await drainer.store.summaries(on: LocalDay(key: 20_261_129)).first
        #expect(summary?.total == 250)
        try await drainer.store.close()
    }

    @Test func concurrentTapsAllLandExactlyOnce() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let drainer = try await drainer(root)
        let inbox = drainer.inbox
        let taps = (0..<200).map { _ in command(150) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for tap in taps { group.addTask { try inbox.enqueue(tap) } }
            try await group.waitForAll()
        }
        let report = try await drainer.drain(now: noon, timeZone: zone)
        #expect(report.applied == 200)
        #expect(report.snapshot?.totalMilliliters == 30_000)
        try await drainer.store.close()
    }

    @Test func aSnapshotWithAnUnknownSchemaIsIgnored() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = WidgetCommandInbox(root: WidgetWriteCheck.inboxRoot(root))
        var snapshot = WidgetSnapshot(
            localDayKey: 20_261_129, totalMilliliters: 500, includedOperationIDs: [], publishedAt: noon)
        try inbox.writeSnapshot(snapshot)
        #expect(inbox.readSnapshot() == snapshot)
        snapshot.schemaVersion = WidgetSnapshot.currentSchemaVersion + 1
        try inbox.writeSnapshot(snapshot)
        #expect(inbox.readSnapshot() == nil)
    }
}
