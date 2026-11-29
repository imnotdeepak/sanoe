import CoreData
import Foundation
import Testing

@testable import Sanoe

/// V1 → V2 migration (rename value→quantity, new attributes, new DailySummary entity with a custom
/// backfill stage) on real-shaped synthetic data. Serialized because the fault hook is process-wide.
@Suite(.serialized)
struct SchemaMigrationTests {
    private let fixture = TestStores.contractFixture

    @Test(arguments: PersistenceFramework.allCases)
    func v1StoreMigratesToV2WithoutLosingData(_ framework: PersistenceFramework) async throws {
        let layout = try TestStores.temporaryLayout("migrate")
        defer { TestStores.remove(layout) }
        try V1StoreSeeder.seed(framework, fixture: fixture, at: layout.primaryStoreURL(framework))

        let store = try TestStores.open(framework, layout)
        try await expectFixtureIntact(store)
        // The migrated store accepts new writes.
        let water = try #require(fixture.tracker("water"))
        let command = LogEntryCommand(
            operationID: UUID(), entryID: UUID(), trackerID: water.trackerID, timestamp: Date(),
            timeZoneID: "America/Toronto", quantity: 250, unit: .milliliter, source: .widget, note: "after migration")
        #expect(try await store.log([command], fault: .none) == [.applied])
        #expect(try await store.entry(id: command.entryID)?.note == "after migration")
        try await store.close()
    }

    @Test(arguments: PersistenceFramework.allCases)
    func failedMigrationKeepsTheStoreAndRecoversOnNextOpen(_ framework: PersistenceFramework) async throws {
        let layout = try TestStores.temporaryLayout("migrate-fail")
        defer { TestStores.remove(layout) }
        let storeURL = layout.primaryStoreURL(framework)
        try V1StoreSeeder.seed(framework, fixture: fixture, at: storeURL)
        let sizeBefore = try fileSize(storeURL)

        MigrationFaults.failNextBackfill(at: storeURL)
        #expect(throws: (any Error).self) { _ = try TestStores.open(framework, layout) }
        #expect(FileManager.default.fileExists(atPath: storeURL.path))
        #expect(try fileSize(storeURL) > 0)
        #expect(sizeBefore > 0)
        // Record which schema the failed attempt left on disk; recovery must work either way.
        let leftAt = try storeSchema(storeURL)
        print("[migration] \(framework.rawValue) store after a failed backfill is at schema \(leftAt)")
        Attachment.record(leftAt, named: "p03-failed-migration-\(framework.rawValue).txt")

        let store = try TestStores.open(framework, layout)
        try await expectFixtureIntact(store)
        try await store.close()
    }

    /// "v2" when the store's metadata already lists the V2-only DailySummary entity, otherwise "v1".
    private func storeSchema(_ url: URL) throws -> String {
        let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(type: .sqlite, at: url)
        let hashes = metadata[NSStoreModelVersionHashesKey] as? [String: Any] ?? [:]
        return hashes.keys.contains("DailySummary") ? "v2" : "v1"
    }

    private func fileSize(_ url: URL) throws -> Int {
        try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    }

    private func expectFixtureIntact(_ store: any PrimaryStorePrototype) async throws {
        let stored = Dictionary(
            uniqueKeysWithValues: try await store.allEntries(includingDeleted: true).map { ($0.entryID, $0) })
        #expect(stored.count == fixture.entries.count)
        var mismatches = 0
        for expected in fixture.entries where stored[expected.entryID] != expected {
            mismatches += 1
        }
        #expect(mismatches == 0, "entries changed by migration")
        #expect(stored.values.allSatisfy { $0.revision == 1 && $0.note == nil && $0.deletedAt == nil })
        #expect(Set(try await store.trackers()) == Set(fixture.trackers))
        for goalID in Set(fixture.goalRevisions.map(\.goalID)) {
            let expected = fixture.goalRevisions.filter { $0.goalID == goalID }.sorted { $0.revision < $1.revision }
            #expect(try await store.goalRevisions(goalID: goalID) == expected)
        }
        let links = try await store.goalRevisionTrackerLinks()
        #expect(links == Dictionary(uniqueKeysWithValues: fixture.goalRevisions.map { ($0.revisionID, $0.trackerID) }))
        #expect(try await store.allSummaryTotals() == EntryRules.totals(of: fixture.entries))
    }
}
