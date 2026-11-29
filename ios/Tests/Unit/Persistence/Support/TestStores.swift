import CoreData
import Foundation
import SwiftData

@testable import Sanoe

enum TestStores {
    /// Fixtures are deterministic, so tests share one instance of each.
    static let contractFixture = SyntheticFixtureGenerator.make(.contract)

    static func temporaryLayout(_ label: String) throws -> StoreLayout {
        let root = FileManager.default.temporaryDirectory.appending(
            path: "sanoe-p03-\(label)-\(UUID().uuidString)", directoryHint: .isDirectory)
        let layout = StoreLayout(root: root)
        try layout.prepare()
        return layout
    }

    static func remove(_ layout: StoreLayout) {
        try? FileManager.default.removeItem(at: layout.root)
    }

    static func open(_ framework: PersistenceFramework, _ layout: StoreLayout) throws -> any PrimaryStorePrototype {
        try PrototypeStores.openPrimary(framework, layout: layout, author: "test")
    }

    /// Opens a store holding the fixture's trackers and goals, plus its entries unless `entries` is false.
    static func seeded(
        _ framework: PersistenceFramework, _ layout: StoreLayout, fixture: SyntheticFixture = contractFixture,
        entries: Bool = true, batchSize: Int = 1_000
    ) async throws -> any PrimaryStorePrototype {
        let store = try open(framework, layout)
        try await store.seed(trackers: fixture.trackers, goalRevisions: fixture.goalRevisions)
        if entries {
            for batch in fixture.entries.chunked(batchSize) { try await store.importEntries(batch) }
        }
        return store
    }
}

extension Array {
    func chunked(_ size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}

/// Writes fixture data with the V1 schema, standing in for a store created by the prior app version.
enum V1StoreSeeder {
    static func seed(
        _ framework: PersistenceFramework, fixture: SyntheticFixture, at storeURL: URL, batchSize: Int = 1_000
    )
        throws
    {
        switch framework {
        case .swiftData: try autoreleasepool { try seedSwiftData(fixture, storeURL, batchSize) }
        case .coreData: try seedCoreData(fixture, storeURL, batchSize)
        }
    }

    private static func seedSwiftData(_ fixture: SyntheticFixture, _ storeURL: URL, _ batchSize: Int) throws {
        let schema = Schema(versionedSchema: SanoePrimarySchemaV1.self)
        let configuration = ModelConfiguration(
            "SanoePrimary", schema: schema, url: storeURL, allowsSave: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        context.autosaveEnabled = false
        var trackers: [UUID: SanoePrimarySchemaV1.TrackerInstance] = [:]
        for tracker in fixture.trackers {
            let model = SanoePrimarySchemaV1.TrackerInstance(tracker)
            context.insert(model)
            trackers[tracker.trackerID] = model
        }
        for revision in fixture.goalRevisions {
            let model = SanoePrimarySchemaV1.GoalRevision(revision)
            context.insert(model)
            model.tracker = trackers[revision.trackerID]
        }
        try context.save()
        for batch in fixture.entries.chunked(batchSize) {
            try autoreleasepool {
                let batchContext = ModelContext(container)
                batchContext.autosaveEnabled = false
                for entry in batch { batchContext.insert(SanoePrimarySchemaV1.TrackerEntry(entry)) }
                try batchContext.save()
            }
        }
    }

    private static func seedCoreData(_ fixture: SyntheticFixture, _ storeURL: URL, _ batchSize: Int) throws {
        let container = try CoreDataStack.loadPrimaryV1(at: storeURL)
        let context = container.newBackgroundContext()
        try context.performAndWait {
            var trackers: [UUID: NSManagedObject] = [:]
            for tracker in fixture.trackers {
                let object = NSEntityDescription.insertNewObject(forEntityName: "TrackerInstance", into: context)
                object.setValue(tracker.trackerID, forKey: "trackerID")
                object.setValue(tracker.typeID, forKey: "typeID")
                object.setValue(tracker.name, forKey: "name")
                object.setValue(tracker.canonicalUnit.rawValue, forKey: "canonicalUnit")
                object.setValue(tracker.isArchived, forKey: "isArchived")
                object.setValue(tracker.createdAt, forKey: "createdAt")
                object.setValue(tracker.updatedAt, forKey: "updatedAt")
                trackers[tracker.trackerID] = object
            }
            for revision in fixture.goalRevisions {
                let object = NSEntityDescription.insertNewObject(forEntityName: "GoalRevision", into: context)
                object.setValue(revision.revisionID, forKey: "revisionID")
                object.setValue(revision.goalID, forKey: "goalID")
                object.setValue(revision.trackerID, forKey: "trackerID")
                object.setValue(revision.revision, forKey: "revision")
                object.setValue(revision.goalType, forKey: "goalType")
                object.setValue(revision.role.rawValue, forKey: "role")
                object.setValue(revision.target, forKey: "target")
                object.setValue(revision.unit.rawValue, forKey: "unit")
                object.setValue(revision.effectiveDay.key, forKey: "effectiveDay")
                object.setValue(revision.safetyPolicyVersion, forKey: "safetyPolicyVersion")
                object.setValue(revision.operationID, forKey: "operationID")
                object.setValue(revision.createdAt, forKey: "createdAt")
                object.setValue(trackers[revision.trackerID], forKey: "tracker")
            }
            try context.save()
            for batch in fixture.entries.chunked(batchSize) {
                for entry in batch {
                    let object = NSEntityDescription.insertNewObject(forEntityName: "TrackerEntry", into: context)
                    object.setValue(entry.entryID, forKey: "entryID")
                    object.setValue(entry.trackerID, forKey: "trackerID")
                    object.setValue(entry.operationID, forKey: "operationID")
                    object.setValue(entry.timestamp, forKey: "timestamp")
                    object.setValue(entry.localDay.key, forKey: "localDay")
                    object.setValue(entry.timeZoneID, forKey: "timeZoneID")
                    object.setValue(entry.quantity, forKey: "value")
                    object.setValue(entry.unit.rawValue, forKey: "unit")
                    object.setValue(entry.source.rawValue, forKey: "source")
                    object.setValue(entry.createdAt, forKey: "createdAt")
                    object.setValue(entry.updatedAt, forKey: "updatedAt")
                }
                try context.save()
                context.reset()
            }
        }
        try CoreDataStack.close(container)
    }
}
