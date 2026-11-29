import Foundation

// P0.3 persistence prototype: framework-neutral values, commands and pure rules shared by the
// SwiftData and Core Data implementations. This is benchmark scaffolding for ADR 0003, not the
// P1 production schema; see docs/adr/0003-persistence.md.

/// Which persistence framework a prototype store uses.
nonisolated enum PersistenceFramework: String, Codable, CaseIterable, Sendable {
    case coreData
    case swiftData
}

/// A calendar day encoded as `yyyymmdd`, computed in the time zone the record was logged in (§4).
nonisolated struct LocalDay: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    var key: Int32

    init(key: Int32) {
        self.key = key
    }

    init(year: Int, month: Int, day: Int) {
        key = Int32(year * 10_000 + month * 100 + day)
    }

    init(from decoder: any Decoder) throws {
        key = try decoder.singleValueContainer().decode(Int32.self)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(key)
    }

    var year: Int { Int(key) / 10_000 }
    var month: Int { Int(key) / 100 % 100 }
    var day: Int { Int(key) % 100 }
    var description: String { String(format: "%04d-%02d-%02d", year, month, day) }

    static func < (lhs: LocalDay, rhs: LocalDay) -> Bool { lhs.key < rhs.key }

    /// The local day that contains `instant` in `timeZone`.
    static func containing(_ instant: Date, in timeZone: TimeZone) -> LocalDay {
        containing(instant, calendar: Calendar.gregorian(in: timeZone))
    }

    static func containing(_ instant: Date, calendar: Calendar) -> LocalDay {
        let parts = calendar.dateComponents([.year, .month, .day], from: instant)
        return LocalDay(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0)
    }

    /// The day `offset` calendar days from this one.
    func adding(days offset: Int) -> LocalDay {
        let calendar = Calendar.gregorian(in: .gmt)
        guard
            let noon = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)),
            let moved = calendar.date(byAdding: .day, value: offset, to: noon)
        else { return self }
        return LocalDay.containing(moved, calendar: calendar)
    }
}

nonisolated extension Calendar {
    static func gregorian(in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}

/// Canonical storage units (§4, §12): values are stored in these and converted only at the edges.
nonisolated enum CanonicalUnit: String, Codable, CaseIterable, Sendable {
    case milliliter = "ml"
    case count
    case second = "s"
}

nonisolated enum EntrySource: String, Codable, CaseIterable, Sendable {
    case manual
    case widget
}

nonisolated enum GoalRole: String, Codable, CaseIterable, Sendable {
    case primary
    case supporting
    case observation
}

nonisolated struct TrackerValue: Hashable, Codable, Sendable {
    var trackerID: UUID
    var typeID: String
    var name: String
    var canonicalUnit: CanonicalUnit
    var isArchived: Bool
    var createdAt: Date
    var updatedAt: Date
}

/// One immutable, effective-dated revision of a goal (§4 historical policy).
nonisolated struct GoalRevisionValue: Hashable, Codable, Sendable {
    var revisionID: UUID
    var goalID: UUID
    var trackerID: UUID
    var revision: Int
    var goalType: String
    var role: GoalRole
    var target: Double
    var unit: CanonicalUnit
    var effectiveDay: LocalDay
    var safetyPolicyVersion: Int
    var operationID: UUID
    var createdAt: Date
}

nonisolated struct EntryValue: Hashable, Codable, Sendable {
    var entryID: UUID
    var trackerID: UUID
    var operationID: UUID
    var timestamp: Date
    var localDay: LocalDay
    var timeZoneID: String
    var quantity: Double
    var unit: CanonicalUnit
    var source: EntrySource
    var note: String?
    var revision: Int
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?

    var summaryKey: SummaryKey { SummaryKey(trackerID: trackerID, localDay: localDay) }
}

nonisolated struct SummaryKey: Hashable, Codable, Sendable, Comparable {
    var trackerID: UUID
    var localDay: LocalDay

    static func < (lhs: SummaryKey, rhs: SummaryKey) -> Bool {
        (lhs.localDay, lhs.trackerID.uuidString) < (rhs.localDay, rhs.trackerID.uuidString)
    }
}

nonisolated struct DayTotal: Hashable, Codable, Sendable {
    var total: Double
    var entryCount: Int

    static let zero = DayTotal(total: 0, entryCount: 0)

    mutating func add(_ quantity: Double) {
        total += quantity
        entryCount += 1
    }
}

nonisolated struct DailySummaryValue: Hashable, Codable, Sendable {
    var trackerID: UUID
    var localDay: LocalDay
    var total: Double
    var entryCount: Int
    var algorithmVersion: Int
    var updatedAt: Date
}

/// A request to record one new entry. The caller (app, widget or inbox) creates both IDs once, so a
/// retried or duplicated delivery carries the same operation and entry IDs (§9, §12).
nonisolated struct LogEntryCommand: Hashable, Codable, Sendable {
    var operationID: UUID
    var entryID: UUID
    var trackerID: UUID
    var timestamp: Date
    var timeZoneID: String
    var quantity: Double
    var unit: CanonicalUnit
    var source: EntrySource
    var note: String?
}

/// Edit an entry's quantity and/or time. `nil` leaves a field unchanged.
nonisolated struct UpdateEntryCommand: Hashable, Codable, Sendable {
    var operationID: UUID
    var entryID: UUID
    var quantity: Double?
    var timestamp: Date?
    var timeZoneID: String?
}

/// Delete an entry. Deletion is a tombstone so restore, export links and replays stay stable.
nonisolated struct DeleteEntryCommand: Hashable, Codable, Sendable {
    var operationID: UUID
    var entryID: UUID
}

nonisolated struct AddGoalRevisionCommand: Hashable, Codable, Sendable {
    var operationID: UUID
    var revisionID: UUID
    var goalID: UUID
    var trackerID: UUID
    var goalType: String
    var role: GoalRole
    var target: Double
    var unit: CanonicalUnit
    var effectiveDay: LocalDay
    var safetyPolicyVersion: Int
}

nonisolated enum WriteOutcome: String, Codable, Sendable {
    case applied
    case duplicate
}

/// Test hook: fail a transaction after all its changes are staged but before it is saved.
nonisolated enum FaultInjection: Sendable {
    case none
    case failBeforeSave
}

nonisolated enum PrototypeStoreError: Error, Equatable, Sendable {
    case invalidQuantity
    case unitMismatch
    case unknownTimeZone(String)
    case unknownTracker(UUID)
    case unknownEntry(UUID)
    case entryIDConflict(UUID)
    case injectedFault
    case conflictRetriesExhausted(attempts: Int)
}

// MARK: - HealthKit cache store values (backup-excluded, rebuildable; §12, §14)

nonisolated struct HealthSampleValue: Hashable, Codable, Sendable {
    var sampleID: UUID
    var typeID: String
    var trackerID: UUID?
    var startDate: Date
    var endDate: Date
    var localDay: LocalDay
    var timeZoneID: String
    var quantity: Double
    var unit: CanonicalUnit
    var sourceBundleID: String
}

/// One anchored-query result: new samples, deleted sample IDs and the anchor to resume from.
nonisolated struct HealthImportBatch: Hashable, Codable, Sendable {
    var typeID: String
    var samples: [HealthSampleValue]
    var deletedSampleIDs: [UUID]
    var anchor: Data
}

nonisolated struct HealthImportOutcome: Hashable, Codable, Sendable {
    var inserted: Int
    var skippedExisting: Int
    var deleted: Int
}

nonisolated struct ImportCheckpointValue: Hashable, Codable, Sendable {
    var typeID: String
    var anchor: Data
    var sampleCount: Int
    var updatedAt: Date
}

// MARK: - Pure rules shared by both implementations

nonisolated enum EntryRules {
    /// Version of the daily-summary algorithm. Bumping it makes every store rebuild its summaries.
    static let summaryAlgorithmVersion = 1

    static func timeZone(_ identifier: String) throws -> TimeZone {
        guard let zone = TimeZone(identifier: identifier) else {
            throw PrototypeStoreError.unknownTimeZone(identifier)
        }
        return zone
    }

    /// Record validation for the additive trackers in the prototype: finite, positive, canonical unit.
    static func validate(quantity: Double, unit: CanonicalUnit, for tracker: TrackerValue) throws {
        guard quantity.isFinite, quantity > 0 else { throw PrototypeStoreError.invalidQuantity }
        guard unit == tracker.canonicalUnit else { throw PrototypeStoreError.unitMismatch }
    }

    /// Plans a batch of log commands: validates them, drops replays and returns the entries to insert.
    static func planLog(
        _ commands: [LogEntryCommand],
        trackers: [UUID: TrackerValue],
        existingOperationIDs: Set<UUID>,
        existingEntryIDs: Set<UUID>,
        now: Date
    ) throws -> (inserts: [EntryValue], outcomes: [WriteOutcome]) {
        var seenOperations = existingOperationIDs
        var inserts: [EntryValue] = []
        var outcomes: [WriteOutcome] = []
        for command in commands {
            guard !seenOperations.contains(command.operationID) else {
                outcomes.append(.duplicate)
                continue
            }
            guard let tracker = trackers[command.trackerID] else {
                throw PrototypeStoreError.unknownTracker(command.trackerID)
            }
            try validate(quantity: command.quantity, unit: command.unit, for: tracker)
            guard !existingEntryIDs.contains(command.entryID) else {
                throw PrototypeStoreError.entryIDConflict(command.entryID)
            }
            let zone = try timeZone(command.timeZoneID)
            seenOperations.insert(command.operationID)
            inserts.append(
                EntryValue(
                    entryID: command.entryID, trackerID: command.trackerID, operationID: command.operationID,
                    timestamp: command.timestamp, localDay: LocalDay.containing(command.timestamp, in: zone),
                    timeZoneID: command.timeZoneID, quantity: command.quantity, unit: command.unit,
                    source: command.source, note: command.note, revision: 1, createdAt: now, updatedAt: now,
                    deletedAt: nil))
            outcomes.append(.applied)
        }
        return (inserts, outcomes)
    }

    /// Applies an edit to an entry, returning the new value (local day follows the new time and zone).
    static func applying(_ command: UpdateEntryCommand, to entry: EntryValue, tracker: TrackerValue, now: Date)
        throws -> EntryValue
    {
        var updated = entry
        if let quantity = command.quantity {
            try validate(quantity: quantity, unit: entry.unit, for: tracker)
            updated.quantity = quantity
        }
        if let timestamp = command.timestamp { updated.timestamp = timestamp }
        if let zoneID = command.timeZoneID { updated.timeZoneID = zoneID }
        updated.localDay = LocalDay.containing(updated.timestamp, in: try timeZone(updated.timeZoneID))
        updated.revision += 1
        updated.updatedAt = now
        return updated
    }

    /// Recomputes the totals of the affected days from their current entries (a bounded query), minus
    /// removed entries, plus added ones. Recomputing instead of incrementing keeps a summary self-healing.
    static func recomputedTotals(
        current: [SummaryKey: [UUID: Double]],
        removing removed: Set<UUID>,
        adding added: [EntryValue]
    ) -> [SummaryKey: DayTotal] {
        var days = current
        for key in days.keys {
            for entryID in removed { days[key]?[entryID] = nil }
        }
        for entry in added { days[entry.summaryKey, default: [:]][entry.entryID] = entry.quantity }
        var totals: [SummaryKey: DayTotal] = [:]
        for (key, entries) in days {
            var total = DayTotal.zero
            for quantity in entries.values.sorted() { total.add(quantity) }
            totals[key] = total
        }
        return totals
    }

    /// Full recomputation from raw entries; the reference that incremental summaries must equal.
    static func totals(of entries: some Sequence<EntryValue>) -> [SummaryKey: DayTotal] {
        var grouped: [SummaryKey: [Double]] = [:]
        for entry in entries where entry.deletedAt == nil {
            grouped[entry.summaryKey, default: []].append(entry.quantity)
        }
        return grouped.mapValues { quantities in
            var total = DayTotal.zero
            for quantity in quantities.sorted() { total.add(quantity) }
            return total
        }
    }
}

/// On-disk layout for the two local stores (§12, §14). Each framework gets its own file names so a
/// benchmark run never mixes the two.
nonisolated struct StoreLayout: Sendable {
    var root: URL

    var primaryDirectory: URL { root.appending(path: "Primary", directoryHint: .isDirectory) }
    var healthCacheDirectory: URL { root.appending(path: "HealthKitCache", directoryHint: .isDirectory) }

    func primaryStoreURL(_ framework: PersistenceFramework) -> URL {
        primaryDirectory.appending(path: "Sanoe-\(framework.rawValue).sqlite")
    }

    func healthCacheStoreURL(_ framework: PersistenceFramework) -> URL {
        healthCacheDirectory.appending(path: "HealthKitCache-\(framework.rawValue).sqlite")
    }

    /// Creates both directories and excludes the HealthKit cache directory (store and SQLite sidecars)
    /// from device backup. Backup policy for the primary store is decided by the P0.4 ADR.
    /// Both directories get the "until first unlock" protection class, which new files inherit: Core
    /// Data also sets it per store, but SwiftData has no file-protection option. iOS enforces it only on
    /// a device, and whether it suits widget writes while locked is a P0.7 question.
    func prepare() throws {
        let files = FileManager.default
        let protection: [FileAttributeKey: Any] = [
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
        ]
        try files.createDirectory(at: primaryDirectory, withIntermediateDirectories: true, attributes: protection)
        try files.createDirectory(at: healthCacheDirectory, withIntermediateDirectories: true, attributes: protection)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var cache = healthCacheDirectory
        try cache.setResourceValues(values)
    }
}
