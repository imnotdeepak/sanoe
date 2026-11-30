#if DEBUG
    import Foundation
    import SwiftUI

    /// P0.6 spike screen (debug builds only): drives the HealthKit water operations so their behavior can be
    /// observed on the simulator and on a physical iPhone. Uses synthetic amounts, never real records.
    /// Reached from Profile → "HealthKit water test". Removed or replaced in P1.
    struct HealthKitWaterSpikeView: View {
        @State private var model = HealthKitWaterSpikeModel()

        var body: some View {
            List {
                Section("Result") {
                    Text(model.result)
                        .accessibilityIdentifier("p06.result")
                    Text(model.observerSummary)
                        .accessibilityIdentifier("p06.observer")
                }
                Section("Access") {
                    button("Request water access", id: "p06.requestAccess") { await model.requestAccess() }
                }
                Section("One test entry") {
                    button("Log 250 ml (revision 1)", id: "p06.log") { await model.logEntry() }
                    button("Edit to 400 ml (next revision)", id: "p06.edit") { await model.editEntry() }
                    button("Resave revision 1 as 999 ml", id: "p06.stale") { await model.resaveStaleRevision() }
                    button("Delete the entry", id: "p06.delete") { await model.deleteEntry() }
                }
                Section("Import") {
                    button("Import changes since last import", id: "p06.import") { await model.importChanges() }
                    button("Forget the import anchor", id: "p06.resetAnchor") { model.resetAnchor() }
                }
                Section("Background delivery") {
                    button("Turn on background delivery", id: "p06.background") {
                        await model.enableBackgroundDelivery()
                    }
                }
            }
            .navigationTitle("HealthKit water test")
            .disabled(model.isWorking)
        }

        private func button(_ title: String, id: String, action: @escaping () async -> Void) -> some View {
            Button(title) { Task { await action() } }
                .accessibilityIdentifier(id)
        }
    }

    @Observable
    final class HealthKitWaterSpikeModel {
        private(set) var result = "Nothing run yet."
        private(set) var isWorking = false
        private(set) var observerSummary = HealthKitWaterSpikeObserver.summary()

        private let store = WaterHealthKitStore()
        private var entryID: UUID?
        private var revision = 0
        private let anchorKey = "p06.importAnchor"

        func requestAccess() async {
            await run {
                guard WaterHealthKitStore.isAvailable else { return "HealthKit is not available on this device." }
                try await store.requestAuthorization()
                return "Write access: \(describe(store.writeAccess())). Read access is never reported by HealthKit."
            }
        }

        func logEntry() async {
            await run {
                let id = UUID()
                entryID = id
                revision = 1
                try await store.export(entryID: id, revision: 1, amountML: 250, occurredAt: .now)
                return try await describeExports(of: id, after: "Logged 250 ml as revision 1.")
            }
        }

        func editEntry() async {
            await run {
                guard let id = entryID else { return "Log an entry first." }
                revision += 1
                try await store.export(entryID: id, revision: revision, amountML: 400, occurredAt: .now)
                return try await describeExports(of: id, after: "Edited to 400 ml as revision \(revision).")
            }
        }

        func resaveStaleRevision() async {
            await run {
                guard let id = entryID else { return "Log an entry first." }
                var saveOutcome = "The save succeeded."
                do {
                    try await store.export(entryID: id, revision: 1, amountML: 999, occurredAt: .now)
                } catch {
                    saveOutcome = "The save failed: \(error.localizedDescription)"
                }
                return try await describeExports(of: id, after: "Resaved revision 1 as 999 ml. \(saveOutcome)")
            }
        }

        func deleteEntry() async {
            await run {
                guard let id = entryID else { return "Log an entry first." }
                let deleted = try await store.deleteExport(entryID: id)
                return try await describeExports(of: id, after: "Deleted \(deleted) sample(s).")
            }
        }

        func importChanges() async {
            await run {
                let batch = try await store.importChanges(since: UserDefaults.standard.data(forKey: anchorKey))
                UserDefaults.standard.set(batch.anchor, forKey: anchorKey)
                let total = batch.added.reduce(0) { $0 + $1.amountML }
                let sources = Set(batch.added.map(\.sourceBundleID)).sorted().joined(separator: ", ")
                return "Imported \(batch.added.count) sample(s) from other sources (\(Int(total)) ml"
                    + (sources.isEmpty ? "" : "; \(sources)")
                    + "), skipped \(batch.ownSamplesSkipped) of Sanoe's own, \(batch.deletedSampleIDs.count) deletion(s)."
            }
        }

        func resetAnchor() {
            UserDefaults.standard.removeObject(forKey: anchorKey)
            result = "Import anchor cleared. The next import starts from the beginning."
        }

        func enableBackgroundDelivery() async {
            await run {
                try await store.enableBackgroundDelivery()
                HealthKitWaterSpikeObserver.isEnabled = true
                HealthKitWaterSpikeObserver.startIfEnabled()
                return "Background delivery turned on. Observer wake-ups are counted below."
            }
        }

        private func describeExports(of id: UUID, after action: String) async throws -> String {
            let samples = try await store.exportedSamples(entryID: id)
            let detail = samples.map { "\(Int($0.amountML)) ml, version \($0.syncVersion.map(String.init) ?? "none")" }
            let noun = samples.count == 1 ? "sample" : "samples"
            return "\(action) Health has \(samples.count) \(noun) for this entry"
                + (detail.isEmpty ? "." : " (\(detail.joined(separator: "; "))).")
        }

        private func describe(_ access: WaterHealthKitStore.WriteAccess) -> String {
            switch access {
            case .authorized: "authorized"
            case .denied: "denied"
            case .notDetermined: "not determined"
            }
        }

        private func run(_ operation: () async throws -> String) async {
            isWorking = true
            defer {
                isWorking = false
                observerSummary = HealthKitWaterSpikeObserver.summary()
            }
            do {
                result = try await operation()
            } catch {
                result = "Error: \(error.localizedDescription)"
            }
        }
    }

    /// Counts observer wake-ups so a device run can show whether background delivery happened. Stores only
    /// a count and a time, never health values.
    nonisolated enum HealthKitWaterSpikeObserver {
        private static let enabledKey = "p06.backgroundDeliveryEnabled"
        private static let countKey = "p06.observerWakeCount"
        private static let lastKey = "p06.observerLastWake"
        private static let store = WaterHealthKitStore()

        static var isEnabled: Bool {
            get { UserDefaults.standard.bool(forKey: enabledKey) }
            set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
        }

        /// Called at launch: background delivery only wakes the app for an observer started at launch.
        static func startIfEnabled() {
            guard isEnabled, WaterHealthKitStore.isAvailable else { return }
            store.startObserving {
                let defaults = UserDefaults.standard
                defaults.set(defaults.integer(forKey: countKey) + 1, forKey: countKey)
                defaults.set(Date.now, forKey: lastKey)
            }
        }

        static func summary() -> String {
            let defaults = UserDefaults.standard
            guard isEnabled else { return "Background delivery is off." }
            let count = defaults.integer(forKey: countKey)
            guard let last = defaults.object(forKey: lastKey) as? Date else {
                return "Observer wake-ups: \(count)."
            }
            return "Observer wake-ups: \(count), last at \(last.formatted(date: .abbreviated, time: .standard))."
        }
    }
#endif
