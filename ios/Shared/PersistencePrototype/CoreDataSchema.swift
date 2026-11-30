import CoreData
import Foundation

// Core Data models for the P0.3 prototype, built in code so the logical schema matches the SwiftData
// one field for field and reviews as a plain diff. V1 → V2 is the same change as in SwiftDataSchema.swift.

nonisolated enum CoreDataModels {
    // One instance per model per process: Core Data requires each entity class to be claimed once.
    nonisolated(unsafe) static let primaryV1 = frozen(makePrimary(version: 1))
    nonisolated(unsafe) static let primaryV2 = frozen(makePrimary(version: 2))
    nonisolated(unsafe) static let healthCache = frozen(makeHealthCache())

    /// Attaching a model to a coordinator makes it immutable, so its version checksum (used by the
    /// staged migration manager) is stable and every container shares one finished model.
    private static func frozen(_ model: NSManagedObjectModel) -> NSManagedObjectModel {
        _ = NSPersistentStoreCoordinator(managedObjectModel: model)
        return model
    }

    private static func attribute(
        _ name: String, _ type: NSAttributeType, optional: Bool = false, defaultValue: Any? = nil,
        renamedFrom: String? = nil
    ) -> NSAttributeDescription {
        let attribute = NSAttributeDescription()
        attribute.name = name
        attribute.attributeType = type
        attribute.isOptional = optional
        attribute.defaultValue = defaultValue
        attribute.renamingIdentifier = renamedFrom
        return attribute
    }

    private static func index(_ name: String, _ properties: [NSPropertyDescription]) -> NSFetchIndexDescription {
        NSFetchIndexDescription(
            name: name,
            elements: properties.map { NSFetchIndexElementDescription(property: $0, collationType: .binary) })
    }

    private static func entity(_ name: String, className: String, _ properties: [NSPropertyDescription])
        -> NSEntityDescription
    {
        let entity = NSEntityDescription()
        entity.name = name
        entity.managedObjectClassName = className
        entity.properties = properties
        return entity
    }

    /// V1 entities use plain `NSManagedObject` (only migration tests write V1); V2 uses the subclasses below.
    private static func makePrimary(version: Int) -> NSManagedObjectModel {
        let current = version >= 2
        func className(_ subclass: String) -> String { current ? subclass : "NSManagedObject" }

        let tracker = entity(
            "TrackerInstance", className: className("CDTrackerInstance"),
            [
                attribute("trackerID", .UUIDAttributeType), attribute("typeID", .stringAttributeType),
                attribute("name", .stringAttributeType), attribute("canonicalUnit", .stringAttributeType),
                attribute("isArchived", .booleanAttributeType, defaultValue: false),
                attribute("createdAt", .dateAttributeType), attribute("updatedAt", .dateAttributeType),
            ])
        tracker.uniquenessConstraints = [["trackerID"]]

        let goalRevisionAttributes = [
            attribute("revisionID", .UUIDAttributeType), attribute("goalID", .UUIDAttributeType),
            attribute("trackerID", .UUIDAttributeType), attribute("revision", .integer64AttributeType, defaultValue: 1),
            attribute("goalType", .stringAttributeType), attribute("role", .stringAttributeType),
            attribute("target", .doubleAttributeType, defaultValue: 0), attribute("unit", .stringAttributeType),
            attribute("effectiveDay", .integer32AttributeType, defaultValue: 0),
            attribute("safetyPolicyVersion", .integer64AttributeType, defaultValue: 1),
            attribute("operationID", .UUIDAttributeType), attribute("createdAt", .dateAttributeType),
        ]
        let goalRevision = entity("GoalRevision", className: className("CDGoalRevision"), goalRevisionAttributes)
        goalRevision.uniquenessConstraints = [["revisionID"], ["goalID", "revision"], ["operationID"]]

        let toTracker = NSRelationshipDescription()
        toTracker.name = "tracker"
        toTracker.destinationEntity = tracker
        toTracker.minCount = 0
        toTracker.maxCount = 1
        toTracker.isOptional = true
        toTracker.deleteRule = .nullifyDeleteRule
        let toGoalRevisions = NSRelationshipDescription()
        toGoalRevisions.name = "goalRevisions"
        toGoalRevisions.destinationEntity = goalRevision
        toGoalRevisions.minCount = 0
        toGoalRevisions.maxCount = 0
        toGoalRevisions.isOptional = true
        toGoalRevisions.deleteRule = .cascadeDeleteRule
        toTracker.inverseRelationship = toGoalRevisions
        toGoalRevisions.inverseRelationship = toTracker
        goalRevision.properties.append(toTracker)
        tracker.properties.append(toGoalRevisions)
        // Set after the relationship is appended: assigning `properties` discards existing indexes.
        goalRevision.indexes = [index("byGoalEffectiveDay", [goalRevisionAttributes[1], goalRevisionAttributes[8]])]

        let trackerID = attribute("trackerID", .UUIDAttributeType)
        let localDay = attribute("localDay", .integer32AttributeType, defaultValue: 0)
        var entryAttributes = [
            attribute("entryID", .UUIDAttributeType), trackerID, attribute("operationID", .UUIDAttributeType),
            attribute("timestamp", .dateAttributeType), localDay, attribute("timeZoneID", .stringAttributeType),
            current
                ? attribute("quantity", .doubleAttributeType, defaultValue: 0, renamedFrom: "value")
                : attribute("value", .doubleAttributeType, defaultValue: 0),
            attribute("unit", .stringAttributeType), attribute("source", .stringAttributeType),
            attribute("createdAt", .dateAttributeType), attribute("updatedAt", .dateAttributeType),
        ]
        if current {
            entryAttributes += [
                attribute("note", .stringAttributeType, optional: true),
                attribute("revision", .integer64AttributeType, defaultValue: 1),
                attribute("deletedAt", .dateAttributeType, optional: true),
            ]
        }
        let entry = entity("TrackerEntry", className: className("CDTrackerEntry"), entryAttributes)
        entry.uniquenessConstraints = [["entryID"], ["operationID"]]
        entry.indexes = [index("byTrackerDay", [trackerID, localDay])]

        let applied = entity(
            "AppliedOperation", className: className("CDAppliedOperation"),
            [
                attribute("operationID", .UUIDAttributeType), attribute("kind", .stringAttributeType),
                attribute("appliedAt", .dateAttributeType),
            ])
        applied.uniquenessConstraints = [["operationID"]]

        var entities = [tracker, entry, goalRevision, applied]
        if current {
            let summaryDay = attribute("localDay", .integer32AttributeType, defaultValue: 0)
            let summary = entity(
                "DailySummary", className: "CDDailySummary",
                [
                    attribute("trackerID", .UUIDAttributeType), summaryDay,
                    attribute("total", .doubleAttributeType, defaultValue: 0),
                    attribute("entryCount", .integer64AttributeType, defaultValue: 0),
                    attribute("algorithmVersion", .integer64AttributeType, defaultValue: 0),
                    attribute("updatedAt", .dateAttributeType),
                ])
            summary.uniquenessConstraints = [["trackerID", "localDay"]]
            summary.indexes = [index("bySummaryDay", [summaryDay])]
            let state = entity(
                "DerivedDataState", className: "CDDerivedDataState",
                [
                    attribute("name", .stringAttributeType),
                    attribute("algorithmVersion", .integer64AttributeType, defaultValue: 0),
                    attribute("updatedAt", .dateAttributeType),
                ])
            state.uniquenessConstraints = [["name"]]
            entities += [summary, state]
        }

        let model = NSManagedObjectModel()
        model.entities = entities
        model.versionIdentifiers = ["SanoePrimary-v\(version)"]
        return model
    }

    private static func makeHealthCache() -> NSManagedObjectModel {
        let typeID = attribute("typeID", .stringAttributeType)
        let localDay = attribute("localDay", .integer32AttributeType, defaultValue: 0)
        let sample = entity(
            "HealthSample", className: "CDHealthSample",
            [
                attribute("sampleID", .UUIDAttributeType), typeID,
                attribute("trackerID", .UUIDAttributeType, optional: true),
                attribute("startDate", .dateAttributeType), attribute("endDate", .dateAttributeType), localDay,
                attribute("timeZoneID", .stringAttributeType),
                attribute("quantity", .doubleAttributeType, defaultValue: 0), attribute("unit", .stringAttributeType),
                attribute("sourceBundleID", .stringAttributeType),
            ])
        sample.uniquenessConstraints = [["sampleID"]]
        sample.indexes = [index("byTypeDay", [typeID, localDay])]
        let checkpoint = entity(
            "ImportCheckpoint", className: "CDImportCheckpoint",
            [
                attribute("typeID", .stringAttributeType), attribute("anchor", .binaryDataAttributeType),
                attribute("sampleCount", .integer64AttributeType, defaultValue: 0),
                attribute("updatedAt", .dateAttributeType),
            ])
        checkpoint.uniquenessConstraints = [["typeID"]]
        let model = NSManagedObjectModel()
        model.entities = [sample, checkpoint]
        model.versionIdentifiers = ["SanoeHealthKitCache-v1"]
        return model
    }
}

@objc(CDTrackerInstance)
nonisolated class CDTrackerInstance: NSManagedObject {
    @NSManaged var trackerID: UUID
    @NSManaged var typeID: String
    @NSManaged var name: String
    @NSManaged var canonicalUnit: String
    @NSManaged var isArchived: Bool
    @NSManaged var createdAt: Date
    @NSManaged var updatedAt: Date
    @NSManaged var goalRevisions: Set<CDGoalRevision>
}

@objc(CDTrackerEntry)
nonisolated class CDTrackerEntry: NSManagedObject {
    @NSManaged var entryID: UUID
    @NSManaged var trackerID: UUID
    @NSManaged var operationID: UUID
    @NSManaged var timestamp: Date
    @NSManaged var localDay: Int32
    @NSManaged var timeZoneID: String
    @NSManaged var quantity: Double
    @NSManaged var unit: String
    @NSManaged var source: String
    @NSManaged var note: String?
    @NSManaged var revision: Int64
    @NSManaged var createdAt: Date
    @NSManaged var updatedAt: Date
    @NSManaged var deletedAt: Date?
}

@objc(CDGoalRevision)
nonisolated class CDGoalRevision: NSManagedObject {
    @NSManaged var revisionID: UUID
    @NSManaged var goalID: UUID
    @NSManaged var trackerID: UUID
    @NSManaged var revision: Int64
    @NSManaged var goalType: String
    @NSManaged var role: String
    @NSManaged var target: Double
    @NSManaged var unit: String
    @NSManaged var effectiveDay: Int32
    @NSManaged var safetyPolicyVersion: Int64
    @NSManaged var operationID: UUID
    @NSManaged var createdAt: Date
    @NSManaged var tracker: CDTrackerInstance?
}

@objc(CDAppliedOperation)
nonisolated class CDAppliedOperation: NSManagedObject {
    @NSManaged var operationID: UUID
    @NSManaged var kind: String
    @NSManaged var appliedAt: Date
}

@objc(CDDailySummary)
nonisolated class CDDailySummary: NSManagedObject {
    @NSManaged var trackerID: UUID
    @NSManaged var localDay: Int32
    @NSManaged var total: Double
    @NSManaged var entryCount: Int64
    @NSManaged var algorithmVersion: Int64
    @NSManaged var updatedAt: Date
}

@objc(CDDerivedDataState)
nonisolated class CDDerivedDataState: NSManagedObject {
    @NSManaged var name: String
    @NSManaged var algorithmVersion: Int64
    @NSManaged var updatedAt: Date
}

@objc(CDHealthSample)
nonisolated class CDHealthSample: NSManagedObject {
    @NSManaged var sampleID: UUID
    @NSManaged var typeID: String
    @NSManaged var trackerID: UUID?
    @NSManaged var startDate: Date
    @NSManaged var endDate: Date
    @NSManaged var localDay: Int32
    @NSManaged var timeZoneID: String
    @NSManaged var quantity: Double
    @NSManaged var unit: String
    @NSManaged var sourceBundleID: String
}

@objc(CDImportCheckpoint)
nonisolated class CDImportCheckpoint: NSManagedObject {
    @NSManaged var typeID: String
    @NSManaged var anchor: Data
    @NSManaged var sampleCount: Int64
    @NSManaged var updatedAt: Date
}

nonisolated extension TrackerValue {
    init(_ object: CDTrackerInstance) {
        self.init(
            trackerID: object.trackerID, typeID: object.typeID, name: object.name,
            canonicalUnit: CanonicalUnit(rawValue: object.canonicalUnit) ?? .count, isArchived: object.isArchived,
            createdAt: object.createdAt, updatedAt: object.updatedAt)
    }
}

nonisolated extension EntryValue {
    init(_ object: CDTrackerEntry) {
        self.init(
            entryID: object.entryID, trackerID: object.trackerID, operationID: object.operationID,
            timestamp: object.timestamp, localDay: LocalDay(key: object.localDay), timeZoneID: object.timeZoneID,
            quantity: object.quantity, unit: CanonicalUnit(rawValue: object.unit) ?? .count,
            source: EntrySource(rawValue: object.source) ?? .manual, note: object.note, revision: Int(object.revision),
            createdAt: object.createdAt, updatedAt: object.updatedAt, deletedAt: object.deletedAt)
    }

    func write(to object: CDTrackerEntry) {
        object.entryID = entryID
        object.trackerID = trackerID
        object.operationID = operationID
        object.timestamp = timestamp
        object.localDay = localDay.key
        object.timeZoneID = timeZoneID
        object.quantity = quantity
        object.unit = unit.rawValue
        object.source = source.rawValue
        object.note = note
        object.revision = Int64(revision)
        object.createdAt = createdAt
        object.updatedAt = updatedAt
        object.deletedAt = deletedAt
    }
}

nonisolated extension GoalRevisionValue {
    init(_ object: CDGoalRevision) {
        self.init(
            revisionID: object.revisionID, goalID: object.goalID, trackerID: object.trackerID,
            revision: Int(object.revision), goalType: object.goalType,
            role: GoalRole(rawValue: object.role) ?? .observation,
            target: object.target, unit: CanonicalUnit(rawValue: object.unit) ?? .count,
            effectiveDay: LocalDay(key: object.effectiveDay), safetyPolicyVersion: Int(object.safetyPolicyVersion),
            operationID: object.operationID, createdAt: object.createdAt)
    }

    func write(to object: CDGoalRevision) {
        object.revisionID = revisionID
        object.goalID = goalID
        object.trackerID = trackerID
        object.revision = Int64(revision)
        object.goalType = goalType
        object.role = role.rawValue
        object.target = target
        object.unit = unit.rawValue
        object.effectiveDay = effectiveDay.key
        object.safetyPolicyVersion = Int64(safetyPolicyVersion)
        object.operationID = operationID
        object.createdAt = createdAt
    }
}

nonisolated extension DailySummaryValue {
    init(_ object: CDDailySummary) {
        self.init(
            trackerID: object.trackerID, localDay: LocalDay(key: object.localDay), total: object.total,
            entryCount: Int(object.entryCount), algorithmVersion: Int(object.algorithmVersion),
            updatedAt: object.updatedAt)
    }
}
