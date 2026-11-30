import Foundation
import Testing

@testable import Sanoe

// P0.3 benchmarks at 100k entries. Run with ios/scripts/benchmark.sh, which runs each test in its own
// process (so memory peaks belong to one framework) in an optimized build. Skipped unless SANOE_BENCHMARK=1.

@Suite(.serialized, .enabled(if: BenchmarkEnvironment.isEnabled, "Set SANOE_BENCHMARK=1 to run benchmarks"))
struct CoreDataBenchmark {
    @Test(.timeLimit(.minutes(30))) func workload() async throws {
        try await PersistenceWorkload.run(.coreData)
    }

    @Test(.timeLimit(.minutes(30))) func migration() async throws {
        try await PersistenceWorkload.runMigration(.coreData)
    }
}

@Suite(.serialized, .enabled(if: BenchmarkEnvironment.isEnabled, "Set SANOE_BENCHMARK=1 to run benchmarks"))
struct SwiftDataBenchmark {
    @Test(.timeLimit(.minutes(30))) func workload() async throws {
        try await PersistenceWorkload.run(.swiftData)
    }

    @Test(.timeLimit(.minutes(30))) func migration() async throws {
        try await PersistenceWorkload.runMigration(.swiftData)
    }
}

enum PersistenceWorkload {
    static func run(_ framework: PersistenceFramework) async throws {
        let recorder = BenchmarkRecorder(suite: "workload", framework: framework)
        recorder.memory("start")
        let fixture = await recorder.once("fixture.generate100k") { SyntheticFixtureGenerator.make(.fiveYears) }
        recorder.setFixture(FixtureManifest(fixture))
        recorder.memory("fixture generated (100k values in memory)")
        let reference = EntryRules.totals(of: fixture.entries)
        let water = try #require(fixture.tracker("water"))
        let pushUps = try #require(fixture.tracker("push-ups"))
        let lastDay = fixture.spec.endDay
        let firstDay = fixture.spec.startDay
        var random = SeededGenerator(seed: 2_026)
        func randomDay(withinLast days: Int) -> LocalDay { lastDay.adding(days: -random.int(below: days)) }
        func anyDay(leaving tail: Int = 0) -> LocalDay {
            firstDay.adding(days: random.int(below: fixture.spec.dayCount - tail))
        }

        let layout = try TestStores.temporaryLayout("benchmark-\(framework.rawValue)")
        defer { TestStores.remove(layout) }
        var store = try await recorder.once("open.emptyStore") {
            try PrototypeStores.openPrimary(framework, layout: layout, author: "benchmark")
        }
        try await recorder.once("seed.trackersAndGoals") {
            try await store.seed(trackers: fixture.trackers, goalRevisions: fixture.goalRevisions)
        }

        // Insert: bulk import, one transaction per 1,000 entries, summaries maintained per batch.
        let batches = fixture.entries.chunked(1_000)
        let importStart = ContinuousClock.now
        try await recorder.measure(
            "import.entries.batch1000", iterations: batches.count,
            note: "context inserts; merge by entry ID; affected-day summaries recomputed in the same transaction"
        ) { index in
            try await store.importEntries(batches[index])
        }
        recorder.add(
            MetricResult(
                name: "import.entries.total100k", milliseconds: [recorder.milliseconds(importStart.duration(to: .now))],
                footprintAfterMB: MemoryProbe.footprint().current, note: "sum of the 100 batch transactions"))
        recorder.memory("after importing 100k entries")
        recorder.check("summaries.afterImport.matchReference", try await store.allSummaryTotals() == reference)
        recorder.count("entries.afterImport", try await store.entryCount(includingDeleted: true))
        recorder.count("summaries.afterImport", reference.count)

        // Reopen an existing 100k store and read Today (warm process and file cache; not a cold launch).
        try await recorder.measure(
            "open.existing100k.thenTodaySummaries", iterations: 5,
            note: "close, open container, fetch today's summaries; in-process, file cache warm"
        ) { _ in
            try await store.close()
            store = try PrototypeStores.openPrimary(framework, layout: layout, author: "benchmark")
            _ = try await store.summaries(on: lastDay)
        }

        // Reads.
        try await recorder.measure("query.today.summaries.allTrackers", iterations: 200) { _ in
            _ = try await store.summaries(on: lastDay)
        }
        try await recorder.measure("query.day.entries.water", iterations: 200) { _ in
            _ = try await store.entries(trackerID: water.trackerID, on: anyDay())
        }
        try await recorder.measure("query.range30.entries.water", iterations: 100) { _ in
            let start = anyDay(leaving: 30)
            _ = try await store.entries(trackerID: water.trackerID, from: start, through: start.adding(days: 29))
        }
        try await recorder.measure("query.range365.entries.water", iterations: 20) { _ in
            let start = anyDay(leaving: 365)
            _ = try await store.entries(trackerID: water.trackerID, from: start, through: start.adding(days: 364))
        }
        try await recorder.measure(
            "aggregate.range365.fromEntries.water", iterations: 20, note: "fetch raw entries, sum per day in Swift"
        ) { _ in
            let start = anyDay(leaving: 365)
            _ = try await store.dailyTotalsFromEntries(
                trackerID: water.trackerID, from: start, through: start.adding(days: 364))
        }
        try await recorder.measure(
            "aggregate.range365.fromSummaries.water", iterations: 100, note: "read 365 materialized DailySummary rows"
        ) { _ in
            let start = anyDay(leaving: 365)
            _ = try await store.summaries(trackerID: water.trackerID, from: start, through: start.adding(days: 364))
        }
        if try await store.dailyTotalsInStore(trackerID: water.trackerID, from: firstDay, through: lastDay) != nil {
            try await recorder.measure(
                "aggregate.range365.sqlGroupBy.water", iterations: 20, note: "SUM/COUNT GROUP BY day in SQLite"
            ) { _ in
                let start = anyDay(leaving: 365)
                _ = try await store.dailyTotalsInStore(
                    trackerID: water.trackerID, from: start, through: start.adding(days: 364))
            }
        } else {
            recorder.note("aggregate.range365.sqlGroupBy: not available (SwiftData has no aggregate fetch)")
        }
        try await recorder.measure(
            "aggregate.fullHistory.recomputeFromEntries", iterations: 3,
            note: "whole-history recomputation (repair path only; never on a UI path)"
        ) { _ in
            _ = try await store.recomputeAllTotalsFromEntries()
        }
        try await recorder.measure("query.count.entries", iterations: 20) { _ in
            _ = try await store.entryCount(includingDeleted: false)
        }
        let goalIDs = Array(Set(fixture.goalRevisions.map(\.goalID))).sorted { $0.uuidString < $1.uuidString }
        try await recorder.measure("query.goalRevision.onDay", iterations: 200) { _ in
            _ = try await store.goalRevision(goalID: goalIDs[random.int(below: goalIDs.count)], on: anyDay())
        }
        recorder.memory("after queries")

        // Writes against the 100k store: the hot path is one durable, idempotent log transaction.
        var logged: [LogEntryCommand] = []
        func newCommand(_ tracker: TrackerValue, _ quantity: Double, on day: LocalDay) -> LogEntryCommand {
            let calendar = Calendar.gregorian(in: TimeZone(identifier: "America/Toronto")!)
            let timestamp = calendar.date(
                from: DateComponents(year: day.year, month: day.month, day: day.day, hour: 7 + random.int(below: 14)))!
            return LogEntryCommand(
                operationID: random.uuid(), entryID: random.uuid(), trackerID: tracker.trackerID, timestamp: timestamp,
                timeZoneID: "America/Toronto", quantity: quantity, unit: tracker.canonicalUnit, source: .widget,
                note: nil)
        }
        try await recorder.measure(
            "write.log.single", iterations: 300, note: "validate + duplicate check + insert + day summary + save"
        ) { _ in
            let command = newCommand(water, 250, on: randomDay(withinLast: 30))
            let outcome = try await store.log([command], fault: .none)
            precondition(outcome == [.applied])
            logged.append(command)
        }
        try await recorder.measure("write.log.duplicateReplay", iterations: 200) { _ in
            let outcome = try await store.log([logged[random.int(below: logged.count)]], fault: .none)
            precondition(outcome == [.duplicate])
        }
        try await recorder.measure("write.log.batch10", iterations: 50, note: "10 entries, one transaction") { _ in
            let day = randomDay(withinLast: 30)
            let commands = (0..<10).map { _ in newCommand(pushUps, Double(10 + random.int(below: 20)), on: day) }
            _ = try await store.log(commands, fault: .none)
        }
        try await recorder.measure(
            "write.update.moveDay", iterations: 100, note: "edit quantity and time; recompute old and new day"
        ) { index in
            let target = logged[index]
            _ = try await store.update(
                UpdateEntryCommand(
                    operationID: random.uuid(), entryID: target.entryID, quantity: 300,
                    timestamp: target.timestamp.addingTimeInterval(86_400), timeZoneID: nil))
        }
        try await recorder.measure("write.delete", iterations: 100, note: "tombstone + day summary") { index in
            _ = try await store.delete(
                DeleteEntryCommand(operationID: random.uuid(), entryID: logged[100 + index].entryID))
        }
        recorder.memory("after writes")
        let live = try await store.entryCount(includingDeleted: false)
        recorder.count("entries.live.afterWrites", live)
        recorder.check("entries.live.afterWrites.expected", live == 100_000 + 300 + 500 - 100)
        recorder.check(
            "summaries.afterWrites.matchFullRecompute",
            try await store.allSummaryTotals() == (try await store.recomputeAllTotalsFromEntries()))
        recorder.count("conflictRetries", await store.conflictRetryCount())

        // Two-store layout: backup-excluded HealthKit cache next to the primary store.
        let cache = try await recorder.once("open.healthCache.empty") {
            try PrototypeStores.openHealthCache(framework, layout: layout)
        }
        var importBatches: [HealthImportBatch] = []
        for type in [SyntheticFixtureGenerator.stepsType, SyntheticFixtureGenerator.waterType] {
            for (index, chunk) in fixture.healthSamples.filter({ $0.typeID == type }).chunked(500).enumerated() {
                importBatches.append(
                    HealthImportBatch(
                        typeID: type, samples: chunk, deletedSampleIDs: [], anchor: Data([UInt8(index % 256)])))
            }
        }
        try await recorder.measure(
            "healthCache.import.batch500", iterations: importBatches.count,
            note: "samples + checkpoint in one transaction"
        ) { index in
            _ = try await cache.importBatch(importBatches[index], fault: .none)
        }
        try await recorder.measure("healthCache.import.replay500", iterations: 10, note: "all samples already stored") {
            index in
            _ = try await cache.importBatch(importBatches[index], fault: .none)
        }
        try await recorder.measure("healthCache.query.dayTotal.steps", iterations: 200) { _ in
            _ = try await cache.dailyTotal(typeID: SyntheticFixtureGenerator.stepsType, on: anyDay())
        }
        try await recorder.measure(
            "today.twoStores.summariesPlusHealthTotals", iterations: 200,
            note: "primary DailySummary rows + steps and water totals from the cache"
        ) { _ in
            _ = try await store.summaries(on: lastDay)
            _ = try await cache.dailyTotal(typeID: SyntheticFixtureGenerator.stepsType, on: lastDay)
            _ = try await cache.dailyTotal(typeID: SyntheticFixtureGenerator.waterType, on: lastDay)
        }
        recorder.count("healthSamples", try await cache.sampleCount())
        recorder.check("healthSamples.expected", try await cache.sampleCount() == fixture.healthSamples.count)
        recorder.check(
            "healthCache.excludedFromBackup",
            (try? layout.healthCacheDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup)
                == true)
        recorder.memory("after HealthKit cache phase")
        try await cache.close()
        try await store.close()
        recorder.recordStoreFiles("primary", layout.primaryStoreURL(framework))
        recorder.recordStoreFiles("healthCache", layout.healthCacheStoreURL(framework))
        recorder.recordIndexes(layout.primaryStoreURL(framework))

        // Core Data only: NSBatchInsertRequest straight to SQLite, then a GROUP BY summary rebuild.
        if framework == .coreData {
            let bulkLayout = try TestStores.temporaryLayout("benchmark-batch-insert")
            defer { TestStores.remove(bulkLayout) }
            let bulk = try PrototypeStores.openPrimary(.coreData, layout: bulkLayout, author: "benchmark")
            try await bulk.seed(trackers: fixture.trackers, goalRevisions: fixture.goalRevisions)
            let coreData = try #require(bulk as? CoreDataPrimaryStore)
            try await recorder.once(
                "import.entries.nsBatchInsert100k",
                note: "NSBatchInsertRequest + summary rebuild; no per-row validation"
            ) {
                try await coreData.batchInsertEntries(fixture.entries)
            }
            recorder.check("nsBatchInsert.summariesMatchReference", try await bulk.allSummaryTotals() == reference)
            try await bulk.close()
            recorder.memory("after NSBatchInsertRequest phase")
        }
        try recorder.publish()
    }

    /// V1 → V2 migration of a 100k-entry store, three times from identical copies.
    static func runMigration(_ framework: PersistenceFramework) async throws {
        let recorder = BenchmarkRecorder(suite: "migration", framework: framework)
        recorder.memory("start")
        let fixture = SyntheticFixtureGenerator.make(.fiveYears)
        recorder.setFixture(FixtureManifest(fixture))
        let reference = EntryRules.totals(of: fixture.entries)
        let source = try TestStores.temporaryLayout("migration-source-\(framework.rawValue)")
        defer { TestStores.remove(source) }
        try await recorder.once("v1.seed100k", note: "prior-version store written with the V1 schema") {
            try V1StoreSeeder.seed(framework, fixture: fixture, at: source.primaryStoreURL(framework))
        }
        recorder.recordStoreFiles("v1", source.primaryStoreURL(framework))
        recorder.memory("after V1 seed")

        var runs: [StoreLayout] = []
        for run in 0..<3 {
            let layout = try TestStores.temporaryLayout("migration-run\(run)-\(framework.rawValue)")
            try FileManager.default.removeItem(at: layout.primaryDirectory)
            try FileManager.default.copyItem(at: source.primaryDirectory, to: layout.primaryDirectory)
            runs.append(layout)
        }
        defer {
            for layout in runs { TestStores.remove(layout) }
        }
        var stores: [any PrimaryStorePrototype] = []
        try await recorder.measure(
            "migrate.v1ToV2.100k", iterations: runs.count,
            note: "open with V2 + migration plan: lightweight changes, then DailySummary backfill"
        ) { index in
            stores.append(try PrototypeStores.openPrimary(framework, layout: runs[index], author: "benchmark"))
        }
        recorder.memory("after migrations")
        for (index, store) in stores.enumerated() {
            recorder.check("run\(index).entryCount", try await store.entryCount(includingDeleted: true) == 100_000)
            recorder.check("run\(index).summariesMatchReference", try await store.allSummaryTotals() == reference)
        }
        let migrated = Dictionary(
            uniqueKeysWithValues: try await stores[0].allEntries(includingDeleted: true).map { ($0.entryID, $0) })
        let identical = fixture.entries.allSatisfy { migrated[$0.entryID] == $0 }
        recorder.check("run0.everyEntryIdenticalAfterMigration", identical && migrated.count == fixture.entries.count)
        for store in stores { try await store.close() }
        recorder.recordStoreFiles("v2", runs[0].primaryStoreURL(framework))
        recorder.recordIndexes(runs[0].primaryStoreURL(framework))
        try recorder.publish()
    }
}
