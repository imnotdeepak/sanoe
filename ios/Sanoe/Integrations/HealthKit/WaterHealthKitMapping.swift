import Foundation

/// Where a HealthKit water sample came from, for duplicate and echo prevention (ADR 0007 §2.5).
nonisolated enum WaterSampleOrigin: Equatable, Sendable {
    /// Written by Sanoe or one of its extensions: never imported as new water.
    case sanoe
    /// Written by another app or the Health app: added to the day.
    case otherSource
}

/// Pure mapping between Sanoe water entries and HealthKit metadata (P0.6 spike, ADR 0007).
nonisolated enum WaterHealthKitMapping {
    /// The app bundle ID from ADR 0001. Extensions use IDs prefixed by it (`com.lycheecorp.sanoe.widgets`).
    static let appBundleID = "com.lycheecorp.sanoe"

    /// `HKMetadataKeySyncIdentifier` value: the Sanoe entry ID (ADR 0007 §2.5).
    static func syncIdentifier(entryID: UUID) -> String {
        entryID.uuidString
    }

    /// The entry ID a sync identifier refers to, or nil when the identifier isn't a Sanoe entry ID.
    static func entryID(fromSyncIdentifier identifier: String) -> UUID? {
        UUID(uuidString: identifier)
    }

    /// `HKMetadataKeySyncVersion` value. HealthKit replaces a sample with the same sync identifier only when
    /// the version is higher, so it must grow with every revision of the entry.
    static func syncVersion(revision: Int) -> Int {
        precondition(revision >= 1, "Entry revisions start at 1")
        return revision
    }

    static func origin(sourceBundleID: String) -> WaterSampleOrigin {
        sourceBundleID == appBundleID || sourceBundleID.hasPrefix(appBundleID + ".") ? .sanoe : .otherSource
    }
}
