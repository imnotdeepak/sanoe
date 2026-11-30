import Foundation
import HealthKit

/// P0.6 spike: the HealthKit water operations ADR 0007 §2.5 needs, so their real behavior can be checked on
/// the simulator and on a device. Not the P1 integration: there is no persistence, outbox or retry here.
nonisolated final class WaterHealthKitStore: Sendable {
    /// Write access is the only authorization HealthKit reveals. Read denial looks the same as having no
    /// data, so Sanoe never claims to know it (§8).
    enum WriteAccess: Equatable, Sendable {
        case notDetermined
        case denied
        case authorized
    }

    struct ExportedSample: Equatable, Sendable {
        let sampleID: UUID
        let amountML: Double
        let syncVersion: Int?
    }

    struct ImportedSample: Equatable, Sendable {
        let sampleID: UUID
        let amountML: Double
        let start: Date
        let sourceBundleID: String
    }

    struct ImportBatch: Sendable {
        let added: [ImportedSample]
        /// Sanoe's own samples found by the query and left out, so exports never come back as new water.
        let ownSamplesSkipped: Int
        let deletedSampleIDs: [UUID]
        /// Archived `HKQueryAnchor`. P1 saves it only after the import's durable transaction (§8).
        let anchor: Data
    }

    private static let waterType = HKQuantityType(.dietaryWater)
    private static let millilitres = HKUnit.literUnit(with: .milli)
    private let store = HKHealthStore()

    static var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    /// Asks for water read and write access only (§8: no blanket requests).
    func requestAuthorization() async throws {
        try await store.requestAuthorization(toShare: [Self.waterType], read: [Self.waterType])
    }

    func writeAccess() -> WriteAccess {
        switch store.authorizationStatus(for: Self.waterType) {
        case .sharingAuthorized: .authorized
        case .sharingDenied: .denied
        default: .notDetermined
        }
    }

    /// Saves one revision of a Sanoe entry. A higher `revision` replaces the earlier sample for the same entry.
    func export(entryID: UUID, revision: Int, amountML: Double, occurredAt: Date) async throws {
        let sample = HKQuantitySample(
            type: Self.waterType,
            quantity: HKQuantity(unit: Self.millilitres, doubleValue: amountML),
            start: occurredAt,
            end: occurredAt,
            metadata: [
                HKMetadataKeySyncIdentifier: WaterHealthKitMapping.syncIdentifier(entryID: entryID),
                HKMetadataKeySyncVersion: WaterHealthKitMapping.syncVersion(revision: revision),
            ]
        )
        try await store.save(sample)
    }

    /// The samples HealthKit holds for one Sanoe entry. After correct exports there is at most one.
    func exportedSamples(entryID: UUID) async throws -> [ExportedSample] {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: Self.waterType, predicate: Self.entryPredicate(entryID))],
            sortDescriptors: []
        )
        return try await descriptor.result(for: store).map { sample in
            ExportedSample(
                sampleID: sample.uuid,
                amountML: sample.quantity.doubleValue(for: Self.millilitres),
                syncVersion: (sample.metadata?[HKMetadataKeySyncVersion] as? NSNumber)?.intValue
            )
        }
    }

    /// Deletes the samples Sanoe wrote for one entry. Samples from other apps are never touched (§8).
    func deleteExport(entryID: UUID) async throws -> Int {
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            Self.entryPredicate(entryID),
            HKQuery.predicateForObjects(from: HKSource.default()),
        ])
        return try await withCheckedThrowingContinuation { continuation in
            store.deleteObjects(of: Self.waterType, predicate: predicate) { _, count, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: count)
                }
            }
        }
    }

    /// Incremental import of inserts and deletions since `anchor` (nil means from the beginning).
    func importChanges(since anchor: Data?) async throws -> ImportBatch {
        let start = try anchor.flatMap { try NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: $0) }
        let descriptor = HKAnchoredObjectQueryDescriptor(
            predicates: [.quantitySample(type: Self.waterType)],
            anchor: start
        )
        let result = try await descriptor.result(for: store)

        var added: [ImportedSample] = []
        var ownSamplesSkipped = 0
        for sample in result.addedSamples {
            let bundleID = sample.sourceRevision.source.bundleIdentifier
            switch WaterHealthKitMapping.origin(sourceBundleID: bundleID) {
            case .sanoe:
                ownSamplesSkipped += 1
            case .otherSource:
                added.append(
                    ImportedSample(
                        sampleID: sample.uuid,
                        amountML: sample.quantity.doubleValue(for: Self.millilitres),
                        start: sample.startDate,
                        sourceBundleID: bundleID
                    ))
            }
        }
        return ImportBatch(
            added: added,
            ownSamplesSkipped: ownSamplesSkipped,
            deletedSampleIDs: result.deletedObjects.map(\.uuid),
            anchor: try NSKeyedArchiver.archivedData(withRootObject: result.newAnchor, requiringSecureCoding: true)
        )
    }

    /// Asks iOS to wake Sanoe when water changes. Delivery is best effort and controlled by iOS (§8).
    func enableBackgroundDelivery() async throws {
        try await store.enableBackgroundDelivery(for: Self.waterType, frequency: .immediate)
    }

    /// Runs `onChange` whenever water samples change. Must be started at launch for background delivery.
    func startObserving(onChange: @escaping @Sendable () -> Void) {
        let query = HKObserverQuery(sampleType: Self.waterType, predicate: nil) { _, completion, error in
            if error == nil { onChange() }
            // Always call the completion handler, or iOS backs off future background deliveries.
            completion()
        }
        store.execute(query)
    }

    private static func entryPredicate(_ entryID: UUID) -> NSPredicate {
        HKQuery.predicateForObjects(
            withMetadataKey: HKMetadataKeySyncIdentifier,
            allowedValues: [WaterHealthKitMapping.syncIdentifier(entryID: entryID)]
        )
    }
}
