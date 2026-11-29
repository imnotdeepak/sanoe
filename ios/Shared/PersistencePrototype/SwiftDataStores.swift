import Foundation
import SwiftData

/// SwiftData implementation of the primary store. Each operation uses a fresh `ModelContext` with
/// autosave off, so one call is one explicit transaction and never sees another call's stale objects.
actor SwiftDataPrimaryStore: PrimaryStorePrototype {
    nonisolated let framework = PersistenceFramework.swiftData
    private let container: ModelContainer
    private let author: String
    private var retries = 0

    init(storeURL: URL, author: String) throws {
        let schema = Schema(versionedSchema: SanoePrimarySchemaV2.self)
        // cloudKitDatabase .none: §14 forbids automatic CloudKit sync of personal health data.
        let configuration = ModelConfiguration(
            "SanoePrimary", schema: schema, url: storeURL, allowsSave: true, cloudKitDatabase: .none)
        container = try ModelContainer(
            for: schema, migrationPlan: SanoePrimaryMigrationPlan.self, configurations: [configuration])
        self.author = author
        try SwiftDataDerivedData.ensureSummaries(in: ModelContainerContext.make(container, author: author))
    }

    private func context() -> ModelContext { ModelContainerContext.make(container, author: author) }

    /// Runs one transaction, rolling back on failure and retrying save conflicts.
    private func write<T>(_ body: (ModelContext) throws -> T) throws -> T {
        for attempt in 1...SaveConflict.maxAttempts {
            let context = context()
            do {
                return try body(context)
            } catch {
                context.rollback()
                guard SaveConflict.isConflict(error), attempt < SaveConflict.maxAttempts else { throw error }
                retries += 1
            }
        }
        throw PrototypeStoreError.conflictRetriesExhausted(attempts: SaveConflict.maxAttempts)
    }

    func seed(trackers: [TrackerValue], goalRevisions: [GoalRevisionValue]) throws {
        try write { context in
            var models: [UUID: SDTracker] = [:]
            for tracker in trackers {
                let model = SDTracker(tracker)
                context.insert(model)
                models[tracker.trackerID] = model
            }
            for revision in goalRevisions {
                let model = SDGoalRevision(revision)
                context.insert(model)
                model.tracker = models[revision.trackerID]
            }
            try context.save()
        }
    }

    @discardableResult func importEntries(_ entries: [EntryValue]) throws -> Int {
        guard !entries.isEmpty else { return 0 }
        return try write { context in
            let existing = try Self.existingEntryIDs(entries.map(\.entryID), in: context)
            let inserts = entries.filter { !existing.contains($0.entryID) }
            guard !inserts.isEmpty else { return 0 }
            let current = try Self.daySnapshots(Set(inserts.map(\.summaryKey)), in: context)
            for entry in inserts { context.insert(SDEntry(entry)) }
            let totals = EntryRules.recomputedTotals(current: current, removing: [], adding: inserts)
            try Self.upsertSummaries(totals, in: context, now: Date())
            try context.save()
            return inserts.count
        }
    }

    func log(_ commands: [LogEntryCommand], fault: FaultInjection) throws -> [WriteOutcome] {
        guard !commands.isEmpty else { return [] }
        return try write { context in
            let now = Date()
            let trackers = try Self.trackers(Set(commands.map(\.trackerID)), in: context)
            let existing = try Self.existingEntryKeys(for: commands, in: context)
            let plan = try EntryRules.planLog(
                commands, trackers: trackers, existingOperationIDs: existing.operationIDs,
                existingEntryIDs: existing.entryIDs, now: now)
            guard !plan.inserts.isEmpty else { return plan.outcomes }
            let current = try Self.daySnapshots(Set(plan.inserts.map(\.summaryKey)), in: context)
            for entry in plan.inserts { context.insert(SDEntry(entry)) }
            let totals = EntryRules.recomputedTotals(current: current, removing: [], adding: plan.inserts)
            try Self.upsertSummaries(totals, in: context, now: now)
            if fault == .failBeforeSave { throw PrototypeStoreError.injectedFault }
            try context.save()
            return plan.outcomes
        }
    }

    func update(_ command: UpdateEntryCommand) throws -> WriteOutcome {
        try write { context in
            guard try !Self.operationApplied(command.operationID, in: context) else { return .duplicate }
            guard let model = try Self.entryModel(command.entryID, in: context), model.deletedAt == nil else {
                throw PrototypeStoreError.unknownEntry(command.entryID)
            }
            let before = EntryValue(model)
            guard let tracker = try Self.trackers([before.trackerID], in: context)[before.trackerID] else {
                throw PrototypeStoreError.unknownTracker(before.trackerID)
            }
            let now = Date()
            let after = try EntryRules.applying(command, to: before, tracker: tracker, now: now)
            let current = try Self.daySnapshots([before.summaryKey, after.summaryKey], in: context)
            model.quantity = after.quantity
            model.timestamp = after.timestamp
            model.timeZoneID = after.timeZoneID
            model.localDay = after.localDay.key
            model.revision = after.revision
            model.updatedAt = now
            let totals = EntryRules.recomputedTotals(current: current, removing: [before.entryID], adding: [after])
            try Self.upsertSummaries(totals, in: context, now: now)
            context.insert(SDAppliedOperation(operationID: command.operationID, kind: "update", appliedAt: now))
            try context.save()
            return .applied
        }
    }

    func delete(_ command: DeleteEntryCommand) throws -> WriteOutcome {
        try write { context in
            guard try !Self.operationApplied(command.operationID, in: context) else { return .duplicate }
            guard let model = try Self.entryModel(command.entryID, in: context), model.deletedAt == nil else {
                throw PrototypeStoreError.unknownEntry(command.entryID)
            }
            let before = EntryValue(model)
            let now = Date()
            let current = try Self.daySnapshots([before.summaryKey], in: context)
            model.deletedAt = now
            model.revision += 1
            model.updatedAt = now
            let totals = EntryRules.recomputedTotals(current: current, removing: [before.entryID], adding: [])
            try Self.upsertSummaries(totals, in: context, now: now)
            context.insert(SDAppliedOperation(operationID: command.operationID, kind: "delete", appliedAt: now))
            try context.save()
            return .applied
        }
    }

    func addGoalRevision(_ command: AddGoalRevisionCommand) throws -> WriteOutcome {
        try write { context in
            let operationID = command.operationID
            let replay = FetchDescriptor<SDGoalRevision>(predicate: #Predicate { $0.operationID == operationID })
            guard try context.fetchCount(replay) == 0 else { return .duplicate }
            let trackerID = command.trackerID
            var trackerFetch = FetchDescriptor<SDTracker>(predicate: #Predicate { $0.trackerID == trackerID })
            trackerFetch.fetchLimit = 1
            guard let tracker = try context.fetch(trackerFetch).first else {
                throw PrototypeStoreError.unknownTracker(trackerID)
            }
            let goalID = command.goalID
            var latest = FetchDescriptor<SDGoalRevision>(
                predicate: #Predicate { $0.goalID == goalID }, sortBy: [SortDescriptor(\.revision, order: .reverse)])
            latest.fetchLimit = 1
            let next = (try context.fetch(latest).first?.revision ?? 0) + 1
            let model = SDGoalRevision(
                GoalRevisionValue(
                    revisionID: command.revisionID, goalID: goalID, trackerID: trackerID, revision: next,
                    goalType: command.goalType, role: command.role, target: command.target, unit: command.unit,
                    effectiveDay: command.effectiveDay, safetyPolicyVersion: command.safetyPolicyVersion,
                    operationID: operationID, createdAt: Date()))
            context.insert(model)
            model.tracker = tracker
            try context.save()
            return .applied
        }
    }

    func entries(trackerID: UUID, on day: LocalDay) throws -> [EntryValue] {
        let key = day.key
        let descriptor = FetchDescriptor<SDEntry>(
            predicate: #Predicate { $0.trackerID == trackerID && $0.localDay == key && $0.deletedAt == nil },
            sortBy: [SortDescriptor(\.timestamp)])
        return try context().fetch(descriptor).map(EntryValue.init)
    }

    func entries(trackerID: UUID, from start: LocalDay, through end: LocalDay) throws -> [EntryValue] {
        let lower = start.key
        let upper = end.key
        let descriptor = FetchDescriptor<SDEntry>(
            predicate: #Predicate {
                $0.trackerID == trackerID && $0.localDay >= lower && $0.localDay <= upper && $0.deletedAt == nil
            },
            sortBy: [SortDescriptor(\.timestamp)])
        return try context().fetch(descriptor).map(EntryValue.init)
    }

    func entry(id: UUID) throws -> EntryValue? {
        try Self.entryModel(id, in: context()).map(EntryValue.init)
    }

    func entryCount(includingDeleted: Bool) throws -> Int {
        let descriptor =
            includingDeleted
            ? FetchDescriptor<SDEntry>() : FetchDescriptor<SDEntry>(predicate: #Predicate { $0.deletedAt == nil })
        return try context().fetchCount(descriptor)
    }

    func allEntries(includingDeleted: Bool) throws -> [EntryValue] {
        let descriptor =
            includingDeleted
            ? FetchDescriptor<SDEntry>() : FetchDescriptor<SDEntry>(predicate: #Predicate { $0.deletedAt == nil })
        var values: [EntryValue] = []
        try context().enumerate(descriptor, batchSize: 5_000) { values.append(EntryValue($0)) }
        return values
    }

    func dailyTotalsFromEntries(trackerID: UUID, from start: LocalDay, through end: LocalDay) throws
        -> [LocalDay: DayTotal]
    {
        let lower = start.key
        let upper = end.key
        var descriptor = FetchDescriptor<SDEntry>(
            predicate: #Predicate {
                $0.trackerID == trackerID && $0.localDay >= lower && $0.localDay <= upper && $0.deletedAt == nil
            })
        descriptor.propertiesToFetch = [\.localDay, \.quantity]
        var totals: [LocalDay: [Double]] = [:]
        for model in try context().fetch(descriptor) {
            totals[LocalDay(key: model.localDay), default: []].append(model.quantity)
        }
        return totals.mapValues { quantities in
            var total = DayTotal.zero
            for quantity in quantities.sorted() { total.add(quantity) }
            return total
        }
    }

    func dailyTotalsInStore(trackerID: UUID, from start: LocalDay, through end: LocalDay) throws
        -> [LocalDay: DayTotal]?
    {
        nil  // SwiftData has no aggregate or GROUP BY fetch.
    }

    func summaries(trackerID: UUID, from start: LocalDay, through end: LocalDay) throws -> [DailySummaryValue] {
        let lower = start.key
        let upper = end.key
        let descriptor = FetchDescriptor<SDDailySummary>(
            predicate: #Predicate { $0.trackerID == trackerID && $0.localDay >= lower && $0.localDay <= upper },
            sortBy: [SortDescriptor(\.localDay)])
        return try context().fetch(descriptor).map(DailySummaryValue.init)
    }

    func summaries(on day: LocalDay) throws -> [DailySummaryValue] {
        let key = day.key
        let descriptor = FetchDescriptor<SDDailySummary>(predicate: #Predicate { $0.localDay == key })
        return try context().fetch(descriptor).map(DailySummaryValue.init)
    }

    func allSummaryTotals() throws -> [SummaryKey: DayTotal] {
        var totals: [SummaryKey: DayTotal] = [:]
        for model in try context().fetch(FetchDescriptor<SDDailySummary>()) {
            totals[SummaryKey(trackerID: model.trackerID, localDay: LocalDay(key: model.localDay))] = DayTotal(
                total: model.total, entryCount: model.entryCount)
        }
        return totals
    }

    func recomputeAllTotalsFromEntries() throws -> [SummaryKey: DayTotal] {
        try SwiftDataDerivedData.totalsFromEntries(in: context())
    }

    func rebuildDerivedSummaries() throws {
        try write { context in try SwiftDataDerivedData.rebuildSummaries(in: context) }
    }

    func goalRevision(goalID: UUID, on day: LocalDay) throws -> GoalRevisionValue? {
        let key = day.key
        var descriptor = FetchDescriptor<SDGoalRevision>(
            predicate: #Predicate { $0.goalID == goalID && $0.effectiveDay <= key },
            sortBy: [SortDescriptor(\.effectiveDay, order: .reverse), SortDescriptor(\.revision, order: .reverse)])
        descriptor.fetchLimit = 1
        return try context().fetch(descriptor).first.map(GoalRevisionValue.init)
    }

    func goalRevisions(goalID: UUID) throws -> [GoalRevisionValue] {
        let descriptor = FetchDescriptor<SDGoalRevision>(
            predicate: #Predicate { $0.goalID == goalID }, sortBy: [SortDescriptor(\.revision)])
        return try context().fetch(descriptor).map(GoalRevisionValue.init)
    }

    func goalRevisionTrackerLinks() throws -> [UUID: UUID] {
        var links: [UUID: UUID] = [:]
        for model in try context().fetch(FetchDescriptor<SDGoalRevision>()) {
            if let tracker = model.tracker { links[model.revisionID] = tracker.trackerID }
        }
        return links
    }

    func trackers() throws -> [TrackerValue] {
        try context().fetch(FetchDescriptor<SDTracker>(sortBy: [SortDescriptor(\.typeID)])).map(TrackerValue.init)
    }

    func historyAuthors() throws -> [String] {
        try context().fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>()).compactMap(\.author)
    }

    func conflictRetryCount() -> Int { retries }

    func close() throws {}

    // MARK: Helpers (run inside the caller's transaction)

    private static func trackers(_ ids: Set<UUID>, in context: ModelContext) throws -> [UUID: TrackerValue] {
        let ids = Array(ids)
        let descriptor = FetchDescriptor<SDTracker>(predicate: #Predicate { ids.contains($0.trackerID) })
        var result: [UUID: TrackerValue] = [:]
        for model in try context.fetch(descriptor) { result[model.trackerID] = TrackerValue(model) }
        return result
    }

    /// Operation and entry IDs of stored entries that match any command, read in one fetch (one SQL
    /// statement). Two separate fetches can straddle another process's commit and see the entry ID
    /// without its operation ID, which misreads a duplicate as an entry-ID conflict.
    private static func existingEntryKeys(for commands: [LogEntryCommand], in context: ModelContext) throws
        -> (operationIDs: Set<UUID>, entryIDs: Set<UUID>)
    {
        let operations = commands.map(\.operationID)
        let entries = commands.map(\.entryID)
        var descriptor = FetchDescriptor<SDEntry>(
            predicate: #Predicate { operations.contains($0.operationID) || entries.contains($0.entryID) })
        descriptor.propertiesToFetch = [\.operationID, \.entryID]
        let rows = try context.fetch(descriptor)
        return (Set(rows.map(\.operationID)), Set(rows.map(\.entryID)))
    }

    private static func existingEntryIDs(_ ids: [UUID], in context: ModelContext) throws -> Set<UUID> {
        var descriptor = FetchDescriptor<SDEntry>(predicate: #Predicate { ids.contains($0.entryID) })
        descriptor.propertiesToFetch = [\.entryID]
        return Set(try context.fetch(descriptor).map(\.entryID))
    }

    private static func operationApplied(_ id: UUID, in context: ModelContext) throws -> Bool {
        try context.fetchCount(FetchDescriptor<SDAppliedOperation>(predicate: #Predicate { $0.operationID == id }))
            > 0
    }

    private static func entryModel(_ id: UUID, in context: ModelContext) throws -> SDEntry? {
        var descriptor = FetchDescriptor<SDEntry>(predicate: #Predicate { $0.entryID == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    /// Current (not deleted) entry quantities for each affected tracker-day, read before mutating.
    private static func daySnapshots(_ keys: Set<SummaryKey>, in context: ModelContext) throws
        -> [SummaryKey: [UUID: Double]]
    {
        var snapshots: [SummaryKey: [UUID: Double]] = [:]
        for key in keys {
            let trackerID = key.trackerID
            let day = key.localDay.key
            var descriptor = FetchDescriptor<SDEntry>(
                predicate: #Predicate { $0.trackerID == trackerID && $0.localDay == day && $0.deletedAt == nil })
            descriptor.propertiesToFetch = [\.entryID, \.quantity]
            var quantities: [UUID: Double] = [:]
            for model in try context.fetch(descriptor) { quantities[model.entryID] = model.quantity }
            snapshots[key] = quantities
        }
        return snapshots
    }

    private static func upsertSummaries(_ totals: [SummaryKey: DayTotal], in context: ModelContext, now: Date) throws {
        for (key, total) in totals {
            let trackerID = key.trackerID
            let day = key.localDay.key
            var descriptor = FetchDescriptor<SDDailySummary>(
                predicate: #Predicate { $0.trackerID == trackerID && $0.localDay == day })
            descriptor.fetchLimit = 1
            let existing = try context.fetch(descriptor).first
            if total.entryCount == 0 {
                if let existing { context.delete(existing) }
            } else if let existing {
                existing.total = total.total
                existing.entryCount = total.entryCount
                existing.algorithmVersion = EntryRules.summaryAlgorithmVersion
                existing.updatedAt = now
            } else {
                context.insert(
                    SDDailySummary(
                        key: key, total: total, algorithmVersion: EntryRules.summaryAlgorithmVersion, updatedAt: now))
            }
        }
    }
}

nonisolated enum ModelContainerContext {
    static func make(_ container: ModelContainer, author: String) -> ModelContext {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        context.author = author
        return context
    }
}

/// Derived-data maintenance shared by the migration stage and the open-time repair check.
nonisolated enum SwiftDataDerivedData {
    static let summaryMarker = "dailySummary"

    static func ensureSummaries(in context: ModelContext) throws {
        let name = summaryMarker
        let marker = try context.fetch(FetchDescriptor<SDDerivedDataState>(predicate: #Predicate { $0.name == name }))
        guard marker.first?.algorithmVersion != EntryRules.summaryAlgorithmVersion else { return }
        try rebuildSummaries(in: context)
    }

    static func totalsFromEntries(in context: ModelContext) throws -> [SummaryKey: DayTotal] {
        var descriptor = FetchDescriptor<SDEntry>(predicate: #Predicate { $0.deletedAt == nil })
        descriptor.propertiesToFetch = [\.trackerID, \.localDay, \.quantity]
        var grouped: [SummaryKey: [Double]] = [:]
        try context.enumerate(descriptor, batchSize: 5_000) { model in
            grouped[SummaryKey(trackerID: model.trackerID, localDay: LocalDay(key: model.localDay)), default: []]
                .append(model.quantity)
        }
        return grouped.mapValues { quantities in
            var total = DayTotal.zero
            for quantity in quantities.sorted() { total.add(quantity) }
            return total
        }
    }

    /// Replaces every daily summary with a recomputation from raw entries. The marker is cleared and
    /// saved first, so an interruption leaves "rebuild needed" rather than half-written summaries.
    static func rebuildSummaries(in context: ModelContext) throws {
        let name = summaryMarker
        try context.delete(model: SDDerivedDataState.self, where: #Predicate { $0.name == name })
        try context.save()
        try context.delete(model: SDDailySummary.self)
        let totals = try totalsFromEntries(in: context)
        let now = Date()
        for (key, total) in totals {
            context.insert(
                SDDailySummary(
                    key: key, total: total, algorithmVersion: EntryRules.summaryAlgorithmVersion, updatedAt: now))
        }
        context.insert(
            SDDerivedDataState(name: name, algorithmVersion: EntryRules.summaryAlgorithmVersion, updatedAt: now))
        try context.save()
    }
}

/// SwiftData implementation of the backup-excluded HealthKit cache store.
actor SwiftDataHealthCacheStore: HealthCacheStorePrototype {
    nonisolated let framework = PersistenceFramework.swiftData
    private let container: ModelContainer

    init(storeURL: URL) throws {
        let schema = Schema(versionedSchema: SanoeHealthCacheSchemaV1.self)
        let configuration = ModelConfiguration(
            "SanoeHealthKitCache", schema: schema, url: storeURL, allowsSave: true, cloudKitDatabase: .none)
        container = try ModelContainer(for: schema, configurations: [configuration])
    }

    private func context() -> ModelContext { ModelContainerContext.make(container, author: "healthkit-import") }

    func importBatch(_ batch: HealthImportBatch, fault: FaultInjection) throws -> HealthImportOutcome {
        let context = context()
        do {
            let ids = batch.samples.map(\.sampleID)
            var existingFetch = FetchDescriptor<SDHealthSample>(predicate: #Predicate { ids.contains($0.sampleID) })
            existingFetch.propertiesToFetch = [\.sampleID]
            let existing = Set(try context.fetch(existingFetch).map(\.sampleID))
            let inserts = batch.samples.filter { !existing.contains($0.sampleID) }
            for sample in inserts { context.insert(SDHealthSample(sample)) }
            let deletedIDs = batch.deletedSampleIDs
            let deleted = try context.fetch(
                FetchDescriptor<SDHealthSample>(predicate: #Predicate { deletedIDs.contains($0.sampleID) }))
            for model in deleted { context.delete(model) }
            let typeID = batch.typeID
            let checkpoint = try context.fetch(
                FetchDescriptor<SDImportCheckpoint>(predicate: #Predicate { $0.typeID == typeID })
            ).first
            let delta = inserts.count - deleted.count
            if let checkpoint {
                checkpoint.anchor = batch.anchor
                checkpoint.sampleCount += delta
                checkpoint.updatedAt = Date()
            } else {
                context.insert(
                    SDImportCheckpoint(typeID: typeID, anchor: batch.anchor, sampleCount: delta, updatedAt: Date()))
            }
            if fault == .failBeforeSave { throw PrototypeStoreError.injectedFault }
            try context.save()
            return HealthImportOutcome(
                inserted: inserts.count, skippedExisting: batch.samples.count - inserts.count, deleted: deleted.count)
        } catch {
            context.rollback()
            throw error
        }
    }

    func checkpoint(typeID: String) throws -> ImportCheckpointValue? {
        let descriptor = FetchDescriptor<SDImportCheckpoint>(predicate: #Predicate { $0.typeID == typeID })
        return try context().fetch(descriptor).first.map {
            ImportCheckpointValue(
                typeID: $0.typeID, anchor: $0.anchor, sampleCount: $0.sampleCount, updatedAt: $0.updatedAt)
        }
    }

    func dailyTotal(typeID: String, on day: LocalDay) throws -> DayTotal {
        let key = day.key
        var descriptor = FetchDescriptor<SDHealthSample>(
            predicate: #Predicate { $0.typeID == typeID && $0.localDay == key })
        descriptor.propertiesToFetch = [\.quantity]
        var total = DayTotal.zero
        for quantity in try context().fetch(descriptor).map(\.quantity).sorted() { total.add(quantity) }
        return total
    }

    func sampleCount() throws -> Int { try context().fetchCount(FetchDescriptor<SDHealthSample>()) }

    func close() throws {}
}
