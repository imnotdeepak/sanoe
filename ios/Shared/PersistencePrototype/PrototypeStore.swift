import Foundation

/// The primary store contract both prototypes implement, so tests and benchmarks run the same
/// workload against SwiftData and Core Data. Every write is one transaction: validation, the raw
/// records, the affected daily summaries and the operation record commit together or not at all.
nonisolated protocol PrimaryStorePrototype: Actor {
    nonisolated var framework: PersistenceFramework { get }

    /// Inserts trackers and goal revisions (fixture setup).
    func seed(trackers: [TrackerValue], goalRevisions: [GoalRevisionValue]) async throws

    /// Bulk import path (restore, fixture load): one transaction per call, merge by stable entry ID,
    /// summaries of the affected days recomputed. Returns the number of entries inserted.
    @discardableResult func importEntries(_ entries: [EntryValue]) async throws -> Int

    /// Idempotent, atomic log of one or more entries (one transaction for the whole batch).
    @discardableResult func log(_ commands: [LogEntryCommand], fault: FaultInjection) async throws -> [WriteOutcome]
    @discardableResult func update(_ command: UpdateEntryCommand) async throws -> WriteOutcome
    @discardableResult func delete(_ command: DeleteEntryCommand) async throws -> WriteOutcome
    @discardableResult func addGoalRevision(_ command: AddGoalRevisionCommand) async throws -> WriteOutcome

    func entries(trackerID: UUID, on day: LocalDay) throws -> [EntryValue]
    func entries(trackerID: UUID, from start: LocalDay, through end: LocalDay) throws -> [EntryValue]
    func entry(id: UUID) throws -> EntryValue?
    func entryCount(includingDeleted: Bool) throws -> Int
    func allEntries(includingDeleted: Bool) throws -> [EntryValue]

    /// Daily totals computed by fetching raw entries and summing in Swift.
    func dailyTotalsFromEntries(trackerID: UUID, from start: LocalDay, through end: LocalDay) throws
        -> [LocalDay: DayTotal]
    /// Daily totals computed by the store (SQL GROUP BY). `nil` when the framework has no such API.
    func dailyTotalsInStore(trackerID: UUID, from start: LocalDay, through end: LocalDay) throws
        -> [LocalDay: DayTotal]?
    func summaries(trackerID: UUID, from start: LocalDay, through end: LocalDay) throws -> [DailySummaryValue]
    func summaries(on day: LocalDay) throws -> [DailySummaryValue]
    func allSummaryTotals() throws -> [SummaryKey: DayTotal]
    /// Whole-history recomputation from raw entries (repair and test reference; never on a UI path).
    func recomputeAllTotalsFromEntries() throws -> [SummaryKey: DayTotal]
    func rebuildDerivedSummaries() async throws

    func goalRevision(goalID: UUID, on day: LocalDay) throws -> GoalRevisionValue?
    func goalRevisions(goalID: UUID) throws -> [GoalRevisionValue]
    /// Revision ID → tracker ID read through the GoalRevision.tracker relationship (migration check).
    func goalRevisionTrackerLinks() throws -> [UUID: UUID]
    func trackers() throws -> [TrackerValue]

    /// Authors of the persisted history transactions, oldest first (cross-process change feed).
    func historyAuthors() throws -> [String]
    /// Number of save conflicts this instance retried (cross-process contention).
    func conflictRetryCount() -> Int
    /// Releases the store files (Core Data removes the store; SwiftData relies on deinit).
    func close() throws
}

nonisolated protocol HealthCacheStorePrototype: Actor {
    nonisolated var framework: PersistenceFramework { get }

    /// Applies one anchored-query batch and its checkpoint in one transaction, so a checkpoint is
    /// never saved without its samples (§8). Idempotent by HealthKit sample UUID.
    @discardableResult func importBatch(_ batch: HealthImportBatch, fault: FaultInjection) throws -> HealthImportOutcome
    func checkpoint(typeID: String) throws -> ImportCheckpointValue?
    func dailyTotal(typeID: String, on day: LocalDay) throws -> DayTotal
    func sampleCount() throws -> Int
    func close() throws
}

nonisolated enum PrototypeStores {
    static func openPrimary(_ framework: PersistenceFramework, layout: StoreLayout, author: String) throws
        -> any PrimaryStorePrototype
    {
        try layout.prepare()
        switch framework {
        case .coreData: return try CoreDataPrimaryStore(storeURL: layout.primaryStoreURL(.coreData), author: author)
        case .swiftData:
            return try SwiftDataPrimaryStore(storeURL: layout.primaryStoreURL(.swiftData), author: author)
        }
    }

    static func openHealthCache(_ framework: PersistenceFramework, layout: StoreLayout) throws
        -> any HealthCacheStorePrototype
    {
        try layout.prepare()
        switch framework {
        case .coreData: return try CoreDataHealthCacheStore(storeURL: layout.healthCacheStoreURL(.coreData))
        case .swiftData: return try SwiftDataHealthCacheStore(storeURL: layout.healthCacheStoreURL(.swiftData))
        }
    }

    /// SQLite file names that make up one store (main file plus WAL sidecars).
    static func storeFiles(_ storeURL: URL) -> [URL] {
        [storeURL, URL(fileURLWithPath: storeURL.path + "-wal"), URL(fileURLWithPath: storeURL.path + "-shm")]
    }
}

/// Error codes that mean "another context or process changed these rows first; retry".
nonisolated enum SaveConflict {
    static let codes: Set<Int> = [133_020, 133_021, 134_050]  // merge, constraint merge, save conflicts

    static func isConflict(_ error: any Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain && codes.contains(error.code)
    }

    static let maxAttempts = 8

    /// Full-jitter exponential backoff before retry `attempt` (1-based): a random wait of up to
    /// 2^attempt ms, capped at 64 ms, so two processes contending for one summary row stop colliding.
    static func backoff(beforeRetry attempt: Int) -> Duration {
        .microseconds(Int.random(in: 0...(1_000 << min(attempt, 6))))
    }
}

/// Test hook: makes the next v1→v2 summary backfill for one store URL throw, to prove a failed
/// migration leaves the store intact and recoverable.
nonisolated enum MigrationFaults {
    struct InjectedMigrationFault: Error {}

    private static let failing = LockedSet()

    static func failNextBackfill(at storeURL: URL) { failing.insert(storeURL.standardizedFileURL.path) }

    static func check(_ storeURL: URL?) throws {
        guard let path = storeURL?.standardizedFileURL.path, failing.remove(path) else { return }
        throw InjectedMigrationFault()
    }
}

nonisolated final class LockedSet: @unchecked Sendable {
    private let lock = NSLock()
    private var values: Set<String> = []

    func insert(_ value: String) {
        lock.lock()
        values.insert(value)
        lock.unlock()
    }

    /// Removes `value` and reports whether it was present.
    func remove(_ value: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return values.remove(value) != nil
    }
}
