import Foundation
import SwiftData

// SwiftData versioned schemas for the P0.3 prototype. V1 is the "prior app version"; V2 is current.
// V1 → V2: rename TrackerEntry.value → quantity, add note, revision (default 1) and deletedAt
// (tombstone), add DailySummary and DerivedDataState, then backfill summaries in a custom stage.
// Enum-like fields are stored as raw strings so both frameworks share one logical schema.

nonisolated enum SanoePrimarySchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    static var models: [any PersistentModel.Type] {
        [TrackerInstance.self, TrackerEntry.self, GoalRevision.self, AppliedOperation.self]
    }

    @Model
    nonisolated final class TrackerInstance {
        #Unique<TrackerInstance>([\.trackerID])
        var trackerID: UUID
        var typeID: String
        var name: String
        var canonicalUnit: String
        var isArchived: Bool
        var createdAt: Date
        var updatedAt: Date
        @Relationship(deleteRule: .cascade, inverse: \GoalRevision.tracker)
        var goalRevisions: [GoalRevision] = []

        init(_ value: TrackerValue) {
            trackerID = value.trackerID
            typeID = value.typeID
            name = value.name
            canonicalUnit = value.canonicalUnit.rawValue
            isArchived = value.isArchived
            createdAt = value.createdAt
            updatedAt = value.updatedAt
        }
    }

    @Model
    nonisolated final class TrackerEntry {
        #Unique<TrackerEntry>([\.entryID], [\.operationID])
        #Index<TrackerEntry>([\.trackerID, \.localDay])
        var entryID: UUID
        var trackerID: UUID
        var operationID: UUID
        var timestamp: Date
        var localDay: Int32
        var timeZoneID: String
        var value: Double
        var unit: String
        var source: String
        var createdAt: Date
        var updatedAt: Date

        init(_ entry: EntryValue) {
            entryID = entry.entryID
            trackerID = entry.trackerID
            operationID = entry.operationID
            timestamp = entry.timestamp
            localDay = entry.localDay.key
            timeZoneID = entry.timeZoneID
            value = entry.quantity
            unit = entry.unit.rawValue
            source = entry.source.rawValue
            createdAt = entry.createdAt
            updatedAt = entry.updatedAt
        }
    }

    @Model
    nonisolated final class GoalRevision {
        #Unique<GoalRevision>([\.revisionID], [\.goalID, \.revision], [\.operationID])
        #Index<GoalRevision>([\.goalID, \.effectiveDay])
        var revisionID: UUID
        var goalID: UUID
        var trackerID: UUID
        var revision: Int
        var goalType: String
        var role: String
        var target: Double
        var unit: String
        var effectiveDay: Int32
        var safetyPolicyVersion: Int
        var operationID: UUID
        var createdAt: Date
        var tracker: TrackerInstance?

        init(_ value: GoalRevisionValue) {
            revisionID = value.revisionID
            goalID = value.goalID
            trackerID = value.trackerID
            revision = value.revision
            goalType = value.goalType
            role = value.role.rawValue
            target = value.target
            unit = value.unit.rawValue
            effectiveDay = value.effectiveDay.key
            safetyPolicyVersion = value.safetyPolicyVersion
            operationID = value.operationID
            createdAt = value.createdAt
        }
    }

    @Model
    nonisolated final class AppliedOperation {
        #Unique<AppliedOperation>([\.operationID])
        var operationID: UUID
        var kind: String
        var appliedAt: Date

        init(operationID: UUID, kind: String, appliedAt: Date) {
            self.operationID = operationID
            self.kind = kind
            self.appliedAt = appliedAt
        }
    }
}

nonisolated enum SanoePrimarySchemaV2: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(2, 0, 0) }
    static var models: [any PersistentModel.Type] {
        [
            TrackerInstance.self, TrackerEntry.self, GoalRevision.self, AppliedOperation.self, DailySummary.self,
            DerivedDataState.self,
        ]
    }

    @Model
    nonisolated final class TrackerInstance {
        #Unique<TrackerInstance>([\.trackerID])
        var trackerID: UUID
        var typeID: String
        var name: String
        var canonicalUnit: String
        var isArchived: Bool
        var createdAt: Date
        var updatedAt: Date
        @Relationship(deleteRule: .cascade, inverse: \GoalRevision.tracker)
        var goalRevisions: [GoalRevision] = []

        init(_ value: TrackerValue) {
            trackerID = value.trackerID
            typeID = value.typeID
            name = value.name
            canonicalUnit = value.canonicalUnit.rawValue
            isArchived = value.isArchived
            createdAt = value.createdAt
            updatedAt = value.updatedAt
        }
    }

    @Model
    nonisolated final class TrackerEntry {
        #Unique<TrackerEntry>([\.entryID], [\.operationID])
        #Index<TrackerEntry>([\.trackerID, \.localDay])
        var entryID: UUID
        var trackerID: UUID
        var operationID: UUID
        var timestamp: Date
        var localDay: Int32
        var timeZoneID: String
        @Attribute(originalName: "value") var quantity: Double
        var unit: String
        var source: String
        var note: String?
        var revision: Int = 1
        var createdAt: Date
        var updatedAt: Date
        var deletedAt: Date?

        init(_ entry: EntryValue) {
            entryID = entry.entryID
            trackerID = entry.trackerID
            operationID = entry.operationID
            timestamp = entry.timestamp
            localDay = entry.localDay.key
            timeZoneID = entry.timeZoneID
            quantity = entry.quantity
            unit = entry.unit.rawValue
            source = entry.source.rawValue
            note = entry.note
            revision = entry.revision
            createdAt = entry.createdAt
            updatedAt = entry.updatedAt
            deletedAt = entry.deletedAt
        }
    }

    @Model
    nonisolated final class GoalRevision {
        #Unique<GoalRevision>([\.revisionID], [\.goalID, \.revision], [\.operationID])
        #Index<GoalRevision>([\.goalID, \.effectiveDay])
        var revisionID: UUID
        var goalID: UUID
        var trackerID: UUID
        var revision: Int
        var goalType: String
        var role: String
        var target: Double
        var unit: String
        var effectiveDay: Int32
        var safetyPolicyVersion: Int
        var operationID: UUID
        var createdAt: Date
        var tracker: TrackerInstance?

        init(_ value: GoalRevisionValue) {
            revisionID = value.revisionID
            goalID = value.goalID
            trackerID = value.trackerID
            revision = value.revision
            goalType = value.goalType
            role = value.role.rawValue
            target = value.target
            unit = value.unit.rawValue
            effectiveDay = value.effectiveDay.key
            safetyPolicyVersion = value.safetyPolicyVersion
            operationID = value.operationID
            createdAt = value.createdAt
        }
    }

    @Model
    nonisolated final class AppliedOperation {
        #Unique<AppliedOperation>([\.operationID])
        var operationID: UUID
        var kind: String
        var appliedAt: Date

        init(operationID: UUID, kind: String, appliedAt: Date) {
            self.operationID = operationID
            self.kind = kind
            self.appliedAt = appliedAt
        }
    }

    /// Derived, rebuildable daily total per tracker (§12: derived, not the source of truth).
    @Model
    nonisolated final class DailySummary {
        #Unique<DailySummary>([\.trackerID, \.localDay])
        #Index<DailySummary>([\.localDay])
        var trackerID: UUID
        var localDay: Int32
        var total: Double
        var entryCount: Int
        var algorithmVersion: Int
        var updatedAt: Date

        init(key: SummaryKey, total: DayTotal, algorithmVersion: Int, updatedAt: Date) {
            trackerID = key.trackerID
            localDay = key.localDay.key
            self.total = total.total
            entryCount = total.entryCount
            self.algorithmVersion = algorithmVersion
            self.updatedAt = updatedAt
        }
    }

    /// Durable marker: derived data of `name` is complete for `algorithmVersion`. Missing or old means
    /// "rebuild on open", so an interrupted migration or repair can never leave stale summaries.
    @Model
    nonisolated final class DerivedDataState {
        #Unique<DerivedDataState>([\.name])
        var name: String
        var algorithmVersion: Int
        var updatedAt: Date

        init(name: String, algorithmVersion: Int, updatedAt: Date) {
            self.name = name
            self.algorithmVersion = algorithmVersion
            self.updatedAt = updatedAt
        }
    }
}

nonisolated enum SanoePrimaryMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [SanoePrimarySchemaV1.self, SanoePrimarySchemaV2.self] }
    static var stages: [MigrationStage] { [migrateV1toV2] }

    static let migrateV1toV2 = MigrationStage.custom(
        fromVersion: SanoePrimarySchemaV1.self,
        toVersion: SanoePrimarySchemaV2.self,
        willMigrate: nil,
        didMigrate: { context in
            try MigrationFaults.check(context.container.configurations.first?.url)
            try SwiftDataDerivedData.rebuildSummaries(in: context)
        }
    )
}

nonisolated enum SanoeHealthCacheSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    static var models: [any PersistentModel.Type] { [HealthSample.self, ImportCheckpoint.self] }

    @Model
    nonisolated final class HealthSample {
        #Unique<HealthSample>([\.sampleID])
        #Index<HealthSample>([\.typeID, \.localDay])
        var sampleID: UUID
        var typeID: String
        var trackerID: UUID?
        var startDate: Date
        var endDate: Date
        var localDay: Int32
        var timeZoneID: String
        var quantity: Double
        var unit: String
        var sourceBundleID: String

        init(_ value: HealthSampleValue) {
            sampleID = value.sampleID
            typeID = value.typeID
            trackerID = value.trackerID
            startDate = value.startDate
            endDate = value.endDate
            localDay = value.localDay.key
            timeZoneID = value.timeZoneID
            quantity = value.quantity
            unit = value.unit.rawValue
            sourceBundleID = value.sourceBundleID
        }
    }

    @Model
    nonisolated final class ImportCheckpoint {
        #Unique<ImportCheckpoint>([\.typeID])
        var typeID: String
        var anchor: Data
        var sampleCount: Int
        var updatedAt: Date

        init(typeID: String, anchor: Data, sampleCount: Int, updatedAt: Date) {
            self.typeID = typeID
            self.anchor = anchor
            self.sampleCount = sampleCount
            self.updatedAt = updatedAt
        }
    }
}

typealias SDTracker = SanoePrimarySchemaV2.TrackerInstance
typealias SDEntry = SanoePrimarySchemaV2.TrackerEntry
typealias SDGoalRevision = SanoePrimarySchemaV2.GoalRevision
typealias SDAppliedOperation = SanoePrimarySchemaV2.AppliedOperation
typealias SDDailySummary = SanoePrimarySchemaV2.DailySummary
typealias SDDerivedDataState = SanoePrimarySchemaV2.DerivedDataState
typealias SDHealthSample = SanoeHealthCacheSchemaV1.HealthSample
typealias SDImportCheckpoint = SanoeHealthCacheSchemaV1.ImportCheckpoint

nonisolated extension TrackerValue {
    init(_ model: SDTracker) {
        self.init(
            trackerID: model.trackerID, typeID: model.typeID, name: model.name,
            canonicalUnit: CanonicalUnit(rawValue: model.canonicalUnit) ?? .count, isArchived: model.isArchived,
            createdAt: model.createdAt, updatedAt: model.updatedAt)
    }
}

nonisolated extension EntryValue {
    init(_ model: SDEntry) {
        self.init(
            entryID: model.entryID, trackerID: model.trackerID, operationID: model.operationID,
            timestamp: model.timestamp, localDay: LocalDay(key: model.localDay), timeZoneID: model.timeZoneID,
            quantity: model.quantity, unit: CanonicalUnit(rawValue: model.unit) ?? .count,
            source: EntrySource(rawValue: model.source) ?? .manual, note: model.note, revision: model.revision,
            createdAt: model.createdAt, updatedAt: model.updatedAt, deletedAt: model.deletedAt)
    }
}

nonisolated extension GoalRevisionValue {
    init(_ model: SDGoalRevision) {
        self.init(
            revisionID: model.revisionID, goalID: model.goalID, trackerID: model.trackerID, revision: model.revision,
            goalType: model.goalType, role: GoalRole(rawValue: model.role) ?? .observation, target: model.target,
            unit: CanonicalUnit(rawValue: model.unit) ?? .count, effectiveDay: LocalDay(key: model.effectiveDay),
            safetyPolicyVersion: model.safetyPolicyVersion, operationID: model.operationID,
            createdAt: model.createdAt)
    }
}

nonisolated extension DailySummaryValue {
    init(_ model: SDDailySummary) {
        self.init(
            trackerID: model.trackerID, localDay: LocalDay(key: model.localDay), total: model.total,
            entryCount: model.entryCount, algorithmVersion: model.algorithmVersion, updatedAt: model.updatedAt)
    }
}
