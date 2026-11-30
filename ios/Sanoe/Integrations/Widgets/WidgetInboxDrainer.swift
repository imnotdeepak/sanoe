import Foundation

/// App-side half of the P0.7 single-writer design: applies the widget's queued commands to the
/// store, publishes the widget snapshot, then deletes the applied files. Each step can be cut off
/// by process death; the next drain repeats it safely because `log` is idempotent by operation ID.
nonisolated struct WidgetInboxDrainer: Sendable {
    /// Where a test stops a drain, standing in for the process being killed.
    enum Stop: Sendable {
        case afterStoreWrite
        case afterSnapshot
    }

    struct Report: Equatable, Sendable {
        var applied = 0
        var duplicates = 0
        var quarantined = 0
        var createdBy: Set<String> = []
        var snapshot: WidgetSnapshot?
    }

    let inbox: WidgetCommandInbox
    let store: any PrimaryStorePrototype
    let trackerID: UUID

    /// Drains every waiting command in one store transaction and publishes the total for the local
    /// day that contains `now`.
    @discardableResult func drain(now: Date = .now, timeZone: TimeZone = .current, stop: Stop? = nil)
        async throws -> Report
    {
        var report = Report()
        let (commands, unreadable) = inbox.pending()
        for file in unreadable {
            try inbox.quarantine(file)
            report.quarantined += 1
        }

        if !commands.isEmpty {
            let outcomes = try await store.log(commands.map(Self.logCommand), fault: .none)
            report.applied = outcomes.filter { $0 == .applied }.count
            report.duplicates = outcomes.filter { $0 == .duplicate }.count
            report.createdBy = Set(commands.map(\.createdBy))
        }
        if stop == .afterStoreWrite { return report }

        let dayKey = WidgetDay.key(now, in: timeZone)
        let total =
            try await store.summaries(on: LocalDay(key: dayKey))
            .first { $0.trackerID == trackerID }?.total ?? 0
        let previous = inbox.readSnapshot()
        var included = previous?.localDayKey == dayKey ? previous?.includedOperationIDs ?? [] : []
        for command in commands where command.localDayKey == dayKey { included.insert(command.operationID) }
        let snapshot = WidgetSnapshot(
            localDayKey: dayKey, totalMilliliters: total, includedOperationIDs: included, publishedAt: now)
        try inbox.writeSnapshot(snapshot)
        report.snapshot = snapshot
        if stop == .afterSnapshot { return report }

        inbox.remove(commands.map(\.operationID))
        return report
    }

    static func logCommand(_ command: WidgetLogCommand) -> LogEntryCommand {
        LogEntryCommand(
            operationID: command.operationID, entryID: command.entryID, trackerID: command.trackerID,
            timestamp: command.timestamp, timeZoneID: command.timeZoneID, quantity: command.milliliters,
            unit: .milliliter, source: .widget, note: nil)
    }
}
