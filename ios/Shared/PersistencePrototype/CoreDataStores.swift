import CoreData
import Foundation

nonisolated enum CoreDataStack {
    static func description(for storeURL: URL) -> NSPersistentStoreDescription {
        let description = NSPersistentStoreDescription(url: storeURL)
        description.type = NSSQLiteStoreType
        description.shouldAddStoreAsynchronously = false
        description.shouldMigrateStoreAutomatically = true
        description.shouldInferMappingModelAutomatically = true
        // History lets another process (widget, app) see what changed and who changed it.
        description.setOption(true as NSNumber, forKey: NSPersistentHistoryTrackingKey)
        description.setOption(true as NSNumber, forKey: NSPersistentStoreRemoteChangeNotificationPostOptionKey)
        // Readable after first unlock so widget and background writes work while locked (P0.4/P0.7 verify).
        description.setOption(
            FileProtectionType.completeUntilFirstUserAuthentication.rawValue as NSString,
            forKey: NSPersistentStoreFileProtectionKey)
        return description
    }

    static func loadPrimary(at storeURL: URL) throws -> NSPersistentContainer {
        let container = NSPersistentContainer(name: "SanoePrimary", managedObjectModel: CoreDataModels.primaryV2)
        let description = description(for: storeURL)
        description.setOption(
            CoreDataMigrations.primaryManager(), forKey: NSPersistentStoreStagedMigrationManagerOptionKey)
        container.persistentStoreDescriptions = [description]
        try load(container)
        return container
    }

    /// Opens a store with the V1 model and no migration (tests that create "prior version" data).
    static func loadPrimaryV1(at storeURL: URL) throws -> NSPersistentContainer {
        let container = NSPersistentContainer(name: "SanoePrimaryV1", managedObjectModel: CoreDataModels.primaryV1)
        container.persistentStoreDescriptions = [description(for: storeURL)]
        try load(container)
        return container
    }

    static func loadHealthCache(at storeURL: URL) throws -> NSPersistentContainer {
        let container = NSPersistentContainer(
            name: "SanoeHealthKitCache", managedObjectModel: CoreDataModels.healthCache)
        container.persistentStoreDescriptions = [description(for: storeURL)]
        try load(container)
        return container
    }

    private final class LoadError: @unchecked Sendable {
        var error: (any Error)?
    }

    private static func load(_ container: NSPersistentContainer) throws {
        let result = LoadError()
        container.loadPersistentStores { _, error in result.error = error }
        if let error = result.error { throw error }
    }

    static func close(_ container: NSPersistentContainer) throws {
        let coordinator = container.persistentStoreCoordinator
        for store in coordinator.persistentStores { try coordinator.remove(store) }
    }

    static func insert<T: NSManagedObject>(_ type: T.Type, entity: String, into context: NSManagedObjectContext) -> T {
        guard let object = NSEntityDescription.insertNewObject(forEntityName: entity, into: context) as? T else {
            fatalError("Entity \(entity) is not backed by \(T.self)")
        }
        return object
    }
}

nonisolated enum CoreDataMigrations {
    /// V1 → V2 as one custom stage: Core Data performs the lightweight part (rename, new attributes and
    /// entities), then `didMigrateHandler` backfills the new DailySummary entity.
    static func primaryManager() -> NSStagedMigrationManager {
        let v1 = CoreDataModels.primaryV1
        let v2 = CoreDataModels.primaryV2
        let stage = NSCustomMigrationStage(
            migratingFrom: NSManagedObjectModelReference(model: v1, versionChecksum: v1.versionChecksum),
            to: NSManagedObjectModelReference(model: v2, versionChecksum: v2.versionChecksum))
        stage.label = "SanoePrimary v1 to v2"
        stage.didMigrateHandler = { manager, _ in
            guard let container = manager.container else { return }
            try MigrationFaults.check(container.persistentStoreDescriptions.first?.url)
            let context = container.newBackgroundContext()
            try context.performAndWait { try CoreDataDerivedData.rebuildSummaries(in: context) }
        }
        return NSStagedMigrationManager([stage])
    }
}

/// Core Data implementation of the primary store. Each operation runs on a fresh private-queue context
/// with the error merge policy, so a conflicting write from another context or process fails the save
/// (optimistic locking, uniqueness constraints) and is retried from fresh data instead of overwriting.
actor CoreDataPrimaryStore: PrimaryStorePrototype {
    nonisolated let framework = PersistenceFramework.coreData
    private let container: NSPersistentContainer
    private let author: String
    private var retries = 0

    init(storeURL: URL, author: String) throws {
        container = try CoreDataStack.loadPrimary(at: storeURL)
        self.author = author
        let context = Self.makeContext(container, author: author)
        try context.performAndWait { try CoreDataDerivedData.ensureSummaries(in: context) }
    }

    private static func makeContext(_ container: NSPersistentContainer, author: String) -> NSManagedObjectContext {
        let context = container.newBackgroundContext()
        context.transactionAuthor = author
        context.mergePolicy = NSMergePolicy.error
        context.undoManager = nil
        return context
    }

    // `performAndWait` runs its closure synchronously on the context queue, so `body` never escapes.
    private func read<T>(_ body: (NSManagedObjectContext) throws -> T) throws -> T {
        let context = Self.makeContext(container, author: author)
        return try withoutActuallyEscaping(body) { body in
            nonisolated(unsafe) let body = body
            return try context.performAndWait { try body(context) }
        }
    }

    /// Runs one transaction, rolling back on failure and retrying save conflicts from fresh data.
    private func write<T>(_ body: (NSManagedObjectContext) throws -> T) async throws -> T {
        for attempt in 1...SaveConflict.maxAttempts {
            let context = Self.makeContext(container, author: author)
            do {
                return try withoutActuallyEscaping(body) { body in
                    nonisolated(unsafe) let body = body
                    return try context.performAndWait {
                        do {
                            return try body(context)
                        } catch {
                            context.rollback()
                            throw error
                        }
                    }
                }
            } catch {
                guard SaveConflict.isConflict(error), attempt < SaveConflict.maxAttempts else { throw error }
                retries += 1
                try await Task.sleep(for: SaveConflict.backoff(beforeRetry: attempt))
            }
        }
        throw PrototypeStoreError.conflictRetriesExhausted(attempts: SaveConflict.maxAttempts)
    }

    func seed(trackers: [TrackerValue], goalRevisions: [GoalRevisionValue]) async throws {
        try await write { context in
            var objects: [UUID: CDTrackerInstance] = [:]
            for tracker in trackers {
                let object = CoreDataStack.insert(CDTrackerInstance.self, entity: "TrackerInstance", into: context)
                object.trackerID = tracker.trackerID
                object.typeID = tracker.typeID
                object.name = tracker.name
                object.canonicalUnit = tracker.canonicalUnit.rawValue
                object.isArchived = tracker.isArchived
                object.createdAt = tracker.createdAt
                object.updatedAt = tracker.updatedAt
                objects[tracker.trackerID] = object
            }
            for revision in goalRevisions {
                let object = CoreDataStack.insert(CDGoalRevision.self, entity: "GoalRevision", into: context)
                revision.write(to: object)
                object.tracker = objects[revision.trackerID]
            }
            try context.save()
        }
    }

    @discardableResult func importEntries(_ entries: [EntryValue]) async throws -> Int {
        guard !entries.isEmpty else { return 0 }
        return try await write { context in
            let existing = try Self.existingValues(
                "entryID", in: "TrackerEntry", matching: entries.map(\.entryID), context)
            let inserts = entries.filter { !existing.contains($0.entryID) }
            guard !inserts.isEmpty else { return 0 }
            let current = try Self.daySnapshots(Set(inserts.map(\.summaryKey)), in: context)
            for entry in inserts {
                entry.write(to: CoreDataStack.insert(CDTrackerEntry.self, entity: "TrackerEntry", into: context))
            }
            let totals = EntryRules.recomputedTotals(current: current, removing: [], adding: inserts)
            try Self.upsertSummaries(totals, in: context, now: Date())
            try context.save()
            return inserts.count
        }
    }

    /// Core Data-only bulk path: `NSBatchInsertRequest` writes straight to SQLite (no managed objects),
    /// then summaries are rebuilt with a GROUP BY. Used to compare against context inserts.
    func batchInsertEntries(_ entries: [EntryValue]) async throws {
        try read { context in
            var index = 0
            let request = NSBatchInsertRequest(entityName: "TrackerEntry") { (object: NSManagedObject) -> Bool in
                guard index < entries.count, let entry = object as? CDTrackerEntry else { return true }
                entries[index].write(to: entry)
                index += 1
                return false
            }
            request.resultType = .count
            try context.execute(request)
        }
        try await rebuildDerivedSummaries()
    }

    func log(_ commands: [LogEntryCommand], fault: FaultInjection) async throws -> [WriteOutcome] {
        guard !commands.isEmpty else { return [] }
        return try await write { context in
            let now = Date()
            let trackers = try Self.trackers(Set(commands.map(\.trackerID)), in: context)
            let existing = try Self.existingEntryKeys(for: commands, in: context)
            let plan = try EntryRules.planLog(
                commands, trackers: trackers, existingOperationIDs: existing.operationIDs,
                existingEntryIDs: existing.entryIDs, now: now)
            guard !plan.inserts.isEmpty else { return plan.outcomes }
            let current = try Self.daySnapshots(Set(plan.inserts.map(\.summaryKey)), in: context)
            for entry in plan.inserts {
                entry.write(to: CoreDataStack.insert(CDTrackerEntry.self, entity: "TrackerEntry", into: context))
            }
            let totals = EntryRules.recomputedTotals(current: current, removing: [], adding: plan.inserts)
            try Self.upsertSummaries(totals, in: context, now: now)
            if fault == .failBeforeSave { throw PrototypeStoreError.injectedFault }
            try context.save()
            return plan.outcomes
        }
    }

    func update(_ command: UpdateEntryCommand) async throws -> WriteOutcome {
        try await write { context in
            guard try !Self.operationApplied(command.operationID, in: context) else { return .duplicate }
            guard let object = try Self.entryObject(command.entryID, in: context), object.deletedAt == nil else {
                throw PrototypeStoreError.unknownEntry(command.entryID)
            }
            let before = EntryValue(object)
            guard let tracker = try Self.trackers([before.trackerID], in: context)[before.trackerID] else {
                throw PrototypeStoreError.unknownTracker(before.trackerID)
            }
            let now = Date()
            let after = try EntryRules.applying(command, to: before, tracker: tracker, now: now)
            let current = try Self.daySnapshots([before.summaryKey, after.summaryKey], in: context)
            after.write(to: object)
            let totals = EntryRules.recomputedTotals(current: current, removing: [before.entryID], adding: [after])
            try Self.upsertSummaries(totals, in: context, now: now)
            Self.recordOperation(command.operationID, kind: "update", at: now, in: context)
            try context.save()
            return .applied
        }
    }

    func delete(_ command: DeleteEntryCommand) async throws -> WriteOutcome {
        try await write { context in
            guard try !Self.operationApplied(command.operationID, in: context) else { return .duplicate }
            guard let object = try Self.entryObject(command.entryID, in: context), object.deletedAt == nil else {
                throw PrototypeStoreError.unknownEntry(command.entryID)
            }
            let before = EntryValue(object)
            let now = Date()
            let current = try Self.daySnapshots([before.summaryKey], in: context)
            object.deletedAt = now
            object.revision += 1
            object.updatedAt = now
            let totals = EntryRules.recomputedTotals(current: current, removing: [before.entryID], adding: [])
            try Self.upsertSummaries(totals, in: context, now: now)
            Self.recordOperation(command.operationID, kind: "delete", at: now, in: context)
            try context.save()
            return .applied
        }
    }

    func addGoalRevision(_ command: AddGoalRevisionCommand) async throws -> WriteOutcome {
        try await write { context in
            let replay = NSFetchRequest<CDGoalRevision>(entityName: "GoalRevision")
            replay.predicate = NSPredicate(format: "operationID == %@", command.operationID as NSUUID)
            guard try context.count(for: replay) == 0 else { return .duplicate }
            let trackerFetch = NSFetchRequest<CDTrackerInstance>(entityName: "TrackerInstance")
            trackerFetch.predicate = NSPredicate(format: "trackerID == %@", command.trackerID as NSUUID)
            trackerFetch.fetchLimit = 1
            guard let tracker = try context.fetch(trackerFetch).first else {
                throw PrototypeStoreError.unknownTracker(command.trackerID)
            }
            let latest = NSFetchRequest<CDGoalRevision>(entityName: "GoalRevision")
            latest.predicate = NSPredicate(format: "goalID == %@", command.goalID as NSUUID)
            latest.sortDescriptors = [NSSortDescriptor(key: "revision", ascending: false)]
            latest.fetchLimit = 1
            let next = Int(try context.fetch(latest).first?.revision ?? 0) + 1
            let object = CoreDataStack.insert(CDGoalRevision.self, entity: "GoalRevision", into: context)
            GoalRevisionValue(
                revisionID: command.revisionID, goalID: command.goalID, trackerID: command.trackerID, revision: next,
                goalType: command.goalType, role: command.role, target: command.target, unit: command.unit,
                effectiveDay: command.effectiveDay, safetyPolicyVersion: command.safetyPolicyVersion,
                operationID: command.operationID, createdAt: Date()
            ).write(to: object)
            object.tracker = tracker
            try context.save()
            return .applied
        }
    }

    func entries(trackerID: UUID, on day: LocalDay) throws -> [EntryValue] {
        try read { context in
            let request = NSFetchRequest<CDTrackerEntry>(entityName: "TrackerEntry")
            request.predicate = NSPredicate(
                format: "trackerID == %@ AND localDay == %d AND deletedAt == nil", trackerID as NSUUID, day.key)
            request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: true)]
            request.returnsObjectsAsFaults = false
            return try context.fetch(request).map(EntryValue.init)
        }
    }

    func entries(trackerID: UUID, from start: LocalDay, through end: LocalDay) throws -> [EntryValue] {
        try read { context in
            let request = NSFetchRequest<CDTrackerEntry>(entityName: "TrackerEntry")
            request.predicate = Self.rangePredicate(trackerID, start, end)
            request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: true)]
            request.returnsObjectsAsFaults = false
            return try context.fetch(request).map(EntryValue.init)
        }
    }

    func entry(id: UUID) throws -> EntryValue? {
        try read { context in try Self.entryObject(id, in: context).map(EntryValue.init) }
    }

    func entryCount(includingDeleted: Bool) throws -> Int {
        try read { context in
            let request = NSFetchRequest<CDTrackerEntry>(entityName: "TrackerEntry")
            if !includingDeleted { request.predicate = NSPredicate(format: "deletedAt == nil") }
            return try context.count(for: request)
        }
    }

    func allEntries(includingDeleted: Bool) throws -> [EntryValue] {
        try read { context in
            let request = NSFetchRequest<CDTrackerEntry>(entityName: "TrackerEntry")
            if !includingDeleted { request.predicate = NSPredicate(format: "deletedAt == nil") }
            request.fetchBatchSize = 5_000
            return try context.fetch(request).map(EntryValue.init)
        }
    }

    func dailyTotalsFromEntries(trackerID: UUID, from start: LocalDay, through end: LocalDay) throws
        -> [LocalDay: DayTotal]
    {
        try read { context in
            let request = NSFetchRequest<NSDictionary>(entityName: "TrackerEntry")
            request.resultType = .dictionaryResultType
            request.predicate = Self.rangePredicate(trackerID, start, end)
            request.propertiesToFetch = ["localDay", "quantity"]
            var grouped: [LocalDay: [Double]] = [:]
            for row in try context.fetch(request) {
                guard let day = row["localDay"] as? Int32, let quantity = row["quantity"] as? Double else { continue }
                grouped[LocalDay(key: day), default: []].append(quantity)
            }
            return grouped.mapValues { quantities in
                var total = DayTotal.zero
                for quantity in quantities.sorted() { total.add(quantity) }
                return total
            }
        }
    }

    func dailyTotalsInStore(trackerID: UUID, from start: LocalDay, through end: LocalDay) throws
        -> [LocalDay: DayTotal]?
    {
        try read { context in
            var totals: [LocalDay: DayTotal] = [:]
            for row in try CoreDataDerivedData.groupedTotals(
                predicate: Self.rangePredicate(trackerID, start, end), context)
            {
                totals[row.key.localDay] = row.value
            }
            return totals
        }
    }

    func summaries(trackerID: UUID, from start: LocalDay, through end: LocalDay) throws -> [DailySummaryValue] {
        try read { context in
            let request = NSFetchRequest<CDDailySummary>(entityName: "DailySummary")
            request.predicate = NSPredicate(
                format: "trackerID == %@ AND localDay >= %d AND localDay <= %d", trackerID as NSUUID, start.key, end.key
            )
            request.sortDescriptors = [NSSortDescriptor(key: "localDay", ascending: true)]
            request.returnsObjectsAsFaults = false
            return try context.fetch(request).map(DailySummaryValue.init)
        }
    }

    func summaries(on day: LocalDay) throws -> [DailySummaryValue] {
        try read { context in
            let request = NSFetchRequest<CDDailySummary>(entityName: "DailySummary")
            request.predicate = NSPredicate(format: "localDay == %d", day.key)
            request.returnsObjectsAsFaults = false
            return try context.fetch(request).map(DailySummaryValue.init)
        }
    }

    func allSummaryTotals() throws -> [SummaryKey: DayTotal] {
        try read { context in
            let request = NSFetchRequest<CDDailySummary>(entityName: "DailySummary")
            request.returnsObjectsAsFaults = false
            var totals: [SummaryKey: DayTotal] = [:]
            for object in try context.fetch(request) {
                totals[SummaryKey(trackerID: object.trackerID, localDay: LocalDay(key: object.localDay))] = DayTotal(
                    total: object.total, entryCount: Int(object.entryCount))
            }
            return totals
        }
    }

    func recomputeAllTotalsFromEntries() throws -> [SummaryKey: DayTotal] {
        try read { context in try CoreDataDerivedData.totalsFromEntries(in: context) }
    }

    func rebuildDerivedSummaries() async throws {
        try await write { context in try CoreDataDerivedData.rebuildSummaries(in: context) }
    }

    func goalRevision(goalID: UUID, on day: LocalDay) throws -> GoalRevisionValue? {
        try read { context in
            let request = NSFetchRequest<CDGoalRevision>(entityName: "GoalRevision")
            request.predicate = NSPredicate(format: "goalID == %@ AND effectiveDay <= %d", goalID as NSUUID, day.key)
            request.sortDescriptors = [
                NSSortDescriptor(key: "effectiveDay", ascending: false),
                NSSortDescriptor(key: "revision", ascending: false),
            ]
            request.fetchLimit = 1
            return try context.fetch(request).first.map(GoalRevisionValue.init)
        }
    }

    func goalRevisions(goalID: UUID) throws -> [GoalRevisionValue] {
        try read { context in
            let request = NSFetchRequest<CDGoalRevision>(entityName: "GoalRevision")
            request.predicate = NSPredicate(format: "goalID == %@", goalID as NSUUID)
            request.sortDescriptors = [NSSortDescriptor(key: "revision", ascending: true)]
            return try context.fetch(request).map(GoalRevisionValue.init)
        }
    }

    func goalRevisionTrackerLinks() throws -> [UUID: UUID] {
        try read { context in
            var links: [UUID: UUID] = [:]
            for object in try context.fetch(NSFetchRequest<CDGoalRevision>(entityName: "GoalRevision")) {
                if let tracker = object.tracker { links[object.revisionID] = tracker.trackerID }
            }
            return links
        }
    }

    func trackers() throws -> [TrackerValue] {
        try read { context in
            let request = NSFetchRequest<CDTrackerInstance>(entityName: "TrackerInstance")
            request.sortDescriptors = [NSSortDescriptor(key: "typeID", ascending: true)]
            return try context.fetch(request).map(TrackerValue.init)
        }
    }

    func historyAuthors() throws -> [String] {
        try read { context in
            let request = NSPersistentHistoryChangeRequest.fetchHistory(after: .distantPast)
            request.resultType = .transactionsOnly
            let result = try context.execute(request) as? NSPersistentHistoryResult
            let transactions = result?.result as? [NSPersistentHistoryTransaction] ?? []
            return transactions.compactMap(\.author)
        }
    }

    func conflictRetryCount() -> Int { retries }

    func close() throws { try CoreDataStack.close(container) }

    // MARK: Helpers (run inside the caller's context queue)

    private static func rangePredicate(_ trackerID: UUID, _ start: LocalDay, _ end: LocalDay) -> NSPredicate {
        NSPredicate(
            format: "trackerID == %@ AND localDay >= %d AND localDay <= %d AND deletedAt == nil", trackerID as NSUUID,
            start.key, end.key)
    }

    private static func trackers(_ ids: Set<UUID>, in context: NSManagedObjectContext) throws -> [UUID: TrackerValue] {
        let request = NSFetchRequest<CDTrackerInstance>(entityName: "TrackerInstance")
        request.predicate = NSPredicate(format: "trackerID IN %@", ids.map { $0 as NSUUID })
        var result: [UUID: TrackerValue] = [:]
        for object in try context.fetch(request) { result[object.trackerID] = TrackerValue(object) }
        return result
    }

    private static func existingValues(
        _ key: String, in entity: String, matching ids: [UUID], _ context: NSManagedObjectContext
    ) throws -> Set<UUID> {
        let request = NSFetchRequest<NSDictionary>(entityName: entity)
        request.resultType = .dictionaryResultType
        request.predicate = NSPredicate(format: "%K IN %@", key, ids.map { $0 as NSUUID })
        request.propertiesToFetch = [key]
        return Set(try context.fetch(request).compactMap { $0[key] as? UUID })
    }

    /// Operation and entry IDs of stored entries that match any command, read in one fetch (one SQL
    /// statement). Two separate fetches can straddle another process's commit and see the entry ID
    /// without its operation ID, which misreads a duplicate as an entry-ID conflict.
    private static func existingEntryKeys(for commands: [LogEntryCommand], in context: NSManagedObjectContext)
        throws -> (operationIDs: Set<UUID>, entryIDs: Set<UUID>)
    {
        let request = NSFetchRequest<NSDictionary>(entityName: "TrackerEntry")
        request.resultType = .dictionaryResultType
        request.predicate = NSPredicate(
            format: "operationID IN %@ OR entryID IN %@", commands.map { $0.operationID as NSUUID },
            commands.map { $0.entryID as NSUUID })
        request.propertiesToFetch = ["operationID", "entryID"]
        var operationIDs = Set<UUID>()
        var entryIDs = Set<UUID>()
        for row in try context.fetch(request) {
            if let operationID = row["operationID"] as? UUID { operationIDs.insert(operationID) }
            if let entryID = row["entryID"] as? UUID { entryIDs.insert(entryID) }
        }
        return (operationIDs, entryIDs)
    }

    private static func operationApplied(_ id: UUID, in context: NSManagedObjectContext) throws -> Bool {
        let request = NSFetchRequest<CDAppliedOperation>(entityName: "AppliedOperation")
        request.predicate = NSPredicate(format: "operationID == %@", id as NSUUID)
        return try context.count(for: request) > 0
    }

    private static func recordOperation(_ id: UUID, kind: String, at date: Date, in context: NSManagedObjectContext) {
        let object = CoreDataStack.insert(CDAppliedOperation.self, entity: "AppliedOperation", into: context)
        object.operationID = id
        object.kind = kind
        object.appliedAt = date
    }

    private static func entryObject(_ id: UUID, in context: NSManagedObjectContext) throws -> CDTrackerEntry? {
        let request = NSFetchRequest<CDTrackerEntry>(entityName: "TrackerEntry")
        request.predicate = NSPredicate(format: "entryID == %@", id as NSUUID)
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    private static func daySnapshots(_ keys: Set<SummaryKey>, in context: NSManagedObjectContext) throws
        -> [SummaryKey: [UUID: Double]]
    {
        var snapshots: [SummaryKey: [UUID: Double]] = [:]
        for key in keys {
            let request = NSFetchRequest<NSDictionary>(entityName: "TrackerEntry")
            request.resultType = .dictionaryResultType
            request.predicate = NSPredicate(
                format: "trackerID == %@ AND localDay == %d AND deletedAt == nil", key.trackerID as NSUUID,
                key.localDay.key)
            request.propertiesToFetch = ["entryID", "quantity"]
            var quantities: [UUID: Double] = [:]
            for row in try context.fetch(request) {
                if let id = row["entryID"] as? UUID, let quantity = row["quantity"] as? Double {
                    quantities[id] = quantity
                }
            }
            snapshots[key] = quantities
        }
        return snapshots
    }

    private static func upsertSummaries(_ totals: [SummaryKey: DayTotal], in context: NSManagedObjectContext, now: Date)
        throws
    {
        for (key, total) in totals {
            let request = NSFetchRequest<CDDailySummary>(entityName: "DailySummary")
            request.predicate = NSPredicate(
                format: "trackerID == %@ AND localDay == %d", key.trackerID as NSUUID, key.localDay.key)
            request.fetchLimit = 1
            let existing = try context.fetch(request).first
            if total.entryCount == 0 {
                if let existing { context.delete(existing) }
                continue
            }
            let summary = existing ?? CoreDataStack.insert(CDDailySummary.self, entity: "DailySummary", into: context)
            summary.trackerID = key.trackerID
            summary.localDay = key.localDay.key
            summary.total = total.total
            summary.entryCount = Int64(total.entryCount)
            summary.algorithmVersion = Int64(EntryRules.summaryAlgorithmVersion)
            summary.updatedAt = now
        }
    }
}

nonisolated enum CoreDataDerivedData {
    static let summaryMarker = "dailySummary"

    static func ensureSummaries(in context: NSManagedObjectContext) throws {
        let request = NSFetchRequest<CDDerivedDataState>(entityName: "DerivedDataState")
        request.predicate = NSPredicate(format: "name == %@", summaryMarker)
        guard try context.fetch(request).first?.algorithmVersion != Int64(EntryRules.summaryAlgorithmVersion) else {
            return
        }
        try rebuildSummaries(in: context)
    }

    /// SUM and COUNT per tracker-day computed by SQLite (GROUP BY trackerID, localDay).
    static func groupedTotals(predicate: NSPredicate, _ context: NSManagedObjectContext) throws
        -> [SummaryKey: DayTotal]
    {
        let total = NSExpressionDescription()
        total.name = "total"
        total.expression = NSExpression(forFunction: "sum:", arguments: [NSExpression(forKeyPath: "quantity")])
        total.expressionResultType = .doubleAttributeType
        let count = NSExpressionDescription()
        count.name = "entryCount"
        count.expression = NSExpression(forFunction: "count:", arguments: [NSExpression(forKeyPath: "entryID")])
        count.expressionResultType = .integer64AttributeType
        let request = NSFetchRequest<NSDictionary>(entityName: "TrackerEntry")
        request.resultType = .dictionaryResultType
        request.predicate = predicate
        request.propertiesToGroupBy = ["trackerID", "localDay"]
        request.propertiesToFetch = ["trackerID", "localDay", total, count]
        var totals: [SummaryKey: DayTotal] = [:]
        for row in try context.fetch(request) {
            guard let trackerID = row["trackerID"] as? UUID, let day = row["localDay"] as? Int32,
                let sum = row["total"] as? Double, let entries = row["entryCount"] as? Int
            else { continue }
            totals[SummaryKey(trackerID: trackerID, localDay: LocalDay(key: day))] = DayTotal(
                total: sum, entryCount: entries)
        }
        return totals
    }

    /// Whole-history totals summed in Swift in the same order as `EntryRules.totals(of:)`.
    static func totalsFromEntries(in context: NSManagedObjectContext) throws -> [SummaryKey: DayTotal] {
        let request = NSFetchRequest<NSDictionary>(entityName: "TrackerEntry")
        request.resultType = .dictionaryResultType
        request.predicate = NSPredicate(format: "deletedAt == nil")
        request.propertiesToFetch = ["trackerID", "localDay", "quantity"]
        var grouped: [SummaryKey: [Double]] = [:]
        for row in try context.fetch(request) {
            guard let trackerID = row["trackerID"] as? UUID, let day = row["localDay"] as? Int32,
                let quantity = row["quantity"] as? Double
            else { continue }
            grouped[SummaryKey(trackerID: trackerID, localDay: LocalDay(key: day)), default: []].append(quantity)
        }
        return grouped.mapValues { quantities in
            var total = DayTotal.zero
            for quantity in quantities.sorted() { total.add(quantity) }
            return total
        }
    }

    /// Replaces every daily summary with a recomputation from raw entries. The marker is cleared and
    /// saved first, so an interruption leaves "rebuild needed" rather than half-written summaries.
    /// Uses plain `NSManagedObject` and key-value coding because during a staged migration Core Data
    /// hands the handler a container whose entities are not backed by the `CD*` subclasses.
    static func rebuildSummaries(in context: NSManagedObjectContext) throws {
        let markers = NSFetchRequest<NSManagedObject>(entityName: "DerivedDataState")
        markers.predicate = NSPredicate(format: "name == %@", summaryMarker)
        for marker in try context.fetch(markers) { context.delete(marker) }
        let summaries = NSFetchRequest<NSManagedObject>(entityName: "DailySummary")
        summaries.includesPropertyValues = false
        for summary in try context.fetch(summaries) { context.delete(summary) }
        try context.save()
        let totals = try totalsFromEntries(in: context)
        let now = Date()
        let version = Int64(EntryRules.summaryAlgorithmVersion)
        for (key, total) in totals {
            let summary = NSEntityDescription.insertNewObject(forEntityName: "DailySummary", into: context)
            summary.setValue(key.trackerID, forKey: "trackerID")
            summary.setValue(key.localDay.key, forKey: "localDay")
            summary.setValue(total.total, forKey: "total")
            summary.setValue(Int64(total.entryCount), forKey: "entryCount")
            summary.setValue(version, forKey: "algorithmVersion")
            summary.setValue(now, forKey: "updatedAt")
        }
        let marker = NSEntityDescription.insertNewObject(forEntityName: "DerivedDataState", into: context)
        marker.setValue(summaryMarker, forKey: "name")
        marker.setValue(version, forKey: "algorithmVersion")
        marker.setValue(now, forKey: "updatedAt")
        try context.save()
    }
}

/// Core Data implementation of the backup-excluded HealthKit cache store.
actor CoreDataHealthCacheStore: HealthCacheStorePrototype {
    nonisolated let framework = PersistenceFramework.coreData
    private let container: NSPersistentContainer

    init(storeURL: URL) throws {
        container = try CoreDataStack.loadHealthCache(at: storeURL)
    }

    private func context() -> NSManagedObjectContext {
        let context = container.newBackgroundContext()
        context.transactionAuthor = "healthkit-import"
        context.mergePolicy = NSMergePolicy.error
        return context
    }

    func importBatch(_ batch: HealthImportBatch, fault: FaultInjection) throws -> HealthImportOutcome {
        let context = context()
        return try context.performAndWait {
            do {
                let existingRequest = NSFetchRequest<NSDictionary>(entityName: "HealthSample")
                existingRequest.resultType = .dictionaryResultType
                existingRequest.predicate = NSPredicate(
                    format: "sampleID IN %@", batch.samples.map { $0.sampleID as NSUUID })
                existingRequest.propertiesToFetch = ["sampleID"]
                let existing = Set(try context.fetch(existingRequest).compactMap { $0["sampleID"] as? UUID })
                let inserts = batch.samples.filter { !existing.contains($0.sampleID) }
                for sample in inserts {
                    let object = CoreDataStack.insert(CDHealthSample.self, entity: "HealthSample", into: context)
                    object.sampleID = sample.sampleID
                    object.typeID = sample.typeID
                    object.trackerID = sample.trackerID
                    object.startDate = sample.startDate
                    object.endDate = sample.endDate
                    object.localDay = sample.localDay.key
                    object.timeZoneID = sample.timeZoneID
                    object.quantity = sample.quantity
                    object.unit = sample.unit.rawValue
                    object.sourceBundleID = sample.sourceBundleID
                }
                let deletedRequest = NSFetchRequest<CDHealthSample>(entityName: "HealthSample")
                deletedRequest.predicate = NSPredicate(
                    format: "sampleID IN %@", batch.deletedSampleIDs.map { $0 as NSUUID })
                let deleted = try context.fetch(deletedRequest)
                for object in deleted { context.delete(object) }
                let checkpointRequest = NSFetchRequest<CDImportCheckpoint>(entityName: "ImportCheckpoint")
                checkpointRequest.predicate = NSPredicate(format: "typeID == %@", batch.typeID)
                let checkpoint =
                    try context.fetch(checkpointRequest).first
                    ?? CoreDataStack.insert(CDImportCheckpoint.self, entity: "ImportCheckpoint", into: context)
                checkpoint.typeID = batch.typeID
                checkpoint.anchor = batch.anchor
                checkpoint.sampleCount += Int64(inserts.count - deleted.count)
                checkpoint.updatedAt = Date()
                if fault == .failBeforeSave { throw PrototypeStoreError.injectedFault }
                try context.save()
                return HealthImportOutcome(
                    inserted: inserts.count, skippedExisting: batch.samples.count - inserts.count,
                    deleted: deleted.count)
            } catch {
                context.rollback()
                throw error
            }
        }
    }

    func checkpoint(typeID: String) throws -> ImportCheckpointValue? {
        let context = context()
        return try context.performAndWait {
            let request = NSFetchRequest<CDImportCheckpoint>(entityName: "ImportCheckpoint")
            request.predicate = NSPredicate(format: "typeID == %@", typeID)
            return try context.fetch(request).first.map {
                ImportCheckpointValue(
                    typeID: $0.typeID, anchor: $0.anchor, sampleCount: Int($0.sampleCount), updatedAt: $0.updatedAt)
            }
        }
    }

    func dailyTotal(typeID: String, on day: LocalDay) throws -> DayTotal {
        let context = context()
        return try context.performAndWait {
            let request = NSFetchRequest<NSDictionary>(entityName: "HealthSample")
            request.resultType = .dictionaryResultType
            request.predicate = NSPredicate(format: "typeID == %@ AND localDay == %d", typeID, day.key)
            request.propertiesToFetch = ["quantity"]
            var total = DayTotal.zero
            for quantity in try context.fetch(request).compactMap({ $0["quantity"] as? Double }).sorted() {
                total.add(quantity)
            }
            return total
        }
    }

    func sampleCount() throws -> Int {
        let context = context()
        return try context.performAndWait {
            try context.count(for: NSFetchRequest<CDHealthSample>(entityName: "HealthSample"))
        }
    }

    func close() throws { try CoreDataStack.close(container) }
}
