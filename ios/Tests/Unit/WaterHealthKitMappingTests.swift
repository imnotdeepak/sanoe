import Foundation
import Testing

@testable import Sanoe

/// P0.6: duplicate and echo prevention rules for HealthKit water (ADR 0007 §2.5).
struct WaterHealthKitMappingTests {
    @Test func theSyncIdentifierIsTheEntryIDAndRoundTrips() throws {
        let entryID = UUID()
        let identifier = WaterHealthKitMapping.syncIdentifier(entryID: entryID)
        #expect(identifier == entryID.uuidString)
        #expect(try #require(WaterHealthKitMapping.entryID(fromSyncIdentifier: identifier)) == entryID)
    }

    @Test func aForeignSyncIdentifierIsNotASanoeEntry() {
        #expect(WaterHealthKitMapping.entryID(fromSyncIdentifier: "com.example.drink.42") == nil)
    }

    @Test func theSyncVersionGrowsWithTheRevision() {
        #expect(WaterHealthKitMapping.syncVersion(revision: 1) == 1)
        #expect(WaterHealthKitMapping.syncVersion(revision: 2) > WaterHealthKitMapping.syncVersion(revision: 1))
    }

    @Test(arguments: ["com.lycheecorp.sanoe", "com.lycheecorp.sanoe.widgets"])
    func samplesFromSanoeAndItsExtensionsAreNeverImportedAsNewWater(bundleID: String) {
        #expect(WaterHealthKitMapping.origin(sourceBundleID: bundleID) == .sanoe)
    }

    @Test(arguments: ["com.apple.Health", "com.example.waterapp", "com.lycheecorp.sanoex", "com.lycheecorp"])
    func samplesFromOtherAppsAreImported(bundleID: String) {
        #expect(WaterHealthKitMapping.origin(sourceBundleID: bundleID) == .otherSource)
    }
}
