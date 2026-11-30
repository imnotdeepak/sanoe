import Foundation
import Testing

@testable import Sanoe

/// Correctness contract for both prototype stores (§12, §18 persistence suite). Every test runs once
/// per framework against the same commands.
struct PrototypeStoreContractTests {
    private let fixture = TestStores.contractFixture
    private var water: TrackerValue { fixture.tracker("water")! }
    private var pushUps: TrackerValue { fixture.tracker("push-ups")! }
    private let day = LocalDay(year: 2025, month: 3, day: 10)
    private let toronto = "America/Toronto"

    private func noon(_ day: LocalDay, plus seconds: Double = 0) -> Date {
        let calendar = Calendar.gregorian(in: TimeZone(identifier: toronto)!)
        return calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: 12))!
            .addingTimeInterval(seconds)
    }

    private func logCommand(
        _ tracker: TrackerValue, _ quantity: Double, on day: LocalDay, plus seconds: Double = 0,
        unit: CanonicalUnit? = nil, zone: String? = nil
    ) -> LogEntryCommand {
        LogEntryCommand(
            operationID: UUID(), entryID: UUID(), trackerID: tracker.trackerID, timestamp: noon(day, plus: seconds),
            timeZoneID: zone ?? toronto, quantity: quantity, unit: unit ?? tracker.canonicalUnit, source: .manual,
            note: nil)
    }

    private func total(_ store: any PrimaryStorePrototype, _ tracker: TrackerValue, _ day: LocalDay) async throws
        -> DayTotal?
    {
        try await store.summaries(on: day).first { $0.trackerID == tracker.trackerID }.map {
            DayTotal(total: $0.total, entryCount: $0.entryCount)
        }
    }

    @Test(arguments: PersistenceFramework.allCases)
    func duplicateOperationsAreAppliedOnceEvenAfterReopen(_ framework: PersistenceFramework) async throws {
        let layout = try TestStores.temporaryLayout("idempotent")
        defer { TestStores.remove(layout) }
        var store = try await TestStores.seeded(framework, layout, entries: false)
        let first = logCommand(water, 250, on: day)
        let second = logCommand(water, 500, on: day, plus: 60)

        #expect(try await store.log([first], fault: .none) == [.applied])
        #expect(try await store.log([first], fault: .none) == [.duplicate])
        #expect(try await store.log([second, second, first], fault: .none) == [.applied, .duplicate, .duplicate])
        #expect(
            try await store.entries(trackerID: water.trackerID, on: day).map(\.entryID) == [
                first.entryID, second.entryID,
            ])
        #expect(try await total(store, water, day) == DayTotal(total: 750, entryCount: 2))

        try await store.close()
        store = try TestStores.open(framework, layout)
        #expect(try await store.log([second], fault: .none) == [.duplicate])
        #expect(try await store.entryCount(includingDeleted: true) == 2)
        #expect(try await total(store, water, day) == DayTotal(total: 750, entryCount: 2))
        try await store.close()
    }

    @Test(arguments: PersistenceFramework.allCases)
    func invalidRecordsAreRejectedWithoutWriting(_ framework: PersistenceFramework) async throws {
        let layout = try TestStores.temporaryLayout("invalid")
        defer { TestStores.remove(layout) }
        let store = try await TestStores.seeded(framework, layout, entries: false)
        for quantity in [Double.nan, .infinity, 0, -250] {
            await #expect(throws: PrototypeStoreError.invalidQuantity) {
                try await store.log([logCommand(water, quantity, on: day)], fault: .none)
            }
        }
        await #expect(throws: PrototypeStoreError.unitMismatch) {
            try await store.log([logCommand(water, 250, on: day, unit: .count)], fault: .none)
        }
        await #expect(throws: PrototypeStoreError.unknownTimeZone("Mars/Olympus")) {
            try await store.log([logCommand(water, 250, on: day, zone: "Mars/Olympus")], fault: .none)
        }
        var unknown = logCommand(water, 250, on: day)
        unknown.trackerID = UUID()
        await #expect(throws: PrototypeStoreError.unknownTracker(unknown.trackerID)) {
            try await store.log([unknown], fault: .none)
        }
        // A valid command batched with an invalid one is not written either.
        await #expect(throws: PrototypeStoreError.invalidQuantity) {
            try await store.log([logCommand(water, 250, on: day), logCommand(water, -1, on: day)], fault: .none)
        }
        #expect(try await store.entryCount(includingDeleted: true) == 0)
        #expect(try await store.summaries(on: day).isEmpty)
        try await store.close()
    }

    @Test(arguments: PersistenceFramework.allCases)
    func failedTransactionLeavesNoPartialWrite(_ framework: PersistenceFramework) async throws {
        let layout = try TestStores.temporaryLayout("atomic")
        defer { TestStores.remove(layout) }
        let store = try await TestStores.seeded(framework, layout, entries: false)
        let existing = logCommand(water, 330, on: day)
        try await store.log([existing], fault: .none)
        let batch = [logCommand(water, 250, on: day, plus: 1), logCommand(pushUps, 20, on: day, plus: 2)]

        await #expect(throws: PrototypeStoreError.injectedFault) {
            try await store.log(batch, fault: .failBeforeSave)
        }
        #expect(try await store.entryCount(includingDeleted: true) == 1)
        #expect(try await total(store, water, day) == DayTotal(total: 330, entryCount: 1))
        #expect(try await total(store, pushUps, day) == nil)

        // The same commands (same operation IDs) succeed on retry, exactly once.
        #expect(try await store.log(batch, fault: .none) == [.applied, .applied])
        #expect(try await store.log(batch, fault: .none) == [.duplicate, .duplicate])
        #expect(try await total(store, water, day) == DayTotal(total: 580, entryCount: 2))
        #expect(try await total(store, pushUps, day) == DayTotal(total: 20, entryCount: 1))
        try await store.close()
    }

    @Test(arguments: PersistenceFramework.allCases)
    func editingTheTimeMovesTheEntryAndRecomputesBothDays(_ framework: PersistenceFramework) async throws {
        let layout = try TestStores.temporaryLayout("edit")
        defer { TestStores.remove(layout) }
        let store = try await TestStores.seeded(framework, layout, entries: false)
        let moved = logCommand(water, 250, on: day)
        let stays = logCommand(water, 500, on: day, plus: 60)
        try await store.log([moved, stays], fault: .none)
        let nextDay = day.adding(days: 1)
        let edit = UpdateEntryCommand(
            operationID: UUID(), entryID: moved.entryID, quantity: 300, timestamp: noon(nextDay), timeZoneID: nil)

        #expect(try await store.update(edit) == .applied)
        #expect(try await store.update(edit) == .duplicate)
        #expect(try await total(store, water, day) == DayTotal(total: 500, entryCount: 1))
        #expect(try await total(store, water, nextDay) == DayTotal(total: 300, entryCount: 1))
        let stored = try #require(try await store.entry(id: moved.entryID))
        #expect(stored.localDay == nextDay)
        #expect(stored.quantity == 300)
        #expect(stored.revision == 2)
        #expect(stored.operationID == moved.operationID)

        // A move across the date line: the local day follows the entry's own time zone.
        let tokyo = UpdateEntryCommand(
            operationID: UUID(), entryID: stays.entryID, quantity: nil, timestamp: nil, timeZoneID: "Asia/Tokyo")
        try await store.update(tokyo)
        // 12:01 Toronto is 01:01 the next day in Tokyo.
        #expect(try await store.entry(id: stays.entryID)?.localDay == nextDay)
        #expect(try await total(store, water, day) == nil)
        #expect(try await total(store, water, nextDay) == DayTotal(total: 800, entryCount: 2))
        try await store.close()
    }

    @Test(arguments: PersistenceFramework.allCases)
    func deletionIsATombstoneAndUpdatesTheSummary(_ framework: PersistenceFramework) async throws {
        let layout = try TestStores.temporaryLayout("delete")
        defer { TestStores.remove(layout) }
        let store = try await TestStores.seeded(framework, layout, entries: false)
        let kept = logCommand(water, 250, on: day)
        let removed = logCommand(water, 500, on: day, plus: 60)
        try await store.log([kept, removed], fault: .none)
        let delete = DeleteEntryCommand(operationID: UUID(), entryID: removed.entryID)

        #expect(try await store.delete(delete) == .applied)
        #expect(try await store.delete(delete) == .duplicate)
        await #expect(throws: PrototypeStoreError.unknownEntry(removed.entryID)) {
            try await store.delete(DeleteEntryCommand(operationID: UUID(), entryID: removed.entryID))
        }
        #expect(try await store.entry(id: removed.entryID)?.deletedAt != nil)
        #expect(try await store.entries(trackerID: water.trackerID, on: day).map(\.entryID) == [kept.entryID])
        #expect(try await store.entryCount(includingDeleted: false) == 1)
        #expect(try await store.entryCount(includingDeleted: true) == 2)
        #expect(try await total(store, water, day) == DayTotal(total: 250, entryCount: 1))

        try await store.delete(DeleteEntryCommand(operationID: UUID(), entryID: kept.entryID))
        #expect(try await total(store, water, day) == nil)  // no entries left: no summary, not a zero
        // Replaying the original log command after deletion must not resurrect the entry.
        #expect(try await store.log([removed], fault: .none) == [.duplicate])
        try await store.close()
    }

    @Test(arguments: PersistenceFramework.allCases)
    func reusingAnEntryIDUnderANewOperationIsRejected(_ framework: PersistenceFramework) async throws {
        let layout = try TestStores.temporaryLayout("conflict")
        defer { TestStores.remove(layout) }
        let store = try await TestStores.seeded(framework, layout, entries: false)
        let original = logCommand(water, 250, on: day)
        try await store.log([original], fault: .none)
        var clash = logCommand(water, 999, on: day)
        clash.entryID = original.entryID

        await #expect(throws: PrototypeStoreError.entryIDConflict(original.entryID)) {
            try await store.log([clash], fault: .none)
        }
        #expect(try await store.entry(id: original.entryID)?.quantity == 250)
        #expect(try await store.entryCount(includingDeleted: true) == 1)
        try await store.close()
    }

    @Test(arguments: PersistenceFramework.allCases)
    func goalRevisionsAreEffectiveDatedAndImmutable(_ framework: PersistenceFramework) async throws {
        let layout = try TestStores.temporaryLayout("goals")
        defer { TestStores.remove(layout) }
        let store = try await TestStores.seeded(framework, layout, entries: false)
        let goalID = UUID()
        func revision(_ target: Double, from effective: LocalDay) -> AddGoalRevisionCommand {
            AddGoalRevisionCommand(
                operationID: UUID(), revisionID: UUID(), goalID: goalID, trackerID: water.trackerID,
                goalType: "minimumQuantity", role: .primary, target: target, unit: .milliliter,
                effectiveDay: effective, safetyPolicyVersion: 1)
        }
        let start = LocalDay(year: 2025, month: 3, day: 1)
        let change = LocalDay(year: 2025, month: 3, day: 15)
        let first = revision(2_000, from: start)
        #expect(try await store.addGoalRevision(first) == .applied)
        #expect(try await store.addGoalRevision(first) == .duplicate)
        try await store.addGoalRevision(revision(2_500, from: change))

        #expect(try await store.goalRevision(goalID: goalID, on: start.adding(days: -1)) == nil)
        #expect(try await store.goalRevision(goalID: goalID, on: change.adding(days: -1))?.target == 2_000)
        #expect(try await store.goalRevision(goalID: goalID, on: change)?.target == 2_500)

        // A same-day correction adds revision 3; revision 2 stays as it was.
        try await store.addGoalRevision(revision(3_000, from: change))
        let revisions = try await store.goalRevisions(goalID: goalID)
        #expect(revisions.map(\.revision) == [1, 2, 3])
        #expect(revisions.map(\.target) == [2_000, 2_500, 3_000])
        #expect(try await store.goalRevision(goalID: goalID, on: change)?.revision == 3)
        #expect(try await store.goalRevision(goalID: goalID, on: start)?.revision == 1)
        try await store.close()
    }

    /// A seeded random mix of logs, replays, edits, moves and deletes on the 2,000-entry fixture. After
    /// every 75 operations the stored summaries must equal a full recomputation and an independent
    /// in-memory model (§12: verify incremental vs full aggregate equivalence).
    @Test(arguments: PersistenceFramework.allCases)
    func incrementalSummariesEqualFullRecomputation(_ framework: PersistenceFramework) async throws {
        let layout = try TestStores.temporaryLayout("equivalence")
        defer { TestStores.remove(layout) }
        let store = try await TestStores.seeded(framework, layout)
        var reference = Dictionary(uniqueKeysWithValues: fixture.entries.map { ($0.entryID, $0) })
        #expect(try await store.allSummaryTotals() == EntryRules.totals(of: reference.values))

        var random = SeededGenerator(seed: 42)
        let trackers = fixture.trackers.filter { $0.typeID != "steps" }
        var logged: [LogEntryCommand] = []
        var edits: [UpdateEntryCommand] = []
        for step in 1...300 {
            let roll = random.int(below: 100)
            let live = reference.values.filter { $0.deletedAt == nil }
            if roll < 40 || live.isEmpty {
                let tracker = random.pick(trackers)
                let commands = (0..<(roll < 5 ? 5 : 1)).map { _ in
                    logCommand(
                        tracker, Double(random.int(in: 1...500)),
                        on: fixture.spec.startDay.adding(days: random.int(below: fixture.spec.dayCount)),
                        plus: Double(random.int(below: 3_600)))
                }
                let outcomes = try await store.log(commands, fault: .none)
                #expect(outcomes.allSatisfy { $0 == .applied })
                for command in commands {
                    let zone = try EntryRules.timeZone(command.timeZoneID)
                    reference[command.entryID] = EntryValue(
                        entryID: command.entryID, trackerID: command.trackerID, operationID: command.operationID,
                        timestamp: command.timestamp, localDay: .containing(command.timestamp, in: zone),
                        timeZoneID: command.timeZoneID, quantity: command.quantity, unit: command.unit,
                        source: command.source, note: nil, revision: 1, createdAt: Date(), updatedAt: Date(),
                        deletedAt: nil)
                }
                logged += commands
            } else if roll < 50, !logged.isEmpty {
                let replay = logged[random.int(below: logged.count)]
                #expect(try await store.log([replay], fault: .none) == [.duplicate])
            } else if roll < 70 {
                let target = live.sorted { $0.entryID.uuidString < $1.entryID.uuidString }[
                    random.int(below: live.count)]
                let edit = UpdateEntryCommand(
                    operationID: UUID(), entryID: target.entryID,
                    quantity: random.int(below: 2) == 0 ? Double(random.int(in: 1...500)) : nil,
                    timestamp: target.timestamp.addingTimeInterval(Double(random.int(in: -3...3)) * 86_400),
                    timeZoneID: nil)
                #expect(try await store.update(edit) == .applied)
                let tracker = fixture.trackers.first { $0.trackerID == target.trackerID }!
                reference[target.entryID] = try EntryRules.applying(edit, to: target, tracker: tracker, now: Date())
                edits.append(edit)
            } else if roll < 80, !edits.isEmpty {
                #expect(try await store.update(edits[random.int(below: edits.count)]) == .duplicate)
            } else {
                let target = live.sorted { $0.entryID.uuidString < $1.entryID.uuidString }[
                    random.int(below: live.count)]
                #expect(
                    try await store.delete(DeleteEntryCommand(operationID: UUID(), entryID: target.entryID)) == .applied
                )
                reference[target.entryID]?.deletedAt = Date()
            }
            if step % 75 == 0 {
                let stored = try await store.allSummaryTotals()
                #expect(stored == EntryRules.totals(of: reference.values), "step \(step)")
                #expect(stored == (try await store.recomputeAllTotalsFromEntries()), "step \(step)")
                #expect(
                    try await store.entryCount(includingDeleted: false)
                        == reference.values.filter { $0.deletedAt == nil }.count)
            }
        }
        try await store.close()
    }

    @Test(arguments: PersistenceFramework.allCases)
    func recordsAndSummariesSurviveReopen(_ framework: PersistenceFramework) async throws {
        let layout = try TestStores.temporaryLayout("reopen")
        defer { TestStores.remove(layout) }
        var store = try await TestStores.seeded(framework, layout)
        let summaries = try await store.allSummaryTotals()
        try await store.close()
        store = try TestStores.open(framework, layout)
        #expect(try await store.entryCount(includingDeleted: true) == fixture.entries.count)
        #expect(try await store.allSummaryTotals() == summaries)
        #expect(summaries == EntryRules.totals(of: fixture.entries))
        #expect(try await store.trackers().count == fixture.trackers.count)
        try await store.close()
    }

    @Test(arguments: PersistenceFramework.allCases)
    func rebuildingSummariesReproducesTheIncrementalResult(_ framework: PersistenceFramework) async throws {
        let layout = try TestStores.temporaryLayout("repair")
        defer { TestStores.remove(layout) }
        var store = try await TestStores.seeded(framework, layout)
        try await store.rebuildDerivedSummaries()
        #expect(try await store.allSummaryTotals() == EntryRules.totals(of: fixture.entries))
        try await store.close()
        store = try TestStores.open(framework, layout)
        #expect(try await store.allSummaryTotals() == EntryRules.totals(of: fixture.entries))
        try await store.close()
    }

    @Test(arguments: PersistenceFramework.allCases)
    func healthCacheImportIsIdempotentAndCheckpointIsAtomic(_ framework: PersistenceFramework) async throws {
        let layout = try TestStores.temporaryLayout("healthcache")
        defer { TestStores.remove(layout) }
        let cache = try PrototypeStores.openHealthCache(framework, layout: layout)
        let steps = fixture.healthSamples.filter { $0.typeID == SyntheticFixtureGenerator.stepsType }
        let first = HealthImportBatch(
            typeID: SyntheticFixtureGenerator.stepsType, samples: Array(steps.prefix(100)), deletedSampleIDs: [],
            anchor: Data([1]))

        await #expect(throws: PrototypeStoreError.injectedFault) {
            try await cache.importBatch(first, fault: .failBeforeSave)
        }
        #expect(try await cache.sampleCount() == 0)
        #expect(try await cache.checkpoint(typeID: first.typeID) == nil)

        #expect(
            try await cache.importBatch(first, fault: .none)
                == HealthImportOutcome(inserted: 100, skippedExisting: 0, deleted: 0))
        #expect(
            try await cache.importBatch(first, fault: .none)
                == HealthImportOutcome(inserted: 0, skippedExisting: 100, deleted: 0))
        let second = HealthImportBatch(
            typeID: first.typeID, samples: Array(steps.dropFirst(90).prefix(60)),
            deletedSampleIDs: steps.prefix(5).map(\.sampleID), anchor: Data([2]))
        #expect(
            try await cache.importBatch(second, fault: .none)
                == HealthImportOutcome(inserted: 50, skippedExisting: 10, deleted: 5))
        #expect(try await cache.sampleCount() == 145)
        let checkpoint = try #require(try await cache.checkpoint(typeID: first.typeID))
        #expect(checkpoint.anchor == Data([2]))
        #expect(checkpoint.sampleCount == 145)

        let day = steps[10].localDay
        let expected = steps.prefix(150).dropFirst(5).filter { $0.localDay == day }.map(\.quantity).reduce(0, +)
        #expect(try await cache.dailyTotal(typeID: first.typeID, on: day).total == expected)
        try await cache.close()
    }

    /// §12 and §14 two-store layout: separate files, cache excluded from backup, stable-ID references
    /// only, and the cache can be deleted and rebuilt without touching the primary store.
    @Test(arguments: PersistenceFramework.allCases)
    func healthCacheIsASeparateBackupExcludedStore(_ framework: PersistenceFramework) async throws {
        let layout = try TestStores.temporaryLayout("twostores")
        defer { TestStores.remove(layout) }
        let primary = try await TestStores.seeded(framework, layout)
        var cache = try PrototypeStores.openHealthCache(framework, layout: layout)
        let water = fixture.healthSamples.filter { $0.typeID == SyntheticFixtureGenerator.waterType }
        try await cache.importBatch(
            HealthImportBatch(
                typeID: SyntheticFixtureGenerator.waterType, samples: water, deletedSampleIDs: [], anchor: Data()),
            fault: .none)

        let files = FileManager.default
        #expect(files.fileExists(atPath: layout.primaryStoreURL(framework).path))
        #expect(files.fileExists(atPath: layout.healthCacheStoreURL(framework).path))
        #expect(
            try layout.healthCacheDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
                == true)
        #expect(
            try layout.primaryDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
                == false)
        #expect(Set(water.compactMap(\.trackerID)) == [self.water.trackerID])

        try await cache.close()
        try files.removeItem(at: layout.healthCacheDirectory)
        cache = try PrototypeStores.openHealthCache(framework, layout: layout)
        #expect(try await cache.sampleCount() == 0)
        #expect(
            try layout.healthCacheDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
                == true)
        #expect(try await primary.entryCount(includingDeleted: true) == fixture.entries.count)
        try await cache.close()
        try await primary.close()
    }

    /// §12 "indexes aligned with actual queries": the indexes behind the day, range, Today and goal
    /// lookups exist in SQLite, read from the store file itself.
    @Test(arguments: PersistenceFramework.allCases)
    func storesHaveTheIndexesTheQueriesUse(_ framework: PersistenceFramework) async throws {
        let layout = try TestStores.temporaryLayout("indexes")
        defer { TestStores.remove(layout) }
        try await TestStores.open(framework, layout).close()
        try await PrototypeStores.openHealthCache(framework, layout: layout).close()
        let primary = SQLiteInspector.indexes(layout.primaryStoreURL(framework)).joined(separator: "\n")
        let cache = SQLiteInspector.indexes(layout.healthCacheStoreURL(framework)).joined(separator: "\n")
        #expect(primary.contains("ON ZTRACKERENTRY (ZTRACKERID COLLATE BINARY ASC, ZLOCALDAY COLLATE BINARY ASC)"))
        #expect(primary.contains("ON ZDAILYSUMMARY (ZLOCALDAY COLLATE BINARY ASC)"))
        #expect(primary.contains("ON ZGOALREVISION (ZGOALID COLLATE BINARY ASC, ZEFFECTIVEDAY COLLATE BINARY ASC)"))
        #expect(cache.contains("ON ZHEALTHSAMPLE (ZTYPEID COLLATE BINARY ASC, ZLOCALDAY COLLATE BINARY ASC)"))
    }
}

struct LocalDayTests {
    @Test func dayArithmeticHandlesMonthEndsAndLeapDays() {
        let leap = LocalDay(year: 2024, month: 2, day: 28)
        #expect(leap.adding(days: 1) == LocalDay(year: 2024, month: 2, day: 29))
        #expect(leap.adding(days: 2) == LocalDay(year: 2024, month: 3, day: 1))
        #expect(LocalDay(year: 2025, month: 12, day: 31).adding(days: 1) == LocalDay(year: 2026, month: 1, day: 1))
        #expect(LocalDay(year: 2025, month: 3, day: 1).adding(days: -1) == LocalDay(year: 2025, month: 2, day: 28))
    }

    @Test func localDayUsesTheEntrysOwnTimeZone() {
        let instant = Date(timeIntervalSince1970: 1_741_500_000)  // 2025-03-09 06:00 UTC
        #expect(LocalDay.containing(instant, in: TimeZone(identifier: "America/Toronto")!) == LocalDay(key: 20_250_309))
        #expect(
            LocalDay.containing(instant, in: TimeZone(identifier: "America/Vancouver")!) == LocalDay(key: 20_250_308))
        #expect(LocalDay.containing(instant, in: TimeZone(identifier: "Asia/Tokyo")!) == LocalDay(key: 20_250_309))
    }
}
