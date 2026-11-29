import CoreData
import Foundation
import SwiftData
import Testing

@testable import Sanoe

/// Characterization tests: they pin down how each framework itself behaves on constraint and
/// write-write conflicts, because the prototype's correctness argument depends on it (ADR 0003).
/// Two containers on one file stand in for two processes (app and widget).
struct FrameworkBehaviorTests {
    private func swiftDataContainer(_ url: URL) throws -> ModelContainer {
        let schema = Schema(versionedSchema: SanoePrimarySchemaV2.self)
        let configuration = ModelConfiguration(
            "SanoePrimary", schema: schema, url: url, allowsSave: true, cloudKitDatabase: .none)
        return try ModelContainer(
            for: schema, migrationPlan: SanoePrimaryMigrationPlan.self, configurations: [configuration])
    }

    private func context(_ container: ModelContainer) -> ModelContext {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }

    @Test func swiftDataUniqueConstraintSilentlyUpsertsADuplicateInsert() throws {
        let layout = try TestStores.temporaryLayout("sd-unique")
        defer { TestStores.remove(layout) }
        let url = layout.primaryStoreURL(.swiftData)
        let operation = UUID()
        let first = context(try swiftDataContainer(url))
        first.insert(SDAppliedOperation(operationID: operation, kind: "first", appliedAt: Date()))
        try first.save()
        let second = context(try swiftDataContainer(url))
        second.insert(SDAppliedOperation(operationID: operation, kind: "second", appliedAt: Date()))
        try second.save()  // no error: #Unique resolves the conflict by updating the existing row

        let rows = try context(try swiftDataContainer(url)).fetch(FetchDescriptor<SDAppliedOperation>())
        #expect(rows.count == 1)
        #expect(rows.first?.kind == "second")
    }

    @Test func coreDataUniqueConstraintFailsTheSaveWithTheErrorMergePolicy() throws {
        let layout = try TestStores.temporaryLayout("cd-unique")
        defer { TestStores.remove(layout) }
        let url = layout.primaryStoreURL(.coreData)
        let operation = UUID()
        func insert(_ kind: String) throws {
            let container = try CoreDataStack.loadPrimary(at: url)
            defer { try? CoreDataStack.close(container) }
            let context = container.newBackgroundContext()
            context.mergePolicy = NSMergePolicy.error
            try context.performAndWait {
                let object = CoreDataStack.insert(CDAppliedOperation.self, entity: "AppliedOperation", into: context)
                object.operationID = operation
                object.kind = kind
                object.appliedAt = Date()
                try context.save()
            }
        }
        try insert("first")
        #expect {
            try insert("second")
        } throws: { error in
            (error as NSError).code == NSManagedObjectConstraintMergeError
        }
        let container = try CoreDataStack.loadPrimary(at: url)
        let checker = container.newBackgroundContext()
        let kinds = try checker.performAndWait {
            try checker.fetch(NSFetchRequest<CDAppliedOperation>(entityName: "AppliedOperation")).map(\.kind)
        }
        #expect(kinds == ["first"])
        try CoreDataStack.close(container)
    }

    /// Lost-update check: B read the row before A changed it, then B saves its own value.
    @Test func swiftDataStaleWriteOverwritesTheNewerValueWithoutAnError() throws {
        let layout = try TestStores.temporaryLayout("sd-stale")
        defer { TestStores.remove(layout) }
        let url = layout.primaryStoreURL(.swiftData)
        let containerA = try swiftDataContainer(url)
        let containerB = try swiftDataContainer(url)
        let key = SummaryKey(trackerID: UUID(), localDay: LocalDay(key: 20_251_129))
        let setup = context(containerA)
        setup.insert(
            SDDailySummary(key: key, total: DayTotal(total: 100, entryCount: 1), algorithmVersion: 1, updatedAt: Date())
        )
        try setup.save()

        let readerA = context(containerA)
        let readerB = context(containerB)
        let rowA = try #require(try readerA.fetch(FetchDescriptor<SDDailySummary>()).first)
        let rowB = try #require(try readerB.fetch(FetchDescriptor<SDDailySummary>()).first)
        rowA.total = 200
        try readerA.save()
        rowB.total = 300
        try readerB.save()  // no conflict error is surfaced

        let final = try context(try swiftDataContainer(url)).fetch(FetchDescriptor<SDDailySummary>()).first?.total
        #expect(final == 300)  // A's committed 200 was silently replaced
    }

    @Test func coreDataStaleWriteFailsWithAMergeConflict() throws {
        let layout = try TestStores.temporaryLayout("cd-stale")
        defer { TestStores.remove(layout) }
        let url = layout.primaryStoreURL(.coreData)
        let containerA = try CoreDataStack.loadPrimary(at: url)
        let containerB = try CoreDataStack.loadPrimary(at: url)
        defer {
            try? CoreDataStack.close(containerA)
            try? CoreDataStack.close(containerB)
        }
        let readerA = containerA.newBackgroundContext()
        let readerB = containerB.newBackgroundContext()
        readerA.mergePolicy = NSMergePolicy.error
        readerB.mergePolicy = NSMergePolicy.error
        try readerA.performAndWait {
            let row = CoreDataStack.insert(CDDailySummary.self, entity: "DailySummary", into: readerA)
            row.trackerID = UUID()
            row.localDay = 20_251_129
            row.total = 100
            row.entryCount = 1
            row.updatedAt = Date()
            try readerA.save()
        }
        let request = NSFetchRequest<CDDailySummary>(entityName: "DailySummary")
        let rowA = try readerA.performAndWait { try readerA.fetch(request).first }
        let rowB = try readerB.performAndWait { try readerB.fetch(request).first }
        try readerA.performAndWait {
            rowA?.total = 200
            try readerA.save()
        }
        #expect {
            try readerB.performAndWait {
                rowB?.total = 300
                try readerB.save()
            }
        } throws: { error in
            (error as NSError).code == NSManagedObjectMergeError
        }
        let checker = containerA.newBackgroundContext()
        let final = try checker.performAndWait { try checker.fetch(request).first?.total }
        #expect(final == 200)
    }
}
