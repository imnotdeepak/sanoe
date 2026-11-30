#if DEBUG
    import Foundation
    import SwiftUI
    import WidgetKit

    /// P0.7 spike screen (debug builds only): applies the water test widget's queued taps to a
    /// prototype Core Data store in the App Group container and shows what happened. Reached from
    /// Profile → "Widget write test". Removed or replaced in P1.
    struct WidgetWriteSpikeView: View {
        @State private var model = WidgetWriteSpikeModel()
        @Environment(\.scenePhase) private var scenePhase

        var body: some View {
            List {
                Section("Result") {
                    Text(model.result)
                        .accessibilityIdentifier("p07.result")
                }
                Section {
                    Button("Apply widget taps now") { Task { await model.drain() } }
                        .accessibilityIdentifier("p07.drain")
                } footer: {
                    Text("Add the \"Water test\" widget to the Home Screen and tap its buttons. Taps are applied here.")
                }
            }
            .navigationTitle("Widget write test")
            .task { await model.drain() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await model.drain() } }
            }
        }
    }

    @Observable
    final class WidgetWriteSpikeModel {
        private(set) var result = "Nothing run yet."
        private var drainer: WidgetInboxDrainer?

        func drain() async {
            do {
                guard let root = SanoeAppGroup.containerURL() else {
                    result = "The App Group container is unavailable (entitlement missing)."
                    return
                }
                if drainer == nil { drainer = try await WidgetWriteSpikeHarness.drainer(directory: root) }
                guard let drainer else { return }
                let report = try await drainer.drain()
                // §9: ask WidgetKit to redraw from the new snapshot, or the widget keeps showing
                // applied taps as waiting (observed on the simulator before this call was added).
                if report.applied + report.duplicates + report.quarantined > 0 {
                    WidgetCenter.shared.reloadTimelines(ofKind: WidgetWriteSpike.waterWidgetKind)
                }
                let total = Int(report.snapshot?.totalMilliliters ?? 0)
                let waiting = drainer.inbox.pending().commands.count
                result = """
                    Today: \(total) ml. Applied \(report.applied), duplicates \(report.duplicates), \
                    unreadable \(report.quarantined), still waiting \(waiting). \
                    Tap processes: \(report.createdBy.sorted().joined(separator: ", ").ifEmpty("none this time")).
                    """
            } catch {
                result = "Failed: \(error)"
            }
        }
    }

    extension String {
        fileprivate func ifEmpty(_ replacement: String) -> String { isEmpty ? replacement : self }
    }

    nonisolated enum WidgetWriteSpikeHarness {
        /// Opens (creating if needed) the spike store under `directory` with its one water tracker.
        static func drainer(directory: URL) async throws -> WidgetInboxDrainer {
            let store = try PrototypeStores.openPrimary(
                .coreData, layout: StoreLayout(root: WidgetWriteCheck.storeRoot(directory)), author: "app")
            let trackerID = WidgetWriteSpike.waterTrackerID
            if try await !store.trackers().contains(where: { $0.trackerID == trackerID }) {
                let now = Date.now
                try await store.seed(
                    trackers: [
                        TrackerValue(
                            trackerID: trackerID, typeID: "water", name: "Water", canonicalUnit: .milliliter,
                            isArchived: false, createdAt: now, updatedAt: now)
                    ], goalRevisions: [])
            }
            return WidgetInboxDrainer(
                inbox: WidgetCommandInbox(root: WidgetWriteCheck.inboxRoot(directory)), store: store,
                trackerID: trackerID)
        }

        /// Runs the two-process check when the UI-test runner launches the app with its environment.
        static func runIfRequested() {
            let environment = ProcessInfo.processInfo.environment
            guard let path = environment[WidgetWriteCheck.EnvironmentKey.directory],
                let mode = environment[WidgetWriteCheck.EnvironmentKey.mode].flatMap(WidgetWriteCheck.Mode.init)
            else { return }
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            Task.detached(priority: .userInitiated) {
                let process = ProcessInfo.processInfo
                try? Data(String(process.processIdentifier).utf8)
                    .write(to: WidgetWriteCheck.pidFile(directory), options: .atomic)
                guard let drainer = try? await drainer(directory: directory) else { return }
                var report = WidgetWriteCheck.Report(
                    processID: process.processIdentifier, processName: process.processName, drains: 0, applied: 0,
                    duplicates: 0, quarantined: 0, createdBy: [])
                func record(_ result: WidgetInboxDrainer.Report) {
                    report.drains += 1
                    report.applied += result.applied
                    report.duplicates += result.duplicates
                    report.quarantined += result.quarantined
                    report.createdBy = Array(Set(report.createdBy).union(result.createdBy)).sorted()
                }
                switch mode {
                case .drainLoop:
                    while !FileManager.default.fileExists(atPath: WidgetWriteCheck.stopMarker(directory).path) {
                        if let result = try? await drainer.drain() { record(result) }
                        try? await Task.sleep(for: .milliseconds(10))
                    }
                    if let result = try? await drainer.drain() { record(result) }
                case .drainOnce:
                    if let result = try? await drainer.drain() { record(result) }
                case .stopAfterStoreWrite, .stopAfterSnapshot:
                    let stop: WidgetInboxDrainer.Stop = mode == .stopAfterStoreWrite ? .afterStoreWrite : .afterSnapshot
                    if let result = try? await drainer.drain(stop: stop) { record(result) }
                    try? Data().write(to: WidgetWriteCheck.pausedMarker(directory), options: .atomic)
                    try? await Task.sleep(for: .seconds(600))  // Killed by the runner.
                    return
                }
                if let data = try? JSONEncoder().encode(report) {
                    try? data.write(to: WidgetWriteCheck.reportFile(directory), options: .atomic)
                }
            }
        }
    }
#endif
